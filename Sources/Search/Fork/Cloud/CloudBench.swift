import AppKit
import Foundation

// `./bench cloud …` — drive Copper Cloud from a script, so two probe worlds
// can be linked, signed in and synced end to end without a click:
//
//   cloud status                     link, account, sync switches, state, devices (no secrets)
//   cloud link CODE                  connect with a link code (or http://127.0.0.1:PORT/#k=KEY)
//   cloud signup EMAIL PW NAME       create the account and sign in
//   cloud signin EMAIL PW            sign in
//   cloud signout | disconnect
//   cloud pair CODE [--trust FP] [--sync DOMAINS|none]
//                                    link + sign in with a pairing code (the whole
//                                    copper-cloud://…#p=… or, already linked, a bare cp_…),
//                                    then turn on sync as the page does (all, unless --sync)
//   cloud sso [CODE] [--trust FP] [--sync DOMAINS|none] [--follow]
//                                    single sign-on with a join link (copper-cloud://…#sso=google&fp=…)
//                                    or the linked instance: opens the system browser (--follow: Copper
//                                    fetches the provider page itself, for a test server) and answers
//                                    when signed in, failed, cancelled or timed out (5 min)
//   cloud sso discover [CODE]        what GET /v1/auth/sso offers; `cloud sso cancel` | `cloud sso state`
//   cloud pairing-code               signed in: mint a code for another Mac → {id, code, link, expiresAt}
//   cloud pairing-codes              my codes still open
//   cloud revoke-pairing ID          revoke one (ID from pairing-codes, or `current`)
//   cloud sync on DOMAINS            "Turn on sync" with these (spaces,settings,bookmarks,tabs,history | all)
//   cloud sync off | now
//   cloud also                       the clouds beside the main one, and where each space lives
//   cloud also add PAIRCODE | LINKCODE signin|signup EMAIL PW [NAME]
//                                    another cloud, syncing spaces only (Clouds.swift)
//   cloud also move SPACE HOST|main|mac
//                                    this space lives there now (SPACE: its name or id)
//   cloud also remove HOST           disconnect it; its spaces stay here
//   cloud also settle SPACE archive|delete|keep|main|HOST
//                                    what becomes of a gone cloud's space (Clouds.Fate)
//   cloud also signin HOST EMAIL PW  sign in again to one that is signed out
//   cloud also keep|accept           answer a held sync, as its card does
//   cloud also doc HOST              its spaces document, as it would be pushed
//   cloud devices                    other devices' open tabs
//   cloud doc DOMAIN                 this Mac's document for DOMAIN, as it would be pushed
//   cloud log                        the last lines of the log
//   cloud hold out|in N | clear      test worlds only: show the spaces brake's prompt for N kept
//                                    tabs (its answers are the real ones), or take it away
//   cloud history-limits [ENTRY BATCH]
//                                    what a history push believes the cloud takes; with numbers
//                                    (test worlds only) believe those until /v1/info is read again
//   cloud selftest                   the pure parts: link codes, the settings allowlist, merges,
//                                    history pushes against a pretend cloud (CloudHistory)
//   cloud bookmark URL [TITLE]       test worlds only: add a bookmark
//   cloud pin URL                    test worlds only: open URL as a pinned tab
//   cloud open URL                   test worlds only: open URL as an ordinary tab
//   cloud picture PATH [dark] [CODE] the whole Cloud page as a PNG, for a look at it; CODE pre-fills Connect
//   cloud wstest                     a canvas WebSocket through the pinned session: open, frames, close
//
// Passwords given here are used once and never echoed back.

