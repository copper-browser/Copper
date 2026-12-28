import Foundation

// Reading this Mac's state into Cloud documents, and writing merged ones
// back — through the same objects the rest of the app edits (Spaces,
// Preferences, Bookmarks, History), never behind their backs into their
// files. Called by CloudSync on the main actor.

@MainActor
enum CloudApply {
    // MARK: - spaces

    /// Which kept-tab key a live tab answers to. Kept for the run: a tab
    /// that navigates keeps its key, and a tab opened for another Mac's
    /// entry has that entry's key from the start.
    private static var tabKeys: [Tab.ID: String] = [:]

    /// The keys of this space's Saved tabs go, so a note kept by tab
    /// (`CloudIntents.touched`) can't come back under one.
    static func forget(_ space: UUID) {
        let stem = space.uuidString.lowercased() + "|saved|"
        tabKeys = tabKeys.filter { !$0.value.hasPrefix(stem) }
    }

    private struct Kept {
        let tab: Tab
        let space: UUID
        let pinned: Bool
        let url: URL
    }

    /// The spaces one cloud's document speaks for; all of them without a scope.
    private static func spaces(in scope: CloudScope?) -> [Space] {
        Spaces.shared.all.filter { scope?.mine.contains($0.id) ?? true }
    }

    /// The pinned and Saved tabs of every space (of `scope`'s), in row order.
    private static func kept(_ scope: CloudScope? = nil) -> [Kept] {
        let spaces = Spaces.shared
        var out: [Kept] = []
        // Pins belong to no space: key them once, under the first space, not
        // under whichever one the window shows — switching spaces re-keyed
        // every pin, and a document still holding the old keys opened them
        // all again as new pins.
        if scope?.pins ?? true, let anchor = self.spaces(in: scope).first?.id {
            for tab in spaces.pins {
                guard let url = keptURL(of: tab, saved: false) else { continue }
                out.append(Kept(tab: tab, space: anchor, pinned: true, url: url))
            }
        }
        for space in self.spaces(in: scope) {
            // The canonical row, never `browser.tabs`: `current` follows the
            // key window, so with a second window in front the main window's
            // tabs are another space's row — that space's tabs were listed
            // twice and this one's not at all, and every apply reopened all
            // of its kept tabs as unfiled copies (2026-12-01).
            for tab in spaces.row(space.id) where !spaces.pins.contains(where: { $0.id == tab.id }) {
                guard let url = keptURL(of: tab, saved: Sections.shared.isSaved(tab)) else { continue }
                out.append(Kept(tab: tab, space: space.id, pinned: tab.pin != nil, url: url))
            }
        }
        return out
    }

    /// The address a row is kept under in the document, or nil for one that
    /// isn't kept: a favourite or a Saved row on a web page, asleep or awake
    /// — a Saved tab closed with ⌘W is put down, not closed, and stays kept
    /// (Fork/Sections.swift); only taking it out of Saved deletes it.
    static func keptURL(of tab: Tab, saved: Bool) -> URL? {
        guard !tab.shy, !tab.bench, tab.pin != nil || saved,
              let url = tab.pending ?? tab.address, url.scheme?.hasPrefix("http") == true else { return nil }
        return url
    }

    private static func stem(space: UUID, pinned: Bool, url: URL) -> String {
        "\(space.uuidString.lowercased())|\(pinned ? "pin" : "saved")|\(url.host()?.lowercased() ?? "")"
    }

    /// The key `tab` is kept under now, or nil: this run's, else the synced
    /// document's entry at its address — or at its site, when the document
    /// keeps only one there. For `CloudIntents`, before an edit changes it.
    static func key(of tab: Tab, base: @autoclosure () -> CloudDocs.Spaces?) -> String? {
        if let key = tabKeys[tab.id] { return key }
        let pinned = tab.pin != nil
        guard let space = pinned ? spaces(in: Clouds.shared.scope(for: .shared)).first?.id : Spaces.shared.spaceID(of: tab),
              let url = keptURL(of: tab, saved: Sections.shared.isSaved(tab)) else { return nil }
        let s = stem(space: space, pinned: pinned, url: pinned ? tab.home ?? url : url)
        let at = (pinned ? tab.home ?? url : url).absoluteString
        let entries = base().map { $0.tabs + ($0.extra ?? []) }?.filter { $0.key.hasPrefix(s + "|") } ?? []
        if let exact = entries.first(where: { $0.url == at }) { return exact.key }
        // By site only for a Saved tab or a pin from an older session, and only
        // when nothing else could be meant: one entry, no other pin here on it.
        guard entries.count == 1, !pinned || tab.homeGuessed && kept().filter({ $0.pinned && CloudMerge.site(($0.tab.home ?? $0.url).absoluteString) == CloudMerge.site(at) }).count == 1 else { return nil }
        return entries[0].key
    }

