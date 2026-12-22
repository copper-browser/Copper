import SwiftUI

// Fork (folder-fold): a folder opens in place, like a drawer.
//
// While one moves, the column is laid out as if it were shut. What it holds
// hangs from its header in one piece, cut off at the drawer's edge, and
// everything below is pushed down to that edge. Edge and push are the same
// number, `out`, so the rows can't run ahead of the room made for them (they
// did when they faded in, each at its own time); and as both only shift what
// is already laid out, a frame costs no layout, however long the column.
// Once it stands still the column is laid out as it now is, which looks the
// same. Nothing above the folder moves.

/// The column's blocks, top to bottom.
enum ColumnBlock: Int { case saved, live, today, foot }

@MainActor
final class FolderFold: ObservableObject {
    static let shared = FolderFold()

    @MainActor struct Move {
        /// How much of the drawer is out: 0 to 1, and where it is going.
        var out: Double
        var opening: Bool
        let space: UUID
        /// The rows it holds in each block; no more than the column shows,
        /// so a tall folder's edge is on screen for the whole of the move.
        let rows: [ColumnBlock: Int]
        /// Shut near the foot of a column, there is less left to scroll. The
        /// scroll is set right at once and the rows are lifted by as much,
        /// to come down with the drawer. In the window that was clicked.
        var lift: CGFloat = 0
        weak var browser: Browser?
        /// A second click takes over from the first.
        var click = 0

        func height(_ blocks: (ColumnBlock) -> Bool = { _ in true }) -> CGFloat {
            CGFloat(rows.filter { blocks($0.key) }.values.reduce(0, +)) * FolderFold.step
        }
    }

    @Published private(set) var moves: [UUID: Move] = [:]

    static var step: CGFloat { GroupedRows.row + GroupedRows.gap }

    /// How far a block is pushed down by the drawers in those above it: now,
    /// and once they stand still.
    func push(_ block: ColumnBlock, in space: UUID) -> (now: CGFloat, end: CGFloat) {
        moves.values.filter { $0.space == space }.reduce((0, 0)) { sum, move in
            let height = move.height { $0.rawValue < block.rawValue }
            return (sum.0 + move.out * height, sum.1 + (move.opening ? height : 0))
        }
    }

    /// The most rows a drawer draws, and that move under one: a column's worth.
    static func most(_ browser: Browser) -> Int {
        Int(((SideDrag.of(browser).scroll?.contentView.bounds.height ?? 1000) / step).rounded(.up)) + 1
    }

    func toggle(_ group: TabGroup, in browser: Browser) {
        // One inside the other can't both be on the move: the other is done.
        for other in moves.keys where other != group.id {
            guard let name = Groups.shared.group(other)?.name else { continue }
            if Folders.below(name, group.name) || Folders.below(group.name, name) { finish(other) }
        }
        let space = Spaces.shared.current(in: browser)
        let loose = browser.tabs.filter { $0.pin == nil }
        var rows: [ColumnBlock: Int] = [:]
        for block in [ColumnBlock.saved, .today] {
            let tabs = loose.filter { Sections.shared.isSaved($0) == (block == .saved) }
            let plan = FolderTree.plan(tabs, homeless: block == .saved ? Groups.shared.homeless(in: space) : [], space: space, open: [group.id])
            rows[block] = GroupedRows.drawers(plan, moving: [group.id]).values.reduce(0) { $0 + $1.count }
        }
        move(group.id, opening: group.collapsed, rows: rows, in: browser) { Groups.shared.toggleCollapsed(group.id) }
    }

