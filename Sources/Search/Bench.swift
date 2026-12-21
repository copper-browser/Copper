import AppKit
import WebKit

// A way for a script on this Mac to drive the browser you already have open,
// in tabs of its own, without ever taking the window from you.
//
// Off unless switched on in Settings › General. On, the app listens on a Unix
// socket in its own folder — readable by this user and nobody else, and the
// other end is checked for the same uid before a word is read. One JSON
// object per line in, one per line out, one request per connection. The
// tabs it opens sit at the end of your row with a flask on them, are never
// selected on your behalf, never enter the session or the history, and go
// when the script says so. `./bench` at the root of the repository speaks
// this protocol from the shell.
//
// Pages a script has opened but you are not looking at live in a window of
// their own, off every screen: WebKit lays out and paints a page only when
// it has a size and a window, and a snapshot of a page that has neither is
// a snapshot of nothing.

@MainActor
final class Bench {
    static let shared = Bench()
    private var awake: NSObjectProtocol?

    private weak var browser: Browser?
    /// Modifier state kept between `key` requests when --hold is used.
    private var heldControl = false
    private var listener: Int32 = -1
    private var accepting: DispatchSourceRead?
    private var clients: [Int32: Client] = [:]

    /// Where the socket is. Beside the session file, so a test run's bench is
    /// as separate from the real one as everything else it keeps.
    static var socket: URL { Store.file("bench.sock") }

    /// True while something is listening.
    private(set) var running = false

    /// The key code of a letter on a US keyboard, which is what WebKit reads
    /// alongside the characters; anything else goes as the space bar's.
    static func keyCode(for character: Character) -> UInt16 {
        let codes: [Character: UInt16] = [
            "a": 0, "s": 1, "d": 2, "f": 3, "h": 4, "g": 5, "z": 6, "x": 7, "c": 8, "v": 9,
            "b": 11, "q": 12, "w": 13, "e": 14, "r": 15, "y": 16, "t": 17, "o": 31, "u": 32,
            "i": 34, "p": 35, "l": 37, "j": 38, "k": 40, "n": 45, "m": 46, "\t": 48,
        ]
        return codes[Character(character.lowercased())] ?? 49
    }

    /// Where the traffic lights are: each one's left edge and its centre's
    /// height from the top, in the window's points.
    static func lights(of window: NSWindow) -> [[Int]] {
        [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].compactMap { type in
            guard let button = window.standardWindowButton(type) else { return nil }
            let frame = button.convert(button.bounds, to: nil)
            return [Int(frame.minX.rounded()), Int((window.frame.height - frame.midY).rounded())]
        }
    }

    // MARK: - starting and stopping

