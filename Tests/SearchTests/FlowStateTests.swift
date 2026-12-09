import Foundation
import Testing
@testable import Search

// The Move-in sheet's rules (Fork/Flow/FlowState.swift): which source is
// selected and read after the list is refreshed, when an activation re-checks,
// which scan may land, and the event log the sheet regression reads.

private func sources(_ pairs: (String, Bool)...) -> [FlowCandidate] {
    pairs.map { FlowCandidate(id: $0.0, readable: $0.1) }
}

@Suite("Flow sheet: state rules")
struct FlowStateTests {
    @Test("Reconcile: what is selected and read after a refresh")
    func reconcile() {
        func r(_ l: [FlowCandidate], _ selected: String?, _ previewed: String?, _ busy: Bool) -> FlowMachine.Decision {
            FlowMachine.reconcile(sources: l, selected: selected, previewed: previewed, busy: busy)
        }
        // Locked Chrome and readable Arc: Arc is picked and read once; the same list again does nothing.
        let list = sources(("Chrome", false), ("Arc", true))
        #expect(r(list, nil, nil, false) == .init(selected: "Arc", scan: "Arc"))
        #expect(r(list, "Arc", "Arc", false) == .init(selected: "Arc", scan: nil))
        // Two readable sources: nothing is picked for the person.
        let both = sources(("Chrome", true), ("Arc", true))
        #expect(r(both, nil, nil, false) == .init(selected: nil, scan: nil))
        // A refresh keeps the selection, and reads it only if another's counts are showing.
        #expect(r(both, "Chrome", "Chrome", false) == .init(selected: "Chrome", scan: nil))
        #expect(r(both, "Chrome", nil, false) == .init(selected: "Chrome", scan: "Chrome"))
        // Chrome unlocking while Arc is selected does not switch.
        let stay = r(both, "Arc", "Arc", false)
        #expect(stay.selected == "Arc" && stay.scan == nil && !stay.resetPreview)
        // Chrome unlocking when it is the only source selects and reads it.
        #expect(r(sources(("Chrome", false)), nil, nil, false) == .init(selected: nil, scan: nil))
        #expect(r(sources(("Chrome", true)), nil, nil, false) == .init(selected: "Chrome", scan: "Chrome"))
        // The selected source getting locked goes back to the picker.
        let locked = r(sources(("Chrome", false), ("Arc", false)), "Chrome", "Chrome", false)
        #expect(locked.selected == nil && locked.scan == nil && locked.resetPreview)
        // The selected source going away falls back to the only other one.
        #expect(r(sources(("Arc", true)), "Chrome", "Chrome", false) == .init(selected: "Arc", scan: "Arc", resetPreview: true))
        // Nothing changes under a running move.
        #expect(r(sources(("Arc", false)), "Chrome", "Chrome", true) == .init(selected: "Chrome", scan: nil))
        // Equal lists are not republished.
        #expect(!FlowMachine.changed(sources(("Chrome", false)), sources(("Chrome", false))))
        #expect(FlowMachine.changed(sources(("Chrome", false)), sources(("Chrome", true))))
        #expect(FlowMachine.changed(sources(("Chrome", true)), sources(("Chrome", true), ("Arc", true))))
        // Activation re-checks only while open and something is locked.
        #expect(FlowMachine.recheckOnActivation(sources: sources(("Chrome", false), ("Arc", true)), open: true))
        #expect(!FlowMachine.recheckOnActivation(sources: sources(("Chrome", false)), open: false))
        #expect(!FlowMachine.recheckOnActivation(sources: sources(("Chrome", true), ("Arc", true)), open: true))
        #expect(!FlowMachine.recheckOnActivation(sources: [], open: true))
    }

