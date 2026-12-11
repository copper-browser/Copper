import Foundation
import Testing
@testable import Search

// Fork (browser-profiles): whole-browser profiles — Fork/BrowserProfiles.swift.
// Only the pure parts: nothing here reads `BrowserProfiles.launched`, which
// would read the test process's own data folder.

private let someone = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!
private let other = UUID(uuidString: "AAAAAAAA-BBBB-4CCC-8DDD-EEEEEEEEEEEE")!

@Test("A profile's store ids are fixed: the same profile, the same stores, every launch")
func browserProfileGoldenStoreIDs() {
    #expect(String(format: "%012llX", BrowserProfiles.tag(someone, world: nil)) == "8D778A147A3C")
    #expect(BrowserProfiles.storeID(.websites, profile: someone, world: nil).uuidString == "B0000001-0000-4000-8000-8D778A147A3C")
    #expect(BrowserProfiles.storeID(.extensions, profile: someone, world: nil).uuidString == "B0000002-0000-4000-8000-8D778A147A3C")
    #expect(BrowserProfiles.storeID(.addons, profile: someone, world: nil).uuidString == "B0000003-0000-4000-8000-8D778A147A3C")
    // A world salts it: a probe never opens the stores of the browser in use.
    #expect(BrowserProfiles.storeID(.websites, profile: someone, world: "dev").uuidString == "B0000001-0000-4000-8000-CAAEDC6D1B95")
    #expect(BrowserProfiles.storeID(.websites, profile: someone, world: "probe-a").uuidString == "B0000001-0000-4000-8000-9D07908BDF70")
    // A space profile inside it: its own jar and extensions' storage.
    #expect(BrowserProfiles.spaceStoreID(name: "Work", kind: 0xC0FF_EE00, profile: someone, world: nil).uuidString == "B7D899A0-EE00-4000-8000-8D778A147A3C")
    #expect(BrowserProfiles.spaceStoreID(name: "Work", kind: 0xC0FF_EE01, profile: someone, world: nil).uuidString == "B7D899A0-EE01-4000-8000-8D778A147A3C")
}

@Test("Every store a profile has is different from every other profile's and Main's")
func browserProfileStoresDistinct() {
    var seen = Set<UUID>()
    for profile in [someone, other] {
        for kind in BrowserProfiles.Kind.allCases { seen.insert(BrowserProfiles.storeID(kind, profile: profile, world: nil)) }
        for name in ["Work", "Home", "Personal"] {
            for kind: UInt32 in [0xC0FF_EE00, 0xC0FF_EE01] {
                seen.insert(BrowserProfiles.spaceStoreID(name: name, kind: kind, profile: profile, world: nil))
            }
        }
    }
    #expect(seen.count == 2 * (3 + 3 * 2))
    // Main's own: the space jars (C0FFEE…), the probe store (5E4C…), the
    // addon jar (AD0A…) — never B…, never owned by a profile.
    let mains = ["C0FFEE00-1234-4000-8000-000000000001", "5E4C0001-0000-4000-8000-0123456789AB", "AD0A0000-0000-4000-8000-000000000003"]
    for text in mains {
        let id = UUID(uuidString: text)!
        #expect(!seen.contains(id))
        #expect(!BrowserProfiles.owns(id, profile: someone, world: nil))
    }
}

@Test("A profile owns its stores only: not another profile's, nor another world's")
func browserProfileOwns() {
    for kind in BrowserProfiles.Kind.allCases {
        let id = BrowserProfiles.storeID(kind, profile: someone, world: "dev")
        #expect(BrowserProfiles.owns(id, profile: someone, world: "dev"))
        #expect(!BrowserProfiles.owns(id, profile: other, world: "dev"))
        #expect(!BrowserProfiles.owns(id, profile: someone, world: nil))
    }
    let jar = BrowserProfiles.spaceStoreID(name: "Work", kind: 0xC0FF_EE00, profile: other, world: nil)
    #expect(BrowserProfiles.owns(jar, profile: other, world: nil))
    #expect(!BrowserProfiles.owns(jar, profile: someone, world: nil))
    // Lower-case text of the same id is still the same id.
    #expect(BrowserProfiles.owns(UUID(uuidString: jar.uuidString.lowercased())!, profile: other, world: nil))
}

