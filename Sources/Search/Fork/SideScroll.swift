import AppKit
import SwiftUI

// Fork (sidebar-smooth): the column's scroll, in AppKit.
//
// A SwiftUI ScrollView tells SwiftUI on every frame of a scroll that its
// content moved, and SwiftUI then works out every row's transform, hit
// region, hover and geometry reading again; every wheel event's hit test
// made it do so once more. With 60 rows that was ~6 ms of main thread a
// frame (a 120 Hz frame has 8.3) and it grew with the rows, bodies or not.
//
// Here the rows live in a hosting view of their own inside an NSScrollView.
// A scroll step moves the clip view and Core Animation draws it; what the
// step asks of SwiftUI (AppKit's geometry-in-window note, which SwiftUI
// turns into a constraints and a layout pass) is put off until the column
// has stood still a moment, or something other than a wheel is hit-tested
// there. A wheel event's hit test stops at the scroll view rather than
// asking SwiftUI which row is under it (perf/README.md, "The column").
//
// Fork (space-perf): every space this window has shown keeps its rows' hosting
// view; a switch hands the scroll view the one it already has rather than
// building the space's rows again (~2 ms a row, both ways, perf/manytabs.py).
// One off screen is out of the window, so SwiftUI leaves it alone until it is
// back and hears the rows as they are then.
struct SideScroll<Content: View>: NSViewRepresentable {
    let drag: SideDrag
    let space: UUID
    let content: Content

    final class Kept {
        var hosts: [UUID: ColumnHost<Content>] = [:]
        /// A kept column's frames the drag reads that aren't keyed by row or
        /// folder (SideDrag): a column back on screen doesn't report them again.
        var frames: [UUID: [CGRect]] = [:]
        var space: UUID?
    }

    func makeCoordinator() -> Kept { Kept() }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = ColumnScrollView()
        scroll.contentView = ColumnClip()
        scroll.drawsBackground = false
        scroll.contentView.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.hasHorizontalScroller = false
        // Fork (scroll-bounce): elastic up and down, never sideways (the space swipe owns that axis).
        scroll.verticalScrollElasticity = .allowed
        scroll.horizontalScrollElasticity = .none
        show(space, in: scroll, kept: context.coordinator)
        drag.scroll = scroll
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let kept = context.coordinator
        let ids = Set(Spaces.shared.all.map(\.id))
        if kept.hosts.keys.contains(where: { !ids.contains($0) }) { // a deleted space's rows go with it
            kept.hosts = kept.hosts.filter { ids.contains($0.key) }
            kept.frames = kept.frames.filter { ids.contains($0.key) }
        }
        if kept.space != space { show(space, in: scroll, kept: kept) } else { kept.hosts[space]?.rootView = content }
        drag.scroll = scroll
    }

    private func show(_ space: UUID, in scroll: NSScrollView, kept: Kept) {
        let clip = scroll.contentView
        // The scroll keeps its offset across a switch, as far as the new rows
        // allow — what the space slide's preview of the column expects.
        let origin = clip.bounds.origin
        if drag.active { drag.end() } // a row in the hand doesn't outlive its column
        if let old = kept.space { kept.frames[old] = [drag.saved, drag.header, drag.seam, drag.slotFrame] }
        if let f = kept.frames[space] { (drag.saved, drag.header, drag.seam, drag.slotFrame) = (f[0], f[1], f[2], f[3]) }
        let host: ColumnHost<Content>
        if let had = kept.hosts[space] {
            host = had
            host.rootView = content
        } else {
            host = ColumnHost(rootView: content)
            host.translatesAutoresizingMaskIntoConstraints = false
        }
        // Only activate clip-edge constraints when attaching a host whose width
        // isn't already constrained to this clip view.
        let needConstraints = host.superview !== clip
        scroll.documentView = host
        if needConstraints {
            NSLayoutConstraint.activate([
                host.topAnchor.constraint(equalTo: clip.topAnchor),
                host.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
                host.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
            ])
        }
        clip.scroll(to: origin)
        scroll.reflectScrolledClipView(clip)
        kept.hosts[space] = host
        kept.space = space
    }
}

