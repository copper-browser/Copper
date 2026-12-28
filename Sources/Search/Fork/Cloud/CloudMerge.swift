import Foundation

// The documents Copper Cloud keeps, and how two copies of one become one
// again. Pure: no browser, no network, no main actor — so the bench can
// check them with made-up inputs (`bench cloud selftest`).
//
// Every whole-document domain merges three ways: the copy last known to be
// on the server and applied here (the base), this Mac's copy now, and the
// server's copy now. Something changed on one side only takes that side;
// something changed on both takes the server's ("server wins"). Something
// missing from one side that the base had was deleted there, and stays
// deleted; something the base never had is new, and is kept. With no base
// — the first sync of a domain — it is a plain union, the server winning
// where both have the same thing.

enum CloudDocs {
    /// Spaces and the tabs kept in them (pins and Saved), not the Today row.
    struct Spaces: Codable, Equatable {
        var v = 1
        var spaces: [Space]
        var tabs: [KeptTab]
        /// The folders kept tabs are filed in (`Groups`), in their order.
        /// Optional, and new: a document from a build before folders
        /// travelled has none, and then every device keeps its own as they
        /// are — nil never means "no folders".
        var groups: [Folder]? = nil
        /// A site's other pins (two Google accounts): `tabs` keeps one pin
        /// per site, which every build agrees on, and the rest travel here.
        /// Optional, and new: a build from before reads none and writes none,
        /// so nil never means "no other pins".
        var extra: [KeptTab]? = nil
    }

    /// A folder (`TabGroup`) as it travels: its name — nesting lives in the
    /// name, ` › ` between levels — colour, and where an empty one stands.
    /// Not whether it is open: that is each device's own business, and
    /// syncing it would have two devices fold each other's folders.
    struct Folder: Codable, Equatable {
        var id: UUID
        var name: String
        var hue: Double?
        var space: UUID?
        var slot: Int?
    }

    /// A pinned or Saved tab. `key` is how two Macs agree it is the same
    /// tab: its space, its section and its site, numbered when one space
    /// pins the same site twice. Its address and title are the ones it had
    /// when it was first synced, so browsing inside a pinned tab doesn't
    /// send a new copy of every space on every click.
    struct KeptTab: Codable, Equatable {
        var key: String
        var space: UUID
        var url: String
        var title: String
        var pinned: Bool
        /// The pin's letter, as the column draws it.
        var pin: String?
        /// The folder it is filed in (`Folder.id`), or nil for none. New;
        /// see `Spaces.groups`.
        var group: UUID? = nil
    }

    /// The safe settings, by key; see `CloudSettingsKeys`.
    struct Settings: Codable, Equatable {
        var v = 1
        var values: [String: String]
    }

    /// The bookmarks tree, ids and all.
    struct Bookmarks: Codable, Equatable {
        var v = 1
        var roots: [Bookmark]
    }

    /// One device's open tabs, for the others to look at.
    struct Tabs: Codable, Equatable {
        struct Open: Codable, Equatable {
            var url: String
            var title: String
            var space: String?
            var active: Bool?
        }
        var v = 1
        var device: String
        var updated: Double
        var tabs: [Open]
    }

    /// The key for a kept tab: space, section, host, and which of that
    /// host's tabs in the section it is.
    static func keys(for tabs: [(space: UUID, pinned: Bool, url: String)]) -> [String] {
        var seen: [String: Int] = [:]
        return tabs.map { tab in
            let host = URL(string: tab.url)?.host()?.lowercased() ?? tab.url.lowercased()
            let stem = "\(tab.space.uuidString.lowercased())|\(tab.pinned ? "pin" : "saved")|\(host)"
            let n = seen[stem, default: 0]
            seen[stem] = n + 1
            return "\(stem)|\(n)"
        }
    }
}

