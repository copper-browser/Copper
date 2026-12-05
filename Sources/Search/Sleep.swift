import AppKit
import WebKit

// Tabs you aren't using, put to sleep.
//
// A page open in a tab keeps its whole content process — a hundred to three
// hundred megabytes, running its timers, holding its sockets — for as long as
// the tab exists. Twenty tabs is two or three gigabytes spent on the nineteen
// nobody is looking at. So a tab left alone gives its page back, and keeps
// what it takes to come back exactly where it was: its history, its scroll
// position, and a picture to show while the page is rebuilt underneath (see
// Tab.sleep).
//
// Fork (perf): but a page given back is a page loaded again, and on a Mac
// with memory to spare that was the commonest wait in the browser — any tab
// not looked at for half an hour reloaded when you went back to it. Now the
// half hour only makes a tab eligible: tabs sleep, longest-left first, only
// while more pages are loaded than this Mac keeps easily (`awakeBudget`, two
// for every three gigabytes), or once left for twelve hours.
//
// Some tabs never sleep, because waking them couldn't give back what they
// were doing: the one on screen, pinned tabs, a tab playing sound, on a call,
// sending a download, holding its video out in the little window, or holding
// something typed and not sent.
// (A video with no sound needs no rule: WebKit pauses it the moment its tab
// leaves the screen, so nothing plays silently in a tab that could sleep.)
//
// Fork (pins-awake): a pinned tab never gives its page back at all, by any
// road — from the moment it is pinned, or from launch, until it is unpinned.
// ⌘W on one steps away from it and leaves the page loaded (it used to put
// the pin down), `Tab.sleep(picture:)` and `Tab.rest()` refuse one whoever
// asks, the pins a launch brings back asleep are loaded in the background,
// and one whose process macOS took back is loaded again at once
// (Fork/PinsAwake.swift). Unpinned, it sleeps by the rules here.
//
// Fork (tab-memory): the budget counts pages, and pages are not one size —
// X, Gmail or YouTube hold about a gigabyte each, so ten of them "kept
// easily" on a 16 GB Mac was most of its memory. A page that heavy (`heavy`:
// a thirty-second of the Mac's memory, half a gigabyte on 16 GB)
// goes at the half hour whatever the budget says, and so does a space's own
// tab, which otherwise waits for memory pressure: the Gmail a launch warmed
// for a space nobody went to held 980 MB all day. A tab an agent opened for
// itself goes at the half hour too, once the agent is done with it.
//
// When macOS says memory is short, the half hour shrinks: to five minutes on
// a warning, to nothing when it is critical. Fork (pins-short): and for ten
// minutes after, a big pin left two hours may doze ("Let big pins sleep") —
// never on the clock alone. Fork (pins-hidden): unless you opt in to "Let
// pinned tabs sleep after 2 hours hidden" (off by default): then any pin left
// two hours goes on the clock, with every exemption below (`SleepRule`).
//
// Fork (idle-memory): the budget counts bytes too. The pages that may sleep
// — every loaded page but the pins — keep at most `footprintBudget` between
// them (a sixteenth of the Mac's memory, 1.5 GB on 24 GB): past it, tabs left
// half an hour go, longest-left first, until what is left fits, a space's own
// tab included. Under it, a space's own tab still waits for memory pressure.

extension Browser {
    /// How long a tab has to go without being looked at. Half an hour, or
    /// `sleep.after` in seconds — for the bench and the measurements.
    static var sleepAfter: TimeInterval {
        let set = Store.settings.double(forKey: "sleep.after")
        return set > 0 ? set : 30 * 60
    }

    /// How many pages stay loaded however long they're left: two for every
    /// three gigabytes of memory (24 on 36 GB, 10 on 16), at least 6 and at
    /// most 40 — or `sleep.keep`, for the bench.
    static var awakeBudget: Int {
        let set = Store.settings.integer(forKey: "sleep.keep")
        if set > 0 { return set }
        let gigabytes = Int(ProcessInfo.processInfo.physicalMemory / 1_073_741_824)
        return min(40, max(6, gigabytes * 2 / 3))
    }

