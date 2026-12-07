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

@Test @MainActor func aNewLoginIsSavedReadBackAndCheckedBeforeAnythingIsFilled() async {
    let stores = Stores()
    let out = await run(stores)
    #expect(out.error == nil)
    // The last two checks are what signs the account in on the form's origin and on its page's.
    #expect(stores.log == ["filled", "current", "copies", "create", "readBack", "filled", "filled", "fill"])
    let made = out.made
    #expect(made?.kept.store == .bitwarden && made?.kept.created == true && made?.kept.name == "idmsa.apple.com")
    #expect(made?.kept.uris == ["https://idmsa.apple.com", "https://business.apple.com"])
    #expect(out.filled == stores.held[.bitwarden("new-item")])
    // The answer names the store and item, never the password.
    #expect(made.map { !$0.sentence.contains($0.password) && $0.sentence.contains("Bitwarden (idmsa.apple.com)") } == true)
}

@Test @MainActor func aChangeKeepsTheReplacedPasswordsInTheItemsHistoryAndTheKeychainCopyFollows() async {
    let stores = Stores()
    stores.existing = (.bitwarden("item-1"), "vault-old")
    stores.copies = [(Login(host: "idmsa.apple.com", user: "ana@example.com", password: "", used: nil), "keychain-old")]
    let out = await run(stores)
    #expect(out.error == nil)
    // The keychain's old password goes through the item first, so both are in its history.
    #expect(stores.log == ["filled", "current", "copies", "update", "update", "readBack", "keychain", "filled", "filled", "fill"])
    #expect(stores.history[.bitwarden("item-1")] == ["keychain-old", "vault-old"])
    #expect(stores.keychain["idmsa.apple.com"] == out.filled)
    #expect(out.made?.kept.replaced == 2 && out.made?.kept.keychain == ["idmsa.apple.com"] && out.made?.kept.created == false)
}

@Test @MainActor func aLoginOnlyTheKeychainHadBecomesAVaultItemWithTheOldOneInItsHistory() async {
    let stores = Stores()
    stores.copies = [(Login(host: "idmsa.apple.com", user: "ana@example.com", password: "", used: nil), "keychain-old")]
    let out = await run(stores)
    #expect(out.error == nil)
    #expect(stores.log == ["filled", "current", "copies", "create", "update", "readBack", "keychain", "filled", "filled", "fill"])
    #expect(stores.history[.bitwarden("new-item")] == ["keychain-old"])
    #expect(out.made?.kept.created == true)
}

@Test @MainActor func nobodysPasswordIsNeverMade() async {
    let stores = Stores()
    stores.kept = ["ana@example.com"]
    let out = await run(stores, page: NewPasswordPage(user: "", rules: page.rules, hasCurrent: false, currentEmpty: false))
    #expect(out.error?.contains("names no account") == true)
    #expect(!stores.log.contains("create") && !stores.log.contains("fill"))
    // `account` names it when the page doesn't.
    let named = Stores()
    let made = await run(named, page: NewPasswordPage(user: "", rules: page.rules, hasCurrent: false, currentEmpty: false), named: "bo@example.com")
    #expect(made.error == nil && made.made?.user == "bo@example.com")
}

@Test @MainActor func theKeychainNeverReplacesAPasswordItHolds() async {
    let stores = Stores()
    stores.existing = (.keychain(host: "idmsa.apple.com", user: "ana@example.com"), "")
    let out = await run(stores, store: .keychain)
    #expect(out.error?.contains("keeps no history") == true)
    #expect(!stores.log.contains("update") && !stores.log.contains("create") && !stores.log.contains("fill"))
}

@Test @MainActor func aSaveThatFailsFillsNothing() async {
    let stores = Stores()
    stores.writeFails = true
    let out = await run(stores)
    #expect(out.error?.contains("nothing was filled") == true)
    #expect(!stores.log.contains("fill") && !stores.log.contains("readBack"))
}

@Test @MainActor func aReadBackThatDiffersFillsNothing() async {
    let stores = Stores()
    stores.readsBack = "something-else"
    let out = await run(stores)
    #expect(out.error?.contains("read back") == true)
    #expect(!stores.log.contains("fill"))
}

@Test @MainActor func aChangeWhoseHistoryLostTheOldPasswordIsPutBackAndFillsNothing() async {
    let stores = Stores()
    stores.existing = (.bitwarden("item-1"), "vault-old")
    stores.keepsHistory = false
    let out = await run(stores)
    #expect(out.error?.contains("holds the old password again") == true)
    #expect(stores.held[.bitwarden("item-1")] == "vault-old")
    #expect(!stores.log.contains("fill"))
}