enum CloudMerge {
    /// Three-way merge of keyed lists. Order: the server's, unless only
    /// this Mac reordered since the base; things new here go after.
    static func list<T: Equatable>(base: [T]?, local: [T], server: [T], id: (T) -> String) -> [T] {
        let baseBy = base.map { Dictionary($0.map { (id($0), $0) }, uniquingKeysWith: { a, _ in a }) }
        let localBy = Dictionary(local.map { (id($0), $0) }, uniquingKeysWith: { a, _ in a })
        let serverBy = Dictionary(server.map { (id($0), $0) }, uniquingKeysWith: { a, _ in a })

        var chosen: [String: T] = [:]
        for key in Set(localBy.keys).union(serverBy.keys) {
            let mine = localBy[key], theirs = serverBy[key], was = baseBy?[key]
            switch (mine, theirs) {
            case let (mine?, theirs?):
                // Both have it: mine only if the server's is still the base's.
                if let was, theirs == was, mine != was { chosen[key] = mine } else { chosen[key] = theirs }
            case let (mine?, nil):
                // Only here: new here, or deleted there.
                if was == nil { chosen[key] = mine }
                else if mine != was { chosen[key] = mine } // edited here after the delete — keep the edit
            case let (nil, theirs?):
                // Only there: new there, or deleted here.
                if was == nil { chosen[key] = theirs }
                else if theirs != was { chosen[key] = theirs } // edited there after the delete
            case (nil, nil):
                break
            }
        }

        let baseOrder = base?.map(id) ?? []
        let localOrder = local.map(id), serverOrder = server.map(id)
        let localMoved = base != nil && localOrder.filter { baseBy?[$0] != nil } != baseOrder.filter { localBy[$0] != nil }
        let serverMoved = base == nil || serverOrder.filter { baseBy?[$0] != nil } != baseOrder.filter { serverBy[$0] != nil }
        let first = localMoved && !serverMoved ? localOrder : serverOrder
        let second = localMoved && !serverMoved ? serverOrder : localOrder
        var out: [T] = []
        var placed = Set<String>()
        for key in first + second where !placed.contains(key) {
            guard let item = chosen[key] else { continue }
            placed.insert(key)
            out.append(item)
        }
        return out
    }

    /// Which site a kept tab is on: its host, lowercased.
    static func site(_ url: String) -> String {
        URL(string: url)?.host()?.lowercased() ?? url.lowercased()
    }

    /// One pin per site: of the pinned entries on one host, the one with the
    /// lowest key stays (the same choice on every device). Two Macs that
    /// each opened the other's copy of a pin, or an older build that keyed
    /// pins by the space on screen, otherwise send every copy round again.
    // A site's other pins (two Google accounts) travel in `Spaces.extra`, which older builds neither read nor drop.
    /// `prefer`: keys that keep their site whatever they sort as (the
    /// server's, so a Mac's first sync never swaps the account's pin for its own).
    static func onePinPerSite(_ tabs: [CloudDocs.KeptTab], prefer: Set<String> = []) -> [CloudDocs.KeptTab] {
        var keep: [String: String] = [:]
        func rank(_ key: String) -> (Int, String) { (prefer.contains(key) ? 0 : 1, key) }
        for tab in tabs where tab.pinned {
            let site = site(tab.url)
            if keep[site].map({ rank(tab.key) < rank($0) }) ?? true { keep[site] = tab.key }
        }
        return tabs.filter { !$0.pinned || keep[site($0.url)] == $0.key }
    }

    /// A site's other pins, after `onePinPerSite` kept one: `extra`, plus any
    /// pin it folded away, minus copies (an address `kept` already pins).
    /// `prefer`: keys whose copy stays at their address (the server's, so a
    /// joining Mac's copy never replaces the account's pin and its folder).
    static func extras(_ extra: [CloudDocs.KeptTab], folded: [CloudDocs.KeptTab], kept: [CloudDocs.KeptTab], prefer: Set<String> = []) -> [CloudDocs.KeptTab] {
        let keys = Set(kept.map(\.key))
        var seen = Set(kept.filter(\.pinned).map(\.url))
        func rank(_ tab: CloudDocs.KeptTab) -> (Int, String) { (prefer.contains(tab.key) ? 0 : 1, tab.key) }
        return (extra + folded).sorted { rank($0) < rank($1) }.filter { $0.pinned && !keys.contains($0.key) && seen.insert($0.url).inserted }
    }