@Test("Main keeps every label, service, domain, key and path it always had")
func browserProfileMainUnchanged() {
    let root = URL(fileURLWithPath: "/tmp/copper-world", isDirectory: true)
    #expect(BrowserProfiles.label("Copper", profile: nil) == "Copper")
    #expect(BrowserProfiles.label("Copper (dev)", profile: nil) == "Copper (dev)")
    #expect(BrowserProfiles.service("Copper Passkeys", profile: nil) == "Copper Passkeys")
    #expect(BrowserProfiles.securityDomain(drawer: nil, profile: nil) == nil)
    #expect(BrowserProfiles.securityDomain(drawer: "Work", profile: nil) == "Work")
    #expect(BrowserProfiles.key("onepassword.account", profile: nil) == "onepassword.account")
    #expect(BrowserProfiles.folder(for: nil, in: root) == root)
    #expect(BrowserProfiles.file("history.json", profile: nil, in: root) == root.appendingPathComponent("history.json"))
    for domain in ["history", "spaces", "tabs", "settings", "bookmarks", "canvas", "extensions"] {
        #expect(BrowserProfiles.syncs(domain, profile: nil))
    }
}

@Test("Another profile's labels, services, domains, keys and files carry its id")
func browserProfileSalted() {
    let root = URL(fileURLWithPath: "/tmp/copper-world", isDirectory: true)
    let id = someone.uuidString
    #expect(BrowserProfiles.label("Copper", profile: someone) == "Copper [\(id)]")
    #expect(BrowserProfiles.service("Copper Codes (dev)", profile: someone) == "Copper Codes (dev) [\(id)]")
    #expect(BrowserProfiles.securityDomain(drawer: nil, profile: someone) == "copper-profile/\(id)")
    #expect(BrowserProfiles.securityDomain(drawer: "Work", profile: someone) == "copper-profile/\(id)/Work")
    #expect(BrowserProfiles.key("onepassword.account", profile: someone) == "profile.\(id).onepassword.account")
    #expect(BrowserProfiles.folder(for: someone, in: root).path == "/tmp/copper-world/Profiles/\(id)")
    #expect(BrowserProfiles.file("history.json", profile: someone, in: root).path == "/tmp/copper-world/Profiles/\(id)/history.json")
    // Its label is still Copper's to the keychain sweep, and never Main's own.
    #expect(Vault.isOurs(BrowserProfiles.label(Vault.baseLabel, profile: someone)))
    #expect(Vault.isOurs(BrowserProfiles.label(Vault.baseLabel, profile: someone) + " · Work"))
    #expect(BrowserProfiles.label("Copper", profile: someone) != BrowserProfiles.label("Copper", profile: other))
    // History follows Main alone; the rest is shared.
    #expect(!BrowserProfiles.syncs("history", profile: someone))
    for domain in ["spaces", "tabs", "settings", "bookmarks", "canvas", "extensions"] {
        #expect(BrowserProfiles.syncs(domain, profile: someone))
    }
}

@Test("Names: trimmed, not empty, not too long, not taken (any case), Main's too")
func browserProfileNames() {
    let registry = BrowserProfiles.Registry(profiles: [.init(id: someone, name: "Work", created: Date(timeIntervalSince1970: 0))])
    #expect(BrowserProfiles.check("  Personal ", in: registry) == .success("Personal"))
    #expect(BrowserProfiles.check("   ", in: registry) == .failure(.empty))
    #expect(BrowserProfiles.check(String(repeating: "x", count: 41), in: registry) == .failure(.tooLong))
    #expect(BrowserProfiles.check(String(repeating: "x", count: 40), in: registry) == .success(String(repeating: "x", count: 40)))
    #expect(BrowserProfiles.check("work", in: registry) == .failure(.taken("Work")))
    #expect(BrowserProfiles.check("MAIN", in: registry) == .failure(.taken("Main")))
    // Renaming a profile to itself in another case is fine; to another's name is not.
    #expect(BrowserProfiles.check("WORK", in: registry, renaming: .some(someone)) == .success("WORK"))
    #expect(BrowserProfiles.check("Work", in: registry, renaming: .some(nil)) == .failure(.taken("Work")))
    #expect(BrowserProfiles.check("main", in: registry, renaming: .some(nil)) == .success("main"))
    // Main renamed: its new name is taken, and "main" still finds it.
    var renamed = registry
    renamed.main = "Home"
    #expect(BrowserProfiles.check("home", in: renamed) == .failure(.taken("Home")))
    #expect(BrowserProfiles.find("Home", in: renamed) == .some(nil))
    #expect(BrowserProfiles.find("main", in: renamed) == .some(nil))
    #expect(BrowserProfiles.find("WORK", in: renamed) == .some(someone))
    #expect(BrowserProfiles.find(someone.uuidString, in: renamed) == .some(someone))
    #expect(BrowserProfiles.find(other.uuidString, in: renamed) == .none)
    #expect(BrowserProfiles.find("Nobody", in: renamed) == .none)
    #expect(renamed.name(nil) == "Home" && renamed.name(someone) == "Work")
    // A profile that is gone reads as Main.
    #expect(registry.name(other) == "Main" && registry.profile(other) == nil)
}

