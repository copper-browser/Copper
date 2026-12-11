import Foundation
import WebKit

/// Where an in-process sign-in was requested. The source is intentionally
/// used only for routing/telemetry inside Copper; it is never returned to the
/// caller as a secret-bearing value.
enum Source {
    case mcp
    case jev
}

/// Resolve a shared credential and fill it directly into the current page.
/// Secrets cross only the Copper process boundary and the page's form helper;
/// this method never returns one to MCP, Jev, or the CLI.
enum SignIn {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    /// Fork (secret-redact): the forms script's word on a sign-in as the
    /// agent's error, or nil when the password went in. None of them says
    /// the password; each says that nothing of it was left on the page.
    static func refusal(_ word: String, account: String) -> String? {
        switch word {
        case "ok": return nil
        case "not-password":
            return "refused: the box the password would go into is not a password box, so nothing was filled. Go to the step of the sign-in that shows the password box, take a fresh browser_snapshot and call again"
        case "hidden-password":
            return "refused: the page's password box is not shown yet (the sign-in asks for the account first), so nothing was filled. Enter the account and continue to the password step, take a fresh browser_snapshot and call again"
        case "other-account":
            return "refused: the account box on the page holds a different account than \(account), so nothing was filled. Put \(account) in the account box (or pass account: for the one on the page) and call again"
        case "echoed":
            return "refused: the page copied the password out of its password box, so Copper emptied every copy and the box itself. Take a fresh browser_snapshot, check the account box holds the right account, then call again"
        default:
            return "sign-in fields not found on the page"
        }
    }

