import Foundation

/// Fork (new-password-must-save): `NewPasswordStores` over Copper's own
/// stores — the keychain (`Vault`), Bitwarden (the `bw` CLI or its extension)
/// and 1Password. `agent`: an agent asked, so a login it may not use is left
/// alone, and a login it makes is shared with agents at once, so `copper
/// signin` finds it.
@MainActor
struct NewPasswordKeeper: NewPasswordStores {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    let agent: Bool

    func users(host: String) -> [String] { Credentials.candidates(for: host).map(\.user) }

    func current(in store: Credentials.Backend, host: String, origin: String,
                 user: String) async throws -> (id: CredentialID, password: String)? {
        switch store {
        case .keychain:
            // Only whether there is one: the keychain target refuses then.
            guard let login = Vault.logins(matching: host).first(where: { same($0.user, user) }) else { return nil }
            return (.keychain(host: login.host, user: login.user), "")
        case .bitwarden:
            // The vault as it is now, not as the cache last saw it: a login
            // missed here would be made a second time.
            if Bitwarden.shared.viaExtension {
                await Bitwarden.shared.refreshCacheIfPossible()
            } else {
                _ = try await Bitwarden.shared.items()
                _ = try await Bitwarden.shared.folders()
            }
            // The item saved for this very address first, then the site's.
            let items = Credentials.itemsMatching(host: host).filter { same($0.username, user) }
                .sorted { Credentials.owns(autofillID: $0.id, origin: origin) && !Credentials.owns(autofillID: $1.id, origin: origin) }
            guard let item = items.first(where: { $0.username == user }) ?? items.first else { return nil }
            try mayChange(.bitwarden(item.id), owned: Credentials.owns(autofillID: item.id, origin: origin), user: item.username, origin: origin)
            return (.bitwarden(item.id), try await Bitwarden.shared.password(for: item.id))
        case .onePassword:
            let items = Credentials.onePasswordItemsMatching(host: host).filter { same($0.username, user) }
                .sorted { Credentials.owns(autofillID: "op:" + $0.id, origin: origin) && !Credentials.owns(autofillID: "op:" + $1.id, origin: origin) }
            guard let item = items.first(where: { $0.username == user }) ?? items.first else { return nil }
            try mayChange(.onePassword(item.id), owned: Credentials.owns(autofillID: "op:" + item.id, origin: origin), user: item.username, origin: origin)
            return (.onePassword(item.id), try await OnePassword.shared.password(for: item.id))
        }
    }

    func keychainCopies(host: String, origins: [String], user: String) throws -> [(login: Login, password: String)] {
        // Copies for this very origin only: a change made on another
        // subdomain's form never rewrites the login kept for this one.
        try Vault.logins(matching: host)
            .filter { login in same(login.user, user) && origins.contains { Credentials.saved(login.origin ?? login.host, isFor: $0) } }
            .map { login in
                try mayChange(.keychain(host: login.host, user: login.user), owned: true, user: login.user, origin: origins.first ?? host)
                guard let password = Vault.resolve(login)?.password else {
                    throw Failure(message: "The keychain wouldn't give up its copy of \(login.user) on \(login.host), so Copper can't keep it")
                }
                return (login, password)
            }
    }

    func write(_ store: Credentials.Backend, id: CredentialID?, host: String, user: String, password: String,
               uris: [String]) async throws -> (id: CredentialID, name: String) {
        var made: [CredentialID] = []
        let answer: (id: CredentialID, name: String)
        switch store {
        case .keychain:
            for uri in uris {
                guard let place = URL(string: uri)?.host?.lowercased() else { continue }
                guard Vault.save(host: place, user: user, password: password, used: Date(), origin: uri) else {
                    throw Failure(message: "The keychain refused the login")
                }
                made.append(.keychain(host: place, user: user))
            }
            answer = (.keychain(host: host, user: user), host)
        case .bitwarden:
            var raw: String?
            if case .bitwarden(let known) = id { raw = known }
            answer = try await Bitwarden.shared.keep(id: raw, name: host, user: user, password: password, uris: uris)
            made = [answer.id]
        case .onePassword:
            if case .onePassword(let raw) = id {
                try await OnePassword.shared.update(id: raw, password: password)
                answer = (.onePassword(raw), OnePassword.shared.cachedItems.first { $0.id == raw }?.title ?? host)
            } else {
                let raw = try await OnePassword.shared.create(host: host, user: user, password: password, origin: uris.first, also: Array(uris.dropFirst()))
                answer = (.onePassword(raw), host)
            }
            made = [answer.id]
        }
        // A login an agent made is one it may use.
        if agent, id == nil, !AgentAccess.shareAll {
            AgentAccess.allowed.formUnion(made.map(\.string))
        }
        return answer
    }