    /// Runs `change`, which opens or shuts the folder `id`, as a drawer.
    func move(_ id: UUID, opening: Bool, rows: [ColumnBlock: Int], in browser: Browser, _ change: () -> Void) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return change() }
        if moves[id] == nil {
            let most = FolderFold.most(browser)
            var move = Move(out: opening ? 0 : 1, opening: opening, space: Spaces.shared.current(in: browser),
                            rows: rows.mapValues { min($0, most) }, browser: browser)
            if !opening, let clip = SideDrag.of(browser).scroll?.contentView, let height = clip.documentView?.frame.height {
                let left = height - CGFloat(rows.values.reduce(0, +)) * FolderFold.step - clip.bounds.height
                move.lift = max(0, clip.bounds.minY - max(0, left))
                moves[id] = move
                if move.lift > 0 { scroll(clip, by: -move.lift) }
            } else {
                moves[id] = move
            }
        }
        moves[id]?.opening = opening
        moves[id]?.click += 1
        let click = moves[id]?.click
        // On screen where it stands before it moves from there; and before the
        // change, whose own animation (the folder's glyph) would take the
        // header along at its own pace.
        layOut()
        change()
        // No bounce: an overshoot would show as the whole column rocking.
        withAnimation(.spring(Spring(duration: 0.3, bounce: 0))) { moves[id]?.out = opening ? 1 : 0 }
        settle(id, click, after: 0.5)
    }

    /// Ends the move once it stands still (by then under a point to go): on
    /// the clock, as an animation in a column off screen never says it is done.
    /// Not under a held button: the row pressed may be the drawer's, and gone
    /// with it, and the click would be lost. (A drag is an ordinary row's: the
    /// drawer's have none.)
    private func settle(_ id: UUID, _ click: Int?, after seconds: TimeInterval) {
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
            guard let self, moves[id]?.click == click else { return }
            let dragging = moves[id]?.browser.map { SideDrag.of($0).active } ?? false
            if NSEvent.pressedMouseButtons != 0, !dragging { settle(id, click, after: 0.05) } else { finish(id) }
        }
    }

    private func finish(_ id: UUID) {
        guard let move = moves.removeValue(forKey: id) else { return }
        layOut()
        // Shut and opened again at the foot: the scroll goes back with it.
        if move.opening, move.lift > 0, let browser = move.browser, Spaces.shared.current(in: browser) == move.space,
           let clip = SideDrag.of(browser).scroll?.contentView {
            scroll(clip, by: move.lift)
        }
    }

    /// The rows hear of it at once, not a tenth of a second on (ColumnClip):
    /// that pass, mid-move, drew the column's first rows at its foot for a frame.
    private func scroll(_ clip: NSClipView, by distance: CGFloat) {
        clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + distance))
        (clip.documentView as? ColumnCatchUp)?.catchUp()
    }

    private func layOut() {
        for case let column as NSScrollView in ColumnScrollView.columns.objectEnumerator() ?? NSEnumerator() {
            column.documentView?.layoutSubtreeIfNeeded()
        }
    }
}

/// A block of the column, pushed down by the drawers above it.
struct DrawerPush: ViewModifier {
    let block: ColumnBlock
    let space: UUID
    @ObservedObject private var fold = FolderFold.shared

    init(_ block: ColumnBlock, in space: UUID) { (self.block, self.space) = (block, space) }

    func body(content: Content) -> some View { content.offset(y: fold.push(block, in: space).now) }
}

/// The whole column: lifted while a folder shuts at its foot, and as tall as
/// it will be while one opens, or its last rows would take no clicks.
struct DrawerRoom: ViewModifier {
    let browser: Browser
    let space: UUID
    @ObservedObject private var fold = FolderFold.shared

    func body(content: Content) -> some View {
        let moves = fold.moves.values.filter { $0.space == space }
        content
            .offset(y: -moves.filter { $0.browser === browser }.reduce(0) { $0 + $1.lift * $1.out })
            .padding(.bottom, moves.reduce(0) { $0 + ($1.opening ? $1.height() : 0) })
    }
}

extension View {
    /// What a moving folder holds, hung under its header (this view) and cut
    /// off at the drawer's edge, `out` of the way to `rows` rows down.
    func drawer(_ out: Double?, rows: Int, @ViewBuilder _ content: () -> some View) -> some View {
        overlay(alignment: .top) {
            if let out {
                VStack(spacing: GroupedRows.gap, content: content)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(height: max(0, out * (CGFloat(rows) * FolderFold.step - GroupedRows.gap)), alignment: .top)
                    // Cut at the edge, not at the sides: a row's shadow reaches past them.
                    .padding(.horizontal, 20).clipped().padding(.horizontal, -20)
                    .offset(y: FolderFold.step)
            }
        }
    }
}
