import Combine
import Foundation

private extension KeyedDecodingContainer {
    func decodeLossyString(forKey key: Key) throws -> String? {
        if let value = try? decode(String.self, forKey: key) { return value }
        if let value = try? decode(Int.self, forKey: key) { return String(value) }
        if let value = try? decode(Double.self, forKey: key) { return String(value) }
        if let value = try? decode(Bool.self, forKey: key) { return value ? "true" : "false" }
        return nil
    }
}

/// A small, in-process boundary around the official Bitwarden CLI. The
/// unlocked cache contains the values needed for autofill, including cards,
/// identities, notes, and hidden fields; it is wiped when the vault locks.
@MainActor
final class Bitwarden: ObservableObject {
    static let shared = Bitwarden()

    enum State: Equatable {
        case missing
        case unauthenticated
        case locked(email: String?)
        case unlocked(email: String?, lastSync: Date?)
    }

    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    struct URI: Hashable {
        let uri: String
        let match: Int?
    }

    struct Field: Hashable {
        let name: String
        let value: String
        let hidden: Bool

        init(name: String, value: String, hidden: Bool = false) {
            self.name = name
            self.value = value
            self.hidden = hidden
        }
    }

    /// One of a login's `fido2Credentials` — a passkey kept in the vault —
    /// without its private key. The key is read from `bw get item` at the
    /// moment it signs (BitwardenPasskeys.swift) and never cached.
    struct Passkey: Hashable {
        /// The vault's own spelling (a GUID, or `b64.`-prefixed base64url),
        /// used to find the credential again in `bw get item`.
        let credentialId: String
        let rpId: String
        /// base64url, as Bitwarden stores it; nil when the site gave none.
        let userHandle: String?
        let userName: String
        let userDisplayName: String
        let rpName: String
        let counter: UInt32
        let discoverable: Bool
        let created: Date?
    }

    /// A deliberately stripped vault item. Secret values stay in `secrets`;
    /// card and identity values live in the unlocked autofill cache.
    struct Item: Hashable {
        let id: String
        let type: Int
        let name: String
        let folderId: String?
        let username: String
        let uris: [URI]
        let hasTOTP: Bool
        let hasNotes: Bool
        let fields: [Field]
        /// Passkeys on this login, metadata only.
        var passkeys: [Passkey] = []
        /// Bitwarden's master-password reprompt is on for this item.
        var reprompt = false

        init(id: String, type: Int = 1, name: String, folderId: String?, username: String,
             uris: [URI], hasTOTP: Bool, hasNotes: Bool = false, fields: [Field], passkeys: [Passkey] = []) {
            self.id = id
            self.type = type
            self.name = name
            self.folderId = folderId
            self.username = username
            self.uris = uris
            self.hasTOTP = hasTOTP
            self.hasNotes = hasNotes
            self.fields = fields
            self.passkeys = passkeys
        }
    }

    struct Folder: Hashable {
        let id: String
        let name: String
    }

    @Published private(set) var state: State
    private(set) var cachedItems: [Item] = []
    private(set) var cachedFolders: [Folder] = []
    private(set) var cachedIdentities: [AutofillIdentity] = []
    private(set) var cachedCards: [AutofillCard] = []

    private var sessionKey: String?
    /// Bumped by every sign-in, unlock, lock and sign-out Copper makes. A
    /// `bw status` that began before one answers for the vault as it was:
    /// launch's own status read, still running when an agent's
    /// `copper bitwarden login` unlocked, came back "locked" after the unlock
    /// and threw its new session away (c1.vault_unlock failed one run in two).
    private var changes = 0
    /// The state was set outright (`adoptExtension`): a `bw status` read never overrides it until `dropExtension`.
    private var adopted = false
    private struct Secret {
        var password: String?
        var totp: String?
        var notes: String?
        var hiddenFields: [String: String]
    }
    /// The secrets that came with the item list, kept only in memory and only
    /// while unlocked, so a pick fills at once instead of starting `bw` for
    /// three seconds. Same trust as the session key that decrypts them.
    private var secrets: [String: Secret] = [:]
    /// Bumped whenever the item cache changes, so an open account list can
    /// redraw itself when the vault arrives.
    @Published private(set) var cacheVersion = 0
    /// Whether an item-list refresh is running (the list may be empty meanwhile).
    var isLoadingCache: Bool { cacheRefreshInFlight }

    var counts: (logins: Int, identities: Int, cards: Int, notes: Int) {
        (
            cachedItems.count(where: { $0.type == 1 }),
            cachedIdentities.count,
            cachedCards.count,
            cachedItems.count(where: { $0.type == 2 && $0.hasNotes })
        )
    }

    /// A `bw login` holding the sign-in open for a code (BitwardenLogin.swift).
    private var interactive: Interactive?
    /// What that sign-in waits for, for Settings and `copper bitwarden` to
    /// describe; nil when nothing is pending.
    @Published private(set) var pendingLogin: PendingLogin?
    private var pendingTimer: Timer?

    private var lastActivity = Date()
    private var lastCacheRefresh = Date.distantPast
    private var cacheRefreshInFlight = false
    private var idleTimer: Timer?
    private var cacheTimer: Timer?

    private static let serverKey = "bitwarden.server"
    private static let stayUnlockedKey = "bitwarden.stayUnlocked"

    /// Keep the session across launches: the session key goes in a 0600 file
    /// beside `bw`'s own data, and the vault opens with the app — the way the
    /// keychain does. Off, the master password is asked once per launch.
    var stayUnlocked: Bool {
        get { Store.settings.object(forKey: Self.stayUnlockedKey) as? Bool ?? true }
        set {
            Store.settings.set(newValue, forKey: Self.stayUnlockedKey)
            if newValue { persistSession() } else { forgetPersistedSession() }
        }
    }

    private var sessionFile: URL { appDataURL.appendingPathComponent("session") }

