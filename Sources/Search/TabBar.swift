import AppKit
import SwiftUI

/// The only chrome there is. Titles, one of them in a grey pill, and the pill
/// slides from the tab you left to the tab you picked rather than blinking out
/// of one and into the other.
struct TabBar: View {
    @Bindable var browser: Browser
    var scale = Metrics.ui // Fork (ardia layout): a new interface size draws it again
    @ObservedObject private var downloads = Downloads.shared

    @Namespace private var pill

    /// Which tab is under the hand, where it started, and how far it has come.
    @State private var dragging: Tab.ID?
    @State private var from = 0
    @State private var travel: CGFloat = 0
    @State private var landing = false
    /// The plus only comes out when the pointer is in the row.
    @State private var nearby = false
    @State private var plussed = false
    /// How wide the doors at the far end are, extension buttons included.
    @State private var doors: CGFloat = 0
    /// Fork (polish r5): which ends of a scrolling run have tabs out of view.
    @State private var hidden = StripEdges()

    var body: some View {
        // A GeometryReader is only here to measure the width. Its content is
        // put in a stack of its own and told to fill it: left to itself a
        // reader pins whatever it holds to the top corner, which is the row
        // riding at the very top of the strip while the traffic lights centre
        // themselves halfway down it.
        GeometryReader { geo in
            ZStack(alignment: .leading) {
                // The empty half of the strip is what you grab to move the
                // window; the tabs keep the run they sit on.
                DragStrip(reserved: Metrics.lights + run(in: geo.size.width) + Metrics.tabGap + Metrics.plusWidth, trailing: Metrics.helm + 26 + 24)
                // And the corner the lights sit in, which is title bar too —
                // the one stretch left to take hold of when tabs fill the row.
                DragStrip()
                    .frame(width: Metrics.lights)

                HStack(spacing: Metrics.tabGap) {
                    // The tabs, in a run of their own. While they fit, it is
                    // exactly as wide as they are and nothing about the row
                    // changes. Past what the window holds at their narrowest
                    // it takes the room there is and scrolls inside its own
                    // edges — never under the lights, never over the doors —
                    // keeping the tab you are on in view.
                    ScrollViewReader { reader in
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: Metrics.tabGap) {
                                let looseWidth = width(in: geo.size.width)
                                let activeWidth = liveWidth(in: geo.size.width)
                                let stripRoom = geo.size.width - Metrics.lights - 12
                                ForEach(Array(browser.tabs.enumerated()), id: \.element.id) { index, tab in
                                    // A pinned square moves among pinned squares, a title
                                    // among titles: each has its own stride.
                                    let step = (tab.pin != nil ? Metrics.pinWidth : looseWidth) + Metrics.tabGap
                                    let held = dragging == tab.id
                                    let live = tab.id == browser.activeID
                                    let editing = browser.editingTab == tab.id
                                    TabPill(
                                        browser: browser,
                                        tab: tab,
                                        live: live,
                                        editing: editing,
                                        renaming: TabRenaming.shared.target(in: browser) == tab.id, // Fork (tab-names)
                                        editingPin: browser.editingPin == tab.id,
                                        refusals: editing ? browser.refusals : 0,
                                        width: live ? activeWidth : looseWidth, // Fork (uib)
                                        room: stripRoom,
                                        pill: pill,
                                        close: { Sections.shared.remove(tab, in: browser) } // Fork (saved-close): the pill's cross takes a Saved tab out; ⌘W puts it down
                                    )
                                    .equatable()
                                    // The row reflows around it while the pill itself keeps
                                    // up with the hand: what it has travelled, less the
                                    // ground its new place has already given it.
                                    .offset(x: held ? travel - CGFloat(index - from) * step : 0)
                                    .zIndex(held ? 1 : 0)
                                    .shadow(color: .black.opacity(held ? 0.14 : 0), radius: 12, y: 4)
                                    .gesture(reorder(tab: tab, index: index, step: step))
                                    .id(tab.id)
                                }
                            }
                            .frame(height: Metrics.strip)
                        }
                        .scrollDisabled(!overflowing(in: geo.size.width))
                        .stripEdges($hidden)
                        // Fork (polish r5): a run that scrolls fades out at the
                        // ends that hide tabs, the way the spaces strip does (SpaceStrip.fade) —
                        // it used to stop dead at a cut tab.
                        .mask(edgeFade(in: geo.size.width))
                        .frame(width: run(in: geo.size.width))
                        .onAppear { reveal(reader, in: geo.size.width) }
                        .onChange(of: overflowing(in: geo.size.width)) { _, _ in reveal(reader, in: geo.size.width) }
                        .onChange(of: browser.activeID) { _, _ in reveal(reader, in: geo.size.width, gliding: true) }
                    }

                    // The way to a new page, right after the tabs rather than
                    // at the end of their run, so it is there however far the
                    // run has scrolled. Out of sight until the pointer is up here.
                    Button { browser.launch() } label: { // Fork: the ⌘T card
                        Image(systemName: "plus")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(Palette.muted)
                            .frame(width: 15, height: 15)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 6)
                            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
                            .background(
                                RoundedRectangle(cornerRadius: 9, style: .continuous)
                                    .fill(plussed ? Palette.hover : .clear)
                            )
                    }
                    .buttonStyle(.plain)
                    .onHover { plussed = $0 }
                    .opacity(nearby ? 1 : 0)
                    .scaleEffect(nearby ? 1 : 0.7, anchor: .leading)
                    .allowsHitTesting(nearby)
                    .animation(Motion.settle, value: nearby)

                    Spacer(minLength: 0)

                    // Back, forward, reload, and the bookmarks, at the far end
                    // of the row. The dropdown hangs from the last one.
                    HStack(spacing: Metrics.tabGap) {
                        ExtensionSlot()
                        Helm(browser: browser)
                            .padding(.trailing, 8)
                        UpdateToolbarPill(browser: browser) // Fork (update-pill)
                        ProfileToolbarTag(browser: browser) // Fork (browser-profiles): the profile, when it is not Main
                        if downloads.doorShowing {
                            DownloadsDoor(browser: browser, size: 26, arrowEdge: .bottom)
                                .transition(.scale(scale: 0.8).combined(with: .opacity))
                        }
                        Door(icon: "key.horizontal", help: "Accounts   ⇧⌘Y") { browser.vaultOpen.toggle() } // Fork (vault-popup)
                            .popover(isPresented: $browser.vaultOpen, arrowEdge: .bottom) { VaultPopup(browser: browser) }
                        Door(icon: "bookmark", help: "Bookmarks") { browser.bookmarksOpen.toggle() }
                            .popover(isPresented: $browser.bookmarksOpen, arrowEdge: .bottom) {
                                BookmarksDropdown(browser: browser, bookmarks: browser.bookmarks)
                            }
                    }
                    .background {
                        GeometryReader { box in
                            Color.clear
                                .onAppear { doors = box.size.width }
                                .onChange(of: box.size.width) { _, width in doors = width }
                        }
                    }
                }
                // The traffic lights are the system's. The row starts after
                // them and stays there — nothing here moves to get out of
                // their way, because nothing here was ever in it.
                .padding(.leading, Metrics.lights)
                .padding(.trailing, 12)
                .coordinateSpace(name: "strip")
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .frame(height: Metrics.strip)
        .onHover { nearby = $0 }
        // Fork (polish r5): as the sidebar does — every site's real icon asked
        // for, once per host per launch, rows asleep included.
        .task(id: Spaces.shared.current(in: browser)) { Marks.warm(browser.tabs) }
        // A link dragged onto the row opens there.
        .onDrop(of: [.url, .text], isTargeted: $landing) { providers in
            browser.take(providers)
        }
        .background(landing ? Palette.hover : .clear)
        .animation(Motion.quick, value: landing)
        .animation(Motion.glide, value: browser.activeID)
        // The row makes room for the field on the same spring as everything
        // else. Without this the widths changed between one frame and the next
        // and the tabs appeared to jump aside.
        .animation(Motion.glide, value: browser.editingTab)
        .animation(Motion.settle, value: browser.tabs.map(\.id))
        .animation(Motion.settle, value: downloads.doorShowing)
    }

    private func edgeFade(in strip: CGFloat) -> some View {
        let over = overflowing(in: strip)
        return StripFade(leading: over && hidden.leading, trailing: over && hidden.trailing)
    }

    /// Pick a tab up and the others get out of its way as it passes them.
    private func reorder(tab: Tab, index: Int, step: CGFloat) -> some Gesture {
        // In the row's space, not the pill's — see the sidebar's grid for why.
        DragGesture(minimumDistance: 5, coordinateSpace: .named("strip"))
            .onChanged { value in
                if dragging != tab.id {
                    dragging = tab.id
                    from = index
                }
                travel = value.translation.width
                let moved = Int((travel / step).rounded())
                let target = min(max(0, from + moved), browser.tabs.count - 1)
                if target != index {
                    withAnimation(Motion.settle) { browser.move(tab, to: target) }
                }
            }
            .onEnded { _ in
                withAnimation(Motion.settle) {
                    dragging = nil
                    travel = 0
                }
            }
    }

    /// Brings the tab you are on into view once the run scrolls: at once
    /// when the window first shows it, on the strip's spring when you pick
    /// another. A turn of the run loop later, so the run has been laid out.
    private func reveal(_ reader: ScrollViewProxy, in strip: CGFloat, gliding: Bool = false) {
        guard overflowing(in: strip), let id = browser.activeID else { return }
        DispatchQueue.main.async {
            if gliding {
                withAnimation(Motion.glide) { reader.scrollTo(id) }
            } else {
                reader.scrollTo(id)
            }
        }
    }

    /// How wide the run of tabs is: as wide as the tabs while they fit, as
    /// wide as the room there is once they don't.
    private func run(in strip: CGFloat) -> CGFloat {
        min(content(in: strip), room(in: strip))
    }

    private func overflowing(in strip: CGFloat) -> Bool {
        content(in: strip) > room(in: strip) + 0.5
    }

    /// Everything in the run at the width the tabs get — and the address
    /// field's width for a tab being edited, which grows to take it.
    private func content(in strip: CGFloat) -> CGFloat {
        let each = width(in: strip)
        let pinned = CGFloat(browser.pinnedCount)
        let loose = CGFloat(browser.tabs.count) - pinned
        var total = pinned * Metrics.pinWidth + loose * each
            + CGFloat(max(0, browser.tabs.count - 1)) * Metrics.tabGap
            + (liveLoose ? liveWidth(in: strip) - each : 0) // Fork (uib)
        if let id = browser.editingTab, let tab = browser.tabs.first(where: { $0.id == id }) {
            total += min(340, strip - Metrics.lights - 12) - (tab.pin != nil ? Metrics.pinWidth : (tab.id == browser.activeID ? liveWidth(in: strip) : each))
        }
        return total
    }

    /// The strip, less the lights, the plus, the doors at the far end and
    /// the air around them. The doors are measured; until they have been,
    /// the three of the helm and the bookmarks stand in for them.
    private func room(in strip: CGFloat) -> CGFloat {
        let far = doors > 0 ? doors : Metrics.helm + 26
        return max(0, strip - Metrics.lights - 12 - Metrics.plusWidth - far - 3 * Metrics.tabGap)
    }

    /// Every loose tab but the live one is the same width, so the cross is
    /// always in the same place (the next tab slides in under it and, once
    /// live, grows from that same left edge). Past a dozen or so they start
    /// giving ground; too narrow for a title they show their mark alone
    /// (Metrics.tabTitled), down to the mark and its air. Past that, the run
    /// scrolls. The pinned squares take their room off the top.
    private func width(in strip: CGFloat) -> CGFloat {
        let (loose, room) = share(in: strip)
        guard loose > 0 else { return Metrics.tabWidth }
        guard liveLoose, loose > 1 else { return clamp(room / loose) }
        return clamp((room - liveWidth(in: strip)) / (loose - 1))
    }

    /// Fork (uib): the tab you are on takes the strip's spare width first —
    /// half again its share, up to the full width — so its title and host
    /// read; never so much that the others lose their titles.
    private func liveWidth(in strip: CGFloat) -> CGFloat {
        let (loose, room) = share(in: strip)
        guard loose > 0 else { return Metrics.tabWidth }
        let equal = room / loose
        var live = min(Metrics.tabWidth, max(equal * 1.5, Metrics.tabTitled + 40))
        if equal >= Metrics.tabTitled { live = min(live, room - (loose - 1) * Metrics.tabTitled) }
        // Fork (uichrome): no wider than its title and host need — the rest
        // of the spare width goes back to the other tabs' titles.
        if let tab = browser.active { live = min(live, TabPill.wants(tab)) }
        return clamp(max(equal, live))
    }

    /// How many loose tabs there are and the room they share.
    private func share(in strip: CGFloat) -> (loose: CGFloat, room: CGFloat) {
        let pinned = CGFloat(browser.pinnedCount)
        let spent = pinned * Metrics.pinWidth
            + CGFloat(max(0, browser.tabs.count - 1)) * Metrics.tabGap
        return (CGFloat(browser.tabs.count) - pinned, room(in: strip) - spent)
    }

    private func clamp(_ width: CGFloat) -> CGFloat {
        max(Metrics.tabMinWidth, min(Metrics.tabWidth, width))
    }

    /// Whether the tab you are on is a loose one (a pinned square stays a square).
    private var liveLoose: Bool { browser.active.map { $0.pin == nil } ?? false }
}

