import SwiftUI

// How groups look in the column: Arc's folders. A header where a run of
// grouped tabs starts — chevron, folder glyph in the group's colour, the
// name, and the count only while it is shut — its rows stepped in under it.
// Which folder sits inside which is read out of the names by
// `FolderTree` (Fork/Folders.swift). The rows themselves are upstream's
// SideRow, untouched; this only decides what goes between them and how far
// in each one starts.

struct GroupedRows: View {
    let browser: Browser
    @ObservedObject var prefs: Preferences
    @ObservedObject var groups = Groups.shared
    @ObservedObject private var fold = FolderFold.shared // Fork (folder-fold)
    @ObservedObject private var heat = Heat.shared // Fork (space-perf): once for the block, not once a row
    @ObservedObject private var drive = Drive.shared // Fork (space-perf): once for the block, not once a row
    @ObservedObject private var benchHover = SideRowHover.shared // Fork (space-perf): once for the block, not once a row
    let pill: Namespace.ID
    let tint: SpaceTint
    /// The sidebar draws the loose list as two blocks (Saved, Today); each
    /// hands in the ids it owns and this draws only those.
    var only: Set<Tab.ID>? = nil
    /// Over the other block its card is drawn by the column (SideDragCard)
    /// and its own place here is left empty.
    var dragTarget: SavedDrop.Target? = nil
    var homeless = false
    /// Where this block starts in the whole loose list, so a drag inside it
    /// moves the tab to the right place in the row and not to the row's top.
    var offset = 0
    /// Which of the sidebar's two blocks this is. A row picked up in one is
    /// over the other as soon as the pointer is (Fork/SavedDrop.swift), and
    /// let go there it crosses the seam, at the place that opened for it.
    var block: SavedDrop.Block? = nil
    /// Told when a row is picked up and put down, so the column knows not
    /// to scroll out from under the hand.
    var holding: ((Bool) -> Void)? = nil

    @State private var dragging: Tab.ID?
    @State private var from = 0
    @State private var travel: CGFloat = 0

    private var drag: SideDrag { SideDrag.of(browser) }

    static var row: CGFloat { 34.ui } // Fork (uitype): Arc's ~34 with 14 pt titles (was 37 with 15); Fork (ardia layout): at the interface size
    static var gap: CGFloat { 4.ui }

    private var loose: [Tab] {
        browser.tabs.filter { $0.pin == nil && (only?.contains($0.id) ?? true) }
    }

    /// What the column draws, top to bottom: a header at the start of each
    /// run, then the run's rows — none of them, nor any folder inside it,
    /// while the folder is shut. Worked out by `FolderTree`.
    private func rows(open: Set<UUID> = [], shut: Set<UUID> = []) -> [FolderRow] {
        let space = Spaces.shared.current(in: browser)
        return FolderTree.plan(loose, homeless: homeless ? groups.homeless(in: space) : [], space: space, open: open, shut: shut)
    }

    /// Fork (folder-fold): what each moving folder holds, by its header's
    /// row; not the rows a split's top one draws for.
    static func drawers(_ rows: [FolderRow], moving: Set<UUID>) -> [FolderRow.ID: [FolderRow]] {
        let hidden = hidden(merged(rows))
        var found: [FolderRow.ID: [FolderRow]] = [:]
        var y = 0
        while y < rows.count {
            defer { y += 1 }
            guard case .head(let group, _, _, let depth, _) = rows[y], moving.contains(group.id) else { continue }
            let first = y + 1
            while y + 1 < rows.count, rows[y + 1].depth > depth { y += 1 }
            found[rows[first - 1].id] = rows[first..<(y + 1)].filter { if case .tab(let tab, _, _, _) = $0 { !hidden.contains(tab.id) } else { true } }
        }
        return found
    }

    /// Fork (polish r5): a kept split whose panes sit next to each other is
    /// one row — the top one's — and the others' rows are not drawn.
    @ObservedObject private var paired = SplitPairs.shared

    /// The top row of each run of a kept split's panes, by id, with the
    /// rest of the run (Fork: ardia split — two or three).
    static func merged(_ rows: [FolderRow], split: (Tab.ID) -> UUID?) -> [Tab.ID: [Tab]] {
        var found: [Tab.ID: [Tab]] = [:]
        var top: (tab: Tab, split: UUID)?
        for row in rows {
            guard case .tab(let tab, _, _, _) = row, let key = split(tab.id) else { top = nil; continue }
            if let top, top.split == key { found[top.tab.id, default: []].append(tab) } else { top = (tab, key) }
        }
        return found
    }