    private func persistSession() {
        guard stayUnlocked, let sessionKey else { return }
        let files = FileManager.default
        try? files.createDirectory(at: appDataURL, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
        try? Data(sessionKey.utf8).write(to: sessionFile, options: [.atomic])
        try? files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sessionFile.path)
    }

    private func forgetPersistedSession() {
        try? FileManager.default.removeItem(at: sessionFile)
    }

    private func restorePersistedSession() {
        guard stayUnlocked, let data = try? Data(contentsOf: sessionFile) else { return }
        let key = Self.trimTrailingNewlines(String(decoding: data, as: UTF8.self))
        if !key.isEmpty { sessionKey = key }
    }
    static let defaultServer = "https://vault.bitwarden.com"

    private init() {
        state = Self.installed ? .unauthenticated : .missing
        // Fork (bundled-bitwarden): with the extension switched on, it is the vault.
        Launch.shared.whenSettled {
            BitwardenExtensionVault.shared.start()
            BitwardenExtensionPasskeys.shared.start() // Fork (bitwarden-passkeys)
        }
        // What `bw` knows from last time — signed in, locked — so the picker
        // can say "Unlock Bitwarden…" from the first sign-in box, not only
        // after Settings has been opened.
        if Self.installed {
            arrive()
        } else {
            // Not where a GUI app can see it: ask the person's own shell, off
            // the main thread, and pick the vault up as if found at launch.
            Launch.shared.whenSettled {
                Task.detached(priority: .utility) {
                    guard Self.probeShell() != nil else { return }
                    await MainActor.run { self.arrive() }
                }
            }
        }
    }

    /// `bw` is here: the session kept from last time, then status and vault.
    private func arrive() {
        if case .missing = state { state = .unauthenticated }
        restorePersistedSession()
        // The CLI is Node, and the vault is decoded here on the main
        // thread: at launch both wait for the restored page to draw.
        Launch.shared.whenSettled {
            Task {
                await self.refreshStatus()
                await self.refreshCacheIfPossible()
            }
        }
    }

    // MARK: - Discovery and process boundary

    nonisolated static var installed: Bool { executableURL != nil }

    /// Where `bw` is, first match wins: `SEARCH_BW_PATH` (the daemon points
    /// its LaunchAgent at the CLI it installed), a CLI an external installer
    /// placed at `~/.local/bin/bw`, Homebrew's, the places Node version
    /// managers put a global `npm install -g @bitwarden/cli` (Volta, nvm,
    /// npm's own prefix, Bun, pnpm, asdf, mise), then `$PATH`, then the
    /// person's own login shell.
    ///
    /// Copper started from the Dock, or relaunched by its updater, gets
    /// launchd's PATH (`/usr/bin:/bin:/usr/sbin:/sbin`), not the shell's, so
    /// a `bw` the shell finds through Volta's shims was "missing" after an
    /// update — and with it every two-step code. The answer is kept for the
    /// run (a miss for a minute, so installing `bw` later is noticed).
    nonisolated static var executableURL: URL? {
        if let known = Found.shared.answer() { return known }
        // The shell is asked only off the main thread (probeShell).
        let url = discoverExecutable(shell: !Thread.isMainThread)
        Found.shared.keep(url)
        return url
    }

    /// The whole search, the person's shell included; for a background task.
    nonisolated static func probeShell() -> URL? {
        let url = discoverExecutable(shell: true)
        Found.shared.keep(url)
        return url
    }

    private final class Found: @unchecked Sendable {
        static let shared = Found()
        private let lock = NSLock()
        private var url: URL?
        private var missedAt: Date?
        /// `.some(nil)` for a recent miss, nil when there is nothing to go on.
        func answer() -> URL?? {
            lock.lock(); defer { lock.unlock() }
            if let url, FileManager.default.isExecutableFile(atPath: url.path) { return .some(url) }
            if let missedAt, Date().timeIntervalSince(missedAt) < 60 { return .some(nil) }
            return nil
        }
        func keep(_ found: URL?) {
            lock.lock(); defer { lock.unlock() }
            url = found
            missedAt = found == nil ? Date() : nil
        }
    }

    /// The places a CLI installed with Node's version managers lives, newest
    /// Node first for nvm.
    nonisolated static func managedLocations(home: URL) -> [String] {
        let files = FileManager.default
        var paths = [
            ".local/bin/bw", ".volta/bin/bw", ".npm-global/bin/bw", ".npm/bin/bw", ".bun/bin/bw",
            "Library/pnpm/bw", ".local/share/pnpm/bw", ".asdf/shims/bw", ".local/share/mise/shims/bw",
        ].map { home.appendingPathComponent($0).path }
        let nvm = home.appendingPathComponent(".nvm/versions/node")
        if let versions = try? files.contentsOfDirectory(atPath: nvm.path) {
            let newest = versions.sorted { $0.compare($1, options: .numeric) == .orderedDescending }
            paths += newest.map { nvm.appendingPathComponent($0).appendingPathComponent("bin/bw").path }
        }
        return paths
    }

    nonisolated private static func discoverExecutable(shell askShell: Bool) -> URL? {
        let files = FileManager.default
        if let raw = ProcessInfo.processInfo.environment["SEARCH_BW_PATH"]?
            .trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty {
            let path = (raw as NSString).expandingTildeInPath
            if files.isExecutableFile(atPath: path) { return URL(fileURLWithPath: path) }
        }
        let home = files.homeDirectoryForCurrentUser
        let fixed = [home.appendingPathComponent(".local/bin/bw").path, "/opt/homebrew/bin/bw", "/usr/local/bin/bw"]
        for path in fixed + managedLocations(home: home) where files.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        // Fork (launch): nothing is started on the main thread — `which` held
        // the launch's first pass 20–40 ms on a Mac without `bw` (usleep in
        // lookUp); the launch's background probe (`probeShell`) asks it.
        guard askShell else { return nil }
        if let path = lookUp(["/usr/bin/which", "bw"]) { return URL(fileURLWithPath: path) }
        // Last, the person's own shell, as their terminal starts it (login
        // and interactive, so .zshrc's PATH counts), capped at three seconds.
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { ["/bin/zsh", "/bin/bash", "/opt/homebrew/bin/fish"].contains($0) ? $0 : nil } ?? "/bin/zsh"
        if let path = lookUp([shell, "-ilc", "command -v bw"], timeout: 3) { return URL(fileURLWithPath: path) }
        return nil
    }

