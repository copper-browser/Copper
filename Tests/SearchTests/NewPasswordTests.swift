import Foundation
import Testing
@testable import Search

// Fork (new-password-must-save): a made password is saved, read back from
// its store and checked to be what Copper fills from now on — and only then
// filled (Fork/Credentials/NewPassword.swift). Every way that can fail fills
// nothing. The stores here are a stand-in that writes down what was asked
// of it, in order; no keychain, vault or page is touched.

@MainActor
private final class Stores: NewPasswordStores {
    var log: [String] = []
    var kept: [String] = []
    /// The store's login for the account: id and password, when there is one.
    var existing: (id: CredentialID, password: String)?
    var copies: [(login: Login, password: String)] = []
    /// What the store holds after each write, by id.
    var held: [CredentialID: String] = [:]
    var history: [CredentialID: [String]] = [:]
    var keepsHistory = true
    var writeFails = false
    var readsBack: String?
    var stale: String?
    /// What `filled` answers instead, when set.
    var picks: [String]?
    var keychainRefuses = false
    var keychain: [String: String] = [:]

    func users(host: String) -> [String] { kept }

    func current(in store: Credentials.Backend, host: String, origin: String, user: String) async throws -> (id: CredentialID, password: String)? {
        log.append("current")
        return existing
    }

    func keychainCopies(host: String, origins: [String], user: String) throws -> [(login: Login, password: String)] {
        log.append("copies")
        return copies
    }

    func write(_ store: Credentials.Backend, id: CredentialID?, host: String, user: String, password: String,
               uris: [String]) async throws -> (id: CredentialID, name: String) {
        log.append(id == nil ? "create" : "update")
        if writeFails { throw NewPassword.Failure(message: "the server said no") }
        let id = id ?? .bitwarden("new-item")
        if let before = held[id] ?? (existing?.id == id ? existing?.password : nil), keepsHistory {
            history[id, default: []].insert(before, at: 0)
        }
        held[id] = password
        return (id, host)
    }

    func readBack(_ id: CredentialID) async throws -> (password: String, history: [String]?) {
        log.append("readBack")
        return (readsBack ?? held[id] ?? "", history[id] ?? [])
    }

    func setKeychain(_ login: Login, to password: String) -> Bool {
        log.append("keychain")
        if keychainRefuses { return false }
        keychain[login.host] = password
        return true
    }

    func filled(host: String, origin: String, user: String) async -> [String] {
        log.append("filled")
        if let picks { return picks }
        if let stale { return [stale] }
        return held.values.first.map { [$0] } ?? existing.map { [$0.password] } ?? []
    }
}

private let page = NewPasswordPage(user: "ana@example.com", rules: PasswordRules(passwordrules: "", minLength: nil, maxLength: nil),
                                   hasCurrent: true, currentEmpty: true)
private let origin = "https://idmsa.apple.com"

/// Runs `make` with a fill that writes itself into the log; nil error when it filled.
@MainActor
private func run(_ stores: Stores, page: NewPasswordPage = page, named: String? = nil, store: Credentials.Backend = .bitwarden,
                 boxes: Int = 2) async -> (made: NewPassword.Made?, error: String?, filled: String?, current: String?) {
    var filled: String?
    var current: String?
    do {
        let (made, _) = try await NewPassword.make(page: page, host: "idmsa.apple.com", origin: origin,
                                                   pageOrigin: "https://business.apple.com", named: named, picked: nil,
                                                   in: store, stores: stores) { password, old in
            stores.log.append("fill")
            filled = password
            current = old
            return boxes
        }
        return (made, nil, filled, current)
    } catch {
        return (nil, error.localizedDescription, filled, current)
    }
}

private func keychainCopy(_ password: String) -> (login: Login, password: String) {
    (Login(host: "idmsa.apple.com", user: "ana@example.com", password: "", used: nil), password)
}

private let noAccount = NewPasswordPage(user: "", rules: page.rules, hasCurrent: false, currentEmpty: false)