    /// This Mac's spaces document as it may be sent: its live state, held to
    /// what was changed here by hand (`CloudMerge.intended`).
    /// With several clouds, `scope`'s part of it (Clouds.swift).
    static func spaces(_ browser: Browser, base: CloudDocs.Spaces?, scope: CloudScope? = nil) -> CloudDocs.Spaces {
        let doc = live(browser, base: base, scope: scope)
        let intents = CloudIntents.shared
        intents.resolve(tabKeys, all: scope == nil)
        let keys = Set(intents.keys.keys), folders = Set(intents.folders.keys), deleted = Set(intents.spaces.keys)
        return scope?.sent(doc, base: base, keys: keys, folders: folders, deleted: deleted)
            ?? CloudMerge.intended(doc, base: base, tabs: keys, folders: folders, spaces: deleted)
    }

    /// This Mac's spaces document, as it is here. `base` is the last one
    /// synced: a tab it already had keeps that entry's key, address and title.
    static func live(_ browser: Browser, base: CloudDocs.Spaces?, scope: CloudScope? = nil) -> CloudDocs.Spaces {
        // Pins sync one per site (CloudMerge.onePinPerSite); copies an older
        // build opened here close before this Mac says what it has.
        Spaces.shared.cloudFoldPins(browser: browser)
        let list = kept(scope)
        let baseBy = Dictionary((base.map { $0.tabs + ($0.extra ?? []) } ?? []).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        var used = Set<String>()
        var keyFor: [Tab.ID: String] = [:]
        // 1. Keys this run already knows, while they still describe the tab.
        // Same space and section is enough: a pinned tab that wandered off
        // to another site is still the same pin.
        for item in list {
            if let key = tabKeys[item.tab.id], !used.contains(key),
               key.hasPrefix("\(item.space.uuidString.lowercased())|\(item.pinned ? "pin" : "saved")|") {
                keyFor[item.tab.id] = key
                used.insert(key)
            }
        }
        // 2. The base's entries: same address first — a pin's is where it was
        // pinned, never where it has browsed — then, for a Saved tab or a pin
        // from a session before homes were kept, same site, when the site
        // leaves no doubt for a pin (one entry, one such pin).
        let baseTabs = base?.tabs ?? [], baseExtra = base?.extra ?? []
        func place(_ item: Kept) -> URL { item.pinned ? item.tab.home ?? item.url : item.url }
        for exact in [true, false] {
            for item in list where keyFor[item.tab.id] == nil {
                let s = stem(space: item.space, pinned: item.pinned, url: place(item))
                // A guessed home is the site's one pin, never one of its others.
                let open = (exact && !item.tab.homeGuessed ? baseTabs + baseExtra : baseTabs).filter { !used.contains($0.key) && $0.key.hasPrefix(s + "|") }
                if !exact, item.pinned, !item.tab.homeGuessed || open.count != 1 || list.filter({ keyFor[$0.tab.id] == nil && $0.pinned
                    && $0.tab.homeGuessed && stem(space: $0.space, pinned: true, url: place($0)) == s }).count != 1 { continue }
                if let entry = open.first(where: { !exact || $0.url == place(item).absoluteString }) {
                    keyFor[item.tab.id] = entry.key
                    used.insert(entry.key)
                }
            }
        }
        // A pin from an older session takes the address it was synced at as
        // where it was pinned; one whose site the base doesn't pin is pinned
        // where it is. Otherwise it stays a guess until that is clear.
        if base != nil {
            for item in list where item.pinned && item.tab.homeGuessed {
                if let entry = keyFor[item.tab.id].flatMap({ baseBy[$0] }), let url = URL(string: entry.url) {
                    item.tab.settle(home: url)
                } else if !baseTabs.contains(where: { $0.pinned && !used.contains($0.key) && CloudMerge.site($0.url) == CloudMerge.site(place(item).absoluteString) }) {
                    item.tab.settle(home: place(item))
                }
            }
        }
        // 3. New ones: the site and the address.
        for item in list where keyFor[item.tab.id] == nil {
            let url = place(item)
            var key = stem(space: item.space, pinned: item.pinned, url: url) + "|" + url.absoluteString
            var n = 2
            while used.contains(key) { key = stem(space: item.space, pinned: item.pinned, url: url) + "|\(url.absoluteString)#\(n)"; n += 1 }
            keyFor[item.tab.id] = key
            used.insert(key)
        }
        // Another cloud's tabs keep the keys its own documents gave them.
        tabKeys = scope.map { scope in tabKeys.filter { !scope.speaks(for: $0.value) }.merging(keyFor) { $1 } } ?? keyFor
        let tabs = list.compactMap { item -> CloudDocs.KeptTab? in
            guard let key = keyFor[item.tab.id] else { return nil }
            let group = Groups.shared.membership[item.tab.id]
            if let was = baseBy[key] {
                return CloudDocs.KeptTab(key: key, space: item.space, url: was.url, title: was.title, pinned: item.pinned, pin: item.tab.pin ?? was.pin, group: group)
            }
            return CloudDocs.KeptTab(key: key, space: item.space, url: place(item).absoluteString,
                                     title: item.tab.title, pinned: item.pinned, pin: item.tab.pin, group: group)
        }
        // Sorted, not in row order: dragging a pin along the row is this
        // Mac's business, and two Macs that order a row differently must
        // not take turns sending their order back and forth.
        let filed = Set(tabs.compactMap(\.group)), held = Set(Groups.shared.membership.values)
        let folders = Groups.shared.all.filter { folder in
            guard let scope else { return true }
            return filed.contains(folder.id) || folder.space.map(scope.mine.contains) ?? (scope.pins && !held.contains(folder.id))
        }.map {
            CloudDocs.Folder(id: $0.id, name: $0.name, hue: $0.hue, space: $0.space, slot: $0.slot)
        }
        // One pin per site in `tabs`, which every build agrees on — the one
        // synced there, else the lowest key — and the site's others as `extra`.
        let primary = Set(base?.tabs.filter(\.pinned).map(\.key) ?? []), other = Set(baseExtra.map(\.key))
        var lead: [String: String] = [:]
        for tab in tabs where tab.pinned && !other.contains(tab.key) {
            let site = CloudMerge.site(tab.url)
            if let was = lead[site], primary.contains(was) || (!primary.contains(tab.key) && was < tab.key) { continue }
            lead[site] = tab.key
        }
        let sent = tabs.filter { !$0.pinned || lead[CloudMerge.site($0.url)] == $0.key }
        let extra = CloudMerge.extras(tabs.filter { $0.pinned && lead[CloudMerge.site($0.url)] != $0.key }, folded: [], kept: sent)
        return CloudDocs.Spaces(spaces: spaces(in: scope), tabs: sent.sorted { $0.key < $1.key }, groups: folders,
                                extra: extra.isEmpty && base?.extra == nil ? nil : extra)
    }

    /// Make this Mac's spaces the merged document's: spaces added, edited,
    /// ordered, and those gone removed (their Today tabs move to a
    /// neighbour); kept tabs opened, asleep, or closed.
    static func apply(spaces doc: CloudDocs.Spaces, base: CloudDocs.Spaces?, in browser: Browser, scope: CloudScope? = nil) {
        guard browser.primary else { return }
        let blank = doc.spaces.isEmpty
        var doc = scope?.received(doc) ?? doc
        let base = base.map { scope?.received($0) ?? $0 }
        let elsewhere = scope?.others ?? []
        doc.tabs = CloudMerge.oneSavedPerAddress(CloudMerge.onePinPerSite(doc.tabs))
        let shelf = Spaces.shared
        let wanted = Set(doc.spaces.map(\.id))
        // A space this Mac made and never synced, named like one in the
        // document that isn't here, is that space: it takes the document's
        // id (the merge already counted it so), its tabs and all.
        if base == nil {
            for (old, new) in CloudMerge.sameNamed(local: shelf.all.filter { !elsewhere.contains($0.id) }, server: doc.spaces) where wanted.contains(new) {
                shelf.cloudRekey(old, to: new)
                tabKeys = tabKeys.mapValues { key in
                    let prefix = old.uuidString.lowercased()
                    return key.hasPrefix(prefix) ? new.uuidString.lowercased() + key.dropFirst(prefix.count) : key
                }
            }
        }
        // As it is here, not as it may be sent: a kept tab missing here
        // that the document still has opens again.
        let local = live(browser, base: base, scope: scope)
        let localKeys = Dictionary((local.tabs + (local.extra ?? [])).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
        // nil: an older build's document, which says nothing of a site's other pins.
        let docExtra = doc.extra ?? []
        let docKeys = Set((doc.tabs + docExtra).map(\.key))
        let localExtra = Set((local.extra ?? []).map(\.key))

        if !doc.spaces.isEmpty { shelf.cloudAdopt(doc.spaces, beside: elsewhere) }

        // Kept tabs gone from the document: close them here.
        let byKey = Dictionary(tabKeys.map { ($0.value, $0.key) }, uniquingKeysWith: { a, _ in a })
        var live: [Tab.ID: Tab] = [:]
        for item in kept(scope) { live[item.tab.id] = item.tab }
        // Only ones the base had: a tab kept here since the last sync is new,
        // not deleted, and never closed by a document that hasn't seen it.
        let baseKeys = Set(base.map { $0.tabs + ($0.extra ?? []) }?.map(\.key) ?? [])
        // A site's pin the document still pins under another key is not
        // gone: it takes that key below rather than closing and reopening.
        // Nor is another pin at an address the document still pins.
        let docPinSites = Set(doc.tabs.filter(\.pinned).map { CloudMerge.site($0.url) })
        let docPins = Set((doc.tabs + docExtra).filter(\.pinned).map(\.url))
        for (key, entry) in localKeys where !docKeys.contains(key) && baseKeys.contains(key)
            && !(localExtra.contains(key) && doc.extra == nil) && !(entry.pinned && docPins.contains(entry.url))
            && !(entry.pinned && !localExtra.contains(key) && docPinSites.contains(CloudMerge.site(entry.url))) {
            if let id = byKey[key], let tab = live[id] { shelf.cloudClose(tab, browser: browser) }
        }
        // Kept tabs new in the document: open them, asleep.
        for entry in doc.tabs where localKeys[entry.key] == nil {
            guard let url = URL(string: entry.url), url.scheme?.hasPrefix("http") == true else { continue }
            // A pin for a site already pinned here is that pin under another
            // key (an older build keyed pins by the space on screen): adopt
            // the key rather than pin the site a second time.
            // Never a second pin for a site: it takes the key if it has none
            // the document still holds.
            // A site's other pins are never taken for it; one pinned at its
            // address is it.
            if entry.pinned, adopt(entry, docKeys: docKeys, others: localExtra.union(docExtra.map(\.key)), synced: baseKeys) { continue }
            let pin = entry.pinned ? (entry.pin ?? Address.pretty(url).prefix(1).uppercased()) : nil
            if let tab = shelf.cloudOpen(url, title: entry.title, pin: pin, in: entry.space, browser: browser) {
                tabKeys[tab.id] = entry.key
            }
        }

        // A site's other pins new in the document: a pin here at the same
        // address is that pin; otherwise it opens.
        for entry in docExtra where localKeys[entry.key] == nil && entry.pinned {
            guard let url = URL(string: entry.url), url.scheme?.hasPrefix("http") == true else { continue }
            if let same = kept().first(where: { $0.pinned && ($0.tab.home ?? $0.url).absoluteString == entry.url }) {
                if tabKeys[same.tab.id].map({ !docKeys.contains($0) }) ?? true { tabKeys[same.tab.id] = entry.key }
                continue
            }
            if let tab = shelf.cloudOpen(url, title: entry.title, pin: entry.pin ?? Address.pretty(url).prefix(1).uppercased(), in: entry.space, browser: browser) {
                tabKeys[tab.id] = entry.key
            }
        }

        // Folders, then which folder each kept tab is filed in — only when
        // the document says (one from an older build has no folders at all,
        // and must not empty this Mac's).
        if let folders = doc.groups {
            let gone = Set(base?.groups?.map(\.id) ?? []).subtracting(folders.map(\.id))
            Groups.shared.cloudAdopt(folders, removed: gone)
            let byKey = Dictionary((doc.tabs + docExtra).map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            for item in kept(scope) {
                guard let key = tabKeys[item.tab.id], let entry = byKey[key] else { continue }
                Groups.shared.cloudFile(item.tab, in: entry.group)
            }
        }

        // Spaces gone from the document, last: their kept tabs are already
        // closed, and whatever is left in Today goes next door.
        let synced = Set(base?.spaces.map(\.id) ?? [])
        for space in shelf.all where !wanted.contains(space.id) && synced.contains(space.id) && !blank {
            guard shelf.all.count > 1 else { break }
            var neighbour = shelf.neighbour(of: space.id)?.id
            if let scope {
                // What is left in it goes next door only within its own cloud.
                neighbour = shelf.all.last { $0.id != space.id && scope.mine.contains($0.id) && wanted.contains($0.id) }?.id
                if neighbour == nil, shelf.row(space.id).contains(where: { !$0.isBlank }) { Clouds.shared.strand(space.id); continue }
            }
            shelf.remove(space.id, in: browser, movingTabsTo: neighbour)
        }
    }

    /// A site's one pin in the document, new here: the pin here pinned at its
    /// address takes its key; else this site's pin synced under a key the
    /// document no longer holds (another build re-keyed it) — never one of
    /// the site's other pins (`others`), never one not synced yet (it is
    /// another pin). False: it is new here, and opens.
    private static func adopt(_ entry: CloudDocs.KeptTab, docKeys: Set<String>, others: Set<String>, synced: Set<String>) -> Bool {
        let pins = kept().filter { $0.pinned && CloudMerge.site(($0.tab.home ?? $0.url).absoluteString) == CloudMerge.site(entry.url) }
        let free = { (tab: Tab) in tabKeys[tab.id].map { !docKeys.contains($0) && !others.contains($0) } ?? true }
        // Pinned at its address: it, whatever it was filed as here.
        if let same = pins.first(where: { ($0.tab.home ?? $0.url).absoluteString == entry.url }) {
            if tabKeys[same.tab.id].map({ !docKeys.contains($0) }) ?? true { tabKeys[same.tab.id] = entry.key }
            return true
        }
        guard let rekeyed = pins.first(where: { free($0.tab) && tabKeys[$0.tab.id].map(synced.contains) == true }) else { return false }
        tabKeys[rekeyed.tab.id] = entry.key
        return true
    }

    // MARK: - settings

    static func settings(_ browser: Browser, base: CloudDocs.Settings? = nil) -> CloudDocs.Settings {
        let p = browser.prefs
        var values: [String: String] = [
            "look": p.look.rawValue,
            "sheer": String(p.sheer),
            "sidebar": String(p.sidebar),
            "sidebar.right": String(p.sideRight), // Fork (ardia layout)
            "tabs.switching": p.tabSwitching.rawValue,
            "tabs.sleep": String(p.sleepsTabs),
            "spaces.swipe": p.swipeDirection.rawValue,
            "shield": String(p.shielded),
            "autocorrect": String(p.autocorrect),
            "sections.archive": Sections.shared.archive.rawValue,
        ]
        // Fork (ctx-actions): a Mac that never had right-click actions passes the others' on, not an empty list over them.
        values[ContextActions.key] = Store.settings.string(forKey: ContextActions.key) ?? base?.values[ContextActions.key]
        return CloudDocs.Settings(values: CloudSettingsKeys.filter(values))
    }

    static func apply(settings doc: CloudDocs.Settings, in browser: Browser) {
        let p = browser.prefs
        let values = CloudSettingsKeys.filter(doc.values)
        func bool(_ key: String) -> Bool? { values[key].map { $0 == "true" } }
        if let v = values["look"].flatMap(Look.init(rawValue:)), v != p.look { p.look = v }
        if let v = bool("sidebar"), v != p.sidebar { p.sidebar = v }
        if let v = bool("sidebar.right"), v != p.sideRight { p.sideRight = v }
        if let v = bool("sheer"), v != p.sheer { p.sheer = v }
        if let v = values["tabs.switching"].flatMap(TabSwitching.init(rawValue:)), v != p.tabSwitching { p.tabSwitching = v }
        if let v = bool("tabs.sleep"), v != p.sleepsTabs { p.sleepsTabs = v }
        if let v = values["spaces.swipe"].flatMap(SwipeDirection.init(rawValue:)), v != p.swipeDirection { p.swipeDirection = v }
        if let v = bool("shield"), v != p.shielded { p.shielded = v }
        if let v = bool("autocorrect"), v != p.autocorrect { p.autocorrect = v }
        if let v = values["sections.archive"].flatMap(Sections.Archive.init(rawValue:)), v != Sections.shared.archive { Sections.shared.archive = v }
        if let v = values[ContextActions.key].flatMap(ContextActions.decode), v != ContextActions.shared.all { ContextActions.shared.all = v }
    }

    // MARK: - bookmarks

    static func bookmarks(_ browser: Browser) -> CloudDocs.Bookmarks {
        CloudDocs.Bookmarks(roots: browser.bookmarks.roots)
    }

    /// The whole tree, ids kept, in one write (`Bookmarks.replace`): a
    /// remove-and-insert per node would be a save per node, and those race
    /// each other to the file — the last to land, not the last made, wins.
    static func apply(bookmarks doc: CloudDocs.Bookmarks, in browser: Browser) {
        let bookmarks = browser.bookmarks
        guard bookmarks.roots != doc.roots else { return }
        bookmarks.replace(doc.roots)
    }

    // MARK: - open tabs

    /// Every window's ordinary tabs, and the parked rows' — not pins, not
    /// private or bench tabs, not blank ones.
    static func openTabs(device: String, scope: CloudScope? = nil) -> CloudDocs.Tabs {
        var out: [CloudDocs.Tabs.Open] = []
        let names = Dictionary(Spaces.shared.all.map { ($0.id, $0.title) }, uniquingKeysWith: { a, _ in a })
        func add(_ tabs: [Tab], space: String?, active: Tab.ID?) {
            for tab in tabs where tab.pin == nil && !tab.shy && !tab.bench {
                guard let url = tab.pending ?? tab.address, url.scheme?.hasPrefix("http") == true else { continue }
                out.append(.init(url: url.absoluteString, title: tab.title, space: space, active: tab.id == active ? true : nil))
            }
        }
        // A space that lives elsewhere is no business of this cloud's.
        func told(_ space: UUID) -> Bool { scope?.mine.contains(space) ?? true }
        for window in Windows.all where told(Spaces.shared.current(in: window)) {
            add(window.tabs, space: window.primary ? names[Spaces.shared.current] : nil, active: window.activeID)
        }
        for space in Spaces.shared.all where space.id != Spaces.shared.current && told(space.id) {
            add(Spaces.shared.parkedRow(space.id) ?? [], space: names[space.id], active: nil)
        }
        return CloudDocs.Tabs(device: device, updated: Date().timeIntervalSince1970, tabs: Array(out.prefix(500)))
    }

    // MARK: - history

    /// A place as history.json keeps it. Read straight from the live History
    /// store when available (avoiding a ~15 ms main-thread JSON decode of
    /// history.json on every sync), falling back to disk if no window exists.
    typealias Visit = HistoryVisit

    static var historyFile: URL { BrowserProfiles.file("history.json") } // the browser profile's (History.swift)

    static func visits(from history: History? = nil) -> [Visit] {
        if let history = history ?? Windows.all.first?.history { return Array(history.allVisits) }
        return Store.readJSON([Visit].self, from: historyFile) ?? []
    }

    /// Nonisolated: a delete matches cloud rows against it off the main
    /// thread (CloudHistoryDelete).
    nonisolated static func historyKey(_ url: URL) -> String { Address.pretty(url).lowercased() }
}