    /// One Saved tab per address in a space, unless it is filed: an unfiled
    /// copy of a tab kept in a folder goes, and of several unfiled copies the
    /// lowest key stays (the same choice on every device). Filed tabs all
    /// stay. Heals the copies 2026-12-01's loop left: every Saved tab of a
    /// space ~90 times over, unfiled, under keys `url#2`, `url#3`, …
    static func oneSavedPerAddress(_ tabs: [CloudDocs.KeptTab]) -> [CloudDocs.KeptTab] {
        var filed = Set<String>(), loose: [String: String] = [:]
        func address(_ tab: CloudDocs.KeptTab) -> String { "\(tab.space.uuidString)|\(tab.url)" }
        for tab in tabs where !tab.pinned {
            if tab.group != nil { filed.insert(address(tab)) }
            else if loose[address(tab)].map({ tab.key < $0 }) ?? true { loose[address(tab)] = tab.key }
        }
        return tabs.filter { $0.pinned || $0.group != nil || (!filed.contains(address($0)) && loose[address($0)] == $0.key) }
    }

    static func spaces(base: CloudDocs.Spaces?, local: CloudDocs.Spaces, server: CloudDocs.Spaces) -> CloudDocs.Spaces {
        // The first sync of a second Mac: both have a "Home" (each made its
        // own on first launch). Same name, never synced here — the same space.
        let local = base == nil ? rekeyed(local, to: server) : local
        let spaces = list(base: base?.spaces, local: local.spaces, server: server.spaces) { $0.id.uuidString }
        let alive = Set(spaces.map(\.id))
        let merged = list(base: base?.tabs, local: local.tabs, server: server.tabs) { $0.key }.filter { alive.contains($0.space) }
        var tabs = oneSavedPerAddress(onePinPerSite(merged, prefer: Set(server.tabs.filter(\.pinned).map(\.key))))
        // Other pins: an older build's document has none to say (nil), so
        // this Mac's stand; a pin the site's one-pin rule folded away joins them.
        // shortcut: an older build's write turns a removed last other pin ([]) back into nil, so a device offline across it sends that pin again; gone once every device (Mac, Windows, Linux) reads `extra`.
        let extra = extras(list(base: base?.extra, local: local.extra ?? [], server: server.extra ?? local.extra ?? []) { $0.key }
            .filter { alive.contains($0.space) }, folded: merged, kept: tabs, prefer: Set((server.tabs + (server.extra ?? [])).map(\.key)))
        // A server document without folders is an older build's: its blank
        // `group`s say nothing, so each tab stays filed where it is here.
        if server.groups == nil, local.groups != nil {
            let mine = Dictionary(local.tabs.map { ($0.key, $0.group) }, uniquingKeysWith: { a, _ in a })
            for i in tabs.indices where tabs[i].group == nil { tabs[i].group = mine[tabs[i].key] ?? nil }
        }
        return CloudDocs.Spaces(spaces: spaces, tabs: tabs, groups: groups(base: base?.groups, local: local.groups, server: server.groups),
                                extra: extra.isEmpty && base?.extra == nil && local.extra == nil && server.extra == nil ? nil : extra)
    }

    // MARK: - what this device may say