/// Back, forward, reload. They watch the live tab, not the window: whether
/// there is anywhere to go back to is the tab's to say, and it changes with
/// every page. Used here and, beside the traffic lights instead of at the
/// far end of the row, in the sidebar.
struct Helm: View {
    let browser: Browser
    /// Fork: the sidebar's own, larger doors in the column's ink.
    var size: CGFloat = 26
    var glyph: CGFloat = 11
    var ink: Color? = nil
    var glow: Color? = nil

    var body: some View {
        if let tab = browser.active {
            Wheel(browser: browser, tab: tab, size: size, glyph: glyph, ink: ink, glow: glow)
        } else {
            // Nowhere to go and nothing to reload: the doors stay in place,
            // greyed, so the row doesn't shift when a tab arrives.
            HStack(spacing: 2) {
                Door(icon: "arrow.left", size: size, ink: ink, glyph: glyph) {}
                Door(icon: "arrow.right", size: size, ink: ink, glyph: glyph) {}
                Door(icon: "arrow.clockwise", size: size, ink: ink, glyph: glyph) {}
            }
            .opacity(0.3)
            .allowsHitTesting(false)
        }
    }

    private struct Wheel: View {
        let browser: Browser
        @ObservedObject var tab: Tab
        var size: CGFloat = 26
        var glyph: CGFloat = 11
        var ink: Color? = nil
        var glow: Color? = nil

