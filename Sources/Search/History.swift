import Foundation

// Where you have been, so the field can finish the address for you. Kept in one
// small file next to the app's own settings, written a moment after a visit
// rather than on every keystroke.

struct Suggestion: Identifiable, Equatable {
    /// What you would have typed to get here: no scheme, no www.
    let key: String
    let title: String
    let url: URL
    let kind: Kind
    /// Set when this is a page you already have open somewhere.
    var tab: UUID?
    /// Fork (command-bar-hooks): what Return would do with this row —
    /// "Switch to Tab", "Open", "Run", "Search Google". Drawn muted, on
    /// the right of the row. Empty means the row says nothing about itself.
    var hint: String = ""
    /// Fork: the quiet half of the row — a host, or "· Exowatt" for a page
    /// that is open in another space.
    var detail: String = ""
    /// Fork: an SF Symbol for rows that have no site to take an icon from.
    var glyph: String = ""
    /// Fork: the one piece of a row that must never be truncated away —
    /// "· Exowatt" on a page that is open in another space. Everything else
    /// on the row can be worked out by looking at it; which space it lives in
    /// cannot, so it gives way last.
    var badge: String = ""

    enum Kind {
        /// A page that is open right now.
        case open
        /// Somewhere you have actually been.
        case visited
        /// One of the well-known addresses the field knows from the start.
        case known
        /// Not a place at all — words, and an engine to ask.
        case search
        case bookmark
        case command
    }

    var id: String { key }
}

struct HistoryVisit: Codable {
    var url: String
    var key: String
    var title: String
    var count: Int
    var last: Date
    /// Fork (ardia profiles): the profiles it was visited in, which alone see
    /// it; nil when it was visited in Shared (or before profiles kept their
    /// own history), which every profile sees.
    var profiles: [String]? = nil

    func seen(by viewer: String?) -> Bool { History.sees(profiles, viewer) }
    mutating func widen(_ profile: String?) { profiles = History.widened(profiles, by: profile) }
}

private typealias Visit = HistoryVisit

@MainActor
final class History: ObservableObject {
    private var visits: [String: Visit] = [:] {
        didSet { objectWillChange.send(); generation &+= 1 } // Fork (new-tab-launcher): see `snapshot`, `recent`
    }
    /// Fork (new-tab-launcher): bumped on every change to `visits`, so what
    /// was worked out from history knows when it has gone stale.
    private var generation = 0
    /// Fork (new-tab-launcher): `recent`'s answer, and the history it was for.
    private var lately: (generation: Int, limit: Int, viewer: String?, traces: [Trace])?
    /// Fork (ardia profiles): the profile the last snapshot was taken for.
    private var snapshotViewer: String??
    private var saving = false
    /// Fork (launch): the file is read off the main thread (2 MB of JSON
    /// held the launch's first pass ~13 ms). Until it is in, a save waits
    /// for it — a save before then would write a nearly empty history over
    /// the real one — and a `forget()` drops what comes back.
    private var loaded = false
    private var saveWhenLoaded = false
    private var forgotten = false

    private var loading = false

    init(deferLoad: Bool = false) {
        if deferLoad {
            Launch.shared.whenSettled { [weak self] in self?.load() }
        } else {
            load()
        }
    }

    /// Fork (ardia profiles): whether a window of `viewer` (nil: Shared)
    /// lists a place the `profiles` went to (nil: Shared, everyone's).
    nonisolated static func sees(_ profiles: [String]?, _ viewer: String?) -> Bool {
        guard let profiles else { return true }
        return viewer.map(profiles.contains) ?? false
    }

    /// Fork (ardia profiles): who sees a place once it is visited again in
    /// `profile` — that one too; Shared makes it everyone's.
    nonisolated static func widened(_ profiles: [String]?, by profile: String?) -> [String]? {
        guard let profile, let profiles else { return nil }
        return profiles.contains(profile) ? profiles : profiles + [profile]
    }

