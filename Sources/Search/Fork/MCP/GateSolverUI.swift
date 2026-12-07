import AppKit
import SwiftUI

// The check solver's surfaces (GateSolver.swift): its settings in
// Settings › Agents, the menu items (the master switch and Solve Check with
// the binding), the key itself (App.swift `take` asks GateSolverKeys first),
// and the one dismissible line at the foot of the window.

// MARK: - the key

enum GateSolverKeys {
    /// The binding, pressed on a window whose tab has a page: the solver's,
    /// unless the solver is off or Find is open (⇧⌘G is Find Previous's too,
    /// and stays it while the find bar is up). Never consumed otherwise.
    @MainActor
    static func take(_ event: NSEvent, in browser: Browser) -> Bool {
        let settings = GateSolverSettings.read()
        guard settings.mode != .off, !browser.finding, let combo = settings.hotkey,
              KeyCombo.candidates(event).contains(combo),
              let tab = browser.active, !tab.isBlank else { return false }
        if event.isARepeat { return true }
        GateSolver.shared.press(tab)
        return true
    }
}

// MARK: - the menu

/// View › Check Solver (the master switch) and Solve Check, carrying the binding.
struct GateSolverCommands: Commands {
    let browser: Browser
    @AppStorage(GateSolverSettings.Key.mode, store: Store.settings) private var mode = GateSolverMode.off.rawValue
    @AppStorage(GateSolverSettings.Key.hotkey, store: Store.settings) private var hotkey = GateSolverSettings.defaultHotkey

    private var on: Bool { (GateSolverMode(rawValue: mode) ?? .off) != .off }

    var body: some Commands {
        CommandGroup(after: .sidebar) {
            Divider()
            Toggle("Check Solver", isOn: Binding(get: { on }, set: { GateSolverSettings.setOn($0) }))
            Button("Solve Check") { if let tab = browser.active { GateSolver.shared.press(tab) } }
                .keyboardShortcut(on ? (KeyCombo(hotkey) ?? KeyCombo(GateSolverSettings.defaultHotkey))?.keyboardShortcut : nil)
                .disabled(!on)
        }
    }
}

// MARK: - the line

struct GateSolverToast: View {
    let browser: Browser
    @ObservedObject private var solver = GateSolver.shared

    var body: some View {
        if let status = solver.status, browser.active?.id.uuidString == status.tab {
            HStack(spacing: 10) {
                Text(status.text)
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.ink)
                    .lineLimit(2)
                Button { solver.dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 10, weight: .semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Palette.muted)
                .accessibilityLabel("Dismiss")
            }
            .padding(.horizontal, 15)
            .padding(.vertical, 9)
            .background(Palette.ground, in: Capsule())
            .overlay(Capsule().strokeBorder(Palette.hairline, lineWidth: 1))
            .shadow(color: .black.opacity(0.10), radius: 18, y: 6)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
    }
}

// MARK: - Settings › Agents

struct GateSolverSection: View {
    @AppStorage(GateSolverSettings.Key.mode, store: Store.settings) private var mode = GateSolverMode.off.rawValue
    @AppStorage(GateSolverSettings.Key.click, store: Store.settings) private var click = GateSolverClick.confirm.rawValue
    @AppStorage(GateSolverSettings.Key.hotkey, store: Store.settings) private var hotkey = GateSolverSettings.defaultHotkey
    @AppStorage(GateSolverSettings.Key.endpoint, store: Store.settings) private var endpoint = GateSolverSettings.defaultEndpoint
    @AppStorage(GateSolverSettings.Key.region, store: Store.settings) private var region = GateSolverSettings.defaultRegion
    @AppStorage(GateSolverSettings.Key.profile, store: Store.settings) private var profile = ""
    @AppStorage(GateSolverSettings.Key.roleArn, store: Store.settings) private var roleArn = ""
    @AppStorage(GateSolverSettings.Key.minConfidence, store: Store.settings) private var minConfidence = GateSolverSettings.defaultMinConfidence

    var body: some View {
        SettingsSection("Check solver", note: "Asks the Aegis endpoint on AWS to answer a tile check, with your AWS session. Off unless you turn it on.") {
            Line("Solve", "Off; only when you press the key; or also after each page loads") {
                Segmented(options: [(GateSolverMode.off.rawValue, "Off"), (GateSolverMode.hotkey.rawValue, "On key"), (GateSolverMode.auto.rawValue, "Auto")],
                          selection: $mode)
            }
            Rule()
            Line("Answer", "Outline the tiles and click on a second press, or click at once") {
                Segmented(options: [(GateSolverClick.confirm.rawValue, "Confirm"), (GateSolverClick.answer.rawValue, "Click")],
                          selection: $click)
            }
            Rule()
            Line("Act from", "Below this confidence it only outlines, even with Click; 0% acts on every answer") {
                threshold
            }
            Rule()
            Line("Key", KeyCombo(hotkey) == nil ? "Not a key: write it as the menus do, e.g. ⇧⌘G" : "Also in View › Solve Check") {
                field($hotkey, example: GateSolverSettings.defaultHotkey, width: 80, label: "Solver key")
            }
            Rule()
            Line("Endpoint", "The SageMaker endpoint") {
                field($endpoint, example: GateSolverSettings.defaultEndpoint, width: 160, label: "Endpoint")
            }
            Rule()
            Line("Region") {
                field($region, example: GateSolverSettings.defaultRegion, width: 120, label: "Region")
            }
            Rule()
            Line("AWS profile", "AWS_PROFILE wins when Copper was started with it") {
                field($profile, example: GateSolverSettings.defaultProfile(env: ProcessInfo.processInfo.environment), width: 160, label: "AWS profile")
            }
            Rule()
            Line("Role to assume", "Optional: assumed over the profile's credentials") {
                field($roleArn, example: "arn:aws:iam::…:role/…", width: 220, label: "Role ARN")
            }
        }
    }

    /// The threshold as the solver reads it (clamped, 0.5 when unusable), in whole percent.
    private var threshold: some View {
        _ = minConfidence // redraws when the key changes; the value shown is the solver's reading of it
        let shown = GateSolverSettings.minConfidence(Store.settings.object(forKey: GateSolverSettings.Key.minConfidence))
        return HStack(spacing: 10) {
            Slider(value: Binding(get: { shown }, set: { minConfidence = ($0 * 100).rounded() / 100 }), in: 0...1, step: 0.01)
                .controlSize(.small)
                .frame(width: 140)
                .accessibilityLabel("Act from confidence")
                .accessibilityValue("\(Int((shown * 100).rounded())) percent")
            Text("\(Int((shown * 100).rounded()))%")
                .font(.system(size: 11).monospacedDigit())
                .foregroundStyle(Palette.muted)
                .frame(width: 38, alignment: .trailing)
        }
    }

    private func field(_ text: Binding<String>, example: String, width: CGFloat, label: String) -> some View {
        TextField("", text: text)
            .fieldExample(example, when: text.wrappedValue.isEmpty)
            .textFieldStyle(.plain)
            .font(.system(size: 12))
            .frame(width: width)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .settingsField()
            .accessibilityLabel(label)
    }
}