@MainActor
enum CloudBench {
    static func handle(_ request: [String: Any], in browser: Browser, answer: @escaping ([String: Any]) -> Void) {
        let op = request["op"] as? String ?? "status"
        let words = (request["arg"] as? String ?? "").split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        let cloud = Cloud.shared
        let sync = CloudSync.shared

        func run(_ body: @escaping () async throws -> Void) {
            Task { @MainActor in
                do {
                    try await body()
                    answer(status())
                } catch {
                    var out = status()
                    out["error"] = error.localizedDescription
                    if let failure = error as? Cloud.Failure { out["code"] = failure.code; out["status"] = failure.status }
                    answer(out)
                }
            }
        }

        switch op {
        case "status":
            answer(status())
        case "link":
            if let code = words.first, case .pairing? = Cloud.parseCode(code) {
                return answer(["error": "That's a pairing code (#p=) — use `cloud pair CODE`, which links and signs in"])
            }
            guard let code = words.first, let link = Cloud.parseLinkCode(code) else { return answer(["error": "usage: cloud link CODE (copper-cloud://HOST:PORT/#k=KEY&fp=HEX)"]) }
            run { try await cloud.connect(link) }
        case "signup":
            guard words.count >= 3 else { return answer(["error": "usage: cloud signup EMAIL PASSWORD NAME"]) }
            run { try await cloud.signUp(email: words[0], password: words[1], displayName: words[2...].joined(separator: " ")) }
        case "signin":
            guard words.count >= 2 else { return answer(["error": "usage: cloud signin EMAIL PASSWORD"]) }
            run { try await cloud.signIn(email: words[0], password: words[1]) }
        case "signout":
            run {
                await sync.signingOut()
                await cloud.signOut()
            }
        case "disconnect":
            sync.turnOff()
            cloud.disconnect()
            answer(status())
        case "pair":
            pair(words, answer: answer)
        case "sso":
            sso(words, in: browser, answer: answer)
        case "pairing-code":
            Task { @MainActor in
                do {
                    let minted = try await CloudPairing.shared.mint()
                    answer(["id": minted.id.uuidString.lowercased(), "code": minted.code, "link": minted.link,
                            "expiresAt": CloudSync.stamp(minted.expiresAt),
                            "expiresIn": Int(minted.expiresAt.timeIntervalSinceNow.rounded())])
                } catch {
                    answer(failure(error))
                }
            }
        case "pairing-codes":
            Task { @MainActor in
                do {
                    let codes = try await cloud.pairingCodes()
                    await CloudPairing.shared.check()
                    answer(["codes": codes.map { code -> [String: Any] in
                        ["id": code.id.uuidString.lowercased(),
                         "deviceName": code.deviceName ?? NSNull(),
                         "createdAt": code.createdAt.map(CloudSync.stamp) ?? NSNull(),
                         "expiresAt": CloudSync.stamp(code.expiresAt),
                         "usedAt": code.usedAt.map(CloudSync.stamp) ?? NSNull(),
                         "current": code.id == CloudPairing.shared.current?.id]
                    }])
                } catch {
                    answer(failure(error))
                }
            }
        case "revoke-pairing":
            let raw = words.first ?? ""
            let id = raw == "current" ? CloudPairing.shared.current?.id : UUID(uuidString: raw)
            guard let id else { return answer(["error": "usage: cloud revoke-pairing ID|current (IDs from cloud pairing-codes)"]) }
            Task { @MainActor in
                do {
                    if id == CloudPairing.shared.current?.id, CloudPairing.shared.outcome == nil {
                        await CloudPairing.shared.revoke()
                        if let problem = CloudPairing.shared.problem { throw Cloud.Failure(status: 0, code: "revoke", message: problem) }
                    } else {
                        try await cloud.revokePairingCode(id)
                    }
                    answer(["revoked": id.uuidString.lowercased()])
                } catch {
                    answer(failure(error))
                }
            }
        case "sync":
            switch words.first ?? "now" {
            case "on":
                let list = words.dropFirst().flatMap { $0.split(separator: ",").map(String.init) }
                let domains: Set<CloudSync.Domain> = list.contains("all") || list.isEmpty
                    ? Set(CloudSync.Domain.allCases)
                    : Set(list.compactMap(CloudSync.Domain.init(rawValue:)))
                guard !domains.isEmpty else { return answer(["error": "usage: cloud sync on spaces,settings,bookmarks,tabs,history|all"]) }
                run { await sync.turnOn(domains) }
            case "off":
                sync.turnOff()
                answer(status())
            case "now":
                run { await sync.syncNow() }
            case "set":
                // cloud sync set DOMAIN on|off
                guard words.count == 3, let domain = CloudSync.Domain(rawValue: words[1]) else { return answer(["error": "usage: cloud sync set DOMAIN on|off"]) }
                sync.set(domain, words[2] == "on")
                answer(status())
            default:
                answer(["error": "usage: cloud sync on DOMAINS | off | now | set DOMAIN on|off"])
            }
        case "also":
            also(words, in: browser, answer: answer)
        case "devices":
            run {
                await sync.refreshDevices()
            }
        case "doc":
            guard let domain = words.first.flatMap(CloudSync.Domain.init(rawValue:)) else { return answer(["error": "usage: cloud doc spaces|settings|bookmarks|tabs|history"]) }
            answer(["domain": domain.rawValue, "doc": sync.preview(domain) ?? NSNull()])
        case "log":
            answer(["log": sync.log.suffix(60).map { "\(CloudSync.stamp($0.at)) \($0.text)" }])
        case "selftest":
            answer(["checks": 0, "passed": 0, "failures": [], "note": "Moved to `swift test --filter CloudSyncTests` (Tests/SearchTests/CloudSyncTests.swift)"])
        case "hold":
            guard Store.testing else { return answer(["error": "test worlds only"]) }
            let n = words.count > 1 ? Int(words[1]) ?? 12 : 12
            let losses = CloudMerge.Losses(unfiled: (0..<n).map { "bench|\($0)" })
            switch words.first {
            case "out": sync.benchHold(.outgoing(losses))
            case "in": sync.benchHold(.incoming(losses, version: 0, payload: Data()))
            case "clear": sync.benchHold(nil)
            default: return answer(["error": "usage: cloud hold out|in [N] | clear"])
            }
            answer(status())
        case "history-limits":
            // A stale belief, on purpose: the push then meets the cloud's own
            // refusals (400 at most N / entry I exceeds N) and must learn from them.
            if words.count == 2, let entry = Int(words[0]), let batch = Int(words[1]), entry > 0, batch > 0 {
                guard Store.testing else { return answer(["error": "test worlds only"]) }
                cloud.historyLimits = CloudHistory.Limits(entryBytes: entry, batch: min(batch, CloudHistory.most), requestBytes: max(1 << 20, entry + 64))
            } else if !words.isEmpty {
                return answer(["error": "usage: cloud history-limits [ENTRY_BYTES BATCH]"])
            }
            answer(["historyLimits": cloud.historyLimits.map { ["entryBytes": $0.entryBytes, "batch": $0.batch, "requestBytes": $0.requestBytes] } ?? NSNull()])
        case "bookmark":
            guard Store.testing, let raw = words.first, let url = URL(string: raw) else { return answer(["error": "usage (test worlds only): cloud bookmark URL [TITLE]"]) }
            browser.bookmarks.add(url, title: words.dropFirst().joined(separator: " "))
            answer(["bookmarks": Bookmarks.count(browser.bookmarks.roots)])
        case "wstest":
            // cloud wstest — open the first canvas's WebSocket through the pinned
            // session, wait for the server's first frame (y-sync step 1), close.
            Task { @MainActor in
                struct Canvas: Decodable { var id: UUID; var name: String }
                do {
                    let list: [Canvas] = try await cloud.requestJSON("GET", "/v1/canvases")
                    guard let canvas = list.first else { return answer(["error": "no canvas on this account"]) }
                    let socket = cloud.socket(path: "/v1/canvases/\(canvas.id.uuidString.lowercased())/ws")
                    var frames = 0, bytes = 0, opened = false
                    socket.onOpen = { opened = true }
                    socket.onData = { data in
                        frames += 1
                        bytes += data.count
                        if frames == 1 { socket.send(Data([0, 0, 1, 0])) } // y-sync step 1 with an empty state vector
                        if frames >= 2 { socket.close() }
                    }
                    socket.onClose = { error in
                        socket.onData = nil
                        socket.onOpen = nil
                        answer(["canvas": canvas.name, "opened": opened, "open": socket.isOpen, "frames": frames, "bytes": bytes,
                                "closedWith": error.map { $0.localizedDescription } ?? "close()"])
                    }
                    socket.connect()
                    DispatchQueue.main.asyncAfter(deadline: .now() + 8) { socket.close() }
                } catch {
                    answer(["error": error.localizedDescription])
                }
            }
        case "picture":
            // cloud picture PATH [dark] [CODE] — the whole Cloud page, laid out
            // off screen; CODE starts the Connect field with it (not linked yet).
            guard let path = words.first else { return answer(["error": "usage: cloud picture PATH [dark] [CODE]"]) }
            let rest = words.dropFirst()
            let draft = rest.first { $0 != "dark" } ?? ""
            guard let picture = SettingsPicture.draw(CloudPage(browser: browser, draft: draft), dark: rest.contains("dark")),
                  let png = picture.representation(using: .png, properties: [:]) else { return answer(["error": "could not draw the page"]) }
            do { try png.write(to: URL(fileURLWithPath: path)) } catch { return answer(["error": error.localizedDescription]) }
            answer(["path": path, "size": [picture.pixelsWide, picture.pixelsHigh]])
        case "open":
            guard Store.testing, let raw = words.first, let url = URL(string: raw) else { return answer(["error": "usage (test worlds only): cloud open URL"]) }
            _ = browser.open(url, foreground: false, atEnd: true)
            answer(["opened": url.absoluteString, "tabs": browser.tabs.count])
        case "pin":
            guard Store.testing, let raw = words.first, let url = URL(string: raw) else { return answer(["error": "usage (test worlds only): cloud pin URL"]) }
            let tab = browser.open(url, foreground: false, atEnd: true)
            browser.pin(tab)
            answer(["pinned": url.absoluteString, "pins": browser.pinnedCount])
        default:
            answer(["error": "unknown cloud op \(op) — status|link|pair|sso|pairing-code|pairing-codes|revoke-pairing|signup|signin|signout|disconnect|sync|devices|doc|log|history-limits|selftest|wstest|picture"])
        }
    }