    /// How many distinct places are kept, including places brought in from
    /// another browser. The address field uses this to decide whether a first
    /// launch still needs its quiet import nudge.
    var visitCount: Int { visits.count }

    /// Every visit currently held in memory, for sync readers (CloudApply)
    /// without re-reading and decoding history.json on the main thread.
    var allVisits: Dictionary<String, HistoryVisit>.Values { visits.values }

    // MARK: - writing

    func record(_ url: URL, title: String) { record(url, title: title, profile: Profiles.current) }

    /// Fork (ardia profiles): `profile` is the tab's; its places stay its own.
    func record(_ url: URL, title: String, profile: String?) {
        guard url.scheme == "http" || url.scheme == "https" else { return }
        let key = Address.pretty(url).lowercased()
        guard !key.isEmpty else { return }
        let before = generation
        var touched = [key]

        // Reading a deep page is also, in the way that matters here, another
        // visit to the site. Without this, typing three letters offers the
        // article you happened to open last week rather than the front page —
        // and nobody types a domain meaning to land halfway down it.
        if let host = url.host(), key.contains("/") {
            let root = (host.hasPrefix("www.") ? String(host.dropFirst(4)) : host).lowercased()
            touched.append(root)
            var home = visits[root] ?? Visit(
                url: "https://" + root + "/", key: root, title: "", count: 0, last: Date(), profiles: profile.map { [$0] }
            )
            home.count += 1
            home.last = Date()
            home.widen(profile)
            visits[root] = home
        }

        if var seen = visits[key] {
            seen.count += 1
            seen.last = Date()
            seen.url = url.absoluteString
            if !title.isEmpty { seen.title = title }
            seen.widen(profile)
            visits[key] = seen
        } else {
            visits[key] = Visit(
                url: url.absoluteString,
                key: key,
                title: title,
                count: 1,
                last: Date(),
                profiles: profile.map { [$0] }
            )
        }
        fold(touched, since: before)
        save()
    }

    /// Somewhere another browser has been. Counted as it was counted there,
    /// so a site visited daily for a year outranks one seen once — the day
    /// you switch, the field already knows you.
    /// Fork (ardia profiles): `profiles` as iCloud sync carries them; nil
    /// (an import, Copper Cloud) is Shared.
    func take(_ url: URL, title: String, count: Int, last: Date, profiles: [String]? = nil) {
        guard url.scheme == "http" || url.scheme == "https" else { return }
        let key = Address.pretty(url).lowercased()
        guard !key.isEmpty else { return }
        if var seen = visits[key] {
            // Chromium's visit_count is already a total. Taking it twice must
            // not turn a second import into a second lifetime of visits.
            seen.count = max(seen.count, count)
            if last > seen.last { seen.last = last }
            if !title.isEmpty && (seen.title.isEmpty || last >= seen.last) { seen.title = title }
            if let profiles { profiles.forEach { seen.widen($0) } } else { seen.widen(nil) }
            visits[key] = seen
        } else {
            visits[key] = Visit(url: url.absoluteString, key: key, title: title, count: count, last: last, profiles: profiles)
        }
    }

    /// After a batch of `take`s.
    func settle() { save() }

    /// A page's title usually lands a beat after the page does.
    func retitle(_ url: URL, _ title: String) {
        let key = Address.pretty(url).lowercased()
        guard !title.isEmpty, var seen = visits[key], seen.title != title else { return }
        let before = generation
        seen.title = title
        visits[key] = seen
        fold([key], since: before)
        save()
    }

    func forget() {
        forgotten = true
        visits = [:]
        save()
        CloudSync.shared.historyCleared() // Fork (cloud-history-delete): and on Copper Cloud, while history syncs
    }

    /// Everywhere you have been, newest first, for the window that shows it.
    struct Trace: Identifiable, Equatable {
        let key: String
        let title: String
        let url: URL
        let last: Date
        let count: Int