    /// The last line of a command's output that is an executable `bw`.
    nonisolated static func lookUp(_ command: [String], timeout: TimeInterval = 2) -> String? {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: command[0])
        process.arguments = Array(command.dropFirst())
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let deadline = Date().addingTimeInterval(timeout)
        while process.isRunning, Date() < deadline { usleep(20_000) }
        if process.isRunning { process.terminate(); return nil }
        let text = String(data: output.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        for line in text.split(whereSeparator: \.isNewline).reversed() {
            let path = line.trimmingCharacters(in: .whitespaces)
            if path.hasPrefix("/"), path.hasSuffix("/bw"), FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    var appDataURL: URL {
        let suffix = Store.world.map { " (\($0))" } ?? ""
        return BrowserProfiles.folder.appendingPathComponent("bitwarden\(suffix)", isDirectory: true) // Fork (browser-profiles): its sign-in is the profile's
    }
    var appDataFolder: URL { appDataURL }

    // MARK: - A sign-in waiting for its code

    /// A session `bw login` just returned: kept, and persisted when asked to.
    func adopt(sessionKey key: String) {
        sessionKey = key
        changes += 1
        persistSession()
    }

    /// Keep the conversation with `bw` open until the code comes — or for
    /// `pendingLoginLifetime`, after which it is let go.
    func hold(_ runner: Interactive, _ pending: PendingLogin) {
        interactive?.terminate()
        interactive = runner
        pendingLogin = pending
        pendingTimer?.invalidate()
        pendingTimer = Timer.scheduledTimer(withTimeInterval: Self.pendingLoginLifetime, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.cancelPendingLogin() }
        }
    }

    /// Whether this is the `bw` being held open right now.
    func isHolding(_ runner: Interactive) -> Bool { interactive === runner }

    /// The waiting sign-in, taken over by whoever has the code.
    func takePendingLogin() -> (Interactive, PendingLogin)? {
        guard let runner = interactive, let pending = pendingLogin else { return nil }
        interactive = nil
        pendingLogin = nil
        pendingTimer?.invalidate()
        pendingTimer = nil
        return (runner, pending)
    }

    /// Let a waiting sign-in go: `bw` ends, nothing is signed in.
    func cancelPendingLogin() {
        pendingTimer?.invalidate()
        pendingTimer = nil
        interactive?.terminate()
        interactive = nil
        pendingLogin = nil
    }

    /// An npm-installed bw is `#!/usr/bin/env node`, and Copper opened from the
    /// Dock has launchd's PATH: node sits beside bw (nvm, npm -g, Homebrew), so
    /// that folder goes first, or every call fails "env: node: No such file".
    /// Only a folder nobody else can write to, or above it, is put first: a
    /// `node` planted beside bw in a shared folder would get the vault's secrets.
    nonisolated static func childPath(for executable: URL, path: String?) -> String {
        let folders = [executable, executable.resolvingSymlinksInPath()]
            .map { $0.deletingLastPathComponent() }.filter(ownOnly).map(\.path)
        return (folders + [path ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
    }

    /// An extended ACL entry that allows adding or changing files (macOS
    /// `chmod +a`); deny entries, like the home folder's, are fine.
    nonisolated static func aclLetsOthersWrite(_ path: String) -> Bool {
        guard let acl = acl_get_file(path, ACL_TYPE_EXTENDED) else { return false }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        var which = ACL_FIRST_ENTRY.rawValue
        while acl_get_entry(acl, Int32(which), &entry) == 0, let entry {
            which = ACL_NEXT_ENTRY.rawValue
            var tag = ACL_UNDEFINED_TAG
            var perms: acl_permset_t?
            guard acl_get_tag_type(entry, &tag) == 0, tag == ACL_EXTENDED_ALLOW,
                  acl_get_permset(entry, &perms) == 0, let perms else { continue }
            for perm in [ACL_WRITE_DATA, ACL_ADD_FILE, ACL_ADD_SUBDIRECTORY, ACL_DELETE_CHILD, ACL_WRITE_SECURITY, ACL_CHANGE_OWNER]
            where acl_get_perm_np(perms, perm) == 1 { return true }
        }
        return false
    }

    /// Owned by this user or root, and not group- or world-writable, up to `/`.
    nonisolated static func ownOnly(_ folder: URL) -> Bool {
        var url = folder.resolvingSymlinksInPath()
        while true {
            guard let a = try? FileManager.default.attributesOfItem(atPath: url.path),
                  let owner = (a[.ownerAccountID] as? NSNumber)?.uint32Value,
                  let mode = (a[.posixPermissions] as? NSNumber)?.intValue,
                  owner == getuid() || owner == 0, mode & 0o022 == 0, !aclLetsOthersWrite(url.path) else { return false }
            if url.path == "/" { return true }
            url.deleteLastPathComponent()
        }
    }

    /// Run a CLI command away from the main actor. `extra` is used for the
    /// password environment during login/unlock; secrets are never arguments.
    func run(_ args: [String], env extra: [String: String] = [:], stdin: Data? = nil,
                     timeout: TimeInterval = 10) async throws -> Data {
        guard let executable = Self.executableURL else {
            throw Failure(message: "Bitwarden CLI is not installed")
        }

        var environment = ProcessInfo.processInfo.environment
        // Do not inherit either secret from a shell or another process. The
        // session is supplied only when Copper itself currently holds it, and
        // the password is supplied only by login/unlock below.
        environment.removeValue(forKey: "BW_SESSION")
        environment.removeValue(forKey: "BW_PASSWORD")
        environment.removeValue(forKey: "BW_CLIENTID")
        environment.removeValue(forKey: "BW_CLIENTSECRET")
        environment["BITWARDENCLI_APPDATA_DIR"] = appDataURL.path
        environment["BW_NOINTERACTION"] = "true"
        environment["PATH"] = Self.childPath(for: executable, path: environment["PATH"])
        if let sessionKey { environment["BW_SESSION"] = sessionKey }
        extra.forEach { environment[$0.key] = $0.value }
        let executablePath = executable.path
        let appDataPath = appDataURL.path
        let input = stdin

        if sessionKey != nil && args.first != "status" && args.first != "--version" {
            lastActivity = Date()
        }

        let result = try await Task.detached(priority: nil) {
            try Self.execute(path: executablePath, args: args, environment: environment,
                             appDataPath: appDataPath, stdin: input, timeout: timeout)
        }.value

        guard result.status == 0 else {
            let text = String(data: result.stderr, encoding: .utf8) ?? ""
            let lines = text.split(whereSeparator: { $0 == "\n" || $0 == "\r" })
                .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            // The SDK's Rust log lines ("ERROR bitwarden_crypto::…: …") come
            // before the sentence meant for people; prefer that sentence.
            let line = lines.first(where: { !Self.isLogLine($0) }) ?? lines.first
            throw Failure(message: line ?? "Bitwarden command failed")
        }
        return result.stdout
    }

    private nonisolated static func isLogLine(_ line: String) -> Bool {
        guard let space = line.firstIndex(of: " ") else { return false }
        let level = line[..<space]
        return ["ERROR", "WARN", "INFO", "DEBUG", "TRACE"].contains(String(level)) && line.contains("::")
    }

    private struct Execution {
        let stdout: Data
        let stderr: Data
        let status: Int32
    }

    private nonisolated static func execute(path: String, args: [String], environment: [String: String],
                                            appDataPath: String, stdin: Data?, timeout: TimeInterval) throws -> Execution {
        let files = FileManager.default
        try files.createDirectory(atPath: appDataPath, withIntermediateDirectories: true,
                                  attributes: [.posixPermissions: 0o700])
        try? files.setAttributes([.posixPermissions: 0o700], ofItemAtPath: appDataPath)

        let process = Process()
        let output = Pipe()
        let errors = Pipe()
        let input = Pipe()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = args
        process.environment = environment
        process.standardOutput = output
        process.standardError = errors
        process.standardInput = input

        try process.run()
        if let stdin {
            try input.fileHandleForWriting.write(contentsOf: stdin)
        }
        try? input.fileHandleForWriting.close()

        let group = DispatchGroup()
        var stdout = Data()
        var stderr = Data()
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stdout = output.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }
        group.enter()
        DispatchQueue.global(qos: .utility).async {
            stderr = errors.fileHandleForReading.readDataToEndOfFile()
            group.leave()
        }

        let lock = NSLock()
        var timedOut = false
        let killer = DispatchWorkItem {
            lock.lock()
            if process.isRunning {
                timedOut = true
                process.terminate()
            }
            lock.unlock()
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: killer)
        process.waitUntilExit()
        killer.cancel()
        group.wait()

        lock.lock()
        let didTimeOut = timedOut
        lock.unlock()
        if didTimeOut {
            throw Failure(message: "Bitwarden command timed out")
        }
        return Execution(stdout: stdout, stderr: stderr, status: process.terminationStatus)
    }

    // MARK: - Status and account lifecycle

    private struct RawStatus: Decodable {
        let status: String
        let userEmail: String?
        let lastSync: String?
        let serverUrl: String?
    }

    /// The server `bw status` reports, nil when the CLI has none configured
    /// (it then talks to bitwarden.com). Only meaningful once `cliStatusKnown`.
    private(set) var cliServer: String?
    private(set) var cliStatusKnown = false

    /// `bw --version`, read once per executable and kept; nil while there is
    /// no CLI. `loadCLIVersion()` fills it — the property itself never
    /// starts a process, so it is safe to read from the main actor.
    private(set) var cliVersion: String?
    private var cliVersionPath: String?

    @discardableResult
    func loadCLIVersion() async -> String? {
        guard let path = Self.executableURL?.path else {
            cliVersion = nil
            cliVersionPath = nil
            return nil
        }
        if cliVersionPath == path, let cliVersion { return cliVersion }
        guard let data = try? await run(["--version"]) else { return nil }
        let text = Self.trimTrailingNewlines(String(decoding: data, as: UTF8.self))
            .trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count <= 40, !text.contains("\n") else { return nil }
        cliVersion = text
        cliVersionPath = path
        return text
    }

    var serverURL: String {
        get { Store.settings.string(forKey: Self.serverKey) ?? Self.defaultServer }
        set { Store.settings.set(newValue, forKey: Self.serverKey) }
    }

    func refreshStatus() async {
        if viaExtension || adopted { return } // Fork (bundled-bitwarden): the extension says
        guard Self.installed else {
            state = .missing
            return
        }
        let seen = changes
        do {
            let data = try await run(["status"])
            // Stale: whoever changed the vault reads its status after (or set it outright).
            guard seen == changes else { return }
            let status = try JSONDecoder().decode(RawStatus.self, from: data)
            if let server = status.serverUrl, !server.isEmpty {
                Store.settings.set(server, forKey: Self.serverKey)
                cliServer = server
            } else {
                cliServer = nil
            }
            cliStatusKnown = true
            switch status.status.lowercased() {
            case "unlocked":
                // A relaunch must not claim an unlocked Copper session merely
                // because the CLI's status file says unlocked: our key is only
                // ever the private property above.
                if sessionKey != nil {
                    state = .unlocked(email: status.userEmail, lastSync: Self.date(status.lastSync))
                    startTimer()
                } else {
                    state = .locked(email: status.userEmail)
                }
            case "locked":
                sessionKey = nil
                clearCache()
                forgetPersistedSession()
                stopTimer()
                state = .locked(email: status.userEmail)
            default:
                sessionKey = nil
                clearCache()
                forgetPersistedSession()
                stopTimer()
                state = .unauthenticated
            }
        } catch {
            guard seen == changes else { return }
            if sessionKey == nil, case .missing = state { return }
            if sessionKey == nil { state = .unauthenticated }
        }
    }

    func configure(server: String) async throws {
        let value = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw Failure(message: "Bitwarden server URL is empty") }
        _ = try await run(["config", "server", value])
        serverURL = value
    }

    // `login(email:password:otp:method:)` — the interactive sign-in that
    // takes two-step and new-device codes — lives in BitwardenLogin.swift.

    /// Personal API key login — the unattended path: no two-step prompt, no
    /// new-device email. The id and secret reach `bw` only through the
    /// child's environment. `bw login --apikey` leaves the account signed in
    /// but locked, so the caller follows with `unlock(password:)`.
    func loginWithAPIKey(clientId: String, clientSecret: String) async throws {
        let id = clientId.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = clientSecret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !id.isEmpty, !secret.isEmpty else {
            throw Failure(message: "Bitwarden API key client_id and client_secret are both required")
        }
        _ = try await run(["login", "--apikey", "--raw"],
                          env: ["BW_CLIENTID": id, "BW_CLIENTSECRET": secret], timeout: 30)
        changes += 1
        await refreshStatus()
    }

    func unlock(password: String) async throws {
        guard !password.isEmpty else { throw Failure(message: "Bitwarden master password is required") }
        let data: Data
        do {
            data = try await run(["unlock", "--passwordenv", "BW_PASSWORD", "--raw"],
                                 env: ["BW_PASSWORD": password], timeout: 30)
        } catch let failure as Failure {
            throw Failure(message: Self.unlockMessage(failure.message))
        }
        let key = Self.session(from: data)
        guard !key.isEmpty else { throw Failure(message: "Bitwarden did not return a session") }
        sessionKey = key
        changes += 1
        persistSession()
        await refreshStatus()
        await refreshCacheIfPossible()
    }

    /// What `bw unlock` says when the master password is wrong — the SDK's
    /// "Cryptography error, The decryption operation failed", or the older
    /// "Invalid master password." — in words; anything else as it came.
    nonisolated static func unlockMessage(_ raw: String) -> String {
        let said = raw.lowercased()
        if said.contains("decryption operation failed") || said.contains("invalid master password") || said.contains("cryptography error") {
            return "Wrong master password — try again"
        }
        return raw
    }

    func lock() async {
        if viaExtension { return await BitwardenExtensionVault.shared.lock() }
        let missing: Bool
        if case .missing = state { missing = true } else { missing = false }
        _ = try? await run(["lock"])
        changes += 1
        sessionKey = nil
        clearCache()
        forgetPersistedSession()
        let email = Self.email(from: state)
        state = missing ? .missing : .locked(email: email)
        stopTimer()
    }

    func logout() async {
        if viaExtension { return } // signing out is the extension's popup's
        cancelPendingLogin()
        let missing: Bool
        if case .missing = state { missing = true } else { missing = false }
        _ = try? await run(["logout"])
        changes += 1
        sessionKey = nil
        clearCache()
        forgetPersistedSession()
        state = missing ? .missing : .unauthenticated
        stopTimer()
    }

    func sync() async throws {
        if viaExtension { return await BitwardenExtensionVault.shared.refresh(wake: true) }
        try await requireUnlocked()
        _ = try await run(["sync"], timeout: 30)
        await refreshStatus()
        try await refreshCache()
    }

    // MARK: - Stripped metadata and secret fetches

    private struct RawURI: Decodable {
        let uri: String?
        let match: Int?
    }

    private struct RawLogin: Decodable {
        let username: String?
        let password: String?
        let totp: String?
        let uris: [RawURI]?
        let fido2Credentials: [RawPasskey]?
    }

    /// A `fido2Credentials` entry, metadata only: `keyValue` is not a field
    /// here, so the decoder never copies a private key into the cache. The
    /// CLI writes counter and discoverable as strings; numbers and booleans
    /// are taken too.
    private struct RawPasskey: Decodable {
        let credentialId: String?
        let rpId: String?
        let userHandle: String?
        let userName: String?
        let userDisplayName: String?
        let rpName: String?
        let counter: String?
        let discoverable: String?
        let creationDate: String?
        let keyAlgorithm: String?
        let keyCurve: String?

        private enum CodingKeys: String, CodingKey {
            case credentialId, rpId, userHandle, userName, userDisplayName, rpName, counter, discoverable
            case creationDate, keyAlgorithm, keyCurve
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            credentialId = try container.decodeLossyString(forKey: .credentialId)
            rpId = try container.decodeLossyString(forKey: .rpId)
            userHandle = try container.decodeLossyString(forKey: .userHandle)
            userName = try container.decodeLossyString(forKey: .userName)
            userDisplayName = try container.decodeLossyString(forKey: .userDisplayName)
            rpName = try container.decodeLossyString(forKey: .rpName)
            counter = try container.decodeLossyString(forKey: .counter)
            discoverable = try container.decodeLossyString(forKey: .discoverable)
            creationDate = try container.decodeLossyString(forKey: .creationDate)
            keyAlgorithm = try container.decodeLossyString(forKey: .keyAlgorithm)
            keyCurve = try container.decodeLossyString(forKey: .keyCurve)
        }

        /// Only ES256 keys: the one algorithm Bitwarden makes and Copper signs.
        var passkey: Passkey? {
            guard let credentialId, !credentialId.isEmpty, let rpId, !rpId.isEmpty else { return nil }
            if let keyAlgorithm, !keyAlgorithm.isEmpty, keyAlgorithm.uppercased() != "ECDSA" { return nil }
            if let keyCurve, !keyCurve.isEmpty, keyCurve.uppercased() != "P-256" { return nil }
            return Passkey(credentialId: credentialId, rpId: rpId.lowercased(),
                           userHandle: userHandle.flatMap { $0.isEmpty ? nil : $0 },
                           userName: userName ?? "", userDisplayName: userDisplayName ?? "", rpName: rpName ?? "",
                           counter: counter.flatMap { UInt32($0.trimmingCharacters(in: .whitespaces)) } ?? 0,
                           discoverable: (discoverable ?? "").lowercased() == "true",
                           created: Bitwarden.date(creationDate))
        }
    }

    private struct RawCard: Decodable {
        let cardholderName: String?
        let brand: String?
        let number: String?
        let expMonth: String?
        let expYear: String?
        let code: String?

        private enum CodingKeys: String, CodingKey {
            case cardholderName, brand, number, expMonth, expYear, code
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            cardholderName = try container.decodeLossyString(forKey: .cardholderName)
            brand = try container.decodeLossyString(forKey: .brand)
            number = try container.decodeLossyString(forKey: .number)
            expMonth = try container.decodeLossyString(forKey: .expMonth)
            expYear = try container.decodeLossyString(forKey: .expYear)
            code = try container.decodeLossyString(forKey: .code)
        }
    }

    private struct RawIdentity: Decodable {
        let title: String?
        let firstName: String?
        let middleName: String?
        let lastName: String?
        let address1: String?
        let address2: String?
        let address3: String?
        let city: String?
        let state: String?
        let postalCode: String?
        let country: String?
        let company: String?
        let email: String?
        let phone: String?
        let ssn: String?
        let username: String?
        let passportNumber: String?
        let licenseNumber: String?

        private enum CodingKeys: String, CodingKey {
            case title, firstName, middleName, lastName, address1, address2, address3
            case city, state, postalCode, country, company, email, phone, ssn, username
            case passportNumber, licenseNumber
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            title = try container.decodeLossyString(forKey: .title)
            firstName = try container.decodeLossyString(forKey: .firstName)
            middleName = try container.decodeLossyString(forKey: .middleName)
            lastName = try container.decodeLossyString(forKey: .lastName)
            address1 = try container.decodeLossyString(forKey: .address1)
            address2 = try container.decodeLossyString(forKey: .address2)
            address3 = try container.decodeLossyString(forKey: .address3)
            city = try container.decodeLossyString(forKey: .city)
            state = try container.decodeLossyString(forKey: .state)
            postalCode = try container.decodeLossyString(forKey: .postalCode)
            country = try container.decodeLossyString(forKey: .country)
            company = try container.decodeLossyString(forKey: .company)
            email = try container.decodeLossyString(forKey: .email)
            phone = try container.decodeLossyString(forKey: .phone)
            ssn = try container.decodeLossyString(forKey: .ssn)
            username = try container.decodeLossyString(forKey: .username)
            passportNumber = try container.decodeLossyString(forKey: .passportNumber)
            licenseNumber = try container.decodeLossyString(forKey: .licenseNumber)
        }
    }

    private struct RawField: Decodable {
        let name: String?
        let value: String?
        let boolean: Bool?
        let type: Int?

        private enum CodingKeys: String, CodingKey { case name, value, type }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            name = try container.decodeIfPresent(String.self, forKey: .name)
            type = try container.decodeIfPresent(Int.self, forKey: .type)
            if let value = try? container.decode(String.self, forKey: .value) {
                self.value = value
                boolean = nil
            } else if let value = try? container.decode(Bool.self, forKey: .value) {
                self.value = value ? "true" : "false"
                boolean = value
            } else if let value = try? container.decode(Int.self, forKey: .value) {
                self.value = String(value)
                boolean = nil
            } else {
                self.value = nil
                boolean = nil
            }
        }
    }