@Test("The registry: none is Main alone; written and read back; unknown fields ignored")
func browserProfileRegistryRoundTrip() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("copper-profiles-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    #expect(BrowserProfiles.read(in: root) == BrowserProfiles.Registry())

    let made = Date(timeIntervalSince1970: 1_800_000_000)
    let registry = BrowserProfiles.Registry(active: someone, profiles: [
        .init(id: someone, name: "Work", created: made),
        .init(id: other, name: "Personal", created: made.addingTimeInterval(60)),
    ], main: "Home")
    BrowserProfiles.write(registry, in: root)
    #expect(BrowserProfiles.read(in: root) == registry)
    // Each profile's folder says what it is.
    let note = BrowserProfiles.folder(for: someone, in: root).appendingPathComponent(BrowserProfiles.metaName)
    #expect(FileManager.default.fileExists(atPath: note.path))

    let older = #"{"active":null,"profiles":[{"id":"\#(someone.uuidString)","name":"Work","created":"2027-01-15T08:00:00Z","colour":"blue"}],"future":1}"#
    try Data(older.utf8).write(to: root.appendingPathComponent(BrowserProfiles.registryName))
    let read = BrowserProfiles.read(in: root)
    #expect(read.active == nil && read.profiles.map(\.name) == ["Work"] && read.main == nil)
}

@Test("A registry that won't read is set aside and put back from the folders, in Main")
func browserProfileRegistryRecovers() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("copper-profiles-\(UUID().uuidString)", isDirectory: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let made = Date(timeIntervalSince1970: 1_800_000_000)
    BrowserProfiles.write(.init(active: other, profiles: [
        .init(id: other, name: "Personal", created: made.addingTimeInterval(60)),
        .init(id: someone, name: "Work", created: made),
    ]), in: root)
    try Data("{ not json".utf8).write(to: root.appendingPathComponent(BrowserProfiles.registryName))
    // A stray folder that says nothing is not a profile.
    try FileManager.default.createDirectory(at: root.appendingPathComponent("Profiles/not-a-uuid"), withIntermediateDirectories: true)
    let read = BrowserProfiles.read(in: root)
    #expect(read.active == nil)
    #expect(read.profiles.map(\.name) == ["Work", "Personal"]) // oldest first
    // The bad file was moved aside, not lost.
    let names = try FileManager.default.contentsOfDirectory(atPath: root.path)
    #expect(!names.contains(BrowserProfiles.registryName))
    #expect(names.contains { $0.hasPrefix("profiles.unreadable-") })
}

@Test("What is whose: no file is both a profile's own and shared")
func browserProfileClassification() {
    #expect(Set(BrowserProfiles.perProfile).isDisjoint(with: BrowserProfiles.shared))
    for own in ["history.json", "downloads.json", "probe-keychain.json", "bitwarden", "1password"] {
        #expect(BrowserProfiles.perProfile.contains(own))
    }
    for kept in ["session.json", "bookmarks.json", "cloud.json", "intelligence.json", "Extensions", "profiles.json"] {
        #expect(BrowserProfiles.shared.contains(kept))
    }
}

@Test("The relaunch waiter is a script /bin/sh reads")
func browserProfileWaiterParses() throws {
    let sh = Process()
    sh.executableURL = URL(fileURLWithPath: "/bin/sh")
    sh.arguments = ["-n", "-c", BrowserProfiles.Relaunch.script]
    let errors = Pipe()
    sh.standardError = errors
    try sh.run()
    sh.waitUntilExit()
    let said = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    #expect(sh.terminationStatus == 0, "\(said)")
}

@Test("The waiter waits out the old process, and opens nothing for a launchd job that is gone")
func browserProfileWaiterLogs() throws {
    // A pid that has gone (a finished child's), a launchd job that is not
    // there: it waits for nothing, finds no job, writes both and stops.
    let done = Process()
    done.executableURL = URL(fileURLWithPath: "/usr/bin/true")
    try done.run()
    done.waitUntilExit()
    let log = FileManager.default.temporaryDirectory.appendingPathComponent("copper-profile-\(UUID().uuidString).log")
    defer { try? FileManager.default.removeItem(at: log) }
    let sh = Process()
    sh.executableURL = URL(fileURLWithPath: "/bin/sh")
    sh.arguments = ["-c", BrowserProfiles.Relaunch.script, "waiter", String(done.processIdentifier), "/nonexistent/Copper.app", "0", "0", log.path,
                    "com.example.copper-profiles-test.\(UUID().uuidString)"]
    try sh.run()
    sh.waitUntilExit()
    let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    #expect(text.contains("old pid \(done.processIdentifier) exited"))
    #expect(text.contains("not found"))
    #expect(!text.contains("opening"))
}
