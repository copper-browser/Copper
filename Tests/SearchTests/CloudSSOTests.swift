import Foundation
import Network
import Testing
@testable import Search

// Copper Cloud single sign-on (Fork/Cloud/CloudSSO.swift): the join link,
// discovery, the authorization address, PKCE and copper://cloud/join as
// pure checks (the same ones `./bench cloud selftest` runs), then the parts
// that talk — the loopback listener taking the browser's redirect, and the
// two requests against a pretend copper-cloud on this Mac. Nothing here
// signs this Mac in: keeping the answer is the pairing path's
// (`Cloud.adoptSignedIn`), and a test must not write a world's cloud.json.

@Suite("Cloud single sign-on")
struct CloudSSOTests {
    @Test func ssoPureChecks() {
        let fp = String(repeating: "ab", count: 32)
        if case .sso(let code)? = Cloud.parseCode("copper-cloud://100.57.251.123:443/#sso=google&fp=\(fp)") {
            #expect(code.url.absoluteString == "https://100.57.251.123:443" && code.provider == "google" && code.fingerprint == fp)
            #expect(Cloud.parseCode(code.link) == .sso(code))
        } else { Issue.record("sso: join link with fp") }
        if case .sso(let code)? = Cloud.parseCode(" copper-cloud://copper.dev.exowatt.com/#sso=google\n") {
            #expect(code.url.absoluteString == "https://copper.dev.exowatt.com" && code.fingerprint == nil)
        } else { Issue.record("sso: ACME join link, no fp") }
        if case .sso(let code)? = Cloud.parseCode("copper-cloud://h:1/#sso=Google&fp=" + Array(repeating: "AB", count: 32).joined(separator: ":")) {
            #expect(code.fingerprint == fp && code.provider == "Google")
        } else { Issue.record("sso: colon fp") }
        if case .sso(let code)? = Cloud.parseCode("http://127.0.0.1:8443/#sso=google") {
            #expect(code.url.scheme == "http" && code.fingerprint == nil)
        } else { Issue.record("sso: loopback http") }
        #expect(Cloud.parseCode("copper-cloud://h:1/#sso=google&fp=12") == nil)
        #expect(Cloud.parseCode("http://evil.example.com/#sso=google") == nil)
        #expect(Cloud.parseCode("copper-cloud://h:1/#sso=../admin") == nil
            && Cloud.parseCode("copper-cloud://h:1/#sso=a%2Fb") == nil && Cloud.parseCode("copper-cloud://h:1/#sso=") == nil)
        #expect(Cloud.parseLinkCode("copper-cloud://h:1/#sso=google") == nil)
        if case .link? = Cloud.parseCode("copper-cloud://h:1/#k=key&sso=google") {} else { Issue.record("sso: key wins") }