    private static func merged(_ rows: [FolderRow]) -> [Tab.ID: [Tab]] {
        SplitPairs.shared.ids.isEmpty ? [:] : merged(rows) { Split.shared.index[$0] }
    }

    private static func hidden(_ merged: [Tab.ID: [Tab]]) -> Set<Tab.ID> { Set(merged.values.flatMap { $0.map(\.id) }) }

    var body: some View {
        // Fork (folder-fold): a folder on the move is laid out shut, and what
        // it holds hangs from its header (Fork/FolderFold.swift).
        let moving = Set(fold.moves.filter { $0.value.space == Spaces.shared.current(in: browser) }.keys)
        let open = rows(open: moving)
        let rows = moving.isEmpty ? open : self.rows(shut: moving)
        let drawers = moving.isEmpty ? [:] : GroupedRows.drawers(open, moving: moving)
        let pushes = pushes(rows, drawers)
        let merged = GroupedRows.merged(open)
        let hidden = GroupedRows.hidden(merged)
        let saved = block == .saved
        LazyVStack(spacing: GroupedRows.gap) {
            ForEach(rows) { row in
                line(row, merged: merged, hidden: hidden, drawer: drawers[row.id], push: pushes[row.id] ?? 0)
            }
            if saved, let spot = drag.opens(.end, in: dragTarget) { SavedDropPlace(tint: tint, depth: spot.depth) }
        }
        .coordinateSpace(name: "rows")
        // The Saved block's own frame: where it ends, for a row on its way
        // down out of it, whatever is in the hand.
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SavedDrop.space)) } action: { frame in
            if saved { drag.saved = frame }
        }
        .onChange(of: browser.tabs.map(\.id)) { _, _ in
            // Every window's tabs, not this one's: with two windows open,
            // `parkedTabs` leaves out the front window's space, and pruning
            // against it took every tab there out of its folder.
            if saved { groups.prune(keeping: browser.tabs + Spaces.shared.everyTab) }
        }
    }

    /// Fork (folder-fold): how far each row is pushed down by the drawers
    /// above it. Only a column's worth of them move: the rest are out of
    /// sight, stand where they will end up, and cost the move nothing.
    private func pushes(_ rows: [FolderRow], _ drawers: [FolderRow.ID: [FolderRow]]) -> [FolderRow.ID: CGFloat] {
        guard !fold.moves.isEmpty else { return [:] }
        let most = FolderFold.most(browser)
        var push = block == .today ? fold.push(.today, in: Spaces.shared.current(in: browser)) : (now: 0, end: 0)
        var found: [FolderRow.ID: CGFloat] = [:]
        var left = push == (0, 0) ? nil : most
        for row in rows {
            found[row.id] = left == 0 ? push.end : push.now
            if case .head(let group, _, _, _, _) = row, let held = drawers[row.id], let move = fold.moves[group.id] {
                let height = CGFloat(min(held.count, most)) * FolderFold.step
                push = (push.now + move.out * height, push.end + (move.opening ? height : 0))
                left = most
            } else if let rest = left, rest > 0 {
                left = rest - 1
            }
        }
        return found
    }

    @ViewBuilder
    private func line(_ row: FolderRow, merged: [Tab.ID: [Tab]], hidden: Set<Tab.ID>, drawer: [FolderRow]? = nil, push: CGFloat = 0, held inDrawer: Bool = false) -> some View {
        let saved = block == .saved
        let anyHands = !drive.hands.isEmpty
        let activeID = browser.activeID
        let editingID = browser.editingTab
        let renamingID = TabRenaming.shared.target(in: browser) // Fork (tab-names)
        let refusals = browser.refusals
        switch row {
        case .head(let group, let count, _, let depth, let label):
            if saved, let spot = drag.opens(.beforeFolder(group.id), in: dragTarget) { SavedDropPlace(tint: tint, depth: spot.depth) }
            GroupHead(browser: browser, group: group, count: count, label: label, tint: tint)
                .equatable()
                .padding(.leading, CGFloat(depth) * Folders.step)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SavedDrop.space)) } action: { frame in
                    if saved { drag.heads[group.id] = frame }
                }
                .drawer(drawer == nil ? nil : fold.moves[group.id]?.out, rows: drawer?.prefix(FolderFold.most(browser)).count ?? 0) {
                    ForEach(drawer?.prefix(FolderFold.most(browser)) ?? []) { row in AnyView(line(row, merged: merged, hidden: hidden, held: true)) }
                }
                .offset(y: push)
            // Onto the folder: its first place opens under it, open or shut.
            if saved, let spot = drag.opens(.into(group.id), in: dragTarget) { SavedDropPlace(tint: tint, depth: spot.depth) }
        case .tab(let tab, _, _, _) where hidden.contains(tab.id):
            // shortcut: a drag past a merged pair counts its hidden row, so the
            // held row jumps one row there; fold pairs into FolderTree if it matters.
            EmptyView()
        case .tab(let tab, let index, let group, let depth):
            let step = GroupedRows.row + GroupedRows.gap
            let pair = merged[tab.id] ?? []
            let held = dragging == tab.id
            if saved, let spot = drag.opens(.before(tab.id), in: dragTarget) { SavedDropPlace(tint: tint, depth: spot.depth) }
            VStack(spacing: GroupedRows.gap) {
                let editing = editingID == tab.id
                SideRow(
                    browser: browser,
                    tab: tab,
                    live: tab.id == activeID || pair.contains { $0.id == activeID },
                    editing: editing,
                    hot: heat.isHot(tab),
                    inPair: paired.ids.contains(tab.id),
                    hasHands: anyHands && !drive.hands(on: tab.id).isEmpty,
                    benchHover: benchHover.forced == tab.id,
                    refusals: editing ? refusals : 0,
                    renaming: renamingID == tab.id,
                    tint: tint,
                    pill: pill,
                    // Fork (saved-close): the cross (and Close Tab on the
                    // row's menu) is the one close that takes a Saved row
                    // out of Saved; ⌘W only puts it down.
                    close: { Sections.shared.remove(tab, in: browser) },
                    pair: pair,
                    pairLive: pair.first { $0.id == activeID }?.id
                )
                .equatable() // Fork (space-perf): only the rows whose values changed draw again
                .padding(.leading, CGFloat(depth) * Folders.step)
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(SavedDrop.space)) } action: { frame in
                    if dragging != tab.id { drag.rows[tab.id] = frame } // in the hand its frame rides the offset: its home stays put
                }
                // A hair of the folder's colour down the middle of
                // its header's glyph, under the rows it holds. The
                // step in is what says they are inside it; this
                // only says which folder, once two are open at once.
                .overlay(alignment: .leading) {
                    if let group, depth > 0 {
                        RoundedRectangle(cornerRadius: 0.5)
                            .fill(folderTint(group).opacity(0.2))
                            .frame(width: 1)
                            .padding(.vertical, 3)
                            .offset(x: CGFloat(depth - 1) * Folders.step + SideBar.rowInset + 7.5)
                    }
                }
            }
            // In the hand, the row is a card lifted off the column: it
            // passes over other rows, and its title must stay its own.
            .background {
                if held { SideDragCardGround(tint: tint).padding(.leading, CGFloat(depth) * Folders.step) }
            }
            // Over the other block its card is drawn by the column
            // (SideDragCard) and its own place here is left empty.
            .opacity(held && dragTarget != nil ? 0 : 1)
            .animation(nil, value: held && dragTarget != nil)
            .offset(y: held ? travel - CGFloat(index - from) * step : 0)
            .zIndex(held ? 1 : 0)
            .modifier(SideDragLift(held: held)) // Fork (motion): scale 1.02, shadow .12 r8 y3
            .gesture(reorder(tab: tab, index: index, step: step), including: inDrawer ? .subviews : .all)
            .offset(y: push)
            if saved, let spot = drag.opens(.after(tab.id), in: dragTarget) { SavedDropPlace(tint: tint, depth: spot.depth) }
        }
    }

    /// A folder with no colour of its own wears the space's, as Arc's do.
    private func folderTint(_ group: TabGroup) -> Color {
        group.hue.map { Color(hue: $0, saturation: 0.55, brightness: 0.75) } ?? tint.dot
    }

    /// Upstream's reorder, unchanged inside the block but for the drop: a
    /// row let go inside another group's run joins it, and one dragged clear
    /// of its own leaves. With the pointer over the other block it stops
    /// reordering here and a row's room opens where it would land there
    /// (Fork/SavedDrop.swift); let go, it goes there.
    private func reorder(tab: Tab, index: Int, step: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 5, coordinateSpace: .named(SavedDrop.space))
            .onChanged { value in
                if dragging != tab.id {
                    dragging = tab.id
                    from = index
                    holding?(true)
                    if let block { drag.carry(tab.id, from: block, at: value.startLocation.y, in: browser) }
                }
                // Fork (ardia split): over the page, the row is the split's (SplitDrop) and the column lets it be.
                if SplitDrop.shared.hover(tab, at: CGPoint(x: value.location.x + drag.contentLeft, y: value.location.y + drag.contentTop), in: browser) { return drag.move(to: value.startLocation.y, in: browser) }
                travel = value.translation.height
                drag.move(to: value.location.y, in: browser)
                // Saved places a row by the gap it opens (SavedDrop.target),
                // never by counting rows past folders.
                guard drag.target == nil, block != .saved else { return }
                let moved = Int((travel / step).rounded())
                let target = min(max(0, from + moved), loose.count - 1)
                if target != index {
                    withAnimation(Motion.pickup) {
                        browser.move(tab, to: offset + target + browser.pinnedCount)
                    }
                }
            }
            .onEnded { _ in
                let target = drag.target
                drag.end()
                withAnimation(Motion.pickup) {
                    dragging = nil
                    travel = 0
                }
                holding?(false)
                if SplitDrop.shared.drop(tab, in: browser) { return } // Fork (ardia split): let go over the page
                if let target {
                    withAnimation(Motion.pickup) { drag.drop(tab, at: target, in: browser) }
                } else {
                    groups.settle(tab, in: browser)
                }
            }
    }
}

