import Foundation
import WebKit

// Where everything this browser keeps is kept.
//
// One place, and one rule: a run started for testing never touches the folder
// or the settings of the browser somebody is actually using. Sharing them once
// cost a person their pinned tabs, which is not a mistake worth being able to
// make twice.

enum Store {
    /// A run is a test run if it says so, or if it is being run straight out
    /// of the build folder rather than from an installed app. The second half
    /// is not belt and braces: a development build launched from a terminal
    /// once wrote over somebody's real session, and asking a person to
    /// remember a flag is not a safeguard.
    /// Fork (perf): worked out once — the environment, the bundle and the
    /// path don't change while the app runs, and reading the environment
    /// builds a fresh dictionary of it each time (twice per tab restored).
    static let testing: Bool = {
        if ProcessInfo.processInfo.environment["SEARCH_PROBE"] != nil { return true }
        // Fork: only a release is the browser somebody uses. A development
        // build (Fork.devBundle) or any other copy is a test run however it
        // was started, so it never opens the installed Copper's folder.
        if Bundle.main.bundleIdentifier != Fork.bundle { return true }
        return Bundle.main.executablePath?.contains("/.build/") == true
    }()

    /// Which test world a test run lives in. SEARCH_PROBE=1, or a run from
    /// the build folder, is the test world, "Copper (test)". SEARCH_PROBE=
    /// <name> is a world of its own, "Copper (<name>)", with settings and
    /// WebKit stores of its own: two sessions testing at once, or a
    /// measurement that needs a browser nobody has installed anything in,
    /// never borrow each other's. Nil for the browser somebody is using.
    static let world: String? = {
        guard testing else { return nil }
        let asked = (ProcessInfo.processInfo.environment["SEARCH_PROBE"] ?? "").lowercased()
            .filter { ($0.isASCII && ($0.isLetter || $0.isNumber)) || $0 == "-" }
        // Fork: a development build started without a world (a double-click,
        // a plain `open`) gets one of its own, "Copper (dev)".
        if asked.isEmpty, Bundle.main.bundleIdentifier == Fork.devBundle { return "dev" }
        return asked.isEmpty || asked == "1" || asked == "test" ? "test" : asked
    }()

    /// A test run there to be weighed and timed rather than driven
    /// (SEARCH_MEASURE beside SEARCH_PROBE). It keeps what the shipped
    /// browser does where test runs otherwise differ — hidden pages slowed
    /// the way WebKit slows them, App Nap left to macOS — so what gets
    /// measured is what people get.
    static let measuring: Bool = testing && ProcessInfo.processInfo.environment["SEARCH_MEASURE"] != nil

    /// Cookies, sign-ins, caches. WebKit keeps its default store per bundle,
    /// not per folder, so a test run got every site already signed in — and
    /// "sign out of everything" in a test run signed the real browser out.
    /// A test run gets a store of its own, under a fixed name so it persists
    /// between probes the way the real one does. Wiping the test store is
    /// then as safe as wiping its folder.
    static var websites: WKWebsiteDataStore {
        if let profile = Spaces.profileStore { return profile }
        return sharedWebsites
    }

    /// The jar of every space without a profile, whatever is being built.
    /// (Fork: ardia profiles — the Shared extensions' pages use it.)
    static let sharedWebsites: WKWebsiteDataStore = {
        if let id = BrowserProfiles.store(.websites) { return WKWebsiteDataStore(forIdentifier: id) } // Fork (browser-profiles): another profile's own
        guard testing, !ownContainer else { return .default() }
        return WKWebsiteDataStore(forIdentifier: probeStore(1))
    }()

    /// A test copy of the app under a bundle id of its own has a WebKit
    /// container of its own too, so it can use WebKit's default store and
    /// extension configuration — the ones the real browser uses, which
    /// differ from stores made by identifier in how long extension workers
    /// are let live.
    static var ownContainer: Bool {
        // Fork: every development build shares Fork.devBundle's container, so
        // its worlds keep stores of their own inside it, as Copper's do.
        let id = Bundle.main.bundleIdentifier ?? ""
        return id != Fork.bundle && id != Fork.devBundle
    }

    /// The fixed identifiers of a test world's WebKit stores: 1 for websites,
    /// 2 for extensions. The test world's are 5E4C0000-0000-4000-8000-00000000000k,
    /// the ones fresh.sh wipes; a named world puts a hash of its name (FNV-1a,
    /// 32 bits) in place of the second and third groups of zeros, so each
    /// keeps its own from one run to the next.
    static func probeStore(_ kind: UInt32) -> UUID {
        var hash: UInt32 = 0
        if let world, world != "test" {
            hash = 2_166_136_261
            for byte in world.utf8 { hash = (hash ^ UInt32(byte)) &* 16_777_619 }
        }
        let text = String(format: "5E4C%04X-%04X-4000-8000-%012X", hash >> 16, hash & 0xFFFF, kind)
        return UUID(uuidString: text)!
    }

