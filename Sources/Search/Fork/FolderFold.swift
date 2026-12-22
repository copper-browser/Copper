import SwiftUI

// Fork (folder-fold): a folder opens in place.
//
// Nothing above it moves. The rows below slide down on one curve, and the
// folder's own rows, already standing where they belong, show one after
// another as that moving edge clears them; shut, it all runs backwards. They
// used to fade in together at once, through the rows still on their way out.

/// The folder a click is opening or shutting, while it moves.
@MainActor
enum FolderFold {
    /// No bounce: an overshoot would show as the whole column rocking.
    static let spring = Spring(duration: 0.3, bounce: 0)

    private static var folder: UUID?
    private static var until = Date.distantPast

    static func toggle(_ id: UUID, in browser: Browser) {
        move(id, in: browser) { Groups.shared.toggleCollapsed(id) }
    }

    /// Runs `change`, which opens or shuts the folder `id`, on the curve.
    static func move(_ id: UUID, in browser: Browser, _ change: () -> Void) {
        folder = id
        until = Date().addingTimeInterval(0.6)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return change() }
        (SideDrag.of(browser).scroll?.contentView as? ColumnClip)?.follow()
        withAnimation(.spring(spring), change)
    }

    /// Where a row stands in the folder that is moving, if it is in it.
    fileprivate static func place(in folders: [UUID: Place]) -> Place? {
        Date() < until ? folder.flatMap { folders[$0] } : nil
    }

    /// How far below a folder's header a row starts, and how tall all that
    /// the folder shows is, in rows.
    struct Place: Equatable {
        let top: Int
        let height: Int
    }

    /// Each drawn row's place in every folder it is inside, by the row's id.
    static func places(_ rows: [(id: String, depth: Int, folder: UUID?)]) -> [String: [UUID: Place]] {
        var found: [String: [UUID: Place]] = [:]
        var open: [(id: UUID, depth: Int, start: Int)] = []
        func shut(to depth: Int, at y: Int) {
            while let last = open.last, last.depth >= depth {
                for i in last.start..<y { found[rows[i].id, default: [:]][last.id] = Place(top: i - last.start, height: y - last.start) }
                open.removeLast()
            }
        }
        for (y, row) in rows.enumerated() {
            shut(to: row.depth, at: y)
            if let folder = row.folder { open.append((folder, row.depth, y + 1)) }
        }
        shut(to: 0, at: rows.count)
        return found
    }

    /// How much of a row shows with the moving edge `edge` rows below the
    /// header: nothing until it is past the row's middle, where the title of
    /// the row still coming through would touch this one's.
    nonisolated static func shows(_ place: Place, edge: Double) -> Double {
        min(1, max(0, (edge - Double(place.top) - 0.45) / 0.55))
    }
}

/// A row coming or going: with the folder opening or shutting around it, or
/// faded, for any other reason.
struct FolderRowTransition: Transition {
    let folders: [UUID: FolderFold.Place]

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(FolderRowShown(part: phase.isIdentity ? 1 : 0, place: FolderFold.place(in: folders)))
    }
}

private struct FolderRowShown: ViewModifier, Animatable {
    /// How far the folder has opened, or the row has faded in.
    var part: Double
    let place: FolderFold.Place?

    var animatableData: Double {
        get { part }
        set { part = newValue }
    }

    func body(content: Content) -> some View {
        content.opacity(place.map { FolderFold.shows($0, edge: part * Double($0.height)) } ?? part)
    }
}
