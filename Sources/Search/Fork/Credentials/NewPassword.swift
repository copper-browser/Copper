import Foundation

/// The part a password box plays on a form that makes a new password, as the
/// page classifier reads it (`Forms.swift` `passwordRoles`).
enum PasswordRole: String, Equatable {
    /// The password you have now, on a change form.
    case current
    case new
    /// The new one again.
    case confirm

    var makesPassword: Bool { self == .new || self == .confirm }
}

/// What the page says about its new-password form: whose account it is, the
/// rules a new password must keep, and whether there is a current-password
/// box still waiting to be filled. Never a password.
struct NewPasswordPage {
    let user: String
    let rules: PasswordRules
    let hasCurrent: Bool
    let currentEmpty: Bool

    init?(_ object: Any?) {
        guard let body = object as? [String: Any], body["found"] as? Bool == true else { return nil }
        self.init(user: body["user"] as? String ?? "", rules: PasswordRules(
            passwordrules: body["rules"] as? String ?? "",
            minLength: (body["minLength"] as? NSNumber)?.intValue,
            maxLength: (body["maxLength"] as? NSNumber)?.intValue
        ), hasCurrent: body["current"] as? Bool ?? false, currentEmpty: body["currentEmpty"] as? Bool ?? false)
    }

    init(user: String, rules: PasswordRules, hasCurrent: Bool, currentEmpty: Bool) {
        self.user = user.trimmingCharacters(in: .whitespacesAndNewlines)
        self.rules = rules
        self.hasCurrent = hasCurrent
        self.currentEmpty = currentEmpty
    }
}

/// What keeping a made password asks of the stores: Copper's own in
/// `NewPasswordKeeper`, a stand-in in NewPasswordTests.
@MainActor
protocol NewPasswordStores {
    /// The accounts kept for the site, in any store.
    func users(host: String) -> [String]
    /// The login of `user` on the site that `store` keeps, and its password now.
    func current(in store: Credentials.Backend, host: String, origin: String, user: String) async throws -> (id: CredentialID, password: String)?
    /// The keychain's own copies of the account saved for one of `origins`
    /// (when another store is the target), with their passwords.
    func keychainCopies(host: String, origins: [String], user: String) throws -> [(login: Login, password: String)]
    /// Makes (`id` nil) or changes the login; its id and name.
    func write(_ store: Credentials.Backend, id: CredentialID?, host: String, user: String, password: String,
               uris: [String]) async throws -> (id: CredentialID, name: String)
    /// The login as the store holds it now, not a cache: its password and,
    /// when the store says, the passwords in its history.
    func readBack(_ id: CredentialID) async throws -> (password: String, history: [String]?)
    /// A keychain copy set to `password` by Copper's own keychain path; true once it reads back.
    func setKeychain(_ login: Login, to password: String) -> Bool
    /// The passwords Copper's list and `copper signin --account` would fill
    /// for the account on this origin now, one per way of asking, the
    /// agent's first; "" for a way that would fill none. Empty: no login.
    func filled(host: String, origin: String, user: String) async -> [String]
}

/// Fork (new-password): a strong password made, kept and only then put in the
/// page — Safari's "Use Strong Password" for any backend.
///
/// Fork (new-password-must-save): kept means kept. The password goes to a
/// store that keeps the one it replaces (Bitwarden or 1Password: the item's
/// password history), is read back from that store and compared, and must be
/// what Copper's list and `copper signin` fill for the account from now on —
/// all before a single box is filled. Anything short of that fills nothing.
/// Until then a change on a login the keychain held was filled first and only
/// offered for saving after the submit; an agent never takes that offer, and
/// accounts were changed to passwords nobody kept.
@MainActor
enum NewPassword {
    struct Failure: LocalizedError, Equatable {
        let message: String
        var errorDescription: String? { message }
    }

    /// Where a password manager stands, for choosing where a password goes.
    enum Standing: Equatable {
        case absent
        case locked
        case open
        /// Open, with no vault it may add a login to (a read-only 1Password).
        case readOnly
    }