        var body: some View {
            let back = !tab.isBlank && tab.canGoBack
            let forward = !tab.isBlank && tab.canGoForward
            // Fork: arrows rather than chevrons in the sidebar, as Arc draws them.
            let arrows = ink != nil
            HStack(spacing: 2) {
                Door(icon: arrows ? "arrow.left" : "chevron.left", help: "Back" + Shortcuts.hint(.back), size: size, ink: ink, glow: glow, glyph: glyph) { browser.back() }
                    .disabled(!back)
                    .opacity(back ? 1 : 0.3)
                Door(icon: arrows ? "arrow.right" : "chevron.right", help: "Forward" + Shortcuts.hint(.forward), size: size, ink: ink, glow: glow, glyph: glyph) { browser.forward() }
                    .disabled(!forward)
                    .opacity(forward ? 1 : 0.3)
                // Reload, or stop while it is still coming.
                Door(
                    icon: tab.loading ? "xmark" : "arrow.clockwise",
                    help: tab.loading ? "Stop   ⌘." : "Reload" + Shortcuts.hint(.reload) + " · Hard reload" + Shortcuts.hint(.hardReload), // Fork (ardia-shortcuts)
                    size: size, ink: ink, glow: glow, glyph: glyph
                ) {
                    if tab.loading { tab.stop() } else { browser.reload() }
                }
                .disabled(tab.isBlank)
                .opacity(tab.isBlank ? 0.3 : 1)
            }
            .animation(Motion.quick, value: back)
            .animation(Motion.quick, value: forward)
            .animation(Motion.quick, value: tab.loading)
        }
    }
}

