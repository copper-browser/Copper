import AppKit
import Foundation
import Security
import WebKit

// Fork (browser-profiles): whole-browser profiles — Chrome's and Arc's
// "profiles", one layer above a space's profile (Fork/Profiles.swift).
//
// A browser profile is everything a site or a password manager knows about
// you: cookies and site data, caches, extensions' storage, saved passwords,
// passkeys and two-step codes, history, the downloads list, the pictures kept
// of pages, and the password managers' sign-ins. Switch to a new one and
// Copper is as if freshly installed for every site; switch back and all of it
// is there again. What you built — spaces, tabs, pins, groups, bookmarks,
// settings, themes, extensions installed, agents, the Copper Cloud sign-in —
// is the same in every profile.
//
// Main is the profile everybody already has. Its id is nil here and every
// identifier it uses — WebKit store ids, keychain labels, services and
// security domains, file paths, defaults keys — is exactly what Copper used
// before profiles: nothing moves, nothing migrates. Every other profile
// salts the same things with its UUID. The whole process runs in one profile,
// read once at launch from `profiles.json`; switching writes the choice and
// relaunches (`Relaunch.go(into:)`).
//
// A space's profile (a name a space wears, with its own jar) still works
// inside every browser profile: its jar is salted too, so a "Work" space in
// Main and a "Work" space in "Personal" never share a cookie.
enum BrowserProfiles {
    /// One profile besides Main.
    struct Profile: Codable, Equatable, Identifiable {
        var id: UUID
        var name: String
        var created: Date
    }

    /// `profiles.json`: which profile the next launch runs in, the others,
    /// and Main's name when it was renamed.
    struct Registry: Codable, Equatable {
        var active: UUID?
        var profiles: [Profile] = []
        var main: String?

        init(active: UUID? = nil, profiles: [Profile] = [], main: String? = nil) {
            self.active = active
            self.profiles = profiles
            self.main = main
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            active = try c.decodeIfPresent(UUID.self, forKey: .active)
            profiles = try c.decodeIfPresent([Profile].self, forKey: .profiles) ?? []
            main = try c.decodeIfPresent(String.self, forKey: .main)
        }

        /// The profile `id` names, or nil for Main and for one that is gone.
        func profile(_ id: UUID?) -> Profile? { id.flatMap { id in profiles.first { $0.id == id } } }

        /// Main's name as shown.
        var mainName: String { main ?? BrowserProfiles.mainName }

        /// The name shown for `id` (nil is Main).
        func name(_ id: UUID?) -> String { id == nil ? mainName : profile(id)?.name ?? BrowserProfiles.mainName }
    }

    static let mainName = "Main"
    static let registryName = "profiles.json"
    static let folderName = "Profiles"
    /// Each profile's folder also says what it is, so a registry that would
    /// not read can be put back together from the folders.
    static let metaName = "profile.json"

    // MARK: - the profile this process runs in

    /// Read once, the first time anything asks: the registry as it was at
    /// launch and the profile it named (nil: Main, also when the one named is
    /// gone). Never re-read — a switch writes the file and relaunches.
    nonisolated static let launched: (registry: Registry, active: Profile?) = {
        let registry = read(in: Store.folder)
        return (registry, registry.profile(registry.active))
    }()

    nonisolated static var active: Profile? { launched.active }
    /// Nil in Main.
    nonisolated static var activeID: UUID? { active?.id }
    nonisolated static var isMain: Bool { active == nil }

    // MARK: - identifiers (pure, so the golden values can be tested)

    /// A profile's 48-bit tag: FNV-1a 64 of the world and its UUID. The last
    /// twelve hex digits of every WebKit store it has, so a profile's stores
    /// can be found among all of them, and a probe world's never collide with
    /// the browser somebody uses.
    nonisolated static func tag(_ profile: UUID, world: String?) -> UInt64 {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in "copper-browser-profile\u{1}\(world ?? "")\u{1}\(profile.uuidString)".utf8 {
            hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211
        }
        return hash & 0xFFFF_FFFF_FFFF
    }

