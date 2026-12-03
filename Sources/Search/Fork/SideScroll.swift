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
struct SideScroll<Content: View>: NSViewRepresentable {
    let drag: SideDrag
    let content: Content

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
        let host = ColumnHost(rootView: content)
        host.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = host
        let clip = scroll.contentView
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: clip.topAnchor),
            host.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: clip.trailingAnchor),
        ])
        drag.scroll = scroll
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        (scroll.documentView as? ColumnHost<Content>)?.rootView = content
        drag.scroll = scroll
    }
}

/// A wheel over the column goes to the scroll view itself: asking the rows'
/// hosting view which row is under it made SwiftUI catch up on the scroll.
final class ColumnScrollView: NSScrollView {
    /// `bench wheel` hands its events to the window, where NSApp's current event is not them.
    @MainActor static var benchWheel = false
    @MainActor static var wheeling: Bool { benchWheel || NSApp.currentEvent?.type == .scrollWheel }

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard ColumnScrollView.wheeling, frame.contains(point) else { return super.hitTest(point) }
        return self
    }
}

/// While the clip view takes a scroll step, the rows' hosting view keeps
/// what SwiftUI asks of it for later (`ColumnHost`); a tenth of a second
/// after the last step, SwiftUI hears where the rows went.
final class ColumnClip: NSClipView {
    @MainActor static private(set) var stepping = false
    private var settle: DispatchWorkItem?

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
            .animation(Motion.glide, value: browser.activeID) // Fork (sidebar-perf): the live row's glide
            .animation(Motion.glide, value: browser.editingTab)
            .animation(Motion.settle, value: browser.tabs.map(\.id))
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