        let body = Data("""
        {"enabled": true, "password_signin": false,
         "providers": [{"id": "google", "kind": "google", "name": "Google",
           "client_id": "123-abc.apps.googleusercontent.com",
           "authorization_endpoint": "https://accounts.google.com/o/oauth2/v2/auth",
           "scopes": ["openid", "email", "profile"], "domains": ["exowatt.com"], "hd": "exowatt.com"}]}
        """.utf8)
        let found = try? JSONDecoder().decode(Cloud.SSODiscovery.self, from: body)
        #expect(found?.enabled == true && found?.passwordSignin == false && found?.usable.first?.clientId == "123-abc.apps.googleusercontent.com"
            && found?.usable.first?.hd == "exowatt.com" && found?.usable.first?.domains == ["exowatt.com"])
        let off = try? JSONDecoder().decode(Cloud.SSODiscovery.self, from: Data(#"{"enabled": false, "password_signin": true, "providers": []}"#.utf8))
        #expect(off?.usable.isEmpty == true && off?.passwordSignin == true)
        let disabledButListed = Cloud.SSODiscovery(enabled: false, providers: found?.providers ?? [])
        #expect(disabledButListed.usable.isEmpty)
        let bare = try? JSONDecoder().decode(Cloud.SSODiscovery.self, from: Data(#"{"enabled": true, "providers": [{"id": "okta", "client_id": "c", "authorization_endpoint": "https://o.example.com/authorize"}]}"#.utf8))
        #expect(bare?.usable.first?.name == "Okta" && bare?.usable.first?.kind == "oidc" && bare?.passwordSignin == true)

        if let found {
            #expect((try? CloudSSO.pick(found, id: "google", host: "h"))?.id == "google")
            #expect((try? CloudSSO.pick(found, id: nil, host: "h"))?.id == "google")
            #expect((try? CloudSSO.pick(found, id: "okta", host: "h")) == nil)
        }
        #expect((try? CloudSSO.pick(.none, id: nil, host: "h")) == nil)

        let provider = Cloud.SSODiscovery.Provider(id: "google", name: "Google", clientId: "123-abc.apps.googleusercontent.com",
                                                   authorizationEndpoint: "https://accounts.google.com/o/oauth2/v2/auth",
                                                   domains: ["exowatt.com"], hd: "exowatt.com")
        let redirect = CloudSSO.redirect(port: 53682)
        let url = CloudSSO.authorizeURL(provider, redirect: redirect, state: "st-1", challenge: "ch_1")
        let items = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        func item(_ name: String) -> String? { items.first { $0.name == name }?.value }
        #expect(url?.host() == "accounts.google.com" && url?.path() == "/o/oauth2/v2/auth" && url?.scheme == "https")
        #expect(item("client_id") == provider.clientId && item("response_type") == "code"
            && item("scope") == "openid email profile" && item("redirect_uri") == "http://127.0.0.1:53682/" && item("state") == "st-1"
            && item("code_challenge") == "ch_1" && item("code_challenge_method") == "S256" && item("prompt") == "select_account" && item("hd") == "exowatt.com")
        #expect(url?.absoluteString.contains("redirect_uri=http%3A%2F%2F127.0.0.1%3A53682%2F") == true
            && url?.absoluteString.contains("scope=openid%20email%20profile") == true)
        var noHD = provider; noHD.hd = nil
        #expect(CloudSSO.authorizeURL(noHD, redirect: redirect, state: "s", challenge: "c")?.absoluteString.contains("hd=") == false)
        var kept = provider; kept.authorizationEndpoint = "https://login.example.com/authorize?tenant=t1&prompt=none"
        let keptItems = CloudSSO.authorizeURL(kept, redirect: redirect, state: "s", challenge: "c").flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        #expect(keptItems.contains { $0.name == "tenant" && $0.value == "t1" } && keptItems.filter { $0.name == "prompt" }.map(\.value) == ["select_account"])
        var plain = provider; plain.authorizationEndpoint = "http://accounts.example.com/auth"
        #expect(CloudSSO.authorizeURL(plain, redirect: redirect, state: "s", challenge: "c") == nil)
        plain.authorizationEndpoint = "http://127.0.0.1:9/authorize"
        #expect(CloudSSO.authorizeURL(plain, redirect: redirect, state: "s", challenge: "c") != nil)

        #expect(CloudSSO.challenge("dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk") == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let v = CloudSSO.verifier()
        #expect(v.count == 43 && v.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" } && v != CloudSSO.verifier())

        #expect(CloudLoopback.parse("/?code=4%2F0Ab&state=st-1&scope=email", state: "st-1") == .arrival(.code("4/0Ab")))
        #expect(CloudLoopback.parse("/?error=access_denied&state=st-1", state: "st-1") == .arrival(.refused("access_denied", nil)))
        #expect(CloudLoopback.parse("/?code=x&state=other", state: "st-1") == .wrongState && CloudLoopback.parse("/?code=x", state: "st-1") == .wrongState)
        #expect(CloudLoopback.parse("/favicon.ico", state: "st-1") == .other && CloudLoopback.parse("/", state: "st-1") == .other && CloudLoopback.parse("/x?code=1&state=st-1", state: "st-1") == .other)
        #expect(String(decoding: CloudLoopback.page(ok: false, heading: "<b>", line: "a&b").body, as: UTF8.self).contains("&lt;b&gt;"))

        #expect(Cloud.ssoFailure(Cloud.Failure(status: 403, code: "sso_domain", message: "only exowatt.com"), provider: provider).message == "Use your @exowatt.com account")
        var two = provider; two.domains = ["a.com", "b.com", "c.com"]
        #expect(CloudSSO.domainHint(two.domains) == "Use your @a.com, @b.com or @c.com account" && CloudSSO.domainHint(["a.com", "b.com"]) == "Use your @a.com or @b.com account")
        var noDom = provider; noDom.domains = []
        #expect(Cloud.ssoFailure(Cloud.Failure(status: 403, code: "sso_domain", message: "Use your work account"), provider: noDom).message == "Use your work account")
        #expect(Cloud.ssoFailure(Cloud.Failure(status: 404, code: "sso_disabled", message: ""), provider: provider).message.contains("turned off")
            && Cloud.ssoFailure(Cloud.Failure(status: 403, code: "sso_no_account", message: ""), provider: provider).message.contains("admin")
            && Cloud.ssoFailure(Cloud.Failure(status: 401, code: "sso_failed", message: ""), provider: provider).message.hasPrefix("Google"))
        #expect(CloudSSO.refusal("access_denied", nil, provider: "Google").contains("cancelled"))
        #expect(CloudLoopback.same("abc", "abc") && !CloudLoopback.same("abc", "abd") && !CloudLoopback.same("abc", "ab"))
        #expect(CloudSSO.sameInstance(URL(string: "https://h:443")!, URL(string: "https://H")!) && !CloudSSO.sameInstance(URL(string: "https://h:8443")!, URL(string: "https://h")!))

        let fp2 = String(repeating: "cd", count: 32)
        let link = "copper-cloud://100.57.251.123:443/#sso=google&fp=\(fp2)"
        let encoded = link.addingPercentEncoding(withAllowedCharacters: CharacterSet.alphanumerics) ?? link
        func joinCode(_ text: String) -> String? { URL(string: text).flatMap(CloudJoin.code(in:)) }
        #expect(joinCode("copper://cloud/join?code=\(encoded)") == link)
        #expect(joinCode("copper://cloud/join?code=copper-cloud://100.57.251.123:443/#sso=google&fp=\(fp2)") == link)
        #expect(joinCode("copper://cloud/join?code=copper-cloud://100.57.251.123:443/%23sso=google&fp=\(fp2)") == link)
        #expect(joinCode("copper://cloud/join?from=start&code=\(encoded)") == link)
        #expect(joinCode("copper://cloud/join?code=copper-cloud%3A%2F%2Fcopper.dev.exowatt.com%2F%23sso%3Dgoogle") == "copper-cloud://copper.dev.exowatt.com/#sso=google")
        #expect(joinCode("copper://canvas/join/tok?cloud=x") == nil && joinCode("copper://cloud/other?code=x") == nil)
        #expect(joinCode("copper://cloud/join") == nil)
    }

    @Test func joinLinkFromCopperURL() throws {
        let fp = String(repeating: "0f", count: 32)
        let link = "copper-cloud://100.57.251.123:443/#sso=google&fp=\(fp)"
        let encoded = try #require(link.addingPercentEncoding(withAllowedCharacters: .alphanumerics))
        let url = try #require(URL(string: "copper://cloud/join?code=\(encoded)"))
        let code = try #require(CloudJoin.code(in: url))
        guard case .sso(let sso)? = Cloud.parseCode(code) else {
            Issue.record("not a join link: \(code)")
            return
        }
        #expect(sso.fingerprint == fp)
        #expect(sso.provider == "google")
        #expect(sso.link == link)
    }

    @Test func pairingAndLinkCodesStillRead() {
        let fp = String(repeating: "ab", count: 32)
        if case .link? = Cloud.parseCode("copper-cloud://h:443/#k=key&fp=\(fp)") {} else { Issue.record("link code") }
        if case .pairing? = Cloud.parseCode("copper-cloud://h:443/#p=cp_\(String(repeating: "a", count: 20))&fp=\(fp)") {} else { Issue.record("pairing code") }
    }

    @MainActor @Test func loopbackTakesTheRedirectWithItsState() async throws {
        let loopback = CloudLoopback()
        let port = try await loopback.open(expecting: "st-42")
        #expect(port > 0)
        let base = "http://127.0.0.1:\(port)"

        // A stray request and another sign-in's redirect don't end the wait.
        let stray = try await Self.get(base + "/favicon.ico")
        #expect(stray.status == 404)
        let other = try await Self.get(base + "/?code=nope&state=someone-else")
        #expect(other.status == 400)

        // The browser coming back: it waits for its page while Copper finishes.
        let browser = Task.detached { try await Self.get(base + "/?code=4%2F0AbCd&state=st-42&scope=email") }
        let (arrival, reply) = try await loopback.callback()
        #expect(arrival == .code("4/0AbCd"))
        reply(CloudLoopback.page(ok: true, heading: "You're signed in — return to Copper", line: "You can close this tab."))
        let page = try await browser.value
        #expect(page.status == 200)
        #expect(page.body.contains("You&#39;re signed in") || page.body.contains("You're signed in"))
        loopback.close()
        #expect(loopback.closed)
    }

    @MainActor @Test func loopbackClosedEndsTheWait() async throws {
        let loopback = CloudLoopback()
        _ = try await loopback.open(expecting: "s")
        let waiting = Task { @MainActor in
            do { _ = try await loopback.callback(); return false } catch is CancellationError { return true } catch { return false }
        }
        try await Task.sleep(nanoseconds: 50_000_000)
        loopback.close()
        #expect(await waiting.value)
    }

    @MainActor @Test func loopbackAnswersAProviderRefusal() async throws {
        let loopback = CloudLoopback()
        let port = try await loopback.open(expecting: "s")
        let browser = Task.detached { try await Self.get("http://127.0.0.1:\(port)/?error=access_denied&state=s") }
        let (arrival, reply) = try await loopback.callback()
        #expect(arrival == .refused("access_denied", nil))
        reply(CloudLoopback.page(ok: false, heading: "Copper couldn't sign you in", line: "Cancelled."))
        #expect(try await browser.value.status == 400)
        loopback.close()
    }

    @MainActor @Test func discoveryAndExchangeAgainstAPretendCloud() async throws {
        let cloud = PretendCloud()
        let port = try await cloud.start()
        let url = try #require(URL(string: "http://127.0.0.1:\(port)"))

        let found = try await Cloud.discoverSSO(url: url, pin: nil)
        let provider = try #require(found.usable.first)
        #expect(provider.name == "Google")
        #expect(provider.domainHint == "Use your @exowatt.com account")

        let device = ["id": "6f1c2a8e-0000-4000-8000-000000000001", "name": "Test Mac"]
        let answer = try await Cloud.exchangeSSO(url: url, pin: nil, provider: provider, code: "good", verifier: "v" + String(repeating: "x", count: 42),
                                                 redirect: "http://127.0.0.1:53682/", device: device)
        #expect(answer.user.email == "farce@exowatt.com")
        #expect(answer.gateKey == "ck_gate")
        #expect(answer.created == true)
        #expect(answer.device?.id.uuidString.lowercased() == device["id"])
        let sent = try #require(cloud.lastBody)
        #expect(sent["code"] as? String == "good")
        #expect(sent["code_verifier"] as? String == "v" + String(repeating: "x", count: 42))
        #expect(sent["redirect_uri"] as? String == "http://127.0.0.1:53682/")
        #expect((sent["device"] as? [String: String]) == device)
        #expect(cloud.lastGate == nil, "no instance gate header on SSO requests")

        do {
            _ = try await Cloud.exchangeSSO(url: url, pin: nil, provider: provider, code: "gmail", verifier: "v", redirect: "http://127.0.0.1:1/", device: device)
            Issue.record("a personal account was let in")
        } catch let failure as Cloud.Failure {
            #expect(failure.code == "sso_domain")
            #expect(failure.message == "Use your @exowatt.com account")
        }
        cloud.stop()
    }

    @MainActor @Test func anOldCloudOffersNone() async throws {
        let cloud = PretendCloud(old: true)
        let port = try await cloud.start()
        let found = try await Cloud.discoverSSO(url: try #require(URL(string: "http://127.0.0.1:\(port)")), pin: nil)
        #expect(found == .none)
        cloud.stop()
    }

    /// The whole of it, end to end: `CloudSSO.start` against a pretend
    /// copper-cloud whose pretend provider is a closure here (it reads the
    /// authorization address and sends the browser straight back with a
    /// code), then the answer kept as a pairing keeps it — linked with the
    /// gate key, signed in, the session used. It writes a world's
    /// cloud.json, so it runs only in a world of its own and cleans up:
    ///
    ///     COPPER_SSO_E2E=1 SEARCH_PROBE=ssotest swift test --filter CloudSSOTests
    @MainActor @Test(.enabled(if: CloudSSOTests.ownWorld))
    func wholeFlowAgainstAPretendCloud() async throws {
        #expect(!Cloud.shared.isLinked, "the world must start unlinked")
        let pretend = PretendCloud()
        let port = try await pretend.start()
        let url = try #require(URL(string: "http://127.0.0.1:\(port)"))
        var asked: [String: String] = [:]
        let flow = CloudSSO.shared
        flow.start(CloudSSO.Target(url: url, pin: nil, provider: "google"), sync: false, open: { authorize in
            let items = URLComponents(url: authorize, resolvingAgainstBaseURL: false)?.queryItems ?? []
            for item in items { asked[item.name] = item.value ?? "" }
            pretend.challenge = asked["code_challenge"]
            guard let back = asked["redirect_uri"], let state = asked["state"] else { return false }
            Task.detached { _ = try? await URLSession.shared.data(from: URL(string: back + "?code=good&state=" + state)!) }
            return true
        })
        let deadline = Date().addingTimeInterval(20)
        while Date() < deadline {
            try await Task.sleep(nanoseconds: 50_000_000)
            if !flow.busy { break }
        }
        #expect(flow.phase == .idle, "\(flow.phase)")
        #expect(asked["client_id"] == "123-abc.apps.googleusercontent.com")
        #expect(asked["response_type"] == "code" && asked["prompt"] == "select_account" && asked["hd"] == "exowatt.com")
        #expect(asked["code_challenge_method"] == "S256")
        #expect(asked["redirect_uri"]?.hasPrefix("http://127.0.0.1:") == true && asked["redirect_uri"]?.hasSuffix("/") == true)
        #expect(pretend.verified, "the verifier sent matches the challenge")
        #expect(Cloud.shared.isSignedIn)
        #expect(Cloud.shared.link?.key == "ck_gate")
        #expect(Cloud.shared.link?.url == url)
        #expect(Cloud.shared.account?.email == "farce@exowatt.com")
        // The session is the one handed back, through the gate key.
        let deadline2 = Date().addingTimeInterval(5)
        while pretend.meGate == nil, Date() < deadline2 { try await Task.sleep(nanoseconds: 50_000_000) }
        #expect(pretend.meGate == "ck_gate")
        #expect(pretend.meToken == "Bearer cs_session")

        Cloud.shared.disconnect()
        pretend.stop()
        if let world = Store.world, world == CloudSSOTests.world { try? FileManager.default.removeItem(at: Store.folder) }
    }

    static let world = (ProcessInfo.processInfo.environment["SEARCH_PROBE"] ?? "").lowercased()
    static let ownWorld = ProcessInfo.processInfo.environment["COPPER_SSO_E2E"] != nil
        && !["", "1", "test", "dev"].contains(world)

    /// A GET the way a browser would make it, without following anything.
    static func get(_ address: String) async throws -> (status: Int, body: String) {
        let (data, response) = try await URLSession.shared.data(from: URL(string: address)!)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, String(decoding: data, as: UTF8.self))
    }
}