    /// The profile-wide stores: the shared cookie jar, the Shared extensions'
    /// storage, the addon pages' jar.
    enum Kind: UInt32, CaseIterable {
        case websites = 1, extensions = 2, addons = 3
    }

    /// B000000k-0000-4000-8000-<tag>.
    nonisolated static func storeID(_ kind: Kind, profile: UUID, world: String?) -> UUID {
        let text = String(format: "B%07X-0000-4000-8000-%012llX", kind.rawValue, tag(profile, world: world))
        return UUID(uuidString: text)!
    }

    /// A space profile's store inside a browser profile: B<name hash, 28
    /// bits>-<the kind's low half: EE00 jar, EE01 extensions>-4000-8000-<tag>.
    nonisolated static func spaceStoreID(name: String, kind: UInt32, profile: UUID, world: String?) -> UUID {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in name.utf8 { hash = (hash ^ UInt64(byte)) &* 1_099_511_628_211 }
        let text = String(format: "B%07llX-%04X-4000-8000-%012llX", hash & 0x0FFF_FFFF, kind & 0xFFFF, tag(profile, world: world))
        return UUID(uuidString: text)!
    }

    /// Whether a store id is one of `profile`'s: a B… id ending in its tag.
    /// Main's ids (C0FFEE…, 5E4C…, AD0A…, WebKit's default) never are.
    nonisolated static func owns(_ id: UUID, profile: UUID, world: String?) -> Bool {
        let text = id.uuidString.uppercased()
        return text.hasPrefix("B") && text.hasSuffix(String(format: "-4000-8000-%012llX", tag(profile, world: world)))
    }

    /// A keychain label (Vault's): Main's as it is, a profile's with its id.
    nonisolated static func label(_ base: String, profile: UUID?) -> String {
        profile.map { "\(base) [\($0.uuidString)]" } ?? base
    }

    /// A generic password's service (passkeys, two-step codes): the same rule.
    nonisolated static func service(_ base: String, profile: UUID?) -> String { label(base, profile: profile) }

    /// An internet password's security domain, part of what makes it unique:
    /// Main's is its space profile's drawer (nil for Shared), as before; a
    /// browser profile's always names the profile, so its item never
    /// collides with Main's for the same site and account.
    nonisolated static func securityDomain(drawer: String?, profile: UUID?) -> String? {
        guard let profile else { return drawer }
        let base = "copper-profile/\(profile.uuidString)"
        return drawer.map { "\(base)/\($0)" } ?? base
    }

    /// A defaults key that is the profile's own (a password manager's
    /// account): Main's as it is, a profile's prefixed.
    nonisolated static func key(_ base: String, profile: UUID?) -> String {
        profile.map { "profile.\($0.uuidString).\(base)" } ?? base
    }

    /// A profile's folder under the world's: the world's own for Main.
    nonisolated static func folder(for profile: UUID?, in root: URL) -> URL {
        guard let profile else { return root }
        return root.appendingPathComponent(folderName, isDirectory: true)
            .appendingPathComponent(profile.uuidString, isDirectory: true)
    }

    nonisolated static func file(_ name: String, profile: UUID?, in root: URL) -> URL {
        folder(for: profile, in: root).appendingPathComponent(name)
    }

    /// Copper Cloud's and iCloud's history follows Main alone: another
    /// profile neither sends its places nor takes Main's. Every other domain
    /// (spaces, tabs, settings, bookmarks, canvas, extensions) is shared.
    nonisolated static func syncs(_ domain: String, profile: UUID?) -> Bool {
        profile == nil || domain != "history"
    }

    // MARK: - what is whose (docs/profiles.md has the table)

    /// Kept per profile, in its folder (Main's are where they always were).
    static let perProfile: [String] = [
        "history.json", "downloads.json", "covers", "cleaned.json", "chat.json",
        "probe-keychain.json", "probe-codes.json", "bitwarden", "1password",
    ]

