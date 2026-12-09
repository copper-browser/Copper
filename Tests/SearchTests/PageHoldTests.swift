import AppKit
import Testing
import WebKit
@testable import Search

// A page coming onto the stage keeps the one going out under it until it has
// drawn (Stage.swift, StageView `hold`; Fork: page-hold) — only a page that
// has drawn before and was out of a window a second or more, or comes in with
// a space switch (`StageView.holds`; Fork: space-perf).

@Suite("The page going out stays until the one coming in has drawn")
@MainActor
struct PageHoldTests {
    private func stage() -> (NSWindow, StageView) {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 400, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let stage = StageView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        window.contentView = stage
        return (window, stage)
    }

    private func page() -> PageView { PageView(frame: .zero, configuration: WKWebViewConfiguration()) }

    @Test("A page back on the stage within a second swaps in one frame; one out longer is held; cut-short hold restores visibility")
    func holdRulesAndCutShort() async throws {
        let (window, stage) = stage()
        defer { window.close() }
        // Fresh unpainted page takes stage at once, then fades in.
        let old = page()
        stage.show(old)
        let fresh = page()
        fresh.holdForFirstFrame()
        if fresh.unpainted {
            stage.show(fresh)
            #expect(stage.subviews == [fresh])
            #expect(fresh.alphaValue == 0)
            fresh.showFirstFrame()
            try await Task.sleep(for: .milliseconds(300))
            #expect(fresh.alphaValue == 1)
        }
        // Cut short by leaving window never leaves the page unseen.
        let one = page(), two = page()
        stage.show(one)
        stage.show(two)
        window.contentView = nil
        stage.layout()
        window.contentView = stage
        stage.layout()
        try await Task.sleep(for: .milliseconds(350))
        #expect(two.superview === stage && two.alphaValue == 1 && stage.subviews == [two])
        // Back inside a second: no hold; out >1s: held.
        stage.show(one)
        #expect(stage.subviews == [one] && one.alphaValue == 1)
        try await Task.sleep(for: .milliseconds(1050))
        #expect(StageView.holds(two))
    }
}