        var id: String { key }
    }

    func everything(matching typed: String = "") -> [Trace] {
        let needle = typed.trimmingCharacters(in: .whitespaces).lowercased()
        let viewer = Profiles.current // Fork (ardia profiles)
        return visits.values
            .filter { $0.seen(by: viewer) }
            // Every visit to a page also credits its domain, so the address
            // field can offer the front door. Those credits have no title of
            // their own, and in a list of where you have been they are a second
            // copy of every line.
            .filter { !($0.title.isEmpty && !$0.key.contains("/")) }
            .filter {
                needle.isEmpty
                    || $0.key.contains(needle)
                    || $0.title.lowercased().contains(needle)
            }
            .sorted { $0.last > $1.last }
            .compactMap { visit in
                URL(string: visit.url).map {
                    Trace(
                        key: visit.key,
                        title: visit.title,
                        url: $0,
                        last: visit.last,
                        count: visit.count
                    )
                }
            }
    }

    /// Fork (new-tab-launcher): the newest `limit` lines of `everything()`,
    /// for the History menu. SwiftUI reads the menu again whenever anything
    /// in the browser changes — every letter typed into ⌘T among them — and
    /// sorting the whole of a 20,000-place history for eight lines held the
    /// main thread for a tenth of a second each time. One pass keeps the
    /// eight, and the answer stands until history changes.
    func recent(_ limit: Int) -> [Trace] {
        let viewer = Profiles.current // Fork (ardia profiles)
        if let lately, lately.generation == generation, lately.limit == limit, lately.viewer == viewer { return lately.traces }
        let kept = History.topRecent(from: visits, limit: limit, viewer: viewer)
        lately = (generation, limit, viewer, kept)
        return kept
    }

    /// `recent`'s order: newest first, the key settling a tie (`fold` keeps the same).
    private nonisolated static func above(_ last: Date, _ key: String, _ trace: Trace) -> Bool {
        last != trace.last ? last > trace.last : key < trace.key
    }

    /// Top `limit` recent traces for `viewer`; callable off the main thread.
    private nonisolated static func topRecent(from visits: [String: Visit], limit: Int, viewer: String?) -> [Trace] {
        var kept: [Trace] = []
        for visit in visits.values where !(visit.title.isEmpty && !visit.key.contains("/")) && visit.seen(by: viewer) {
            if kept.count == limit, let oldest = kept.last, !History.above(visit.last, visit.key, oldest) { continue }
            guard let url = URL(string: visit.url) else { continue }
            let trace = Trace(key: visit.key, title: visit.title, url: url, last: visit.last, count: visit.count)
            kept.insert(trace, at: kept.firstIndex { History.above(trace.last, trace.key, $0) } ?? kept.endIndex)
            if kept.count > limit { kept.removeLast() }
        }
        return kept
    }

    /// Fork (perf): places just visited or retitled, put into `recent`'s
    /// answer in place. Read again from all of history, the History menu's
    /// eight lines cost a scan of every place on each page load (~2 ms per
    /// 10,000 places, perf/manytabs.py).
    private func fold(_ keys: [String], since before: Int) {
        guard var now = lately, now.generation == before else { return }
        for key in Set(keys) {
            let old = now.traces.first { $0.key == key }
            now.traces.removeAll { $0.key == key }
            guard let visit = visits[key], !(visit.title.isEmpty && !visit.key.contains("/")), visit.seen(by: now.viewer),
                  let url = URL(string: visit.url) else {
                if old != nil { lately = nil; return } // one gone: only a full read knows what comes next
                continue
            }
            // Moved down (a place imported with a later date, visited now): one
            // not kept may belong above it — only a full read knows.
            if let old, visit.last < old.last { lately = nil; return }
            let trace = Trace(key: visit.key, title: visit.title, url: url, last: visit.last, count: visit.count)
            now.traces.insert(trace, at: now.traces.firstIndex { History.above(trace.last, trace.key, $0) } ?? now.traces.endIndex)
            if now.traces.count > now.limit { now.traces.removeLast() }
        }
        now.generation = generation
        lately = now
    }