    /// The same file for every profile, in the world's folder.
    static let shared: [String] = [
        "session.json", "session.previous.json", "windows.json", "groups.json", "bookmarks.json",
        "profiles.json", "cloud.json", "cloud-sync.json", "cloud-intents.json", "cloud-homes.json", "cloud-intelligence.json",
        "folder-sync.json", "agent.json", "mcp.json", "intelligence.json", "claude.json", "themes",
        "canvas", "easels", "hidden.json", "air-traffic.json", "live-folders.json", "shared-folders.json",
        "Extensions", "Shield", "shield-custom.txt", "addons", "updates.json", "updates", "secrets", "icons",
        "crash.log", "crashes", "logs", "Models", "instance.lock", "bench.sock",
    ]

    // MARK: - this process's own

    /// The folder this profile's files live in (made the first time it is
    /// asked for).
    nonisolated static let folder: URL = {
        let url = folder(for: activeID, in: Store.folder)
        if activeID != nil { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
        return url
    }()

    /// A file of this profile's: Main's is `Store.file(name)` exactly.
    nonisolated static func file(_ name: String) -> URL {
        guard activeID != nil else { return Store.file(name) }
        return folder.appendingPathComponent(name)
    }

    /// This profile's store of `kind`, or nil in Main (which keeps its own).
    nonisolated static func store(_ kind: Kind) -> UUID? {
        activeID.map { storeID(kind, profile: $0, world: Store.world) }
    }

    nonisolated static func label(_ base: String) -> String { label(base, profile: activeID) }
    nonisolated static func key(_ base: String) -> String { key(base, profile: activeID) }
    nonisolated static func syncs(_ domain: String) -> Bool { syncs(domain, profile: activeID) }

    // MARK: - the registry on disk

    /// The registry in `root`, never failing: none is Main alone; one that
    /// does not read is set aside and put back together from the profiles'
    /// folders (each keeps a `profile.json`), with Main active.
    nonisolated static func read(in root: URL) -> Registry {
        let file = root.appendingPathComponent(registryName)
        guard FileManager.default.fileExists(atPath: file.path) else { return Registry(profiles: recover(in: root)) }
        if let registry = Store.readJSON(Registry.self, from: file, quarantine: true, configure: { $0.dateDecodingStrategy = .iso8601 }) {
            return registry
        }
        return Registry(profiles: recover(in: root))
    }

    /// The profiles whose folders say what they are, oldest first.
    nonisolated static func recover(in root: URL) -> [Profile] {
        let base = root.appendingPathComponent(folderName, isDirectory: true)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: base.path)) ?? []
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return names.compactMap { name -> Profile? in
            guard let id = UUID(uuidString: name),
                  let data = try? Data(contentsOf: base.appendingPathComponent(name).appendingPathComponent(metaName)),
                  let profile = try? decoder.decode(Profile.self, from: data), profile.id == id else { return nil }
            return profile
        }.sorted { $0.created < $1.created }
    }

    /// Writes the registry (and each profile's folder note) at once.
    nonisolated static func write(_ registry: Registry, in root: URL) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? encoder.encode(registry) {
            Store.writeAtomically(data, to: root.appendingPathComponent(registryName))
        }
        for profile in registry.profiles {
            let folder = folder(for: profile.id, in: root)
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            if let data = try? encoder.encode(profile) {
                Store.writeAtomically(data, to: folder.appendingPathComponent(metaName))
            }
        }
    }

    // MARK: - names

    enum NameProblem: Error, Equatable {
        case empty, tooLong, taken(String)

        var message: String {
            switch self {
            case .empty: return "A profile needs a name."
            case .tooLong: return "Keep the name under \(BrowserProfiles.longestName) characters."
            case .taken(let name): return "There is already a profile called “\(name)”."
            }
        }
    }

    static let longestName = 40

    /// The name as it will be kept, or why it can't be: trimmed, not empty,
    /// not too long, and no other profile's (any case). `except` is the one
    /// being renamed (nil is Main, when Main is renamed).
    nonisolated static func check(_ name: String, in registry: Registry, renaming: UUID?? = .none) -> Result<String, NameProblem> {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .failure(.empty) }
        guard trimmed.count <= longestName else { return .failure(.tooLong) }
        var taken: [(UUID?, String)] = [(nil, registry.mainName)]
        taken += registry.profiles.map { ($0.id, $0.name) }
        for (id, other) in taken where other.caseInsensitiveCompare(trimmed) == .orderedSame {
            if case .some(let renamed) = renaming, renamed == id { continue }
            return .failure(.taken(other))
        }
        return .success(trimmed)
    }

    /// The profile a name (any case) or an id names: `nil` inside is Main.
    nonisolated static func find(_ text: String, in registry: Registry) -> UUID?? {
        let wanted = text.trimmingCharacters(in: .whitespaces)
        if wanted.caseInsensitiveCompare(registry.mainName) == .orderedSame || wanted.lowercased() == "main" { return .some(nil) }
        if let match = registry.profiles.first(where: { $0.name.caseInsensitiveCompare(wanted) == .orderedSame }) { return .some(match.id) }
        if let id = UUID(uuidString: wanted), registry.profile(id) != nil { return .some(id) }
        return .none
    }
}