    /// A page whose process holds this much goes at the half hour whatever
    /// the budget says: a thirty-second of this Mac's memory (512 MB on
    /// 16 GB, 1.1 GB on 36 — a Mac with memory to spare keeps more of its
    /// pages), at least 500 MB — or `sleep.heavy` in megabytes, for the bench.
    static var heavy: UInt64 {
        let set = Store.settings.integer(forKey: "sleep.heavy")
        if set > 0 { return UInt64(set) * 1_048_576 }
        return max(500 * 1_048_576, ProcessInfo.processInfo.physicalMemory / 32)
    }

    /// Left this long, a page goes whatever the budget says.
    static let sleepCeiling: TimeInterval = 12 * 3600

    /// Fork (over-budget): while more pages are loaded than the budgets
    /// keep, a tab left this long may go to bring them back inside — five
    /// minutes, not the half hour (or `sleep.after`, if shorter, for the
    /// bench). Twenty tabs looked through held 2.7 GB for the half hour
    /// after (perf/baseline.py); a tab woken comes back under its picture
    /// (Fork/Covers.swift). The heavy, the hot and the agent's still wait
    /// for the half hour; a tab under both budgets never goes for this.
    static var overBudgetAfter: TimeInterval { min(sleepAfter, 5 * 60) }

    /// Fork (idle-memory): what the pages that may sleep keep between them:
    /// a sixteenth of this Mac's memory, at least 1 GB — or `sleep.budget`
    /// in megabytes, for the bench.
    static var footprintBudget: UInt64 {
        let set = Store.settings.integer(forKey: "sleep.budget")
        if set > 0 { return UInt64(set) * 1_048_576 }
        return max(1_073_741_824, ProcessInfo.processInfo.physicalMemory / 16)
    }