@Test @MainActor func aMadePasswordIsSavedReadBackAndCheckedBeforeAnythingIsFilled() async {
    // A new login: saved, read back, checked, then filled.
    let new = Stores()
    let created = await run(new)
    #expect(created.error == nil)
    // The last two checks are what signs the account in on the form's origin and on its page's.
    #expect(new.log == ["filled", "current", "copies", "create", "readBack", "filled", "filled", "fill"])
    let made = created.made
    #expect(made?.kept.store == .bitwarden && made?.kept.created == true && made?.kept.name == "idmsa.apple.com")
    #expect(made?.kept.uris == ["https://idmsa.apple.com", "https://business.apple.com"])
    #expect(created.filled == new.held[.bitwarden("new-item")])
    // The answer names the store and item, never the password.
    #expect(made.map { !$0.sentence.contains($0.password) && $0.sentence.contains("Bitwarden (idmsa.apple.com)") } == true)

    // A change keeps the replaced passwords in the item's history and the keychain copy follows.
    let change = Stores()
    change.existing = (.bitwarden("item-1"), "vault-old")
    change.copies = [keychainCopy("keychain-old")]
    let changed = await run(change)
    #expect(changed.error == nil)
    // The keychain's old password goes through the item first, so both are in its history.
    #expect(change.log == ["filled", "current", "copies", "update", "update", "readBack", "keychain", "filled", "filled", "fill"])
    #expect(change.history[.bitwarden("item-1")] == ["keychain-old", "vault-old"])
    #expect(change.keychain["idmsa.apple.com"] == changed.filled)
    #expect(changed.made?.kept.replaced == 2 && changed.made?.kept.keychain == ["idmsa.apple.com"] && changed.made?.kept.created == false)
    // The current box gets the password Copper would have signed in with.
    #expect(changed.current == "vault-old")

    // A login only the keychain had becomes a vault item with the old one in its history.
    let moved = Stores()
    moved.copies = [keychainCopy("keychain-old")]
    let adopted = await run(moved)
    #expect(adopted.error == nil)
    #expect(moved.log == ["filled", "current", "copies", "create", "update", "readBack", "keychain", "filled", "filled", "fill"])
    #expect(moved.history[.bitwarden("new-item")] == ["keychain-old"])
    #expect(adopted.made?.kept.created == true)
}

@Test @MainActor func aMadePasswordNeverReplacesOrGuessesWhatItShouldNot() async {
    // Nobody's password is never made; `account` names it when the page doesn't.
    let nobody = Stores()
    nobody.kept = ["ana@example.com"]
    let none = await run(nobody, page: noAccount)
    #expect(none.error?.contains("names no account") == true)
    #expect(!nobody.log.contains("create") && !nobody.log.contains("fill"))
    let named = await run(Stores(), page: noAccount, named: "bo@example.com")
    #expect(named.error == nil && named.made?.user == "bo@example.com")

    // The keychain never replaces a password it holds.
    let keychain = Stores()
    keychain.existing = (.keychain(host: "idmsa.apple.com", user: "ana@example.com"), "")
    let kept = await run(keychain, store: .keychain)
    #expect(kept.error?.contains("keeps no history") == true)
    #expect(!keychain.log.contains("update") && !keychain.log.contains("create") && !keychain.log.contains("fill"))

    // An agent that would get no shared login gets no current password and no fill.
    // The login Copper would fill is one the agent may not use: "" for the agent's way of asking.
    let agent = Stores()
    agent.picks = ["", "someone-elses"]
    let refused = await run(agent)
    #expect(refused.error?.contains("fill no saved password") == true)
    #expect(refused.current == nil && !agent.log.contains("fill"))
}

@Test @MainActor func everyFailureFillsNothingAndPutsTheOldPasswordBack() async {
    // A save that fails fills nothing.
    let save = Stores()
    save.writeFails = true
    #expect(await run(save).error?.contains("nothing was filled") == true)
    #expect(!save.log.contains("fill") && !save.log.contains("readBack"))

    // A read back that differs fills nothing.
    let differs = Stores()
    differs.readsBack = "something-else"
    #expect(await run(differs).error?.contains("read back") == true)
    #expect(!differs.log.contains("fill"))

    // A change whose history lost the old password is put back and fills nothing.
    let lost = Stores()
    lost.existing = (.bitwarden("item-1"), "vault-old")
    lost.keepsHistory = false
    #expect(await run(lost).error?.contains("holds the old password again") == true)
    #expect(lost.held[.bitwarden("item-1")] == "vault-old")
    #expect(!lost.log.contains("fill"))

    // An older copy Copper would still fill stops the fill; so does a keychain that refuses.
    let older = Stores()
    older.stale = "older-copy"
    #expect(await run(older).error?.contains("older saved password") == true)
    #expect(!older.log.contains("fill"))
    let refused = Stores()
    refused.copies = [keychainCopy("keychain-old")]
    refused.keychainRefuses = true
    #expect(await run(refused).error?.contains("keychain's copy") == true)
    #expect(!refused.log.contains("fill"))

    // A box gone after the save: the site never got the new password, so the item and the keychain's copy go back.
    let gone = Stores()
    gone.existing = (.bitwarden("item-1"), "vault-old")
    gone.copies = [keychainCopy("vault-old")]
    let box = await run(gone, boxes: 0)
    #expect(box.error?.contains("box is gone") == true && box.error?.contains("holds the old password again") == true)
    #expect(gone.held[.bitwarden("item-1")] == "vault-old" && gone.keychain["idmsa.apple.com"] == "vault-old")

    // A failure after the save leaves the store as the site has it.
    let after = Stores()
    after.existing = (.bitwarden("item-1"), "vault-old")
    after.stale = "older-copy"
    #expect(await run(after).error?.contains("holds the old password again") == true)
    #expect(after.held[.bitwarden("item-1")] == "vault-old")
}

