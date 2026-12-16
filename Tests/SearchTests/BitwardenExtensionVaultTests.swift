import Foundation
import JavaScriptCore
import Testing
@testable import Search

// The Bitwarden extension as Copper's vault (Fork/Credentials/
// BitwardenExtensionVault.swift): what Copper reads from the extension's
// answers, and the worker's half run in JavaScriptCore against a stand-in
// MainBackground. The bridge leans on Bitwarden's internals, so the cases
// that matter most are the ones where they aren't what it expects: it must
// say "unavailable" and hand over nothing.

/// A worker global with a BroadcastChannel whose messages land in `sent`,
/// and a `bitwardenMain` built by `main` (JavaScript; empty for none).
private func worker(main: String) -> JSContext {
    let js = JSContext()!
    js.evaluateScript("""
        var self = this;
        var sent = [];
        var channels = [];
        function BroadcastChannel(name) { this.name = name; channels.push(this); }
        BroadcastChannel.prototype.postMessage = function (m) { sent.push(JSON.parse(JSON.stringify(m))); };
        var setTimeout = function () { return 0; }, clearTimeout = function () {};
        var chrome = { runtime: { getManifest: function () { return { version: "2026.11.0" }; } } };
        function of(v) { return { subscribe: function (o) { o.next(v); return { unsubscribe: function () {} }; } }; }
        function ask(op, args) { channels[0].onmessage({ data: { ask: "q" + sent.length, op: op, args: args || {} } }); }
        \(main)
        """)
    js.evaluateScript(BitwardenExtensionVault.workerScript)
    return js
}

/// A MainBackground with every service the bridge asks for, an unlocked
/// account, and one login holding every kind of secret.
private let fullMain = """
    var login = { id: "c1", type: 1, name: "Example", folderId: "f1", deletedDate: null, edit: true,
      login: { username: "ana@example.com", password: "hunter2", totp: "JBSWY3DPEHPK3PXP",
               uris: [{ uri: "https://example.com/login", match: null }, { uri: "", match: 0 }] },
      fields: [{ name: "pin", value: "1234", type: 1 }, { name: "team", value: "blue", type: 0 }, { name: "linked", value: null, type: 3 }] };
    var card = { id: "c2", type: 3, name: "Card", card: { number: "4111" } };
    var gone = { id: "c3", type: 1, name: "Trash", deletedDate: "2026-01-01", login: { username: "x", password: "y" } };
    self.bitwardenMain = { ossMain: {
      accountService: { activeAccount$: of({ id: "u1", email: "ana@example.com" }) },
      authService: { authStatusFor$: function () { return of(self.status); } },
      cipherService: { cipherViews$: function () { return of([login, card, gone]); } },
      folderService: { folderViews$: function () { return of([{ id: "f1", name: "Agents" }]); } },
      totpService: { getCode$: function () { return of({ code: "123456" }); } },
      lockService: {}, notificationBackground: {}, autofillSettingsService: {}, userNotificationSettingsService: {},
    } };
    self.status = 2;
    """

private func sent(_ js: JSContext) -> String { js.evaluateScript("JSON.stringify(sent)")?.toString() ?? "" }