    /// This Mac's spaces document as it may go out: what it changed by hand
    /// (`CloudIntents`), and the synced copy's word for everything else. A
    /// tab the base has keeps the base's folder unless it was filed or
    /// unfiled here; a kept tab or folder the base has and this Mac lacks
    /// stays unless it was removed here, and so does a space. A Mac whose live state merely
    /// drifted — a copied session, folders made on another Mac and never
    /// applied here — otherwise "won" the merge and unfiled every tab on
    /// every device (2026-10-28). What the base never had is new, and goes
    /// as it is.
    static func intended(_ local: CloudDocs.Spaces, base: CloudDocs.Spaces?, tabs: Set<String>, folders: Set<UUID>, spaces: Set<UUID> = []) -> CloudDocs.Spaces {
        guard let base else { return local }
        var out = local
        // A space missing here stays unless it was deleted here: a lost or
        // older session.json starts with one new space, and said the rest
        // were deleted on every device.
        let have = Set(local.spaces.map(\.id))
        if base.spaces.contains(where: { !have.contains($0.id) && !spaces.contains($0.id) }) {
            let mine = Dictionary(local.spaces.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a }), known = Set(base.spaces.map(\.id))
            out.spaces = base.spaces.compactMap { mine[$0.id] ?? (spaces.contains($0.id) ? nil : $0) } + local.spaces.filter { !known.contains($0.id) }
        }
        let baseBy = Dictionary((base.tabs + (base.extra ?? [])).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        for i in out.tabs.indices where !tabs.contains(out.tabs[i].key) {
            if let was = baseBy[out.tabs[i].key] { out.tabs[i].group = was.group }
        }
        for i in (out.extra ?? []).indices where !tabs.contains(out.extra![i].key) {
            if let was = baseBy[out.extra![i].key] { out.extra![i].group = was.group }
        }
        // Only into spaces still kept: a space deleted here takes its tabs.
        let here = Set(out.tabs.map(\.key)), alive = Set(out.spaces.map(\.id))
        out.tabs += base.tabs.filter { !here.contains($0.key) && !tabs.contains($0.key) && alive.contains($0.space) }
        let all = out.tabs
        out.tabs = oneSavedPerAddress(onePinPerSite(all)).sorted { $0.key < $1.key }
        // Other pins the same way: missing here is not removed here.
        let mine = out.extra ?? [], hereX = Set(mine.map(\.key))
        let extra = extras(mine + (base.extra ?? []).filter { !hereX.contains($0.key) && !tabs.contains($0.key) && alive.contains($0.space) },
                           folded: all, kept: out.tabs)
        out.extra = extra.isEmpty && out.extra == nil && base.extra == nil ? nil : extra
        if let was = base.groups, let mine = out.groups {
            let ids = Set(mine.map(\.id))
            out.groups = mine + was.filter { !ids.contains($0.id) && !folders.contains($0.id) }
        }
        return out
    }

    /// What one copy of the spaces document takes away from another: kept
    /// tabs it unfiles, kept tabs it drops, and folders it drops that still
    /// held tabs.
    struct Losses: Equatable {
        var unfiled: [String] = []
        var removed: [String] = []
        var folders: [UUID] = []

        var tabs: Int { unfiled.count + removed.count }
        /// More than one publish, or one apply, should do without asking.
        var big: Bool { tabs > CloudMerge.brake || !folders.isEmpty }
    }

    // shortcut: a fixed ten kept tabs; make it a share of the kept tabs if real use trips it.
    static let brake = 10

