import CoreGraphics
import Foundation
import WebKit

// Fork (trim): a heavy page gives back what it only kept in case.
//
// Sleep takes the pages nobody is looking at. The page on screen, and a pin,
// it seldom takes — and those are the ones that grow: over two weeks on a
// 16 GB Mac the heaviest page was past a gigabyte in more than half of the
// minutes, nearly always YouTube or X, both pins. Much of that is not the
// page but what WebKit keeps in case it is wanted again: decoded pictures,
// compiled scripts, garbage not yet collected, freed memory not handed back.
//
// WebKit has a page's process let go of all that just before macOS suspends
// it, and carry on where it was when it resumes: no reload, the scroll and
// anything typed untouched. Copper tells a heavy page's process the one and
// then at once the other. (Private, WebKit's own tests' way in; asked for
// only when present.)
//
// Not `org.WebKit.lowMemory`, the notification a shortage goes out as: that
// reaches every WebKit page on the Mac, and drops the pages behind Back with
// what was typed in them. This way keeps them (docs/fixtures/trim-e2e.sh).
@MainActor
enum Trim {
    private static let suspend = NSSelectorFromString("_processWillSuspendImminentlyForTesting")
    private static let resume = NSSelectorFromString("_processDidResumeForTesting")

    /// `defaults write <domain> memory.trim -bool false` turns it off.
    static var on: Bool { Store.settings.object(forKey: "memory.trim") as? Bool ?? true }

    /// Each web process trimmed: when, and what it weighed once that settled.
    private static var last: [pid_t: (at: Date, left: UInt64)] = [:]

    /// The idle sweep's, once a minute (Browser.watchForSleep).
    static func sweep() {
        guard on else { return }
        // By process, not by tab: a page and the one it opened may share one,
        // and a trim is the whole process's.
        var pages: [pid_t: [Tab]] = [:]
        for tab in AgentTabs.all where !tab.asleep {
            if let web = tab.built, let pid = Heat.shared.webProcessID(web) { pages[pid, default: []].append(tab) }
        }
        for (pid, tabs) in pages {
            guard let bytes = Breadcrumbs.footprint(of: pid),
                  TrimRule.due(bytes: bytes, left: last[pid]?.left, since: last[pid].map { Date().timeIntervalSince($0.at) }, heavy: Browser.heavy),
                  !tabs.contains(where: busy) else { continue }
            now(tabs[0])
        }
        last = last.filter { pages[$0.key] != nil }
    }

    /// Trims one page, and five seconds later notes what is left. `done`
    /// gets its megabytes before and after; nil when it can't be trimmed.
    static func now(_ tab: Tab, _ done: @escaping ((before: Int, after: Int)?) -> Void = { _ in }) {
        guard let web = tab.built, let (pid, before) = Heat.shared.weight(of: tab),
              web.responds(to: suspend), web.responds(to: resume) else { return done(nil) }
        last[pid] = (Date(), before)
        web.perform(suspend)
        web.perform(resume)
        DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak tab] in
            MainActor.assumeIsolated {
                guard let after = Breadcrumbs.footprint(of: pid) else { return done(nil) }
                last[pid]?.left = after
                Breadcrumbs.note("trim", [("host", tab?.address?.host() ?? "-"), ("before", "\(before / 1_048_576)MB"), ("after", "\(after / 1_048_576)MB")])
                done((Int(before / 1_048_576), Int(after / 1_048_576)))
            }
        }
    }

    /// A moment it would be felt: on a call, being shared, still loading, or
    /// on screen while you type or scroll.
    private static func busy(_ tab: Tab) -> Bool {
        guard let web = tab.built, !tab.loading else { return true }
        if web.cameraCaptureState != .none || web.microphoneCaptureState != .none { return true }
        if PageMic.shared.serves(tab.id) || TabShare.shared.involves(tab.id) { return true }
        return AgentTabs.onScreen(tab)
            && CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!) < TrimRule.still
    }
}

/// When a trim is worth its moment. Pure, for the tests.
enum TrimRule {
    /// Seconds between two of one page, at the least.
    static let apart: TimeInterval = 10 * 60
    /// Seconds without a key or the pointer.
    static let still: TimeInterval = 3

    /// A page past `heavy` that has put on half of `heavy` since its last
    /// trim. One that stays big because it needs to is asked once, not every
    /// ten minutes.
    static func due(bytes: UInt64, left: UInt64?, since: TimeInterval?, heavy: UInt64) -> Bool {
        bytes >= heavy && (since ?? apart) >= apart && bytes >= (left ?? 0) + heavy / 2
    }
}
