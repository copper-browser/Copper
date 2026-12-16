import SwiftUI
import WebKit

// Fork (bundled-bitwarden): Bitwarden's own browser extension, shipped inside
// Copper, as the Bitwarden behind Copper's picker, save offer and Settings.
//
// One sign-in, in the extension's popup, serves both: the extension keeps its
// vault unlocked in its worker, and Copper asks that worker for what it
// needs. The worker is Bitwarden's MV3 background, whose MainBackground sits
// on the global (`self.bitwardenMain.ossMain`) with its services as plain
// properties. Copper can evaluate JavaScript only in the page WebKit hosts
// the worker from (ExtensionWorker), not in the worker itself, so the worker
// carries a few lines of Copper's (`workerScript`, written in beside the shim
// when the extension is prepared) that answer on a BroadcastChannel — which
// only pages and workers of Bitwarden's own origin can reach.
//
// The calls are Bitwarden's internals, checked against `testedVersion`.
// The script asks for every service it uses before it uses any; one that is
// missing (a later Bitwarden that renamed it) answers "unavailable", and
// Copper shows that and nothing else — no rows, no saves, nothing guessed.
// Secrets stay in the extension: the list carries names, usernames, sites
// and which logins have a code; a password or a code is asked for only
// when a person picks that account. A hidden custom field's value never
// leaves the extension, so it isn't offered from there.

@MainActor
final class BitwardenExtensionVault: ObservableObject {
    static let shared = BitwardenExtensionVault()

    /// Bitwarden Password Manager's Chrome Web Store id.
    nonisolated static let id = "nngceckbapebfimnlniiiahkandclblb"
    /// The version whose internals the bridge was checked against, and the
    /// one in the app (build.sh pins its hash).
    nonisolated static let testedVersion = "2026.11.0"
    nonisolated static let source = "https://github.com/bitwarden/clients"
    private static let onKey = "bitwardenExtension.on"
    private static let quietKey = "bitwardenExtension.quieted"

    enum State: Equatable {
        case off
        /// The extension isn't there to ask, or doesn't answer the way this
        /// Copper knows: shown, never worked around.
        case unavailable(String)
        case signedOut
        case locked(email: String)
        case unlocked(email: String)
    }

    @Published private(set) var state: State = .off
    /// The extension's version, once it has answered.
    @Published private(set) var version: String?
    @Published private(set) var busy = false
    /// Bitwarden's own inline menu (0 off) and save prompts, as it last said.
    private(set) var quiet: [String: Any] = [:]

    /// The switch in Settings › Passwords › Bitwarden (off for a new install).
    /// On, the extension is Copper's Bitwarden; off, the `bw` CLI is again.
    var isOn: Bool { Store.settings.bool(forKey: Self.onKey) }

    private var timer: Timer?
    private var listedAt = Date.distantPast
    private var wokeAt = Date.distantPast
    private var listedStamp: String?
    private var refreshing = false

    private init() {}

    /// At launch: the bridge picks up where the switch was left.
    func start() {
        guard isOn else { return }
        startTimer()
        Task { await refresh(wake: true) }
    }

    // MARK: - the switch

    /// On: Bitwarden installed — from the Chrome Web Store the first time
    /// (a copy in the app, in a build that bundles one) — and enabled, saves
    /// sent to Bitwarden. Off: disabled, its data kept, the CLI in charge.
    /// Nil, or why it couldn't.
    func setOn(_ on: Bool) async -> String? {
        guard #available(macOS 15.4, *) else { return "Extensions need macOS 15.4" }
        let extensions = Extensions.shared
        problem = nil
        if on {
            guard !busy else { return nil }
            if let why = await install() { problem = why; return why }
            Store.settings.set(true, forKey: Self.onKey)
            // Copper's saves go to Bitwarden while it is open (the keychain otherwise).
            if Windows.main.prefs.passwordsBackend == .keychain { Windows.main.prefs.passwordsBackend = .bitwarden }
            state = .unavailable("Starting Bitwarden…")
            Bitwarden.shared.adoptExtension(state: .unauthenticated, items: nil, folders: nil)
            startTimer()
            await refresh(wake: true)
        } else {
            Store.settings.set(false, forKey: Self.onKey)
            stopTimer()
            state = .off
            // Fork (bitwarden-passkeys): still running while it answers passkeys.
            if extensions.installed.contains(where: { $0.id == Self.id }), !BitwardenExtensionPasskeys.shared.isOn { extensions.setEnabled(Self.id, false) }
            Bitwarden.shared.dropExtension()
        }
        return nil
    }