private struct TabPill: View, Equatable {
    let browser: Browser
    @ObservedObject var tab: Tab
    let live: Bool
    var editing = false
    /// Fork (tab-names): the title is a field for the tab's name (TabRenaming).
    var renaming = false
    var editingPin = false
    var refusals = 0
    let width: CGFloat
    var scale = Metrics.ui // Fork (ardia layout): a new interface size draws it again
    /// How much of the strip there is, for the field that grows over it.
    let room: CGFloat
    let pill: Namespace.ID
    let close: () -> Void

    static func == (a: TabPill, b: TabPill) -> Bool {
        a.tab === b.tab && a.live == b.live && a.editing == b.editing && a.editingPin == b.editingPin
            && a.renaming == b.renaming // Fork (tab-names)
            && a.refusals == b.refusals && a.width == b.width && a.room == b.room
            && a.pill == b.pill && a.scale == b.scale
    }

    @State private var hovering = false
    @State private var shake: CGFloat = 0
    @Environment(\.colorScheme) private var scheme

    private var pinned: Bool { tab.pin != nil && !editing }
    /// Too narrow for a title: the site's mark alone, the title in the
    /// tooltip, and ⌘W or the menu to close it — a cross on something this
    /// small would be what a click to pick the tab lands on.
    private var compact: Bool { !editing && !renaming && !pinned && width < Metrics.tabTitled }

    /// A pinned tab is a square, an edited one is a field, everything else is
    /// its share of what is left.
    private var span: CGFloat {
        if editing { return min(340, room) }
        if renaming { return max(width, min(260, room)) } // Fork (tab-names): room to type a name
        return pinned ? Metrics.pinWidth : width
    }

