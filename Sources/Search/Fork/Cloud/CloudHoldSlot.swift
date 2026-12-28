import SwiftUI

// The spaces brake's prompt (CloudSync.Hold): a quiet card at the foot of
// the column, over the update pill's place, while a spaces document waits
// for the person. Two answers, the one that keeps things as they are here
// filled: Undo here / Sync it for this Mac's own publish, Keep mine /
// Accept for another device's. Nothing happens until one is pressed.
// With no column on screen (tabs across the top, or the column folded away)
// the same card sits in the window's bottom-left corner (`CloudHoldCorner`).

struct CloudHoldSlot: View {
    let browser: Browser
    @ObservedObject private var clouds = Clouds.shared
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        let ask = clouds.ask
        VStack(spacing: 0) {
            if let ask {
                SlideInk(browser: browser) { tint in CloudHoldCard(ask: ask, tint: tint, browser: browser) }
                    .padding(.horizontal, SideBar.inset)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
                    .transition(still ? .opacity : .offset(y: 14).combined(with: .opacity))
            }
        }
        .animation(still ? .easeOut(duration: 0.2) : Motion.glide, value: ask == nil)
    }
}

private struct CloudHoldCard: View {
    let ask: Clouds.Ask
    let tint: SpaceTint
    let browser: Browser

    private var shape: RoundedRectangle { RoundedRectangle(cornerRadius: 10, style: .continuous) }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Image(systemName: ask.symbol)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(tint.muted)
                Text(ask.text)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundStyle(tint.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                switch ask {
                case .hold(let hold, let sync):
                    let outgoing = hold.outgoing
                    answer(outgoing ? "Undo here" : "Keep mine", filled: true) { await sync.keepHeldBack() }
                    answer(outgoing ? "Sync it" : "Accept", filled: false) { await sync.letHeldThrough() }
                case .gone(let gone):
                    answer("Choose…", filled: true) { browser.openSettings(.cloud) }
                    answer("Later", filled: false) { Clouds.shared.putOff(gone) }
                }
            }
        }
        .padding(11)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            shape.fill(tint.pill)
                .overlay { shape.strokeBorder(tint.rim, lineWidth: 0.75) }
                .shadow(color: tint.lift, radius: 4, y: 1)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(ask.text)
    }

    private func answer(_ title: String, filled: Bool, _ act: @escaping () async -> Void) -> some View {
        Button { Task { await act() } } label: {
            Text(title)
                .font(.system(size: 12, weight: .semibold))
                .lineLimit(1)
                .foregroundStyle(filled ? tint.ground : tint.ink)
                .padding(.horizontal, 11)
                .frame(height: 24)
                .background(filled ? tint.ink : tint.chip, in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

extension Clouds {
    /// What the card asks: a held sync first, then a cloud that is gone.
    enum Ask: Equatable {
        case hold(CloudSync.Hold, CloudSync)
        case gone(Gone)

        static func == (a: Ask, b: Ask) -> Bool {
            switch (a, b) {
            case (.hold(let one, let mine), .hold(let two, let theirs)): return one == two && mine === theirs
            case (.gone(let one), .gone(let two)): return one == two
            default: return false
            }
        }

        var symbol: String {
            switch self {
            case .hold(let hold, _): return hold.outgoing ? "icloud.and.arrow.up" : "icloud.and.arrow.down"
            case .gone: return "icloud.slash"
            }
        }

        @MainActor var text: String {
            switch self {
            case .hold(let hold, let sync):
                return Clouds.shared.others.isEmpty ? hold.text : "\(sync.cloud.link?.host ?? "A cloud"): \(hold.text)"
            case .gone(let gone):
                let what = gone.spaces.count == 1 ? "“\(gone.spaces[0].title)” isn't syncing" : "\(gone.spaces.count) spaces aren't syncing"
                return "Signed out of \(gone.name). \(what) — where should \(gone.spaces.count == 1 ? "it" : "they") live?"
            }
        }
    }

    var ask: Ask? {
        for sync in all { if let hold = sync.hold { return .hold(hold, sync) } }
        return gone.first { !later.contains($0.id) }.map(Ask.gone)
    }
}

/// The card where the column would be, while the column isn't showing.
struct CloudHoldCorner: View {
    let browser: Browser
    @ObservedObject var prefs: Preferences
    @ObservedObject private var clouds = Clouds.shared
    @ObservedObject private var spaces = Spaces.shared
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var still

    private var columnless: Bool { !prefs.sidebar || (browser.folded && !browser.peeking) }

    var body: some View {
        let ask = clouds.ask
        ZStack(alignment: prefs.sidebar && prefs.sideRight ? .bottomTrailing : .bottomLeading) { // Fork (ardia layout): the column's side
            if columnless, let ask {
                CloudHoldCard(ask: ask, tint: SpaceTint(space: spaces.space(in: browser), dark: scheme == .dark).offColumn, browser: browser)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous)) // over a page, not see-through
                    .frame(width: 270)
                    .padding(prefs.sidebar ? prefs.columnEdge : .leading, 12)
                    .padding(.bottom, 12)
                    .transition(still ? .opacity : .offset(y: 14).combined(with: .opacity))
            }
        }
        .animation(still ? .easeOut(duration: 0.2) : Motion.glide, value: columnless && ask != nil)
    }
}