    func forget(_ key: String) {
        visits[key] = nil
        save()
    }

    // MARK: - reading

    /// Fork (new-tab-launcher): one place you have been, as plain values, so
    /// ⌘T can rank the whole of history on another thread while you type.
    /// The lowercased title is worked out here, once, instead of once per
    /// place per keystroke.
    struct Place: Sendable {
        let key: String
        let title: String
        let lowered: String
        let url: String
        let count: Int
        let last: Date
    }

    /// Fork (new-tab-launcher): history as it stands, for ⌘T to flatten and
    /// rank on its own queue. Taking one costs nothing — the dictionary is
    /// shared, and copied only if history changes while it is being read —
    /// so no keystroke waits for twenty thousand places to be listed.
    struct Snapshot: Sendable {
        fileprivate let visits: [String: Visit]
        /// Which history this is: the same number, the same places.
        let generation: Int
        /// Fork (ardia profiles): whose places these are.
        let viewer: String?

        /// Every place, flat, each title lowercased once here rather than
        /// once per keystroke.
        func places() -> [Place] {
            visits.values.filter { $0.seen(by: viewer) }.map {
                Place(key: $0.key, title: $0.title, lowered: $0.title.lowercased(), url: $0.url, count: $0.count, last: $0.last)
            }
        }
    }

    var snapshot: Snapshot {
        // Fork (ardia profiles): another profile's places are another
        // history to whoever kept the last one's, so it is a new generation.
        let viewer = Profiles.current
        if snapshotViewer != .some(viewer) {
            snapshotViewer = viewer
            generation &+= 1
        }
        return Snapshot(visits: visits, generation: generation, viewer: viewer)
    }

    /// Best matches first. A place you have been always beats a place the app
    /// merely knows the name of, and among places you have been, one you go to
    /// often and recently beats one you saw once in March.
    func suggestions(for typed: String, limit: Int = 5) -> [Suggestion] {
        let needle = strip(typed)
        // An empty field proposes nothing. A list of guesses in front of
        // someone who has not yet said what they want is noise, and it is in
        // the way of the one thing they came here to do.
        guard !needle.isEmpty else { return [] }

        let now = Date()
        var scored: [(Suggestion, Double)] = []

        let viewer = Profiles.current // Fork (ardia profiles)
        for visit in visits.values where visit.seen(by: viewer) {
            guard let rank = rank(visit.key, against: needle) else { continue }
            guard let url = URL(string: visit.url) else { continue }
            scored.append((
                Suggestion(key: visit.key, title: visit.title, url: url, kind: .visited),
                // The front door before the room inside it: a bare domain is
                // what a bare domain typed into a field means.
                rank + 4 + History.frecency(visit, now: now) + (visit.key.contains("/") ? 0 : 1.5)
            ))
        }

        // Only where memory has nothing to offer. A list of famous websites is
        // a poor substitute for knowing where someone actually goes.
        for known in History.known where visits[known.0] == nil {
            guard let rank = rank(known.0, against: needle) else { continue }
            guard let url = URL(string: "https://" + known.0) else { continue }
            scored.append((
                Suggestion(key: known.0, title: known.1, url: url, kind: .known),
                rank
            ))
        }

        return scored
            .sorted { $0.1 == $1.1 ? $0.0.key.count < $1.0.key.count : $0.1 > $1.1 }
            .prefix(limit)
            .map(\.0)
    }

