import AppKit
import WebKit

// Fork (unseen): the page on screen in a window nobody can see.
//
// Idle sleep never took the tab a window is showing, though the window had
// been behind another app all afternoon. That page keeps running and keeps
// what it gathered: a shop browsed for an hour and left open under another
// window held 1.3 GB, where the same page opened afresh took 370 MB. The
// page itself holds that, so a trim (Trim.swift) can't have it; a new
// process can.
//
// So once a window has been out of sight for the half hour (covered, hidden,
// minimised), its page counts as left, if it is a heavy one. Everything else
// that keeps a tab awake still does: sound, a call, a download, something
// typed, an agent at work, a split. A pin on a stage never goes this way. It
// wakes as the window comes back into sight, under its picture, as any
// sleeping tab does.
@MainActor
enum Unseen {
    /// When each window went out of sight, by its browser, in seconds the
    /// Mac was up: a lid closed all night is not a page left for the night.
    private static var since: [ObjectIdentifier: TimeInterval] = [:]
    private static var watching = false
    private static var up: TimeInterval { ProcessInfo.processInfo.systemUptime }

    /// Started once, with the idle sweep. Nobody ever sees a headless
    /// Copper's window, so there it means nothing.
    static func start() {
        guard !Headless.on, !watching else { return }
        watching = true
        for name in [NSWindow.didChangeOcclusionStateNotification, NSApplication.didBecomeActiveNotification] {
            NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { look() }
            }
        }
    }

    /// Also with each sweep: a window covered from the start changes nothing,
    /// so macOS has nothing to tell.
    static func look() {
        guard watching else { return }
        let all = Windows.all
        since = since.filter { id, _ in all.contains { ObjectIdentifier($0) == id } }
        for browser in all { mark(browser, seen: visible(browser)) }
    }

    private static func visible(_ browser: Browser) -> Bool {
        Windows.window(of: browser)?.occlusionState.contains(.visible) ?? false
    }

    /// `ago` is the bench's (`sleep unseen SECONDS`).
    static func mark(_ browser: Browser, seen: Bool, ago: TimeInterval? = nil) {
        let id = ObjectIdentifier(browser)
        guard seen else {
            if ago != nil || since[id] == nil { since[id] = up - (ago ?? 0) }
            return
        }
        since[id] = nil
        guard let tab = browser.active, tab.asleep else { return }
        tab.touch()
        _ = tab.wake()
    }

    /// Whether the tab a window shows may sleep: every window showing it out
    /// of sight for the half hour, and its page a heavy one nobody and
    /// nothing used meanwhile. Sound, or an agent, starts the half hour over.
    static func mayRest(_ tab: Tab) -> Bool {
        guard tab.pin == nil, let web = tab.built, web.fullscreenState == .notInFullscreen, !Inspect.status(in: tab).visible else { return false }
        let showing = Windows.all.filter { $0.activeID == tab.id }
        if tab.noisy || Backstage.shared.holds(tab.id) {
            for browser in showing where since[ObjectIdentifier(browser)] != nil { since[ObjectIdentifier(browser)] = up }
            return false
        }
        // The window's own word too, in case a notice of it was missed.
        return showing.allSatisfy { browser in
            since[ObjectIdentifier(browser)].map { up - $0 >= Browser.sleepAfter } ?? false && !visible(browser)
        } && Date().timeIntervalSince(tab.touched) >= Browser.sleepAfter
            && (Heat.shared.weight(of: tab)?.bytes ?? 0) >= Browser.heavy
    }
}
