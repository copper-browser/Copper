import Combine
import SwiftUI
import WebKit

// Fork (bitwarden-passkeys): Settings › Passwords › Bitwarden › Bitwarden
// passkeys — Bitwarden's own extension answering passkey requests in Copper,
// the way 1Password's does: its own window, its own vault, its own unlock
// (Touch ID through the Bitwarden desktop app). Off by default.
//
// The switch is Bitwarden's own setting ("Ask to save and use passkeys",
// vault settings `enablePasskeys`, on in a fresh Bitwarden), set through the
// bridge in Bitwarden's worker (BitwardenExtensionVault.workerScript) —
// whether or not the extension is also Copper's Bitwarden. Bitwarden itself
// registers its page hook (content/fido2-page-script.js, world MAIN) when the
// setting is on and drops it when it is off; ExtensionShims puts Copper's
// authenticator first inside that hook, so a request Bitwarden declines, or
// one cancelled in its window, falls through to Copper's passkeys.
//
// Off, Bitwarden's setting is kept off: checked when the extension starts,
// every half minute while its worker runs, and on every status the
// extension switch's bridge hears. Copper's authenticator answers as before.

@MainActor
final class BitwardenExtensionPasskeys: ObservableObject {
    static let shared = BitwardenExtensionPasskeys()
    static let key = "bitwarden.passkeys"

    /// The switch (off for a new install).
    var isOn: Bool { Store.settings.bool(forKey: Self.key) }

    /// Where it stands, for the switch's subtitle.
    enum Stand: Equatable {
        case unknown
        case missing
        case disabled
        case starting
        case unavailable(String)
        case signedOut
        case locked(email: String)
        case ready(email: String)
    }

    @Published private(set) var stand: Stand = .unknown
    /// `stand`, with the extension's presence read now rather than at the last check.
    var current: Stand {
        guard #available(macOS 15.4, *) else { return stand }
        guard let item = BitwardenExtensionVault.shared.item else { return .missing }
        guard item.enabled else { return .disabled }
        return stand == .missing || stand == .disabled ? .starting : stand
    }
    /// Bitwarden's own setting as it last said (nil: not heard).
    @Published private(set) var bitwardenSays: Bool?
    @Published private(set) var busy = false
    /// Where the switch is going while it is busy.
    @Published private(set) var wanted: Bool?
    @Published private(set) var problem: String?

    private var timer: Timer?
    private var watch: AnyCancellable?
    private var checking = false
    private var setting = false

    private init() {}

    /// At launch (Bitwarden.init's whenSettled): the setting checked once the
    /// extension's context is up, and again whenever it is loaded afresh —
    /// a reinstall starts Bitwarden with passkeys on.
    func start() {
        guard #available(macOS 15.4, *) else { return }
        watch = Extensions.shared.$contexts
            .map { $0[BitwardenExtensionVault.id].map(ObjectIdentifier.init) }
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] loaded in
                guard loaded != nil else { return }
                // Its worker takes a moment to start and set up its services.
                DispatchQueue.main.asyncAfter(deadline: .now() + 4) { Task { await self?.check(wake: true) } }
            }
        timer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { _ = Task { await self?.check(wake: false) } }
        }
        timer?.tolerance = 5
    }

    // MARK: - the switch

    /// On: Bitwarden's extension installed and enabled (BitwardenExtensionVault
    /// .install — Copper's Bitwarden left as it is) and its passkeys on.
    /// Off: its passkeys off, the extension otherwise untouched. Nil, or why.
    func setOn(_ on: Bool) async -> String? {
        guard #available(macOS 15.4, *) else { return "Extensions need macOS 15.4" }
        guard !busy else { return nil }
        problem = nil
        busy = true
        wanted = on
        defer { busy = false; wanted = nil }
        if on {
            if let why = await BitwardenExtensionVault.shared.install() {
                problem = why
                return why
            }
            objectWillChange.send()
            Store.settings.set(true, forKey: Self.key)
            stand = .starting
            // A fresh install or a just-enabled extension: its worker first.
            for _ in 0..<30 where Extensions.contexts(of: BitwardenExtensionVault.id).isEmpty {
                try? await Task.sleep(for: .seconds(1))
            }
        } else {
            objectWillChange.send()
            Store.settings.set(false, forKey: Self.key)
        }
        await check(wake: true)
        return nil
    }

    // MARK: - keeping Bitwarden's setting where the switch is

    /// Asks every profile's copy of the extension where it stands and sets
    /// its passkeys to the switch where they differ. `wake`: start a worker
    /// WebKit has let go (the half-minute timer doesn't).
    func check(wake: Bool) async {
        guard #available(macOS 15.4, *), !checking else { return }
        let vault = BitwardenExtensionVault.shared
        guard let item = vault.item else { stand = .missing; bitwardenSays = nil; return }
        guard item.enabled else { stand = .disabled; bitwardenSays = nil; return }
        let contexts = Extensions.contexts(of: BitwardenExtensionVault.id)
        guard !contexts.isEmpty else { stand = .starting; return }
        checking = true
        defer { checking = false }
        let front = Extensions.shared.context(BitwardenExtensionVault.id)
        for context in contexts {
            let first = context === front
            do {
                let answer = try await vault.status(in: context, wake: wake)
                await settle(answer, in: context, front: first)
            } catch BitwardenExtensionVault.Unanswered.asleep {
                continue // a worker WebKit let go: what it said last still stands
            } catch {
                if first { stand = .unavailable(String(error.localizedDescription.prefix(200))) }
            }
        }
    }

    /// A status the extension switch's bridge heard (BitwardenExtensionVault
    /// .refresh, the front profile's copy): set right if it says otherwise.
    func heard(_ answer: Any?) {
        guard #available(macOS 15.4, *), let context = Extensions.shared.context(BitwardenExtensionVault.id) else { return }
        Task { await settle(answer, in: context, front: true) }
    }

    @available(macOS 15.4, *)
    private func settle(_ answer: Any?, in context: WKWebExtensionContext, front: Bool) async {
        let (state, version) = BitwardenExtensionVault.parse(status: answer)
        let says = (answer as? [String: Any])?["passkeys"] as? Bool
        // A Bitwarden whose passkey setting moved: its passkeys can't be told or set from here.
        let lacks = (answer as? [String: Any])?["passkeysMissing"] as? String
        if front {
            bitwardenSays = says
            switch state {
            case .off: stand = .unknown
            case .unavailable(let why): stand = .unavailable(why)
            case _ where lacks != nil: stand = .unavailable("Bitwarden \(version ?? "?") lacks what Copper calls (\(lacks ?? ""))")
            case .signedOut: stand = .signedOut
            case .locked(let email): stand = .locked(email: email)
            case .unlocked(let email): stand = .ready(email: email)
            }
        }
        if case .unavailable = state { return }
        // Nothing guessed: a Bitwarden that doesn't say is left alone.
        guard let says, says != isOn, !setting else { return }
        setting = true
        defer { setting = false }
        do {
            let now = try await BitwardenExtensionVault.shared.setPasskeys(isOn, in: context)
            if front { bitwardenSays = now }
        } catch {
            if front { problem = "Bitwarden didn't take the passkey setting: \(String(error.localizedDescription.prefix(160)))" }
        }
    }

    /// `copper bitwarden passkeys` / the Bitwarden status report. No secret.
    func report() -> [String: Any] {
        let (key, email): (String, String?) = switch current {
        case .unknown: ("unknown", nil)
        case .missing: ("missing", nil)
        case .disabled: ("disabled", nil)
        case .starting: ("starting", nil)
        case .unavailable: ("unavailable", nil)
        case .signedOut: ("signedOut", nil)
        case .locked(let who): ("locked", who)
        case .ready(let who): ("ready", who)
        }
        var out: [String: Any] = ["on": isOn, "state": key, "email": email ?? NSNull(),
                                  "bitwardenPasskeys": bitwardenSays.map { $0 as Any } ?? NSNull(), "busy": busy]
        if case .unavailable(let why) = current { out["why"] = why }
        if let problem { out["error"] = problem }
        return out
    }
}