    var body: some View {
        Group {
            if pinned {
                Group {
                    if editingPin {
                        PinField(browser: browser, tab: tab)
                    } else {
                        // Fork (polish r5): always the pinned site's own mark (or a globe), never its letter.
                        Mark(icon: tab.pinMark, size: 16.ui, dim: tab.asleep) // Fork (ardia layout): at the interface size
                    }
                }
                .frame(width: 16.ui, height: 16.ui)
                .padding(.horizontal, 7)
                .padding(.vertical, 6)
                .frame(width: span)
                .overlay(alignment: .topTrailing) { PinLightDot(title: tab.title, live: live).padding(3) } // Fork (pin-light)
            } else {
                loose
            }
        }
        .background { ground }
        .modifier(Shake(travel: shake))
        .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        // Never both at once.
        //
        // A view carrying a single tap *and* a double tap has to wait out the
        // system's double-click delay before it can conclude that a click was
        // single — and that delay is a preference, adjustable up to a second.
        // Which is exactly how long a tab took to come forward.
        //
        // So each tab carries one gesture. The pinned square you are already
        // on has nothing to do on a single click, so it takes the double one
        // and edits its letter; everything else answers the first click at
        // once. Change Letter in the menu covers the rest.
        .modifier(OneClick(double: live && pinned) {
            guard !renaming else { return } // Fork (tab-names)
            if !pinned { TabDoubleClick.clicked(tab, in: browser) } // Fork (tab-names): a second click renames the tab
            if live && pinned {
                browser.editLetter(tab)
            } else if live && !pinned {
                browser.beginTabEdit(tab)
            } else {
                browser.select(tab)
            }
        })
        .modifier(Pressable(radius: 9)) // Fork (motion): the shared pressed state
        .onHover { hovering = $0 }
        .contextMenu { TabMenu(browser: browser, tab: tab, close: close) }
        .help(pinned || compact ? tab.label : "")
        .animation(Motion.quick, value: hovering)
        .animation(Motion.glide, value: editing)
        .animation(Motion.glide, value: tab.pin)
        .onChange(of: refusals) { _, _ in
            guard editing else { return }
            shake = 0
            withAnimation(.easeOut(duration: 0.5)) { shake = 1 }
        }
        // Arriving and leaving from the strip rather than from nowhere.
        .transition(.scale(scale: 0.9, anchor: .leading).combined(with: .opacity))
    }

    @ViewBuilder
    private var loose: some View {
        if compact {
            ZStack {
                if tab.loading {
                    Ring()
                } else {
                    Mark(icon: tab.icon, size: 15.ui, dim: tab.asleep)
                }
            }
            .frame(width: 16.ui, height: 16.ui)
            .overlay(alignment: .topTrailing) { HandBadges(tab: tab.id, size: 9).offset(x: 5, y: -4) } // Fork: agents' hands
            .padding(.vertical, 6)
            .frame(width: span)
        } else {
            titled
        }
    }

    private var titled: some View {
        HStack(spacing: 6) {
            if editing {
                TabAddressField(browser: browser)
                    .frame(height: 16)
            } else {
                if !tab.isBlank {
                    Mark(icon: tab.icon, size: 15.ui)
                }
                if tab.bench {
                    // A script's tab, not yours.
                    Image(systemName: "flask")
                        .font(.system(size: 10.ui)) // Fork (uib): the 10 pt floor
                        .foregroundStyle(colour.opacity(0.7))
                }
                if tab.shy {
                    // Quiet, and only on the tabs that keep nothing.
                    Image(systemName: "eye.slash")
                        .font(.system(size: 10.ui))
                        .foregroundStyle(colour.opacity(0.7))
                }
                if renaming {
                    TabNameField(tab: tab, size: 12.5.ui, weight: live ? .semibold : .regular) // Fork (tab-names)
                        .layoutPriority(1)
                } else {
                    FadingTitle(text: Text(shownTitle) // Fork (motion): a long title fades out, no "…"
                        .font(.system(size: 12.5.ui, weight: live ? .semibold : .regular))
                        .foregroundStyle(colour))
                        .layoutPriority(1)
                }
                // Fork (uib): the live tab says whose page it is, after its
                // title. Fork (uichrome): the host yields first — it shows
                // only while the title keeps its words (all of them, or 140 pt
                // fading out 8 pt before the host); the address has it anyway.
                if !renaming, let host = liveHost, roomForHost(host) {
                    Text(host)
                        .font(.system(size: 12.ui))
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .fixedSize()
                        .padding(.leading, 2)
                }
            }

            Spacer(minLength: 2)

            if !editing, !compact { HandBadges(tab: tab.id, size: 13) } // Fork: agents' hands (Hands.swift)
        }
        .padding(.leading, 11)
        .padding(.trailing, editing || renaming ? 11 : 7)
        // Fork (uitype): the cross and the ring take no room at rest; they are
        // drawn over the title's end, which fades out under them (Side.swift).
        .modifier(RowEndFade(on: !editing && !renaming && slotShown, clear: 7 + 15 + 3))
        .overlay(alignment: .trailing) {
            if !editing, !renaming { slot.padding(.trailing, 7) }
        }
        .padding(.vertical, 6)
        .frame(width: span, alignment: .leading)
    }