    private struct RawItem: Decodable {
        let id: String?
        let type: Int?
        let name: String?
        let folderId: String?
        let notes: String?
        let login: RawLogin?
        let card: RawCard?
        let identity: RawIdentity?
        let fields: [RawField]?
        let reprompt: Int?
    }

    func items() async throws -> [Item] {
        try await requireUnlocked()
        // Every item, passkey keys included: cleared once decoded.
        var data = try await run(["list", "items"])
        defer { data.resetBytes(in: 0..<data.count) }
        let rows = try JSONDecoder().decode([RawItem].self, from: data)
        var fresh: [String: Secret] = [:]
        var identities: [AutofillIdentity] = []
        var cards: [AutofillCard] = []
        let result = rows.compactMap { row -> Item? in
            guard let type = row.type, let id = row.id, !id.isEmpty else { return nil }

            var secret = Secret(password: nil, totp: nil, notes: nil, hiddenFields: [:])
            if let password = row.login?.password, !password.isEmpty {
                secret.password = password
            }
            if let totp = row.login?.totp, !totp.isEmpty {
                secret.totp = totp
            }
            if let notes = row.notes, !notes.isEmpty {
                secret.notes = notes
            }

            let uris = (row.login?.uris ?? []).compactMap { raw -> URI? in
                guard let uri = raw.uri, !uri.isEmpty else { return nil }
                return URI(uri: uri, match: raw.match)
            }
            var fields: [Field] = []
            for raw in row.fields ?? [] {
                guard let name = raw.name, !name.isEmpty else { continue }
                switch raw.type ?? 0 {
                case 0:
                    guard let value = raw.value else { continue }
                    fields.append(Field(name: name, value: value, hidden: false))
                case 1:
                    secret.hiddenFields[name] = raw.value ?? ""
                    fields.append(Field(name: name, value: "", hidden: true))
                case 2:
                    let value = raw.boolean.map { $0 ? "true" : "false" }
                        ?? (raw.value?.lowercased() == "true" ? "true" : "false")
                    fields.append(Field(name: name, value: value, hidden: false))
                default:
                    // Linked fields are references to another item, not values.
                    continue
                }
            }

            switch type {
            case 3:
                if let card = row.card {
                    cards.append(AutofillCard(
                        id: id,
                        name: row.name ?? "",
                        cardholderName: card.cardholderName ?? "",
                        brand: card.brand ?? "",
                        expMonth: card.expMonth ?? "",
                        expYear: card.expYear ?? "",
                        number: card.number ?? "",
                        code: card.code ?? ""
                    ))
                }
            case 4:
                if let identity = row.identity {
                    identities.append(AutofillIdentity(
                        id: id,
                        name: row.name ?? "",
                        title: identity.title ?? "",
                        firstName: identity.firstName ?? "",
                        middleName: identity.middleName ?? "",
                        lastName: identity.lastName ?? "",
                        username: identity.username ?? "",
                        company: identity.company ?? "",
                        email: identity.email ?? "",
                        phone: identity.phone ?? "",
                        address1: identity.address1 ?? "",
                        address2: identity.address2 ?? "",
                        address3: identity.address3 ?? "",
                        city: identity.city ?? "",
                        state: identity.state ?? "",
                        postalCode: identity.postalCode ?? "",
                        country: identity.country ?? "",
                        ssn: identity.ssn ?? "",
                        passportNumber: identity.passportNumber ?? "",
                        licenseNumber: identity.licenseNumber ?? ""
                    ))
                }
            default:
                break
            }

            if secret.password != nil || secret.totp != nil || secret.notes != nil
                || !secret.hiddenFields.isEmpty {
                fresh[id] = secret
            }
            var item = Item(id: id, type: type, name: row.name ?? "", folderId: row.folderId,
                            username: row.login?.username ?? "", uris: uris,
                            hasTOTP: !(row.login?.totp?.isEmpty ?? true),
                            hasNotes: secret.notes != nil, fields: fields,
                            passkeys: (row.login?.fido2Credentials ?? []).compactMap(\.passkey))
            item.reprompt = (row.reprompt ?? 0) != 0
            return item
        }
        cachedItems = result
        cachedIdentities = identities
        cachedCards = cards
        secrets = fresh
        cacheVersion += 1
        return result
    }