    /// What the field should draw greyed out after the caret: the rest of the
    /// best match, or nothing if it doesn't carry on from what was typed.
    func completion(for typed: String, among options: [Suggestion]) -> String? {
        let lower = strip(typed)
        guard !lower.isEmpty, lower.count >= 2 else { return nil }
        for hit in options {
            // The address first: in a field for addresses, "git" carries on
            // to "github.com" before it carries on to a tab called GitHub.
            // Open tabs and bookmarks use their title as the row key, so the
            // title is tried second — a kept page whose name you know is
            // still a page you can reach by typing what you call it.
            let address = strip(Address.pretty(hit.url))
            if address.hasPrefix(lower) {
                let rest = String(address.dropFirst(lower.count))
                if !rest.isEmpty { return rest }
            }
            let key = strip(hit.key)
            if key.hasPrefix(lower) {
                let rest = String(key.dropFirst(lower.count))
                if !rest.isEmpty { return rest }
            }
        }
        return nil
    }

    /// Frecency, plus the same preference for a front door over a room inside
    /// it that the search uses.
    private func standing(_ visit: Visit, now: Date) -> Double {
        History.frecency(visit, now: now) + (visit.key.contains("/") ? 0 : 1.5)
    }

    /// Where the match falls decides most of the ordering: the start of the
    /// host is what people mean, the middle of a path almost never is.
    private func rank(_ key: String, against needle: String) -> Double? {
        if key.hasPrefix(needle) { return 6 }
        let host = key.split(separator: "/").first.map(String.init) ?? key
        // A label of a host is a useful answer too: "linear" finds
        // linear.app and "exo" finds cloud-ems.dev.exowatt.com.
        if host.split(separator: ".").contains(where: { $0.hasPrefix(needle) }) { return 4 }
        // Only from two letters up. A single letter matching anywhere inside
        // a name turns "x" into example.com and netflix.com, which is not what
        // anybody meant by it.
        if needle.count >= 2, host.contains(needle) { return 2 }
        // Deliberately no match on the path. "blog" turning up six articles
        // from three sites is not an answer to anything.
        return nil
    }

    /// Often, and lately. A month-old visit counts for about a third of a
    /// fresh one, which is roughly how long a habit takes to stop being one.
    nonisolated private static func frecency(_ visit: Visit, now: Date) -> Double {
        let days = max(0, now.timeIntervalSince(visit.last) / 86_400)
        return Double(visit.count) * exp(-days / 30)
    }

    private func strip(_ typed: String) -> String {
        var text = typed.trimmingCharacters(in: .whitespaces).lowercased()
        for scheme in ["https://", "http://"] where text.hasPrefix(scheme) {
            text = String(text.dropFirst(scheme.count))
        }
        if text.hasPrefix("www.") { text = String(text.dropFirst(4)) }
        return text
    }

    // MARK: - the file

    private static var folder: URL { Store.folder }
    private static var file: URL { BrowserProfiles.file("history.json") } // Fork (browser-profiles)