    static func losses(from was: CloudDocs.Spaces, to now: CloudDocs.Spaces) -> Losses {
        // A site's other pins count too, moving between `tabs` and `extra` is
        // no loss, and a document without them (an older build's) drops none.
        let nowBy = Dictionary((now.tabs + (now.extra ?? [])).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        // A copy folded away (oneSavedPerAddress) takes nothing: its address is still kept.
        let still = Set(now.tabs.filter { !$0.pinned }.map { "\($0.space.uuidString)|\($0.url)" })
        // Nor does a pin under another key: pins are keyed by a space they
        // don't belong to, and that space can go.
        let pinned = Set((now.tabs + (now.extra ?? [])).filter(\.pinned).map(\.url))
        var out = Losses()
        for tab in was.tabs + (now.extra == nil ? [] : was.extra ?? []) {
            guard let after = nowBy[tab.key] else {
                if tab.pinned, pinned.contains(tab.url) { continue }
                if tab.pinned || tab.group != nil || !still.contains("\(tab.space.uuidString)|\(tab.url)") { out.removed.append(tab.key) }
                continue
            }
            if tab.group != nil, after.group == nil { out.unfiled.append(tab.key) }
        }
        // A document without folders (an older build's) drops none.
        if let before = was.groups, let after = now.groups {
            let kept = Set(after.map(\.id)), held = Set((was.tabs + (was.extra ?? [])).compactMap(\.group))
            out.folders = before.map(\.id).filter { !kept.contains($0) && held.contains($0) }
        }
        return out
    }

    /// The folders, merged like the spaces. A side that sent none (a build
    /// from before folders travelled) has said nothing about them: the other
    /// side's stand, rather than every folder reading as deleted.
    static func groups(base: [CloudDocs.Folder]?, local: [CloudDocs.Folder]?, server: [CloudDocs.Folder]?) -> [CloudDocs.Folder]? {
        guard let server else { return local }
        guard let local else { return server }
        return list(base: base, local: local, server: server) { $0.id.uuidString }
    }

    /// Local spaces the server doesn't know, matched by name (ignoring case)
    /// to server spaces this Mac doesn't have: old id → server id.
    static func sameNamed(local: [Space], server: [Space]) -> [UUID: UUID] {
        let localIDs = Set(local.map(\.id)), serverIDs = Set(server.map(\.id))
        var out: [UUID: UUID] = [:]
        var taken = Set<UUID>()
        for space in local where !serverIDs.contains(space.id) {
            let name = space.name.trimmingCharacters(in: .whitespaces).lowercased()
            if let match = server.first(where: {
                !localIDs.contains($0.id) && !taken.contains($0.id) && $0.name.trimmingCharacters(in: .whitespaces).lowercased() == name
            }) {
                out[space.id] = match.id
                taken.insert(match.id)
            }
        }
        return out
    }

    static func rekeyed(_ doc: CloudDocs.Spaces, to server: CloudDocs.Spaces) -> CloudDocs.Spaces {
        let map = sameNamed(local: doc.spaces, server: server.spaces)
        guard !map.isEmpty else { return doc }
        var doc = doc
        for i in doc.spaces.indices { if let to = map[doc.spaces[i].id] { doc.spaces[i].id = to } }
        for i in doc.tabs.indices {
            guard let to = map[doc.tabs[i].space] else { continue }
            let old = doc.tabs[i].space.uuidString.lowercased()
            doc.tabs[i].space = to
            if doc.tabs[i].key.hasPrefix(old) { doc.tabs[i].key = to.uuidString.lowercased() + doc.tabs[i].key.dropFirst(old.count) }
        }
        for i in (doc.extra ?? []).indices {
            guard let to = map[doc.extra![i].space] else { continue }
            let old = doc.extra![i].space.uuidString.lowercased()
            doc.extra![i].space = to
            if doc.extra![i].key.hasPrefix(old) { doc.extra![i].key = to.uuidString.lowercased() + doc.extra![i].key.dropFirst(old.count) }
        }
        return doc
    }

    static func settings(base: CloudDocs.Settings?, local: CloudDocs.Settings, server: CloudDocs.Settings) -> CloudDocs.Settings {
        var out = local.values
        for (key, value) in server.values {
            // Server wins, except where only this Mac changed it since the base.
            if let base, base.values[key] == value, let mine = local.values[key], mine != value { continue }
            out[key] = value
        }
        return CloudDocs.Settings(values: out)
    }

    // MARK: - bookmarks

    /// A bookmark without its children, and where it hangs.
    struct Node: Equatable {
        var id: UUID
        var parent: UUID?
        var title: String
        var url: String?
    }

    static func flatten(_ roots: [Bookmark]) -> [Node] {
        var out: [Node] = []
        func walk(_ nodes: [Bookmark], _ parent: UUID?) {
            for node in nodes {
                out.append(Node(id: node.id, parent: parent, title: node.title, url: node.url))
                if let kids = node.children { walk(kids, node.id) }
            }
        }
        walk(roots, nil)
        return out
    }

    /// The tree again: each node under its parent, in list order. A node
    /// whose parent is gone, or not a folder, or would make a loop, goes to
    /// the top level rather than disappearing.
    static func tree(_ nodes: [Node]) -> [Bookmark] {
        let by = Dictionary(nodes.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        func homed(_ node: Node) -> UUID? {
            guard let parent = node.parent, let folder = by[parent], folder.url == nil else { return nil }
            // Walk up: a loop puts this node at the top.
            var seen: Set<UUID> = [node.id]
            var at: UUID? = parent
            while let here = at {
                if seen.contains(here) { return nil }
                seen.insert(here)
                at = by[here]?.parent
            }
            return parent
        }
        var kids: [UUID?: [Node]] = [:]
        for node in nodes { kids[homed(node), default: []].append(node) }
        func build(_ parent: UUID?, _ depth: Int) -> [Bookmark] {
            guard depth < 64 else { return [] }
            return (kids[parent] ?? []).map { node in
                Bookmark(id: node.id, title: node.title, url: node.url,
                         children: node.url == nil ? build(node.id, depth + 1) : nil)
            }
        }
        return build(nil, 0)
    }

    static func bookmarks(base: CloudDocs.Bookmarks?, local: CloudDocs.Bookmarks, server: CloudDocs.Bookmarks) -> CloudDocs.Bookmarks {
        let merged = list(base: base.map { flatten($0.roots) }, local: flatten(local.roots), server: flatten(server.roots)) { $0.id.uuidString }
        // A folder deleted on one side takes the things filed in it along,
        // unless they were changed on the other side — then they surface at
        // the top level (tree() rehomes them).
        return CloudDocs.Bookmarks(roots: tree(merged))
    }

    // MARK: - history

    /// Whether a visit from elsewhere is one this Mac already has: the
    /// same place within a second.
    static func sameVisit(_ a: Date, _ b: Date) -> Bool { abs(a.timeIntervalSince(b)) < 1 }
}

// MARK: - settings that may travel

/// The settings that sync: how Copper looks and behaves, nothing else. Not
/// passwords or passkeys, not where downloads go, not the script socket, not
/// keys, accounts, agents or anything with a path in it. See docs/cloud.md.
enum CloudSettingsKeys {
    static let allowed: [String] = [
        "look",             // light / dark / system
        "sheer",            // see-through window
        "sidebar",          // tabs down the left
        "sidebar.right",    // Fork (ardia layout): …or down the right
        "tabs.switching",   // ⌃Tab: the row or most recent
        "tabs.sleep",       // put idle tabs to sleep
        "spaces.swipe",     // which way a swipe moves the column
        "shield",           // block ads and trackers
        "autocorrect",      // correct spelling in pages
        "sections.archive", // when Today rows are archived
        "menu.actions",     // your right-click actions, as JSON (Fork/ContextActions.swift)
    ]

    /// Only the allowed keys, and only values of the expected shape.
    static func filter(_ values: [String: String]) -> [String: String] {
        values.filter { key, value in
            guard allowed.contains(key) else { return false }
            switch key {
            case "look": return ["light", "dark", "system"].contains(value)
            case "tabs.switching": return ["row", "recent"].contains(value)
            case "spaces.swipe": return ["system", "natural", "inverted"].contains(value)
            case "sections.archive": return ["h12", "h24", "h48", "never"].contains(value)
            case "menu.actions": return ContextActions.decode(value) != nil
            default: return value == "true" || value == "false"
            }
        }
    }
}
