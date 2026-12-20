import Foundation
import Testing
@testable import Search

// What an action changed, the budgeted snapshot, a repeat snapshot as a diff
// and error codes (Fork/MCP/Changes.swift). The bench (2026-12-20): after a
// click that only said "Clicked e1.", agents read the page again 42 times in 24 runs.

private let page = """
- navigation
  - link "Home" [ref=e1] /url: /
  - link "Next" [ref=e2] /url: /page/2/
- main
  - heading "Quotes" [level=1]
  - text "The world as we have created it"
  - textbox "Search" [ref=e3]
"""

struct ChangeReportTests {
    @Test func aClickReportsWhatChangedWithRefs() {
        let after = page.replacingOccurrences(of: #"textbox "Search" [ref=e3]"#, with: #"textbox "Search" [ref=e3] [value="tea"]"#)
            + "\n  - dialog \"Signed in\"\n    - button \"Close\" [ref=e9]"
        let d = Tools.Changes.diff(page, after)
        #expect(d.added.map(\.ref) == [nil, "e9"])
        #expect(d.changed.map(\.now.ref) == ["e3"])
        #expect(d.removed.isEmpty)
        let shot = { (doc: String, text: String) in Tools.Changes.Shot(doc: doc, text: text) }
        let report = Tools.Changes.report(shot("d1", page), shot("d1", after))
        #expect(report.hasPrefix("### Changes (2 added, 1 changed, 0 removed"))
        #expect(report.contains(#"+ button "Close" [ref=e9]"#))
        #expect(report.contains(#"~ textbox "Search" [ref=e3] [value="tea"]"#))
        #expect(report.contains("untrusted")) // fenced: the page wrote it
        #expect(Tools.Changes.report(shot("d1", page), shot("d1", page)).contains("No change seen in the page's snapshot"))
        // A snapshot cut at its node limit says what it could not check.
        let cut = page + "\n… (truncated at 600 nodes; pass a selector or interactive: true for less)"
        #expect(Tools.Changes.report(shot("d1", cut), shot("d1", cut)).contains("beyond the first 600 nodes, not checked"))
        // Only Copper's ref counts: one inside a name the page wrote is not one.
        #expect(Tools.Changes.Line(#"  - button "Go" [ref=e2] [active]"#).ref == "e2")
        #expect(Tools.Changes.Line(#"- text "click [ref=e5] now""#).ref == nil)
        #expect(Tools.Changes.Line(#"- link "a \" [ref=e9]" [ref=e3]"#).ref == "e3")
        #expect(Tools.Changes.Line("[ref=e1] plain words").ref == nil)
        // Another document: its snapshot, never a diff against refs that are gone.
        let next = Tools.Changes.report(shot("d1", page), shot("d2", page))
        #expect(next.hasPrefix("### New page"))
        #expect(next.contains(#"link "Next" [ref=e2]"#))
        // A diff is capped, and says how many more there are.
        let many = (1...60).map { "- button \"B\($0)\" [ref=x\($0)]" }.joined(separator: "\n")
        let capped = Tools.Changes.render(Tools.Changes.diff(page, page + "\n" + many), cap: 40)
        #expect(capped.count == 41)
        #expect(capped.last?.contains("20 more") == true)
    }

    @Test func aBigSnapshotIsFittedControlsFirstInWholeLines() {
        var lines = ["- main"]
        for i in 1...300 { lines.append("  - text \"A long paragraph of page text, line \(i), that goes on and on\"") }
        for i in 1...50 { lines.append("  - list\n    - link \"Link \(i)\" [ref=e\(i)]") }
        let text = lines.joined(separator: "\n")
        let fitted = Tools.Budget.fit(text, limit: 6000)
        #expect(fitted.text.count <= 6000)
        #expect((1...50).allSatisfy { fitted.text.contains("[ref=e\($0)]") }) // every control kept, with its list
        #expect(fitted.text.hasPrefix("- main"))
        #expect(fitted.notice?.contains("50/50 controls") == true)
        #expect(fitted.notice?.contains("full: true") == true)
        #expect(fitted.text.split(separator: "\n").allSatisfy { text.contains($0) }) // whole lines only
        #expect(Tools.Budget.fit(page, limit: 12_000).notice == nil)
        #expect(Tools.Budget.fit(text, limit: 100_000, maxLines: 150).text.split(separator: "\n").count <= 150)
    }

    @MainActor @Test func progressFramesScrubASecretBeforeCuttingIt() {
        // A secret across the goal's 300-character cut: scrubbed whole first, so no part survives.
        let tab = UUID(), secret = "Zq9!Secret-Value-77"
        AgentSecrets.remember(secret, tab: tab)
        defer { AgentSecrets.forget(tab: tab) }
        let goal = String(repeating: "a", count: 290) + " " + secret
        let run = Drive.Run(id: UUID(), driver: .jev, who: Drive.Who.plain(.jev), goal: goal, tabID: tab, started: Date(),
                            status: .running, note: "typed \(secret)", cycles: [], url: "https://a.test/", title: "A")
        let json = String(decoding: try! JSONSerialization.data(withJSONObject: JevProgress.build(run)), as: UTF8.self)
        #expect(!json.contains("Zq9!") && !json.contains("Value-77"))
    }

    @MainActor @Test func aRepeatSnapshotIsDiffedOnlyForTheCallerWhoSawItAndOnlyForAWhile() {
        let tab = UUID(), now = Date()
        Tools.Changes.shown[Tools.Changes.shownKey(tab, caller: "claude:1")] = ("d1", "s", page, now)
        #expect(Tools.Changes.lastShown(tab, caller: "claude:1", now: now)?.text == page)
        #expect(Tools.Changes.lastShown(tab, caller: "subagent:2", now: now) == nil) // another session never saw it
        #expect(Tools.Changes.lastShown(tab, caller: "claude:1", now: now.addingTimeInterval(121)) == nil) // two minutes on: whole again
    }

    @Test func aRepeatSnapshotOfTheSamePageIsItsDiff() {
        let last = (doc: "d1", scope: "|false|600|", text: page)
        let small = page + "\n  - link \"More\" [ref=e4]"
        let said = Tools.Changes.since(last, doc: "d1", scope: "|false|600|", text: small)
        #expect(said?.contains(#"+ link "More" [ref=e4]"#) == true)
        #expect(said?.contains("refs still valid") == true)
        #expect(Tools.Changes.since(last, doc: "d1", scope: "|false|600|", text: page)?.contains("No changes") == true)
        #expect(Tools.Changes.since(last, doc: "d2", scope: "|false|600|", text: small) == nil) // another document
        #expect(Tools.Changes.since(last, doc: "d1", scope: "|true|600|", text: small) == nil) // another scope
        let redrawn = (1...8).map { "- link \"L\($0)\" [ref=z\($0)]" }.joined(separator: "\n")
        #expect(Tools.Changes.since(last, doc: "d1", scope: "|false|600|", text: redrawn) == nil) // mostly changed: whole
    }

    @Test func commonFailuresSayACodeAndARemedy() {
        // Codes are set where a failure is thrown, never guessed from its words.
        let stale = Tools.Remedies.tagged(Tools.Failure(text: "ref:e12: no element for ref:e12.", code: "stale_ref"))
        #expect(stale.contains("(stale_ref)\nremedy: take a fresh browser_snapshot"))
        #expect(Tools.Remedies.tagged(Tools.Failure(text: stale, code: "stale_ref")) == stale) // never twice
        #expect(Tools.Remedies.tagged(Tools.Page.Failure(text: "ref:e3: covered by div#wall", code: "covered")).contains("(covered)"))
        #expect(Tools.Remedies.tagged(Tools.Failure(text: "JavaScript: TypeError: x is undefined")) == "JavaScript: TypeError: x is undefined")
        #expect(Tools.Remedies.tagged(Tools.Failure(text: "This tab is in no group. browser_groups list shows the groups")).contains("remedy") == false)
        #expect(Tools.Remedies.tagged(Tools.Failure(text: "something new went wrong")) == "something new went wrong")
    }

    @MainActor @Test func theCoreToolsStayLoadedAndBatchIsOffered() {
        let listed = Tools.listed(Tools.offered(jev: false, canvas: false))
        let loaded = Set(listed.filter { ($0["_meta"] as? [String: Any])?["anthropic/alwaysLoad"] as? Bool == true }.compactMap { $0["name"] as? String })
        #expect(loaded == Tools.core)
        #expect(Tools.core.isSubset(of: Set(listed.compactMap { $0["name"] as? String })))
        #expect(Tools.instructions(jev: false).contains("browser_batch"))
        // A batch draws no row of its own in the pane: each call in it does (Tools.batch).
        #expect(Drive.shared.began(call: "browser_batch", args: [:], by: .agent("Claude Code"), tab: nil) == nil)
    }
}