    /// `cloud also …`: the clouds beside the main one.
    private static func also(_ words: [String], in browser: Browser, answer: @escaping ([String: Any]) -> Void) {
        let clouds = Clouds.shared
        func named(_ host: String?) -> CloudSync? { clouds.others.first { $0.cloud.link?.host == host } }
        func run(_ body: @escaping () async throws -> Void) {
            Task { @MainActor in
                do { try await body(); answer(clouds.status) } catch { answer(failure(error)) }
            }
        }
        switch words.first {
        case nil: answer(clouds.status)
        case "add":
            guard words.count > 1, let code = Cloud.parseCode(words[1]) else { return answer(["error": "usage: cloud also add CODE [signin|signup EMAIL PW [NAME]]"]) }
            let draft = clouds.add()
            run {
                switch code {
                case .pairing(let pairing): try await draft.cloud.pair(pairing)
                case .link(let link) where words.count > 4:
                    try await draft.cloud.connect(link)
                    if words[2] == "signup" { try await draft.cloud.signUp(email: words[3], password: words[4], displayName: words.count > 5 ? words[5] : "Test") }
                    else { try await draft.cloud.signIn(email: words[3], password: words[4]) }
                default: throw Cloud.Failure(status: 0, code: "usage", message: "a link code needs signin|signup EMAIL PW")
                }
                // As the page does it: signing in is what adds it.
                for _ in 0..<50 where !draft.on && clouds.problem == nil { try await Task.sleep(nanoseconds: 100_000_000) }
            }
        case "move":
            guard words.count > 2, let space = Spaces.shared.all.first(where: { $0.name == words[1] || $0.id.uuidString.lowercased() == words[1].lowercased() }),
                  let home = words[2] == "mac" ? Clouds.thisMac : (words[2] == "main" ? Cloud.shared : named(words[2])?.cloud)?.account?.userId
            else { return answer(["error": "usage: cloud also move SPACE HOST|main|mac"]) }
            answer(clouds.move(space.id, to: home) ? clouds.status : ["error": "a cloud keeps at least one space"])
        case "remove":
            guard let sync = named(words.last) else { return answer(["error": "usage: cloud also remove HOST"]) }
            clouds.remove(sync)
            answer(clouds.status)
        case "settle":
            guard words.count > 2, let space = Spaces.shared.all.first(where: { $0.name == words[1] }) else { return answer(["error": "usage: cloud also settle SPACE archive|delete|keep|main|HOST"]) }
            let fates: [String: Clouds.Fate] = ["archive": .archive, "delete": .delete, "keep": .keep]
            guard let fate = fates[words[2]] ?? (words[2] == "main" ? Cloud.shared : named(words[2])?.cloud)?.account.map({ .move($0.userId) }) else { return answer(["error": "no such cloud"]) }
            clouds.settle(space.id, fate, in: browser)
            answer(clouds.status)
        case "keep", "accept": // the held card's buttons, whichever cloud it is about
            run { for sync in clouds.all where sync.hold != nil { if words[0] == "accept" { await sync.letHeldThrough() } else { await sync.keepHeldBack() } } }
        case "signin": // Settings' Sign in, on one that is signed out
            guard words.count > 3, let sync = named(words[1]) else { return answer(["error": "usage: cloud also signin HOST EMAIL PW"]) }
            clouds.add(sync)
            run {
                try await sync.cloud.signIn(email: words[2], password: words[3])
                for _ in 0..<50 where !sync.on { try await Task.sleep(nanoseconds: 100_000_000) }
            }
        case "doc":
            answer(["doc": named(words.last)?.preview(.spaces) ?? NSNull()])
        default: answer(["error": "unknown: cloud also add|move|remove|settle|signin|keep|accept|doc"])
        }
    }