    /// Started once, at launch.
    func watchForSleep() {
        let every = min(60, max(5, Browser.sleepAfter / 4))
        let timer = Timer(timeInterval: every, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                _ = self?.sleepIdle()
                self?.dropBackForward()
            }
        }
        timer.tolerance = every / 4
        RunLoop.main.add(timer, forMode: .common)
        dozing = timer

        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                guard let self, let event = self.pressure?.data else { return }
                PinsAwake.shortUntil = Date().addingTimeInterval(10 * 60) // Fork (pins-short): big pins may doze now, and for ten minutes
                _ = self.sleepIdle(within: event.contains(.critical) ? 0 : 5 * 60)
            }
        }
        source.resume()
        pressure = source
    }

    /// Every tab that has gone long enough without being looked at, the one
    /// left longest first — beyond the budget only, unless memory is short
    /// (`given`) or the bench set its own `sleep.after`. The tabs it chose.
    /// `after` is the bench's shorter wait, everything else as it would be.
    @discardableResult
    func sleepIdle(within given: TimeInterval? = nil, after: TimeInterval? = nil) -> [Tab] {
        guard prefs.sleepsTabs else { return [] }
        let wait = given ?? after ?? Browser.sleepAfter
        let now = Date()
        var seen = Set<Tab.ID>()
        let candidates = (Windows.all.flatMap(\.tabs) + Spaces.shared.parkedTabs).filter { seen.insert($0.id).inserted }
        let bench = given != nil || Store.settings.double(forKey: "sleep.after") > 0
        // Fork (over-budget): the budgets may take a tab sooner (SleepPlan.after).
        let soonest = bench ? wait : min(wait, Browser.overBudgetAfter)
        let rested = candidates.filter { now.timeIntervalSince($0.touched) >= soonest && awake(because: $0) == nil }
        // Fork (tab-memory): weighed once, and only the ones that could go.
        // A tab an agent opened and is done with goes the same way: nobody
        // chose to keep it loaded.
        let heavy = Set(rested.filter {
            // Fork (covers): a pin here may doze (awake(because:)): it goes whatever the budget says.
            $0.pin != nil || AgentTabs.opened.contains($0.id) || (Heat.shared.weight(of: $0)?.bytes ?? 0) >= Browser.heavy
        }.map(\.id))
        guard !bench else {
            let idle = rested
                // Fork (space-keepalive): a space's own tab waits for memory
                // pressure — unless it is a heavy one.
                .filter { given != nil || !Spaces.shared.remembered($0.id) || heavy.contains($0.id) }
                .sorted { $0.touched < $1.touched }
            for tab in idle { self.sleep(tab) }
            return idle
        }
        // Fork (perf): only as many as there are loaded pages over the budget,
        // any left past the ceiling, any still burning a core with nobody
        // looking (Heat's sustained reading) — under the budget that page
        // kept the fans going for twelve hours — and any heavy one.
        // Fork (idle-memory): and as many as it takes to bring the pages that
        // may sleep inside their footprint budget (`SleepPlan`).
        let loaded = candidates.filter { $0.built != nil && !$0.asleep }
        var pids = Set<pid_t>()
        let bytes = loaded.filter { $0.pin == nil }.reduce(UInt64(0)) { sum, tab in
            guard let weight = Heat.shared.weight(of: tab), pids.insert(weight.pid).inserted else { return sum }
            return sum + weight.bytes
        }
        let plan = SleepPlan(overCount: loaded.count - Browser.awakeBudget,
                             overBytes: Int64(bytes) - Int64(Browser.footprintBudget), ceiling: Browser.sleepCeiling, after: wait)
        let resting = rested.map { tab in
            SleepPlan.Resting(id: tab.id, left: now.timeIntervalSince(tab.touched),
                              bytes: heavy.contains(tab.id) || plan.overBytes > 0 ? Heat.shared.weight(of: tab)?.bytes ?? 0 : 0,
                              remembered: Spaces.shared.remembered(tab.id), heavy: heavy.contains(tab.id), hot: Heat.shared.isHot(tab))
        }
        let ids = Set(plan.choose(resting))
        let chosen = rested.filter { ids.contains($0.id) }.sorted { $0.touched < $1.touched }
        for tab in chosen { self.sleep(tab) }
        return chosen
    }

    /// Fork (bf-cache): a page you navigated away from to another site
    /// stays alive in its own content process, so Back is instant — WebKit's
    /// back/forward cache, a suspended page per step back. Copper kept them
    /// for as long as the tab was loaded: three hops in one tab held three
    /// extra processes, 60–150 MB each (perf/baseline.py, `bench heat` has
    /// no tab for them). A tab left `BackForward.after` lets them go; Back
    /// then loads the page again, from the cache, where it left off.
    func dropBackForward() {
        let now = Date()
        var seen = Set<Tab.ID>()
        for tab in Windows.all.flatMap(\.tabs) + Spaces.shared.parkedTabs where seen.insert(tab.id).inserted {
            guard let web = tab.built, web.responds(to: BackForward.clear) else { continue }
            let onScreen = Windows.all.contains { $0.activeID == tab.id } || Split.shared.has(tab.id)
            guard BackForward.mayDrop(onScreen: onScreen, left: now.timeIntervalSince(tab.touched)) else { continue }
            web.perform(BackForward.clear)
        }
    }

    /// Why a tab has to stay awake — nil when nothing keeps it. The clock is
    /// the caller's business; this is everything else.
    func awake(because tab: Tab) -> String? {
        if Windows.all.contains(where: { $0.activeID == tab.id }) || Split.shared.has(tab.id) { return "on screen" } // Fork: windows — any window's stage
        if tab.pin != nil, !PinsAwake.mayDoze(tab) { return "pinned" } // Fork (pins-awake): always — Tab.sleep(picture:) refuses a pin too; Fork (covers): unless big pins may sleep; Fork (pins-hidden): or one hidden 2 h may
        if Backstage.shared.holds(tab.id) { return "an agent is working in it" } // Fork: agent-tabs
        if TabShare.shared.involves(tab.id) { return "being shared" } // Fork: tab-share — the shared tab and the page sharing it
        if PageMic.shared.serves(tab.id) { return "on a call" } // Fork (page-mic): its page hears Copper's own microphone (Fork/Capture/PageMic.swift)
        if tab.bench { return "a bench tab" }
        if tab.isBlank { return "blank" }
        if tab.asleep { return "already asleep" }
        guard let web = tab.built else { return "no page" }
        if tab.loading { return "still loading" }
        // Fork (pins-hidden): one rule for these, so the tests can say a pin keeps them too.
        if let reason = SleepRule.keeps(noisy: tab.noisy, videoOut: tab.floating || floating == tab.id,
                                        onCall: web.cameraCaptureState != .none || web.microphoneCaptureState != .none,
                                        downloading: downloading.contains(where: { $0.webView === web })) { return reason }
        // A sign-in window hands its answer back to the page that opened it.
        if active?.opener == tab.id { return "the page on screen came from it" }
        return nil
    }

    /// Asks the page whether it holds anything typed, pictures it, then lets
    /// it go — looking again at each step, since each takes a moment and you
    /// may have gone back to the tab in the meantime.
    func sleep(_ tab: Tab, done: ((String) -> Void)? = nil) {
        if let reason = awake(because: tab) {
            done?(reason)
            return
        }
        tab.unsaved { [weak self, weak tab] typed in
            guard let self, let tab else { return }
            if let reason = SleepRule.keeps(typed: typed) {
                done?(reason)
                return
            }
            if let reason = self.awake(because: tab) {
                done?(reason)
                return
            }
            tab.snapshot { [weak self, weak tab] picture in
                guard let self, let tab else { return }
                if let reason = self.awake(because: tab) {
                    done?(reason)
                    return
                }
                if tab.pin != nil { Breadcrumbs.note("pin-doze", [("host", tab.address?.host() ?? "-"), ("mb", String((tab.weighed ?? 0) / 1_048_576))]) }
                tab.sleep(picture: picture, doze: tab.pin != nil) // Fork (covers): a pin got here only if it may doze
                done?("asleep")
            }
        }
    }
}

