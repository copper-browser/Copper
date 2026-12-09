import ImageIO
import SwiftUI
import WebKit

// One web view per tab, kept alive for as long as the tab is. Switching tabs
// takes the old view out of the window and puts the new one in — the page does
// not reload, does not lose its scroll position, and does not forget what you
// typed into it. That is the whole trick behind switching feeling instant.
//
// Kept alive, that is, while it is worth what it costs. A tab nobody has
// looked at for half an hour gives its view back (see `sleep(picture:)`) and
// keeps what it takes to come back exactly where it was.

enum Web {
    /// Fork (navperf): one process pool for every tab. A configuration left
    /// alone makes a pool of its own (WebKit 27 still does, whatever the
    /// deprecation note says), and each new pool cost a new tab ~40 ms of
    /// main thread before its request left — the pool built, every installed
    /// font listed again for its first process — against ~6 ms in a shared
    /// one. Set by key, the property being deprecated, not gone.
    @MainActor static let pool = WKWebViewConfiguration().value(forKey: "processPool") // Fork (agent-permissions): read by Permissions.GeoProvider

    /// What every view says it is after "AppleWebKit … (KHTML, like Gecko)"
    /// — web tabs and extension views alike (see Extensions.init).
    /// Fork (sites): the version of the Safari on this Mac, whose WebKit
    /// this is. A fixed "26.5" told sites on macOS 27 they had an older
    /// browser than the one running their scripts.
    static let userAgentName = agentName(safari: Bundle(path: "/Applications/Safari.app")?
        .object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String)

    static func agentName(safari version: String?) -> String {
        let ok = version.map { $0.range(of: #"^\d+(\.\d+){0,2}$"#, options: .regularExpression) != nil } ?? false
        return "Version/\(ok ? version! : "26.5") Safari/605.1.15"
    }

    static func configuration(shy: Bool = false, store: WKWebsiteDataStore? = nil) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        // The real store, not the ephemeral one: staying signed in between
        // launches is the difference between a browser and a preview pane. A
        // shy tab gets its own store, which exists only while it does — its own
        // cookies, its own sign-ins, and nothing left behind when it closes.
        // (Fork (perf): `store` is the one the tab was made for — its space's
        // profile — when the configuration is built later than the tab.)
        config.websiteDataStore = shy ? .nonPersistent() : store ?? Store.websites
        MainActor.assumeIsolated { if let pool = Web.pool { config.setValue(pool, forKey: "processPool") } }
        // Chrome extensions see every page but a private one. The controller
        // has to be there when the view is made; it can't be added after.
        if #available(macOS 15.4, *), !shy { MainActor.assumeIsolated { Extensions.attach(config) } }
        // Left alone, WKWebView says only "AppleWebKit … (KHTML, like Gecko)" —
        // no browser, no version. Google reads that as something it doesn't
        // recognise and serves the stripped-back page from a decade ago:
        // no side panel, no dark mode, none of the modern tabs. Naming a
        // version turns it into the same string Safari sends, and the modern
        // page comes back.
        config.applicationNameForUserAgent = Web.userAgentName
        config.allowsAirPlayForMediaPlayback = true
        // Keep the local inspector's keyboard path available. `isInspectable`
        // permits WebKit inspection, while its private `show()` path also
        // checks this preference before creating the inspector window.
        // Private, so asked for only when this WebKit has it: an unknown KVC
        // key would throw at launch.
        if config.preferences.responds(to: NSSelectorFromString("_setDeveloperExtrasEnabled:")) {
            config.preferences.setValue(true, forKey: "developerExtrasEnabled")
        }
        // Off by default on macOS, which is why a full-screen button on a video
        // did nothing at all: the page asks, and WebKit refuses without a word.
        config.preferences.isElementFullscreenEnabled = true
        // Fork (ui-system): Tab reaches links and buttons, as in Chrome and
        // Arc. WebKit's own default (Safari's) stops only at text fields
        // unless the Mac's Keyboard navigation is on, so Tab from a password
        // box never reached Sign in. ⌥Tab still walks fields alone.
        config.preferences.tabFocusesLinks = true
        config.mediaTypesRequiringUserActionForPlayback = .audio
        TabShare.configure(config) // Fork (tab-share): getDisplayMedia's way back to Copper (Fork/TabShare/)
        if Store.testing, !Store.measuring { config.preferences.inactiveSchedulingPolicy = .none }
        // Fork (idle-memory): a page out of sight runs its timers further
        // apart the longer it stays hidden, as Safari's do (WebKit's own
        // switch, private: asked for only when this WebKit has it). Pins
        // never sleep (Fork/PinsAwake.swift), so this is what keeps eight of
        // them from waking the Mac all day. A page on screen, playing sound
        // or hung for an agent (Backstage) is not throttled; nor are a test
        // world's, which want their pace (the line above).
        if !(Store.testing && !Store.measuring), config.preferences.responds(to: NSSelectorFromString("_setHiddenPageDOMTimerThrottlingAutoIncreases:")) {
            config.preferences.setValue(true, forKey: "hiddenPageDOMTimerThrottlingAutoIncreases")
        }
        CapturePreferences.configure(config) // Fork (page-capture): a hidden page keeps its microphone; test worlds' stand-in devices
        return config
    }
}

/// The classified box the page says the caret is in, for the picker and agents.
struct FocusedField: Equatable {
    let kind: FieldKind
    let group: FieldKind.Group
    let label: String
    /// Fork (new-password): a password box's part on a form that makes one,
    /// and what that form says a new password may be.
    var role: PasswordRole? = nil
    var rules: PasswordRules? = nil
}

@MainActor
final class Tab: ObservableObject, Identifiable {
    let id = UUID()

    /// Fork (secret-redact): the kinds of value an agent never reads back
    /// (AgentSecrets): passwords, codes, a card's number and code, an SSN.
    nonisolated static let secretKinds: Set<FieldKind> = [.password, .otp, .cardNumber, .cardCode, .ssn]

    /// Fork (secret-redact): a tab dropped without close() (a test's, a
    /// window torn down) still takes its secrets with it.
    deinit { AgentSecrets.forget(tab: id) }

    /// The page. Built the first time anyone asks for it, not when the tab
    /// is — a session of twenty tabs coming back is twenty objects, not
    /// twenty web views and their processes fighting the first frame.
    var web: PageView {
        if let built { return built }
        let view = build()
        built = view
        return view
    }
    /// The web view if there is one yet, for the callers that must not be
    /// the reason there is.
    private(set) var built: PageView?
    /// Fork (perf): built with the view, not the tab. A launch restores every
    /// tab of every space (264 in one real session) and builds one view; the
    /// others needn't each carry a WebKit configuration until they wake. The
    /// store is chosen now, while the space the tab is made for is known.
    private let given: WKWebViewConfiguration?
    private let store: WKWebsiteDataStore?
    private lazy var configuration: WKWebViewConfiguration = given ?? Web.configuration(shy: shy, store: store)
    /// Whoever handles navigation and windows for this page; applied when
    /// the page is built, whenever that is.
    weak var delegate: (WKNavigationDelegate & WKUIDelegate)? {
        didSet {
            built?.navigationDelegate = delegate
            built?.uiDelegate = delegate
        }
    }
    /// The stylesheet a page not yet built is to be armed with.
    private var veils = ""

    @Published private(set) var title = ""
    @Published private(set) var address: URL?
    /// Fork (perf): not published. Nothing draws it, and as a published
    /// value every tick of a load redrew every view watching the tab — its
    /// row, the stage, the address — a dozen times a page.
    private(set) var progress: Double = 0
    @Published private(set) var loading = false
    @Published private(set) var canGoBack = false
    @Published private(set) var canGoForward = false
    /// Set when the page never arrived — no host, no network, a refused
    /// connection. Shown in place of the page rather than in a dialog.
    @Published var failure: String? {
        didSet { if failure == nil { failureHost = nil; failureDetail = nil } } // Fork (ui-system)
    }
    /// Fork (ui-system): the host that couldn't be reached and the error as
    /// WebKit gave it, for the error page's title and its Details. Set
    /// before `failure`, which is what redraws; nil for a failure that isn't
    /// the network's (a refused download, a missing canvas).
    var failureHost: String?
    var failureDetail: String?
    /// Fork (browser_read): a tab that only reads — no other app, no download, no new window (Tools.Read.refusal).
    var readOnly = false
    /// How far down the page you are, nought to one. The tab's own pill fills
    /// with it.
    @Published var reading: Double = 0

    /// True while the page has been stripped back to its article.
    @Published private(set) var reader = false

    /// Leaving reading mode reloads rather than putting the old markup back:
    /// restoring the HTML gives you a page that looks right and does nothing,
    /// because every listener the page had was thrown away with it.
    func toggleReader(_ done: @escaping (Bool) -> Void) {
        guard !isBlank else {
            done(false)
            return
        }
        guard !reader else {
            reader = false
            web.reload()
            done(true)
            return
        }
        web.evaluateJavaScript(Reader.script) { [weak self] answer, _ in
            let worked = (answer as? String) == "read"
            if worked { self?.reader = true }
            done(worked)
        }
    }

    /// The site's icon, for tabs set to wear one. From the cache the moment
    /// the tab has an address, and from the page a moment after it loads.
    @Published var icon: NSImage?

    /// The letter a pinned tab is reduced to, and what a tab shows in place of
    /// an icon it doesn't have yet.
    var monogram: String {
        Tab.monogram(host: address?.host(), title: title) // Fork (settings-browse): see below
    }

    /// Fork (settings-browse): the letter for a host — but a numbered host
    /// (127.0.0.1, [::1]) gave every such tab a "1", so those take the first
    /// letter of the page's title instead.
    nonisolated static func monogram(host: String?, title: String) -> String {
        let host = host?.replacingOccurrences(of: "www.", with: "") ?? ""
        let bare = host.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        let parts = bare.split(separator: ".", omittingEmptySubsequences: false)
        let v4 = parts.count == 4 && parts.allSatisfy { !$0.isEmpty && $0.allSatisfy(\.isNumber) }
        if v4 || bare.contains(":"), let letter = title.first(where: { $0.isLetter || $0.isNumber }) {
            return String(letter).uppercased()
        }
        return host.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "•"
    }

    private func adoptIcon() {
        if let mark = CanvasTabs.mark(for: pending ?? address) { icon = mark; return } // Fork (canvas-hooks): a board wears the Canvas mark
        guard let host = address?.host()?.lowercased() else { return }
        icon = Favicons.shared.cached(host)
    }

    /// True while the caret is in something on the page that takes typing.
    @Published var typing = false
    /// True while the page has taken over the screen.
    @Published var immersed = false

    /// True while this tab's page is out in the little window.
    @Published var floating = false

    /// A sideways swipe in progress, for the disc that shows it.
    @Published var pull: Pull?