// MARK: - the profiles, for Settings, the menu, the palette and the bench

/// The registry as it is now (renames, new ones, deletes), and the acts
/// that change it. The profile running is `BrowserProfiles.active`.
@MainActor
final class ProfileBook: ObservableObject {
    static let shared = ProfileBook()

    @Published private(set) var registry: Registry
    /// A switch is under way: the app is about to quit.
    @Published private(set) var switching: UUID?? = .none
    /// What the last delete removed, or why it stopped (for the bench).
    private(set) var lastDelete: [String: Any] = [:]

    typealias Registry = BrowserProfiles.Registry
    typealias Profile = BrowserProfiles.Profile

    private var root: URL { Store.folder }

    private init() {
        registry = BrowserProfiles.launched.registry
    }

    /// One line per profile, Main first.
    struct Entry: Identifiable, Equatable {
        let id: UUID?
        let name: String
        let created: Date?
        let active: Bool

        var key: String { id?.uuidString ?? "main" }
    }

    var entries: [Entry] {
        let running = BrowserProfiles.activeID
        return [Entry(id: nil, name: registry.mainName, created: nil, active: running == nil)]
            + registry.profiles.map { Entry(id: $0.id, name: $0.name, created: $0.created, active: $0.id == running) }
    }

    /// The name of the profile running.
    var activeName: String { registry.name(BrowserProfiles.activeID) }

    func name(_ id: UUID?) -> String { registry.name(id) }

    func find(_ text: String) -> UUID?? { BrowserProfiles.find(text, in: registry) }

    private func save(_ next: Registry) {
        registry = next
        BrowserProfiles.write(next, in: root)
    }

    /// A new, empty profile. It is not switched to.
    func create(_ name: String) -> Result<Profile, BrowserProfiles.NameProblem> {
        switch BrowserProfiles.check(name, in: registry) {
        case .failure(let problem): return .failure(problem)
        case .success(let kept):
            let profile = Profile(id: UUID(), name: kept, created: Date())
            var next = registry
            next.profiles.append(profile)
            save(next)
            return .success(profile)
        }
    }

    func rename(_ id: UUID?, to name: String) -> BrowserProfiles.NameProblem? {
        switch BrowserProfiles.check(name, in: registry, renaming: .some(id)) {
        case .failure(let problem): return problem
        case .success(let kept):
            var next = registry
            if let id {
                guard let at = next.profiles.firstIndex(where: { $0.id == id }) else { return nil }
                next.profiles[at].name = kept
            } else {
                next.main = kept == BrowserProfiles.mainName ? nil : kept
            }
            save(next)
            return nil
        }
    }

    // MARK: switching