    /// `cloud pair CODE [--trust FP] [--sync DOMAINS|none]`.
    private static func pair(_ words: [String], answer: @escaping ([String: Any]) -> Void) {
        let usage = "usage: cloud pair CODE [--trust FINGERPRINT] [--sync DOMAINS|all|none] — CODE is copper-cloud://HOST:PORT/#p=cp_…&fp=…, or a bare cp_… when already linked"
        var text: String?
        var trust: String?
        var domains: Set<CloudSync.Domain>? = nil
        var skipSync = false
        var i = 0
        while i < words.count {
            switch words[i] {
            case "--trust":
                guard i + 1 < words.count else { return answer(["error": usage]) }
                trust = words[i + 1]; i += 2
            case "--sync":
                guard i + 1 < words.count else { return answer(["error": usage]) }
                let list = words[i + 1].split(separator: ",").map(String.init)
                if list == ["none"] { skipSync = true }
                else if !list.contains("all") {
                    domains = Set(list.compactMap(CloudSync.Domain.init(rawValue:)))
                    if domains?.isEmpty == true { return answer(["error": usage]) }
                }
                i += 2
            default:
                if text == nil { text = words[i] } else { return answer(["error": usage]) }
                i += 1
            }
        }
        guard let text else { return answer(["error": usage]) }
        let parsed = Cloud.parseCode(text, linkedTo: Cloud.shared.link)
        guard case .pairing(let code)? = parsed else {
            if case .link? = parsed { return answer(["error": "That's a link code (#k=), not a pairing code — use `cloud link`"]) }
            if Cloud.isBarePairingCode(text) { return answer(["error": "A bare pairing code needs this Copper linked already — give the whole copper-cloud://…#p=… code"]) }
            return answer(["error": usage])
        }
        Task { @MainActor in
            do {
                if skipSync {
                    try await Cloud.shared.pair(code, trusting: trust)
                } else {
                    try await CloudPairing.pairAndSync(code, trusting: trust, domains: domains)
                }
                answer(status())
            } catch {
                answer(failure(error))
            }
        }
    }