    /// Remembered for the site, not for the tab: setting a paper's type to
    /// 125% once should be the last time you think about it.
    func rememberZoom() {
        guard let host = address?.host(), !shy else { return }
        if abs(zoom - 1) < 0.01 {
            Store.settings.removeObject(forKey: "zoom." + host)
        } else {
            Store.settings.set(Double(zoom), forKey: "zoom." + host)
        }
    }

    func applyRememberedZoom() {
        guard let host = address?.host() else { return }
        let kept = Store.settings.object(forKey: "zoom." + host) as? Double ?? 1
        guard abs(CGFloat(kept) - web.pageZoom) > 0.004 else { return }
        web.pageZoom = CGFloat(kept)
        zoom = CGFloat(kept)
    }

    /// How much bigger the page is being drawn. Not a magnifying glass over
    /// the rendered page — the page is laid out again at this size, so text
    /// stays as sharp at 200% as it was at 100%.
    @Published private(set) var zoom: CGFloat = 1

    /// Where the page is and which way it just went, for anything that wants
    /// to follow along.
    var onScroll: ((Tab, Double, Double) -> Void)?
    var onZoom: ((Tab, CGFloat) -> Void)?

    /// True while something on the page is making noise, so the row can say
    /// which tab it is coming from.
    @Published var noisy = false

    /// What the page hands back when you point at something and click it.
    var onPick: ((Tab, String, String, String) -> Void)?
    /// The page has a sign-in on it; the page has just sent one.
    var onSignIn: ((Tab) -> Void)?
    /// The caret has entered or left one of the sign-in boxes; where the box
    /// is, in the web view's points, or nil when it has left.
    var onField: ((Tab, CGRect?) -> Void)?
    /// The classified box the caret is in, when the page knows its kind.
    var fieldFocus: FocusedField?
    /// The account the page names beside the box the caret is in, if any.
    var fieldHint = ""
    /// The site the sign-in was sent from — not the one it landed on —
    /// then the name and the password, and whether it came from a form that
    /// makes a new password (Fork: new-password).
    var onCredentials: ((Tab, String, String, String, Bool, String?) -> Void)? // Fork (origin-save): last, the page's origin
    /// Fork (auto-codes): a box for a two-step code has just appeared.
    var onCodeBox: ((Tab) -> Void)?
    var onPickEnd: ((Tab) -> Void)?
    var onPickTrouble: ((Tab, String) -> Void)?
    /// Right-click landed on an image. WebKit's own menu offers to copy or
    /// download it and then, on at least some sites, does neither — see
    /// ImageMenu.swift for why this is built rather than patched.
    var onImageMenu: ((Tab, URL) -> Void)?
    /// "Add to Copper" was pressed on the Chrome Web Store page this tab shows.
    var onStoreAdd: ((Tab) -> Void)?
    /// The extension whose store page has its own "Add to Copper" button in
    /// place — so the bar at the bottom of the window doesn't offer it twice.
    @Published var storePlaced: String?

    private let relay = ScrollRelay()
    private let veils_ = VeilRelay()
    private let forms = FormRelay()
    private let passkeys = PasskeyRelay()
    /// Whether `copperPasskeys` is registered: an extension's MAIN-world
    /// copy of the authenticator installs only when it is (Fork: passkeys-hooks).
    private var passkeysListening = false
    private let images = ImageRelay()
    private let shop = StoreRelay()
    private let ears = AudioWatch()
    private var lastY: Double = 0

    /// A tab that keeps nothing: its own cookies, no history, no place in the
    /// session. Signed in as nobody, and forgotten when it goes.
    let shy: Bool

    /// A tab a script opened through the bench, beside yours. Signed in as
    /// you, so it sees what you see — but never selected for you, never in
    /// the session or the history, and gone when the script is done.
    let bench: Bool

    /// The tab whose page opened this one, when a script did. Sign-in flows
    /// hand you back to it when they are done.
    var opener: Tab.ID?

    /// One letter, when the tab has been pinned. A pinned tab keeps its place
    /// at the head of the row and gives up its title for that letter — which
    /// is all you need for the five or six pages you keep open all day.
    /// Fork (pins-awake): and open they stay — a pin keeps its page loaded
    /// until it is unpinned; nothing sleeps it or puts it down
    /// (Fork/PinsAwake.swift).
    @Published var pin: String? {
        didSet { if pin == nil { home = nil } else if home == nil { home = pending ?? address } } // Fork (polish r5): see `home`
    }
    /// Fork (polish r5): where a pin was pinned (or brought back) — its
    /// square wears that site's mark (`pinMark`), not that of the sign-in
    /// page the site sent it on to.
    private(set) var home: URL?
    /// Fork (sync): `home` is only where the session left it (a session from
    /// before homes were kept), until cloud sync learns the real one (`settle`).
    private(set) var homeGuessed = false
    func settle(home url: URL) { home = url; homeGuessed = false } // Fork (sync)

    /// When you last looked at it. The summon lists pages by this, because
    /// what you were just reading is what you are most likely to want back.
    private(set) var touched = Date()

    /// Fork (settings-browse): `bench sections age` — a test run sets when the
    /// tab was last looked at, so the archive window can be proven without
    /// waiting a day for it.
    func backdate(touched date: Date) {
        guard Store.testing else { return }
        touched = date
    }

    /// Set on a tab brought back from the last session and not yet opened. It
    /// has a name and an address in the row, and costs nothing until you go to
    /// it — which is the difference between a browser that starts in half a
    /// second with twenty tabs and one that doesn't.
    private(set) var pending: URL?

    /// For a tab put to sleep for not being looked at: the page's own history
    /// — the back list, the page, where it was scrolled to — handed to the
    /// view built to wake it, so it opens exactly where this one was left.
    private var memory: Any?
    /// The last picture of that page, compressed, for the moment it wakes.
    private var picture: Data?
    /// Fork (wake-cover): the picture's size in points, and the page's own
    /// ground colour read off the picture's edges. The picture is drawn at
    /// its true size when the tab wakes — the stage may be another shape by
    /// then — and whatever it does not reach wears the page's colour rather
    /// than the window's.
    private var pictureSize: CGSize = .zero
    private var pictureGround: NSColor?
    /// That picture, over the stage while the page is rebuilt underneath it:
    /// coming back to a tab that slept starts from what you left, not white.
    @Published private(set) var cover: NSImage?
    /// Fork (wake-cover): the colour behind `cover` — the page's own, or nil
    /// for the window's ground when the picture gave nothing away.
    private(set) var coverGround: NSColor?

    private var watch: [NSKeyValueObservation] = []
    /// Delayed recovery belongs to one view and one navigation, never its successor.
    private var recoveryGeneration = 0
    private var attachmentWait: DispatchWorkItem?

    /// A tab that has never been anywhere shows the address field instead of a
    /// page. It still owns a web view — built now, warm by the time it's needed.
    var isBlank: Bool { address == nil }

    /// The title if the page has offered one, the address until it does. A tab
    /// that says nothing at all for the first second of every load is a tab you
    /// can't find your way back to.
    var label: String {
        if !title.isEmpty { return title }
        if let address { return Address.pretty(address) }
        return "New Tab"
    }

    init(shy: Bool = false, bench: Bool = false, configuration: WKWebViewConfiguration? = nil) {
        self.shy = shy
        self.bench = bench
        given = configuration
        store = configuration == nil && !shy ? Store.websites : nil
    }