    /// A passkey Copper just wrote to the vault, in the cache at once: the
    /// page's next sign-in must not wait for a full `bw list items`. The
    /// refresh that follows replaces it with the vault's own copy.
    func cache(_ passkey: Passkey, on id: String, otherwise item: Item) {
        if !id.isEmpty, let at = cachedItems.firstIndex(where: { $0.id == id }) {
            cachedItems[at].passkeys.append(passkey)
        } else {
            cachedItems.append(item)
        }
        cacheVersion += 1
    }

    private func clearCache() {
        cachedItems = []
        cachedFolders = []
        cachedIdentities = []
        cachedCards = []
        secrets = [:]
        cacheVersion += 1
    }

    private struct RawFolder: Decodable {
        let id: String?
        let name: String?
    }

    func folders() async throws -> [Folder] {
        try await requireUnlocked()
        let data = try await run(["list", "folders"])
        let rows = try JSONDecoder().decode([RawFolder].self, from: data)
        let result = rows.compactMap { row -> Folder? in
            guard let id = row.id, !id.isEmpty else { return nil }
            return Folder(id: id, name: row.name ?? "")
        }
        cachedFolders = result
        return result
    }

    func password(for id: String) async throws -> String {
        try await requireUnlocked()
        if viaExtension { return try await BitwardenExtensionVault.shared.password(for: id) }
        if let kept = secrets[id]?.password { return kept }
        let data = try await run(["get", "password", id])
        return Self.trimTrailingNewlines(String(decoding: data, as: UTF8.self))
    }