/// A folder's line: fold it, name it, colour it, make another inside it,
/// or let it go.
///
/// A folder is a row like any other row, and that is the whole of its
/// layout: the glyph sits in the row's own 16pt mark column and the name
/// starts where every title on the column starts, so a folder at the top
/// level is flush with the saved tabs around it and only the tabs *inside*
/// it step in — one mark's width, once per level. The chevron costs no
/// width at all: it takes the glyph's place under the pointer, which is
/// where Arc keeps its own, and rotates as the folder opens.
struct GroupHead: View, Equatable {
    let browser: Browser
    var scale = Metrics.ui // Fork (ardia layout): a new interface size draws it again
    let group: TabGroup
    let count: Int
    /// The part of the name below the folder it is in — `BuildrFi`, not
    /// `Misc › BuildrFi`.
    var label: String? = nil
    let tint: SpaceTint

    static func == (a: GroupHead, b: GroupHead) -> Bool {
        a.group == b.group && a.count == b.count && a.label == b.label
            && a.tint.theme == b.tint.theme && a.tint.dark == b.tint.dark && a.tint.night == b.tint.night
            && a.scale == b.scale
    }

    @State private var hovering = false
    @State private var renaming = false
    @State private var adding = false
    @State private var draft = ""

    static func folderGlyph(_ group: TabGroup, tint: SpaceTint) -> some View {
        let colour: Color = (group.hue ?? tint.hue).map {
            Color(hue: $0, saturation: tint.dark ? 0.52 : 0.82, brightness: tint.dark ? 0.82 : 0.66)
        } ?? Palette.muted
        let paper: Color = tint.dark
            ? Color(hue: group.hue ?? tint.hue ?? 0, saturation: 0.10, brightness: 0.90)
            : Color.white.opacity(0.92)
        return ZStack {
            // Fork (folder-fold): both always there, one seen. Swapped, the one
            // going faded where it had been while its header moved on.
            Image(systemName: "folder.fill").foregroundStyle(colour)
                .opacity(group.collapsed ? 1 : 0)
            ZStack {
                Image(systemName: "folder.fill").foregroundStyle(paper)
                Image(systemName: "folder").foregroundStyle(colour)
                Image(systemName: "ellipsis")
                    .font(.system(size: 7.ui, weight: .heavy))
                    .foregroundStyle(colour)
                    .offset(y: 1.5)
            }
            .opacity(group.collapsed ? 0 : 1)
        }
        .font(.system(size: 15.ui))
    }