/// A wheel over the column goes to the scroll view itself: asking the rows'
/// hosting view which row is under it made SwiftUI catch up on the scroll.
final class ColumnScrollView: NSScrollView {
    /// `bench wheel` hands its events to the window, where NSApp's current event is not them.
    @MainActor static var benchWheel = false
    @MainActor static var wheeling: Bool { benchWheel || NSApp.currentEvent?.type == .scrollWheel }

    /// The first window's column, for the bench and previews.
    @MainActor static weak var column: NSScrollView?
    /// Every window's column — the layer a space switch slides (`SpaceSlide.ride`).
    @MainActor static let columns = NSMapTable<NSWindow, NSScrollView>.weakToWeakObjects()

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        if window == Links.window { ColumnScrollView.column = self }
        ColumnScrollView.columns.setObject(self, forKey: window)
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard ColumnScrollView.wheeling, frame.contains(point) else { return super.hitTest(point) }
        return self
    }

    /// `groups film`: the column as it is drawn at this moment, to a PNG.
    @MainActor static func picture(to path: String) {
        // A pixel a point: quick enough to picture a third of a second many times.
        guard let view = column, let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width), pixelsHigh: Int(view.bounds.height),
                                                            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        DispatchQueue.global(qos: .utility).async { try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) }
    }

    /// `spaces scroll`: the column's scroll view as it stands.
    @MainActor static func script(_ arg: String) -> [String: Any] {
        guard let scroll = column else { return ["error": "no column"] }
        func name(_ e: NSScrollView.Elasticity) -> String { e == .allowed ? "allowed" : e == .none ? "none" : "automatic" }
        return ["y": Double(scroll.contentView.bounds.minY.rounded()),
                "visible": Double(scroll.contentView.bounds.height.rounded()),
                "document": Double((scroll.documentView?.frame.height ?? 0).rounded()),
                "vertical": name(scroll.verticalScrollElasticity), "horizontal": name(scroll.horizontalScrollElasticity)]
    }
}

/// While the clip view takes a scroll step, the rows' hosting view keeps
/// what SwiftUI asks of it for later (`ColumnHost`); a tenth of a second
/// after the last step, SwiftUI hears where the rows went.
final class ColumnClip: NSClipView {
    @MainActor static private(set) var stepping = false
    private var settle: DispatchWorkItem?
    /// Fork (folder-fold): a folder shutting near the foot of the column. The
    /// rows end higher at once, and the scroll would jump up to meet them; it
    /// goes there on the folder's own curve instead.
    private var fold: Fold?
    private struct Fold {
        let link: CADisplayLink
        let clicked: CFTimeInterval
        let from: CGFloat
        /// Where this put the scroll last; anywhere else, the wheel has it.
        var at: CGFloat
        /// When the rows began to move: the pass that made the column shorter.
        var began: CFTimeInterval?
    }

    func follow() {
        fold?.link.invalidate()
        let link = displayLink(target: self, selector: #selector(step))
        fold = Fold(link: link, clicked: CACurrentMediaTime(), from: bounds.minY, at: bounds.minY)
        link.add(to: .main, forMode: .common)
    }

    @objc private func step() {
        guard var now = fold else { return }
        let time = CACurrentMediaTime()
        let end = max(0, (documentView?.frame.height ?? 0) - bounds.height)
        if now.began == nil, now.from > end { now.began = time }
        // Over, or nothing to make up, or no longer ours to move: the wheel
        // has it, or the rows came back (a second click, another space).
        guard bounds.minY == now.at, now.began == nil || end < now.from, time - (now.began ?? now.clicked) < (now.began == nil ? 0.1 : 0.6) else {
            now.link.invalidate()
            fold = nil
            return scroll(to: constrainBoundsRect(bounds).origin)
        }
        if let began = now.began {
            super.scroll(to: NSPoint(x: bounds.minX, y: now.from + (end - now.from) * FolderFold.spring.value(target: 1.0, time: time - began)))
            now.at = bounds.minY
        }
        fold = now
    }

    /// The link holds this view, and is only heard from on a display.
    override func viewWillMove(toWindow window: NSWindow?) {
        super.viewWillMove(toWindow: window)
        guard window == nil else { return }
        fold?.link.invalidate()
        fold = nil
    }

    override func constrainBoundsRect(_ proposed: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposed)
        if fold != nil { rect.origin.y = max(0, proposed.minY) }
        return rect
    }