@Test func aVaultThatIsSetUpButLockedRefusesInsteadOfTheKeychain() {
    func to(_ chosen: Credentials.Backend, _ bw: NewPassword.Standing, _ op: NewPassword.Standing) -> Credentials.Backend? {
        try? NewPassword.destination(chosen: chosen, bitwarden: bw, onePassword: op).get()
    }
    // The keychain chosen (the default) with Bitwarden open: Bitwarden.
    #expect(to(.keychain, .open, .absent) == .bitwarden)
    #expect(to(.keychain, .absent, .open) == .onePassword)
    #expect(to(.keychain, .absent, .absent) == .keychain)
    #expect(to(.keychain, .absent, .readOnly) == .keychain)
    #expect(to(.keychain, .locked, .absent) == nil)
    #expect(to(.keychain, .absent, .locked) == nil)
    #expect(to(.bitwarden, .open, .open) == .bitwarden)
    #expect(to(.bitwarden, .locked, .open) == nil)
    #expect(to(.bitwarden, .absent, .absent) == nil)
    #expect(to(.onePassword, .open, .open) == .onePassword)
    #expect(to(.onePassword, .open, .readOnly) == nil)
    let locked = NewPassword.destination(chosen: .keychain, bitwarden: .locked, onePassword: .absent)
    if case .failure(let failure) = locked { #expect(failure.message.contains("Bitwarden is locked")) }
}

@Test func theAccountIsNamedPickedOrTheOnlyOneKeptAndTheLoginIsForTheFormsOrigin() {
    #expect(NewPassword.user(named: " Ana@Example.com ", picked: nil, kept: ["ana@example.com"]) == "ana@example.com")
    #expect(NewPassword.user(named: "new@x.com", picked: "ana", kept: ["ana"]) == "new@x.com")
    #expect(NewPassword.user(named: "", picked: "bo", kept: ["ana", "cy"]) == "bo")
    #expect(NewPassword.user(named: "", picked: nil, kept: ["ana", "ANA"]) == "ana")
    #expect(NewPassword.user(named: "", picked: nil, kept: ["ana", "cy"]).isEmpty)
    #expect(NewPassword.user(named: "", picked: nil, kept: []).isEmpty)
    // A sign-up (no current-password box) is a new account: never the one kept, never the one picked.
    #expect(NewPassword.user(named: "", picked: "bo", kept: ["ana"], change: false).isEmpty)
    #expect(NewPassword.user(named: "cy@x.com", picked: "bo", kept: ["ana"], change: false) == "cy@x.com")

    #expect(NewPassword.uris(host: "idmsa.apple.com", origin: "https://idmsa.apple.com", pageOrigin: "https://business.apple.com")
        == ["https://idmsa.apple.com", "https://business.apple.com"])
    #expect(NewPassword.uris(host: "idmsa.apple.com", origin: "https://idmsa.apple.com", pageOrigin: "https://idmsa.apple.com")
        == ["https://idmsa.apple.com"])
    // Another site's page never gets the login.
    #expect(NewPassword.uris(host: "accounts.example.com", origin: "https://accounts.example.com", pageOrigin: "https://evil.test")
        == ["https://accounts.example.com"])
    #expect(NewPassword.uris(host: "x.com", origin: "https://x.com", pageOrigin: nil) == ["https://x.com"])
}