@Test @MainActor func anOlderCopyCopperWouldStillFillStopsTheFill() async {
    let stores = Stores()
    stores.stale = "older-copy"
    let out = await run(stores)
    #expect(out.error?.contains("older saved password") == true)
    #expect(!stores.log.contains("fill"))
    let refused = Stores()
    refused.copies = [(Login(host: "idmsa.apple.com", user: "ana@example.com", password: "", used: nil), "keychain-old")]
    refused.keychainRefuses = true
    #expect(await run(refused).error?.contains("keychain's copy") == true)
    #expect(!refused.log.contains("fill"))
}

@Test @MainActor func aBoxGoneAfterTheSavePutsTheOldPasswordBack() async {
    // The site never got the new password: the item and the keychain's copy go back to the old one.
    let stores = Stores()
    stores.existing = (.bitwarden("item-1"), "vault-old")
    stores.copies = [(Login(host: "idmsa.apple.com", user: "ana@example.com", password: "", used: nil), "vault-old")]
    let out = await run(stores, boxes: 0)
    #expect(out.error?.contains("box is gone") == true && out.error?.contains("holds the old password again") == true)
    #expect(stores.held[.bitwarden("item-1")] == "vault-old" && stores.keychain["idmsa.apple.com"] == "vault-old")
}

@Test @MainActor func aFailureAfterTheSaveLeavesTheStoreAsTheSiteHasIt() async {
    let stores = Stores()
    stores.existing = (.bitwarden("item-1"), "vault-old")
    stores.stale = "older-copy"
    #expect(await run(stores).error?.contains("holds the old password again") == true)
    #expect(stores.held[.bitwarden("item-1")] == "vault-old")
}

@Test @MainActor func theCurrentBoxGetsThePasswordCopperWouldHaveSignedInWith() async {
    let stores = Stores()
    stores.existing = (.bitwarden("item-1"), "vault-old")
    let out = await run(stores)
    #expect(out.current == "vault-old")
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

@Test func theAccountIsNamedPickedOrTheOnlyOneKept() {
    #expect(NewPassword.user(named: " Ana@Example.com ", picked: nil, kept: ["ana@example.com"]) == "ana@example.com")
    #expect(NewPassword.user(named: "new@x.com", picked: "ana", kept: ["ana"]) == "new@x.com")
    #expect(NewPassword.user(named: "", picked: "bo", kept: ["ana", "cy"]) == "bo")
    #expect(NewPassword.user(named: "", picked: nil, kept: ["ana", "ANA"]) == "ana")
    #expect(NewPassword.user(named: "", picked: nil, kept: ["ana", "cy"]).isEmpty)
    #expect(NewPassword.user(named: "", picked: nil, kept: []).isEmpty)
    // A sign-up (no current-password box) is a new account: never the one kept, never the one picked.
    #expect(NewPassword.user(named: "", picked: "bo", kept: ["ana"], change: false).isEmpty)
    #expect(NewPassword.user(named: "cy@x.com", picked: "bo", kept: ["ana"], change: false) == "cy@x.com")
}

@Test func aNewLoginIsForTheFormsOriginAndItsSitesPage() {
    #expect(NewPassword.uris(host: "idmsa.apple.com", origin: "https://idmsa.apple.com", pageOrigin: "https://business.apple.com")
        == ["https://idmsa.apple.com", "https://business.apple.com"])
    #expect(NewPassword.uris(host: "idmsa.apple.com", origin: "https://idmsa.apple.com", pageOrigin: "https://idmsa.apple.com")
        == ["https://idmsa.apple.com"])
    // Another site's page never gets the login.
    #expect(NewPassword.uris(host: "accounts.example.com", origin: "https://accounts.example.com", pageOrigin: "https://evil.test")
        == ["https://accounts.example.com"])
    #expect(NewPassword.uris(host: "x.com", origin: "https://x.com", pageOrigin: nil) == ["https://x.com"])
}

@Test @MainActor func anAgentThatWouldGetNoSharedLoginGetsNoCurrentPasswordAndNoFill() async {
    // The login Copper would fill is one the agent may not use: "" for the agent's way of asking.
    let stores = Stores()
    stores.picks = ["", "someone-elses"]
    let out = await run(stores)
    #expect(out.error?.contains("fill no saved password") == true)
    #expect(out.current == nil && !stores.log.contains("fill"))
}
