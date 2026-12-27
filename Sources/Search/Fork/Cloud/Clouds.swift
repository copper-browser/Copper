import Combine
import Foundation

// Several clouds at once. The main one (`Cloud.shared`) is what a single cloud
// always was: settings, bookmarks, history, open tabs, canvases, addons and
// pins are its alone. Every other cloud is a `CloudSync` of its own that syncs
// spaces and nothing else, and each space lives on exactly one of them — or on
// this Mac only. Where a space lives is this Mac's to know (`cloud-homes.json`);
// the documents on the clouds are what they were, so older Coppers read them.
//
// With one cloud and no homes written down there is no scope at all, and the
// sync engine runs exactly as it did before.
//
// Three rules keep a space from being lost between two clouds:
//   - it leaves the old cloud only once the new one has it (`released`);
//   - a space on a cloud that lives elsewhere here is that cloud's own: sent
//     back as it was, never applied (`CloudScope.sent`, `received`);
//   - a cloud's document never goes out without a space in it.

/// What one cloud's spaces document speaks for on this Mac.
struct CloudScope: Equatable {
    /// Spaces here that live on this cloud.
    var mine: Set<UUID>
    /// Spaces that live somewhere else, here or not.
    var others: Set<UUID>
    /// Of `others`: moved off this cloud by hand, and safe where they went.
    var released: Set<UUID> = []
    /// Pins belong to no space: the main cloud carries them.
    var pins: Bool

    /// Whether a kept tab's key (`space|section|…`) is this cloud's business.
    func speaks(for key: String) -> Bool {
        let bits = key.split(separator: "|", maxSplits: 2)
        if bits.count > 1, bits[1] == "pin" { return pins }
        return bits.first.flatMap { UUID(uuidString: String($0)) }.map { !others.contains($0) } ?? true
    }

    /// The part of the cloud's document this Mac takes.
    func received(_ doc: CloudDocs.Spaces) -> CloudDocs.Spaces {
        var out = doc
        func takes(_ tab: CloudDocs.KeptTab) -> Bool { tab.pinned ? pins : !others.contains(tab.space) }
        out.spaces.removeAll { others.contains($0.id) }
        out.tabs = doc.tabs.filter(takes)
        out.extra = pins ? doc.extra : nil
        let elsewhere = CloudScope.folders(of: doc, onlyIn: others)
        out.groups?.removeAll { elsewhere.contains($0.id) }
        return out
    }

    /// This Mac's part (`live`, held to its hand edits as ever), with
    /// everything of the cloud's that lives elsewhere here left as it was.
    func sent(_ live: CloudDocs.Spaces, base: CloudDocs.Spaces?, keys: Set<String>, folders: Set<UUID>, deleted: Set<UUID> = []) -> CloudDocs.Spaces {
        guard var base else { return live }
        var doc = live
        // Not here and not gone by hand: another cloud's, or lost. It stays.
        let gone = released.union(deleted.subtracting(others)).union(live.spaces.map(\.id))
        doc.spaces = CloudScope.seated(live.spaces, among: base.spaces, keeping: Set(base.spaces.map(\.id)).subtracting(gone))
        guard let first = doc.spaces.first?.id else { return base }
        // A pin is filed under a space it doesn't belong to; that space going
        // must not take the pin along.
        let alive = Set(doc.spaces.map(\.id))
        for i in base.tabs.indices where base.tabs[i].pinned && !alive.contains(base.tabs[i].space) { base.tabs[i].space = first }
        for i in (base.extra ?? []).indices where !alive.contains(base.extra![i].space) { base.extra![i].space = first }
        return CloudMerge.intended(doc, base: base, tabs: keys.filter(speaks), folders: folders.union(CloudScope.folders(of: base, onlyIn: released)), spaces: gone)
    }

    /// `list` in the places of `all` that aren't `keeping`'s, the rest after:
    /// one cloud's order never moves another's spaces.
    static func seated(_ list: [Space], among all: [Space], keeping: Set<UUID>) -> [Space] {
        var next = list[...]
        let out = all.compactMap { keeping.contains($0.id) ? $0 : next.popFirst() }
        return out + next
    }

    /// The folders of a document whose tabs, and whose own place, are all in `spaces`.
    static func folders(of doc: CloudDocs.Spaces, onlyIn spaces: Set<UUID>) -> Set<UUID> {
        guard let folders = doc.groups, !spaces.isEmpty else { return [] }
        var at: [UUID: Set<UUID>] = [:]
        for tab in doc.tabs + (doc.extra ?? []) { if let g = tab.group { at[g, default: []].insert(tab.space) } }
        return Set(folders.filter { folder in
            let places = at[folder.id, default: []].union(folder.space.map { [$0] } ?? [])
            return !places.isEmpty && places.isSubset(of: spaces)
        }.map(\.id))
    }
}