    func start(for browser: Browser) {
        guard !running else { return }
        Pace.mark("bench") // Fork (pace)
        self.browser = browser
        // Nor App Nap, which a test run behind other windows falls into.
        if Store.testing, !Store.measuring, awake == nil {
            awake = ProcessInfo.processInfo.beginActivity(options: .userInitiated, reason: "Bench")
        }
        let path = Bench.socket.path
        try? FileManager.default.createDirectory(
            at: Bench.socket.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        unlink(path)

        let fd = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let room = MemoryLayout.size(ofValue: address.sun_path)
        guard path.utf8.count < room else { close(fd); return }
        withUnsafeMutablePointer(to: &address.sun_path) { sun in
            sun.withMemoryRebound(to: CChar.self, capacity: room) { bytes in
                _ = strlcpy(bytes, path, room)
            }
        }
        let size = socklen_t(MemoryLayout<sockaddr_un>.size)
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, size) }
        }
        guard bound == 0, chmod(path, 0o600) == 0, listen(fd, 8) == 0 else {
            close(fd)
            unlink(path)
            return
        }
        fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        source.setEventHandler { [weak self] in self?.accept() }
        source.resume()
        accepting = source
        listener = fd
        running = true
    }

    func stop() {
        guard running else { return }
        accepting?.cancel()
        accepting = nil
        close(listener)
        listener = -1
        unlink(Bench.socket.path)
        clients.values.forEach { $0.drop() }
        clients = [:]
        running = false
        // The tabs a script left open go with it.
        if let browser {
            for tab in browser.tabs where tab.bench { browser.close(tab) }
        }
    }

    private func accept() {
        let fd = Darwin.accept(listener, nil, nil)
        guard fd >= 0 else { return }
        // Only this user. The file mode already says so; this says it again,
        // for the day the folder's permissions are not what they were.
        var uid = uid_t(0)
        var gid = gid_t(0)
        guard getpeereid(fd, &uid, &gid) == 0, uid == getuid() else {
            close(fd)
            return
        }
        let client = Client(fd: fd) { [weak self] request, answer in
            self?.handle(request, answer)
        } gone: { [weak self] fd in
            self?.clients[fd] = nil
        }
        clients[fd] = client
    }

    // MARK: - one connection

    /// Reads until a newline, hands the line up, writes the answer, closes.
    // Unchecked: everything here runs on main but the answer's write, which
    // touches only the descriptor and the bytes, and hands back to main.
    private final class Client: @unchecked Sendable {
        let fd: Int32
        private var bytes = Data()
        private let source: DispatchSourceRead
        private let handle: ([String: Any], @escaping ([String: Any]) -> Void) -> Void
        private let gone: (Int32) -> Void
        private var answered = false
        private var dropped = false
        /// Fork (bench-io): where answers are written. A long one (the tab
        /// list, a page's text) fills the socket before a busy script reads
        /// it, and the main thread used to wait out the script in 2 ms naps —
        /// stretched to ~100 ms each once macOS put a covered window's app to
        /// background priority — all of it counted as the app's own work by
        /// `bench pace`, inside the very switch being timed.
        private static let writer = DispatchQueue(label: "copper.bench.write")

        init(
            fd: Int32,
            handle: @escaping ([String: Any], @escaping ([String: Any]) -> Void) -> Void,
            gone: @escaping (Int32) -> Void
        ) {
            self.fd = fd
            self.handle = handle
            self.gone = gone
            fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
            source.setEventHandler { [weak self] in self?.read() }
            source.resume()
        }

        private func read() {
            var chunk = [UInt8](repeating: 0, count: 65536)
            let count = Darwin.read(fd, &chunk, chunk.count)
            if count <= 0 {
                if count == 0 || errno != EAGAIN { drop() }
                return
            }
            bytes.append(contentsOf: chunk[0..<count])
            // A line that never ends is not a request.
            if bytes.count > 4_000_000 {
                say(["error": "request too long"])
                return
            }
            guard let newline = bytes.firstIndex(of: 0x0A) else { return }
            let line = bytes[bytes.startIndex..<newline]
            bytes = Data()
            source.cancel()
            guard let json = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
                say(["error": "not a JSON object"])
                return
            }
            handle(json) { [weak self] answer in self?.say(answer) }
        }

        private func say(_ answer: [String: Any]) {
            guard !answered else { return }
            answered = true
            var out = (try? JSONSerialization.data(withJSONObject: answer)) ?? Data("{\"error\":\"unwritable answer\"}".utf8)
            out.append(0x0A)
            let fd = self.fd
            Client.writer.async {
                out.withUnsafeBytes { raw in
                    var sent = 0
                    while sent < raw.count {
                        let n = write(fd, raw.baseAddress! + sent, raw.count - sent)
                        if n <= 0 {
                            if errno == EAGAIN { usleep(2000); continue }
                            break
                        }
                        sent += n
                    }
                }
                DispatchQueue.main.async { self.drop() }
            }
        }

        /// Closes the connection, once: `stop` may get here while an answer
        /// is still being written, and the write's own drop follows.
        func drop() {
            guard !dropped else { return }
            dropped = true
            if !source.isCancelled { source.cancel() }
            close(fd)
            gone(fd)
        }
    }

    // MARK: - the commands

    private func handle(_ request: [String: Any], _ given: @escaping ([String: Any]) -> Void) {
        // One answer, and always one: a page that never replies to a script
        // would otherwise hold the bench — every later command waits behind it.
        var answered = false
        let answer: ([String: Any]) -> Void = { reply in
            guard !answered else { return }
            answered = true
            given(reply)
        }
        let patience = (request["do"] as? String) == "wait" ? (request["seconds"] as? Double ?? 30) + 5 : 25
        DispatchQueue.main.asyncAfter(deadline: .now() + patience) { answer(["error": "no answer within \(Int(patience)) s"]) }
        guard let browser else {
            answer(["error": "no browser"])
            return
        }
        let verb = request["do"] as? String ?? ""

        switch verb {
        case "wheel", "keylat", "scrollfps":
            // Fork (bench-hooks): input replayed and timed, answered when done (Fork/BenchHooks.swift).
            BenchHooks.handle(verb, request, in: browser, answer: answer)

        case "mouse" where (request["arg"] as? String)?.hasPrefix("double") == true:
            BenchHooks.handle(verb, request, in: browser, answer: answer) // Fork (bench-hooks)

        case "spaces", "bar", "split", "summon", "window", "groups", "sections", "passkeys", "passwords", "privacy", "about", "agent", "ai", "swipe", "mouse", "heat", "downloads", "updates", "bw", "op", "flow", "history", "drive", "render", "ext-manager", "storage", "windows", "flight", "trails", "pace", "stage", "calendar", "pins", "covers", "shield":
            answer(Fork.bench(verb, request, in: browser))

        case "player": answer(MiniPlayer.bench(request, in: browser)) // Fork (ardia polish): Fork/MiniPlayer.swift

        case "profile": BrowserProfilesControl.bench(request, in: browser, answer: answer) // Fork (browser-profiles): Fork/BrowserProfilesBench.swift

        case "little", "peek", "atc", "shortcuts": // Fork (ardia: windows): Fork/Little.swift, Fork/Peek.swift, Fork/AirTraffic.swift; (ardia-shortcuts) Fork/Shortcuts.swift
            answer(Fork.bench(verb, request, in: browser))

        case "tasks", "handoff": // Fork (ardia: automation): Fork/TaskManager.swift, Fork/PageHandoff.swift
            answer(Fork.bench(verb, request, in: browser))

        case "script": Scripting.bench(request, answer: answer) // Fork (ardia: automation): AppleScript, Fork/Scripting.swift

        case "settings": // Fork (settings-revamp): open/search/pick/index check — Fork/SettingsBench.swift
            SettingsBench.handle(request, in: browser, answer: answer)

        case "hardreload":
            let tab = (request["id"] as? String).flatMap { find(["id": $0], in: browser) } ?? browser.active
            guard let tab else { answer(["error": "no active tab"]); return }
            tab.hardReload { names in
                answer(["removed": names, "url": tab.address?.absoluteString ?? "", "hollow": tab.hollow])
            }

        case "inspect":
            let tab = (request["id"] as? String).flatMap { find(["id": $0], in: browser) } ?? browser.active
            guard let tab else { answer(["error": "no active tab"]); return }
            house(tab)
            let initial = Inspect.element(in: tab)
            guard initial.available else {
                answer(["available": false, "visible": false, "elementSelectionActive": false])
                return
            }
            // `show` creates WebKit's inspector frontend asynchronously. Poll
            // briefly so the hook reports the window that the user can see,
            // rather than the pre-window state from the same event turn.
            func report(_ tries: Int) {
                let state = Inspect.status(in: tab)
                if state.visible || tries >= 50 {
                    answer(["available": state.available, "visible": state.visible, "elementSelectionActive": state.elementSelectionActive])
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { report(tries + 1) }
                }
            }
            report(0)

        case "cloud":
            // Fork (cloud): link, sign in and sync a probe world (Fork/Cloud/CloudBench.swift).
            CloudBench.handle(request, in: browser, answer: answer)

        case "icloud": FolderSyncBench.handle(request, in: browser, answer: answer) // Fork (icloud): Fork/FolderSync/FolderSyncBench.swift
        case "folders": FoldersBench.handle(request, in: browser, answer: answer) // Fork (ardia folders): live and shared folders, Fork/FoldersBench.swift

        case "voice":
            // Fork (voice): the speech engine's selftest and replay, async (Fork/Voice/VoiceBench.swift).
            VoiceBench.handle(request, answer: answer)

        case "backdrop":
            // Fork (backdrop): the column's scene — its process and its clock.
            BackdropWeb.bench(answer: answer)

        case "actions": ContextActions.bench(request, in: browser, answer: answer) // Fork (ctx-actions): Fork/ContextActions.swift

        case "page":
            // Fork (page-tools): clean copies, the link menu, Share, Translate (Fork/PageShare.swift).
            PageTools.bench(request, in: browser, answer: answer)

        case "share":
            // Fork (tab-share): shares, the picker, test answers, pictures (Fork/TabShare/TabShareBench.swift).
            TabShareBench.handle(request, in: browser, answer: answer)

        case "canvas":
            // Fork (canvas): the canvas tools and the hosts behind them, async.
            CanvasTools.bench(request, in: browser, answer: answer)

        case "newtab":
            // Fork (new-tab-launcher): what ⌘T's card offers, by group, once
            // Google and the history ranking have had a moment to answer.
            Launcher.shared.bench(request, in: browser, answer: answer)

        case "tabs":
            if let op = request["op"] as? String {
                switch op {
                case "clear":
                    let count = ClearTabs.shared.clear(in: browser)
                    answer(["cleared": count, "undo": count > 0])
                case "undo":
                    answer(["restored": ClearTabs.shared.undo(in: browser)])
                case "tidy":
                    // Fork (tidy): `tabs tidy [local]`, local = by site, no model (Fork/Tidy.swift).
                    Task { answer(await Tidy.shared.tidy(in: browser, local: request["arg"] as? String == "local")) }
                case "untidy":
                    answer(["restored": Tidy.shared.undo(in: browser)])
                default:
                    answer(["error": "unknown tabs operation \(op)"])
                }
                return
            }
            answer(["tabs": browser.tabs.map(describe)])

        case "pin", "unpin", "reorder":
            // Fork: global pins — by the window's own door (`--window N`, the
            // index `windows` lists), since unpinning puts the tab in that
            // window's space.
            let windows = Windows.all
            let at = (request["window"] as? Int).flatMap { windows.indices.contains($0) ? windows[$0] : nil } ?? browser
            guard let tab = find(request, in: at) else { answer(missing(request)); return }
            if verb == "pin" {
                at.pin(tab)
                if let letter = request["letter"] as? String { at.letter(letter, for: tab); at.endPinEdit() }
            } else if verb == "unpin" {
                at.unpin(tab)
            } else if let index = request["index"] as? Int {
                at.move(tab, to: index)
            }
            answer(describe(tab))

        case "open":
            guard let url = (request["url"] as? String).flatMap(Address.url(from:)) else {
                answer(["error": "open needs a url"])
                return
            }
            // When the app started on it (epoch ms): the load clock starts here, as a bare web view's does (perf/perf.py).
            let t0 = (Date().timeIntervalSince1970 * 1000).rounded()
            let tab = browser.benchOpen(url)
            house(tab)
            answer(describe(tab).merging(["t0": t0]) { a, _ in a })

        case "go":
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            guard let url = (request["url"] as? String).flatMap(Address.url(from:)) else {
                answer(["error": "go needs a url"])
                return
            }
            tab.go(to: url)
            answer(describe(tab))

        case "close":
            if (request["id"] as? String) == "all" {
                let mine = browser.tabs.filter { $0.bench }
                mine.forEach { browser.close($0) }
                answer(["closed": mine.count])
                return
            }
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            guard tab.bench else {
                answer(["error": "not a bench tab — only tabs the bench opened can be closed from here"])
                return
            }
            browser.close(tab)
            answer(["closed": 1])

        case "wait":
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            let limit = Date().addingTimeInterval(request["seconds"] as? Double ?? 20)
            wait(for: tab, until: limit, answer)

        case "sleep":
            // Fork (pins-short): `sleep pressure` is macOS saying memory is short, for
            // the big pins (Fork/PinsAwake.swift `memoryShort`): ten minutes, test worlds only.
            if request["id"] as? String == "pressure" {
                guard Store.testing else { answer(["error": "sleep pressure only works in a test world"]); return }
                PinsAwake.shortUntil = Date().addingTimeInterval(10 * 60)
                answer(["memoryShort": PinsAwake.memoryShort])
                return
            }
            // Fork (unseen): `sleep unseen SECONDS` — the front window has been out
            // of sight that long; `sleep seen` — it is back. Test worlds only.
            if let id = request["id"] as? String, id == "unseen" || id == "seen" {
                guard Store.testing else { answer(["error": "sleep \(id) only works in a test world"]); return }
                Unseen.mark(browser, seen: id == "seen", ago: request["seconds"] as? Double)
                answer(["asleep": browser.active?.asleep ?? false])
                return
            }
            // Fork (perf): `sleep sweep` runs the idle sweep now and says what
            // it chose, against the budget.
            if request["id"] as? String == "sweep" {
                let loaded = AgentTabs.all.filter { $0.built != nil && !$0.asleep }.count
                // Fork (tab-memory): `sleep sweep SECONDS` — the same sweep,
                // as if the half hour were SECONDS.
                let chosen = browser.sleepIdle(after: request["seconds"] as? Double)
                answer(["budget": Browser.awakeBudget, "heavyMB": Int(Browser.heavy / 1_048_576), "loaded": loaded, "chosen": chosen.map(Bench.short)])
                return
            }
            // Now rather than after half an hour, but past every other check
            // a tab has to clear — the answer says which one kept it awake.
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            // Fork (trim): `sleep ID trim` has the page give back what it only
            // cached, now, and says what it weighed before and after.
            if request["trim"] as? Bool == true {
                Trim.now(tab) { answer($0.map { ["beforeMB": $0.before, "afterMB": $0.after] } ?? ["error": "nothing to trim"]) }
                return
            }
            browser.sleep(tab) { said in answer(["said": said, "asleep": tab.asleep]) }

        case "select":
            // Picking a tab takes the window over, which the bench never does
            // to someone using it: only on a SEARCH_PROBE run.
            guard Store.testing else {
                answer(["error": "select only works on a --test run — it would take your window over"])
                return
            }
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            browser.select(tab)
            answer(describe(tab))

        case "text":
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            house(tab)
            tab.web.evaluateJavaScript("document.body ? document.body.innerText : ''") { value, error in
                MainActor.assumeIsolated {
                    if let error { answer(["error": error.localizedDescription]); return }
                    var text = (value as? String) ?? ""
                    var cut = false
                    if text.count > 120_000 { text = String(text.prefix(120_000)); cut = true }
                    answer(["text": text, "truncated": cut, "url": tab.address?.absoluteString ?? "", "title": tab.title])
                }
            }

        case "eval":
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            guard let js = request["js"] as? String else { answer(["error": "eval needs js"]); return }
            house(tab)
            // Fork (agent-world): `copper` runs it where Copper's own page scripts live (Fork/MCP/Frames.swift).
            guard request["copper"] as? Bool == true else {
                tab.web.evaluateJavaScript(js) { value, error in
                    MainActor.assumeIsolated {
                        if let error { answer(["error": error.localizedDescription]); return }
                        answer(["value": Bench.plain(value)])
                    }
                }
                return
            }
            tab.web.evaluateJavaScript(js, in: nil, in: .copper) { result in
                MainActor.assumeIsolated {
                    switch result {
                    case .success(let value): answer(["value": Bench.plain(value as? NSObject)])
                    case .failure(let error): answer(["error": error.localizedDescription])
                    }
                }
            }

        case "click", "type", "submit":
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            guard let selector = request["selector"] as? String else {
                answer(["error": "\(verb) needs a selector"])
                return
            }
            house(tab)
            let text = request["text"] as? String ?? ""
            tab.web.evaluateJavaScript(Bench.act(verb, selector: selector, text: text)) { value, error in
                MainActor.assumeIsolated {
                    if let error { answer(["error": error.localizedDescription]); return }
                    let said = (value as? String) ?? "?"
                    answer(said == "ok" ? ["ok": true] : ["error": said])
                }
            }

        case "shot":
            guard let tab = find(request, in: browser) else { answer(missing(request)); return }
            house(tab)
            let path = (request["path"] as? String)
                ?? NSTemporaryDirectory() + "search-bench-\(Bench.short(tab)).png"
            let width = request["width"] as? Double
            shoot(tab, to: URL(fileURLWithPath: path), width: width, answer)

        case "probe":
            // The state of the window itself, for the bug that is not in a
            // page: which panels are up, whether something modal has the
            // app, and every window the app owns.
            var out: [String: Any] = [
                "settings": browser.tuning,
                "settingsPage": browser.settingsPage.rawValue,
                "active": browser.activeID.flatMap { id in browser.tabs.first { $0.id == id }.map(Bench.short) } ?? "",
                "welcome": browser.welcoming,
                "passwords": browser.managing,
                "history": browser.recalling,
                "downloads": browser.hoarding || Downloads.shared.showsDoor(in: browser), // Fork (uiflows r4): the popover too
                "bookmarks": browser.bookmarking,
                "field": browser.editing,
                // Fork (new-tab-launcher): the ⌘T card, its question, and its rows.
                "launching": browser.launching,
                "summoning": browser.summoning,
                "typed": browser.typed,
                "picked": browser.picked ?? -1,
                "offers": browser.offers.map(\.key),
                "tabCount": browser.tabs.count,
                "suggesting": browser.suggesting != nil,
                "offering": browser.offering != nil,
                "modal": NSApp.modalWindow.map { "\(type(of: $0)) “\($0.title)”" } ?? "",
                "look": browser.prefs.look.rawValue,
                "appearance": NSApp.appearance?.name.rawValue ?? "system",
                "key": NSApp.keyWindow.map { "\(type(of: $0)) “\($0.title)”" } ?? "",
                "announcement": browser.announcement ?? "",
                "completion": browser.ending ?? "",
            ]
            out["windows"] = NSApp.windows.map { window -> [String: Any] in
                [
                    "kind": "\(type(of: window))",
                    "title": window.title,
                    "visible": window.isVisible,
                    "level": window.level.rawValue,
                    "frame": [Int(window.frame.minX), Int(window.frame.minY), Int(window.frame.width), Int(window.frame.height)],
                ]
            }
            if let window = Links.window { out["lights"] = Bench.lights(of: window) }
            // Fork (ardia layout): the column's side and sizes, where the column and the page area are (global points).
            let rows = SideDrag.of(browser).rows
            let box = { (r: CGRect) in [Int(r.minX.rounded()), Int(r.minY.rounded()), Int(r.width.rounded()), Int(r.height.rounded())] }
            out["layout"] = ["side": browser.prefs.sideRight ? "right" : "left", "size": browser.prefs.interfaceSize.rawValue, "frame": browser.prefs.pageFrame.rawValue,
                             "column": box(SpaceSlide.shared.column(in: browser)), "stage": box(SplitDrop.shared.stages[ObjectIdentifier(browser)] ?? .zero),
                             "window": Links.window.map { [Int($0.frame.width), Int($0.frame.height)] } ?? [],
                             "rows": Dictionary(uniqueKeysWithValues: rows.map { (String($0.key.uuidString.prefix(8)).lowercased(), Double(($0.value.midY * 10).rounded() / 10)) }),
                             "row": Double(SideBar.row)] as [String: Any] // rows: each loose row's centre, as a drag reads it
            out["keysQuieted"] = PageView.quieted
            // Who has the keyboard, and the last link click WebKit reported
            // (its button number and modifiers) — for the mouse-button work. (Fork)
            out["firstResponder"] = Links.window?.firstResponder.map { "\(type(of: $0))" } ?? ""
            // Fork (developer-shortcuts): what a field with the keyboard
            // actually shows, and where its caret is — for Tab completion.
            if let editor = Links.window?.firstResponder as? NSTextView {
                out["editorText"] = editor.string
                out["editorSelection"] = [editor.selectedRange().location, editor.selectedRange().length]
            }
            out["lastLinkClick"] = MouseButtons.lastLinkClick
            out["panes"] = ["agent": Agent.shared.open, "jev": Drive.shared.paneOpen, "split": Split.shared.on]
            // The column folded away, out for a look, and the lights with it (see Fold.swift).
            out["folded"] = browser.folded
            // Fork (sheer): the setting, whether this window's ground is glass, and the window's own state.
            out["sheer"] = ["chosen": browser.prefs.sheer, "on": Sheer.shared.on(in: browser), "refused": Sheer.shared.refused,
                            "opaque": Windows.window(of: browser)?.isOpaque ?? true,
                            "glazed": Windows.window(of: browser).map(Sheer.glazed) ?? false,
                            "fullScreen": Windows.window(of: browser).map { $0.styleMask.contains(.fullScreen) } ?? false]
            out["peeking"] = browser.peeking
            out["lightsHidden"] = Fold.titlebar?.isHidden ?? false
            out["recent"] = Recent.shared.order.compactMap { id in
                browser.tabs.first { $0.id == id }.map { Bench.short($0) }
            }
            out["walking"] = Recent.shared.walking
            out["renaming"] = TabRenaming.shared.target(in: browser).flatMap { id in browser.tabs.first { $0.id == id }.map(Bench.short) } ?? "" // Fork (tab-names)
            out["stripShowing"] = Recent.shared.showing
            answer(out)

        case "key":
            // Keys pressed on a tab, as real key events handed to its view —
            // for what the page does with them, and what comes back unused.
            // Only on a SEARCH_PROBE run: it types into a page.
            guard Store.testing else { answer(["error": "key only works on a --test run — it would type into your page"]); return }
            guard let tab = find(request, in: browser), let text = request["text"] as? String else { answer(missing(request)); return }
            house(tab)
            let view = tab.web
            // Through the app (`--app`): the key goes in at NSApp.sendEvent, so
            // the app's own key monitor sees it first, as a real press would
            // be seen — and whoever has the keyboard keeps it (`bench select`
            // puts it in the page; `bench ui focus none` on the window). (Fork)
            let viaApp = request["via"] as? String == "app"
            if !viaApp { view.window?.makeFirstResponder(view) }
            let before = PageView.quieted
            let lineKeysBefore = LineKeys.quieted
            let pageFirstBefore = (PageFirst.offered, PageFirst.returned)
            // What WebKit sends back through the app because the page didn't
            // use it: a key press seen here again after it was handed over.
            var pressed: [NSEvent] = []
            var resent = 0
            // Through the app, every press is seen here once on its way in;
            // only a second sighting is the page handing it back.
            var seen: [Int] = []
            let watch = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                if let i = pressed.firstIndex(where: { PageView.same($0, event) }) {
                    seen[i] += 1
                    if seen[i] > (viaApp ? 1 : 0) { resent += 1 }
                }
                return event
            }
            // ⌘, ⇧, ⌥ and ⌃ in the text hold for the key after them; ⇥ is
            // Tab, ← → are arrows, and ⎋ is Escape. Control is also a real
            // modifier event so the app can commit an MRU walk on release.
            func sendFlags(_ flags: NSEvent.ModifierFlags) {
                guard viaApp,
                      let event = NSEvent.keyEvent(
                        with: .flagsChanged, location: .zero, modifierFlags: flags,
                        timestamp: ProcessInfo.processInfo.systemUptime,
                        windowNumber: view.window?.windowNumber ?? 0, context: nil,
                        characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: 59
                      )
                else { return }
                NSApp.sendEvent(event)
            }
            if text == "⌃release" {
                sendFlags([])
                heldControl = false
            } else {
                let hold = request["hold"] as? Bool ?? false
                var holding: NSEvent.ModifierFlags = heldControl ? [.control] : []
                for character in text {
                    if character == "\u{2318}" { holding.insert(.command); continue }
                    if character == "\u{21E7}" { holding.insert(.shift); continue }
                    if character == "\u{2325}" { holding.insert(.option); continue }
                    if character == "\u{2303}" { holding.insert(.control); continue }
                    // Fork (new-tab-launcher): ↑ ↓ and ↩ as well, for walking a list.
                    let arrows: [Character: (UInt16, String)] = [
                        "\u{2190}": (123, "\u{F702}"), "\u{2192}": (124, "\u{F703}"), "\u{238B}": (53, "\u{1B}"),
                        "\u{2191}": (126, "\u{F700}"), "\u{2193}": (125, "\u{F701}"), "\u{21A9}": (36, "\r"),
                    ]
                    let arrow = arrows[character]?.0
                    let tab = character == "\u{21E5}"
                    let chars = tab ? "\t" : arrows[character]?.1 ?? String(character)
                    let flags = holding
                    if flags.contains(.control), !heldControl {
                        sendFlags(.control)
                        heldControl = true
                    }
                    holding = heldControl ? [.control] : []
                    for type in [NSEvent.EventType.keyDown, .keyUp] {
                        guard let event = NSEvent.keyEvent(
                            with: type, location: .zero, modifierFlags: flags,
                            timestamp: ProcessInfo.processInfo.systemUptime,
                            windowNumber: view.window?.windowNumber ?? 0, context: nil,
                            characters: chars, charactersIgnoringModifiers: chars,
                            isARepeat: false, keyCode: tab ? 48 : arrow ?? Bench.keyCode(for: character)
                        ) else { continue }
                        if type == .keyDown { pressed.append(event); seen.append(0) }
                        if viaApp { NSApp.sendEvent(event) }
                        else if type == .keyDown { view.keyDown(with: event) } else { view.keyUp(with: event) }
                    }
                    if !hold, heldControl {
                        sendFlags([])
                        heldControl = false
                    }
                    holding = []
                }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                if let watch { NSEvent.removeMonitor(watch) }
                let responder = view.window?.firstResponder.map { "\(type(of: $0))" } ?? ""
                answer(["typed": text, "sentBackUnused": resent, "quieted": PageView.quieted - before, "via": viaApp ? "app" : "view",
                        "lineKeysQuieted": LineKeys.quieted - lineKeysBefore,
                        "pageFirstOffered": PageFirst.offered - pageFirstBefore.0,
                        "pageFirstReturned": PageFirst.returned - pageFirstBefore.1,
                        "firstResponder": responder, "url": tab.address?.absoluteString ?? ""])
            }

        case "resize":
            // The window taken to another size in steps, a frame apart, the
            // way a hand drags its corner — for what that does to the title
            // bar. It moves the window, so only on a SEARCH_PROBE run.
            guard Store.testing else {
                answer(["error": "resize only works on a --test run — it would move your window"])
                return
            }
            guard let window = Links.window,
                  let width = request["width"] as? Double, let height = request["height"] as? Double
            else { answer(["error": "resize needs a width and a height"]); return }
            let steps = max(1, request["steps"] as? Int ?? 12)
            let from = window.frame
            func step(_ n: Int) {
                let t = CGFloat(n) / CGFloat(steps)
                var frame = from
                frame.size.width = from.width + (CGFloat(width) - from.width) * t
                frame.size.height = from.height + (CGFloat(height) - from.height) * t
                frame.origin.y = from.maxY - frame.height
                window.setFrame(frame, display: true)
                if n < steps {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.016) { step(n + 1) }
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                        answer(["size": [Int(window.frame.width), Int(window.frame.height)], "lights": Bench.lights(of: window)])
                    }
                }
            }
            step(1)

        case "ui":
            // Open or close the app's own panels, to reproduce what a person
            // did without a person.
            if let on = request["settings"] as? Bool { browser.tuning = on }
            if let on = request["passwords"] as? Bool { browser.managing = on }
            if let on = request["welcome"] as? Bool { Headless.benchWelcome = on; browser.welcoming = on } // Fork (bench-hooks)
            if let page = (request["welcomepage"] as? String).flatMap(Int.init) { // Fork (ardia polish): the panel on page N
                Headless.benchWelcome = true
                Headless.benchWelcomePage = page
                browser.welcoming = false
                DispatchQueue.main.async { browser.welcoming = true }
            }
            if let on = request["history"] as? Bool { browser.recalling = on }
            // Fork (uiflows r4): as ⌘⇧J opens it — the popover from the glyph where there is one.
            if let on = request["downloads"] as? Bool {
                if on { browser.showDownloads() } else { browser.hoarding = false; Downloads.shared.popoverOpen = false }
            }
            if let on = request["bookmarks"] as? Bool { browser.bookmarking = on }
            if let on = request["hidden"] as? Bool { browser.reviewing = on }
            if let look = (request["look"] as? String).flatMap(Look.init) { browser.prefs.look = look }
            if let switching = (request["tabswitch"] as? String).flatMap(TabSwitching.init) {
                browser.prefs.tabSwitching = switching
            }
            if let page = (request["page"] as? String).flatMap(SettingsPanel.Page.init(rawValue:)) {
                browser.tuning = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
                    browser.settingsPage = page
                    Store.settings.set(page.rawValue, forKey: "settings.page")
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { browser.tuning = true }
                }
            }
            if let on = request["sidebar"] as? Bool { browser.prefs.sidebar = on }
            // Fork (ardia layout): `ui side left|right`, `ui size small|default|large`, `ui frame none|thin|default`.
            if let side = request["side"] as? String { browser.prefs.sideRight = side == "right" }
            if let size = request["size"] as? String { browser.prefs.interfaceSize = InterfaceSize(rawValue: size == "default" ? "standard" : size) ?? .standard }
            if let frame = request["frame"] as? String { browser.prefs.pageFrame = PageFrameSize(rawValue: frame == "default" ? "standard" : frame) ?? .standard }
            if let on = request["folded"] as? Bool { browser.folded = on }
            if let on = request["sheer"] as? Bool { browser.prefs.sheer = on } // Fork (sheer)
            // `ui fullscreen on|off`: the window into or out of full screen, as the green light does. (Fork: sheer)
            if let on = request["fullscreen"] as? Bool, let window = Windows.window(of: browser),
               window.styleMask.contains(.fullScreen) != on { window.toggleFullScreen(nil) }
            if let on = request["peek"] as? Bool { browser.peeking = on }
            // `ui focus none`: the keyboard to the window itself, as after a
            // click on the column — for keys whose meaning depends on who has
            // it. (Fork)
            if request["focus"] as? String == "none" { Links.window?.makeFirstResponder(nil) }
            // `ui width N`: the column's width, for a look at it narrow and wide. (Fork)
            if let width = request["width"] as? Double { browser.prefs.sideWidth = min(Metrics.sideMax, max(Metrics.sideMin, CGFloat(width))) }
            if #available(macOS 15.4, *), let on = request["extensions"] as? Bool { Extensions.shared.menuOpen = on }
            // `ui addressHover on`: the address pill as under the pointer. (Fork)
            if let on = request["addressHover"] as? Bool { SideAddressHover.shared.forced = on }
            // `ui clearHover on`: make the hover-only Clear affordance visible
            // for deterministic screenshots in a probe world.
            if let on = request["clearHover"] as? Bool { ClearTabsDividerHover.shared.forced = on }
            answer(["ok": true])

        case "extensions", "ext-add", "ext-folder", "ext-press", "ext-remove", "ext-reload", "ext-page", "ext-popup", "ext-menu", "ext-pin", "ext-shot", "ext-answer", "ext-enable", "ext-worker":
            guard #available(macOS 15.4, *) else {
                answer(["error": "extensions need macOS 15.4"])
                return
            }
            extensionCommand(verb, request, browser: browser, answer)

        default:
            answer(["error": "unknown command “\(verb)”", "commands": [
                "tabs", "open", "pin", "unpin", "reorder", "go", "close", "wait", "sleep", "select", "text", "eval", "click", "type", "submit", "shot", "probe", "key", "hardreload", "inspect", "ui", "flow", "history", "passkeys", "downloads",
            ]])
        }
    }

    /// Extensions, from the shell. Installing asks as it always does, except
    /// in a test run given `yes` — a real browser can't be made to skip it.
    @available(macOS 15.4, *)
    private func extensionCommand(_ verb: String, _ request: [String: Any], browser: Browser, _ answer: @escaping ([String: Any]) -> Void) {
        let extensions = Extensions.shared
        let skip = Store.testing && (request["yes"] as? Bool ?? false)
        switch verb {
        case "extensions":
            answer(["busy": extensions.busy ?? "", "extensions": extensions.installed.map { item -> [String: Any] in
                let context = extensions.context(item.id) // Fork (ardia profiles): the page in front's profile's first
                let action = context?.action(for: Extensions.front.activeAdapter)
                return [
                    "id": item.id, "name": item.name, "version": item.version, "enabled": item.enabled,
                    "loaded": context != nil,
                    "profiles": item.profiles ?? ["*"], "runs": Extensions.every.filter { $0.contexts[item.id] != nil }.map { Profiles.key($0.profile) }.sorted(),
                    "base": context?.baseURL.absoluteString ?? "",
                    "errors": (context?.errors ?? []).map { error in
                        let e = error as NSError
                        let under = (e.userInfo[NSUnderlyingErrorKey] as? NSError).map { " ← \($0.localizedDescription) \($0.userInfo)" } ?? ""
                        return e.localizedDescription + under + (e.userInfo.isEmpty ? "" : " \(e.userInfo.filter { $0.key != NSLocalizedDescriptionKey && $0.key != NSUnderlyingErrorKey })")
                    },
                    "reported": extensions.errors[item.id] ?? [],
                    "hosts": NativeKeepAlive.counts[item.id] ?? 0, // Fork (native-keepalive)
                    "background": context.flatMap { ExtensionWorker.view(of: $0) } != nil, // Fork (extension-worker): up, not unloaded
                    "action": action?.label ?? "", "badge": action?.badgeText ?? "",
                    "popup": action?.presentsPopup ?? false,
                    "pinned": item.pinned ?? false, "source": item.source ?? "",
                    // Fork (extension-popup-windows): the popup windows it has up, by address.
                    "windows": ExtensionPopupWindow.open.filter { $0.extensionID == item.id }.map { $0.web?.url?.absoluteString ?? "" },
                ]
            }])
        case "ext-add":
            guard let text = request["id"] as? String else { answer(["error": "ext-add needs an id or link"]); return }
            extensions.install(from: text, confirm: !skip)
            answer(["started": true])
        case "ext-folder":
            guard let path = request["path"] as? String else { answer(["error": "ext-folder needs a path"]); return }
            extensions.installFolder(at: URL(fileURLWithPath: path), confirm: !skip)
            answer(["started": true])
        case "ext-press":
            guard let id = request["id"] as? String else { answer(["error": "ext-press needs an id"]); return }
            extensions.press(id)
            answer(["pressed": true])
        case "ext-enable":
            guard let id = request["id"] as? String else { answer(["error": "ext-enable needs an id"]); return }
            extensions.setEnabled(id, request["on"] as? Bool ?? true)
            answer(["enabled": extensions.installed.first(where: { $0.id == id })?.enabled ?? false]) // Fork (extension-compatibility): what it is, not what was asked
        case "ext-answer":
            // In a test run: answer every extension's question yes or no
            // without asking, or go back to asking.
            guard Store.testing else { answer(["error": "only in a test run"]); return }
            switch request["answer"] as? String {
            case "yes": extensions.answerForTests = true
            case "no": extensions.answerForTests = false
            default: extensions.answerForTests = nil
            }
            answer(["answer": request["answer"] as? String ?? "ask", "asked": extensions.asked])
        case "ext-shot":
            // A picture of the extension's popup, while it is open.
            // Fork (extension-popup-windows): its newest popup window first, while one is up.
            guard let id = request["id"] as? String,
                  let web = ExtensionPopupWindow.view(for: id) ?? (ExtensionPopup.shared.extensionID == id ? ExtensionPopup.shared.view : nil),
                  let path = request["path"] as? String
            else { answer(["error": "no popup open for that extension"]); return }
            shoot(web, to: URL(fileURLWithPath: path), width: nil, answer)
        case "ext-menu":
            // The list behind the puzzle button, as a picture.
            guard let path = request["path"] as? String, let data = extensionMenuPicture()?.representation(using: .png, properties: [:]) else {
                answer(["error": "ext-menu needs a path"])
                return
            }
            do { try data.write(to: URL(fileURLWithPath: path)); answer(["saved": path]) }
            catch { answer(["error": error.localizedDescription]) }
        case "ext-pin":
            guard let id = request["id"] as? String else { answer(["error": "ext-pin needs an id"]); return }
            extensions.setPinned(id, request["on"] as? Bool ?? true)
            answer(["pinned": request["on"] as? Bool ?? true])
        case "ext-reload":
            guard let id = request["id"] as? String else { answer(["error": "ext-reload needs an id"]); return }
            extensions.reload(id)
            answer(["reloading": true])
        case "ext-remove":
            guard let id = request["id"] as? String else { answer(["error": "ext-remove needs an id"]); return }
            extensions.remove(id)
            answer(["removed": true])
        case "ext-popup":
            // JavaScript in the extension's popup, while it is open.
            // Fork (extension-popup-windows): its newest popup window first, while one is up.
            guard let id = request["id"] as? String,
                  let web = ExtensionPopupWindow.view(for: id) ?? (ExtensionPopup.shared.extensionID == id ? ExtensionPopup.shared.view : nil)
            else { answer(["error": "no popup open for that extension"]); return }
            web.evaluateJavaScript(request["js"] as? String ?? "document.title") { value, error in
                MainActor.assumeIsolated {
                    if let error { answer(["error": error.localizedDescription]); return }
                    answer(["value": Bench.plain(value)])
                }
            }
        case "ext-worker":
            // Fork (extension-worker): JavaScript in its background worker — Fork/ExtensionWorker.swift.
            ExtensionWorker.bench(request, answer)
        case "ext-page":
            // One of the extension's own pages in a bench tab, where `eval`
            // runs with the extension's APIs.
            guard let id = request["id"] as? String, let context = extensions.context(id) else {
                answer(["error": "no such extension loaded"])
                return
            }
            let path = (request["path"] as? String ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
            let tab = browser.benchOpen(context.baseURL.appendingPathComponent(path))
            house(tab)
            answer(describe(tab))
        default:
            answer(["error": "unknown"])
        }
    }

    private func find(_ request: [String: Any], in browser: Browser) -> Tab? {
        guard let ref = (request["id"] as? String)?.lowercased(), !ref.isEmpty else { return nil }
        return browser.tabs.first { $0.id.uuidString.lowercased().hasPrefix(ref) }
            // Fork: windows — a tab in a ⌘N window answers to its id too.
            ?? Windows.all.flatMap(\.tabs).first { $0.id.uuidString.lowercased().hasPrefix(ref) }
    }

    private func missing(_ request: [String: Any]) -> [String: Any] {
        ["error": "no tab “\(request["id"] as? String ?? "")” — see tabs"]
    }

    private func describe(_ tab: Tab) -> [String: Any] {
        [
            "id": Bench.short(tab),
            "url": tab.address?.absoluteString ?? "",
            "title": tab.title,
            "name": tab.customName ?? "", // Fork (tab-names)
            "loading": tab.loading,
            "hollow": tab.hollow,
            "view": tab.built?.url?.absoluteString ?? "",
            "bench": tab.bench,
            "active": tab.id == browser?.activeID,
            "pin": tab.pin ?? "",
            "space": Spaces.shared.spaceID(of: tab)?.uuidString ?? "",
            "asleep": tab.asleep,
        ]
    }

    static func short(_ tab: Tab) -> String {
        String(tab.id.uuidString.prefix(8)).lowercased()
    }

    /// Once the page has stopped loading, or the time is up.
    private func wait(for tab: Tab, until limit: Date, _ answer: @escaping ([String: Any]) -> Void) {
        if !tab.loading, tab.address != nil, tab.failure == nil || true {
            // A beat for the document's own scripts to settle.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self else { return }
                var out = describe(tab)
                if let failure = tab.failure { out["failure"] = failure }
                answer(out)
            }
            return
        }
        guard Date() < limit else {
            var out = describe(tab)
            out["timeout"] = true
            answer(out)
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
            self?.wait(for: tab, until: limit, answer)
        }
    }

    // MARK: - the room off screen

    private var room: NSWindow?

    /// A page nobody is looking at has to be somewhere to be laid out at all.
    /// The stage takes it back the moment you pick its tab, and it comes
    /// here again when the bench next needs it.
    private func house(_ tab: Tab) {
        guard tab.bench, tab.web.window == nil else { return }
        let window = room ?? makeRoom()
        tab.web.frame = window.contentView?.bounds ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        tab.web.autoresizingMask = [.width, .height]
        window.contentView?.addSubview(tab.web)
    }

    private func makeRoom() -> NSWindow {
        // Off every screen, and never key or main: it exists so that a web
        // view has a window, and for nothing else.
        let window = NSWindow(
            contentRect: NSRect(x: -20000, y: -20000, width: 1280, height: 800),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.transient, .ignoresCycle, .stationary]
        window.level = NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue - 1)
        window.hasShadow = false
        window.orderBack(nil)
        room = window
        return window
    }

    private func shoot(_ tab: Tab, to file: URL, width: Double?, _ answer: @escaping ([String: Any]) -> Void) {
        shoot(tab.web, to: file, width: width, answer)
    }

    private func shoot(_ web: WKWebView, to file: URL, width: Double?, _ answer: @escaping ([String: Any]) -> Void) {
        let shot = WKSnapshotConfiguration()
        shot.afterScreenUpdates = true
        if let width { shot.snapshotWidth = NSNumber(value: width) }
        web.takeSnapshot(with: shot) { image, error in
            MainActor.assumeIsolated {
                guard let image, let tiff = image.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:])
                else {
                    answer(["error": error?.localizedDescription ?? "no picture"])
                    return
                }
                do {
                    try png.write(to: file)
                    answer(["path": file.path, "width": rep.pixelsWide, "height": rep.pixelsHigh])
                } catch {
                    answer(["error": error.localizedDescription])
                }
            }
        }
    }

    // MARK: - page-side helpers

    /// A JavaScript value the way JSON can carry it.
    static func plain(_ value: Any?) -> Any {
        guard let value else { return NSNull() }
        if JSONSerialization.isValidJSONObject(["v": value]) { return value }
        return String(describing: value)
    }

    /// Click, type into, or submit the element a selector names. Typing goes
    /// through the field's own setter and fires the events a keystroke
    /// would, the same as the password filler, so frameworks notice.
    private static func act(_ verb: String, selector: String, text: String) -> String {
        let sel = (try? JSONSerialization.data(withJSONObject: [selector])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        let txt = (try? JSONSerialization.data(withJSONObject: [text])).flatMap { String(data: $0, encoding: .utf8) }.map { String($0.dropFirst().dropLast()) } ?? "\"\""
        return """
        (function () {
          var el = document.querySelector(\(sel));
          if (!el) return 'nothing matches ' + \(sel);
          if (el.scrollIntoView) el.scrollIntoView({ block: 'center', inline: 'nearest' });
          var verb = '\(verb)';
          if (verb === 'click') { el.focus && el.focus(); el.click(); return 'ok'; }
          if (verb === 'submit') {
            var form = el.tagName === 'FORM' ? el : el.form || el.closest('form');
            if (!form) return 'no form around ' + \(sel);
            if (form.requestSubmit) form.requestSubmit(); else form.submit();
            return 'ok';
          }
          el.focus && el.focus();
          var value = \(txt);
          if (el.isContentEditable) {
            el.textContent = value;
            el.dispatchEvent(new InputEvent('input', { bubbles: true, data: value, inputType: 'insertText' }));
            return 'ok';
          }
          var proto = el.tagName === 'TEXTAREA' ? window.HTMLTextAreaElement.prototype : window.HTMLInputElement.prototype;
          var setter = Object.getOwnPropertyDescriptor(proto, 'value');
          if (setter && setter.set) setter.set.call(el, value); else el.value = value;
          el.dispatchEvent(new Event('input', { bubbles: true }));
          el.dispatchEvent(new Event('change', { bubbles: true }));
          return 'ok';
        })();
        """
    }
}
