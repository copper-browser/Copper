import AppKit
import CryptoKit
import SwiftUI

// Right-click actions you write yourself (Settings › General › Right-click
// actions). Each is a title and a shell command; the page's right-click menu
// lists them at its end, and picking one runs the command with what was
// right-clicked — the link, the selected text, the image or video, the page —
// as JSON on stdin and as COPPER_* variables. They are kept with the other
// settings and travel with them through Copper Cloud (CloudSettingsKeys), so
// every Mac on the account gets the same menu. None ships with the app.
// A command this Mac hasn't approved (it came from another Mac, or changed
// since) asks once first, showing it; approvals stay on this Mac.

struct ContextAction: Codable, Equatable, Identifiable {
    var id = UUID()
    var title = ""
    var command = ""
}

@MainActor
final class ContextActions: ObservableObject {
    static let shared = ContextActions()
    static let key = "menu.actions"
    /// The commands this Mac said yes to, by hash. Never synced: not in CloudSettingsKeys.
    static let approvedKey = "menu.actions.approved"

    @Published var all: [ContextAction] {
        didSet {
            // Settings' fields can type past what decode takes back; kept as typed, the next launch would lose them all.
            let clean = Self.clean(all)
            if clean != all { all = clean }
            if all != oldValue { Store.settings.set(Self.encode(all), forKey: Self.key) }
        }
    }
    /// The last thing run, for Settings and the bench.
    @Published private(set) var last: Ran?

    struct Ran: Equatable {
        var title: String
        var status: Int32
        var output: String
    }

    private init() {
        all = Self.decode(Store.settings.string(forKey: Self.key) ?? "[]") ?? []
    }

    // MARK: - the stored and synced form

    nonisolated static func clean(_ list: [ContextAction]) -> [ContextAction] {
        list.prefix(20).map { action in
            var action = action
            action.title = fit(action.title.replacingOccurrences(of: "\n", with: " "), 80, bytes: 320)
            action.command = fit(action.command, 2_000, bytes: 2_000)
            return action
        }
    }

    /// At most `count` characters and `bytes` of UTF-8: decode counts both.
    nonisolated static func fit(_ text: String, _ count: Int, bytes: Int) -> String {
        var out = String(text.prefix(count))
        while out.utf8.count > bytes { out.removeLast() }
        return out
    }