    /// Restart in `id` (nil: Main). The session is written first; tabs,
    /// spaces and settings are the same files in every profile.
    func switchTo(_ id: UUID?) {
        guard id != BrowserProfiles.activeID, switching == nil else { return }
        guard id == nil || registry.profile(id) != nil else { return }
        switching = .some(id)
        BrowserProfiles.Relaunch.go(into: id, registry: registry) { [weak self] trouble in
            guard let self else { return }
            self.switching = .none
            Windows.current.announce(trouble)
        }
    }

    /// The confirmation before a switch: a sheet, or a question held for the
    /// bench in a headless test run.
    func askSwitch(_ id: UUID?, in browser: Browser? = nil) {
        guard id != BrowserProfiles.activeID else { return }
        let alert = switchAlert(id)
        TestConfirm.present(alert, kind: "profile-switch", window: Windows.window(of: browser ?? Windows.current) ?? Links.window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.switchTo(id)
        }
    }

    /// The switch confirmation's words and buttons (the bench draws it too).
    func switchAlert(_ id: UUID?) -> NSAlert {
        let name = self.name(id)
        let alert = NSAlert()
        alert.messageText = "Switch to “\(name)”?"
        alert.informativeText = "Copper restarts in \(name). Tabs and settings stay; sites start signed out."
        alert.addButton(withTitle: "Restart in \(name)")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    /// The delete confirmation's words and buttons.
    func deleteAlert(_ profile: BrowserProfiles.Profile) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Delete “\(profile.name)”?"
        alert.informativeText = "Its cookies, saved passwords, passkeys and history are deleted from this Mac. Tabs, spaces and settings stay. This can't be undone."
        alert.addButton(withTitle: "Delete Profile")
        alert.addButton(withTitle: "Cancel")
        return alert
    }

    // MARK: deleting

    /// Asks, then deletes a profile that is neither Main nor running.
    func askDelete(_ id: UUID, in browser: Browser? = nil) {
        guard id != BrowserProfiles.activeID, let profile = registry.profile(id) else { return }
        let alert = deleteAlert(profile)
        TestConfirm.present(alert, kind: "profile-delete", window: Windows.window(of: browser ?? Windows.current) ?? Links.window) { [weak self] response in
            guard response == .alertFirstButtonReturn else { return }
            self?.delete(id) { _ in }
        }
    }

    /// Deletes a profile: its WebKit stores, its extensions' storage, its
    /// keychain items, its folder, and its line in the registry — in that
    /// order, so a profile whose data could not all go stays listed.
    func delete(_ id: UUID, done: @escaping ([String: Any]) -> Void) {
        guard id != BrowserProfiles.activeID else { return done(["error": "that profile is running; switch away first"]) }
        guard registry.profile(id) != nil else { return done(["error": "no such profile"]) }
        BrowserProfiles.Erase.all(id, in: root) { [weak self] report in
            guard let self else { return }
            var report = report
            if report["error"] == nil {
                var next = self.registry
                next.profiles.removeAll { $0.id == id }
                if next.active == id { next.active = BrowserProfiles.activeID }
                self.save(next)
                report["deleted"] = id.uuidString
            }
            self.lastDelete = report
            done(report)
        }
    }

    var describeLastDelete: [String: Any] { lastDelete }
}

// MARK: - relaunching into another profile

extension BrowserProfiles {
    enum Relaunch {
        /// Where the waiter writes what it did.
        static var log: URL { Store.folder.appendingPathComponent("logs", isDirectory: true).appendingPathComponent("profiles.log") }