    /// Installed — from the Chrome Web Store the first time (a copy in the
    /// app, in a build that bundles one) — and enabled, nothing else changed:
    /// the extension switch above, and Bitwarden passkeys (Fork/Passkeys/
    /// BitwardenExtensionPasskeys.swift), which leaves Copper's Bitwarden as
    /// it is. Nil, or why it couldn't (each switch shows its own).
    func install() async -> String? {
        guard #available(macOS 15.4, *) else { return "Extensions need macOS 15.4" }
        guard !busy else { return "Bitwarden is already being installed — try again in a moment" }
        let extensions = Extensions.shared
        busy = true
        defer { busy = false; progress = nil }
        if extensions.installed.contains(where: { $0.id == Self.id }) {
            extensions.setEnabled(Self.id, true)
            return nil
        }
        let crx: Data
        if let bundled = Self.bundledCRX() {
            crx = bundled
        } else {
            progress = 0
            do { crx = try await download() } catch { return Self.downloadProblem(error) }
        }
        guard await extensions.installAgreed(id: Self.id, crx: crx) else {
            return "Bitwarden couldn't be installed — its signature or files didn't hold up"
        }
        return nil
    }

    /// Why the switch couldn't go on, for Settings and `copper bitwarden extension`.
    @Published private(set) var problem: String?
    /// 0…1 while the CRX downloads.
    @Published private(set) var progress: Double?