    nonisolated static let nothing = "Nothing was made or filled."

    /// Where a made password goes: the manager chosen under Save new
    /// passwords to while it is open; with the keychain chosen (the default),
    /// Bitwarden or 1Password when one is open, since they keep the password a
    /// change replaces and the keychain doesn't. A manager that is set up but
    /// locked refuses instead of falling back: a keychain copy would sit under
    /// the vault's older password once it opens.
    nonisolated static func destination(chosen: Credentials.Backend, bitwarden: Standing,
                                        onePassword: Standing) -> Result<Credentials.Backend, Failure> {
        func closed(_ name: String, _ standing: Standing) -> Failure {
            switch standing {
            case .locked:
                return Failure(message: "\(name) is locked — unlock it in Settings › Passwords: a new password is saved there before it is filled. \(nothing)")
            case .readOnly:
                return Failure(message: "\(name) has no vault Copper may add a login to. \(nothing)")
            default:
                return Failure(message: "\(name) isn't connected — connect it in Settings › Passwords, or choose Keychain under Save new passwords to. \(nothing)")
            }
        }
        switch chosen {
        case .bitwarden: return bitwarden == .open ? .success(.bitwarden) : .failure(closed("Bitwarden", bitwarden))
        case .onePassword: return onePassword == .open ? .success(.onePassword) : .failure(closed("1Password", onePassword))
        case .keychain:
            if bitwarden == .open { return .success(.bitwarden) }
            if onePassword == .open { return .success(.onePassword) }
            if bitwarden == .locked { return .failure(closed("Bitwarden", .locked)) }
            if onePassword == .locked { return .failure(closed("1Password", .locked)) }
            return .success(.keychain)
        }
    }

    /// Where a password made now would go.
    static var destination: Result<Credentials.Backend, Failure> {
        let chosen = Store.settings.string(forKey: "passwords.backend").flatMap(Credentials.Backend.init(rawValue:)) ?? .keychain
        let bitwarden: Standing
        switch Bitwarden.shared.state {
        case .unlocked: bitwarden = .open
        case .locked: bitwarden = .locked
        default: bitwarden = .absent
        }
        let op = OnePassword.shared
        let onePassword: Standing = op.isUnlocked ? (op.saveVault == nil ? .readOnly : .open) : op.isLocked ? .locked : .absent
        return destination(chosen: chosen, bitwarden: bitwarden, onePassword: onePassword)
    }

    /// Under the row in the picker: where it goes, said before it goes.
    static func rowSubtitle(length: Int) -> String {
        switch destination {
        case .success(let store): return "\(length) characters · saved to \(store.title), then filled"
        case .failure: return "\(length) characters · can't be saved right now"
        }
    }

    /// Whose the new password is: `named` (the agent's `account`, else the
    /// account the page names), else — on a change form (`change`: it has a
    /// current-password box) — the one picked into this tab, else the only
    /// account kept for the site. A sign-up is for a new account, never the
    /// one already kept. Empty when nobody knows — and then nothing is saved,
    /// rather than a login with no name or another account's.
    nonisolated static func user(named: String, picked: String?, kept: [String], change: Bool = true) -> String {
        let named = named.trimmingCharacters(in: .whitespacesAndNewlines)
        if !named.isEmpty {
            return kept.first { $0 == named } ?? kept.first { $0.caseInsensitiveCompare(named) == .orderedSame } ?? named
        }
        guard change else { return "" }
        if let picked = picked?.trimmingCharacters(in: .whitespacesAndNewlines), !picked.isEmpty { return picked }
        let users = kept.filter { !$0.isEmpty }
        return Set(users.map { $0.lowercased() }).count == 1 ? users[0] : ""
    }

    /// The account and, when `target` keeps it already, that login.
    static func account(host: String, named: String, target: Credentials.Backend,
                        pickedHere: Credential?, change: Bool = true) -> (user: String, existing: Credential?) {
        let all = Credentials.candidates(for: host)
        let user = self.user(named: named, picked: pickedHere?.user, kept: all.map(\.user), change: change)
        let mine = all.filter { $0.source == target.source }
        guard !user.isEmpty else { return ("", nil) }
        return (user, mine.first { $0.user == user } ?? mine.first { $0.user.caseInsensitiveCompare(user) == .orderedSame })
    }