        /// Writes the session and the choice, starts a waiter that opens this
        /// Copper again once this process has gone (in the same world, on the
        /// same port, headless if this run was), and quits.
        @MainActor static func go(into id: UUID?, registry: Registry, failed: @escaping (String) -> Void) {
            // The windows' rows first, synchronously; the main window's session
            // is written by `applicationWillTerminate` on the way out, before
            // the waiter (which waits for this pid to be gone) opens the next.
            // SessionGuard never lets an empty list overwrite it.
            Windows.flush()
            Store.flush()

            var next = registry
            next.active = id
            BrowserProfiles.write(next, in: Store.folder)
            Store.flush()

            try? FileManager.default.createDirectory(at: log.deletingLastPathComponent(), withIntermediateDirectories: true)
            let waiter = Process()
            waiter.executableURL = URL(fileURLWithPath: "/bin/sh")
            waiter.arguments = [
                "-c", script, "copper-profile-waiter", String(ProcessInfo.processInfo.processIdentifier),
                Bundle.main.bundleURL.path, CommandLine.arguments.contains("--headless") ? "1" : "0",
                Headless.on ? "1" : "0", log.path, Updates.launchdJob() ?? "",
            ]
            waiter.standardInput = FileHandle.nullDevice
            waiter.standardOutput = FileHandle.nullDevice
            waiter.standardError = FileHandle.nullDevice
            do {
                try waiter.run()
            } catch {
                // Nothing can bring Copper back: stay, in the profile running.
                var back = next
                back.active = BrowserProfiles.activeID
                BrowserProfiles.write(back, in: Store.folder)
                failed("Couldn't restart Copper: \(error.localizedDescription)")
                return
            }
            Windows.current.announce("Restarting in \(registry.name(id))")
            // A beat, so a bench or CLI answer leaves before the process does.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { NSApp.terminate(nil) }
        }