    private var slotShown: Bool { hovering || tab.loading || tab.noisy }

    /// Fork (polish r5): the title, tidied; in a pill too narrow for all of
    /// it, only the part before its first separator — "Copper — Wikipedia"
    /// read "Copper -" with the dash fading out.
    private var shownTitle: String {
        let title = CommandPalette.tidy(tab.label)
        let room = span - 11 - 7 - 15 - 6 - 2
        guard TabPill.measure(title, size: 12.5.ui, weight: live ? .semibold : .regular) > room else { return title }
        return CommandPalette.head(title)
    }

    /// Fork (uichrome): the width the live tab's words take: its title, 8 pt,
    /// its host — and the mark, the padding and the cross's slot around them.
    /// The strip gives the live tab no more than this.
    static func wants(_ tab: Tab) -> CGFloat {
        let title = TabPill.measure(tab.label, size: 12.5.ui, weight: .semibold)
        let host = TabPill.host(of: tab).map { 8 + TabPill.measure($0, size: 12, weight: .regular) } ?? 0
        return ceil(11 + 15 + 6 + title + host + 2 + 7 + 15 + 3)
    }

    private static func measure(_ text: String, size: CGFloat, weight: NSFont.Weight) -> CGFloat {
        (text as NSString).size(withAttributes: [.font: NSFont.systemFont(ofSize: size, weight: weight)]).width
    }

    /// Whether the host fits beside a title that still reads.
    private func roomForHost(_ host: String) -> Bool {
        let mark: CGFloat = 15.ui
        let words = span - 11 - 7 - mark - 6 - 2 - (slotShown ? 25 : 0)
        let hostWidth = 8 + TabPill.measure(host, size: 12.ui, weight: .regular)
        let title = TabPill.measure(tab.label, size: 12.5.ui, weight: .semibold)
        return words - hostWidth >= min(title, 140)
    }

    /// Fork (uib): the host shown in the live tab, unless the title already
    /// is it or it is too long to leave the title room (the address has it).
    private var liveHost: String? { live ? TabPill.host(of: tab) : nil }

    fileprivate static func host(of tab: Tab) -> String? {
        guard !tab.isBlank, let url = tab.address else { return nil }
        let host = SideAddress.host(url)
        return host == tab.label || host.count > 22 ? nil : host
    }

    /// Pinned to the right-hand end of the pill, not trailing the title.
    /// One slot doing two jobs: the cross when the pointer is here, the
    /// ring while the page is still coming, never both.
    private var slot: some View {
        ZStack {
            if hovering {
                Image(systemName: "xmark")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(Palette.muted)
                    .frame(width: 15, height: 15)
                    .background(Palette.ink.opacity(0.07), in: Circle())
                    .transition(.opacity)
            } else if tab.loading {
                Ring().transition(.opacity)
            } else if tab.noisy {
                // Which tab the noise is coming from. ⌘⇧M stops it.
                Image(systemName: "speaker.wave.2.fill")
                    .font(.system(size: 10))
                    .foregroundStyle(Palette.muted)
                    .transition(.opacity)
            }
        }
        .frame(width: 15, height: 15)
        // The cross is 15 points across because that is how big it should
        // look. What you have to hit is the whole right-hand end of the
        // tab: an overlay is not laid out, so it can reach past its own
        // frame without moving anything that is.
        .overlay {
            Color.clear
                .frame(width: 30, height: 28)
                .contentShape(Rectangle())
                .onTapGesture { if hovering { close() } }
                .allowsHitTesting(hovering)
        }
        .animation(Motion.quick, value: hovering)
        .animation(Motion.quick, value: tab.loading)
        .animation(Motion.quick, value: tab.noisy)
    }

    @ViewBuilder
    private var ground: some View {
        if live {
            // The grey fills from the left as you read down the page. It is
            // the one thing in the window that says how far in you are, and
            // it says it without adding anything to the window.
            ZStack(alignment: .leading) {
                Rectangle().fill(Palette.wash)
                // Not on a pinned square, nor a tab down to its mark. Thirty
                // points of grey filling from the left behind a single letter
                // says nothing about anything — it needs the width of a title
                // to read as progress at all.
                if !pinned && !compact {
                    Rectangle()
                        .fill(Palette.ink.opacity(0.055))
                        .frame(width: span * tab.reading)
                        .animation(.easeOut(duration: 0.15), value: tab.reading)
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            // The same soft lift the sidebar's live row has, so the tab you
            // are on stands off the strip rather than sitting in it.
            .shadow(color: SpaceTint(hue: nil, dark: scheme == .dark).lift, radius: 5, y: 1.5)
            .matchedGeometryEffect(id: "live", in: pill)
        } else if hovering {
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Palette.hover)
        } else if pinned {
            // A letter with nothing behind it reads as debris. A pinned tab
            // keeps a faint ground of its own so the block of them reads as
            // one thing.
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Palette.wash.opacity(0.55))
        }
    }