    /// `cloud sso [CODE] [--trust FP] [--sync DOMAINS|none] [--follow]`,
    /// `cloud sso discover [CODE]`, `cloud sso cancel`, `cloud sso state`.
    private static func sso(_ words: [String], in browser: Browser, answer: @escaping ([String: Any]) -> Void) {
        let usage = "usage: cloud sso [CODE] [--trust FINGERPRINT] [--sync DOMAINS|all|none] [--follow] | cloud sso discover [CODE] | cloud sso cancel | cloud sso state — CODE is copper-cloud://HOST:PORT/#sso=google&fp=…; without one, the linked instance"
        let flow = CloudSSO.shared
        func phase() -> [String: Any] {
            var out = status()
            switch flow.phase {
            case .idle: out["sso"] = "idle"
            case .starting: out["sso"] = "starting"
            case .waiting(let name): out["sso"] = "waiting"; out["provider"] = name
            case .finishing: out["sso"] = "finishing"
            case .failed(let text): out["sso"] = "failed"; out["error"] = text
            }
            if let seen = flow.seen { out["seen"] = seen }
            return out
        }
        var rest = words
        let verb = rest.first.flatMap { ["discover", "cancel", "state"].contains($0) ? $0 : nil }
        if verb != nil { rest.removeFirst() }
        if verb == "cancel" { flow.cancel(); return answer(phase()) }
        if verb == "state" { return answer(phase()) }
        var text: String?
        var trust: String?
        var domains: Set<CloudSync.Domain>? = nil
        var skipSync = false
        var follow = false
        var i = 0
        while i < rest.count {
            switch rest[i] {
            case "--trust":
                guard i + 1 < rest.count else { return answer(["error": usage]) }
                trust = rest[i + 1]; i += 2
            case "--sync":
                guard i + 1 < rest.count else { return answer(["error": usage]) }
                let list = rest[i + 1].split(separator: ",").map(String.init)
                if list == ["none"] { skipSync = true }
                else if !list.contains("all") {
                    domains = Set(list.compactMap(CloudSync.Domain.init(rawValue:)))
                    if domains?.isEmpty == true { return answer(["error": usage]) }
                }
                i += 2
            case "--follow":
                follow = true; i += 1
            default:
                if text == nil { text = rest[i] } else { return answer(["error": usage]) }
                i += 1
            }
        }
        let target: CloudSSO.Target
        if let text {
            guard case .sso(let code)? = Cloud.parseCode(text) else {
                return answer(["error": "That isn't a join link (copper-cloud://…#sso=…) — " + usage])
            }
            target = CloudSSO.Target(code)
        } else if let link = Cloud.shared.link {
            target = CloudSSO.Target(link, provider: nil)
        } else {
            return answer(["error": "Not linked — give a join link. " + usage])
        }
        if verb == "discover" {
            Task { @MainActor in
                do {
                    let pin = try CloudSSO.pin(target, trusting: trust)
                    let found = try await Cloud.discoverSSO(url: target.url, pin: pin)
                    answer(["enabled": found.enabled, "passwordSignin": found.passwordSignin,
                            "providers": found.providers.map { ["id": $0.id, "kind": $0.kind, "name": $0.name, "domains": $0.domains, "hd": $0.hd ?? NSNull(),
                                                                "authorizationEndpoint": $0.authorizationEndpoint] as [String: Any] }])
                } catch {
                    answer(failure(error))
                }
            }
            return
        }
        // --follow: Copper fetches the provider's page itself and follows its
        // redirect back — for a pretend provider that answers at once
        // (a test server); without it, the system browser, for a person.
        let open: ((URL) -> Bool)? = follow ? { url in
            Task.detached { _ = try? await URLSession.shared.data(from: url) }
            return true
        } : nil
        flow.start(target, trusting: trust, domains: domains, sync: !skipSync, in: browser, open: open)
        Task { @MainActor in
            let deadline = Date().addingTimeInterval(CloudSSO.timeout + 30)
            while flow.busy, Date() < deadline {
                try? await Task.sleep(nanoseconds: 200_000_000)
            }
            answer(phase())
        }
    }