    /// The addresses a new login is saved for: the form's, and the page's
    /// when the form sits in a frame of the same site (business.apple.com
    /// around idmsa.apple.com's sign-in). Another site's page never.
    nonisolated static func uris(host: String, origin: String, pageOrigin: String?) -> [String] {
        guard let pageOrigin, pageOrigin != origin, let page = URL(string: pageOrigin)?.host,
              Vault.registrable(page) == Vault.registrable(host) else { return [origin] }
        return [origin, pageOrigin]
    }

    /// Where a made password was kept. Never the password.
    struct Kept: Equatable {
        let store: Credentials.Backend
        let id: CredentialID
        let name: String
        let created: Bool
        /// How many passwords it replaced, each now in the item's history.
        let replaced: Int
        /// The keychain copies that now hold it too, by host.
        let keychain: [String]
        let uris: [String]

        /// The item, as an answer names it.
        var itemID: String {
            switch id {
            case .keychain(let host, let user): return "\(host) · \(user)"
            case .bitwarden(let raw), .onePassword(let raw): return raw
            }
        }
    }

    struct Made {
        let password: String
        /// What went into the page's current box, read before the save.
        let current: String?
        let host: String
        let user: String
        let kept: Kept

        /// The confirmation: the account and where it went, never the password.
        var sentence: String {
            var said = "Strong password for \(user) on \(host) saved to \(kept.store.title) (\(kept.name)), read back, then filled"
            if kept.replaced > 0 { said += "; the password it replaced is in the item's password history" }
            if !kept.keychain.isEmpty { said += "; the keychain's copy was changed too" }
            return said
        }
    }