        /// Waits for the old pid to exit and LaunchServices to let it go,
        /// then `open -n` the same app with the same test world and ports. A
        /// launchd job is restarted by launchd; kicked if it was not.
        static let script = #"""
        set -u
        pid=$1 app=$2 headless=$3 background=$4 log=$5
        job=${6:-}
        note() { printf '%s copper-profile: %s\n' "$(/bin/date -u '+%Y-%m-%dT%H:%M:%SZ')" "$*" >> "$log"; }
        note "waiter for pid $pid: $app${job:+ (launchd job $job)}"
        ticks=0
        while /bin/kill -0 "$pid" 2>/dev/null; do
            if [ "$ticks" -ge 600 ]; then note "pid $pid did not quit within 60 s"; exit 0; fi
            /bin/sleep 0.1
            ticks=$((ticks + 1))
        done
        note "old pid $pid exited"
        if [ -n "$job" ]; then
            /bin/sleep 3
            uid=$(/usr/bin/id -u)
            for domain in "gui/$uid" "user/$uid"; do
                if /bin/launchctl print "$domain/$job" >/dev/null 2>&1; then
                    /bin/launchctl kickstart "$domain/$job" >/dev/null 2>&1
                    note "kickstarted $domain/$job"
                    exit 0
                fi
            done
            note "launchd job $job not found"
            exit 0
        fi
        ticks=0
        while /usr/bin/lsappinfo find "pid=$pid" 2>/dev/null | /usr/bin/grep -q .; do
            [ "$ticks" -ge 100 ] && break
            /bin/sleep 0.1
            ticks=$((ticks + 1))
        done
        /bin/sleep 0.5
        set -- /usr/bin/open -n
        [ "$background" = 1 ] && set -- "$@" -g
        for key in SEARCH_PROBE SEARCH_PROBE_KEYCHAIN SEARCH_MCP_PORT SEARCH_MEASURE SEARCH_HEADLESS SEARCH_HEADLESS_SIZE \
                   SEARCH_HEADLESS_WINDOW SEARCH_HEADLESS_DEBUG COPPER_AGENT_PORT COPPER_MAIN_WORLD COPPER_MAIN_WORLD_PORT; do
            eval "isset=\${$key+x} value=\${$key-}"
            [ "$isset" = x ] && set -- "$@" --env "$key=$value"
        done
        set -- "$@" "$app"
        [ "$headless" = 1 ] && set -- "$@" --args --headless
        note "opening: $*"
        attempt=1
        while :; do
            if "$@" </dev/null >/dev/null 2>&1; then note "opened"; exit 0; fi
            [ "$attempt" -ge 3 ] && { note "open failed"; exit 0; }
            /bin/sleep "$attempt"
            attempt=$((attempt + 1))
        done
        """#
    }
}

// MARK: - deleting a profile's data

extension BrowserProfiles {
    enum Erase {
        /// The WebKit container's folder of extension storage, where
        /// `WKWebExtensionController.Configuration(identifier:)` keeps it.
        static var extensionFolder: URL? {
            guard let bundle = Bundle.main.bundleIdentifier else { return nil }
            return FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/WebKit/\(bundle)/WebExtensions", isDirectory: true)
        }

        @MainActor static func all(_ id: UUID, in root: URL, done: @escaping @MainActor ([String: Any]) -> Void) {
            let world = Store.world
            WKWebsiteDataStore.fetchAllDataStoreIdentifiers { ids in
                let mine = ids.filter { BrowserProfiles.owns($0, profile: id, world: world) }
                var failures: [String] = []
                let group = DispatchGroup()
                for store in mine {
                    group.enter()
                    WKWebsiteDataStore.remove(forIdentifier: store) { error in
                        if let error { failures.append("\(store.uuidString): \(error.localizedDescription)") }
                        group.leave()
                    }
                }
                group.notify(queue: .main) {
                    MainActor.assumeIsolated {
                        var report: [String: Any] = ["stores": mine.map(\.uuidString)]
                        report["extensionStorage"] = extensionStorage(id, world: world)
                        report["keychain"] = keychain(id)
                        let folder = BrowserProfiles.folder(for: id, in: root)
                        do {
                            if FileManager.default.fileExists(atPath: folder.path) { try FileManager.default.removeItem(at: folder) }
                            report["folder"] = folder.path
                        } catch {
                            failures.append("folder: \(error.localizedDescription)")
                        }
                        for key in Store.settings.dictionaryRepresentation().keys where key.hasPrefix("profile.\(id.uuidString).") {
                            Store.settings.removeObject(forKey: key)
                        }
                        if !failures.isEmpty { report["error"] = failures.joined(separator: "; ") }
                        done(report)
                    }
                }
            }
        }

        /// Its extensions' storage folders, gone; their names.
        static func extensionStorage(_ id: UUID, world: String?) -> [String] {
            guard let base = extensionFolder,
                  let names = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return [] }
            var removed: [String] = []
            for name in names {
                guard let store = UUID(uuidString: name), BrowserProfiles.owns(store, profile: id, world: world) else { continue }
                if (try? FileManager.default.removeItem(at: base.appendingPathComponent(name))) != nil { removed.append(name) }
            }
            return removed
        }

        /// Its passwords (every drawer), passkeys and two-step codes. A probe
        /// world's stand-in file went with the folder, and the keychain is
        /// never touched there.
        static func keychain(_ id: UUID) -> [String: Any] {
            guard !ProbeKeychain.active else { return ["probe": true] }
            let label = BrowserProfiles.label(Vault.baseLabel, profile: id)
            var out: CFTypeRef?
            let status = CopperKeychain.copyMatching([
                kSecClass as String: kSecClassInternetPassword,
                kSecReturnAttributes as String: true,
                kSecMatchLimit as String: kSecMatchLimitAll,
            ], &out)
            var labels = Set<String>()
            if status == errSecSuccess, let rows = out as? [[String: Any]] {
                for row in rows {
                    guard let itemLabel = row[kSecAttrLabel as String] as? String,
                          itemLabel == label || itemLabel.hasPrefix(label + " · ") else { continue }
                    labels.insert(itemLabel)
                }
            }
            for itemLabel in labels {
                CopperKeychain.delete([kSecClass as String: kSecClassInternetPassword, kSecAttrLabel as String: itemLabel])
            }
            for base in [PasskeyStore.baseService, KeychainCodes.baseService] {
                CopperKeychain.delete([kSecClass as String: kSecClassGenericPassword,
                                       kSecAttrService as String: BrowserProfiles.service(base, profile: id)])
            }
            return ["drawers": labels.count]
        }
    }
}