    private func build() -> PageView {
        let web = PageView(frame: .zero, configuration: configuration)
        // The trackpad pinch is WebKit's own: it magnifies what is on screen
        // and lets you move around inside it, the way pinching does everywhere
        // else on a Mac. ⌘+ and ⌘- are the other thing — they lay the page out
        // again at a bigger size — and both are worth having.
        web.allowsMagnification = true
        // WebKit's own two-finger swipe stays off. It drags the page across
        // the window with a picture of the last one behind it; ours is in
        // PageView, and it moves nothing but a disc.
        web.allowsBackForwardNavigationGestures = false
        web.onPull = { [weak self] pull in self?.pull = pull }
        web.onTouch = { [weak self] in self?.uncover(); if let self { Tab.touched?(self) } }
        web.holdForFirstFrame()
        // Pages follow the appearance of the window they are drawn in, and the
        // window follows Settings › Appearance — so a site that honours
        // prefers-color-scheme goes dark with the frame, and not otherwise.
        // Right-click, Inspect Element. The public way to say so since 13.3.
        if #available(macOS 13.3, *) { web.isInspectable = true }
        web.navigationDelegate = delegate
        web.uiDelegate = delegate

        // A tab opened by a link inherits its opener's configuration, handlers
        // included, so each name is cleared before being claimed — registering
        // one twice is a hard crash rather than an error.
        let controller = web.configuration.userContentController
        // Fork (agent-world): the scroll, veil, image and store relays are
        // heard from Copper's own content world only, where their scripts
        // run — a page's script has nothing of them to post to or call.
        // Page voice stays in the page's: it is an API the page calls.
        for name in Tab.copperRelays { controller.removeScriptMessageHandler(forName: name, contentWorld: .copper) }
        controller.removeScriptMessageHandler(forName: FormRelay.name, contentWorld: .copper)
        controller.removeScriptMessageHandler(forName: Passkeys.name, contentWorld: .page)
        controller.removeScriptMessageHandler(forName: PageVoiceRelay.name, contentWorld: .page) // Fork (page-voice)
        controller.addScriptMessageHandler(PageVoiceRelay.shared, contentWorld: .page, name: PageVoiceRelay.name)
        controller.add(relay, contentWorld: .copper, name: ScrollRelay.name)
        controller.add(veils_, contentWorld: .copper, name: VeilRelay.name)
        controller.add(images, contentWorld: .copper, name: ImageRelay.name)
        controller.add(shop, contentWorld: .copper, name: StoreRelay.name)
        // Fork (agent-world): heard from Copper's own content world only — a page's script has no such handler to post to.
        controller.add(forms, contentWorld: .copper, name: FormRelay.name)
        CaptureHook.listen(controller) // Fork (page-capture): what the page asks for and hears back (Fork/Capture/CaptureHook.swift)
        passkeysListening = false
        listenForPasskeys(controller) // Fork (passkeys-hooks): only while Copper is the authenticator
        Shield.shared.protect(controller)
        CanvasHost.dress(web) // Fork (canvas-hooks): a board keeps only what it uses — no pinch, no swipe, no web-page handlers (Fork/Canvas/CanvasLean)
        built = web
        arm(hiding: veils)

        watch = [
            web.observe(\.title, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.title = self?.built?.title ?? "" }
            },
            web.observe(\.url, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self, let fresh = self.built?.url else { return }
                    // about:blank is never a destination. Putting a pinned tab
                    // to sleep loads it deliberately to make WebKit give the
                    // page back — and letting that overwrite the address is how
                    // a pinned tab lost the only thing that could bring it
                    // back, and vanished from the session altogether.
                    guard fresh.absoluteString != "about:blank" else { return }
                    // Fork (canvas): the canvas page's file stays behind its
                    // copper://canvas/<id> address (Fork/Canvas/CanvasHost.swift).
                    guard !CanvasPage.isPage(fresh) else { return }
                    let moved = fresh.host() != self.address?.host()
                    self.address = fresh
                    if moved { self.adoptIcon() }
                }
            },
            web.observe(\.estimatedProgress, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.progress = self?.built?.estimatedProgress ?? 0 }
            },
            web.observe(\.isLoading, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.loading = self?.built?.isLoading ?? false }
            },
            web.observe(\.canGoBack, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.canGoBack = self?.built?.canGoBack ?? false }
            },
            web.observe(\.canGoForward, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.canGoForward = self?.built?.canGoForward ?? false }
            },
        ]

        relay.tab = self
        veils_.tab = self
        forms.tab = self
        passkeys.tab = self
        images.tab = self
        shop.tab = self
        ears.watch(web) { [weak self] on in
            self?.noisy = on
            if let self { MiniPlayer.shared.heard(self, on) } // Fork (ardia polish): the sidebar's player (Fork/MiniPlayer.swift)
        }
        return web
    }

    /// Between two fifths and three times, which is as far as a page is worth
    /// pushing in either direction.
    func magnify(to value: CGFloat) {
        let wanted = min(3, max(0.4, value))
        guard abs(wanted - web.pageZoom) > 0.004 else { return }
        web.pageZoom = wanted
        zoom = wanted
        rememberZoom()
        onZoom?(self, wanted)
    }

    func magnify(by factor: CGFloat) { magnify(to: web.pageZoom * factor) }

    /// ⌘0 undoes both kinds of zoom at once — whichever one you reached for.
    func resetZoom() {
        magnify(to: 1)
        guard web.magnification != 1 else { return }
        web.magnification = 1
        onZoom?(self, 1)
    }

    // MARK: - taking things off the page

    /// What gets injected into the *next* document: the scroll reporter, the
    /// pointing mode, and this site's stylesheet of things you have hidden. The
    /// stylesheet goes in before the document has a body, so nothing is ever
    /// seen arriving and then leaving again.
    func arm(hiding css: String) {
        veils = css
        guard let built else { return }
        let controller = built.configuration.userContentController
        if CanvasHost.arm(built) { Tab.armed.removeObject(forKey: controller); return } // Fork (canvas-hooks): a board gets one small script, not every page's
        // Fork (navperf): every main-frame navigation asks, and laying the
        // same dozen scripts down again is IPC to the page's process for
        // nothing; only a change in what goes in re-arms. Kept per controller,
        // which a tab shares with the tabs its page opened.
        let inputs = [css, "\(Passkeys.active)", "\(FormRelay.passkeysOffered)", PageVoice.script, "\(Tools.Page.armsConsole(id))"].joined(separator: "\u{1}")
        guard Tab.armed.object(forKey: controller) as String? != inputs else { return }
        Tab.armed.setObject(inputs as NSString, forKey: controller)
        controller.removeAllUserScripts()
        TabShare.arm(controller) // Fork (tab-share): getDisplayMedia offers a tab (Fork/TabShare/TabShareScript.swift)
        listenForPasskeys(controller) // Fork (passkeys-hooks): follows Settings › Passwords
        controller.addUserScript(
            WKUserScript(source: ScrollRelay.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .copper) // Fork (agent-world)
        )
        controller.addUserScript(
            WKUserScript(source: Veiling.picker, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: .copper) // Fork (agent-world)
        )
        controller.addUserScript(
            // Every frame: a sign-in can be served inside one (Fork: frame-autofill).
            // In Copper's own world, out of the page's reach (Fork: agent-world).
            WKUserScript(source: FormRelay.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .copper)
        )
        controller.addUserScript(
            // Fork (frame-stub): embedded frames get the whole script once they hold a field (Forms.swift).
            WKUserScript(source: FormRelay.frameStub, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .copper)
        )
        controller.addUserScript(
            WKUserScript(source: FormRelay.early, injectionTime: .atDocumentEnd, forMainFrameOnly: true)
        )
        controller.addUserScript(
            WKUserScript(source: Swipe.calm, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        // Every frame: a swipe over an embedded map is the map's, and only the
        // map's own document can say so; an image in an ad is still an image.
        // Fork (loadmem): one script, after the document has been read — two
        // listeners need nothing earlier, and every frame's start is the page's.
        controller.addUserScript(
            WKUserScript(source: Swipe.watch + ImageRelay.watch, injectionTime: .atDocumentEnd, forMainFrameOnly: false, in: .copper) // Fork (agent-world)
        )
        controller.addUserScript(
            WKUserScript(source: StoreRelay.script, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: .copper) // Fork (agent-world)
        )
        // Fork (page-voice): window.copper.voice on the sites that may ask (Fork/Voice/PageVoice.swift).
        controller.addUserScript(
            WKUserScript(source: PageVoice.script, injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
        CaptureHook.arm(controller) // Fork (page-capture): every frame
        Tools.Page.arm(controller, tab: id) // Fork (agent-console): load-time console for agent-opened tabs (Fork/MCP/Page.swift)
        if Passkeys.active {
            controller.addUserScript(
                WKUserScript(source: Passkeys.script, injectionTime: .atDocumentStart, forMainFrameOnly: false)
            )
        } else if !FormRelay.passkeysOffered {
            controller.addUserScript(
                WKUserScript(
                    source: FormRelay.withoutPasskeys,
                    injectionTime: .atDocumentStart,
                    forMainFrameOnly: false
                )
            )
        }
        guard !css.isEmpty else { return }
        controller.addUserScript(
            WKUserScript(source: Veiling.style(css), injectionTime: .atDocumentStart, forMainFrameOnly: true)
        )
    }

    /// Fork (navperf): what each controller was last armed with (`arm(hiding:)`).
    private static let armed = NSMapTable<WKUserContentController, NSString>.weakToStrongObjects()

    /// Fork (passkeys-hooks): the handler is the gate for the copy of the
    /// authenticator that rides in extensions' MAIN-world scripts, so it is
    /// registered exactly while `Passkeys.active`. Changed only when that
    /// flips, so a ceremony in flight keeps its reply channel.
    private func listenForPasskeys(_ controller: WKUserContentController) {
        guard passkeysListening != Passkeys.active else { return }
        controller.removeScriptMessageHandler(forName: Passkeys.name, contentWorld: .page)
        if Passkeys.active { controller.addScriptMessageHandler(passkeys, contentWorld: .page, name: Passkeys.name) }
        passkeysListening = Passkeys.active
    }

    /// The same stylesheet, for the page that is already up.
    func applyVeils(_ css: String) {
        built?.evaluateJavaScript(Veiling.style(css))
    }

    func startPicking() { web.evaluateJavaScript("window.__officeVeil && window.__officeVeil.on()", in: nil, in: .copper) }
    func stopPicking() { web.evaluateJavaScript("window.__officeVeil && window.__officeVeil.off()", in: nil, in: .copper) }

    /// Fork (agent-world): the handlers whose scripts run in Copper's own world.
    static let copperRelays = [ScrollRelay.name, VeilRelay.name, ImageRelay.name, StoreRelay.name]

    func foundSignIn() { onSignIn?(self) }

    func foundCodeBox() { onCodeBox?(self) } // Fork (auto-codes)

    // Fork (frame-autofill): a sign-in served from another site in an
    // iframe — App Store Connect's comes from idmsa.apple.com. While the
    // caret is in one, fills go into that frame, and its site's passwords
    // are the ones offered.
    private(set) var formFrame: WKFrameInfo?
    /// That frame's content box on the page, and the box with the caret in
    /// the frame's own viewport — CSS pixels, both.
    private var frameOrigin: CGPoint?
    private var frameField: CGRect?

    /// Where the passwords for the box with the caret belong: the embedded
    /// frame's site while the caret is in one, else the page's.
    var formHost: String? { Self.bare(formFrame.map(\.securityOrigin.host) ?? address?.host()) }

    /// Fork (form-target): where a fill goes, fixed when the account is
    /// chosen — the frame with the caret then (nil: the page), its site, and
    /// its origin (scheme, host and port, as `location.origin` says it). A
    /// fill never follows the caret later: it goes into this frame, and only
    /// while the document there is still of this origin (form-origin).
    struct FormTarget {
        let frame: WKFrameInfo?
        let host: String
        let origin: String
    }

    var formTarget: FormTarget? {
        let origin = formFrame.map { Credentials.origin(of: $0.securityOrigin) } ?? address.map { Credentials.origin(of: $0) }
        guard let host = formHost, let origin = origin ?? nil else { return nil }
        return FormTarget(frame: formFrame, host: host, origin: origin)
    }

    /// Fork (agent-frames): the page itself as a target, whatever has the caret.
    var pageTarget: FormTarget? {
        guard let address, let host = Self.bare(address.host()), let origin = Credentials.origin(of: address) else { return nil }
        return FormTarget(frame: nil, host: host, origin: origin)
    }

    static func bare(_ host: String?) -> String? {
        guard let host = host?.lowercased(), !host.isEmpty else { return nil }
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// Frames come as fresh objects with every message; this says which one.
    private static func same(_ a: WKFrameInfo, _ b: WKFrameInfo) -> Bool {
        a.securityOrigin.protocol == b.securityOrigin.protocol && a.securityOrigin.host == b.securityOrigin.host
            && a.securityOrigin.port == b.securityOrigin.port && a.request.url == b.request.url
    }

    /// Fork (form-origin): which of the page's frames the page itself says
    /// has the caret (its place among the page's frames), and a frame's
    /// claim to the caret that the page hasn't confirmed yet.
    private var frameAt: Int?
    private var claim: (frame: WKFrameInfo, at: Int, body: [String: Any])?

    /// Whether a focus message from `frame` speaks for the caret. The page
    /// always does — it says "in a frame" another way (`frameMoved`). An
    /// embedded frame does when it has the caret (`holding`) and the page
    /// has said the caret is in that very frame (`at`); until then its word
    /// is held (`claim`) and the page is asked. A frame letting go after
    /// having it speaks too; every other frame on the page (ads, embeds) is
    /// talking about nothing.
    func focusFrom(_ frame: WKFrameInfo, holding: Bool, at: Int? = nil, body: [String: Any] = [:]) -> Bool {
        if frame.isMainFrame {
            formFrame = nil; frameOrigin = nil; frameField = nil; frameAt = nil; claim = nil
            return true
        }
        if holding {
            guard let at, at >= 0, at == frameAt else {
                claim = at.flatMap { $0 >= 0 ? (frame, $0, body) : nil }
                // The page hears nothing when the caret goes into a frame; asked, it says which (`frameMoved`).
                if claim != nil { page("window.__officeForms && window.__officeForms.caret()") }
                return false
            }
            if let held = formFrame, Self.same(held, frame) { formFrame = frame; return true }
            formFrame = frame; frameField = nil
            return true
        }
        if let held = claim, Self.same(held.frame, frame) { claim = nil }
        return formFrame.map { Self.same($0, frame) } ?? false
    }

    /// The page says the caret is in one of its frames (`at`: which), and
    /// where that frame's content starts. The frame itself says which box.
    // shortcut: the page vouches for its own frames only — a sign-in nested two iframes deep is believed with the outer frame and placed against it; walk frame parents if one turns up.
    func frameMoved(_ origin: CGPoint, at: Int) {
        if frameAt != at { formFrame = nil; frameField = nil }
        frameAt = at
        frameOrigin = origin
        if let held = claim {
            claim = nil
            // The frame the page vouches for is heard; any other's word is dropped.
            if held.at == at { forms.focus(held.body, from: held.frame); return }
        }
        guard formFrame != nil else {
            // A frame that hasn't spoken (yet, or has no box): as before, nothing to hang from.
            typing = false
            fieldFocused(nil)
            return
        }
        if let frameField { place(frameField) }
    }

    /// From the page, in CSS pixels; passed on in points. Page zoom is the
    /// only scale between the two that matters here.
    func fieldFocused(_ rect: CGRect?, hint: String = "", field: FocusedField? = nil, frame: WKFrameInfo? = nil) {
        fieldHint = hint
        fieldFocus = field
        if let frame, !frame.isMainFrame {
            frameField = rect
            guard let rect else { onField?(self, nil); return }
            // Believed only after the page said where the frame is (`focusFrom`).
            if frameOrigin != nil { place(rect) }
            return
        }
        guard let rect else {
            onField?(self, nil)
            return
        }
        place(rect)
    }

    private func place(_ rect: CGRect) {
        let rect = frameOrigin.map { rect.offsetBy(dx: $0.x, dy: $0.y) } ?? rect
        let zoom = built?.pageZoom ?? 1
        onField?(self, CGRect(
            x: rect.minX * zoom, y: rect.minY * zoom,
            width: rect.width * zoom, height: rect.height * zoom
        ))
    }

    /// A name and password the page has just sent — held, not yet offered.
    /// Whether the sign-in worked is only known afterwards: a page that
    /// comes back without a password box took it, one that still has the
    /// box refused it, and only the first is worth remembering.
    private var sent: (host: String, user: String, password: String, fresh: Bool, frame: WKFrameInfo?, at: Date, origin: String?)?

    func sentSignIn(user: String, password: String, fresh: Bool = false, frame: WKFrameInfo? = nil) {
        // The host now, while the page is still the sign-in page: a moment
        // later it may be somewhere else entirely, and that is not where
        // the password belongs. A sign-in in an embedded frame belongs to
        // the frame's site.
        let embedded = frame.flatMap { $0.isMainFrame ? nil : $0 }
        guard let bare = Self.bare(embedded.map(\.securityOrigin.host) ?? address?.host()) else { return }
        let origin = embedded.map { Credentials.origin(of: $0.securityOrigin) } ?? address.map { Credentials.origin(of: $0) } // Fork (origin-save)
        sent = (bare, user, password, fresh, embedded, Date(), origin ?? nil)
    }

    /// The page has moved on — a new document has loaded, or the sign-in
    /// fields have gone. If a password went out recently and there is no
    /// longer a box for it, that is a sign-in that took.
    ///
    /// A new document is judged at once. Fields that a page removed by
    /// itself are given a moment first: a sign-in built into the page closes
    /// its form the instant you press the button and puts it back if the
    /// server says no — and offering in between is offering a password that
    /// may be wrong.
    func settleSignIn(navigated: Bool = true) {
        guard let sent else { return }
        guard Date().timeIntervalSince(sent.at) < 45 else {
            self.sent = nil
            return
        }
        guard navigated else {
            let stamp = sent.at
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                // Only if nothing newer went out in the meantime.
                guard let self, self.sent?.at == stamp else { return }
                self.settleSignIn(navigated: true)
            }
            return
        }
        // Fork (new-password): a new password took when its form went, even
        // if the page then shows a sign-in to use it on.
        let check = sent.fresh ? "hasFreshForm" : "hasPassword"
        forms("!!(window.__officeForms && window.__officeForms.\(check)())", in: sent.frame) { [weak self] still in
            MainActor.assumeIsolated {
                guard let self, let sent = self.sent else { return }
                // The box is still there: a refused sign-in, or the second
                // step of one. Kept for a moment longer, in case the page is
                // still on its way.
                if (still as? Bool) == true { return }
                self.sent = nil
                self.onCredentials?(self, sent.host, sent.user, sent.password, sent.fresh, sent.origin)
            }
        }
    }

    /// The forms script, run where the sign-in is: in `frame`, else the
    /// embedded frame the caret is in, else the page. Always in Copper's own
    /// content world, where the script lives (Fork: agent-world).
    /// With `target` (form-target): in exactly that frame, and only if the
    /// document there is still of the target's origin — else it answers false.
    private func forms(_ js: String, in frame: WKFrameInfo? = nil, at target: FormTarget? = nil, done: ((Any?) -> Void)? = nil) {
        if let target {
            guard let origin = jsonLiteral(target.origin) else { done?(false); return }
            // Copper's world has its own `location`; nothing the page defines reaches it.
            let guarded = "(location.origin === \(origin) ? (\(js)) : false)"
            web.evaluateJavaScript(guarded, in: target.frame, in: .copper) { done?((try? $0.get()) as? NSObject) }
            return
        }
        web.evaluateJavaScript(js, in: frame ?? formFrame, in: .copper) { done?((try? $0.get()) as? NSObject) }
    }

    /// The forms script in the page itself, whatever frame has the caret.
    private func page(_ js: String) {
        guard let built else { return }
        built.evaluateJavaScript(js, in: nil, in: .copper)
    }

    /// Puts a remembered name and password where a person would have typed
    /// them. Nothing is echoed back and nothing is written down here.
    /// `done`, when given, hears back `false` for the one case worth saying
    /// something about: the sign-in fields that were there a moment ago,
    /// when this was offered, are gone by the time it actually runs.
    func fill(user: String, password: String, at target: FormTarget? = nil, done: ((Bool) -> Void)? = nil) {
        AgentSecrets.remember(password, tab: id) // Fork (secret-redact): never read back out to an agent
        forms(
            "window.__officeForms && window.__officeForms.fill(`\(escape(user))`, `\(escape(password))`)",
            at: target
        ) { result in
            done?((result as? Bool) ?? false)
        }
    }

    /// Fork (secret-redact): an agent's sign-in (SignIn.swift). The password
    /// goes only into a real password box beside the account it belongs to,
    /// and is taken out again if the page copies it anywhere else. Answers
    /// the forms script's word: "ok", "no-fields", "not-password",
    /// "other-account" or "echoed" (nothing left on the page).
    func signIn(user: String, password: String, at target: FormTarget? = nil) async -> String {
        AgentSecrets.remember(password, tab: id)
        guard let user = jsonLiteral(user), let password = jsonLiteral(password) else { return "no-fields" }
        return await withCheckedContinuation { (continuation: CheckedContinuation<String, Never>) in
            forms(
                "(window.__officeForms && window.__officeForms.signIn && window.__officeForms.signIn(\(user), \(password))) || 'no-fields'",
                at: target
            ) { result in
                continuation.resume(returning: (result as? String) ?? "no-fields")
            }
        }
    }

    func submitSignIn(at target: FormTarget? = nil, done: ((Bool) -> Void)? = nil) {
        forms(
            "window.__officeForms && window.__officeForms.submit()",
            at: target
        ) { result in
            done?((result as? Bool) ?? false)
        }
    }

    /// Fork (passkey-picker): the page says again where the caret is, so a
    /// list already hanging from a box can be redrawn.
    func recheckField() {
        guard built != nil else { return }
        forms("window.__officeForms && window.__officeForms.caret()")
    }

    /// Fork (otp-submit): sends the form the code box is in — a code page
    /// has no password box for `submitSignIn` to send from.
    func submitOTP(at target: FormTarget? = nil, done: ((Bool) -> Void)? = nil) {
        forms(
            "!!(window.__officeForms && window.__officeForms.submitOTP && window.__officeForms.submitOTP())",
            at: target
        ) { result in
            done?((result as? Bool) ?? false)
        }
    }

    func fillOTP(_ code: String, at target: FormTarget? = nil, done: ((Bool) -> Void)? = nil) {
        AgentSecrets.remember(code, tab: id, isOTP: true) // Fork (secret-redact)
        forms(
            "window.__officeForms && window.__officeForms.fillOTP(`\(escape(code))`)",
            at: target
        ) { result in
            done?((result as? Bool) ?? false)
        }
    }

    /// Fills every recognised box in the focused form without putting values
    /// into the JavaScript source itself.
    func fillValues(_ values: [FieldKind: String], at target: FormTarget? = nil, done: ((Int) -> Void)? = nil) {
        // Fork (secret-redact): a card's number and code, a password, a code,
        // a social security number never come back out to an agent.
        for (kind, value) in values where Tab.secretKinds.contains(kind) { AgentSecrets.remember(value, tab: id) }
        let object = Dictionary(uniqueKeysWithValues: values.map { ($0.key.rawValue, $0.value) })
        guard let data = try? JSONSerialization.data(withJSONObject: object),
              let json = String(data: data, encoding: .utf8)
        else {
            done?(0)
            return
        }
        forms(
            "window.__officeForms && window.__officeForms.fillValues(\(json))",
            at: target
        ) { result in
            done?((result as? NSNumber)?.intValue ?? (result as? Int) ?? 0)
        }
    }

    /// Fills the page's active input, including a custom field that has no
    /// recognised kind.
    func fillFocused(_ value: String, secret: Bool = false, at target: FormTarget? = nil, done: ((Bool) -> Void)? = nil) {
        guard let json = jsonLiteral(value) else {
            done?(false)
            return
        }
        if secret { AgentSecrets.remember(value, tab: id) } // Fork (secret-redact): a hidden vault field
        forms(
            "window.__officeForms && window.__officeForms.fillFocused(\(json), \(secret))",
            at: target
        ) { result in
            done?((result as? Bool) ?? false)
        }
    }

    /// Fills the first visible field whose label names the requested custom
    /// field.
    func fillField(label: String, value: String, secret: Bool = false, at target: FormTarget? = nil, done: ((Bool) -> Void)? = nil) {
        if secret { AgentSecrets.remember(value, tab: id) } // Fork (secret-redact): a hidden vault field
        guard let label = jsonLiteral(label), let value = jsonLiteral(value) else {
            done?(false)
            return
        }
        forms(
            "window.__officeForms && window.__officeForms.fillField(\(label), \(value), \(secret))",
            at: target
        ) { result in
            done?((result as? Bool) ?? false)
        }
    }

    /// Fork (new-password): the page's new-password form — whose it is and
    /// its rules — or nil when there is none.
    func newPasswordPage(at target: FormTarget? = nil) async -> NewPasswordPage? {
        await withCheckedContinuation { (continuation: CheckedContinuation<NewPasswordPage?, Never>) in
            forms(
                "(window.__officeForms && window.__officeForms.newPasswordInfo()) || null",
                at: target
            ) { result in
                continuation.resume(returning: NewPasswordPage(result))
            }
        }
    }

    /// Fork (new-password): the new password into the new and confirm boxes,
    /// `current` into an empty current-password box. Passed as JSON
    /// arguments, never spliced into the source; answers how many new boxes
    /// took it.
    func fillNewPassword(_ password: String, current: String?, at target: FormTarget? = nil) async -> Int {
        // Fork (secret-redact): the new password and the one it replaces.
        AgentSecrets.remember(password, tab: id)
        if let current { AgentSecrets.remember(current, tab: id) }
        guard let password = jsonLiteral(password) else { return 0 }
        let old = current.flatMap(jsonLiteral) ?? "null"
        return await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
            forms(
                "(window.__officeForms && window.__officeForms.fillNewPassword(\(password), \(old))) || 0",
                at: target
            ) { result in
                continuation.resume(returning: (result as? NSNumber)?.intValue ?? 0)
            }
        }
    }

    func hasFields(_ group: FieldKind.Group, at target: FormTarget? = nil) async -> Bool {
        guard let group = jsonLiteral(group.rawValue) else { return false }
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            forms(
                "!!(window.__officeForms && window.__officeForms.hasFields(\(group)))",
                at: target
            ) { result in
                continuation.resume(returning: (result as? Bool) ?? false)
            }
        }
    }

    func fieldsPresent(at target: FormTarget? = nil) async -> [FieldKind] {
        await withCheckedContinuation { (continuation: CheckedContinuation<[FieldKind], Never>) in
            forms(
                "(window.__officeForms && window.__officeForms.fieldsPresent()) || []",
                at: target
            ) { result in
                let raw = result as? [String] ?? []
                continuation.resume(returning: raw.compactMap(FieldKind.init(rawValue:)))
            }
        }
    }

    func hasOTPField(at target: FormTarget? = nil) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            forms(
                "!!(window.__officeForms && window.__officeForms.hasOTP())",
                at: target
            ) { result in
                continuation.resume(returning: (result as? Bool) ?? false)
            }
        }
    }

    func hasPasswordField(at target: FormTarget? = nil) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            forms(
                "!!(window.__officeForms && window.__officeForms.hasPassword())",
                at: target
            ) { result in
                continuation.resume(returning: (result as? Bool) ?? false)
            }
        }
    }

    func picked(selector: String, label: String, note: String) {
        onPick?(self, selector, label, note)
    }

    /// Show one hidden thing while the pointer rests on its row in the list.
    func peek(_ selector: String, keeping css: String) {
        web.evaluateJavaScript(
            "window.__officeVeil && window.__officeVeil.peek(`\(escape(css))`, `\(escape(selector))`)", in: nil, in: .copper
        )
    }

    func unpeek(_ css: String) {
        web.evaluateJavaScript("window.__officeVeil && window.__officeVeil.unpeek(`\(escape(css))`)", in: nil, in: .copper)
    }

    private func jsonLiteral(_ text: String) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }

    private func escape(_ text: String) -> String {
        text.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "`", with: "\\`")
            .replacingOccurrences(of: "$", with: "\\$")
    }
    func pickingEnded() { onPickEnd?(self) }
    func pickingFailed(_ reason: String) { onPickTrouble?(self, reason) }

    /// Called from the page, a few dozen times a second at most — the script
    /// already waits for a frame before it says anything.
    func scrolled(to y: Double, of ceiling: Double) {
        // Fork (scroll-smooth): `reading` is published, so each change redraws
        // every view watching the tab (its row, the page card, the stage).
        // The page reports once a frame; a hundredth is under half a point of
        // the live row's bar, and the ends always land.
        let fraction = ceiling > 0 ? min(1, max(0, y / ceiling)) : 0
        if abs(fraction - reading) >= 0.01 || (fraction != reading && (fraction == 0 || fraction == 1)) { reading = fraction }
        let delta = y - lastY
        lastY = y
        onScroll?(self, y, delta)
    }

    func go(to url: URL) {
        cancelRecovery()
        if CanvasTabs.reroute(self, to: url) { return } // Fork (canvas-hooks): a board opens in its own tab, and keeps it
        // Set straight away rather than waiting for the observer: the tab has to
        // stop being blank in the same frame the field disappears, or the empty
        // state flashes back for an instant on its way out.
        address = url
        title = ""
        failure = nil
        fromCache = false
        reading = 0
        lastY = 0
        reader = false
        typing = false
        fieldFocus = nil
        fieldHint = ""
        immersed = false
        formFrame = nil // Fork (frame-autofill)
        frameOrigin = nil
        frameField = nil
        // Sent somewhere new, a sleeping tab is simply awake again — with
        // nothing of where it was before to bring back.
        pending = nil
        memory = nil
        picture = nil
        cover = nil
        dozed = false // Fork (covers)
        adoptIcon()
        web.load(URLRequest(url: url))
    }

    /// Fork (download-policy): the address this tab was sent to turned out to
    /// be a file, now on its way to disk. The tab goes back to the page it was
    /// showing, if it had one, and forgets the file's address — left in place,
    /// the load check above, a revisit (`revive`) and the next session each
    /// fetched it again, and each fetch saved another copy.
    func becameDownload() {
        cancelRecovery()
        let shown = built?.backForwardList.currentItem?.url
        address = shown
        title = shown == nil ? "" : (built?.title ?? "")
        pending = nil
        failure = nil
        loading = false
        progress = 0
    }

    /// Brought back from the last session: everything the row needs to draw it,
    /// and nothing fetched.
    func restore(url: URL, title: String) {
        address = url
        self.title = title
        pending = url
        fromCache = true
        adoptIcon()
    }

    /// Fork (perf): a tab brought back (a session, a move-in, the cloud) loads
    /// its document the way Safari and Chrome bring a session back — from the
    /// disk cache when it is there, without asking the server first, and from
    /// the network when it isn't. The files the page loads with it follow their
    /// own cache rules, as on any load, and ⌘R asks the server as ever. A
    /// restored lightspeed.exowatt.com tab had its document in 5 ms instead of
    /// 450–690 ms and drew at ~150 ms instead of ~900 (perf/README.md).
    private var fromCache = false

    /// True for a tab that has a place and an address but is holding no page —
    /// brought back from the last session, or put down with ⌘W. Fork
    /// (pins-awake): a pin only until the background has loaded it.
    var asleep: Bool { pending != nil }

    /// ⌘W on a Saved row (Fork/Sections.swift; it was ⌘W on a pinned tab).
    /// The row keeps its place and the address is remembered; everything the
    /// page was holding is let go, so a row you are not reading costs a line
    /// in a file and nothing else.
    func rest() {
        // Fork (pins-awake): never a pin's page — that goes only with the pin
        // (Fork/PinsAwake.swift).
        guard PinRule.mayUnload(pinned: pin != nil, .putDown) else { return }
        guard let url = address else { return }
        pending = url
        memory = nil
        picture = nil
        reading = 0
        lastY = 0
        noisy = false
        stale = false
        pull = nil
        // Loading about:blank here looked like letting the page go, and
        // wasn't: WebKit keeps the document it just left in the back-forward
        // cache — alive, suspended, and still counted by its own origin as an
        // open tab. Coming back then started a second x.com beside a first
        // that would never answer, and the second waited for it until you
        // gave up and reloaded by hand. Only tearing the view down ends the
        // page; the next wake() builds a fresh one, and a fresh one boots.
        discard()
    }

    /// Nobody has looked at this page for a while. Its view goes, as with a
    /// row put down by hand, but its history and a picture of it stay: the
    /// view built to wake it opens the same page, at the same place, with
    /// Back still going back. What was typed and not sent is the one thing
    /// that can't come back, which is why the browser asks `unsaved` first.
    func sleep(picture: Data?, doze: Bool = false) {
        // Fork (pins-awake): a pin never sleeps, whoever asks — unless it is
        // a big one left for hours and you let big pins sleep (`doze`,
        // Fork/PinsAwake.swift `mayDoze`; the caller has checked).
        guard PinRule.mayUnload(pinned: pin != nil, doze ? .doze : .sleep) else { return }
        guard let url = address, let built else { return }
        memory = built.interactionState
        self.picture = picture
        // Fork (covers): and on disk, so it outlives the launch (Fork/Covers.swift).
        if let picture, Covers.keeps(self), let jar { Covers.save(picture, size: pictureSize, ground: pictureGround, for: url, jar: jar) }
        dozed = pin != nil
        pending = url
        stale = false
        pull = nil
        discard()
    }

    /// Fork (covers, council R6 privacy): the cookie jar this page signs in
    /// with — the shared one or a space's profile — which a kept picture is
    /// filed under, so a profile signed in as someone else never opens on
    /// your page's picture. Nil for a jar that keeps nothing (private tabs).
    var jar: String? {
        guard !shy, let jar = given?.websiteDataStore ?? store, jar.isPersistent else { return nil }
        return jar.identifier?.uuidString ?? "default"
    }

    /// Fork (covers): a pin put to sleep by "Let big pins sleep": the
    /// background loader leaves it asleep until you go to it (PinsAwake).
    private(set) var dozed = false

    /// Fork (covers, council R6): what this pin's page last weighed, kept in
    /// the session so a launch knows a big pin before it loads it.
    var weighed: UInt64?

    /// Fork (covers, council R6): a pin brought back by a launch — when you
    /// last looked at it (the session's, not the launch's: a pin loaded in
    /// the background isn't looked at) and whether it stays asleep under its
    /// picture until you do (PinsAwake.restored).
    func restorePin(seen: Date?, weighed: UInt64?, dozed: Bool, home: URL? = nil) {
        if let home { self.home = home } else { homeGuessed = true } // Fork (sync): where it was pinned, not where it was left
        if let seen { touched = min(seen, Date()) }
        self.weighed = weighed
        self.dozed = dozed && asleep
    }

    /// Fork (covers): the page's picture now, kept on disk for the next
    /// launch (Covers.flush, at quit). `done` once WebKit has answered and
    /// the write is queued — no hop through the main queue, which a quit's
    /// wait (a nested run loop) may not drain.
    func keepCover(_ done: @escaping () -> Void) {
        guard Covers.keeps(self), let jar, let url = address, let built else { return done() }
        let size = built.bounds.size
        built.takeSnapshot(with: nil) { image, _ in
            if let cg = image?.cgImage(forProposedRect: nil, context: nil, hints: nil) { Covers.save(cg, size: size, for: url, jar: jar) }
            done()
        }
    }

    /// Whether the page holds something typed and not yet sent — a draft, a
    /// half-filled form. A page that can't answer is treated as holding
    /// nothing: a PDF, an image, a page whose process has already gone.
    func unsaved(_ done: @escaping (Bool) -> Void) {
        guard let built else { return done(false) }
        built.evaluateJavaScript(
            "!!(window.__officeForms && window.__officeForms.unsaved && window.__officeForms.unsaved())",
            in: nil, in: .copper // Fork (agent-world)
        ) { result in
            MainActor.assumeIsolated { done((try? result.get()) as? Bool == true) }
        }
    }

    /// The page as it looks right now, compressed. Drawn by the page's own
    /// process, so a view that is off screen — every tab but the one you are
    /// on — can still be pictured. Nil when there is nothing to draw.
    func snapshot(_ done: @escaping (Data?) -> Void) {
        guard let built else { return done(nil) }
        // Fork (wake-cover): the size the picture is of, in points. The JPEG
        // it becomes carries only pixels, and a Retina picture read back is
        // twice the size it was taken at.
        let size = built.bounds.size
        built.takeSnapshot(with: nil) { [weak self] image, _ in
            guard let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
                return done(nil)
            }
            DispatchQueue.global(qos: .utility).async {
                let data = Tab.jpeg(cg)
                let ground = Tab.ground(of: cg) // Fork (wake-cover)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        self?.pictureSize = size
                        self?.pictureGround = ground
                    }
                    done(data)
                }
            }
        }
    }

    /// Fork (wake-cover): the page's background, as best a picture can tell
    /// — the colour most of its right edge and bottom edge are. The edges,
    /// because that is where a page runs out of content and shows its ground;
    /// the commonest colour rather than the average, because a scrollbar or a
    /// line of text on the edge would muddy an average into a grey no page
    /// is. Sixty-four samples, each the mean of a short run of edge pixels.
    nonisolated static func ground(of image: CGImage) -> NSColor? { // Fork (covers): also Covers'
        let width = image.width, height = image.height
        guard width > 2, height > 2 else { return nil }
        let runs = 32
        var samples: [(r: Int, g: Int, b: Int)] = []
        samples.reserveCapacity(runs * 2)
        func read(_ strip: CGImage?, across: Bool) {
            guard let strip else { return }
            let w = across ? runs : 1, h = across ? 1 : runs
            var pixels = [UInt8](repeating: 0, count: w * h * 4)
            guard let context = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                          space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
            context.interpolationQuality = .medium
            context.draw(strip, in: CGRect(x: 0, y: 0, width: w, height: h))
            for i in 0..<runs {
                let at = i * 4
                samples.append((Int(pixels[at]), Int(pixels[at + 1]), Int(pixels[at + 2])))
            }
        }
        read(image.cropping(to: CGRect(x: width - 1, y: 0, width: 1, height: height)), across: false)
        read(image.cropping(to: CGRect(x: 0, y: height - 1, width: width, height: 1)), across: true)
        guard !samples.isEmpty else { return nil }
        // Bucketed to sixteen levels a channel, the fullest bucket wins, and
        // its members' mean is the answer.
        var buckets: [Int: [(r: Int, g: Int, b: Int)]] = [:]
        for s in samples { buckets[(s.r >> 4) << 8 | (s.g >> 4) << 4 | (s.b >> 4), default: []].append(s) }
        guard let best = buckets.values.max(by: { $0.count < $1.count }) else { return nil }
        let n = CGFloat(best.count)
        let r = CGFloat(best.reduce(0) { $0 + $1.r }) / n / 255
        let g = CGFloat(best.reduce(0) { $0 + $1.g }) / n / 255
        let b = CGFloat(best.reduce(0) { $0 + $1.b }) / n / 255
        return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }

    nonisolated private static func jpeg(_ image: CGImage) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(out, image, [kCGImageDestinationLossyCompressionQuality: 0.55] as CFDictionary)
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }

    /// What the store page's own button should say: added, on its way, or
    /// free to add.
    func tellStore(installed: [String], busy: String?) {
        guard let built,
              let data = try? JSONSerialization.data(withJSONObject: ["installed": installed, "busy": busy.map { $0 as Any } ?? NSNull()]),
              let json = String(data: data, encoding: .utf8)
        else { return }
        built.evaluateJavaScript("window.__officeStore && window.__officeStore.state(\(json))", in: nil, in: .copper)
    }

    /// The picture comes off the moment there is something better under it
    /// — the page, painted — or you reach for the page yourself.
    func uncover(after delay: TimeInterval = 0) {
        guard let shown = cover else { return }
        guard delay > 0 else {
            cover = nil
            return
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.cover === shown else { return }
            self.cover = nil
        }
    }

    /// Set when WebKit said the page's process went away while nobody was
    /// looking at the tab. Coming back to it loads the page again rather
    /// than showing the white that is left.
    var stale = false

    /// The process behind this page just died while it was the one on
    /// screen. `reload()`/`reloadFromOrigin()` lean on state the dead
    /// process was keeping — asking for the address back instead is the
    /// same trick `revive()` and the hollow branch of `reload()` already
    /// use, and the one that doesn't depend on anything the crash took with
    /// it. Tried twice: right after a process dies, WebKit doesn't always
    /// accept the very next load, which is what a reload that looks like it
    /// did nothing actually was.
    func recoverFromCrash() {
        guard let address else { return }
        // A page that takes its process down as it loads would be loaded
        // again the moment it died, and die again, for good: the page that
        // keeps refreshing. The third death in half a minute stops it, and
        // the page says so with Try again.
        let now = Date()
        deaths = deaths.filter { now.timeIntervalSince($0) < 30 } + [now]
        guard deaths.count < 3 else {
            deaths = []
            cancelRecovery()
            crashedOut = true
            failure = "This page keeps closing as it loads."
            Breadcrumbs.note("webcontent-loop", [("host", address.host() ?? "-")]) // Fork: crash breadcrumbs
            return
        }
        failure = nil
        loadAndVerify(address)
    }

    /// When this page's process last went away, for `recoverFromCrash`.
    private var deaths: [Date] = []
    /// Set when `recoverFromCrash` gave up: the process is gone, so Try
    /// again asks for the address rather than a reload of nothing.
    private var crashedOut = false

    /// `web.load`, checked a moment later rather than trusted outright: a
    /// load handed to WebKit right after a process just died, or as the
    /// very first thing a freshly-built view is asked to do, doesn't always
    /// take — no error, no navigation, just a view that goes on sitting on
    /// about:blank with nothing left to say so. Still there, or still
    /// answering for a process that's already gone, is asked once more.
    ///
    /// The load waits for the stage to take the view back: a page loaded
    /// while its view is off any window boots as a hidden tab, and a site
    /// that holds everything until it is shown — x.com does — can miss being
    /// shown a moment later and sit on its placeholder for good.
    private func loadAndVerify(_ url: URL, state: Any? = nil) {
        cancelRecovery()
        let generation = recoveryGeneration
        let view = web
        let policy: URLRequest.CachePolicy = fromCache ? .returnCacheDataElseLoad : .useProtocolCachePolicy
        fromCache = false
        let load = { [weak self, weak view] in
            guard let self, let view, self.built === view,
                  self.recoveryGeneration == generation, self.pending == nil else { return }
            self.attachmentWait?.cancel()
            self.attachmentWait = nil
            view.onStage = nil
            if let state { view.interactionState = state } else { view.load(URLRequest(url: url, cachePolicy: policy)) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self, weak view] in
                guard let self, let view, self.built === view,
                      self.recoveryGeneration == generation, self.address == url, self.pending == nil else { return }
                if view.url == nil || view.url?.absoluteString == "about:blank" {
                    view.load(URLRequest(url: url))
                    return
                }
                view.evaluateJavaScript("document.readyState") { [weak self, weak view] _, error in
                    MainActor.assumeIsolated {
                        guard let self, let view, self.built === view,
                              self.recoveryGeneration == generation, self.address == url,
                              let error = error as NSError?, error.domain == WKErrorDomain,
                              error.code == WKError.webContentProcessTerminated.rawValue else { return }
                        view.load(URLRequest(url: url))
                    }
                }
            }
        }
        // AppKit tells us when the stage attaches, instead of fifty 20 ms
        // polls. One fallback still lets deliberately offscreen callers load.
        if view.window != nil { load() } else {
            view.onStage = load
            let fallback = DispatchWorkItem(block: load)
            attachmentWait = fallback
            DispatchQueue.main.asyncAfter(deadline: .now() + 1, execute: fallback)
        }
    }

    /// Delayed recovery work (the attachment wait, the retry, the health
    /// check) belongs to one view and one navigation; a new one, a discard or
    /// a trip elsewhere ends it.
    private func cancelRecovery() {
        recoveryGeneration += 1
        attachmentWait?.cancel()
        attachmentWait = nil
        built?.onStage = nil
    }

    /// Coming back to a tab. A page whose process was taken away out of sight
    /// — memory pressure, a long sleep — comes back as a white rectangle, and
    /// WebKit does not always say so for a view that was out of its window.
    /// Asked anything at all, the page answers with one particular error, and
    /// the answer to that is to load it again.
    func revive() {
        if stale {
            stale = false
            recoverFromCrash()
            return
        }
        guard !isBlank, pending == nil, !loading, failure == nil else { return }
        // A view with no document behind an address: whatever emptied it, the
        // address is what to show, and reload alone would have nothing to do.
        if hollow, let address {
            web.load(URLRequest(url: address))
            return
        }
        web.evaluateJavaScript("document.readyState") { [weak self] _, error in
            MainActor.assumeIsolated {
                guard let self, let error = error as NSError? else { return }
                guard error.domain == WKErrorDomain,
                      error.code == WKError.webContentProcessTerminated.rawValue
                else { return }
                self.recoverFromCrash()
            }
        }
    }

    /// Opened for the first time since the app started, or coming back from
    /// being put down with ⌘W. Answers whether there was anything to wake — the
    /// caller's own `revive()`, right after this, is for a tab that went
    /// quiet a different way, and firing it too here raced this very load
    /// with a second one of its own for the same address.
    @discardableResult
    func wake() -> Bool {
        guard let url = pending else { return false }
        pending = nil
        failure = nil
        reading = 0
        lastY = 0
        reader = false
        typing = false
        immersed = false
        let state = memory
        memory = nil
        dozed = false // Fork (covers)
        if let picture, let image = NSImage(data: picture) {
            // Fork (wake-cover): back to the size it was taken at, so it is
            // drawn 1:1 over the page it stands in for — not at the pixel
            // count a Retina JPEG reads back as, twice too big.
            if pictureSize.width > 0, pictureSize.height > 0 { image.size = pictureSize }
            coverGround = pictureGround
            cover = image
            // Whatever happens to the page, the picture doesn't outstay it.
            uncover(after: 4)
        } else if Covers.keeps(self), let jar {
            // Fork (covers): none in memory — a tab brought back by a launch,
            // a pin — so the one it left on disk (Fork/Covers.swift), read and
            // decoded off the main thread (council R6: +15 ms a wake on main)
            // and put up only if the page hasn't painted in the meantime.
            Covers.load(for: url, jar: jar) { [weak self] kept in
                guard let self, let kept, self.cover == nil, self.pending == nil, self.address == url,
                      self.built?.unpainted ?? true else { return }
                coverGround = kept.ground
                cover = kept.image
                uncover(after: 4)
            }
        }
        picture = nil
        pictureGround = nil
        loadAndVerify(url, state: state)
        return true
    }

    /// A tab opened by a link is not blank, even though WebKit hasn't started
    /// loading it yet. Saying so now keeps the empty state from flashing up in
    /// the frame between the tab appearing and the page committing.
    func setAddressOptimistically(_ url: URL) {
        address = url
        failure = nil
        adoptIcon()
    }

    func touch() { touched = Date() }

    /// True when the web view holds nothing — never loaded, or emptied —
    /// while the tab still names a page. The white page, in other words.
    var hollow: Bool {
        guard let built else { return address != nil }
        guard let there = built.url else { return address != nil }
        return there.absoluteString == "about:blank" && pending == nil && address != nil
    }

    /// Again, the way Safari's ⌘R does it: the page and everything on it are
    /// checked with the server, and whatever hasn't changed comes from the
    /// cache instead of the network. (Fork: was `reloadFromOrigin()`, every
    /// file fetched again on every ⌘R; that is ⇧⌘R, Hard Reload, now.) A
    /// view that has lost its document is given the address back instead:
    /// there is nothing else for it to reload.
    func reload() {
        // A tab put down with ⌘W has no view left to reload; waking it is
        // the reload.
        guard !wake() else { return }
        if crashedOut, let address {
            crashedOut = false
            failure = nil
            loadAndVerify(address)
        } else if hollow, let address {
            web.load(URLRequest(url: address))
        } else {
            web.reload()
        }
    }

    /// Empty this page's cache, but leave cookies, storage and sessions alone,
    /// then fetch the document from origin. The data store comes from this
    /// view, rather than `Store.websites`, because spaces can have profiles of
    /// their own. `done` receives the records removed for the bench.
    func hardReload(_ done: (([String]) -> Void)? = nil) {
        // Match reload(): an asleep tab has no live page to clear yet, and
        // waking it is the useful work. A hollow view likewise needs its
        // address loaded instead of asking an empty document to reload.
        guard !wake() else {
            done?([])
            return
        }
        if hollow, let address {
            web.load(URLRequest(url: address))
            done?([])
            return
        }

        // Offline app and service-worker registrations can carry site state,
        // not just bytes, so leave them (and every cookie/storage type) alone.
        let types: Set<String> = [
            WKWebsiteDataTypeDiskCache,
            WKWebsiteDataTypeMemoryCache,
            WKWebsiteDataTypeFetchCache,
        ]
        let store = web.configuration.websiteDataStore
        let domain = address?.host().map(Vault.registrable)
        store.fetchDataRecords(ofTypes: types) { [weak self] records in
            let matching = records.filter { record in
                guard let domain else { return false }
                let name = record.displayName.lowercased()
                return name == domain || name.hasSuffix("." + domain)
            }
            let names = matching.map(\.displayName)
            store.removeData(ofTypes: types, for: matching) {
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.web.reloadFromOrigin()
                    done?(names)
                }
            }
        }
    }
    func stop() { web.stopLoading() }
    /// Straight through, every time. A page that has to be fetched again is
    /// fetched again — nothing is kept behind to make that look otherwise.
    func back() { web.goBack() }
    func forward() { web.goForward() }

    /// Called when the tab is thrown away. Without it the view keeps running
    /// whatever the page left behind — timers, video, sockets.
    func close() {
        AgentSecrets.forget(tab: id) // Fork (secret-redact): what it was given goes with it
        onScroll = nil
        onZoom = nil
        onPick = nil
        onPickEnd = nil
        onSignIn = nil
        onField = nil
        onCredentials = nil
        onCodeBox = nil // Fork (auto-codes)
        Covers.closed(self) // Fork (covers): its picture goes with it
        discard()
    }

    /// The view and everything listening to it, gone — timers, video,
    /// sockets, and the document WebKit would otherwise keep in its
    /// back-forward cache. The tab keeps its address; `web` builds again the
    /// next time anyone asks for it.
    private func discard() {
        cancelRecovery()
        watch = []
        ears.stop()
        guard let web = built else { return }
        built = nil
        let controller = web.configuration.userContentController
        for name in Tab.copperRelays { controller.removeScriptMessageHandler(forName: name, contentWorld: .copper) } // Fork (agent-world)
        controller.removeScriptMessageHandler(forName: FormRelay.name, contentWorld: .copper)
        controller.removeScriptMessageHandler(forName: Passkeys.name, contentWorld: .page)
        Passkeys.drop(self) // Fork (passkey-picker): the page waiting on a passkey is gone
        controller.removeAllUserScripts()
        Tab.armed.removeObject(forKey: controller) // Fork (navperf)
        passkeysListening = false
        web.onPull = nil
        web.onTouch = nil
        web.stopLoading()
        web.navigationDelegate = nil
        web.uiDelegate = nil
        web.removeFromSuperview()
    }
}