    func readBack(_ id: CredentialID) async throws -> (password: String, history: [String]?) {
        switch id {
        case .keychain(let host, let user):
            guard let password = Vault.secret(host: host, user: user) else { throw Failure(message: "The keychain didn't give the login back") }
            return (password, nil)
        case .bitwarden(let raw):
            return try await Bitwarden.shared.readBack(id: raw)
        case .onePassword(let raw):
            // 1Password keeps every password an item had, on its own.
            return (try await OnePassword.shared.readBack(id: raw), nil)
        }
    }

    func setKeychain(_ login: Login, to password: String) -> Bool {
        guard Vault.save(host: login.host, user: login.user, password: password, used: Date(), origin: login.origin,
                         in: login.profile) else { return false }
        var again = login
        again.password = ""
        return Vault.resolve(again)?.password == password
    }

    func filled(host: String, origin: String, user: String) async -> [String] {
        // As `copper signin` picks (SignIn.run): logins saved for this very
        // origin, the account by name — and, for an agent, among the shared
        // first; "" when an agent would get none (so never another's password
        // in the current box, and never a pass for a login it can't use).
        let here = Credentials.candidates(for: host).filter { Credentials.owns($0, origin: origin) }
        func pick(_ list: [Credential]) -> Credential? {
            list.first { $0.user == user } ?? list.first { $0.user.caseInsensitiveCompare(user) == .orderedSame }
        }
        guard let anyone = pick(here) else { return [] }
        var picks: [Credential?] = [anyone]
        if agent { picks.insert(pick(here.filter(AgentAccess.isAllowed)), at: 0) }
        var out: [String] = []
        for credential in picks {
            guard let credential else { out.append(""); continue }
            out.append((try? await Credentials.secret(credential.id)) ?? "")
        }
        return out
    }

    /// An agent changes only a login shared with it and saved for this very
    /// origin (Fork: form-origin).
    private func mayChange(_ id: CredentialID, owned: Bool, user: String, origin: String) throws {
        guard agent else { return }
        let hint: Credential.AgentHint
        switch id {
        case .keychain: hint = .none
        case .bitwarden(let raw): hint = Credentials.agentHint(autofillID: raw) ?? .none
        case .onePassword(let raw): hint = Credentials.agentHint(autofillID: "op:" + raw) ?? .none
        }
        guard hint != .deny, AgentAccess.shareAll || hint == .allow || AgentAccess.allowed.contains(id.string) else {
            throw Failure(message: "The saved login \(user) is not shared with agents — enable it in Settings › Passwords › Agent access")
        }
        guard owned else {
            throw Failure(message: "The saved login \(user) is saved for another address than \(origin) — agents change a password only on the exact address (scheme, host and port) it was saved for")
        }
    }

    private func same(_ a: String, _ b: String) -> Bool { a.caseInsensitiveCompare(b) == .orderedSame }
}

extension Bitwarden {
    /// Fork (new-password-must-save): a login made (`id` nil) or its
    /// password changed, with every address in `uris` on it. Bitwarden keeps
    /// the password a change replaces in the item's password history.
    func keep(id: String?, name: String, user: String, password: String,
              uris: [String]) async throws -> (id: CredentialID, name: String) {
        if viaExtension {
            if let id {
                try await BitwardenExtensionVault.shared.update(id: id, password: password, also: uris)
                return (.bitwarden(id), cachedItems.first { $0.id == id }?.name ?? name)
            }
            let made = try await BitwardenExtensionVault.shared.create(host: name, user: user, password: password,
                                                                       origin: uris.first, also: Array(uris.dropFirst()))
            return (.bitwarden(made), name)
        }
        var object: [String: Any]
        var login: [String: Any]
        if let id {
            object = try await rawItem(id: id)
            login = object["login"] as? [String: Any] ?? [:]
        } else {
            object = try await itemTemplate()
            object["type"] = 1
            object["name"] = name
            object["folderId"] = NSNull()
            login = ["username": user, "totp": NSNull(), "uris": [] as [Any]]
        }
        login["password"] = password
        var listed = login["uris"] as? [[String: Any]] ?? []
        for uri in uris where !listed.contains(where: { ($0["uri"] as? String).map { Credentials.saved($0, isFor: uri) } ?? false }) {
            listed.append(["uri": uri, "match": NSNull()])
        }
        login["uris"] = listed
        object["login"] = login
        let saved = try await write(object, id: id)
        // The list again now (not a refresh that may be skipped), so the
        // check of what Copper fills next sees the login as saved.
        _ = try? await items()
        return (.bitwarden(saved), object["name"] as? String ?? name)
    }

    /// Fork (new-password-must-save): the login as the vault holds it now —
    /// its password and the passwords in its history — not the cache.
    func readBack(id: String) async throws -> (password: String, history: [String]?) {
        if viaExtension {
            return (try await BitwardenExtensionVault.shared.password(for: id),
                    try await BitwardenExtensionVault.shared.history(for: id))
        }
        let object = try await rawItem(id: id)
        let history = (object["passwordHistory"] as? [[String: Any]] ?? []).compactMap { $0["password"] as? String }
        return ((object["login"] as? [String: Any])?["password"] as? String ?? "", history)
    }
}
