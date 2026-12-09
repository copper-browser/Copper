import AppKit
import QuartzCore
import SwiftUI
import Testing
@testable import Search

// A click's space switch travels in the render server (SpaceSlide `core`,
// Fork: r7 space): one Core Animation move per column, nothing left on the
// column's layer afterwards. And the card a page comes in over keeps its
// wash until the page is whole (SplitWaiting) — no white between the two.

@Suite("A space switch's travel is Core Animation's, and leaves nothing behind")
@MainActor
struct SpaceRideTests {
    @Test("A space slide travels on Core Animation, masks to its edges, and leaves nothing behind")
    func rideAndGroundLeaveNothing() throws {
        let layer = CALayer()
        layer.bounds = CGRect(x: 0, y: 0, width: 326, height: 600)
        let slide = SpaceSlide.shared
        slide.ride(layer, from: 326)
        let move = try #require(layer.animation(forKey: SpaceSlide.rideKey) as? CABasicAnimation)
        #expect(move.keyPath == "transform.translation.x" && move.fromValue as? CGFloat == 326 && move.toValue as? CGFloat == 0)
        #expect(CATransform3DIsIdentity(layer.transform))
        #expect((layer.mask?.animation(forKey: SpaceSlide.rideKey) as? CABasicAnimation)?.fromValue as? CGFloat == -326)
        slide.ride(layer, from: -326)
        #expect((layer.mask?.animation(forKey: SpaceSlide.rideKey) as? CABasicAnimation)?.fromValue as? CGFloat == 326)
        slide.unride()
        #expect(layer.mask == nil && layer.animationKeys() == nil)

        // Own mask stays intact.
        let own = CALayer()
        layer.mask = own
        slide.ride(layer, from: 100)
        #expect(layer.mask === own)
        slide.unride()
        #expect(layer.mask === own && layer.animationKeys() == nil)

        // Ground ride fades out once per slide and clears on nil.
        let box = GroundRide.Box(frame: NSRect(x: 0, y: 0, width: 400, height: 300))
        #expect(box.isHidden && box.layer?.animationKeys() == nil)
        box.show(SpaceTheme(colors: [.init(r: 0.9, g: 0.5, b: 0.3)]), serial: 1, dark: false, span: 240)
        let fade = try #require(box.layer?.animation(forKey: GroundRide.fadeKey) as? CABasicAnimation)
        #expect(!box.isHidden && fade.keyPath == "opacity" && !fade.isRemovedOnCompletion)
        box.show(SpaceTheme(colors: [.init(r: 0.9, g: 0.5, b: 0.3)]), serial: 1, dark: false, span: 240)
        #expect(box.layer?.animation(forKey: GroundRide.fadeKey) === fade)
        box.show(nil, serial: 1, dark: false, span: 240)
        #expect(box.isHidden && box.layer?.animationKeys() == nil)
    }

    /// The top-left of a waiting card, inside its corner: the wash's alpha.
    private func wash(_ host: NSView) -> CGFloat {
        host.layoutSubtreeIfNeeded()
        guard let picture = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return -1 }
        host.cacheDisplay(in: host.bounds, to: picture)
        return picture.colorAt(x: picture.pixelsWide / 2, y: 4)?.alphaComponent ?? -1
    }

    @Test("A waiting card's wash stays under the page until its fade-in is over (grey, then the page — never the white plate)")
    func washOutlastsTheFade() async throws {
        _ = NSApplication.shared
        let tab = Tab()
        let web = tab.web
        guard web.unpainted else { return } // a WebKit without the first-frame event shows a page at once
        let host = NSHostingView(rootView: SplitWaiting(tab: tab).frame(width: 240, height: 160))
        host.frame = NSRect(x: 0, y: 0, width: 240, height: 160)
        let window = NSPanel(contentRect: host.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = host
        window.orderBack(nil)
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(50))
        #expect(wash(host) > 0.9, "before the page has drawn: the card on its wash")
        web.showFirstFrame()
        try await Task.sleep(for: .milliseconds(40))
        #expect(wash(host) > 0.9, "the page is fading in: the wash is still under it")
        try await Task.sleep(for: .milliseconds(Int(PageView.fadeIn * 1000) + 120))
        #expect(wash(host) < 0.1, "the page is whole: nothing left under it")
    }
}