@MainActor
final class Clouds: ObservableObject {
    static let shared = Clouds()

    /// The home of a space that syncs nowhere.
    nonisolated static let thisMac = UUID(uuidString: "00000000-0000-0000-0000-000000000000")!

    /// The clouds beside the main one.
    @Published private(set) var others: [CloudSync] = []
    /// Where each space lives: an account's id, or `thisMac`.
    @Published private(set) var homes: [UUID: UUID] = [:]
    /// Moved by hand and still to go from the cloud named.
    private(set) var leaving: [UUID: UUID] = [:]
    /// What each account was called, for when it is gone.
    private(set) var names: [UUID: String] = [:]

    private struct Saved: Codable {
        var clouds: [String] = []
        var homes: [UUID: UUID] = [:]
        var leaving: [UUID: UUID] = [:]
        var names: [UUID: String] = [:]
    }

    private static var file: URL { Store.file("cloud-homes.json") }

    private init() {
        guard let saved = Store.readJSON(Saved.self, from: Clouds.file, quarantine: true) else { return }
        homes = saved.homes
        leaving = saved.leaving
        names = saved.names
        others = saved.clouds.map { CloudSync(cloud: Cloud(slot: $0)) }
    }

    private func save() {
        Store.writeJSON(Saved(clouds: others.compactMap(\.cloud.slot), homes: homes, leaving: leaving, names: names), to: Clouds.file, mode: 0o600)
    }

    var all: [CloudSync] { [CloudSync.shared] + others }

    /// Signed in to that account, on whichever cloud.
    func sync(of account: UUID?) -> CloudSync? { account.flatMap { id in all.first { $0.cloud.account?.userId == id } } }

    /// Any cloud syncing spaces: iCloud sync then leaves them alone.
    var syncSpaces: Bool { all.contains { $0.active(.spaces) } }

    func start(for browser: Browser) { others.forEach { $0.start(for: browser) } }

    // MARK: - clouds

    /// Another cloud, linked to nothing yet. Kept once it signs in (`keep`).
    func draft() -> CloudSync { CloudSync(cloud: Cloud(slot: String(UUID().uuidString.prefix(8)).lowercased())) }

    /// A signed-in draft becomes one of the clouds, and its spaces arrive.
    func keep(_ sync: CloudSync, in browser: Browser) async throws {
        guard let account = sync.cloud.account else { return }
        if let have = self.sync(of: account.userId), have !== sync {
            drop(sync)
            throw Cloud.Failure(status: 0, code: "already_linked", message: "This Mac is already signed in to \(sync.name(account)) — pick another cloud or account")
        }
        if !others.contains(where: { $0 === sync }) { others.append(sync) }
        settleHomes()
        save()
        sync.start(for: browser)
        await sync.turnOn([.spaces])
    }

    /// Disconnect one of the others. Its spaces stay here until the person
    /// says where they go (`orphans`).
    func remove(_ sync: CloudSync) {
        settleHomes()
        others.removeAll { $0 === sync }
        drop(sync)
        save()
    }

    private func drop(_ sync: CloudSync) {
        sync.stop()
        sync.cloud.disconnect()
        Store.flush()
        for file in [sync.cloud.file, sync.stateFile] { try? FileManager.default.removeItem(at: file) }
    }

    // MARK: - homes

    /// What `sync`'s document speaks for, or nil: one cloud, all of it.
    func scope(for sync: CloudSync) -> CloudScope? {
        settleHomes()
        guard !others.isEmpty || !homes.isEmpty else { return nil }
        let me = sync.cloud.account?.userId
        let here = Set(Spaces.shared.all.map(\.id))
        let mine = here.filter { me != nil && homes[$0] == me }
        return CloudScope(mine: mine, others: here.union(homes.keys).filter { me == nil || homes[$0] != me },
                          released: Set(leaving.filter { $0.value == me && landed($0.key) }.keys), pins: sync.cloud.isMain)
    }

    /// Whether a space that moved is safe where it went.
    private func landed(_ space: UUID) -> Bool {
        homes[space] == Clouds.thisMac || sync(of: homes[space])?.spacesBase?.spaces.contains { $0.id == space } == true
    }

