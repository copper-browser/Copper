import AppKit
import Testing
@testable import Search

// AppKit's own "bring it back on screen" (a full-screen Space switch) goes
// through setFrame(_:display:); a parked window must stay off every display.
@MainActor @Test func aParkedWindowStaysOffEveryDisplay() throws {
    _ = NSApplication.shared
    let screen = try #require(NSScreen.screens.first, "needs a display")
    for window in [Backstage.built(), Room.built()] {
        window.setFrame(NSRect(x: screen.frame.minX + 200, y: screen.frame.minY + 92, width: 800, height: 600), display: false)
        #expect(!Parking.intersectsAScreen(window.frame), "\(type(of: window)) was put on a display")
        #expect(window.frame.size == NSSize(width: 800, height: 600), "the size is kept")
    }
}