    nonisolated static func encode(_ list: [ContextAction]) -> String {
        let coder = JSONEncoder()
        coder.outputFormatting = [.sortedKeys]
        return (try? coder.encode(list)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
    }

    /// Nil for anything that isn't a list of sane actions: this also reads
    /// what another Mac sent, so a malformed or oversized one is refused whole.
    nonisolated static func decode(_ text: String) -> [ContextAction]? {
        guard text.utf8.count <= 300_000, // 20 of the longest, every character escaped
              let list = try? JSONDecoder().decode([ContextAction].self, from: Data(text.utf8)),
              list.count <= 20,
              list.allSatisfy({ $0.title.count <= 80 && $0.title.utf8.count <= 320 && !$0.title.contains("\n") && $0.command.count <= 2_000 && $0.command.utf8.count <= 2_000 })
        else { return nil }
        return list
    }

    // MARK: - approval, per Mac

    nonisolated static func digest(_ command: String) -> String {
        SHA256.hash(data: Data(command.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// `approved` plus `command`, less any no action here still runs (so it can't grow).
    nonisolated static func approving(_ command: String, in approved: Set<String>, keeping commands: [String]) -> Set<String> {
        approved.intersection(commands.map(digest)).union([digest(command)])
    }

    var approved: Set<String> { Set(Store.settings.stringArray(forKey: Self.approvedKey) ?? []) }

    func isApproved(_ command: String) -> Bool { approved.contains(Self.digest(command)) }

    /// Typed here (Settings, the bench) or said yes to in the sheet.
    func approve(_ command: String) {
        Store.settings.set(Array(Self.approving(command, in: approved, keeping: all.map(\.command))).sorted(), forKey: Self.approvedKey)
    }

    /// The command as the sheet shows it: invisible and direction-changing characters spelled out, so it reads as what runs.
    nonisolated static func shown(_ command: String) -> String {
        command.unicodeScalars.map { c in
            let hidden = (c.properties.generalCategory == .format || c.properties.generalCategory == .control) && c != "\n" && c != "\t"
            return hidden ? String(format: "\\u{%04X}", c.value) : String(c)
        }.joined()
    }

    /// Runs `go` now if this Mac approved the command, else after a yes to a sheet showing it.
    func confirm(_ action: ContextAction, on window: NSWindow?, go: @escaping () -> Void) {
        guard !isApproved(action.command) else { return go() }
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Run “\(action.title)”?"
        alert.informativeText = "This command came from another Mac on your account, or changed since this Mac last ran it. It runs in your shell:\n\n\(Self.shown(action.command))"
        alert.addButton(withTitle: "Run")
        alert.addButton(withTitle: "Cancel")
        TestConfirm.present(alert, kind: "actions.run", window: window) { response in
            guard response == .alertFirstButtonReturn else { return }
            self.approve(action.command)
            go()
        }
    }

    // MARK: - what was right-clicked

    /// What the page's contextmenu listener saw last (ImageRelay.watch), and when.
    static var clicked: (info: [String: String], at: TimeInterval, view: WeakView) = ([:], 0, WeakView())

    struct WeakView { weak var view: NSView? }

    static func note(_ body: [String: Any], from view: NSView?) {
        var info: [String: String] = [:]
        for key in ["link", "sel", "src", "media"] {
            if let value = body[key] as? String, !value.isEmpty { info[key] = value }
        }
        clicked = (info, ProcessInfo.processInfo.systemUptime, WeakView(view: view))
    }

    /// What a command is handed: the clicked thing's own fields, the page,
    /// and this Mac. `what` is the one thing it was on, most specific first.
    nonisolated static func payload(_ info: [String: String], url: String, title: String, device: String, action: String) -> [String: String] {
        var out = ["url": url, "title": title, "device": device, "action": action]
        if let v = info["link"] { out["link"] = v }
        if let v = info["sel"] { out["text"] = String(v.prefix(5_000)) }
        if let v = info["src"] { out["image"] = v }
        if let v = info["media"] { out["media"] = v }
        let kinds = [("text", "text"), ("image", "image"), ("media", "media"), ("link", "link")]
        let kind = kinds.first { out[$0.0] != nil }?.1 ?? "page"
        out["kind"] = kind
        out["what"] = kind == "page" ? url : out[kind]
        return out
    }

    // MARK: - the menu

    /// The actions, at the end of a right-click menu shown on `view`.
    static func add(to menu: NSMenu, from view: NSView) {
        let list = shared.all.filter { !$0.title.isEmpty && !$0.command.isEmpty }
        guard !list.isEmpty,
              let browser = Windows.all.first(where: { $0.tabs.contains { $0.built === view } }),
              let tab = browser.tabs.first(where: { $0.built === view })
        else { return }
        // A click whose listener didn't answer just now was on nothing in particular.
        let info = clicked.view.view === view && ProcessInfo.processInfo.systemUptime - clicked.at < 2 ? clicked.info : [:]
        let url = tab.address?.absoluteString ?? "", title = tab.title
        menu.addItem(.separator())
        for action in list {
            menu.addItem(ActionItem(action.title) {
                shared.confirm(action, on: Windows.window(of: browser) ?? view.window) {
                    shared.run(action, payload(info, url: url, title: title, device: Cloud.shared.deviceName, action: action.title)) { ran in
                        browser.announce(ran.status == 0 ? "\(action.title): done" : "\(action.title) failed: \(ran.output.isEmpty ? "exit \(ran.status)" : ran.output)")
                    }
                }
            })
        }
    }

    // MARK: - running one

    /// The command in a login shell (so ~/bin and Homebrew are on its PATH),
    /// off the main thread, given a minute.
    func run(_ action: ContextAction, _ payload: [String: String], done: @escaping (Ran) -> Void = { _ in }) {
        let json = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{}".utf8)
        var env = ProcessInfo.processInfo.environment
        for (key, value) in payload { env["COPPER_" + key.uppercased()] = value }
        DispatchQueue.global(qos: .userInitiated).async {
            let ran = Self.shell(action.command, stdin: json, env: env, title: action.title)
            DispatchQueue.main.async {
                self.last = ran
                done(ran)
            }
        }
    }

    nonisolated static func shell(_ command: String, stdin: Data, env: [String: String], title: String) -> Ran {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/zsh")
        task.arguments = ["-lc", command]
        task.environment = env
        let input = Pipe(), output = Pipe()
        task.standardInput = input
        task.standardOutput = output
        task.standardError = output
        // A command that never reads its stdin must not take Copper down with SIGPIPE.
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        do { try task.run() } catch { return Ran(title: title, status: -1, output: error.localizedDescription) }
        // Fed beside the read below, so a command that talks before it listens can't wedge both ends.
        DispatchQueue.global(qos: .utility).async {
            try? input.fileHandleForWriting.write(contentsOf: stdin)
            try? input.fileHandleForWriting.close()
        }
        // Read on a thread of its own, kept to the last 64 KB (only the last line is shown).
        // Something the command left running can hold the pipe open after it exits: the
        // reader gets a second, then stops at its next chunk, and closing the pipe ends a writer.
        let tail = OutputTail()
        let read = DispatchSemaphore(value: 0)
        DispatchQueue.global(qos: .utility).async {
            let fd = output.fileHandleForReading.fileDescriptor // `output` held here, so the descriptor stays open
            var buffer = [UInt8](repeating: 0, count: 16_384)
            var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            // Polled, so a descendant that holds the pipe and says nothing can't keep this thread.
            while !tail.stopped {
                let got = poll(&ready, 1, 200)
                if got == 0 || (got < 0 && errno == EINTR) { continue }
                guard got > 0 else { break }
                let n = Darwin.read(fd, &buffer, buffer.count)
                if n <= 0 || !tail.keep(Data(buffer[0..<n])) { break }
            }
            try? output.fileHandleForReading.close()
            read.signal()
        }
        // A minute, then asked to stop, then made to.
        let timer = DispatchWorkItem {
            guard task.isRunning else { return }
            task.terminate()
            let pid = task.processIdentifier
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) { if task.isRunning { kill(pid, SIGKILL) } }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 60, execute: timer)
        task.waitUntilExit()
        timer.cancel()
        if read.wait(timeout: .now() + 1) == .timedOut { tail.stop() }
        let text = String(decoding: tail.data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        // The last line is what a failure says; the toast has room for one.
        return Ran(title: title, status: task.terminationStatus, output: String((text.split(separator: "\n").last ?? "").prefix(200)))
    }

    // MARK: - bench

    /// `bench actions [list|add TITLE = COMMAND|remove N|run N [SELECTOR]]`.
    /// `run N SELECTOR` right-clicks the element in the page in front (a real
    /// contextmenu event, so the listener reads it as a hand's), builds the
    /// menu the way a right-click does and picks action N from it.
    static func bench(_ request: [String: Any], in browser: Browser, answer: @escaping ([String: Any]) -> Void) {
        let op = request["op"] as? String ?? "list"
        let arg = request["arg"] as? String ?? ""
        func list() -> [String: Any] {
            ["actions": shared.all.enumerated().map { ["n": $0.offset, "title": $0.element.title, "command": $0.element.command, "approved": shared.isApproved($0.element.command)] },
             "last": shared.last.map { ["title": $0.title, "status": Int($0.status), "output": $0.output] } ?? [:]]
        }
        switch op {
        case "list": answer(list())
        case "add":
            let parts = arg.components(separatedBy: " = ")
            guard parts.count >= 2 else { return answer(["error": "usage: actions add TITLE = COMMAND"]) }
            let next = shared.all + [ContextAction(title: parts[0], command: parts.dropFirst().joined(separator: " = "))]
            guard decode(encode(next)) != nil else { return answer(["error": "not a valid action"]) }
            shared.all = next
            shared.approve(next.last!.command)
            answer(list())
        case "remove":
            guard let n = Int(arg), shared.all.indices.contains(n) else { return answer(["error": "usage: actions remove N"]) }
            shared.all.remove(at: n)
            answer(list())
        case "run":
            let words = arg.split(separator: " ", maxSplits: 1).map(String.init)
            guard let n = words.first.flatMap(Int.init), shared.all.indices.contains(n) else { return answer(["error": "usage: actions run N [SELECTOR]"]) }
            guard let web = browser.active?.built else { return answer(["error": "no page in front"]) }
            let js = "var el = s ? document.querySelector(s) : document.body; if (!el) return false; el.dispatchEvent(new MouseEvent('contextmenu', {bubbles: true, cancelable: true, button: 2})); return true;"
            web.callAsyncJavaScript(js, arguments: ["s": words.count > 1 ? words[1] : ""], in: nil, in: .page) { result in
                let found = (try? result.get()) as? Bool ?? false
                Task { @MainActor in
                    // The listener's message lands after the event; give it a moment.
                    try? await Task.sleep(for: .milliseconds(300))
                    let menu = NSMenu()
                    add(to: menu, from: web)
                    let items = menu.items.compactMap { $0 as? ActionItem }
                    guard items.indices.contains(n) else { return answer(["error": "the menu has no action \(n)"]) }
                    shared.last = nil
                    items[n].fire()
                    // Not approved here yet: the sheet waits for `bench settings confirm answer Run|Cancel`.
                    if TestConfirm.waiting?.kind == "actions.run" { return answer(list().merging(["asking": TestConfirm.describe]) { $1 }) }
                    for _ in 0..<230 where shared.last == nil { try? await Task.sleep(for: .milliseconds(100)) }
                    var out = list()
                    out["found"] = found
                    out["clicked"] = clicked.info
                    out["said"] = browser.announcement ?? ""
                    answer(out)
                }
            }
        default: answer(["error": "actions list|add TITLE = COMMAND|remove N|run N [SELECTOR]"])
        }
    }
}

/// A command's output as it comes, the last 64 KB of it.
private final class OutputTail: @unchecked Sendable {
    private let lock = NSLock()
    private var kept = Data()

    private var isStopped = false

    /// False once nobody is listening any more.
    func keep(_ chunk: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !isStopped else { return false }
        kept.append(chunk)
        if kept.count > 65_536 { kept = kept.suffix(65_536) }
        return true
    }

    func stop() { lock.lock(); isStopped = true; lock.unlock() }

    var stopped: Bool { lock.lock(); defer { lock.unlock() }; return isStopped }

    var data: Data { lock.lock(); defer { lock.unlock() }; return kept }
}

/// A menu item that runs a closure.
private final class ActionItem: NSMenuItem {
    private let act: () -> Void

    init(_ title: String, act: @escaping () -> Void) {
        self.act = act
        super.init(title: title, action: #selector(fire), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc func fire() { act() }
}

// MARK: - Settings › General

struct ContextActionsSection: View {
    @ObservedObject private var actions = ContextActions.shared
    @Environment(\.settingsLook) private var settings

    var body: some View {
        SettingsSection("Right-click actions", note: "Each runs its command in your shell with what you right-clicked as JSON on stdin and COPPER_WHAT, COPPER_LINK, COPPER_TEXT, COPPER_URL, COPPER_TITLE… They sync with Settings to your other Macs, so keep keys and passwords out of them; one changed on another Mac asks here before it first runs.") {
            Line("Your actions", "At the end of the menu when you right-click a page") {
                Pill("Add Action") { actions.all.append(ContextAction()) }
            }
            .settingsAnchor("general.actions")
            ForEach($actions.all) { $action in
                Rule()
                HStack(spacing: 8) {
                    field("Title", "Send to Intake", $action.title).frame(width: 140)
                    // Typed here counts as approved on this Mac; a synced change asks before it runs.
                    field("Command", "~/bin/copper-to-intake", Binding(get: { action.command }, set: { new in
                        $action.command.wrappedValue = new
                        actions.approve($action.command.wrappedValue) // as stored, after clean
                    }), mono: true)
                    Button { actions.all.removeAll { $0.id == action.id } } label: {
                        Image(systemName: "xmark").font(.system(size: 11, weight: .medium)).foregroundStyle(Palette.muted)
                            .frame(width: 22, height: 22).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Remove \(action.title)")
                    .accessibilityLabel("Remove \(action.title)")
                }
                .padding(.horizontal, SettingsMetrics.lineInset(settings))
                .padding(.vertical, 10)
            }
            if let last = actions.last {
                Rule()
                Line("Last run", "\(last.title): " + (last.status == 0 ? "done" : "failed (\(last.status))") + (last.output.isEmpty ? "" : " — \(last.output)")) { EmptyView() }
            }
        }
    }

    private func field(_ label: String, _ example: String, _ text: Binding<String>, mono: Bool = false) -> some View {
        TextField("", text: text)
            .fieldExample(example, when: text.wrappedValue.isEmpty)
            .textFieldStyle(.plain)
            .font(.system(size: 12, design: mono ? .monospaced : .default))
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .settingsField()
            .accessibilityLabel(label)
    }
}