    override func scroll(to newOrigin: NSPoint) {
        ColumnClip.stepping = true
        super.scroll(to: newOrigin)
        ColumnClip.stepping = false
        settle?.cancel()
        let work = DispatchWorkItem { [weak self] in (self?.documentView as? ColumnCatchUp)?.catchUp() }
        settle = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
    }
}

@MainActor protocol ColumnCatchUp: AnyObject { func catchUp() }

final class ColumnHost<Content: View>: NSHostingView<Content>, ColumnCatchUp {
    /// A scroll step asked for a pass that has not been given yet.
    private var owed = false
    override var needsLayout: Bool {
        get { super.needsLayout }
        set { if newValue, ColumnClip.stepping { owed = true } else { super.needsLayout = newValue } }
    }

    override var needsUpdateConstraints: Bool {
        get { super.needsUpdateConstraints }
        set { if newValue, ColumnClip.stepping { owed = true } else { super.needsUpdateConstraints = newValue } }
    }

    func catchUp() {
        guard owed else { return }
        owed = false
        needsUpdateConstraints = true
        needsLayout = true
    }

    /// A click, a hover or a drop lands on the row that is there now, not
    /// where SwiftUI last saw it.
    override func hitTest(_ point: NSPoint) -> NSView? {
        if owed, !ColumnScrollView.wheeling {
            catchUp()
            updateConstraintsForSubtreeIfNeeded()
            layoutSubtreeIfNeeded()
        }
        return super.hitTest(point)
    }
}

/// The animations the column's rows had from the window's views, on their
/// own hosting view: an implicit animation does not cross into another one.
struct ColumnMotion<Content: View>: View {
    let browser: Browser
    @ViewBuilder let content: () -> Content

    var body: some View {
        content()
            .animation(Motion.glide, value: browser.editingTab)
            .animation(Motion.settle, value: browser.tabs.map(\.id))
            // Fork (folder-fold): held to the top. AppKit gives the hosting view
            // its new height a beat after the rows have it, and SwiftUI centres
            // rows in a view of another height: a folder opened, and the whole
            // column jumped by half of it and slid back.
            .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
    }
}

extension SideDrag {
    /// Bring a row into sight (`ScrollViewProxy.scrollTo` for the AppKit
    /// scroll): by the least it takes, or with its foot at the column's foot.
    @MainActor func reveal(_ id: Tab.ID, bottom: Bool, gliding: Bool) {
        guard let scroll, let doc = scroll.documentView else { return }
        doc.layoutSubtreeIfNeeded()
        guard let frame = rows[id] else { return }
        let clip = scroll.contentView
        let row = frame.offsetBy(dx: SideBar.inset, dy: SideBar.contentTop)
        let view = clip.bounds
        var y = view.minY
        if bottom || row.maxY > view.maxY { y = row.maxY - view.height } else if row.minY < view.minY { y = row.minY }
        y = min(max(0, y), max(0, doc.frame.height - view.height))
        guard abs(y - view.minY) > 0.5 else { return }
        let to = NSPoint(x: view.minX, y: y)
        if gliding {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                clip.animator().setBoundsOrigin(to)
            } completionHandler: { scroll.reflectScrolledClipView(clip) }
        } else {
            clip.scroll(to: to)
            scroll.reflectScrolledClipView(clip)
        }
    }
}
