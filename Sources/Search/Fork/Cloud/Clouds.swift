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
// What keeps a space from being lost between two clouds, or handed to one
// nobody chose:
//   - only a space with no home is taken from a cloud's document. One that
//     lives elsewhere here is that cloud's own: sent back as it was, never
//     applied (`CloudScope.sent`, `received`);
//   - a move is a hand edit. Another Mac learns of it when the space goes from
//     the old cloud and another of this Mac's clouds, asked there and then,
//     has it; while one can't say, the old cloud's news waits (`arriving`);
//   - the old cloud lets go only when the new one, asked there and then, has
//     all of it (`release`), and what others added on the old one meanwhile is
//     taken along first (`carry`);
//   - nothing a cloud has in a space is dropped by a move: only a tab someone
//     removed by hand goes;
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
        let left = CloudScope.folders(of: base, onlyIn: released)
        // A pin is filed under a space it doesn't belong to; that space going
        // must not take the pin along.
        let alive = Set(doc.spaces.map(\.id))
        for i in base.tabs.indices where base.tabs[i].pinned && !alive.contains(base.tabs[i].space) { base.tabs[i].space = first }
        for i in (base.extra ?? []).indices where !alive.contains(base.extra![i].space) { base.extra![i].space = first }
        return CloudMerge.intended(doc, base: base, tabs: keys.filter(speaks), folders: folders.union(left), spaces: gone)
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
    /// Moved by hand and still to go from the clouds named.
    private(set) var leaving: [UUID: Set<UUID>] = [:]
    /// Gone from their cloud while the one written down as their home couldn't
    /// be asked: sent nowhere until it says whether it has them (`resolve`).
    private var doubted: Set<UUID> = []
    /// Come to a cloud by a move, until it has them: their old one is told then.
    private var arrivals: Set<UUID> = []
    /// What of a leaving space was last taken along, by the cloud it is leaving (`carry`).
    private var carried: [UUID: [UUID: CloudDocs.Spaces]] = [:]
    /// Of `leaving`, safe to go in the push under way, by the cloud it is to (`release`).
    private var released: [ObjectIdentifier: Set<UUID>] = [:]
    /// Spaces this Mac took off their old cloud, and when: see `arriving`.
    private var moved: [UUID: Date] = [:]
    /// Clouds whose news waits for another one to answer.
    private var stalled: Set<ObjectIdentifier> = []
    /// The cloud being added in Settings › Cloud, until it is signed in.
    @Published private(set) var adding: CloudSync?
    private var signIn: NSObjectProtocol?
    private weak var browser: Browser?
    @Published private(set) var problem: String?
    /// Notices put off until the next launch.
    @Published private(set) var later: Set<UUID> = []
    /// The space `archive` files tabs in; lives on this Mac only.
    private var archive: UUID?
    /// What each account was called, for when it is gone.
    private(set) var names: [UUID: String] = [:]

    private struct Saved: Codable {
        var clouds: [String] = []
        var homes: [UUID: UUID] = [:]
        var leaving: [UUID: Set<UUID>] = [:]
        var doubted: Set<UUID>?
        var names: [UUID: String] = [:]
        var archive: UUID?
    }

    private static var file: URL { Store.file("cloud-homes.json") }

    private init() {
        let found = Set(((try? FileManager.default.contentsOfDirectory(atPath: Store.folder.path)) ?? [])
            .compactMap { $0.wholeMatch(of: #/cloud-(?:sync-)?([0-9a-f]{8})\.json/#).map { String($0.1) } })
        let written = FileManager.default.fileExists(atPath: Clouds.file.path)
        guard let saved = Store.readJSON(Saved.self, from: Clouds.file, quarantine: true) else {
            // The list is gone but not the clouds: see `recover`.
            others = found.sorted().map { CloudSync(cloud: Cloud(slot: $0)) }.filter { $0.lastAccount != nil }
            recovering = written || !others.isEmpty
            return
        }
        homes = saved.homes
        leaving = saved.leaving
        doubted = saved.doubted ?? []
        names = saved.names
        archive = saved.archive
        others = saved.clouds.map { CloudSync(cloud: Cloud(slot: $0)) }
        // A cloud half added when Copper quit: its sign-in goes.
        for slot in found where !saved.clouds.contains(slot) {
            for name in ["cloud-\(slot).json", "cloud-sync-\(slot).json"] { try? FileManager.default.removeItem(at: Store.file(name)) }
        }
    }

    private var recovering = false

    /// `cloud-homes.json` was lost or unreadable: a space on one cloud's
    /// synced copy, with nothing here from a site that copy doesn't know, lives
    /// there. Any other stays on this Mac until the person says, rather than go
    /// to a cloud nobody chose.
    private func recover() {
        guard recovering else { return }
        recovering = false
        for space in Spaces.shared.all {
            let sites = Set(Spaces.shared.row(space.id).compactMap { CloudApply.keptURL(of: $0, saved: Sections.shared.isSaved($0)) }.map { CloudMerge.site($0.absoluteString) })
            let on = all.filter { sync in
                guard let base = sync.spacesBase, base.spaces.contains(where: { $0.id == space.id }) else { return false }
                return sites.isSubset(of: base.tabs.filter { $0.space == space.id }.map { CloudMerge.site($0.url) })
            }.compactMap(\.lastAccount)
            homes[space.id] = on.count == 1 ? on[0] : Clouds.thisMac
        }
        problem = "Copper lost its list of where each space lives and worked it out again — check it below"
        CloudLog.note("Where each space lives was lost and is worked out again")
        save()
    }

    private func save() {
        Store.writeJSON(Saved(clouds: others.compactMap(\.cloud.slot), homes: homes, leaving: leaving, doubted: doubted, names: names, archive: archive), to: Clouds.file, mode: 0o600)
    }

    var all: [CloudSync] { [CloudSync.shared] + others }

    /// Signed in to that account, on whichever cloud.
    func sync(of account: UUID?) -> CloudSync? { account.flatMap { id in all.first { $0.cloud.account?.userId == id } } }

    /// Any cloud syncing spaces: iCloud sync then leaves them alone.
    var syncSpaces: Bool { all.contains { $0.active(.spaces) } }

    func start(for browser: Browser) {
        self.browser = browser
        recover()
        others.forEach { $0.start(for: browser) }
    }

    // MARK: - clouds

    /// Another cloud, linked to nothing yet — or one signed out, to sign in
    /// again. Settings shows its form; signing in, however long it takes and
    /// whatever is on screen by then, makes it one of the clouds.
    @discardableResult
    func add(_ again: CloudSync? = nil) -> CloudSync {
        if let adding { discard(adding) }
        problem = nil
        let sync = again ?? CloudSync(cloud: Cloud(slot: String(UUID().uuidString.prefix(8)).lowercased()))
        adding = sync
        signIn = NotificationCenter.default.addObserver(forName: sync.cloud.changeName, object: nil, queue: .main) { [weak sync] _ in
            MainActor.assumeIsolated {
                guard let sync, sync.cloud.isSignedIn, Clouds.shared.adding === sync else { return }
                Clouds.shared.added()
                Task { await Clouds.shared.keep(sync) }
            }
        }
        return sync
    }

    private func added() {
        adding = nil
        signIn.map(NotificationCenter.default.removeObserver)
        signIn = nil
    }

    /// Cancel: a draft goes; one of the clouds signing in again stays as it was.
    func discard(_ sync: CloudSync) {
        added()
        if !others.contains(where: { $0 === sync }) { drop(sync) }
    }

    private func keep(_ sync: CloudSync) async {
        guard let account = sync.cloud.account, let browser else { return }
        CloudSSO.shared.dismissOffer()
        if let have = self.sync(of: account.userId), have !== sync {
            others.removeAll { $0 === sync }
            drop(sync)
            save()
            problem = "This Mac is already signed in to \(have.name(account)) — pick another cloud or account"
            return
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
        if adding === sync { added() }
        settleHomes()
        others.removeAll { $0 === sync }
        drop(sync)
        save()
    }

    private func drop(_ sync: CloudSync) {
        sync.stop()
        sync.cloud.disconnect() // and nothing it still has under way is kept (`Cloud.closed`)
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
        let mine = here.filter { me != nil && homes[$0] == me && !doubted.contains($0) }
        return CloudScope(mine: mine, others: here.union(homes.keys).filter { me == nil || homes[$0] != me || doubted.contains($0) },
                          released: released[ObjectIdentifier(sync), default: []],
                          pins: sync.cloud.isMain)
    }

    /// Nil while every space is iCloud's to sync; else only those no cloud, and
    /// no "this Mac only", has a word on.
    var folderScope: CloudScope? {
        settleHomes()
        guard !homes.isEmpty else { return nil }
        let main = Cloud.shared.account?.userId
        let here = Set(Spaces.shared.all.map(\.id))
        let mine = here.filter { homes[$0] == nil || homes[$0] == main }
        return CloudScope(mine: mine, others: here.union(homes.keys).subtracting(mine), pins: true)
    }

    /// With several clouds every space has a home written down — a new one
    /// the main cloud's — so that cloud going away doesn't hand its spaces to
    /// the next one. Back to one cloud holding everything: none again.
    private func settleHomes() {
        guard BrowserProfiles.syncs(CloudSync.Domain.spaces.rawValue) else { return }
        let before = (homes, names)
        let main = Cloud.shared.account?.userId
        // Not while a space is still leaving, or in doubt: only `homes` says so.
        if others.isEmpty, leaving.isEmpty, doubted.isEmpty, Spaces.shared.all.allSatisfy({ homes[$0.id] == nil || homes[$0.id] == main }) {
            guard !homes.isEmpty else { return }
            homes = [:]
        } else if let main {
            for space in Spaces.shared.all where homes[space.id] == nil { homes[space.id] = main }
        }
        for sync in all { if let account = sync.cloud.account { names[account.userId] = sync.name(account) } }
        if before != (homes, names) { save() }
    }

    /// Where a deleted space's tabs may go: the nearest space on its own cloud.
    func neighbour(of space: UUID) -> Space? {
        let shelf = Spaces.shared
        guard !homes.isEmpty, let i = shelf.all.firstIndex(where: { $0.id == space }) else { return shelf.neighbour(of: space) }
        let main = Cloud.shared.account?.userId
        let near = shelf.all.enumerated().filter { $0.element.id != space && (homes[$0.element.id] ?? main) == (homes[space] ?? main) }
        return near.min { abs($0.offset - i) < abs($1.offset - i) }?.element
    }

    /// Where a space lives, in words: a new one's home is the main cloud.
    func home(of space: UUID) -> String {
        let home = homes[space] ?? Cloud.shared.account?.userId
        return home == Clouds.thisMac ? "This Mac only" : home.flatMap { names[$0] } ?? "Main cloud"
    }

    func lives(_ space: UUID, at home: UUID) -> Bool { (homes[space] ?? Cloud.shared.account?.userId) == home }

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
        doubted.remove(space)
        // This Mac's word on the folders of what is in it, over an old copy there.
        CloudIntents.shared.touched(Spaces.shared.row(space))
        arrivals.insert(space)
        carried[space] = nil
        // Every cloud it hasn't left yet, not only the last one.
        let left = leaving[space, default: []].union(from.map { sync(of: $0) == nil ? [] : [$0] } ?? []).subtracting([home])
        leaving[space] = left.isEmpty ? nil : left
        save()
        CloudLog.note("“\(Spaces.shared.all.first { $0.id == space }?.title ?? "Space")” lives on \(home == Clouds.thisMac ? "this Mac" : names[home] ?? "another cloud") now")
        // The new cloud first; `settled` sends the old one once it has it.
        // Applied again, not only pushed: what that cloud has in the space opens here.
        if let new = sync(of: home) { new.pullAgain() } else { Task { for old in left.compactMap({ sync(of: $0) }) { await old.push(.spaces) } } }
        return true
    }

    /// Deleted by hand here (`CloudIntents`): it goes from every cloud that
    /// has it, one it was still leaving too.
    func deleted(_ space: UUID) {
        guard !homes.isEmpty, let from = homes[space] else { return }
        if sync(of: from) != nil { leaving[space, default: []].insert(from) }
        homes[space] = Clouds.thisMac
        forget(space)
    }

    /// Nothing noted about this space counts any more: gone from here, it goes
    /// from the clouds in `leaving` by that alone, and a note that outlived it
    /// would take it from one it comes back from.
    /// `doc`: a cloud's document it is coming back from.
    private func forget(_ space: UUID, _ doc: CloudDocs.Spaces? = nil) {
        doubted.remove(space)
        CloudApply.forget(space)
        let known = (all.map(\.spacesBase) + [doc]).compactMap { $0 }
        CloudIntents.shared.forget(space, folders: Set(known.flatMap { CloudScope.folders(of: $0, onlyIn: [space]) }))
        save()
    }

    /// The cloud a doubted space was written down for has answered: it lives
    /// there if that has it, and otherwise on this Mac, never sent on a guess.
    func resolve(_ sync: CloudSync, has: Set<UUID>) {
        let mine = doubted.filter { homes[$0] == sync.cloud.account?.userId }
        guard !mine.isEmpty else { return }
        doubted.subtract(mine)
        for space in mine.subtracting(has) { homes[space] = Clouds.thisMac }
        save()
    }

    /// A space whose cloud dropped it, with tabs here that cloud never had and
    /// no other space of its to put them in: it stays, on this Mac only.
    func strand(_ space: UUID) {
        homes[space] = Clouds.thisMac
        save()
    }

    /// `sync`'s copy moved on: a space that left it is done leaving. `sent`:
    /// it has all this Mac had for it, so what came to it may leave elsewhere.
    func settled(_ sync: CloudSync, sent: Bool = false) {
        guard let me = sync.cloud.account?.userId else { return }
        let has = Set(sync.spacesBase?.spaces.map(\.id) ?? [])
        let gone = leaving.filter { $0.value.contains(me) && !has.contains($0.key) }
        for (space, from) in gone {
            leaving[space] = from.count == 1 ? nil : from.subtracting([me])
            moved[space] = Date()
            carried[space]?[me] = nil
        }
        if !gone.isEmpty { save() }
        guard sent else { return }
        let came = arrivals.filter { homes[$0] == me && has.contains($0) }
        arrivals.subtract(came)
        for old in Set(came.compactMap { leaving[$0] }.joined()).compactMap({ self.sync(of: $0) }) { Task { await old.push(.spaces) } }
    }

    /// Before `old`'s document is built for a push: which spaces may go from it.
    /// Only those the new cloud has all of, asked now: a copy synced earlier
    /// says nothing of a Mac that moved it on since. Held for that push alone.
    func release(from old: CloudSync) async {
        let key = ObjectIdentifier(old)
        released[key] = nil
        guard let me = old.cloud.account?.userId, let browser else { return }
        var safe: Set<UUID> = []
        // Told while asking: a space carried over meanwhile isn't safe any more.
        defer { released[key] = safe.filter { homes[$0] != me && leaving[$0]?.contains(me) == true } }
        for space in leaving.filter({ $0.value.contains(me) }).keys {
            if homes[space] == Clouds.thisMac { safe.insert(space); continue }
            guard let new = sync(of: homes[space]), new.active(.spaces) else { continue }
            guard let there = await new.there() else { wait(old); continue }
            guard homes[space] == new.cloud.account?.userId, there.spaces.contains(where: { $0.id == space }) else { continue }
            let mine = CloudApply.spaces(browser, base: new.spacesBase, scope: scope(for: new)).tabs.filter { !$0.pinned && $0.space == space }
            if Set(mine.map(\.key)).isSubset(of: there.tabs.map(\.key)) { safe.insert(space) }
        }
    }

    func releaseDone(_ old: CloudSync) { released[ObjectIdentifier(old)] = nil }

    /// Before a cloud's document is merged here. Answers the base to merge by;
    /// throws when it can't be told yet whether a space was deleted or moved.
    func arriving(_ server: CloudDocs.Spaces, base: CloudDocs.Spaces?, on sync: CloudSync) async throws -> CloudDocs.Spaces? {
        settleHomes()
        guard !others.isEmpty || !homes.isEmpty, let me = sync.cloud.account?.userId else { return base }
        let before = homes
        defer { if homes != before { save() } }
        let here = Set(Spaces.shared.all.map(\.id))
        resolve(sync, has: Set(server.spaces.map(\.id)))
        // No home: it lives here. One this Mac let go of has none either.
        for space in server.spaces where homes[space.id] != me {
            let at = homes[space.id]
            guard at == nil || !here.contains(space.id), leaving[space.id] == nil else { continue }
            // Not here, and the cloud it was on doesn't have it any more either.
            if self.sync(of: at)?.spacesBase?.spaces.contains(where: { $0.id == space.id }) != true {
                homes[space.id] = me
                // Its notes are from another life of it — but for a delete not
                // sent yet, made while there was one cloud and no homes.
                if !here.contains(space.id), at != nil || CloudIntents.shared.spaces[space.id] == nil { forget(space.id, server) }
            }
        }
        guard var base else { return nil }
        for space in leaving.filter({ $0.value.contains(me) }).keys { carry(space, off: me, from: base, to: server) }
        // Gone from here: moved to another cloud, or deleted.
        var lost = Set(base.spaces.map(\.id)).subtracting(server.spaces.map(\.id)).filter { homes[$0] == me && here.contains($0) }
        // Another cloud has ended this Mac's session: it can't be asked, but the
        // person can, by the card that says so (`gone`).
        if !lost.isEmpty, let out = all.first(where: { $0 !== sync && !$0.cloud.isSignedIn && $0.lastAccount != nil })?.lastAccount {
            for space in lost { homes[space] = out }
            doubted.formUnion(lost)
            later.remove(out) // asked again: there is more to say
            lost = []
        }
        for other in all where !lost.isEmpty && other !== sync && other.active(.spaces) {
            guard let account = other.cloud.account?.userId else { continue }
            guard let there = await other.there() else {
                wait(sync)
                throw Cloud.Failure(status: 0, code: "waiting", message: "Waiting for \(names[account] ?? "another cloud") to say whether a space moved there")
            }
            let found = lost.intersection(there.spaces.map(\.id))
            guard !found.isEmpty else { continue }
            lost.subtract(found)
            for space in found where homes[space] == me {
                homes[space] = account
                let left = leaving[space, default: []].subtracting([account])
                leaving[space] = left.isEmpty ? nil : left
            }
            other.pullAgain()
        }
        // On no cloud, moments after this Mac took it off another: two Macs
        // moved it past each other. It stays, and goes up again — once: a
        // person deleting it elsewhere just then deletes it again.
        for space in lost where moved.removeValue(forKey: space).map({ $0.timeIntervalSinceNow > -15 }) ?? false {
            base.spaces.removeAll { $0.id == space }
            base.tabs.removeAll { !$0.pinned && $0.space == space }
        }
        return base
    }

    /// `sync`'s news waits for another cloud: until that one is back, or a minute.
    private func wait(_ sync: CloudSync) {
        if stalled.isEmpty { DispatchQueue.main.asyncAfter(deadline: .now() + 60) { [weak self] in self?.answered() } }
        stalled.insert(ObjectIdentifier(sync))
    }

    func waits(_ sync: CloudSync) -> Bool { stalled.contains(ObjectIdentifier(sync)) }

    /// A cloud answers again: what waited for it goes on.
    func answered() {
        let waiting = all.filter { stalled.contains(ObjectIdentifier($0)) }
        stalled = []
        for sync in waiting { Task { await sync.syncNow(forceHistory: false) } }
    }

    /// What others added to a space on the cloud it is leaving comes along: put
    /// into the space here, which its new cloud then takes. Only added or
    /// edited: what they removed there stays here, and what was removed here
    /// stays removed. Once for each version of it.
    private func carry(_ space: UUID, off old: UUID, from base: CloudDocs.Spaces, to server: CloudDocs.Spaces) {
        guard let browser, server.spaces.contains(where: { $0.id == space }), Spaces.shared.all.contains(where: { $0.id == space }) else { return }
        let rest = Set((Spaces.shared.all + base.spaces + server.spaces).map(\.id)).subtracting([space])
        let only = CloudScope(mine: [space], others: rest, pins: false)
        let was = carried[space]?[old] ?? only.received(base), now = only.received(server)
        guard was != now else { return }
        carried[space, default: [:]][old] = now
        for key in released.keys { released[key]?.remove(space) }
        let here = CloudApply.live(browser, base: was, scope: only)
        var merged = CloudMerge.spaces(base: was, local: here, server: now)
        let folder = Dictionary(here.tabs.map { ($0.key, $0.group) }, uniquingKeysWith: { a, _ in a })
        for i in merged.tabs.indices where merged.tabs[i].group == nil { merged.tabs[i].group = folder[merged.tabs[i].key] ?? nil }
        let keys = Set(merged.tabs.map(\.key)), folders = Set(merged.groups?.map(\.id) ?? [])
        merged.tabs += here.tabs.filter { !keys.contains($0.key) }
        merged.groups = (merged.groups ?? []) + (here.groups ?? []).filter { !folders.contains($0.id) }
        guard merged != here else { return }
        CloudIntents.shared.quietly { CloudApply.apply(spaces: merged, base: was, in: browser, scope: only) }
        guard let new = sync(of: homes[space]) else { return }
        arrivals.insert(space)
        Task { await new.push(.spaces) }
    }

    // MARK: - a cloud that is gone

    /// A cloud this Mac is no longer signed in to, with spaces that lived there.
    struct Gone: Identifiable, Equatable {
        let id: UUID
        let name: String
        let spaces: [Space]
    }

    /// What may become of such a space.
    enum Fate: Hashable {
        case move(UUID), archive, delete, keep
    }

    /// Signed out or disconnected, by hand or by the server — never just out
    /// of reach: an offline cloud is still this Mac's.
    var gone: [Gone] {
        guard BrowserProfiles.syncs(CloudSync.Domain.spaces.rawValue) else { return [] }
        let stray = Spaces.shared.all.filter { homes[$0.id].map { $0 != Clouds.thisMac && sync(of: $0) == nil } ?? false }
        return Dictionary(grouping: stray) { homes[$0.id]! }
            .map { Gone(id: $0.key, name: names[$0.key] ?? "a cloud", spaces: $0.value) }.sorted { $0.name < $1.name }
    }

    func putOff(_ gone: Gone) { later.insert(gone.id) }

    /// The clouds a space may move to, by account.
    var homesOnOffer: [(id: UUID, name: String)] {
        all.compactMap { sync in sync.cloud.account.map { ($0.userId, sync.name($0)) } }
    }

    /// The person's word on a space whose cloud is gone. Nothing here reaches
    /// that cloud: its own copy stays, and comes back if this Mac signs in again.
    func settle(_ id: UUID, _ fate: Fate, in browser: Browser) {
        guard Spaces.shared.all.contains(where: { $0.id == id }) else { return }
        switch fate {
        case .move(let home): move(id, to: home)
        case .keep: move(id, to: Clouds.thisMac)
        case .archive:
            CloudIntents.shared.quietly { file(away: id, in: browser) }
            letGo(id)
        case .delete:
            let shelf = Spaces.shared
            if shelf.all.count == 1 { shelf.add(named: "Home", in: browser) }
            CloudIntents.shared.quietly {
                shelf.remove(id, in: browser)
                Groups.shared.cloudAdopt([], removed: Set(Groups.shared.all.filter { $0.space == id }.map(\.id)))
            }
            letGo(id)
        }
        save()
    }

    /// Gone from this Mac only: no cloud loses it, not one it was still leaving.
    private func letGo(_ space: UUID) {
        guard !Spaces.shared.all.contains(where: { $0.id == space }) else { return }
        leaving[space] = nil
        forget(space)
    }

    /// Every tab of the space into one folder, named like it, in the Archive
    /// space — asleep, its own folders inside that one.
    private func file(away id: UUID, in browser: Browser) {
        let shelf = Spaces.shared, groups = Groups.shared
        guard let space = shelf.all.first(where: { $0.id == id }), id != archive else { return }
        let at = archive.flatMap { a in homes[a] == Clouds.thisMac ? shelf.all.first { $0.id == a }?.id : nil } ?? {
            let made = Space(name: "Archive", icon: "sf:folder")
            homes[made.id] = Clouds.thisMac
            shelf.cloudAdopt(shelf.all + [made])
            archive = made.id
            return made.id
        }()
        func folder(_ name: String) -> UUID {
            let made = groups.adding(named: name, hue: nil)
            groups.imported(made.id, collapsed: true, space: at, slot: nil)
            return made.id
        }
        var name = space.title, n = 2
        while groups.all.contains(where: { $0.space == at && $0.name == name }) { name = "\(space.title) \(n)"; n += 1 }
        let root = folder(name)
        var inside: [UUID: UUID] = [:]
        for tab in shelf.row(id) {
            guard !tab.isBlank else { shelf.drop(tab); continue }
            Sections.shared.restore(tab, saved: true, seen: nil)
            let into = groups.group(of: tab).map { old in inside[old.id] ?? folder(name + Folders.mark + old.name) }
            if let into, let old = groups.group(of: tab) { inside[old.id] = into }
            groups.cloudFile(tab, in: into ?? root)
        }
        shelf.remove(id, in: browser, movingTabsTo: at)
        shelf.gather(at)
        groups.cloudAdopt([], removed: Set(inside.keys).union(groups.all.filter { $0.space == id }.map(\.id)))
    }

    /// The synced copy a tab's space lives in, for `CloudIntents`.
    func base(of tab: Tab) -> CloudDocs.Spaces? {
        guard tab.pin == nil, let space = Spaces.shared.spaceID(of: tab), let sync = sync(of: homes[space]) else { return CloudSync.shared.spacesBase }
        return sync.spacesBase
    }

    /// For the bench.
    var status: [String: Any] {
        func called(_ id: UUID?) -> String { id == Clouds.thisMac ? "this Mac" : id.flatMap { names[$0] } ?? "main" }
        return ["gone": gone.map { ["name": $0.name, "spaces": $0.spaces.map(\.title)] }, "ask": ask?.text ?? "", "problem": problem ?? "",
                "others": others.map { ["name": $0.cloud.account.map($0.name) ?? $0.cloud.link?.host ?? "", "sync": $0.status] },
                "homes": Spaces.shared.all.map { ["space": $0.title, "id": $0.id.uuidString.lowercased(), "home": called(homes[$0.id]), "leaving": leaving[$0.id] != nil] }]
    }
}