@Test func theWorkerHandsOverSecretsOnlyWhenAskedAndFailsClosed() {
    // The list carries no secret.
    let list = worker(main: fullMain)
    list.evaluateScript("ask('list')")
    let listed = sent(list)
    #expect(listed.contains("ana@example.com") && listed.contains("https://example.com/login") && listed.contains("\"hasTotp\":true"))
    // No password, no seed, no hidden field (name or value), no card, nothing deleted.
    for secret in ["hunter2", "JBSWY3DPEHPK3PXP", "1234", "\"pin\"", "4111", "Trash", "linked"] {
        #expect(!listed.contains(secret), "list leaked \(secret)")
    }
    #expect(listed.contains("\"team\"") && listed.contains("blue"))

    // A secret comes only when asked for that login.
    let asked = worker(main: fullMain)
    asked.evaluateScript("ask('password', { id: 'c1' }); ask('totp', { id: 'c1' }); ask('password', { id: 'c3' })")
    let secrets = sent(asked)
    #expect(secrets.contains("\"value\":\"hunter2\""))
    #expect(secrets.contains("\"value\":\"123456\""))
    // A deleted login is not there to read.
    #expect(secrets.contains("isn't in Bitwarden any more"))

    // A locked vault answers locked.
    let locked = worker(main: fullMain + "self.status = 1;")
    locked.evaluateScript("ask('status'); ask('password', { id: 'c1' }); ask('list')")
    let refused = sent(locked)
    #expect(refused.contains("\"status\":1"))
    #expect(!refused.contains("hunter2") && !refused.contains("ana@example.com\",\"hasTotp"))
    #expect(refused.components(separatedBy: "\"error\":\"locked\"").count == 3)

    // A Bitwarden without the services is unavailable (a later one that renamed one service).
    let renamed = worker(main: fullMain + "delete self.bitwardenMain.ossMain.cipherService;")
    renamed.evaluateScript("ask('status'); ask('list'); ask('password', { id: 'c1' })")
    let missing = sent(renamed)
    #expect(missing.contains("\"missing\":[\"cipherService\"]"))
    #expect(missing.components(separatedBy: "unavailable").count == 3)
    #expect(!missing.contains("hunter2"))
    // No MainBackground at all.
    let bare = worker(main: "")
    bare.evaluateScript("ask('status')")
    #expect(sent(bare).contains("unavailable"))
}

// Bitwarden passkeys (Fork/Passkeys/BitwardenExtensionPasskeys.swift): Bitwarden's own
// "Ask to save and use passkeys" is read and set, and a Bitwarden without it keeps the rest.
@Test func bitwardensPasskeySettingIsReadAndSetAndOptional() {
    let js = worker(main: fullMain + """
        var passkeysOn = true;
        self.bitwardenMain.ossMain.vaultSettingsService = {
          get enablePasskeys$() { return of(passkeysOn); },
          setEnablePasskeys: function (v) { passkeysOn = v; return Promise.resolve(); } };
        """)
    js.evaluateScript("ask('status')")
    #expect(sent(js).contains("\"passkeys\":true"))
    js.evaluateScript("ask('setPasskeys', { on: '0' })")
    #expect(js.evaluateScript("passkeysOn")?.toBool() == false)
    js.evaluateScript("ask('passkeys')")
    #expect(sent(js).components(separatedBy: "\"value\":false").count == 3)

    let without = worker(main: fullMain)
    without.evaluateScript("ask('status'); ask('setPasskeys', { on: '1' })")
    let told = sent(without)
    #expect(told.contains("\"status\":2") && told.contains("\"passkeysMissing\":\"vaultSettingsService\""))
    #expect(told.contains("lacks vaultSettingsService"))
}

@Test func theWorkerRunsOnlyItsOwnOpsAndStaysOutOfPagesAndOtherExtensions() {
    let js = worker(main: fullMain)
    js.evaluateScript("ask('eval', { code: '1' }); ask('constructor'); ask('__proto__'); channels[0].onmessage({ data: null })")
    #expect(sent(js) == "[]")

    let page = JSContext()!
    page.evaluateScript("var document = {}; var made = 0; function BroadcastChannel() { made++; }")
    page.evaluateScript(BitwardenExtensionVault.workerScript)
    #expect(page.evaluateScript("made")?.toInt32() == 0)
    #expect(BitwardenExtensionVault.workerScript(for: URL(fileURLWithPath: "/x/Extensions/aeblfdkhhhdcdjpifhhbdiojplfjncoa")) == "")
    #expect(!BitwardenExtensionVault.workerScript(for: URL(fileURLWithPath: "/x/Extensions/.staging-nngceckbapebfimnlniiiahkandclblb")).isEmpty)
}