    /// The session, the pins, the history, what is hidden on each site:
    /// "Copper", or "Copper (<world>)" for a test world.
    static let folder: URL = {
        let support = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent(world.map { "\(Fork.name) (\($0))" } ?? Fork.name, isDirectory: true)
    }()

    static func file(_ name: String) -> URL {
        folder.appendingPathComponent(name)
    }

    /// Serial background queue for atomic JSON state writes. Drained at quit
    /// (`flush`) so nothing queued is dropped on termination.
    static let writer = DispatchQueue(label: "copper.store.write", qos: .utility)

    /// Atomic file write, creating parent directories. When `mode` is set
    /// (e.g. `0o600`), writes to a sibling temp file with those permissions
    /// from byte zero and renames it into place so secrets are never readable
    /// even briefly.
    @discardableResult
    static func writeAtomically(_ data: Data, to file: URL, mode: Int? = nil) -> Bool {
        let dir = file.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        guard let mode else { return (try? data.write(to: file, options: .atomic)) != nil }
        let temp = dir.appendingPathComponent(".\(file.lastPathComponent).\(UUID().uuidString).tmp")
        guard FileManager.default.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: mode]) else { return false }
        if Darwin.rename(temp.path, file.path) != 0 {
            try? FileManager.default.removeItem(at: temp)
            return false
        }
        return true
    }

    /// Encode `value` and write it atomically off the main thread (or synchronously
    /// when `sync` is true). Pass `mode: 0o600` for browsing/credential data.
    static func writeJSON<T: Encodable & Sendable>(
        _ value: T,
        to file: URL,
        mode: Int? = nil,
        sync: Bool = false,
        configure: (@Sendable (JSONEncoder) -> Void)? = nil
    ) {
        let work = {
            let encoder = JSONEncoder()
            configure?(encoder)
            guard let data = try? encoder.encode(value) else { return }
            writeAtomically(data, to: file, mode: mode)
        }
        if sync { writer.sync(execute: work) } else { writer.async(execute: work) }
    }

    /// Read and decode a JSON file; returns nil if absent or unreadable.
    /// Pass `quarantine: true` to set an unreadable file aside.
    static func readJSON<T: Decodable>(
        _ type: T.Type,
        from file: URL,
        quarantine: Bool = false,
        configure: ((JSONDecoder) -> Void)? = nil
    ) -> T? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        let decoder = JSONDecoder()
        configure?(decoder)
        guard let value = try? decoder.decode(type, from: data) else {
            if quarantine { Self.quarantine(file) }
            return nil
        }
        return value
    }

    /// Wait for any pending background writes before the process exits.
    static func flush() { writer.sync {} }

    /// A file that didn't decode is set aside rather than overwritten the
    /// next time something is saved over it — bookmarks, history and a
    /// session are the kind of thing nobody wants to lose to a bad read with
    /// no trace of what was there. Failing to move it is fine: the read
    /// already came back empty either way, and there's nothing further to
    /// do about a folder that won't take a rename.
    static func quarantine(_ file: URL) {
        guard FileManager.default.fileExists(atPath: file.path) else { return }
        let stamp = Int(Date().timeIntervalSince1970)
        let aside = file.deletingLastPathComponent()
            .appendingPathComponent("\(file.deletingPathExtension().lastPathComponent).unreadable-\(stamp).json")
        try? FileManager.default.moveItem(at: file, to: aside)
    }

    /// Settings live apart too: a test that changes what the tabs wear or
    /// where the tabs go must not change yours.
    static let settings: UserDefaults = {
        guard testing else { return .standard }
        let name = world == "test" ? "" : ".\(world ?? "")"
        let suite = "com.collinrijock.copper.test" + name
        adopt(suite, from: "com.officecommun.search.test" + name)
        return UserDefaults(suiteName: suite) ?? .standard
    }()

    /// Test worlds kept their settings under upstream's suite name until
    /// November 2026 (the dev app's world among them). They move to the new
    /// name, where anything already set there (a `defaults write` before
    /// launch) wins, and the old domain goes, so ./fresh.sh's wipe sticks.
    static func adopt(_ suite: String, from old: String) {
        let defaults = UserDefaults.standard
        // A removed domain reads back as empty, not nil.
        guard let kept = defaults.persistentDomain(forName: old), !kept.isEmpty else { return }
        let set = defaults.persistentDomain(forName: suite) ?? [:]
        defaults.setPersistentDomain(kept.merging(set) { $1 }, forName: suite)
        defaults.removePersistentDomain(forName: old)
    }
}