    func totp(for id: String) async throws -> String {
        try await requireUnlocked()
        if viaExtension { return try await BitwardenExtensionVault.shared.totp(for: id) }
        // Computed here when the seed is an ordinary otpauth URI or a bare
        // base32 secret; anything else (Steam, odd parameters) is bw's job.
        if let seed = secrets[id]?.totp, let code = TOTP.code(from: seed) { return code }
        let data = try await run(["get", "totp", id])
        return Self.trimTrailingNewlines(String(decoding: data, as: UTF8.self))
    }

    func fieldValue(itemID: String, name: String) -> String? {
        guard let item = cachedItems.first(where: { $0.id == itemID }),
              let field = item.fields.first(where: { $0.name == name })
        else { return nil }
        if field.hidden { return secrets[itemID]?.hiddenFields[name] ?? "" }
        return field.value
    }

    /// The account exists in the vault with another password: change it there.
    func update(id: String, password: String) async throws {
        if viaExtension { return try await BitwardenExtensionVault.shared.update(id: id, password: password) }
        var object = try await rawItem(id: id)
        var login = object["login"] as? [String: Any] ?? [:]
        login["password"] = password
        object["login"] = login
        try await write(object, id: id)
        await refreshCacheIfPossible()
    }

    func create(host: String, user: String, password: String, origin: String? = nil) async throws -> String {
        if viaExtension { return try await BitwardenExtensionVault.shared.create(host: host, user: user, password: password, origin: origin) }
        var object = try await itemTemplate()
        object["type"] = 1
        object["name"] = host
        object["login"] = [
            "username": user,
            "password": password,
            "totp": NSNull(),
            "uris": [["uri": origin ?? "https://\(host)", "match": NSNull()]], // Fork (origin-save): the page's scheme and port
        ]
        let id = try await write(object)
        await refreshCacheIfPossible()
        return id
    }