    /// The mark column: the folder, or — under the pointer, in its place —
    /// the chevron that says which way a click will go.
    private var mark: some View {
        ZStack {
            GroupHead.folderGlyph(group, tint: tint)
                .opacity(hovering ? 0 : 1)

            Image(systemName: "chevron.right")
                .font(.system(size: 9.ui, weight: .semibold))
                .foregroundStyle(tint.muted)
                .rotationEffect(.degrees(group.collapsed ? 0 : 90))
                .opacity(hovering ? 1 : 0)
        }
        .frame(width: 16.ui, height: 16.ui)
    }

    var body: some View {
        HStack(spacing: 0) {
            mark
                .padding(.trailing, 10)
            Folders.title(label ?? group.name)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(tint.ink)
            SharedFolderMark(group: group.id, tint: tint) // Fork (ardia folders): Fork/SharedFoldersUI.swift
            Spacer(minLength: 2)
            // Arc shows no count; a shut folder says how much it holds only
            // when the pointer asks.
            if group.collapsed, count > 0, hovering {
                Text("\(count)")
                    .font(.system(size: 11.ui))
                    .foregroundStyle(tint.muted) // Fork (uitype): words never in faint
                    .padding(.trailing, 9)
                    .transition(.opacity)
            }
        }
        .padding(.leading, SideBar.rowInset)
        .frame(height: GroupedRows.row)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(hovering ? tint.hover : .clear)
        )
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onTapGesture { FolderFold.shared.toggle(group, in: browser) }
        .onHover { hovering = $0 }
        .contextMenu { menu }
        .popover(isPresented: $renaming) {
            TextField("Name", text: $draft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
                .padding(8)
                .onSubmit { Groups.shared.rename(group.id, to: draft); renaming = false }
        }
        .popover(isPresented: $adding) {
            TextField("Folder name", text: $draft)
                .textFieldStyle(.roundedBorder)
                .frame(width: 160)
                .padding(8)
                .onSubmit {
                    Groups.shared.createInside(group, named: draft)
                    adding = false
                }
        }
        .animation(Motion.quick, value: hovering)
        .animation(Motion.settle, value: group.collapsed)
        .transition(.opacity)
    }