    @Test("Scan ticket: only the newest read for the selected source lands, and closing cancels")
    func scanTicket() {
        var ticket = FlowScanTicket()
        let first = ticket.issue(for: "Chrome")
        let second = ticket.issue(for: "Chrome")
        #expect(!ticket.accepts(first, for: "Chrome", selected: "Chrome"))
        #expect(ticket.accepts(second, for: "Chrome", selected: "Chrome"))
        // A read for a source the person left is dropped.
        var two = FlowScanTicket()
        let chrome = two.issue(for: "Chrome")
        let arc = two.issue(for: "Arc")
        #expect(!two.accepts(chrome, for: "Chrome", selected: "Arc"))
        #expect(two.accepts(arc, for: "Arc", selected: "Arc"))
        #expect(!two.accepts(arc, for: "Arc", selected: "Chrome"))
        // Closing the sheet cancels the read in flight.
        var closing = FlowScanTicket()
        let number = closing.issue(for: "Arc")
        closing.cancel()
        #expect(!closing.accepts(number, for: "Arc", selected: "Arc"))
        #expect(closing.source == nil)
    }

    @Test("Event log: sheets never overlap, scans count per open, only the newest entries stay")
    func eventLog() {
        var log = FlowEvents()
        for at in 0..<2 {
            log.record("open", at: Double(at))
            log.record("present", at: Double(at))
            log.record("close", at: Double(at))
            log.record("dismiss", at: Double(at))
        }
        #expect(!log.overlapping)
        #expect(log.count("present") == 2)
        #expect(log.count("dismiss") == 2)
        // Two presents without a dismiss is overlapping.
        var twice = FlowEvents()
        twice.record("present", at: 0)
        twice.record("present", at: 1)
        #expect(twice.overlapping)
        // Scans are counted per open.
        var scans = FlowEvents()
        scans.record("open", at: 0)
        scans.record("scan", "Arc auto", at: 0)
        scans.record("open", at: 1)
        scans.record("scan", "Arc auto", at: 1)
        #expect(scans.scansPerOpen == 1)
        scans.record("scan", "Arc auto", at: 2)
        #expect(scans.scansPerOpen == 2)
        // The log keeps the newest entries only.
        var long = FlowEvents()
        for i in 0..<(FlowEvents.limit + 50) { long.record("refresh", "\(i)", at: Double(i)) }
        #expect(long.entries.count == FlowEvents.limit)
        #expect(long.entries.first?.detail == "50")
    }

    @Test("Done step lists exactly the switches that were on, and kinds a browser has none of fold into one sentence")
    func doneStep() {
        // An Arc read: 3 tabs, nothing else counted. Its sheet shows three
        // switches (tabs, sign-ins, site data); the rest fold into one line.
        let tab = FlowModel.Tab(url: URL(string: "https://example.com")!, title: "Example")
        let haul = FlowModel.Haul(spaces: [FlowModel.Space(name: "Home", tabs: [tab, tab, tab])])
        let choice = FlowModel.Choice().fitted(to: haul)
        let toggled = FlowStep.steps(for: choice).map(\.category)
        #expect(toggled == [.tabs, .cookies, .localStorage])
        // The move runs only those (Flow.move), so the done step's lines are
        // the summary of the same three.
        var facts = FlowSummary.Facts(source: "Arc")
        facts.tabsChosen = choice.tabs; facts.tabsAdded = 3; facts.spacesMade = 1
        facts.bookmarksChosen = choice.bookmarks; facts.historyChosen = choice.history
        facts.passwordsChosen = choice.passwords; facts.passkeysChosen = choice.passkeys
        facts.cookiesChosen = choice.cookies; facts.storageChosen = choice.localStorage
        facts.extensionsChosen = choice.extensions
        #expect(FlowSummary.lines(facts).map(\.category) == toggled)

        #expect(FlowSheet.keepsNone("Arc", ["Bookmarks", "History", "Passwords"]) == "Nothing else in this Arc profile.")
        #expect(FlowSheet.keepsNone("Arc", ["Extensions"]) == "Nothing else in this Arc profile.")
        #expect(FlowSheet.keepsNone(nil, ["History", "Passkeys"]) == "Nothing else in this browser.")
    }
}