    @MainActor
    static func run(_ args: [String: Any], in browser: Browser, source: Source) async throws -> [String: Any] {
        // Fork (ardia profiles): the logins of the agent tab's own profile.
        if Profiles.bound == nil, let tab = AgentTabs.target(in: browser) {
            return try await Profiles.$bound.withValue(Profiles.key(Profiles.of(tab))) { try await run(args, in: browser, source: source) }
        }
        guard let tab = AgentTabs.target(in: browser) else { throw Failure(message: AgentTabs.missing()) }
        AgentTabs.prepare(tab)
        guard !tab.shy else { throw Failure(message: "sign-in is unavailable in private tabs") }
        let what = ((args["what"] as? String) ?? "password").lowercased()
        guard what == "password" || what == "otp" || what == "passkey" else {
            throw Failure(message: "what must be password, otp or passkey")
        }
        let account = (args["account"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        if what == "passkey" {
            guard let page = tab.pageTarget else { throw Failure(message: "current tab has no host") }
            return try passkey(account: account, tab: tab, host: page.host)
        }
        // Fork (form-origin): the page itself, unless a frame is named or
        // exactly one frame holds a sign-in a shared login is saved for —
        // never wherever the caret happens to be. And only a login saved for
        // that document's exact address (scheme, host and port).
        let target = try await place(args, tab: tab, otp: what == "otp", account: account)
        let host = target.host
        let framed = target.frame == nil ? "" : " (in the embedded frame from \(target.origin))"

        let all = Credentials.candidates(for: host)
        let permitted = shared(for: target)
        guard !permitted.isEmpty else {
            let wider = AgentAccess.permitted(for: host)
            if !wider.isEmpty {
                let saved = Array(Set(wider.flatMap(\.sites))).sorted().prefix(4).joined(separator: ", ")
                throw Failure(message: "the shared login for \(host) is saved for \(saved), not \(target.origin)\(framed) — agents fill a login only on the exact address it was saved for. Save it for this address (browser_vault_save, or add the address to the item) to use it here")
            }
            if !all.isEmpty {
                throw Failure(message: "credential for \(host) exists but is not shared with agents — enable it in Settings › Passwords › Agent access")
            }
            // Bitwarden deliberately drops its metadata cache when locked. If
            // no keychain candidate remains, a locked vault is the only
            // credential source Copper can have for this host.
            if case .locked = Bitwarden.shared.state {
                throw Failure(message: "bitwarden is locked — unlock it in Settings › Passwords")
            }
            if OnePassword.shared.isLocked {
                throw Failure(message: "1password is locked — unlock it in Settings › Passwords")
            }
            throw Failure(message: "no saved credential for \(host)\(framed)\(await elsewhere(tab, target: target, otp: what == "otp"))")
        }

        let pool = what == "otp" ? permitted.filter(\.hasTOTP) : permitted
        let selected: Credential?
        if let account, !account.isEmpty {
            selected = permitted.first(where: { $0.user == account })
                ?? permitted.first(where: { $0.user.caseInsensitiveCompare(account) == .orderedSame })
            if selected == nil {
                if all.contains(where: { $0.user.caseInsensitiveCompare(account) == .orderedSame }) {
                    throw Failure(message: "account \(account) for \(host) is not shared with agents — enable it in Settings › Passwords › Agent access")
                }
                throw Failure(message: "no shared account named \(account) for \(host); saved: \(permitted.map(\.user).joined(separator: ", "))")
            }
        } else if pool.count == 1 {
            selected = pool[0]
        } else if what == "otp", pool.isEmpty {
            throw Failure(message: "no one-time code for any shared account on \(host)")
        } else {
            return ["candidates": pool.map(\.user), "host": host]
        }
        guard let credential = selected else {
            return ["candidates": pool.map(\.user), "host": host]
        }

        let submit = (args["submit"] as? Bool) ?? true

        switch what {
        case "password":
            // The field first, the secret second: a page with nothing to fill
            // never causes a read from the vault.
            guard await tab.hasPasswordField(at: target) else {
                // A passkey-only sign-in page has no password box to fill.
                if target.frame == nil, !BitwardenPasskeys.usable(on: host).filter(BitwardenPasskeys.sharedWithAgents).isEmpty {
                    throw Failure(message: "sign-in fields not found on the page; a shared Bitwarden passkey exists — call with what=passkey, then click the site's passkey button")
                }
                throw Failure(message: "sign-in fields not found on the page\(framed)\(await elsewhere(tab, target: target, otp: false))")
            }
            let secret = try await readVault(credential) { try await Credentials.secret(credential.id) }
            // Fork (secret-redact): only into a real password box, beside this
            // account, and only while it stays there (Tab.signIn, Forms.script).
            let word = await tab.signIn(user: credential.user, password: secret, at: target)
            if let refusal = SignIn.refusal(word, account: credential.user) { throw Failure(message: refusal) }
            let submitted: Bool
            if submit {
                submitted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    tab.submitSignIn(at: target) { ok in continuation.resume(returning: ok) }
                }
            } else {
                submitted = false
            }
            Credentials.touch(credential)
            let sourceName: String
            switch credential.source {
            case .bitwarden: sourceName = "bitwarden"
            case .onePassword: sourceName = "onepassword"
            case .keychain: sourceName = "keychain"
            }
            return ["filled": true, "account": credential.user, "host": host,
                    "submitted": submitted, "source": sourceName]

        case "otp":
            guard credential.hasTOTP else { throw Failure(message: "no one-time code for this account") }
            guard await tab.hasOTPField(at: target) else {
                throw Failure(message: "no one-time-code field on the page\(framed)\(await elsewhere(tab, target: target, otp: true))")
            }
            let code = try await readVault(credential) { try await Credentials.totp(credential.id) }
            let filled = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                tab.fillOTP(code, at: target) { ok in continuation.resume(returning: ok) }
            }
            guard filled else { throw Failure(message: "no one-time-code field on the page") }
            let submitted: Bool
            if submit {
                submitted = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    tab.submitOTP(at: target) { ok in continuation.resume(returning: ok) }
                }
            } else {
                submitted = false
            }
            return ["filled": true, "account": credential.user, "what": "otp", "submitted": submitted]
        default:
            throw Failure(message: "what must be password, otp or passkey")
        }
    }

    @MainActor
    private static func readVault(_ credential: Credential, _ fetch: () async throws -> String) async throws -> String {
        do {
            return try await fetch()
        } catch {
            if credential.source == .bitwarden, case .locked = Bitwarden.shared.state {
                throw Failure(message: "bitwarden is locked — unlock it in Settings › Passwords")
            }
            if credential.source == .onePassword, !OnePassword.shared.isUnlocked {
                throw Failure(message: "1password is locked — unlock it in Settings › Passwords")
            }
            throw error
        }
    }

    // MARK: - where it goes (Fork: form-origin)

    /// The shared logins an agent may fill into `target`: saved for that
    /// document's exact address, and (when asked for by name) that account.
    @MainActor
    static func shared(for target: Tab.FormTarget, account: String? = nil) -> [Credential] {
        AgentAccess.permitted(for: target.host).filter { credential in
            guard Credentials.owns(credential, origin: target.origin) else { return false }
            guard let account, !account.isEmpty else { return true }
            return credential.user.caseInsensitiveCompare(account) == .orderedSame
        }
    }

    @MainActor
    static func spot(_ frame: WKFrameInfo) -> Tab.FormTarget? {
        guard let host = Tab.bare(frame.securityOrigin.host), let origin = Credentials.origin(of: frame.securityOrigin) else { return nil }
        return Tab.FormTarget(frame: frame, host: host, origin: origin)
    }

    @MainActor
    private static func has(_ target: Tab.FormTarget, otp: Bool, in tab: Tab) async -> Bool {
        otp ? await tab.hasOTPField(at: target) : await tab.hasPasswordField(at: target)
    }

    /// The document a sign-in goes into: the frame the agent named; else the
    /// page, when it has the boxes; else the one embedded frame that has
    /// them and a shared login saved for its own address. Two such frames
    /// are a question for the agent. The caret picks nothing: a frame can
    /// take it.
    @MainActor
    static func place(_ args: [String: Any], tab: Tab, otp: Bool, account: String?) async throws -> Tab.FormTarget {
        if let named = (args["frame"] as? String)?.trimmingCharacters(in: .whitespaces), !named.isEmpty {
            let entry: Tools.Frames.Entry
            do { entry = try Tools.Frames.frame(named: named, in: tab.web) } catch { throw Failure(message: error.localizedDescription) }
            guard let target = spot(entry.info) else { throw Failure(message: "frame \(named) has no address a login could be saved for") }
            guard await Tools.Frames.isVisible(entry.info, in: tab.web) else {
                throw Failure(message: "frame \(named) is not visible on the page; refusing to sign in to a hidden or covered frame")
            }
            return target
        }
        guard let page = tab.pageTarget else { throw Failure(message: "current tab has no host") }
        if await has(page, otp: otp, in: tab) { return page }
        var owned: [(number: Int, target: Tab.FormTarget)] = []
        // Only frames whose forms script has seen a sign-in or code box: a page of ad frames costs nothing.
        for entry in await Tools.Frames.live(tab.web, where: \.signIn) {
            guard let target = spot(entry.info) else { continue }
            let matches = shared(for: target, account: account)
            guard otp ? matches.contains(where: \.hasTOTP) : !matches.isEmpty else { continue }
            guard await Tools.Frames.isVisible(entry.info, in: tab.web),
                  await has(target, otp: otp, in: tab) else { continue }
            owned.append((entry.number, target))
        }
        if owned.count > 1 {
            let list = owned.map { "f\($0.number) (\($0.target.origin))" }.joined(separator: ", ")
            throw Failure(message: "several embedded frames hold a sign-in with a shared login: \(list) — pass frame to say which")
        }
        return owned.first?.target ?? page
    }

    /// For a refusal: the embedded frames that do hold the boxes, so the
    /// agent knows where the sign-in is and why nothing went there.
    @MainActor
    private static func elsewhere(_ tab: Tab, target: Tab.FormTarget, otp: Bool) async -> String {
        guard target.frame == nil else { return "" }
        var found: [String] = []
        // Only frames whose forms script has seen a sign-in or code box: a page of ad frames costs nothing.
        for entry in await Tools.Frames.live(tab.web, where: \.signIn) {
            guard let framed = spot(entry.info), await has(framed, otp: otp, in: tab) else { continue }
            found.append("f\(entry.number) (\(framed.origin))")
        }
        guard !found.isEmpty else { return "" }
        return ". An embedded frame has the boxes: \(found.joined(separator: ", ")) — the login asked for is not a shared one saved for that address"
    }

    /// what=passkey: arm the tab so the site's next WebAuthn sign-in signs
    /// with this shared Bitwarden passkey, in-process and with no prompt
    /// (Passkeys.grant). Nothing is filled here and nothing secret is read:
    /// the key is read from the vault only when the site asks, and never
    /// leaves Copper. The agent then clicks the site's passkey button.
    @MainActor
    private static func passkey(account: String?, tab: Tab, host: String) throws -> [String: Any] {
        let all = BitwardenPasskeys.usable(on: host)
        let permitted = all.filter(BitwardenPasskeys.sharedWithAgents)
        guard !permitted.isEmpty else {
            if !all.isEmpty {
                throw Failure(message: "passkey for \(host) exists but is not shared with agents — enable it in Settings › Passwords › Agent access")
            }
            if Bitwarden.shared.viaExtension {
                throw Failure(message: "Bitwarden passkeys need the Bitwarden CLI connection; with the Bitwarden extension on, Copper can't sign with them")
            }
            if case .unlocked = Bitwarden.shared.state {} else {
                throw Failure(message: "no passkey for \(host) while Bitwarden is locked — unlock it in Settings › Passwords")
            }
            throw Failure(message: "no saved Bitwarden passkey for \(host)")
        }
        func named(_ match: BitwardenPasskeys.Match, _ name: String) -> Bool {
            [match.passkey.userName, match.item.username, match.label].contains { $0.caseInsensitiveCompare(name) == .orderedSame }
        }
        let chosen: [BitwardenPasskeys.Match]
        if let account, !account.isEmpty {
            chosen = permitted.filter { named($0, account) }
            if chosen.isEmpty, all.contains(where: { named($0, account) }) {
                throw Failure(message: "passkey for \(account) on \(host) exists but is not shared with agents — enable it in Settings › Passwords › Agent access")
            }
            if chosen.isEmpty {
                throw Failure(message: "no shared passkey named \(account) for \(host); saved: \(permitted.map(\.label).joined(separator: ", "))")
            }
        } else if permitted.count == 1 {
            chosen = permitted
        } else {
            return ["candidates": permitted.map(\.label), "host": host, "what": "passkey"]
        }
        // Bound to the page showing now: a request from another origin, or a
        // frame inside it, is not the one the agent armed for.
        guard let origin = Passkeys.origin(of: tab.address) else {
            throw Failure(message: "the tab has no page to sign in to")
        }
        Passkeys.grant(chosen, tab: tab.id, origin: origin)
        return ["armed": true, "what": "passkey", "account": chosen[0].label, "host": host, "source": "bitwarden",
                "next": "click the site's passkey sign-in button within 60 s; Copper signs that request in-process"]
    }
}