    func load() {
        guard !loading && !loaded else { return }
        loading = true
        let file = History.file
        DispatchQueue.global(qos: .utility).async {
            let data = try? Data(contentsOf: file)
            let list = data.flatMap { try? JSONDecoder().decode([Visit].self, from: $0) }
            // Fork (perf): index history and precompute the History menu's top 8
            // off the main thread so a 20k–50k file does not stall launch.
            let map = list.map { Dictionary($0.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a }) }
            let top = map.map { History.topRecent(from: $0, limit: 8, viewer: nil) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self.took(map, top: top, unreadable: data != nil && map == nil) }
            }
        }
    }

    /// The file's visits, under whatever was recorded while it was read:
    /// a place visited meanwhile keeps the file's count on top of its own.
    private func took(_ file: [String: Visit]?, top: [Trace]?, unreadable: Bool) {
        loaded = true
        if unreadable { Store.quarantine(History.file) }
        if var file, !forgotten {
            if visits.isEmpty {
                visits = file
                if let top { lately = (generation, 8, nil, top) }
            } else {
                for (key, new) in visits {
                    if let old = file[key] {
                        var visit = new
                        visit.count += old.count
                        if visit.title.isEmpty { visit.title = old.title }
                        if old.profiles == nil { visit.profiles = nil } else { old.profiles?.forEach { visit.widen($0) } }
                        file[key] = visit
                    } else {
                        file[key] = new
                    }
                }
                visits = file
            }
        }
        if saveWhenLoaded {
            saveWhenLoaded = false
            save()
        }
    }

    private static let writer = DispatchQueue(label: "copper.history.save", qos: .utility)

    /// Coalesced: a busy minute of browsing writes the file once, not thirty
    /// times, and never on the main thread.
    private func save() {
        // Cleared: what the file holds is not coming back, so no waiting to read it.
        guard loaded || forgotten else { saveWhenLoaded = true; return }
        guard !saving else { return }
        saving = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.write() }
    }

    /// Quitting: the save still waiting its second and a half goes now, and
    /// this returns once it is on disk. A history cleared just before is
    /// cleared there too.
    func flush() {
        write()
        History.writer.sync {}
    }

    private func write() {
        guard saving else { return }
        saving = false
        let now = Date()
        let all = visits
        History.writer.async { // one at a time, in order: an older save never lands over a newer one
            // A cap, so the file can't grow without end. What goes is what has
            // been visited least and longest ago.
            // Fork (perf): each visit's score once, not twice per comparison;
            // off the main thread, where 20,000 places held a pass ~10 ms.
            let list = all.values
                .map { (visit: $0, score: History.frecency($0, now: now)) }
                .sorted { $0.score > $1.score }
                .prefix(20_000)
                .map(\.visit)
            guard let data = try? JSONEncoder().encode(list) else { return }
            try? FileManager.default.createDirectory(
                at: History.folder, withIntermediateDirectories: true
            )
            try? data.write(to: History.file, options: .atomic)
        }
    }

    /// Somewhere to start on the first day, before there is any history to go
    /// on. Ranked below anything actually visited, and dropped from the list
    /// the moment you have been there yourself.
    static let known: [(String, String)] = [ // Fork (command-bar-hooks): ⌘K reads it too
        ("google.com", "Google"), ("mail.google.com", "Gmail"),
        ("drive.google.com", "Google Drive"), ("calendar.google.com", "Google Calendar"),
        ("maps.google.com", "Google Maps"), ("youtube.com", "YouTube"),
        ("github.com", "GitHub"), ("figma.com", "Figma"), ("vercel.com", "Vercel"),
        ("notion.so", "Notion"), ("linear.app", "Linear"), ("slack.com", "Slack"),
        ("discord.com", "Discord"), ("x.com", "X"), ("linkedin.com", "LinkedIn"),
        ("instagram.com", "Instagram"), ("reddit.com", "Reddit"),
        ("news.ycombinator.com", "Hacker News"), ("stackoverflow.com", "Stack Overflow"),
        ("claude.ai", "Claude"), ("chatgpt.com", "ChatGPT"),
        ("dribbble.com", "Dribbble"), ("behance.net", "Behance"),
        ("awwwards.com", "Awwwards"), ("mobbin.com", "Mobbin"),
        ("siteinspire.com", "SiteInspire"), ("are.na", "Are.na"),
        ("pinterest.com", "Pinterest"), ("framer.com", "Framer"),
        ("webflow.com", "Webflow"), ("developer.apple.com", "Apple Developer"),
        ("swift.org", "Swift"), ("npmjs.com", "npm"), ("supabase.com", "Supabase"),
        ("stripe.com", "Stripe"), ("shopify.com", "Shopify"),
        ("cloudflare.com", "Cloudflare"), ("netlify.com", "Netlify"),
        ("apple.com", "Apple"), ("spotify.com", "Spotify"), ("netflix.com", "Netflix"),
        ("wikipedia.org", "Wikipedia"), ("deepl.com", "DeepL"), ("loom.com", "Loom"),
        ("amazon.fr", "Amazon"), ("leboncoin.fr", "leboncoin"), ("lemonde.fr", "Le Monde"),
    ]
}