    /// `status()` with the error said, its code, and — for `untrusted` — the
    /// fingerprint the server showed (pass it back with `--trust`).
    private static func failure(_ error: Error) -> [String: Any] {
        var out = status()
        out["error"] = error.localizedDescription
        if let failure = error as? Cloud.Failure {
            out["code"] = failure.code
            out["status"] = failure.status
            if let seen = failure.seen {
                out["seen"] = seen
                // The bench prints only the error: say the fingerprint in it.
                out["error"] = "\(failure.message) It showed \(Cloud.pairs(seen)) — `cloud pair CODE --trust \(seen)` trusts it."
            }
        }
        return out
    }

    static func status() -> [String: Any] {
        let cloud = Cloud.shared
        var out: [String: Any] = [
            "linked": cloud.isLinked,
            "signedIn": cloud.isSignedIn,
            "reachable": cloud.reachable,
            "deviceId": cloud.deviceId.uuidString.lowercased(),
            "deviceName": cloud.deviceName,
        ]
        if let link = cloud.link {
            out["host"] = link.host
            out["url"] = link.url.absoluteString
            out["fingerprint"] = link.fingerprint ?? NSNull()
            out["serverVersion"] = cloud.serverVersion ?? NSNull()
            out["shareLinks"] = cloud.supports(.shareLinks) ?? NSNull()
        }
        if let account = cloud.account {
            out["email"] = account.email
            out["displayName"] = account.displayName
            out["userId"] = account.userId.uuidString.lowercased()
        }
        // The code this Copper is showing, never the code itself.
        if let shown = CloudPairing.shared.current {
            var pairing: [String: Any] = ["id": shown.id.uuidString.lowercased(), "expiresAt": CloudSync.stamp(shown.expiresAt),
                                          "live": CloudPairing.shared.live != nil]
            switch CloudPairing.shared.outcome {
            case .used(let at)?: pairing["used"] = CloudSync.stamp(at)
            case .revoked?: pairing["revoked"] = true
            case .none: break
            }
            out["pairing"] = pairing
        }
        out["sync"] = CloudSync.shared.status
        out["devices"] = CloudSync.shared.otherDevices.map { device in
            ["name": device.name, "domain": device.domain,
             "updated": device.updated.map { CloudSync.stamp($0) } ?? NSNull(),
             "tabs": device.tabs.map { ["url": $0.url, "title": $0.title, "space": $0.space.map { $0 as Any } ?? NSNull()] as [String: Any] }] as [String: Any]
        }
        return out
    }
}