    /// The whole item as `bw` keeps it, so an edit keeps every other field.
    func rawItem(id: String) async throws -> [String: Any] {
        try await requireUnlocked()
        let data = try await run(["get", "item", id])
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw Failure(message: "Bitwarden returned an invalid item") }
        return object
    }

    /// `bw get template item`, without its sample notes.
    func itemTemplate() async throws -> [String: Any] {
        try await requireUnlocked()
        let data = try await run(["get", "template", "item"])
        guard var object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw Failure(message: "Bitwarden returned an invalid item template") }
        object["notes"] = NSNull()
        return object
    }

    /// Create (`id` nil) or replace a whole item or folder; returns its id.
    /// The encoded JSON goes to `bw` on stdin (what `bw encode` makes:
    /// base64 of the JSON), so no secret is ever on a command line.
    @discardableResult
    func write(_ object: [String: Any], id: String? = nil, kind: String = "item") async throws -> String {
        try await requireUnlocked()
        let json = try JSONSerialization.data(withJSONObject: object, options: [])
        let encoded = Data(json.base64EncodedString().utf8)
        let args = id.map { ["edit", kind, $0] } ?? ["create", kind]
        let out = try await run(args, stdin: encoded, timeout: 30)
        guard let saved = try JSONSerialization.jsonObject(with: out) as? [String: Any],
              let savedID = saved["id"] as? String, !savedID.isEmpty
        else { throw Failure(message: "Bitwarden did not return the \(kind) id") }
        return savedID
    }

    /// The folder called `name` (any case), made when there is none.
    func folder(named name: String) async throws -> Folder {
        if let found = try await folders().first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            return found
        }
        let id = try await write(["name": name], kind: "folder")
        return Folder(id: id, name: name)
    }

    func generate() async throws -> String {
        let data = try await run(["generate", "-ulns", "--length", "20"])
        return Self.trimTrailingNewlines(String(decoding: data, as: UTF8.self))
    }

    // MARK: - Fork (bundled-bitwarden): the extension as the vault

    /// While Settings › Passwords › Bitwarden extension is on, the extension
    /// is this vault: its state and logins come from BitwardenExtensionVault,
    /// and every read and write goes there. The CLI is left as it is.
    var viaExtension: Bool { BitwardenExtensionVault.shared.isOn }

    /// The extension's state and, when it sent them, its logins (nil keeps
    /// the ones held; any state but unlocked drops them).
    func adoptExtension(state fresh: State, items: [Item]?, folders: [Folder]?) {
        stopTimer()
        // A `bw status` already on its way is stale now, and none later overrides this.
        changes += 1
        adopted = true
        if case .unlocked = fresh {
            if let items { cachedItems = items; cachedFolders = folders ?? []; cacheVersion += 1 }
        } else if !cachedItems.isEmpty || !secrets.isEmpty || !cachedCards.isEmpty || !cachedIdentities.isEmpty {
            clearCache()
        }
        secrets = [:]
        if state != fresh { state = fresh }
    }

    /// Back to the CLI: what the extension said is dropped, `bw` asked.
    func dropExtension() {
        adopted = false
        clearCache()
        state = Self.installed ? .unauthenticated : .missing
        Task {
            await refreshStatus()
            await refreshCacheIfPossible()
        }
    }

    // MARK: - Cache and timers

    func requireUnlocked() async throws {
        if viaExtension, case .unlocked = state { return }
        guard !viaExtension, sessionKey != nil else { throw Failure(message: "Bitwarden is locked") }
        guard case .unlocked = state else { throw Failure(message: "Bitwarden is locked") }
    }

    private func refreshCache() async throws {
        guard !cacheRefreshInFlight else { return }
        cacheRefreshInFlight = true
        defer { cacheRefreshInFlight = false }
        _ = try await items()
        _ = try await folders()
        lastCacheRefresh = Date()
    }

    func refreshCacheIfPossible() async {
        if viaExtension { return await BitwardenExtensionVault.shared.refresh(wake: true) }
        guard sessionKey != nil else { return }
        do {
            try await refreshCache()
        } catch {
            // A successful login/unlock remains useful even if a networked
            // metadata refresh is temporarily unavailable.
        }
    }

    private func startTimer() {
        guard idleTimer == nil else { return }
        idleTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIdle() }
        }
        idleTimer?.tolerance = 10
        cacheTimer = Timer.scheduledTimer(withTimeInterval: 5 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.sessionKey != nil else { return }
                Task { await self.refreshCacheIfPossible() }
            }
        }
        cacheTimer?.tolerance = 30
    }

    private func stopTimer() {
        idleTimer?.invalidate()
        idleTimer = nil
        cacheTimer?.invalidate()
        cacheTimer = nil
    }

    private func checkIdle() {
        guard sessionKey != nil else { stopTimer(); return }
        let minutes: TimeInterval
        if let value = Store.settings.object(forKey: "bitwarden.autolockMinutes") as? NSNumber {
            minutes = max(0, value.doubleValue)
        } else {
            // Never, unless asked: the vault is as open as the keychain is
            // while the Mac is unlocked, and asking for the master password
            // every quarter hour is what makes people turn a feature off.
            minutes = 0
        }
        guard minutes > 0, Date().timeIntervalSince(lastActivity) >= minutes * 60 else { return }
        Task { await lock() }
    }

    // MARK: - Small decoding helpers

    nonisolated static func date(_ value: String?) -> Date? {
        guard let value, !value.isEmpty else { return nil }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: value) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: value)
    }

    private static func session(from data: Data) -> String {
        trimTrailingNewlines(String(decoding: data, as: UTF8.self))
            .trimmingCharacters(in: .whitespaces)
    }

    nonisolated static func trimTrailingNewlines(_ value: String) -> String {
        value.trimmingCharacters(in: CharacterSet.newlines)
    }

    private static func email(from state: State) -> String? {
        switch state {
        case .locked(let email), .unlocked(let email, _): return email
        case .missing, .unauthenticated: return nil
        }
    }
}
