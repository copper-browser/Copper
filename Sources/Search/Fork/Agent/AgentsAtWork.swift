import SwiftUI

// Fork (agent-pane): the top of the agent pane while outside agents have a
// hand on a tab — how many are at it, then one row each: who (and its
// thread), what it is doing in words, the tab it is in (a click goes there),
// working or idle and for how long, and Stop. It reads Drive.hands
// (Hands.swift), the model the tab badges read. It replaces the live bands
// and the card-per-call the conversation used to fill with. The pane's own
// agent is left out: the composer already tells its story.

struct AgentsAtWork: View {
    let browser: Browser
    @ObservedObject private var drive = Drive.shared

    /// Between calls an agent is thinking, not idle — for this long.
    static let thinking: TimeInterval = 10

    static func working(_ hand: Drive.Hand, at now: Date) -> Bool {
        hand.busy || now.timeIntervalSince(hand.last) < thinking
    }

    var body: some View {
        let now = max(drive.heartbeat, Date())
        let hands = drive.hands.values
            .filter { $0.driver != .pane && $0.active(at: now) }
            .sorted { $0.since < $1.since }
        if !hands.isEmpty {
            let working = hands.filter { AgentsAtWork.working($0, at: now) }.count
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 6) {
                    Text("Agents").font(.system(size: 12, weight: .semibold)).foregroundStyle(Palette.ink)
                    Text(AgentsAtWork.count(working: working, idle: hands.count - working))
                        .font(.system(size: 12)).monospacedDigit().foregroundStyle(Palette.muted)
                    Spacer(minLength: 0)
                }
                .padding(.leading, 4) // the pane header's 16 pt inset
                VStack(spacing: 0) {
                    ForEach(Array(hands.enumerated()), id: \.element.id) { index, hand in
                        if index > 0 { Rectangle().fill(Palette.hairline).frame(height: 1).padding(.leading, 38) }
                        AgentAtWorkRow(hand: hand, browser: browser, now: now)
                    }
                }
                .background(Palette.hover, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Palette.hairline, lineWidth: 1))
            }
            .padding(.horizontal, 12)
            .padding(.top, 10)
            .padding(.bottom, 12)
            .overlay(alignment: .bottom) { Rectangle().fill(Palette.hairline).frame(height: 1) }
            .animation(Motion.quick, value: hands.map(\.id))
        }
    }

    /// "3 working", "2 working · 1 idle", "1 idle".
    static func count(working: Int, idle: Int) -> String {
        [working > 0 ? "\(working) working" : "", idle > 0 ? "\(idle) idle" : ""]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// To an agent's tab: in this window, else in the space that holds it.
    static func go(to tab: Tab, in browser: Browser) -> Bool {
        if browser.tabs.contains(where: { $0.id == tab.id }) {
            browser.select(tab)
        } else if let space = Spaces.shared.spaceID(of: tab) ?? Spaces.shared.pinSpace(tab) {
            Spaces.shared.select(space, in: browser, landing: tab.id)
        } else {
            return false
        }
        return true
    }
}

/// One agent: its square, name and thread, state and time, Stop; what it is
/// doing; the tab it is in.
private struct AgentAtWorkRow: View {
    let hand: Drive.Hand
    let browser: Browser
    let now: Date
    @ObservedObject private var drive = Drive.shared

    var body: some View {
        let working = AgentsAtWork.working(hand, at: now)
        let thread = hand.who.thread == "this window" ? "" : hand.who.thread
        HStack(alignment: .top, spacing: 10) {
            HandSquare(hand: hand, size: 18).padding(.top, 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(hand.who.agent)
                        .font(.system(size: 12.5, weight: .semibold)).foregroundStyle(Palette.ink)
                        .lineLimit(1).layoutPriority(2)
                    if !thread.isEmpty {
                        Text(thread)
                            .font(.system(size: 12)).foregroundStyle(Palette.muted)
                            .lineLimit(1).truncationMode(.tail)
                            .help(thread)
                    }
                    Spacer(minLength: 6)
                    state(working).layoutPriority(3)
                }
                if !hand.doing.isEmpty {
                    Text(hand.doing)
                        .font(.system(size: 12)).foregroundStyle(working ? Palette.ink : Palette.muted)
                        .lineLimit(2).truncationMode(.tail)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 8) {
                    if let tab = AgentTabs.find(hand.tab) { TabLink(tab: tab, browser: browser) }
                    Spacer(minLength: 0)
                    if drive.canStop(hand) {
                        StopLink(name: hand.who.agent, jev: hand.driver == .jev) { drive.stop(hand.who.key) }
                    }
                }
                .padding(.top, 1)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 9)
    }

    /// "● Working · 2 min" in the agent's colour, "○ Idle · 14 s" quiet.
    private func state(_ working: Bool) -> some View {
        let swatch = Drive.colour(for: hand.who)
        let t = Int(max(0, now.timeIntervalSince(working ? hand.since : hand.last)))
        let span = t < 60 ? "\(t) s" : "\(t / 60) min" // a glance, not a stopwatch
        return HStack(spacing: 5) {
            if working {
                PulseDot(colour: swatch.fill, size: 6)
            } else {
                Circle().strokeBorder(Palette.muted, lineWidth: 1).frame(width: 6, height: 6)
            }
            Text(working ? "Working · \(span)" : "Idle · \(span)")
                .font(.system(size: 11.5)).monospacedDigit().foregroundStyle(Palette.muted)
        }
        .fixedSize()
    }
}

/// The tab an agent is in: its icon and title, a click away.
private struct TabLink: View {
    @ObservedObject var tab: Tab
    let browser: Browser
    @State private var over = false

    var body: some View {
        let title = tab.title.isEmpty ? (tab.address?.host ?? "New tab") : tab.title
        Button { _ = AgentsAtWork.go(to: tab, in: browser) } label: {
            HStack(spacing: 5) {
                if let icon = tab.icon {
                    Image(nsImage: icon).resizable().interpolation(.high)
                        .frame(width: 12, height: 12)
                        .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                } else {
                    Image(systemName: "globe").font(.system(size: 10)).foregroundStyle(Palette.muted).frame(width: 12, height: 12)
                }
                Text(title)
                    .font(.system(size: 11.5)).foregroundStyle(over ? Palette.ink : Palette.muted)
                    .lineLimit(1).truncationMode(.tail)
            }
            .padding(.horizontal, 6).frame(height: 20)
            .background(over ? Palette.wash : Color.clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.leading, -6)
        .onHover { over = $0 }
        .help("Go to \(title)")
    }
}

/// Stop, small: the row's one action.
private struct StopLink: View {
    let name: String
    let jev: Bool
    let action: () -> Void
    @State private var over = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "stop.fill").font(.system(size: 7.5))
                Text("Stop").font(.system(size: 11.5, weight: .medium))
            }
            .foregroundStyle(over ? Palette.ink : Palette.muted)
            .padding(.horizontal, 8).frame(height: 20)
            .background(over ? Palette.wash : Palette.ground, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
            .contentShape(Capsule())
            .fixedSize()
        }
        .buttonStyle(.plain)
        .onHover { over = $0 }
        .help(jev ? "Stop the run" : "Take the browser back from \(name) — its next calls are refused")
        .accessibilityLabel("Stop \(name)")
    }
}