    private var colour: Color {
        if live { return Palette.ink }
        return hovering ? Palette.ink.opacity(0.7) : Palette.muted
    }
}

/// The address, inside its own tab.
///
/// A field of its own rather than SwiftUI's, for one reason: the system paints
/// selected text as a solid block of accent colour, which over a pale grey pill
/// this size is the loudest thing in the window. Here it is a tenth of the ink.
///
/// Fork (uib): the field draws no system ring (it would be cut square by the
/// pill), so it wears the keyboard's ring itself — the accent, just outside
/// its text, for as long as it is being edited, which is as long as it has
/// the keyboard.
struct TabAddressField: View {
    let browser: Browser

    var body: some View {
        TabAddressEditor(browser: browser)
            .background {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Palette.accent, lineWidth: 1.5)
                    .padding(.vertical, -5)
                    .padding(.horizontal, -7)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

private struct TabAddressEditor: NSViewRepresentable {
    let browser: Browser

    func makeCoordinator() -> Coordinator { Coordinator(browser: browser) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: 12.5)
        field.textColor = Palette.NS.ink
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.stringValue = browser.tabDraft
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.browser = browser
        if !coordinator.typing, field.stringValue != browser.tabDraft {
            field.stringValue = browser.tabDraft
        }
        guard !coordinator.claimed else { return }
        coordinator.claimed = true
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.selectedTextAttributes = [
                .backgroundColor: NSColor(Palette.ink.opacity(0.11)),
                .foregroundColor: Palette.NS.ink,
            ]
            editor.selectAll(nil)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var browser: Browser
        var claimed = false
        var typing = false

        init(browser: Browser) { self.browser = browser }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            typing = true
            browser.tabDraft = field.stringValue
            typing = false
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy command: Selector
        ) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)):
                // Returning true keeps the field editing, which is what lets a
                // refused address stay on screen instead of being thrown away.
                browser.commitTabEdit()
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                browser.cancelTabEdit()
                return true
            default:
                return false
            }
        }

        /// Clicking anywhere else is a way of saying never mind.
        func controlTextDidEndEditing(_ note: Notification) {
            let browser = browser
            DispatchQueue.main.async { browser.cancelTabEdit() }
        }
    }
}

/// What a right-click on any tab offers, wherever the tab is drawn.
struct TabMenu: View {
    let browser: Browser
    @ObservedObject var tab: Tab
    let close: () -> Void

    var body: some View {
        CanvasTabMenu(browser: browser, tab: tab) // Fork (canvas): Rename Canvas… / Delete Canvas… first, on a canvas's row
        RenameTabItem(browser: browser, tab: tab) // Fork (tab-names): Rename Tab…
        if tab.pin == nil {
            Button("Pin") { browser.pin(tab) }
                .disabled(tab.isBlank)
        } else {
            Button("Change Letter") { browser.editLetter(tab) }
            PinSpaceButton(browser: browser, tab: tab) // Fork (per-space pins)
            Button("Unpin") { browser.unpin(tab) }
        }
        Divider()
        Button("Duplicate") {
            browser.select(tab)
            browser.duplicate()
        }
        .disabled(tab.isBlank)
        Button("Copy Address") {
            browser.select(tab)
            browser.copyAddress()
        }
        .disabled(tab.isBlank)
        if let url = tab.address { ShareLink("Share", item: CleanLinks.strip(url)) } // Fork (page-tools): the Mac's share services, as Safari's tab menu has them
        Divider()
        Button("Close Tab", action: close)
        Button("Close Other Tabs") { browser.closeOthers(but: tab) }
            .disabled(browser.tabs.count < 2)
        SaveMenu(browser: browser, tab: tab) // Fork: sections
        GroupMenu(browser: browser, tab: tab) // Fork: tab groups
    }
}

/// One gesture or the other, never the two together.
struct OneClick: ViewModifier {
    let double: Bool
    let act: () -> Void

    func body(content: Content) -> some View {
        if double {
            content.onTapGesture(count: 2, perform: act)
        } else {
            content.onTapGesture(perform: act)
        }
    }
}

/// An almost-closed ring, turning — the same one the canvas app uses, small
/// enough to sit inside a tab without becoming the loudest thing in it.
///
/// Fork (perf): turned by Core Animation rather than by SwiftUI. A
/// `repeatForever` rotation asked SwiftUI for a new frame of the whole window
/// at the display's rate for as long as any row in the column was loading,
/// scrolled out of sight or not, and every row's shadow was resolved again
/// each time. A layer's animation turns in the render server and costs the
/// main thread nothing.
struct Ring: NSViewRepresentable {
    var size: CGFloat = 10