/// Whether the page is making noise.
///
/// WebKit knows, but only says so through a name that isn't part of the public
/// framework — so it is asked whether it answers to that name at all before
/// anyone listens, and the tab simply goes without the indicator if it doesn't.
final class AudioWatch: NSObject {
    private static let key = "_isPlayingAudio"

    private weak var web: WKWebView?
    private var tell: ((Bool) -> Void)?

    func watch(_ web: WKWebView, _ tell: @escaping (Bool) -> Void) {
        guard web.responds(to: NSSelectorFromString(AudioWatch.key)) else { return }
        self.web = web
        self.tell = tell
        web.addObserver(self, forKeyPath: AudioWatch.key, options: [.new], context: nil)
    }

    func stop() {
        guard let web, tell != nil else { return }
        web.removeObserver(self, forKeyPath: AudioWatch.key)
        tell = nil
        self.web = nil
    }

    override func observeValue(
        forKeyPath path: String?,
        of object: Any?,
        change: [NSKeyValueChangeKey: Any]?,
        context: UnsafeMutableRawPointer?
    ) {
        guard path == AudioWatch.key else { return }
        let on = (change?[.newKey] as? Bool) ?? false
        DispatchQueue.main.async { self.tell?(on) }
    }

    deinit { stop() }
}

/// A web view that reads the two-finger swipe for itself.
final class PageView: WKWebView {
    /// What extensions added to the right-click menu, at the end of it.
    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        ImageRelay.clean(menu) // Fork (page-tools): Copy Link without its trackers (ImageMenu.swift)
        ImageRelay.searchHere(menu, from: self) // Fork: Search with Google in Copper, not the default browser
        defer { ContextActions.add(to: menu, from: self) } // Fork (ctx-actions): your own, last (Fork/ContextActions.swift)
        guard #available(macOS 15.4, *),
              let tab = Windows.all.flatMap(\.tabs).first(where: { $0.built === self }) // Fork: windows
        else { return }
        let items = Extensions.shared.menuItems(for: tab)
        guard !items.isEmpty else { return }
        menu.addItem(.separator())
        items.forEach { menu.addItem($0) }
    }

    /// Told where a sideways swipe has got to, and nil when there is none.
    var onPull: ((Pull?) -> Void)?
    /// Told the moment the page is reached for — a click, a scroll — so the
    /// picture of a tab waking up never stands between you and the page.
    var onTouch: (() -> Void)?

    override func mouseDown(with event: NSEvent) {
        onTouch?()
        super.mouseDown(with: event)
    }

    // MARK: - keys the page didn't use

    /// The last key handed to the page. WebKit sends a key the page didn't
    /// use back up the responder chain — the same event, a second time —
    /// where nothing takes it and macOS plays its "can't do that" sound.
    /// Editors that put the text in themselves (X's reply box, anything built
    /// on Draft.js) leave WebKit thinking their keys unused, so typing into
    /// them beeped. Safari keeps those quiet, and so does this view. The
    /// app's own shortcuts never get this far: its key monitor takes them
    /// before the page sees the key.
    ///
    /// Fork (key-beep): the last few, not the last one. The page answers a
    /// moment later, so a held arrow or quick taps (scrubbing YouTube, paging
    /// X's photos) put the next key in before the last came back; with one
    /// key remembered every return trip was missed, and each one beeped.
    private var handed: [NSEvent] = []
    /// How many came back unused and were kept quiet, for the bench.
    static var quieted = 0

    override func keyDown(with event: NSEvent) {
        if let at = handed.firstIndex(where: { PageView.same($0, event) }) {
            handed.remove(at: at)
            PageView.quieted += 1
            return
        }
        // Keys the page used never come back; the oldest fall off the end.
        handed.append(event)
        if handed.count > 32 { handed.removeFirst() }
        super.keyDown(with: event)
    }

    /// The same key press: the event WebKit sends back is the one it was
    /// given, and no two presses share a timestamp.
    static func same(_ one: NSEvent, _ other: NSEvent) -> Bool {
        one === other || (one.timestamp == other.timestamp && one.keyCode == other.keyCode && one.type == other.type)
    }

    // MARK: - the first frame

    /// A web view that has never drawn is opaque white. In a dark window that
    /// is a flash of it between a link that opens a tab and the page arriving,
    /// so a fresh view starts unseen, over the window's own ground, and comes
    /// in once WebKit says there is something on it worth seeing.
    private(set) var unpainted = false
    /// Fork (page-hold): what waits for that first frame (`whenPainted`).
    private var painted: [() -> Void] = []
    /// Fork (restore-attachment-lease): a waking tab's load, run once the
    /// stage has put this view in a window — AppKit says so, nobody polls.
    var onStage: (() -> Void)?
    /// Fork (page-hold): when this view last left a window (StageView.holds).
    private(set) var outSince: TimeInterval = 0

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        Room.moved(self) // Fork (launch, space-warm): out of the room, WebKit judges visibility again
        guard window != nil else { outSince = ProcessInfo.processInfo.systemUptime; return }
        // The representable finishes sizing the view in this turn.
        DispatchQueue.main.async { [weak self] in
            guard let self, self.window != nil else { return }
            self.onStage?()
        }
    }

    /// WebKit says when the first frame is only through names outside the
    /// public framework, so it is asked whether it answers to them first. One
    /// that doesn't gets a view shown straight away, as before.
    func holdForFirstFrame() {
        let observe = NSSelectorFromString("_setObservedRenderingProgressEvents:")
        guard responds(to: observe) else { return }
        typealias Setter = @convention(c) (AnyObject, Selector, UInt) -> Void
        unsafeBitCast(method(for: observe), to: Setter.self)(self, observe, PageView.firstFrame)
        unpainted = true
        alphaValue = 0
    }

    /// How long a page takes to come in over what was under it.
    static let fadeIn: TimeInterval = 0.12

    /// In, quickly: the page is there, and the fade only covers the frame
    /// between WebKit laying it out and putting it on screen.
    func showFirstFrame() {
        guard unpainted else { return }
        unpainted = false
        NSAnimationContext.runAnimationGroup { context in
            context.duration = PageView.fadeIn
            animator().alphaValue = 1
        }
        let waiting = painted
        painted = []
        waiting.forEach { $0() }
    }

    /// Fork (page-hold): `done` once this page has a first frame worth
    /// seeing and has started fading it in — at once if it has one already.
    func whenPainted(_ done: @escaping () -> Void) {
        if unpainted { painted.append(done) } else { done() }
    }

    /// _WKRenderingProgressEventFirstVisuallyNonEmptyLayout — the moment
    /// Safari takes down the picture it shows while a page comes back.
    static let firstFrame: UInt = 1 << 1

    // MARK: - two fingers sideways

    private enum Axis { case across, down }

    private var sideways: CGFloat = 0
    private var gatheredX: CGFloat = 0
    private var gatheredY: CGFloat = 0
    private var axis: Axis?
    /// Which way the gesture set off, decided once and kept. Turning round
    /// mid-swipe pulls the disc back; it never becomes the other disc.
    private var back = true
    /// The page's word on whether this swipe is its own. Nil until it says.
    private var free: Bool?
    private var asked: Date?
    /// Already went somewhere, or was refused: nothing more this gesture.
    private var spent = false
    private var armedNow = false
    private var showing = false
    private var going = false
    private var pulls = 0

    /// How far the fingers travel before letting go means it.
    private static let arm: CGFloat = 110
    /// Less than this and there is nothing to show yet — or nothing left to.
    private static let show: CGFloat = 6

    // MARK: - two fingers together

    // The pinch itself is WebKit's own: during the gesture it scales the
    // rendered layers on the GPU around the fingers and only lays the page
    // out again once they lift. Doing the same from here — a real change of
    // scale on every event — was measured at a few frames a second, and the
    // public `setMagnification(_:centeredAt:)` ignores its point and resets
    // the scroll besides, so the pinch stays with WebKit. What is handled
    // here is the one-shot gesture WebKit does not do well on its own.

    /// Two fingers, tapped twice: the block under them fills the width, the
    /// way Safari's smart zoom does; tapped again, the page is back at its
    /// own size with the same spot still under the fingers. The page picks
    /// the block — it is the only one that knows where a column ends.
    override func smartMagnify(with event: NSEvent) {
        guard allowsMagnification else {
            super.smartMagnify(with: event)
            return
        }
        let point = convert(event.locationInWindow, from: nil)
        let js = PageView.smart(x: point.x, y: point.y, scale: magnification, width: bounds.width)
        evaluateJavaScript(js) { [weak self] value, _ in
            MainActor.assumeIsolated {
                guard let self, let text = value as? String, let data = text.data(using: .utf8),
                      let zoom = try? JSONDecoder().decode(SmartZoom.self, from: data)
                else { return }
                self.setMagnification(zoom.scale, centeredAt: point)
                self.evaluateJavaScript("window.scrollTo(\(zoom.x), \(zoom.y))")
            }
        }
    }

    private struct SmartZoom: Decodable {
        var scale: CGFloat
        var x: CGFloat
        var y: CGFloat
    }

    /// Where a smart zoom should land: the scale that fits the block under
    /// the fingers to the width, and the scroll that puts it there with the
    /// tapped spot at the same height. Zoomed in already, it is the way back.
    /// Scroll positions are CSS pixels of the whole page — `window.scrollTo`
    /// moves the magnified view here even on a page whose own overflow is
    /// hidden — and they are read before the scale changes, since the
    /// change itself sends the scroll to the corner.
    static func smart(x: CGFloat, y: CGFloat, scale: CGFloat, width: CGFloat) -> String {
        """
        (function (x, y, s, W) {
          var ox = window.scrollX, oy = window.scrollY;
          var cx = x / s, cy = y / s;
          if (s > 1.05) {
            return JSON.stringify({ scale: 1, x: Math.max(0, ox + cx - x), y: Math.max(0, oy + cy - y) });
          }
          var el = document.elementFromPoint(cx, cy);
          if (!el) return null;
          // The innermost block wide enough to be a column of something — a
          // paragraph's column, a card, a feed — rather than the whole page's
          // layout, which is what walking up to a wide ancestor finds.
          var vw = W / s, best = null, enough = Math.max(240, vw * 0.2);
          for (var e = el; e && e !== document.documentElement; e = e.parentElement) {
            var r = e.getBoundingClientRect();
            if (r.width < 80 || r.height < 16) continue;
            var d = getComputedStyle(e).display;
            if (d === 'inline' || d === 'contents') continue;
            if (!best) best = r;
            if (r.width >= enough) { best = r; break; }
          }
          if (!best) best = el.getBoundingClientRect();
          var pad = 12;
          var target = Math.max(1, Math.min(3, W / (best.width + 2 * pad)));
          if (target < 1.15) target = Math.min(3, s * 2);
          return JSON.stringify({
            scale: target,
            x: Math.max(0, ox + best.left - pad),
            y: Math.max(0, oy + cy - y / target)
          });
        })(\(x), \(y), \(scale), \(width))
        """
    }

    /// Fork (canvas-hooks): a canvas tab's view (CanvasHost.dress) — its pan and zoom are the board's.
    var board = false

    override func scrollWheel(with event: NSEvent) {
        if board { return boardScroll(event) } // Fork (canvas-hooks): no swipe tracking, no ask, no disc
        onTouch?()
        // The page gets every event first and scrolls as it always did. The
        // swipe is only read, never taken.
        super.scrollWheel(with: event)
        // Only a live trackpad gesture — not its glide afterwards, and not a
        // mouse wheel, which has no beginning or end to speak of.
        guard event.momentumPhase == [] else { return }

        switch event.phase {
        case .mayBegin, .began:
            sideways = 0
            gatheredX = 0
            gatheredY = 0
            axis = nil
            free = nil
            asked = nil
            spent = false
            armedNow = false
            showing = false
            // A disc still on its way out belongs to the last gesture. It is
            // already invisible; it is only taken off the stage so the next
            // one arrives fresh rather than fading back in.
            pulls += 1
            if going {
                going = false
                onPull?(nil)
            }
        case .changed:
            guard !spent else { return }
            if axis == nil {
                // A few points in, the gesture has shown which way it means
                // to go. Only a clearly sideways one is read further.
                gatheredX += abs(event.scrollingDeltaX)
                gatheredY += abs(event.scrollingDeltaY)
                sideways += event.scrollingDeltaX
                guard gatheredX + gatheredY > 6 else { return }
                axis = gatheredX > gatheredY * 1.3 ? .across : .down
                if axis == .down {
                    spent = true
                    return
                }
                back = sideways > 0
                // Nowhere to go that way: nothing to show, and nothing more
                // to read from this gesture.
                if back ? !canGoBack : !canGoForward {
                    spent = true
                    return
                }
                asked = Date()
                tell()
                return
            }
            sideways += event.scrollingDeltaX
            tell()
        case .ended:
            release()
        case .cancelled:
            spent = true
            settle(nil)
        default:
            break
        }
    }

    /// The page has said whether the swipe would scroll something.
    func answer(free yes: Bool) {
        guard axis != .down, !spent else { return }
        guard yes else {
            free = false
            spent = true
            settle(nil)
            return
        }
        guard free == nil else { return }
        free = true
        tell()
    }

    /// Only the distance in the direction it set off in. Past the origin the
    /// other way is just nought.
    private var travel: CGFloat { max(0, back ? sideways : -sideways) }

    private func tell() {
        if free == nil, let asked, Date().timeIntervalSince(asked) > 0.18 {
            // A page that never answers — a PDF, a page that failed to load —
            // still has to be leavable by hand.
            free = true
        }
        guard free == true else { return }

        let travel = travel
        // Drawn all the way back, the disc goes; drawn out again, it returns.
        // Nothing is decided until the fingers lift.
        guard travel >= PageView.show else {
            if showing { settle(nil) }
            return
        }

        let armed = travel >= PageView.arm
        if armed != armedNow {
            // Two different taps: one for reaching it, a lighter one for
            // stepping back from it, so you know without looking that
            // letting go now is safe.
            NSHapticFeedbackManager.defaultPerformer.perform(
                armed ? .levelChange : .alignment, performanceTime: .now
            )
        }
        armedNow = armed
        settle(Pull(back: back, travel: travel, armed: armed, going: false))
    }

    private func release() {
        defer { spent = true }
        guard !spent, free == true, armedNow else {
            settle(nil)
            return
        }
        going = true
        settle(Pull(back: back, travel: travel, armed: true, going: true))
        if back { goBack() } else { goForward() }
        pulls += 1
        let mine = pulls
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.32) { [weak self] in
            guard let self, pulls == mine else { return }
            going = false
            settle(nil)
        }
    }

    private func settle(_ pull: Pull?) {
        showing = pull != nil
        onPull?(pull)
    }

}