@Test func statusListAndErrorAnswersReadFailClosed() throws {
    #expect(BitwardenExtensionVault.parse(status: ["version": "2026.11.0", "missing": [String](), "status": 2, "email": "a@b.c"]).0 == .unlocked(email: "a@b.c"))
    #expect(BitwardenExtensionVault.parse(status: ["missing": [String](), "status": 1, "email": "a@b.c"]).0 == .locked(email: "a@b.c"))
    #expect(BitwardenExtensionVault.parse(status: ["missing": [String](), "status": 0]).0 == .signedOut)
    for bad: Any? in [nil, "unlocked", ["status": "2"], ["status": 7], ["status": 2, "missing": ["lockService"]]] {
        if case .unavailable = BitwardenExtensionVault.parse(status: bad).0 {} else { Issue.record("\(String(describing: bad)) read as open") }
    }

    let answer: [String: Any] = [
        "items": [
            ["id": "c1", "name": "Example", "folderId": "f1", "username": "ana", "hasTotp": true,
             "uris": [["uri": "https://example.com", "match": NSNull()], ["uri": "", "match": 0], ["uri": "https://ex.org", "match": 3]],
             "fields": [["name": "team", "hidden": false, "value": "blue"], ["name": "", "value": "x"]]],
            ["name": "no id"],
        ],
        "folders": [["id": "f1", "name": "Agents"], ["name": "no id"]],
    ]
    let (items, folders) = try #require(BitwardenExtensionVault.parse(list: answer))
    #expect(items.count == 1 && folders == [Bitwarden.Folder(id: "f1", name: "Agents")])
    let item = items[0]
    #expect(item.type == 1 && item.username == "ana" && item.hasTOTP && item.folderId == "f1")
    #expect(item.uris == [Bitwarden.URI(uri: "https://example.com", match: nil), Bitwarden.URI(uri: "https://ex.org", match: 3)])
    #expect(item.fields == [Bitwarden.Field(name: "team", value: "blue", hidden: false)])
    #expect(BitwardenExtensionVault.parse(list: nil) == nil)
    #expect(BitwardenExtensionVault.parse(list: ["items": "nope"]) == nil)

    #expect(try BitwardenExtensionVault.value(of: ["value": "x"]) as? String == "x")
    #expect(throws: (any Error).self) { try BitwardenExtensionVault.value(of: ["error": "locked"]) }
    do {
        _ = try BitwardenExtensionVault.value(of: ["error": "unavailable: this Bitwarden lacks what Copper calls"])
        Issue.record("no failure")
    } catch {
        #expect(error.localizedDescription.contains("unavailable to Copper") && error.localizedDescription.contains("lacks what Copper calls"))
    }
}

// Fork (new-password-must-save): a change adds the page's address beside the
// form's (once per origin), and the history op answers what the login's
// password history holds, so Copper can check the replaced one was kept.
@Test func aChangeAddsTheOtherAddressOnceAndTheHistoryIsReadBack() {
    let js = worker(main: fullMain + """
        function URL(s) { var m = /^[a-z]+:\\/\\/[^\\/]+/.exec(s); if (!m) throw new Error("bad"); this.origin = m[0]; }
        login.passwordHistory = [{ password: "older", lastUsedDate: "2026-12-01" }];
        self.bitwardenMain.ossMain.cipherService.updateWithServer = function (c) { self.saved = c; return Promise.resolve(c); };
        """)
    js.evaluateScript("ask('update', { id: 'c1', password: 'fresh', also: 'https://example.com\\nhttps://app.example.com' }); ask('history', { id: 'c1' })")
    #expect(js.evaluateScript("saved.login.password")?.toString() == "fresh")
    #expect(js.evaluateScript("saved.login.uris.map(function (u) { return u.uri; }).join(' ')")?.toString()
        == "https://example.com/login  https://app.example.com")
    #expect(sent(js).contains("\"value\":[\"older\"]"))
}