    /// Saves `password` for `user`, reads it back, sets the keychain's copies
    /// to it, checks it is what Copper fills for the account from now on, and
    /// only then calls `fill` (how many boxes took it). Throws — with nothing
    /// filled — unless every step held; a store or keychain copy already
    /// changed by then goes back to the password the site still has.
    static func keep(_ password: String, user: String, host: String, origin: String, uris: [String],
                     in store: Credentials.Backend, stores: NewPasswordStores,
                     fill: () async -> Int) async throws -> (kept: Kept, filled: Int) {
        guard !user.isEmpty else {
            throw Failure(message: "Copper doesn't know whose password this is: the page names no account. Pass account (copper autofill new-password --account USER), or put the account in the page first. \(nothing)")
        }
        let current: (id: CredentialID, password: String)?
        var copies: [(login: Login, password: String)] = []
        do {
            current = try await stores.current(in: store, host: host, origin: origin, user: user)
            if store != .keychain { copies = try stores.keychainCopies(host: host, origins: uris, user: user) }
        } catch {
            throw Failure(message: "\(error.localizedDescription). \(nothing)")
        }
        if store == .keychain, current != nil {
            throw Failure(message: "The keychain already keeps a password for \(user) on \(host) and keeps no history, so Copper won't replace it with one the site might refuse. Connect Bitwarden or 1Password in Settings › Passwords (they keep the old one), or type the new password yourself. \(nothing)")
        }
        // Every older password of the account goes through the item first,
        // so its history holds each one (Bitwarden keeps five).
        var older: [String] = []
        for old in [current?.password ?? ""] + copies.map(\.password) where !old.isEmpty && old != password && !older.contains(old) {
            older.append(old)
        }
        var id = current?.id
        var name = ""
        var synced: [(login: Login, password: String)] = []
        // The store and the keychain back to what the site still has.
        func undone(_ said: String) async -> Failure {
            var back = true
            if let id, let old = older.first {
                // Said only once the store reads back as the old one.
                let wrote = (try? await stores.write(store, id: id, host: host, user: user, password: old, uris: uris)) != nil
                let reads = wrote ? (try? await stores.readBack(id))?.password : nil
                back = reads == old
            }
            for copy in synced { back = stores.setKeychain(copy.login, to: copy.password) && back }
            guard !older.isEmpty else { return Failure(message: said) }
            return Failure(message: said + (back ? "; \(store.title) (\(name)) holds the old password again" : "; the old password is in \(name)'s password history"))
        }
        do {
            for step in older.filter({ $0 != current?.password }) + [password] {
                let written = try await stores.write(store, id: id, host: host, user: user, password: step, uris: uris)
                id = written.id
                name = written.name
            }
        } catch {
            throw await undone("Couldn't save to \(store.title), so nothing was filled — \(error.localizedDescription)")
        }
        guard let id else { throw Failure(message: "Couldn't save to \(store.title), so nothing was filled") }
        let back: (password: String, history: [String]?)
        do {
            back = try await stores.readBack(id)
        } catch {
            throw await undone("Saved to \(store.title) (\(name)), but reading it back failed, so nothing was filled — \(error.localizedDescription)")
        }
        guard back.password == password else {
            throw await undone("\(store.title) (\(name)) doesn't hold the new password when read back, so nothing was filled")
        }
        if let history = back.history, older.contains(where: { !history.contains($0) }) {
            throw await undone("\(store.title) didn't keep the replaced password in \(name)'s history, so nothing was filled")
        }
        for copy in copies where copy.password != password {
            guard stores.setKeychain(copy.login, to: password) else {
                throw await undone("Saved to \(store.title) (\(name)), but the keychain's copy for \(copy.login.host) wouldn't change, and Copper would still fill the old one there — nothing was filled")
            }
            synced.append(copy)
        }
        // What signs the account in from now on is this password: on the
        // form's origin there must be one, on the page's none older.
        for uri in uris {
            let picks = await stores.filled(host: URL(string: uri)?.host ?? host, origin: uri, user: user)
            guard picks.allSatisfy({ $0 == password }), !picks.isEmpty || uri != origin else {
                let none = picks.isEmpty || picks.contains("")
                throw await undone("Saved to \(store.title) (\(name)), but Copper would \(none ? "fill no saved password" : "still fill an older saved password") for \(user) on \(uri) — nothing was filled")
            }
        }
        let kept = Kept(store: store, id: id, name: name, created: current == nil, replaced: older.count,
                        keychain: synced.map(\.login.host), uris: uris)
        let filled = await fill()
        guard filled > 0 else {
            throw await undone("Saved to \(store.title) (\(name)), but the new password box is gone, so nothing was filled")
        }
        return (kept, filled)
    }

    /// Make, keep, then fill: the picker row's path and the agent tool's
    /// (`browser_autofill kind=new-password`). `fill` gets the new password
    /// and the one for an empty current box, and answers how many boxes took
    /// it; it runs only once the password is kept.
    static func make(page: NewPasswordPage, host: String, origin: String, pageOrigin: String?, named: String?,
                     picked: String?, in store: Credentials.Backend, stores: NewPasswordStores,
                     fill: (String, String?) async -> Int) async throws -> (made: Made, filled: Int) {
        let user = self.user(named: named ?? page.user, picked: picked, kept: stores.users(host: host), change: page.hasCurrent)
        let password = StrongPassword.generate(rules: page.rules, avoiding: [user, user.split(separator: "@").first.map(String.init) ?? ""])
        // The current password, read before the save replaces it: the one
        // Copper would sign this origin in with.
        let current = page.hasCurrent && page.currentEmpty && !user.isEmpty
            ? await stores.filled(host: host, origin: origin, user: user).first.flatMap { $0.isEmpty ? nil : $0 } : nil
        let (kept, filled) = try await keep(password, user: user, host: host, origin: origin,
                                            uris: uris(host: host, origin: origin, pageOrigin: pageOrigin),
                                            in: store, stores: stores) { await fill(password, current) }
        return (Made(password: password, current: current, host: host, user: user, kept: kept), filled)
    }
}