/// Carries the page's scroll position back to its tab.
///
/// A content controller holds its handlers strongly, so this stands between the
/// two rather than the tab registering itself — otherwise a closed tab is kept
/// alive by the very page it was told to stop showing.
final class ScrollRelay: NSObject, WKScriptMessageHandler {
    static let name = "officeScroll"

    weak var tab: Tab?

    func userContentController(
        _ controller: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any] else { return }
        if let side = body["side"] as? String {
            MainActor.assumeIsolated { tab?.web.answer(free: side == "free") }
            return
        }
        guard let y = body["y"] as? Double,
              let ceiling = body["max"] as? Double
        else { return }
        MainActor.assumeIsolated { tab?.scrolled(to: y, of: ceiling) }
    }

    /// Reports at most once a frame, and passively, so a page that scrolls
    /// smoothly without us keeps scrolling smoothly with us.
    static let script = """
    (function () {
      var waiting = false;
      function tell() {
        var root = document.documentElement;
        var y = window.scrollY || root.scrollTop || 0;
        var ceiling = Math.max(1, (root.scrollHeight || 0) - window.innerHeight);
        window.webkit.messageHandlers.\(name).postMessage({ y: y, max: ceiling });
      }
      window.addEventListener('scroll', function () {
        if (waiting) return;
        waiting = true;
        requestAnimationFrame(function () { waiting = false; tell(); });
      }, { passive: true });
      tell();
    })();
    """
}


