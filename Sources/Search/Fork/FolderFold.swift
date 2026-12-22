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

    struct Move {
        /// How much of the drawer is out: 0 to 1.
        var out: Double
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
    }

    @Published private(set) var moves: [UUID: Move] = [:]

    static var step: CGFloat { GroupedRows.row + GroupedRows.gap }

    /// How far a whole block is pushed down by the drawers in those above it.
    func push(_ block: ColumnBlock, in space: UUID) -> CGFloat {
        moves.values.filter { $0.space == space }.reduce(0) { sum, move in
            sum + move.out * CGFloat(move.rows.filter { $0.key.rawValue < block.rawValue }.values.reduce(0, +)) * FolderFold.step
        }
    }

    /// The most rows a drawer draws: a column's worth.
    static func most(_ browser: Browser) -> Int {
        Int(((SideDrag.of(browser).scroll?.contentView.bounds.height ?? 1000) / step).rounded(.up)) + 1
    }

    func toggle(_ group: TabGroup, in browser: Browser) {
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
        let clip = SideDrag.of(browser).scroll?.contentView
        if moves[id] == nil {
            let most = FolderFold.most(browser)
            var move = Move(out: opening ? 0 : 1, space: Spaces.shared.current(in: browser), rows: rows.mapValues { min($0, most) }, browser: browser)
            if !opening, let clip, let height = clip.documentView?.frame.height {
                let left = height - CGFloat(rows.values.reduce(0, +)) * FolderFold.step - clip.bounds.height
                move.lift = max(0, clip.bounds.minY - max(0, left))
            }
            moves[id] = move
            if move.lift > 0, let clip { clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY - move.lift)) }
        }
        moves[id]?.click += 1
        let click = moves[id]?.click
        // On screen where it stands before it moves from there; and before the
        // change, whose own animation (the folder's glyph) would take the
        // header along at its own pace.
        layOut()
        change()
        // No bounce: an overshoot would show as the whole column rocking. And
        // done when it stands still: called done earlier it had points to go.
        withAnimation(.spring(Spring(duration: 0.3, bounce: 0)), completionCriteria: .removed) { moves[id]?.out = opening ? 1 : 0 } completion: { [weak self] in
            guard let self, let move = moves[id], move.click == click else { return }
            moves[id] = nil
            layOut()
            // Shut and opened again at the foot: the scroll goes back with it.
            if opening, move.lift > 0, let clip { clip.scroll(to: NSPoint(x: clip.bounds.minX, y: clip.bounds.minY + move.lift)) }
        }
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

    func body(content: Content) -> some View { content.offset(y: fold.push(block, in: space)) }
}

/// The whole column, lifted while a folder shuts at its foot.
struct DrawerLift: ViewModifier {
    let browser: Browser
    @ObservedObject private var fold = FolderFold.shared

    func body(content: Content) -> some View {
        content.offset(y: -fold.moves.values.filter { $0.browser === browser }.reduce(0) { $0 + $1.lift * $1.out })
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