    /// The CRX from the Web Store, as any store install fetches it
    /// (Crx.verifiedZip checks it at install), with its progress shown.
    private func download() async throws -> Data {
        var request = URLRequest(url: Crx.downloadURL(for: Self.id))
        request.timeoutInterval = 60
        let watch = Watch()
        let ticker = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if let done = watch.task?.progress.fractionCompleted { self?.progress = done } }
        }
        defer { ticker.invalidate() }
        let (file, response) = try await URLSession.shared.download(for: request, delegate: watch)
        defer { try? FileManager.default.removeItem(at: file) }
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) { throw Crx.Refused.download(http.statusCode) }
        let data = try Data(contentsOf: file)
        guard !data.isEmpty else { throw Crx.Refused.empty }
        return data
    }

    /// Hands over the download's task, for its progress.
    private final class Watch: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        var task: URLSessionTask?
        func urlSession(_ session: URLSession, didCreateTask task: URLSessionTask) { self.task = task }
    }

    nonisolated static func downloadProblem(_ error: Error) -> String {
        if error is URLError { return "Couldn't reach the Chrome Web Store to download Bitwarden — check the connection and try again" }
        return "Couldn't download Bitwarden: \(error.localizedDescription)"
    }

    /// The CRX in the app, only in a build made with COPPER_BUNDLE_BITWARDEN=1
    /// (build.sh; off by default — see docs/passwords.md › Licence).
    nonisolated static func bundledCRX() -> Data? {
        guard let url = Bundle.main.url(forResource: "bitwarden-\(testedVersion)", withExtension: "crx", subdirectory: "bitwarden") else { return nil }
        return try? Data(contentsOf: url)
    }

    /// The extension in Settings › Extensions' list, if it is installed.
    var item: Installed? {
        guard #available(macOS 15.4, *) else { return nil }
        return Extensions.shared.installed.first { $0.id == Self.id }
    }

    /// `copper bitwarden extension` / `bench bw extension`: where it stands.
    /// No secret: a flag, a state, an email, versions.
    func report() -> [String: Any] {
        let (key, email): (String, String?) = switch state {
        case .off: ("off", nil)
        case .unavailable: ("unavailable", nil)
        case .signedOut: ("signedOut", nil)
        case .locked(let who): ("locked", who)
        case .unlocked(let who): ("unlocked", who)
        }
        var out: [String: Any] = [
            "on": isOn, "state": key, "email": email ?? NSNull(), "version": version ?? NSNull(),
            "testedVersion": Self.testedVersion, "bundled": Self.bundledCRX() != nil, "busy": busy,
            "installed": item != nil, "enabled": item?.enabled ?? false,
            "logins": { if case .unlocked = state { return Bitwarden.shared.cachedItems.count } else { return 0 } }(),
        ]
        if case .unavailable(let why) = state { out["why"] = why }
        if !quiet.isEmpty { out["bitwardenOwn"] = quiet }
        if let progress { out["progress"] = progress }
        if let problem { out["error"] = problem }
        return out
    }

    // MARK: - what the extension says

    /// Asks the extension where it stands and, unlocked, for its logins.
    /// `wake`: start the worker when WebKit has let it go (a timer doesn't).
    func refresh(wake: Bool = false) async {
        guard isOn, !refreshing || wake else { return }
        refreshing = true
        defer { refreshing = false }
        let answer: Any?
        do {
            answer = try await ask("status", wake: wake)
        } catch Unanswered.asleep {
            return // a worker WebKit let go: what it said last still stands
        } catch {
            publish(.unavailable(Self.line(error)), items: nil, folders: nil)
            return
        }
        let (fresh, seen) = Self.parse(status: answer)
        version = seen
        quiet = (answer as? [String: Any])?["quiet"] as? [String: Any] ?? [:]
        // Fork (bitwarden-passkeys): Bitwarden's passkey setting kept where the switch says.
        BitwardenExtensionPasskeys.shared.heard(answer)
        // Once: Bitwarden's own inline menu and save bar off, before it can show either.
        if case .unavailable = fresh {} else if !Store.settings.bool(forKey: Self.quietKey), (try? await ask("quiet", wake: false)) != nil {
            Store.settings.set(true, forKey: Self.quietKey)
        }
        guard case .unlocked = fresh else { return publish(fresh, items: nil, folders: nil) }
        // The list again only when the vault just opened or changed, or every five minutes.
        let stamp = (answer as? [String: Any])?["stamp"] as? String
        if case .unlocked = state, stamp != nil, stamp == listedStamp, Date().timeIntervalSince(listedAt) < 300 { return }
        do {
            guard let (items, folders) = Self.parse(list: try await ask("list", wake: wake)) else {
                return publish(.unavailable("Bitwarden answered in a shape this Copper doesn't know"), items: nil, folders: nil)
            }
            listedAt = Date()
            listedStamp = stamp
            publish(fresh, items: items, folders: folders)
        } catch {
            publish(.unavailable(Self.line(error)), items: nil, folders: nil)
        }
    }

    private func publish(_ fresh: State, items: [Bitwarden.Item]?, folders: [Bitwarden.Folder]?) {
        if case .unlocked = fresh {} else { listedAt = .distantPast }
        state = fresh
        let mirrored: Bitwarden.State
        switch fresh {
        case .unlocked(let email): mirrored = .unlocked(email: email, lastSync: nil)
        case .locked(let email): mirrored = .locked(email: email)
        case .off, .unavailable, .signedOut: mirrored = .unauthenticated
        }
        Bitwarden.shared.adoptExtension(state: mirrored, items: items, folders: folders)
    }

    // MARK: - asked when a person picks or saves

    func password(for itemID: String) async throws -> String { try await string("password", ["id": itemID]) }
    func totp(for itemID: String) async throws -> String { try await string("totp", ["id": itemID]) }

    /// `also`: more addresses for the login (Fork: new-password-must-save).
    func create(host: String, user: String, password: String, origin: String?, also: [String] = []) async throws -> String {
        let id = try await string("create", ["uri": origin ?? "https://\(host)", "username": user, "password": password, "name": host,
                                             "also": also.joined(separator: "\n")])
        listedAt = .distantPast
        await refresh(wake: true)
        return id
    }

    func update(id: String, password: String, also: [String] = []) async throws {
        _ = try await string("update", ["id": id, "password": password, "also": also.joined(separator: "\n")])
        listedAt = .distantPast
        await refresh(wake: true)
    }

    /// Fork (new-password-must-save): the passwords in the login's history,
    /// newest first — to check a change kept the one it replaced.
    func history(for itemID: String) async throws -> [String] {
        guard let list = try await ask("history", args: ["id": itemID], wake: true) as? [String] else {
            throw Bitwarden.Failure(message: "Bitwarden's extension answered in a shape this Copper doesn't know")
        }
        return list
    }

    func lock() async {
        _ = try? await ask("lock", wake: true)
        await refresh(wake: true)
    }

    // MARK: - Bitwarden passkeys (Fork/Passkeys/BitwardenExtensionPasskeys.swift)

    /// Where the extension stands, from one profile's copy of it, whether or
    /// not it is Copper's Bitwarden: the status answer, `passkeys` included.
    @available(macOS 15.4, *)
    func status(in context: WKWebExtensionContext, wake: Bool) async throws -> Any? {
        try await ask("status", wake: wake, in: context)
    }

    /// Bitwarden's own "Ask to save and use passkeys", set; what it says now.
    @available(macOS 15.4, *)
    func setPasskeys(_ on: Bool, in context: WKWebExtensionContext) async throws -> Bool {
        guard let now = try await ask("setPasskeys", args: ["on": on ? "1" : "0"], wake: true, in: context) as? Bool else {
            throw Bitwarden.Failure(message: "Bitwarden's extension answered in a shape this Copper doesn't know")
        }
        return now
    }

    private func string(_ op: String, _ args: [String: String]) async throws -> String {
        guard let value = try await ask(op, args: args, wake: true) as? String else {
            throw Bitwarden.Failure(message: "Bitwarden's extension answered in a shape this Copper doesn't know")
        }
        return value
    }

    // MARK: - the channel

    enum Unanswered: LocalizedError {
        case notLoaded, noBackground, asleep, hung, refused(String)
        var errorDescription: String? {
            switch self {
            case .notLoaded: return "The Bitwarden extension isn't running"
            case .noBackground: return "This WebKit doesn't let Copper reach extensions' workers"
            case .asleep: return "Bitwarden's extension didn't answer"
            case .hung: return "Bitwarden's extension isn't answering"
            case .refused(let why): return why
            }
        }
    }

    /// What the host page runs: one question on the channel, one answer.
    private static let askScript = """
    const channel = new BroadcastChannel("copper-bitwarden-vault");
    const ask = crypto.randomUUID();
    return await new Promise((done) => {
      const late = setTimeout(() => { channel.close(); done({ timeout: true }); }, wait);
      channel.onmessage = (e) => { if (e.data && e.data.re === ask) { clearTimeout(late); channel.close(); done(e.data); } };
      channel.postMessage({ ask, op, args });
    });
    """

    /// One question. The worker is pinged first (two seconds, then started
    /// again when `wake` and asked once more); the question itself is sent
    /// once and given time — a save waits on Bitwarden's server, and sending
    /// it twice could save twice.
    private func ask(_ op: String, args: [String: String] = [:], wake: Bool, in given: AnyObject? = nil) async throws -> Any? {
        guard #available(macOS 15.4, *) else { throw Unanswered.noBackground }
        guard let context = (given as? WKWebExtensionContext) ?? Extensions.shared.context(Self.id) else { throw Unanswered.notLoaded }
        var ping = await post("status", [:], to: context, wait: 2000)
        if case .answer = ping {} else {
            guard wake else { throw ping == .hung ? Unanswered.hung : Unanswered.asleep }
            // A worker WebKit let go (or a page that stopped answering after
            // Bitwarden reloaded itself, as it does on lock): started again.
            // WebKit doesn't always call back: eight seconds, as the shim's wake.
            final class Once { var done = false }
            let once = Once()
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                let end: @MainActor () -> Void = { if !once.done { once.done = true; done.resume() } }
                context.loadBackgroundContent { _ in MainActor.assumeIsolated { end() } }
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { MainActor.assumeIsolated { end() } }
            }
            ping = await post("status", [:], to: context, wait: 8000)
        }
        guard case .answer(let status) = ping else { throw ping == .hung ? Unanswered.hung : Unanswered.asleep }
        if op == "status" { return try Self.value(of: status) }
        let writes = ["create", "update", "lock"].contains(op)
        guard case .answer(let reply) = await post(op, args, to: context, wait: writes ? 60_000 : 15_000) else { throw Unanswered.asleep }
        return try Self.value(of: reply)
    }

    private enum Reply: Equatable {
        case answer([String: Any])
        /// The page ran the question; no worker answered in time.
        case late
        /// The page itself never came back.
        case hung

        static func == (a: Reply, b: Reply) -> Bool {
            switch (a, b) {
            case (.late, .late), (.hung, .hung): return true
            default: return false
            }
        }
    }

    /// One question from the worker's host page. `callAsyncJavaScript` waits
    /// for ever on a page that has stopped, so it is given up on too.
    @available(macOS 15.4, *)
    private func post(_ op: String, _ args: [String: String], to context: WKWebExtensionContext, wait: Int) async -> Reply {
        guard let web = ExtensionWorker.view(of: context) else { return .late }
        final class Once { var done = false }
        let once = Once()
        return await withCheckedContinuation { (finish: CheckedContinuation<Reply, Never>) in
            let end: @MainActor (Reply) -> Void = { reply in
                guard !once.done else { return }
                once.done = true
                finish.resume(returning: reply)
            }
            Task { @MainActor in
                let result = try? await web.callAsyncJavaScript(Self.askScript, arguments: ["op": op, "args": args, "wait": wait], contentWorld: .page)
                if let reply = result as? [String: Any], reply["timeout"] == nil { end(.answer(reply)) } else { end(.late) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(wait + 3000)) {
                MainActor.assumeIsolated { end(.hung) }
            }
        }
    }

    // MARK: - reading the answers (pure, for the tests)

    /// The answer's value, or its error as a failure.
    nonisolated static func value(of reply: [String: Any]) throws -> Any? {
        if let error = reply["error"] as? String {
            if error == "locked" { throw Bitwarden.Failure(message: "Bitwarden is locked") }
            throw Unanswered.refused(error.hasPrefix("unavailable") ? "Bitwarden's extension is unavailable to Copper — \(error.dropFirst(13).trimmingCharacters(in: CharacterSet(charactersIn: ": ")))" : error)
        }
        return reply["value"]
    }

    /// Where the extension stands, and its version. Anything short of the
    /// whole answer is "unavailable": nothing is assumed open.
    nonisolated static func parse(status value: Any?) -> (State, String?) {
        guard let object = value as? [String: Any] else { return (.unavailable("Bitwarden's extension didn't say where it stands"), nil) }
        let version = object["version"] as? String
        if let missing = object["missing"] as? [String], !missing.isEmpty {
            return (.unavailable("Bitwarden \(version ?? "?") lacks what Copper calls (\(missing.joined(separator: ", ")))"), version)
        }
        guard let status = (object["status"] as? NSNumber)?.intValue else { return (.unavailable("Bitwarden's extension didn't say where it stands"), version) }
        let email = object["email"] as? String ?? ""
        switch status {
        case 0: return (.signedOut, version)
        case 1: return (.locked(email: email), version)
        case 2: return (.unlocked(email: email), version)
        default: return (.unavailable("Bitwarden's extension said something new (\(status))"), version)
        }
    }

    /// The logins and folders, as Copper's Bitwarden cache keeps them. Nil
    /// when the answer isn't that shape at all; a row without an id is left out.
    nonisolated static func parse(list value: Any?) -> ([Bitwarden.Item], [Bitwarden.Folder])? {
        guard let object = value as? [String: Any], let rows = object["items"] as? [[String: Any]] else { return nil }
        let items = rows.compactMap { row -> Bitwarden.Item? in
            guard let id = row["id"] as? String, !id.isEmpty else { return nil }
            let uris = (row["uris"] as? [[String: Any]] ?? []).compactMap { raw -> Bitwarden.URI? in
                guard let uri = raw["uri"] as? String, !uri.isEmpty else { return nil }
                return Bitwarden.URI(uri: uri, match: (raw["match"] as? NSNumber)?.intValue)
            }
            let fields = (row["fields"] as? [[String: Any]] ?? []).compactMap { raw -> Bitwarden.Field? in
                guard let name = raw["name"] as? String, !name.isEmpty else { return nil }
                let hidden = raw["hidden"] as? Bool ?? true
                return Bitwarden.Field(name: name, value: hidden ? "" : raw["value"] as? String ?? "", hidden: hidden)
            }
            return Bitwarden.Item(id: id, type: 1, name: row["name"] as? String ?? "", folderId: row["folderId"] as? String,
                                  username: row["username"] as? String ?? "", uris: uris,
                                  hasTOTP: row["hasTotp"] as? Bool ?? false, hasNotes: false, fields: fields)
        }
        let folders = (object["folders"] as? [[String: Any]] ?? []).compactMap { raw -> Bitwarden.Folder? in
            guard let id = raw["id"] as? String, !id.isEmpty else { return nil }
            return Bitwarden.Folder(id: id, name: raw["name"] as? String ?? "")
        }
        return (items, folders)
    }

    private static func line(_ error: Error) -> String { String(error.localizedDescription.prefix(200)) }

    // MARK: - timers

    /// Every five seconds, without waking a worker: an unlock or a lock in
    /// the popup shows in Copper within that.
    private func startTimer() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                // Waking is for a bridge that hasn't heard from Bitwarden yet.
                var wake = false
                if case .unavailable = self.state, Date().timeIntervalSince(self.wokeAt) > 60 { wake = true; self.wokeAt = Date() }
                Task { await self.refresh(wake: wake) }
            }
        }
        timer?.tolerance = 1
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    // MARK: - the worker's half

    /// Written into the extension's worker beside the shim (ExtensionShims
    /// .prepare), for Bitwarden's id only. It answers questions on the
    /// channel with Bitwarden's own services; it never runs anything it is
    /// sent, only the ops below.
    nonisolated static func workerScript(for folder: URL) -> String {
        folder.lastPathComponent.hasSuffix(id) ? workerScript : ""
    }

    nonisolated static let workerScript = #"""
    /* Copper: Bitwarden vault bridge (Fork/Credentials/BitwardenExtensionVault.swift) */
    (() => {
      // Only in Bitwarden's worker, where its MainBackground lives.
      if (typeof document !== "undefined" || typeof BroadcastChannel !== "function") return;
      const channel = new BroadcastChannel("copper-bitwarden-vault");
      const main = () => self.bitwardenMain && self.bitwardenMain.ossMain;
      const needs = ["accountService", "authService", "cipherService", "folderService", "totpService", "lockService",
        "notificationBackground", "autofillSettingsService", "userNotificationSettingsService"];
      // Bitwarden passkeys only: a Bitwarden without it leaves the rest of the bridge working.
      const passkeySettings = (m) => {
        if (!m.vaultSettingsService) throw new Error("Bitwarden " + chrome.runtime.getManifest().version + " lacks vaultSettingsService");
        return m.vaultSettingsService;
      };
      // The first value an observable has (`some`: the first that isn't null).
      const first = (o, some) => new Promise((resolve, reject) => {
        let done = false, sub = null;
        const late = setTimeout(() => { if (!done) { done = true; if (sub) sub.unsubscribe(); reject(new Error("no value")); } }, 20000);
        sub = o.subscribe({
          next: (v) => { if (done || (some && v == null)) return; done = true; clearTimeout(late); resolve(v); if (sub) sub.unsubscribe(); },
          error: (e) => { if (done) return; done = true; clearTimeout(late); reject(e); },
        });
        if (done && sub) sub.unsubscribe();
      });
      const account = async (m) => { const a = await first(m.accountService.activeAccount$); return a && a.id ? a : null; };
      const unlocked = async (m) => {
        const a = await account(m);
        if (!a || (await first(m.authService.authStatusFor$(a.id))) !== 2) throw new Error("locked");
        return a.id;
      };
      // The vault as Bitwarden's own lists see it: derived from what is stored, so a login
      // just saved is there (getAllDecrypted's cache can miss one saved a moment ago).
      const views = async (m, user) => (await first(m.cipherService.cipherViews$(user), true)) || [];
      const login = async (m, user, id) => {
        const c = (await views(m, user)).find((x) => x.id === id && x.type === 1 && !x.deletedDate && x.login);
        if (!c) throw new Error("That login isn't in Bitwarden any more");
        return c;
      };
      // Copper: more addresses for a login (the page's beside its sign-in frame's), as Bitwarden's own entries.
      const also = (view, more) => {
        const uris = (view.login && view.login.uris) || [];
        const at = (s) => { try { return new URL(s).origin; } catch (e) { return s; } };
        for (const uri of String(more || "").split("\n")) {
          if (!uri || !uris.length || uris.some((u) => u && at(u.uri) === at(uri))) continue;
          try { const u = new uris[0].constructor(); u.uri = uri; uris.push(u); } catch (e) {}
        }
      };
      const ops = {
        async status(m) {
          const missing = needs.filter((k) => !m[k]);
          const version = chrome.runtime.getManifest().version;
          if (missing.length) return { version, missing };
          const a = await account(m);
          const status = a ? await first(m.authService.authStatusFor$(a.id)) : 0;
          // Whether Bitwarden's own menu and save bar are still off (null: can't tell).
          const read = (o) => first(o).catch(() => null);
          const quiet = { inlineMenu: await read(m.autofillSettingsService.inlineMenuVisibility$),
            addPrompt: await read(m.userNotificationSettingsService.enableAddedLoginPrompt$),
            changePrompt: await read(m.userNotificationSettingsService.enableChangedPasswordPrompt$) };
          // Whether Bitwarden takes passkey requests (its "Ask to save and use passkeys"; null: can't tell).
          const passkeys = m.vaultSettingsService ? await read(m.vaultSettingsService.enablePasskeys$) : null;
          const passkeysMissing = m.vaultSettingsService ? undefined : "vaultSettingsService";
          // A cheap mark of the vault's contents (count and newest revision, nothing decrypted),
          // so Copper lists again only after something changed.
          let stamp = null;
          if (status === 2) {
            try { const v = Object.values((await first(m.cipherService.ciphers$(a.id))) || {});
              stamp = v.length + ":" + v.reduce((x, c) => (c && c.revisionDate > x ? c.revisionDate : x), ""); } catch (e) {}
          }
          return { version, missing, status, email: a ? a.email || "" : "", quiet, stamp, passkeys, passkeysMissing };
        },
        async list(m) {
          const user = await unlocked(m);
          const all = await views(m, user);
          const folders = await first(m.folderService.folderViews$(user));
          return {
            // No secrets here: no password, no seed, no hidden field's value.
            items: all.filter((c) => c.type === 1 && !c.deletedDate && c.login).map((c) => ({
              id: c.id, name: c.name || "", folderId: c.folderId || null, username: c.login.username || "", hasTotp: !!c.login.totp,
              uris: (c.login.uris || []).filter((u) => u && u.uri).map((u) => ({ uri: u.uri, match: u.match == null ? null : u.match })),
              // Text and checkbox fields; a hidden one's value stays here.
              fields: (c.fields || []).filter((f) => f && f.name && (f.type === 0 || f.type === 2))
                .map((f) => ({ name: f.name, hidden: false, value: String(f.value == null ? "" : f.value) })),
            })),
            folders: (folders || []).filter((f) => f && f.id).map((f) => ({ id: f.id, name: f.name || "" })),
          };
        },
        async password(m, a) { return (await login(m, await unlocked(m), a.id)).login.password || ""; },
        async history(m, a) { return ((await login(m, await unlocked(m), a.id)).passwordHistory || []).map((h) => (h && h.password) || ""); },
        async totp(m, a) {
          const c = await login(m, await unlocked(m), a.id);
          if (!c.login.totp) throw new Error("That login has no two-step code");
          return (await first(m.totpService.getCode$(c.login.totp))).code;
        },
        async create(m, a) {
          const user = await unlocked(m);
          const view = m.notificationBackground.convertAddLoginQueueMessageToCipherView({ data: { uri: a.uri, username: a.username, password: a.password }, domain: a.name }, undefined);
          if (a.name) view.name = a.name;
          also(view, a.also);
          const made = await m.cipherService.createWithServer(view, user);
          if (!made || !made.id) throw new Error("Bitwarden didn't say it saved the login");
          return made.id;
        },
        async update(m, a) {
          const user = await unlocked(m);
          const c = await login(m, user, a.id);
          if (c.edit === false) throw new Error("You may not edit that login");
          c.login.password = a.password;
          also(c, a.also);
          const saved = await m.cipherService.updateWithServer(c, user);
          return (saved && saved.id) || a.id;
        },
        async lock(m) { const a = await account(m); if (a) await m.lockService.lock(a.id, "manual"); return true; },
        // Copper: Settings › Passwords › Bitwarden › Bitwarden passkeys. A global setting of
        // Bitwarden's, so it holds signed out too; Bitwarden registers or drops its page hook on it.
        async passkeys(m) { return (await first(passkeySettings(m).enablePasskeys$)) === true; },
        async setPasskeys(m, a) {
          const settings = passkeySettings(m);
          await settings.setEnablePasskeys(a.on === "1");
          return (await first(settings.enablePasskeys$)) === true;
        },
        // Copper's picker and save offer stand in for these.
        async quiet(m) {
          await m.autofillSettingsService.setInlineMenuVisibility(0);
          await m.userNotificationSettingsService.setEnableAddedLoginPrompt(false);
          await m.userNotificationSettingsService.setEnableChangedPasswordPrompt(false);
          return true;
        },
      };
      channel.onmessage = (event) => {
        const ask = event.data;
        if (!ask || typeof ask.ask !== "string" || typeof ask.op !== "string" || !Object.prototype.hasOwnProperty.call(ops, ask.op)) return;
        const answer = (body) => channel.postMessage(Object.assign({ re: ask.ask }, body));
        const m = main();
        if (!m) return answer({ error: "unavailable: Bitwarden's background isn't there" });
        if (ask.op !== "status" && needs.some((k) => !m[k])) return answer({ error: "unavailable: this Bitwarden lacks what Copper calls" });
        Promise.resolve().then(() => ops[ask.op](m, ask.args || {}))
          .then((value) => answer({ value }), (e) => answer({ error: String((e && e.message) || e).slice(0, 200) }));
      };
    })();

    """#
}

/// Fork (bundled-bitwarden): the top of Settings › Passwords › Bitwarden —
/// the switch, and while it is on, where the extension stands. The CLI's
/// lines below it show only while the switch is off (BitwardenCard).
struct BitwardenExtensionLines: View {
    let browser: Browser
    @ObservedObject private var vault = BitwardenExtensionVault.shared
    @ObservedObject private var bitwarden = Bitwarden.shared
    @ObservedObject private var passkeys = BitwardenExtensionPasskeys.shared

    var body: some View {
        Line("Bitwarden extension", switchDetail) {
            HStack(spacing: 8) {
                if vault.busy { Ring(size: 10) }
                // Fork (bitwarden-passkeys): an install for Bitwarden passkeys isn't this switch going on.
                Switch(on: Binding(get: { vault.isOn || (vault.busy && !passkeys.busy) }, set: { on in Task { _ = await vault.setOn(on) } }))
                    .disabled(vault.busy)
            }
        }
        .settingsAnchor("bitwarden.extension")
        Rule()
        BitwardenPasskeysLine(browser: browser)
        if let problem = vault.problem {
            Rule()
            Line("Bitwarden couldn't be switched on", problem) { Pill("Try Again") { Task { _ = await vault.setOn(true) } } }
                .foregroundStyle(Palette.danger)
        }
        if vault.isOn {
            Rule()
            Line("Bitwarden", stateDetail) {
                HStack(spacing: 8) {
                    if case .unlocked = vault.state { Pill("Lock") { Task { await vault.lock() } } }
                    Pill("Open Bitwarden", filled: !isUnlocked) { open() }
                }
            }
            Rule()
            Line("Its source", "Bitwarden \(vault.version ?? BitwardenExtensionVault.testedVersion), from the Chrome Web Store · GPL-3.0 and the Bitwarden License · Bitwarden is a trademark of Bitwarden, Inc.") {
                Pill("Source Code") { browser.open(URL(string: BitwardenExtensionVault.source)!, foreground: true) }
            }
        }
    }

    private var isUnlocked: Bool { if case .unlocked = vault.state { return true } else { return false } }

    private var switchDetail: String {
        if !passkeys.busy, let progress = vault.progress { return "Downloading Bitwarden from the Chrome Web Store… \(Int(progress * 100))%" }
        if vault.busy, !passkeys.busy { return "Installing Bitwarden…" }
        return vault.isOn
            ? "Sign in once in its popup: Copper's own list fills and saves from the same vault"
            : "Bitwarden's own extension in Copper. On, one sign-in in its popup also fills and saves here — no CLI"
    }

    private var stateDetail: String {
        switch vault.state {
        case .off: return "Off"
        case .unavailable(let why): return why
        case .signedOut: return "Signed out — sign in in Bitwarden's popup"
        case .locked(let email): return "Locked · \(email) — unlock in Bitwarden's popup"
        case .unlocked(let email):
            let n = bitwarden.cachedItems.count
            return "Unlocked · \(email) · \(n) \(n == 1 ? "login" : "logins")"
        }
    }

    private func open() {
        guard #available(macOS 15.4, *) else { return }
        browser.tuning = false
        Extensions.shared.press(BitwardenExtensionVault.id)
    }
}