    func makeNSView(context: Context) -> RingView { RingView(size: size) }

    func updateNSView(_ view: RingView, context: Context) { view.size = size }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: RingView, context: Context) -> CGSize? {
        CGSize(width: size, height: size)
    }
}

final class RingView: NSView {
    var size: CGFloat {
        didSet { if size != oldValue { needsLayout = true } }
    }
    private let ring = CAShapeLayer()

    init(size: CGFloat) {
        self.size = size
        super.init(frame: NSRect(x: 0, y: 0, width: size, height: size))
        wantsLayer = true
        ring.fillColor = nil
        ring.lineWidth = 1.4
        ring.lineCap = .round
        ring.strokeEnd = 0.78
        layer?.addSublayer(ring)
        paint()
    }

    required init?(coder: NSCoder) { fatalError("not from a nib") }

    override var intrinsicContentSize: NSSize { NSSize(width: size, height: size) }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.frame = CGRect(x: (bounds.width - size) / 2, y: (bounds.height - size) / 2, width: size, height: size)
        let inset = ring.lineWidth / 2
        ring.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: size, height: size).insetBy(dx: inset, dy: inset), transform: nil)
        CATransaction.commit()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Out of a window a layer's animation is dropped; back in one it is
        // put on again.
        guard window != nil, ring.animation(forKey: "turn") == nil else { return }
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = 0
        turn.toValue = -2 * Double.pi // clockwise, as SwiftUI's turned
        turn.duration = 0.85
        turn.repeatCount = .infinity
        turn.isRemovedOnCompletion = false
        ring.add(turn, forKey: "turn")
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        paint()
    }

    private func paint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            ring.strokeColor = Palette.NS.muted.withAlphaComponent(0.7).cgColor
        }
    }
}


/// The letter of a pinned tab, typed in the square itself.
///
/// A field of its own rather than SwiftUI's, for the same reason as the address
/// in a tab: the system paints selected text as a solid block of accent colour,
/// and over a thirty-point grey square that is the loudest thing on screen.
struct PinField: NSViewRepresentable {
    let browser: Browser
    @ObservedObject var tab: Tab

    func makeCoordinator() -> Coordinator { Coordinator(browser: browser, tab: tab) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.alignment = .center
        field.font = .systemFont(ofSize: 12, weight: .medium)
        field.textColor = Palette.NS.ink
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.stringValue = tab.pin ?? ""
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        coordinator.browser = browser
        coordinator.tab = tab
        if !coordinator.typing, field.stringValue != tab.pin ?? "" {
            field.stringValue = tab.pin ?? ""
        }
        guard !coordinator.claimed else { return }
        coordinator.claimed = true
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.selectedTextAttributes = [
                .backgroundColor: NSColor(Palette.ink.opacity(0.12)),
                .foregroundColor: Palette.NS.ink,
            ]
            // The guessed letter arrives selected, so one keystroke replaces it
            // and doing nothing keeps it.
            editor.selectAll(nil)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var browser: Browser
        var tab: Tab
        var claimed = false
        var typing = false

        init(browser: Browser, tab: Tab) {
            self.browser = browser
            self.tab = tab
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            typing = true
            browser.letter(field.stringValue, for: tab)
            // One character only, and shown as it will be worn.
            field.stringValue = tab.pin ?? ""
            typing = false
        }

        func control(
            _ control: NSControl,
            textView: NSTextView,
            doCommandBy command: Selector
        ) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)),
                 #selector(NSResponder.cancelOperation(_:)),
                 #selector(NSResponder.insertTab(_:)):
                browser.endPinEdit()
                return true
            default:
                return false
            }
        }

        func controlTextDidEndEditing(_ note: Notification) {
            let browser = browser
            DispatchQueue.main.async { browser.endPinEdit() }
        }
    }
}

/// Fork (polish r5): whether a horizontal run has content past either end.
struct StripEdges: Equatable {
    var leading = false
    var trailing = true
}

private extension View {
    /// macOS 15 reads the run's offset; before it, both ends of an
    /// overflowing run fade (the tab in view is kept centred-ish anyway).
    @ViewBuilder
    func stripEdges(_ edges: Binding<StripEdges>) -> some View {
        if #available(macOS 15, *) {
            onScrollGeometryChange(for: StripEdges.self) { geometry in
                StripEdges(leading: geometry.contentOffset.x > 1,
                           trailing: geometry.contentOffset.x + geometry.containerSize.width < geometry.contentSize.width - 1)
            } action: { _, now in
                edges.wrappedValue = now
            }
        } else {
            onAppear { edges.wrappedValue = StripEdges(leading: true, trailing: true) }
        }
    }
}