    /// With several clouds every space has a home written down — a new one
    /// the main cloud's — so that cloud going away doesn't hand its spaces to
    /// the next one. Back to one cloud holding everything: none again.
    private func settleHomes() {
        guard BrowserProfiles.syncs(CloudSync.Domain.spaces.rawValue) else { return }
        let before = (homes, names)
        for sync in all { if let account = sync.cloud.account { names[account.userId] = sync.name(account) } }
        let main = Cloud.shared.account?.userId
        if others.isEmpty, Spaces.shared.all.allSatisfy({ homes[$0.id] == nil || homes[$0.id] == main }) {
            homes = [:]
            leaving = [:]
        } else if let main {
            for space in Spaces.shared.all where homes[space.id] == nil { homes[space.id] = main }
        }
        if before != (homes, names) { save() }
    }

    /// Whether this space may leave where it lives: a cloud keeps one.
    func movable(_ space: UUID) -> Bool {
        guard let from = homes[space], sync(of: from) != nil else { return true }
        return Spaces.shared.all.contains { $0.id != space && homes[$0.id] == from }
    }

    /// By hand: this space lives on that account's cloud now, or on this Mac.
    @discardableResult
    func move(_ space: UUID, to home: UUID) -> Bool {
        settleHomes()
        let from = homes[space]
        guard from != home, movable(space), home == Clouds.thisMac || sync(of: home) != nil else { return from == home }
        homes[space] = home
        leaving[space] = from.flatMap { sync(of: $0) == nil ? nil : $0 }
        save()
        CloudLog.note("“\(Spaces.shared.all.first { $0.id == space }?.title ?? "Space")” lives on \(home == Clouds.thisMac ? "this Mac" : names[home] ?? "another cloud") now")
        // The new cloud first; `settled` sends the old one once it has it.
        Task { await (sync(of: home) ?? sync(of: from))?.push(.spaces) }
        return true
    }

    /// `sync`'s copy moved on: spaces it now has may leave their old cloud,
    /// and spaces that left it are done leaving.
    func settled(_ sync: CloudSync) {
        guard !leaving.isEmpty, let me = sync.cloud.account?.userId else { return }
        let has = Set(sync.spacesBase?.spaces.map(\.id) ?? [])
        let gone = leaving.filter { $0.value == me && !has.contains($0.key) }.keys
        for space in gone { leaving[space] = nil }
        if !gone.isEmpty { save() }
        for from in Set(leaving.filter { homes[$0.key] == me && has.contains($0.key) }.values) {
            if let old = self.sync(of: from) { Task { await old.push(.spaces) } }
        }
    }

    /// Before a cloud's document is merged here: a space new on it was moved
    /// there on another Mac (or its old cloud is gone from this one) and lives
    /// there now; one that went from it may have moved to another of this
    /// Mac's clouds, and then it isn't deleted, only somewhere else.
    func arriving(_ server: CloudDocs.Spaces, base: CloudDocs.Spaces?, on sync: CloudSync) async {
        settleHomes()
        guard !others.isEmpty || !homes.isEmpty, let me = sync.cloud.account?.userId else { return }
        let before = homes
        let had = Set(base?.spaces.map(\.id) ?? [])
        for space in server.spaces where homes[space.id] != me {
            let at = homes[space.id]
            guard at == nil || (base != nil && !had.contains(space.id)) || (at != Clouds.thisMac && self.sync(of: at) == nil) else { continue }
            homes[space.id] = me
            leaving[space.id] = nil
        }
        let lost = had.subtracting(server.spaces.map(\.id)).filter { homes[$0] == me }
        if !lost.isEmpty {
            for other in all where other !== sync && other.active(.spaces) {
                guard let account = other.cloud.account?.userId, let there = await other.spacesThere() else { continue }
                for space in lost.intersection(there) where homes[space] == me { homes[space] = account }
            }
        }
        if homes != before { save() }
    }

    /// The synced copy a tab's space lives in, for `CloudIntents`.
    func base(of tab: Tab) -> CloudDocs.Spaces? {
        guard tab.pin == nil, let space = Spaces.shared.spaceID(of: tab), let sync = sync(of: homes[space]) else { return CloudSync.shared.spacesBase }
        return sync.spacesBase
    }

    /// For the bench.
    var status: [String: Any] {
        func called(_ id: UUID?) -> String { id == Clouds.thisMac ? "this Mac" : id.flatMap { names[$0] } ?? "main" }
        return ["others": others.map { ["name": $0.cloud.account.map($0.name) ?? $0.cloud.link?.host ?? "", "sync": $0.status] },
                "homes": Spaces.shared.all.map { ["space": $0.title, "id": $0.id.uuidString.lowercased(), "home": called(homes[$0.id]), "leaving": leaving[$0.id] != nil] }]
    }
}
