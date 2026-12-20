import AppKit
import Foundation
import Testing
import WebKit
@testable import Search

// The change report on a real page (Tools.Changes.reporting) and
// browser_batch's order and stops (Tools.runBatch). One WebKit tab is shared
// by the page checks: each spawn is slow.

@MainActor private var held: [AnyObject] = []

@MainActor
private func tab(_ html: String) async throws -> Tab {
    _ = NSApplication.shared
    let tab = Tab()
    let web = tab.web
    web.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
    let window = NSPanel(contentRect: web.frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = web
    window.orderBack(nil)
    held.append(window)
    try await load(web, html)
    return tab
}

@MainActor
private func load(_ web: WKWebView, _ html: String) async throws {
    web.loadHTMLString(html, baseURL: URL(string: "https://report.test/"))
    for _ in 0..<300 {
        if !web.isLoading, (try? await web.evaluateJavaScript("document.readyState")) as? String == "complete" { break }
        try await Task.sleep(nanoseconds: 10_000_000)
    }
}

struct ChangeReportPageTests {
    @MainActor @Test func reportsChangesNewPagesAndStopsAtAQuestionFramesAndItsNodeLimit() async throws {
        let t = try await tab(#"<button id="b" onclick="document.body.insertAdjacentHTML('beforeend','<a href=/x>Added link</a>')">Add</button><p>Hello</p>"#)

        // A change: the added link, with its ref.
        var said = try await Tools.Changes.reporting(t) {
            _ = try await t.web.evaluateJavaScript("document.getElementById('b').click()")
            return "Clicked."
        }
        var text = said.compactMap { if case .text(let s) = $0 { s } else { nil } }.joined()
        #expect(text.contains("### Changes (1 added"))
        #expect(text.contains(#"+ link "Added link" [ref="#))

        // A question open on the tab: the answer is the action's own words, at once —
        // no capture waits on a page stopped in an alert (AgentDialogs.report says the rest).
        let started = Date()
        said = try await Tools.Changes.reporting(t, asking: { _ in true }) { "Clicked." }
        #expect(said.count == 1 && Date().timeIntervalSince(started) < 1.2)
        if case .text(let s) = said[0] { #expect(s == "Clicked.") }

        // In a frame: the page's snapshot can't see it, so nothing is claimed.
        said = try await Tools.Changes.reporting(t, framed: true) { "Clicked in f2." }
        if case .text(let s) = said[0] { #expect(s == "Clicked in f2.") }

        // A navigation: the new page's snapshot.
        said = try await Tools.Changes.reporting(t) {
            try await load(t.web, "<h1>Second</h1><a href=/y>Next</a>")
            return "Clicked."
        }
        text = said.compactMap { if case .text(let s) = $0 { s } else { nil } }.joined()
        #expect(text.contains("### New page (earlier refs are gone)") && text.contains(#"link "Next""#))

        // A page past the snapshot's 600 nodes: "no change" says what it could not check.
        try await load(t.web, "<div>" + (1...700).map { "<button>B\($0)</button>" }.joined() + "</div>")
        said = try await Tools.Changes.reporting(t) { "Pressed Escape." }
        text = said.compactMap { if case .text(let s) = $0 { s } else { nil } }.joined()
        #expect(text.contains("No change seen in the page's snapshot") && text.contains("beyond the first 600 nodes, not checked"))
    }

    @MainActor @Test func aBatchRunsInOrderStopsAtTheFirstErrorAndKeepsWhatRan() async throws {
        var ran: [String] = []
        let perform: (String, [String: Any]) async throws -> [Tools.Content] = { name, args in
            ran.append(name)
            if name == "browser_click", args["ref"] as? String == "e9" {
                throw Tools.Failure(text: "ref:e9: no element for ref:e9.", code: "stale_ref")
            }
            return name == "browser_take_screenshot" ? [.image(Data([1]), mime: "image/png"), .text("shot")] : [.text("ok \(name)")]
        }
        let calls: [[String: Any]] = [
            ["tool": "browser_take_screenshot"], ["tool": "browser_click", "args": ["ref": "e9"]], ["tool": "browser_snapshot"],
        ]
        do {
            _ = try await Tools.runBatch(calls, stopped: { nil }, perform: perform)
            Issue.record("the batch should have stopped")
        } catch let stopped as Tools.BatchFailure {
            #expect(ran == ["browser_take_screenshot", "browser_click"]) // in order; nothing after the failure
            #expect(stopped.content.contains { if case .image = $0 { true } else { false } }) // the picture of the call that ran
            #expect(stopped.text.contains("## 2. browser_click failed") && stopped.text.contains("(stale_ref)"))
            #expect(stopped.text.contains("Calls 1–1 already ran") && stopped.text.contains("Calls 3–3 were not run"))
        }
        // All through: every call's answer under its own head.
        ran = []
        let all = try await Tools.runBatch([["tool": "browser_find"], ["tool": "browser_get_text"]], stopped: { nil }, perform: perform)
        #expect(ran == ["browser_find", "browser_get_text"])
        #expect(all.compactMap { if case .text(let s) = $0 { s } else { nil } } == ["## 1. browser_find", "ok browser_find", "## 2. browser_get_text", "ok browser_get_text"])
        // No nesting, no Jev, and Stop is honoured before any call runs.
        for (tool, says) in [("browser_batch", "can't run inside browser_batch"), ("jev_run", "jev_run can't run inside browser_batch")] {
            ran = []
            do { _ = try await Tools.runBatch([["tool": tool]], stopped: { nil }, perform: perform) } catch let stopped as Tools.BatchFailure {
                #expect(ran.isEmpty && stopped.text.contains(says))
            }
        }
        ran = []
        do { _ = try await Tools.runBatch([["tool": "browser_click"]], stopped: { "Stopped by the user" }, perform: perform) } catch let stopped as Tools.BatchFailure {
            #expect(ran.isEmpty && stopped.text.contains("Stopped by the user"))
        }
    }
}