/// copper-cloud's two single sign-on routes, as the contract has them, on
/// 127.0.0.1 over plain HTTP (allowed to this Mac only).
@MainActor
private final class PretendCloud {
    private let old: Bool
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: Connection] = [:]
    private(set) var lastBody: [String: Any]?
    private(set) var lastGate: String?
    /// What the pretend provider was asked for, and whether the verifier fit it.
    var challenge: String?
    private(set) var verified = false
    private(set) var meGate: String?
    private(set) var meToken: String?

    init(old: Bool = false) { self.old = old }

    func start() async throws -> UInt16 {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        listener.newConnectionHandler = { [weak self] connection in
            MainActor.assumeIsolated { self?.accept(connection) }
        }
        return try await withCheckedThrowingContinuation { continuation in
            var resumed = false
            listener.stateUpdateHandler = { [weak listener] state in
                MainActor.assumeIsolated {
                    guard !resumed else { return }
                    switch state {
                    case .ready:
                        resumed = true
                        continuation.resume(returning: listener?.port?.rawValue ?? 0)
                    case .failed(let error):
                        resumed = true
                        continuation.resume(throwing: error)
                    default: break
                    }
                }
            }
            listener.start(queue: .main)
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.close() }
        connections = [:]
    }

    private func accept(_ connection: NWConnection) {
        let wrapped = Connection(connection) { [weak self] request, answer in
            MainActor.assumeIsolated { answer(self?.respond(request) ?? HTTPResponse(status: 500, body: Data())) }
        } gone: { [weak self] id in
            MainActor.assumeIsolated { _ = self?.connections.removeValue(forKey: id) }
        }
        connections[wrapped.id] = wrapped
        wrapped.open()
    }

    private func respond(_ request: HTTPRequest) -> HTTPResponse {
        if old { return HTTPResponse(status: 404, json: ["error": "not_found", "message": "not found"]) }
        switch (request.method, request.path) {
        case ("GET", "/v1/auth/sso"):
            return HTTPResponse(status: 200, json: [
                "enabled": true, "password_signin": true,
                "providers": [["id": "google", "kind": "google", "name": "Google",
                               "client_id": "123-abc.apps.googleusercontent.com",
                               "authorization_endpoint": "https://accounts.google.com/o/oauth2/v2/auth",
                               "scopes": ["openid", "email", "profile"], "domains": ["exowatt.com"], "hd": "exowatt.com"]],
            ])
        case ("POST", "/v1/auth/sso/google"):
            lastGate = request.headers["x-copper-instance"]
            let body = (try? JSONSerialization.jsonObject(with: request.body)) as? [String: Any] ?? [:]
            lastBody = body
            guard body["code"] as? String == "good" else {
                return HTTPResponse(status: 403, json: ["error": "sso_domain", "message": "Sign in with an exowatt.com account"])
            }
            if let challenge {
                verified = CloudSSO.challenge(body["code_verifier"] as? String ?? "") == challenge
                guard verified else { return HTTPResponse(status: 401, json: ["error": "sso_failed", "message": "bad verifier"]) }
            }
            let device = body["device"] as? [String: String] ?? [:]
            return HTTPResponse(status: 200, json: [
                "token": "cs_session", "gate_key": "ck_gate", "created": true,
                "user": ["id": "0b9c8f3e-1111-4000-8000-000000000002", "email": "farce@exowatt.com", "display_name": "Felipe Arce",
                         "created_at": "2026-10-19T00:00:00Z"],
                "device": ["id": device["id"] ?? "", "name": device["name"] ?? ""],
            ])
        case ("GET", "/v1/auth/me"):
            meGate = request.headers["x-copper-instance"]
            meToken = request.headers["authorization"]
            return HTTPResponse(status: 200, json: [
                "user": ["id": "0b9c8f3e-1111-4000-8000-000000000002", "email": "farce@exowatt.com", "display_name": "Felipe Arce"],
            ])
        default:
            return HTTPResponse(status: 404, json: ["error": "not_found", "message": "not found"])
        }
    }
}