    @ViewBuilder
    private var menu: some View {
        Button("Rename…") { draft = group.name; renaming = true }
        Menu("Colour") {
            Button("Grey") { Groups.shared.tint(group.id, hue: nil) }
            ForEach(Array(stride(from: 0.0, to: 1.0, by: 0.125)), id: \.self) { hue in
                Button { Groups.shared.tint(group.id, hue: hue) } label: {
                    Label { Text(String(format: "%.0f°", hue * 360)) } icon: {
                        Image(systemName: "circle.fill").foregroundStyle(Color(hue: hue, saturation: 0.55, brightness: 0.75))
                    }
                }
            }
        }
        Button(group.collapsed ? "Expand" : "Collapse") { FolderFold.shared.toggle(group, in: browser) }
        Button("New Folder Inside…") { draft = ""; adding = true }
        SharedFolderMenu(browser: browser, group: group) // Fork (ardia folders): Share Folder…, Fork/SharedFoldersUI.swift
        Divider()
        Button("Ungroup") { Groups.shared.dissolve(group.id) }
        Button("Close Tabs in Group", role: .destructive) { Groups.shared.closeAll(group.id, in: browser) }
    }
}

/// The Group submenu on a tab's context menu, in both layouts.
struct GroupMenu: View {
    let browser: Browser
    @ObservedObject var tab: Tab
    @ObservedObject var groups = Groups.shared

    var body: some View {
        Divider()
        Menu("Group") {
            Button("New Group from Tab") {
                let group = groups.create(named: Fork.brand(tab.address?.host()))
                groups.assign(tab, to: group, in: browser)
            }
            .disabled(tab.isBlank)
            if !groups.all.isEmpty { Divider() }
            ForEach(groups.all) { group in
                Button { groups.assign(tab, to: group, in: browser) } label: {
                    Label { Text(group.name) } icon: {
                        Image(systemName: groups.membership[tab.id] == group.id ? "checkmark" : "circle.fill")
                            .foregroundStyle(groups.membership[tab.id] == group.id ? Palette.ink : group.tint)
                    }
                }
            }
        }
        // Out of a folder in one click, not two menus deep.
        if groups.group(of: tab) != nil {
            Button("Remove from Folder") { withAnimation(Motion.settle) { groups.takeOut(tab, in: browser) } }
        }
    }
}

/// The Groups menu in the menu bar; ⌃G is the one key to learn.
struct GroupCommands: Commands {
    let browser: Browser
    @ObservedObject var groups = Groups.shared
    @ObservedObject var keys = Shortcuts.shared // Fork (ardia-shortcuts)

    var body: some Commands {
        CommandMenu("Groups") {
            Button("New Group from This Tab") {
                guard let tab = browser.active else { return }
                let group = groups.create(named: Fork.brand(tab.address?.host()))
                groups.assign(tab, to: group, in: browser)
            }
            .shortcut(.newGroup)
            .disabled(browser.active?.isBlank ?? true)
            Button("Remove from Group") {
                if let tab = browser.active { groups.takeOut(tab, in: browser) }
            }
            .shortcut(.removeFromGroup)
            .disabled(browser.active.map { groups.group(of: $0) == nil } ?? true)
            if !groups.all.isEmpty {
                Divider()
                ForEach(groups.all) { group in
                    Button("Move to \(group.name)") {
                        if let tab = browser.active { groups.assign(tab, to: group, in: browser) }
                    }
                }
            }
        }
    }
}