/// Fork (idle-memory): which of the tabs left long enough go to sleep. Pure,
/// so the tests can say it.
/// What keeps a loaded page awake whoever's it is, a pin let sleep included
/// (Fork: pins-hidden). Pure, for the tests; nil when nothing does.
enum SleepRule {
    static func keeps(noisy: Bool = false, videoOut: Bool = false, onCall: Bool = false, downloading: Bool = false, typed: Bool = false) -> String? {
        if noisy { return "playing sound" }
        if videoOut { return "its video is out" }
        if onCall { return "on a call" }
        if downloading { return "downloading" }
        if typed { return "holding something typed" }
        return nil
    }
}

/// Fork (bf-cache): when a tab's back/forward cache goes. Pure, for the tests.
enum BackForward {
    /// Two minutes off screen.
    static let after: TimeInterval = 2 * 60
    static let clear = NSSelectorFromString("_clearBackForwardCache")

    static func mayDrop(onScreen: Bool, left: TimeInterval) -> Bool { !onScreen && left >= after }
}

struct SleepPlan {
    /// A tab past the half hour with nothing keeping it awake.
    struct Resting {
        let id: UUID
        /// Seconds since it was last looked at.
        let left: TimeInterval
        /// Its page's footprint (0 when not weighed).
        let bytes: UInt64
        /// A space's own tab: the one a switch back lands on.
        let remembered: Bool
        let heavy: Bool
        let hot: Bool
    }

    /// Loaded pages over the count budget.
    var overCount: Int
    /// Bytes the pages that may sleep hold over their footprint budget.
    var overBytes: Int64
    var ceiling: TimeInterval
    /// Fork (over-budget): the half hour. A tab left less than this (but
    /// `Browser.overBudgetAfter`) goes only to bring the budgets back.
    var after: TimeInterval = 0

    /// Longest-left first: any heavy, hot or past the ceiling; any other
    /// while the count is over its budget — never a space's own tab for
    /// that — and any at all while the bytes are over theirs.
    func choose(_ resting: [Resting]) -> [UUID] {
        var count = overCount, bytes = overBytes
        var chosen: [UUID] = []
        for tab in resting.sorted(by: { $0.left > $1.left }) {
            let must = tab.left >= after && (tab.heavy || (!tab.remembered && (tab.hot || tab.left >= ceiling)))
            guard must || (count > 0 && !tab.remembered) || bytes > 0 else { continue }
            chosen.append(tab.id)
            count -= 1
            bytes -= Int64(tab.bytes)
        }
        return chosen
    }
}