/// The switch, under the extension's in Settings › Passwords › Bitwarden
/// (BitwardenExtensionLines).
struct BitwardenPasskeysLine: View {
    let browser: Browser
    @ObservedObject private var passkeys = BitwardenExtensionPasskeys.shared
    @ObservedObject private var vault = BitwardenExtensionVault.shared

    var body: some View {
        Line("Bitwarden passkeys", detail) {
            HStack(spacing: 8) {
                if passkeys.busy { Ring(size: 10) }
                if passkeys.isOn, !passkeys.busy, let pill { Pill(pill.title, filled: true) { pill.run() } }
                Switch(on: Binding(get: { passkeys.wanted ?? passkeys.isOn }, set: { on in Task { _ = await passkeys.setOn(on) } }))
                    .disabled(passkeys.busy)
            }
        }
        .settingsAnchor("bitwarden.passkeys")
        .onAppear { Task { await passkeys.check(wake: false) } }
        if let problem = passkeys.problem {
            Rule()
            Line("Bitwarden passkeys couldn't be switched on", problem) {
                Pill("Try Again") { Task { _ = await passkeys.setOn(true) } }
            }
            .foregroundStyle(Palette.danger)
        }
    }

    private var detail: String {
        if passkeys.busy, let progress = vault.progress { return "Downloading Bitwarden from the Chrome Web Store… \(Int(progress * 100))%" }
        if passkeys.busy, vault.busy { return "Installing Bitwarden…" }
        if passkeys.busy { return passkeys.wanted == true ? "Turning Bitwarden's passkeys on…" : "Turning Bitwarden's passkeys off…" }
        guard passkeys.isOn else {
            return "Sign in with passkeys saved in Bitwarden, and save new ones there — Bitwarden's own extension asks in its window, like 1Password's"
        }
        switch passkeys.current {
        case .unknown, .starting: return "Starting Bitwarden's extension…"
        case .missing: return "Bitwarden's extension isn't installed — Copper's own passkeys answer until it is"
        case .disabled: return "Bitwarden's extension is turned off — Copper's own passkeys answer until it is on"
        case .unavailable(let why): return why
        case .signedOut: return "Sign in to Bitwarden in its popup to use the passkeys in your vault"
        case .locked(let email): return "Locked · \(email) — Bitwarden asks you to unlock when a site wants a passkey"
        case .ready(let email):
            return passkeys.bitwardenSays == false
                ? "Turning Bitwarden's passkeys on… · \(email)"
                : "On · \(email) — sites' passkey requests open Bitwarden's window"
        }
    }

    private var pill: (title: String, run: () -> Void)? {
        switch passkeys.current {
        case .missing: return ("Install", { Task { _ = await passkeys.setOn(true) } })
        case .disabled: return ("Turn On", { Task { _ = await passkeys.setOn(true) } })
        case .signedOut, .locked: return ("Open Bitwarden", open)
        default: return nil
        }
    }

    private func open() {
        guard #available(macOS 15.4, *) else { return }
        browser.tuning = false
        Extensions.shared.press(BitwardenExtensionVault.id)
    }
}
