import Foundation
import Testing
@testable import Search

// Moved out of Sources/Search/Fork/Cloud/CloudBench.swift (CloudSelfTest) so
// pure unit tests live in the test target rather than shipping inside the
// release browser binary.

@Suite("Cloud sync & history")
struct CloudSyncTests {
    @Test func linkAndPairingCodes() {
        let fp = String(repeating: "ab", count: 32)
        let a = Cloud.parseLinkCode("copper-cloud://cloud.example.com:8443/#k=KEY_abc-123&fp=\(fp)")
        #expect(a?.url.absoluteString == "https://cloud.example.com:8443" && a?.key == "KEY_abc-123" && a?.fingerprint == fp)
        let b = Cloud.parseLinkCode("  copper-cloud://10.0.0.5:443/#k=abc\n")
        #expect(b?.url.absoluteString == "https://10.0.0.5:443" && b?.fingerprint == nil)
        let c = Cloud.parseLinkCode("copper-cloud://h:1/#k=x&fp=" + Array(repeating: "AB", count: 32).joined(separator: ":"))
        #expect(c?.fingerprint == fp)
        #expect(Cloud.parseLinkCode("copper-cloud://h:1/#k=x&fp=1234") == nil)
        #expect(Cloud.parseLinkCode("copper-cloud://h:1/") == nil)
        #expect(Cloud.parseLinkCode("http://evil.example.com:80/#k=x") == nil)
        #expect(Cloud.parseLinkCode("http://127.0.0.1:8443/#k=x")?.url.absoluteString == "http://127.0.0.1:8443")
        #expect(Cloud.parseLinkCode("copper-cloud://127.0.0.1:8443/#k=x&tls=off")?.url.scheme == "http")
        #expect(Cloud.parseLinkCode("copper-cloud://[::1]:8443/#k=x")?.host == "[::1]:8443")
        #expect(Cloud.link(address: "cloud.example.com", key: "k", fingerprint: "")?.url.absoluteString == "https://cloud.example.com")
        if let a { #expect(Cloud.parseLinkCode(a.code) == a) }
        let access = Cloud.parseLinkCode("copper-cloud://cloud.example.com:443/#k=ck_" + String(repeating: "Zz9-_", count: 8) + "&fp=\(fp)")
        #expect(access?.key.hasPrefix("ck_") == true && access?.fingerprint == fp)

        let secret = "cp_" + String(repeating: "aB3-_", count: 6) + "xY"
        let p = Cloud.parseCode("copper-cloud://cloud.example.com:8443/#p=\(secret)&fp=\(fp)")
        if case .pairing(let code)? = p {
            #expect(code.url.absoluteString == "https://cloud.example.com:8443" && code.code == secret && code.fingerprint == fp)
            #expect(Cloud.parseCode(code.link) == p)
        } else {
            Issue.record("pair: copper-cloud with fp")
        }
        #expect(Cloud.parseLinkCode("copper-cloud://cloud.example.com:8443/#p=\(secret)&fp=\(fp)") == nil)
        if case .link? = Cloud.parseCode(a?.code ?? "") {} else { Issue.record("pair: link code still reads") }
        if case .pairing(let code)? = Cloud.parseCode(" copper-cloud://[::1]:8443/#p=\(secret)\n") {
            #expect(code.host == "[::1]:8443" && code.fingerprint == nil)
        } else { Issue.record("pair: ipv6") }
        if case .pairing(let code)? = Cloud.parseCode("http://127.0.0.1:9/#p=\(secret)") {
            #expect(code.url.absoluteString == "http://127.0.0.1:9")
        } else { Issue.record("pair: loopback http") }
        #expect(Cloud.parseCode("http://evil.example.com/#p=\(secret)") == nil)
        #expect(Cloud.parseCode("copper-cloud://h:1/#p=\(secret)&fp=12") == nil)
        #expect(Cloud.parseCode(secret) == nil)
        if let a, case .pairing(let code)? = Cloud.parseCode(secret, linkedTo: a) {
            #expect(code.url == a.url && code.fingerprint == a.fingerprint)
        } else { Issue.record("pair: bare code on linked instance") }
        #expect(Cloud.pairFailure(Cloud.Failure(status: 401, code: "pairing_code", message: "unauthorized")).message.contains("10 minutes"))
        #expect(CloudPairing.left(599.2) == "10:00" && CloudPairing.left(61) == "1:01" && CloudPairing.left(-3) == "0:00")
    }

    @Test func settingsAllowlistAndMerges() {
        let filtered = CloudSettingsKeys.filter([
            "look": "dark", "sidebar": "true", "downloads": "/tmp", "passwords.save": "true", "bench": "true",
            "glyph": "weird", "shield": "false", "passkeys": "true", "sections.archive": "h48",
        ])
        #expect(filtered == ["look": "dark", "sidebar": "true", "shield": "false", "sections.archive": "h48"])

        struct Item: Equatable { var id: String; var v: Int }
        let base = [Item(id: "a", v: 1), Item(id: "b", v: 1), Item(id: "c", v: 1)]
        let local = [Item(id: "a", v: 2), Item(id: "c", v: 1), Item(id: "d", v: 1)]
        let server = [Item(id: "a", v: 1), Item(id: "b", v: 3), Item(id: "c", v: 5), Item(id: "e", v: 1)]
        let merged = CloudMerge.list(base: base, local: local, server: server) { $0.id }
        #expect(merged.first { $0.id == "a" }?.v == 2)
        #expect(merged.first { $0.id == "b" }?.v == 3)
        #expect(merged.first { $0.id == "c" }?.v == 5)
        #expect(merged.contains { $0.id == "d" } && merged.contains { $0.id == "e" })
        let deleted = CloudMerge.list(base: base, local: [base[0], base[2]], server: base) { $0.id }
        #expect(deleted.map(\.id) == ["a", "c"])
        let union = CloudMerge.list(base: nil, local: [Item(id: "x", v: 1), Item(id: "y", v: 1)], server: [Item(id: "y", v: 9)]) { $0.id }
        #expect(union.map(\.id) == ["y", "x"] && union[0].v == 9)
        let reordered = CloudMerge.list(base: base, local: [base[2], base[0], base[1]], server: base) { $0.id }
        #expect(reordered.map(\.id) == ["c", "a", "b"])

        let s = CloudMerge.settings(base: .init(values: ["look": "light", "sidebar": "true"]),
                                    local: .init(values: ["look": "dark", "sidebar": "true"]),
                                    server: .init(values: ["look": "light", "sidebar": "false"]))
        #expect(s.values == ["look": "dark", "sidebar": "false"])
        let s2 = CloudMerge.settings(base: .init(values: ["look": "light"]), local: .init(values: ["look": "dark"]), server: .init(values: ["look": "system"]))
        #expect(s2.values["look"] == "system")

        let folder = UUID(), site1 = UUID(), site2 = UUID(), site3 = UUID(), site4 = UUID()
        let tree: [Bookmark] = [
            Bookmark(id: folder, title: "Work", url: nil, children: [Bookmark(id: site1, title: "One", url: "https://one.example", children: nil)]),
            Bookmark(id: site2, title: "Two", url: "https://two.example", children: nil),
        ]
        #expect(CloudMerge.tree(CloudMerge.flatten(tree)) == tree)
        var mine = tree
        mine.append(Bookmark(id: site3, title: "Three", url: "https://three.example", children: nil))
        var theirs = tree
        theirs[0].children?.append(Bookmark(id: site4, title: "Four", url: "https://four.example", children: nil))
        theirs[1].title = "Two (renamed)"
        let mb = CloudMerge.bookmarks(base: .init(roots: tree), local: .init(roots: mine), server: .init(roots: theirs))
        let flat = CloudMerge.flatten(mb.roots)
        #expect(flat.count == 5)
        #expect(flat.first { $0.id == site4 }?.parent == folder)
        #expect(flat.first { $0.id == site2 }?.title == "Two (renamed)")
        let orphan = CloudMerge.tree([CloudMerge.Node(id: site1, parent: UUID(), title: "Lost", url: "https://x.example")])
        #expect(orphan.count == 1 && orphan[0].id == site1)
        let loop = CloudMerge.tree([CloudMerge.Node(id: folder, parent: site3, title: "A", url: nil),
                                    CloudMerge.Node(id: site3, parent: folder, title: "B", url: nil)])
        #expect(CloudMerge.flatten(loop).count == 2)

        let home = Space(name: "Home"), work = Space(name: "Work")
        let pinA = CloudDocs.KeptTab(key: "\(work.id)|pin|a|0", space: work.id, url: "https://a.example", title: "A", pinned: true, pin: "A")
        let sb = CloudDocs.Spaces(spaces: [home, work], tabs: [pinA])
        let sm = CloudMerge.spaces(base: sb, local: sb, server: CloudDocs.Spaces(spaces: [home], tabs: [pinA]))
        #expect(sm.spaces == [home] && sm.tabs.isEmpty)

        let homeA = Space(name: "Home"), homeB = Space(name: "home")
        let pinB = CloudDocs.KeptTab(key: "\(homeB.id.uuidString.lowercased())|pin|b|https://b.example", space: homeB.id, url: "https://b.example", title: "B", pinned: true, pin: "B")
        let first = CloudMerge.spaces(base: nil, local: CloudDocs.Spaces(spaces: [homeB], tabs: [pinB]), server: CloudDocs.Spaces(spaces: [homeA], tabs: []))
        #expect(first.spaces.map(\.id) == [homeA.id] && first.tabs.first?.space == homeA.id
              && first.tabs.first?.key.hasPrefix(homeA.id.uuidString.lowercased()) == true)

        let ex = CloudDocs.Folder(id: UUID(), name: "Exowatt", hue: 0.03, space: work.id, slot: nil)
        let exApps = CloudDocs.Folder(id: UUID(), name: "Exowatt › Apps", hue: 0.03, space: nil, slot: nil)
        var filed = pinA
        filed.group = exApps.id
        let fb = CloudDocs.Spaces(spaces: [home, work], tabs: [pinA], groups: [ex])
        let fm = CloudMerge.spaces(base: fb, local: fb, server: CloudDocs.Spaces(spaces: [home, work], tabs: [filed], groups: [ex, exApps]))
        #expect(fm.groups == [ex, exApps] && fm.tabs.first?.group == exApps.id)
        let old = CloudMerge.spaces(base: fb, local: fb, server: CloudDocs.Spaces(spaces: [home, work], tabs: [pinA]))
        #expect(old.groups == [ex])
        let mineFiled = CloudDocs.Spaces(spaces: [home, work], tabs: [filed], groups: [ex, exApps])
        let older = CloudMerge.spaces(base: mineFiled, local: mineFiled, server: CloudDocs.Spaces(spaces: [home, work], tabs: [pinA]))
        #expect(older.tabs.first?.group == exApps.id)
        let json = try? JSONDecoder().decode(CloudDocs.Spaces.self, from: Data(#"{"v":1,"spaces":[],"tabs":[]}"#.utf8))
        #expect(json != nil && json?.groups == nil)
    }

    @Test func rfc3339DateAndStamp() {
        let now = Date()
        #expect(CloudMerge.sameVisit(now, now.addingTimeInterval(0.6)) && !CloudMerge.sameVisit(now, now.addingTimeInterval(1.5)))
        #expect(CloudSync.date(CloudSync.stamp(now)).map { abs($0.timeIntervalSince(now)) < 0.01 } == true)
        #expect(CloudSync.date("2026-10-07T10:00:00+02:00") == CloudSync.date("2026-10-07T08:00:00Z"))
        #expect(CloudSync.date("2033-05-18T03:33:20Z") == Date(timeIntervalSince1970: 2_000_000_000))
        #expect(CloudSync.date("1970-01-01T00:00:00.000Z") == Date(timeIntervalSince1970: 0))
        #expect(CloudSync.date("1601-01-01T00:00:00.000Z") == Date(timeIntervalSince1970: CloudHistory.earliest))
        #expect(CloudSync.stamp(Date(timeIntervalSince1970: CloudHistory.earliest)) == "1601-01-01T00:00:00.000Z")
        #expect(CloudSync.date("not-a-date") == nil)
        #expect(AddonTime.text(Date(timeIntervalSince1970: 2_000_000_000)) == "2033-05-18T03:33:20Z")
    }

    @Test func historyPush() {
        typealias H = CloudHistory
        let now = 2_000_000_000.0
        let start = now - 100_000
        func visits(_ count: Int, at: ((Int) -> Double)? = nil) -> [H.Visit] {
            (0..<count).map { H.Visit(key: "site\($0).example/p", url: "https://site\($0).example/p", title: "Page \($0)", at: at?($0) ?? start + Double($0) + 1) }
        }
        func fields(_ entry: Data) -> [String: Any] {
            (try? JSONSerialization.jsonObject(with: entry)) as? [String: Any] ?? [:]
        }
        func refusal(_ message: String, _ status: Int = 400) -> Cloud.Failure {
            Cloud.Failure(status: status, code: status == 400 ? "bad_request" : "payload_too_large", message: message)
        }
        func server040(entryBytes: Int = 16_384, batch: Int = 2_000) -> ([Data]) throws -> [(index: Int, why: String)] {
            return { entries in
                if H.body(entries).count > batch * (entryBytes + 8) + 1_024 { throw refusal("payload too large", 413) }
                if entries.count > batch { throw refusal("at most \(batch) entries per request") }
                for (i, entry) in entries.enumerated() {
                    if entry.count > entryBytes { throw refusal("entry \(i) exceeds \(entryBytes) bytes") }
                    if entry.first != UInt8(ascii: "{") { throw refusal("entry \(i) must be a JSON object") }
                    let object = fields(entry)
                    if object.isEmpty { throw refusal("entry \(i): expected value") }
                    if let at = object["visited_at"] as? String, CloudSync.date(at) == nil { throw refusal("visited_at must be RFC 3339 or a Unix timestamp") }
                    if (object["title"] as? String)?.contains("POISON") == true { throw refusal("visited_at must be RFC 3339 or a Unix timestamp") }
                }
                return []
            }
        }
        struct Run { var stored: [[String: Any]] = []; var error: Error?; var resentRefused = false }
        func drive(_ upload: H.Upload, _ server: ([Data]) throws -> [(index: Int, why: String)], dropAt: Int? = nil) -> Run {
            var run = Run()
            var refused = Set<Data>()
            while let entries = upload.next() {
                let body = H.body(entries)
                if refused.contains(body) { run.resentRefused = true }
                if upload.requests == dropAt { run.error = Cloud.Failure(status: 0, code: "network", message: "dropped"); return run }
                do {
                    let rejected = try server(entries)
                    let skipped = Set(rejected.map { $0.index })
                    run.stored += entries.indices.filter { !skipped.contains($0) }.map { fields(entries[$0]) }
                    upload.accepted(rejected: rejected)
                } catch let failure as Cloud.Failure where H.refuses(failure) {
                    refused.insert(body)
                    do { try upload.refused(failure) } catch { run.error = error; return run }
                } catch { run.error = error; return run }
                if upload.requests > 5_000 { run.error = refusal("runaway"); return run }
            }
            return run
        }
        func upload(_ list: [H.Visit], limits: H.Limits = .standard, from through: Double = 0, known: [String: Double] = [:]) -> H.Upload {
            H.Upload(H.plan(list, after: through, known: known, now: now, limits: limits), limits: limits, from: through, now: now)
        }
        let big = String(repeating: "a", count: 20_000)

        let info = H.Limits(info: ["limits": ["max_blob_bytes": 8_000_000, "max_history_batch": 100, "max_history_entry_bytes": 4_096]])
        #expect(info.entryBytes == 4_096 && info.batch == 100 && info.requestBytes == 100 * (4_096 + 8) + 1_024)
        #expect(H.Limits(info: ["limits": ["max_history_batch": 2_000, "max_history_entry_bytes": 16_384]]).batch == H.most)
        #expect(H.Limits(info: ["version": "0.1.0"]) == .standard)
        #expect(H.number(after: "entry ", in: "entry 12 exceeds 16384 bytes") == 12)
        #expect(H.number(after: "exceeds ", in: "entry 12 exceeds 16384 bytes") == 16_384)
        #expect(H.number(after: "at most ", in: "too many entries: 900 in one request; at most 500 (see GET /v1/info limits)") == 500)
        #expect(H.number(after: "entry ", in: "too many entries: 900") == nil)

        let plain = H.Visit(key: "a.example/x/y", url: "https://a.example/x/y?q=1", title: "A \"quoted\" title", at: start)
        if case .fits(let item) = H.item(plain, now: now, limit: 16_384) {
            let text = String(decoding: item.data, as: UTF8.self)
            #expect(text.contains("https://a.example/x/y?q=1") && !text.contains("\\/") && !item.shortened)
            #expect(fields(item.data)["title"] as? String == plain.title && fields(item.data)["url"] as? String == plain.url)
            #expect(fields(H.body([item.data, item.data]))["entries"].map { ($0 as? [Any])?.count == 2 } == true)
        } else { Issue.record("plain item") }
        let wordy = H.Visit(key: "b.example", url: "https://b.example/", title: String(repeating: "é", count: 40_000), at: start)
        if case .fits(let item) = H.item(wordy, now: now, limit: 16_384) {
            let title = fields(item.data)["title"] as? String ?? ""
            #expect(item.shortened && item.data.count <= 16_384 && item.data.count > 16_000 && title.hasSuffix("…") && title.hasPrefix("ééé"))
        } else { Issue.record("long title shortened") }
        let huge = H.Visit(key: "c.example", url: "https://c.example/?state=" + big, title: "Sign in", at: start)
        if case .tooBig(let skip) = H.item(huge, now: now, limit: 16_384) {
            #expect(skip.host == "c.example" && skip.bytes > 20_000)
        } else { Issue.record("oversized address skipped") }
        let later = H.Visit(key: "d.example", url: "https://d.example/", title: "", at: now + 86_400 * 365)
        let ancient = H.Visit(key: "e.example", url: "https://e.example/", title: "", at: -1e12)
        if case .fits(let a) = H.item(later, now: now, limit: 16_384), case .fits(let b) = H.item(ancient, now: now, limit: 16_384) {
            #expect(a.sentAt == now && b.sentAt == H.earliest && (fields(b.data)["visited_at"] as? String).flatMap(CloudSync.date) != nil)
        } else { Issue.record("clamped visited_at") }

        var wedge = visits(1_200)
        wedge[700].url = "https://sso.example/saml?SAMLRequest=" + big
        wedge[800].title = String(repeating: "T", count: 40_000)
        let fixed = upload(wedge)
        let first = drive(fixed, server040())
        #expect(first.error == nil && first.stored.count == 1_199 && fixed.requests == 3)
        #expect(fixed.skipped.count == 1 && fixed.skipped.first?.host == "sso.example" && fixed.shortened == 1)
        #expect(fixed.through == wedge[1_199].at)
        #expect(upload(wedge, from: fixed.through).next() == nil)

        let stale = upload(wedge, limits: H.Limits(entryBytes: 65_536, batch: 500, requestBytes: 1 << 22))
        let second = drive(stale, server040())
        #expect(second.error == nil && second.stored.count == 1_199 && !second.resentRefused)
        #expect(stale.limits.entryBytes == 16_384 && stale.through == wedge[1_199].at && stale.requests <= 6)

        var poisoned = visits(1_200)
        for index in [300, 301, 900] { poisoned[index].title = "POISON \(index)" }
        let split = upload(poisoned)
        let third = drive(split, server040())
        let titles = Set(third.stored.compactMap { $0["title"] as? String })
        #expect(third.error == nil && third.stored.count == 1_197 && !titles.contains("POISON 300") && titles.contains("Page 302"))
        #expect(split.skipped.count == 3 && !third.resentRefused && split.requests < 60 && split.through == poisoned[1_199].at)

        var wordy2 = visits(300)
        for index in 0..<296 { wordy2[index].title = String(repeating: "long title ", count: 140) }
        for index in [296, 297] { wordy2[index].url = "https://big\(index).example/?q=" + String(repeating: "x", count: 2_048) }
        let small = upload(wordy2)
        let ninth = drive(small, server040(entryBytes: 1_024, batch: 100))
        #expect(ninth.error == nil && ninth.stored.count == 298 && small.skipped.count == 2 && small.shortened == 296 && !ninth.resentRefused
              && small.limits.entryBytes == 1_024 && small.limits.requestBytes <= 100 * (1_024 + 8) + 1_024 && small.through == wordy2[299].at)

        let fewer = upload(visits(1_200))
        let fourth = drive(fewer, server040(batch: 100))
        #expect(fourth.error == nil && fourth.stored.count == 1_200 && fewer.skipped.isEmpty && fewer.limits.batch == 100)

        let list = visits(1_200)
        let dropped = upload(list)
        let fifth = drive(dropped, server040(), dropAt: 2)
        #expect(fifth.error != nil && fifth.stored.count == 500 && dropped.through == list[499].at)
        let resumed = upload(list, from: dropped.through)
        #expect(drive(resumed, server040()).stored.count == 700)

        let tied = visits(10) { _ in start }
        let ties = upload(tied, limits: H.Limits(entryBytes: 16_384, batch: 5, requestBytes: 1 << 20))
        _ = drive(ties, server040(), dropAt: 2)
        #expect(ties.through < start && ties.through > start - 1)

        let closed = upload(visits(40))
        let sixth = drive(closed, { _ in throw refusal("history is closed") })
        #expect((sixth.error as? Cloud.Failure)?.code == "history_refused" && closed.skipped.isEmpty && closed.through == 0)

        var ahead = visits(3)
        ahead[2].at = now + 86_400 * 365
        let future = upload(ahead)
        let seventh = drive(future, server040())
        let stamp = (seventh.stored.last?["visited_at"] as? String).flatMap(CloudSync.date)?.timeIntervalSince1970 ?? .infinity
        #expect(seventh.stored.count == 3 && stamp <= now && future.through == now)
        let known = Dictionary(uniqueKeysWithValues: future.ahead.map { ($0.key, $0.at) })
        #expect(upload(ahead, from: future.through, known: known).next() == nil)

        let newer = upload(visits(10))
        let eighth = drive(newer, { entries in entries.count > 3 ? [(index: 3, why: "entry is 20000 bytes; the limit is 16384")] : [] })
        #expect(eighth.error == nil && newer.sent == 9 && newer.skipped.count == 1 && newer.through == start + 10)
    }

    @MainActor @Test func historyDelete() async {
        typealias D = CloudHistoryDelete
        typealias H = CloudHistory
        let now = Date(timeIntervalSince1970: 2_000_000_000)
        let mac = UUID(), other = UUID()

        let named = D.seqs([3, 1, 2])
        #expect(named.method == "DELETE" && named.query.isEmpty
              && named.body.map { String(decoding: $0, as: UTF8.self) } == "{\"seqs\":[3,1,2]}")
        let hourAgo = now.addingTimeInterval(-3_600)
        let filtered = D.window(D.Selector(since: hourAgo, until: now, device: other))
        #expect(filtered.method == "DELETE" && filtered.body == nil && filtered.query.keys.sorted() == ["device", "since", "until"]
              && filtered.query["device"] == other.uuidString.lowercased() && filtered.query["since"].flatMap(CloudSync.date) == hourAgo
              && filtered.query["until"]?.hasSuffix("Z") == true && !filtered.query.values.contains { $0.contains("+") })
        let everything = D.window(D.Selector(everything: true))
        #expect(everything.method == "DELETE" && everything.query.isEmpty && everything.body == nil)
        #expect(D.page(after: 42) == D.Ask(method: "GET", query: ["since": "42", "limit": "500"]))
        #expect(D.batches((1...12_345).map(Int64.init)).map(\.count) == [5_000, 5_000, 2_345] && D.batches([]).isEmpty)
        #expect(!D.Selector().valid && D.Selector(everything: true).valid && !D.Selector(hosts: ["x.com"], everything: true).valid
              && !D.Selector(since: now, until: now).valid && D.Selector(device: mac).valid)

        #expect(Cloud.features(in: ["version": "0.8.0", "features": ["history_delete", "other"]]).contains(D.feature))
        #expect(!Cloud.features(in: ["version": "0.7.0"]).contains(D.feature) && Cloud.features(in: ["features": "history_delete"]).isEmpty)

        #expect(D.site("https://WWW.X.com/a?b") == "x.com" && D.site(" x.com. ") == "x.com" && D.site("*.x.com") == "x.com"
              && D.site("not a site") == nil && D.site("com") == nil && D.site("") == nil)
        #expect(D.within("x.com", "x.com") && D.within("www.x.com", "x.com") && D.within("a.b.x.com", "x.com")
              && !D.within("notx.com", "x.com") && !D.within("x.com.evil.org", "x.com"))
        #expect(D.time("1h", now: now) == hourAgo && D.time("24h", now: now) == now.addingTimeInterval(-86_400)
              && D.time("7d", now: now) == now.addingTimeInterval(-604_800)
              && D.time("2026-10-07T10:00:00+02:00", now: now) == CloudSync.date("2026-10-07T08:00:00Z")
              && D.time("soon", now: now) == nil && D.time("-1h", now: now) == nil)
        let asked = try? D.selector(from: ["since": "7d", "host": ["x.com", "https://www.x.com/"], "page": "x.com/a?q=1"], now: now, me: mac)
        #expect(asked?.since == now.addingTimeInterval(-604_800) && asked?.hosts == ["x.com"] && asked?.pages == ["x.com/a"] && asked?.everything == false)
        #expect((try? D.selector(from: [:], now: now, me: mac)) == nil && (try? D.selector(from: ["all": true, "host": "x.com"], now: now, me: mac)) == nil
              && (try? D.selector(from: ["since": "1h", "until": "2h"], now: now, me: mac)) == nil
              && (try? D.selector(from: ["all": true], now: now, me: mac))?.everything == true
              && (try? D.selector(from: ["device": "this"], now: now, me: mac))?.device == mac)
        let hour = CloudHistoryEraser.selector(.hour, site: nil, now: now)
        let allOfIt = CloudHistoryEraser.selector(.all, site: nil, now: now)
        let oneSite = CloudHistoryEraser.selector(.all, site: "x.com", now: now)
        #expect(hour.since == hourAgo && !hour.scans && !hour.everything && allOfIt.everything && allOfIt.valid
              && oneSite.hosts == ["x.com"] && oneSite.since == nil && !oneSite.everything && oneSite.valid)

        let odd = Data(#"{"entries":[{"seq":1,"payload":{"url":"https://x.com/","visited_at":2000000000000}},{"seq":2,"device_id":"nope","payload":7},{"seq":3,"visited_at":"2033-05-18T03:33:20Z","payload":{"url":"https://x.com/"}}],"next":3,"more":false}"#.utf8)
        let oddPage = try? JSONDecoder().decode(D.Page.self, from: odd)
        #expect(oddPage?.entries.count == 3 && oddPage?.entries[0].at() == now && oddPage?.entries[1].at() == nil
              && oddPage?.entries[1].url == nil && oddPage?.entries[2].at() == now
              && oddPage.map { page in page.entries.filter { D.covers(D.Selector(since: now, hosts: ["x.com"]), url: $0.url, at: $0.at(), device: $0.device) }.count } == 2)

        let urls = ["https://x.com/", "https://www.x.com/a", "https://a.b.x.com/c", "https://X.COM/d", "https://notx.com/",
                    "https://x.com.evil.org/", "https://other.org/x.com", "https://x.com/a?utm=1", "not a url"]
        var rows: [PretendHistory.Row] = []
        for i in 1...1_234 {
            rows.append(PretendHistory.Row(seq: Int64(i), device: i % 2 == 0 ? mac : other, at: now.addingTimeInterval(-Double(1_234 - i) * 60), url: urls[i % urls.count]))
        }
        let xSlots: Set<Int> = [0, 1, 2, 3, 7]
        let onX: Set<Int64> = Set(rows.filter { xSlots.contains(Int($0.seq) % urls.count) }.map(\.seq))

        let cloud = PretendHistory(rows)
        let bySite = try? await D.run(D.Selector(hosts: ["x.com"])) { try await cloud.answer($0) }
        let left = await cloud.rows, requests = await cloud.asked, mixed = await cloud.mixed
        #expect(bySite?.deleted == onX.count && bySite?.matched == onX.count && bySite?.looked == 1_234 && bySite?.scanned == true && bySite?.cut == false)
        #expect(left.count == 1_234 - onX.count && !left.contains { onX.contains($0.seq) }
              && left.contains { $0.url.contains("notx.com") } && left.contains { $0.url.contains("evil.org") } && left.contains { $0.url.contains("other.org") })
        #expect(requests.filter { $0.method == "GET" }.count == 3 && requests.filter { $0.method == "DELETE" }.count == 1 && !mixed
              && !requests.contains { $0.body != nil && !$0.query.isEmpty })

        let t0 = now.timeIntervalSince1970 - 10_000, through = t0 + 100, moment = now.timeIntervalSince1970
        let visits = [
            H.Visit(key: "x.com/old", url: "https://x.com/old", title: "", at: t0 + 1),
            H.Visit(key: "x.com/new", url: "https://www.x.com/new", title: "", at: t0 + 200),
            H.Visit(key: "notx.com", url: "https://notx.com/", title: "", at: t0 + 300),
        ]
        func sends(_ plan: [(visit: H.Visit, slot: H.Slot)]) -> [String] {
            plan.compactMap { if case .send(let item) = $0.slot { return item.visit.key } else { return nil } }
        }
        let siteSince = D.Selector(since: Date(timeIntervalSince1970: t0), hosts: ["x.com"])
        let kept = D.push(after: siteSince, here: .kept, visits: visits, through: through, remote: ["far.org": t0 + 9_000], device: mac, now: moment)
        #expect(kept.through == through && kept.remote == ["far.org": t0 + 9_000, "x.com/new": t0 + 200])
        #expect(sends(H.plan(visits, after: kept.through ?? 0, known: kept.remote, now: moment, limits: .standard)) == ["notx.com"])
        let clearedHere = D.push(after: D.cleared, here: .cleared, visits: visits, through: through, remote: ["x.com/new": t0 + 200], device: mac, now: moment)
        #expect(clearedHere.through == moment && clearedHere.remote.isEmpty)
        let forgotHere = D.push(after: D.forgot("x.com/new"), here: .forgot, visits: visits, through: through, remote: [:], device: mac, now: moment)
        let stale = D.unforgotten(visits + [H.Visit(key: "y.com", url: "https://y.com/", title: "", at: t0 + 400)], ["x.com/new": t0 + 250, "y.com": t0 + 350])
        #expect(forgotHere.through == through && stale.map(\.key) == ["x.com/old", "notx.com", "y.com"])
        #expect(D.cleared.everything && D.cleared.valid && D.forgot("x.com/a") == D.Selector(pages: ["x.com/a"]))
    }

    @Test func sessionGuardCachesTabCountAndProtectsRestore() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("session-guard-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("session.json")
        let prev = dir.appendingPathComponent("session.previous.json")

        SessionGuard.resetForTesting(restored: true)
        let fourTabs = Data(#"{"tabs":[{"url":"https://a.example","title":"A"},{"url":"https://b.example","title":"B"},{"url":"https://c.example","title":"C"},{"url":"https://d.example","title":"D"}],"active":0}"#.utf8)
        #expect(SessionGuard.write(fourTabs, tabCount: 4, file: file) == true)

        // Before restore finishes, empty write must be refused (using cached count = 4)
        SessionGuard.beginRestore()
        let empty = Data(#"{"tabs":[],"active":0}"#.utf8)
        #expect(SessionGuard.write(empty, tabCount: 0, file: file) == false)

        // After restore finishes, dropping from 4 -> 1 rotates session.previous.json
        SessionGuard.finishRestore()
        let oneTab = Data(#"{"tabs":[{"url":"https://a.example","title":"A"}],"active":0}"#.utf8)
        #expect(SessionGuard.write(oneTab, tabCount: 1, file: file) == true)
        #expect(FileManager.default.fileExists(atPath: prev.path))
        #expect(SessionGuard.tabCount(in: prev) == 4)
    }

    @Test func storeAtomicJSONRoundTripAndPermissions() throws {
        struct Sample: Codable, Equatable, Sendable { var key: String; var count: Int }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("store-json-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("secret.json")

        Store.writeJSON(Sample(key: "tok", count: 7), to: file, mode: 0o600, sync: true)
        let back = Store.readJSON(Sample.self, from: file)
        #expect(back == Sample(key: "tok", count: 7))
        let perms = (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)
    }
}

private actor PretendHistory {
    struct Row { var seq: Int64; var device: UUID; var at: Date; var url: String }
    private(set) var rows: [Row]
    private(set) var asked: [CloudHistoryDelete.Ask] = []
    private(set) var mixed = false
    private var stamps: [Int64: String] = [:]

    init(_ rows: [Row]) {
        self.rows = rows
        var seen: [Date: String] = [:]
        for row in rows {
            if seen[row.at] == nil { seen[row.at] = CloudSync.stamp(row.at) }
            stamps[row.seq] = seen[row.at]
        }
    }

    func answer(_ ask: CloudHistoryDelete.Ask) throws -> Data {
        asked.append(ask)
        let query = ask.query
        func refuse(_ text: String) -> Cloud.Failure { Cloud.Failure(status: 400, code: "bad_request", message: text) }
        func json(_ object: Any) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data() }
        switch ask.method {
        case "GET":
            guard query["exclude_device"] == nil, let since = query["since"].flatMap({ Int64($0) }) else { throw refuse("since") }
            let page = rows.filter { $0.seq > since }.prefix(min(Int(query["limit"] ?? "") ?? 100, 500))
            let next = page.last?.seq ?? since
            let entries = page.map { row -> [String: Any] in
                let stamp = stamps[row.seq] ?? ""
                return ["seq": row.seq, "device_id": row.device.uuidString.lowercased(), "visited_at": stamp,
                        "payload": ["url": row.url, "title": "", "visited_at": stamp]]
            }
            return json(["entries": entries, "next": next, "more": rows.contains { $0.seq > next }])
        case "DELETE":
            let before = rows.count
            if let body = ask.body {
                guard query.isEmpty else { mixed = true; throw refuse("seqs and filters can't be used together") }
                guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
                      let seqs = object["seqs"] as? [NSNumber], seqs.count <= CloudHistoryDelete.batch else { throw refuse("seqs") }
                let doomed = Set(seqs.map(\.int64Value))
                rows.removeAll { doomed.contains($0.seq) }
            } else {
                let since = query["since"].flatMap(CloudSync.date), until = query["until"].flatMap(CloudSync.date)
                let device = query["device"].flatMap(UUID.init(uuidString:))
                rows.removeAll { row in
                    (since.map { row.at >= $0 } ?? true) && (until.map { row.at < $0 } ?? true) && (device.map { row.device == $0 } ?? true)
                }
            }
            return json(["deleted": before - rows.count])
        default:
            throw Cloud.Failure(status: 405, code: "method_not_allowed", message: ask.method)
        }
    }
}
