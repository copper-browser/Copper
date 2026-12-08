import AppKit
import Foundation
import Testing
@testable import Search

// The check solver (GateSolver.swift): the wire, the signer, the credentials
// and the flow's order. Nothing here touches a network: the transport and the
// page are pretend ones, and the signatures are pinned against canonical
// requests worked out independently (AWS's own get-vanilla vector among them).

private typealias W = GateWire

/// The first eight bytes of any PNG: enough to stand for one in a body.
private let png = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])

private let good = #"{"answer":{"tiles":[0,4]},"confidence":0.71,"cells":[{"index":0,"score":0.97,"selected":true,"x":0,"y":0,"side":100},{"index":1,"score":0.02,"selected":false,"x":100,"y":0,"side":100}],"ms":63.2}"#

// MARK: - pretend network, page and clock

/// Answers in turn from `script`; each entry is an answer or a thrown error. Counts every send.
private final class Wire: GateTransport, @unchecked Sendable {
    enum Step { case answer(Int, String), fail(Error) }
    private let lock = NSLock()
    private var script: [Step]
    private var _sent: [URLRequest] = []
    let delay: TimeInterval

    init(_ script: [Step], delay: TimeInterval = 0) {
        self.script = script
        self.delay = delay
    }

    var sent: [URLRequest] { lock.withLock { _sent } }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let step: Step = lock.withLock {
            _sent.append(request)
            return script.isEmpty ? .answer(200, good) : script.removeFirst()
        }
        if delay > 0 { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
        switch step {
        case .fail(let error): throw error
        case .answer(let status, let body):
            return (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: nil)!)
        }
    }
}

private final class Clock: @unchecked Sendable {
    private let lock = NSLock()
    private var _now: Date
    init(_ now: Date) { _now = now }
    var now: Date {
        get { lock.withLock { _now } }
        set { lock.withLock { _now = newValue } }
    }
}

private final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var _n = 0
    var n: Int { lock.withLock { _n } }
    func bump() { lock.withLock { _n += 1 } }
}

private let keys = AWSCredentials(accessKeyId: "AKIDEXAMPLE", secretAccessKey: "wJalrXUtnFEMI/K7MDENG+bPxRfiCYEXAMPLEKEY")

private func client(_ wire: Wire, loads: Counter = Counter(), failing: Bool = false) -> GateSolverClient {
    GateSolverClient(transport: wire, credentials: AWSCredentialCache { _ in
        loads.bump()
        if failing { throw GateSolverError.noCredentials("aegis") }
        return keys
    })
}

private func settings(_ mode: GateSolverMode, click: GateSolverClick = .confirm) -> GateSolverSettings {
    var s = GateSolverSettings()
    s.mode = mode
    s.click = click
    return s
}

/// A page with a 3×3 board of 100 px tiles at (50, 120), and what was done to it, in order.
@MainActor
private final class Board: GateSolverPage {
    let id: String
    var events: [String] = []
    var shown: GateBoard? = GateBoard(rect: CGRect(x: 50, y: 120, width: 300, height: 300), columns: 3,
                                      instruction: "Select all images with buses", frame: png)
    init(_ id: String = "tab-1") { self.id = id }

    /// Draws the board of a ticked box, but only after this many looks, the
    /// way a real challenge needs a beat to appear.
    var drawsAfter = 0
    var looks = 0
    func board() async -> GateBoard? {
        events.append("look")
        looks += 1
        if shown == nil, boxed, looks > drawsAfter {
            shown = GateBoard(rect: CGRect(x: 50, y: 120, width: 300, height: 300), columns: 3,
                              instruction: "Select all images with buses", frame: png)
        }
        return shown
    }
    func highlight(_ cells: [CGRect]) async { events.append("outline \(cells.map { "\(Int($0.minX)),\(Int($0.minY))" }.joined(separator: " "))") }
    func unhighlight() async { events.append("unoutline") }
    func click(_ point: CGPoint) async throws { events.append("click \(Int(point.x)),\(Int(point.y))") }

    /// A closed box: nothing to look at until it is ticked.
    var boxed = false
    var opens = 0
    func open() async -> Bool {
        events.append("open")
        opens += 1
        return boxed && shown == nil
    }
}

// MARK: - the wire

@Test func gateSolverSelectRequestIsTheContractsJSON() throws {
    let body = try W.body(.select(instruction: "  Select all images\n with   buses ", frame: png, grid: 3))
    #expect(String(decoding: body, as: UTF8.self) == #"{"frame":"iVBORw0KGgo=","grid":3,"instruction":"Select all images with buses","task":"select"}"#)
    // An instruction past the contract's 200 characters is cut; a grid outside 2…5 or no words is refused.
    let long = try W.body(.select(instruction: String(repeating: "a", count: 300), frame: png, grid: 4))
    let said = try #require(try JSONSerialization.jsonObject(with: long) as? [String: Any])
    #expect((said["instruction"] as? String)?.count == 200)
    #expect(throws: GateSolverError.self) { try W.body(.select(instruction: "buses", frame: png, grid: 9)) }
    #expect(throws: GateSolverError.self) { try W.body(.select(instruction: " \n ", frame: png, grid: 3)) }
}

@Test func gateSolverReadRequestIsTheFrameAlone() throws {
    let body = try W.body(.read(frame: png))
    #expect(String(decoding: body, as: UTF8.self) == #"{"frame":"iVBORw0KGgo=","task":"read"}"#)
    // Over the endpoint's 4 MB cap, nothing goes out.
    #expect(throws: GateSolverError.tooLarge) { try W.body(.read(frame: Data(count: 3_200_000))) }
}

@Test func gateSolverDecodesAGoodAnswer() throws {
    let reply = try W.decode(Data(good.utf8))
    #expect(reply.tiles == [0, 4])
    #expect(reply.text == nil)
    #expect(reply.confidence == 0.71)
    #expect(reply.ms == 63.2)
    #expect(reply.cells == [W.Reply.Cell(index: 0, score: 0.97, selected: true), W.Reply.Cell(index: 1, score: 0.02, selected: false)])
    let read = try W.decode(Data(#"{"answer":{"text":"x7kq2"},"confidence":0.93,"cells":[],"ms":41.7}"#.utf8))
    #expect(read.text == "x7kq2")
    #expect(read.tiles == nil)
    // The error envelope, and SageMaker's own.
    let said = W.error(Data(#"{"error":{"code":"unsupported","message":"no head"}}"#.utf8))
    #expect(said?.code == "unsupported" && said?.message == "no head")
    #expect(W.error(Data(#"{"message":"Endpoint not found"}"#.utf8))?.message == "Endpoint not found")
}

@Test func gateSolverDropsTilesOffTheBoard() throws {
    let reply = try W.decode(Data(#"{"answer":{"tiles":[4,0,9,12,4,8]},"confidence":0.8,"cells":[],"ms":1}"#.utf8))
    #expect(W.tiles(reply, columns: 3) == [0, 4, 8])
    #expect(W.tiles(reply, columns: 4) == [0, 4, 8, 9, 12])
    #expect(W.tiles(reply, columns: 0) == [])
    let none = try W.decode(Data(#"{"answer":{"tiles":[9,10]},"confidence":0.8,"cells":[],"ms":1}"#.utf8))
    #expect(W.tiles(none, columns: 3) == [])
}

@Test func gateSolverRejectsAMalformedBody() {
    let bodies = [
        "not json",
        "[]",
        #"{"answer":{"tiles":[0]},"cells":[],"ms":1}"#, // no confidence
        #"{"answer":{"tiles":[0]},"confidence":1.5,"cells":[],"ms":1}"#,
        #"{"answer":{"tiles":[0],"text":"a"},"confidence":0.5,"cells":[],"ms":1}"#,
        #"{"answer":{"tiles":[0.5]},"confidence":0.5,"cells":[],"ms":1}"#,
        #"{"answer":{"tiles":[-1]},"confidence":0.5,"cells":[],"ms":1}"#,
        #"{"answer":{"text":""},"confidence":0.5,"cells":[],"ms":1}"#,
        #"{"answer":{"tiles":[0]},"confidence":0.5,"cells":[{"index":0,"score":0.9,"selected":1}],"ms":1}"#,
        #"{"answer":{"tiles":[0]},"confidence":0.5,"cells":{},"ms":1}"#,
        #"{"answer":{"tiles":[0]},"confidence":0.5,"cells":[],"ms":-1}"#,
    ]
    for body in bodies {
        #expect(throws: GateSolverError.self, "\(body)") { try W.decode(Data(body.utf8)) }
    }
}

// MARK: - the signer

@Test func gateSolverSignsAWSsGetVanillaVector() {
    // aws-sig-v4-test-suite/get-vanilla: the published signature.
    let date = Date(timeIntervalSince1970: 1_440_938_160) // 2015-08-30T12:36:00Z
    let signed = SigV4.sign(method: "GET", path: "/", query: [], headers: ["Host": "example.amazonaws.com", "X-Amz-Date": "20150830T123600Z"],
                            payloadHash: "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855",
                            credentials: keys, service: "service", region: "us-east-1", date: date)
    #expect(signed.signature == "5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31")
    #expect(signed.authorization == "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20150830/us-east-1/service/aws4_request, SignedHeaders=host;x-amz-date, Signature=5fa00fa31553b73ebf1942676e86291e8372ff2a2260956d9b8aae1d763fbf31")
}

@Test func gateSolverSignsTheInvocationExactly() throws {
    let url = try #require(GateSolverSettings().url)
    #expect(url.absoluteString == "https://runtime.sagemaker.us-east-1.amazonaws.com/endpoints/aegis-gate-dev/invocations")
    let date = Date(timeIntervalSince1970: 1_796_644_800) // 2026-12-07T12:00:00Z
    let body = Data(#"{"frame":"AAAA","task":"read"}"#.utf8)
    let signed = SigV4.sign(method: "POST", url: url, body: body, credentials: keys, service: "sagemaker", region: "us-east-1", date: date)
    let hash = "4792c2f586803b48f6fac08f234ebc5e8a746cca27ffd4732174a26700d66267"
    #expect(signed.canonicalRequest == """
    POST
    /endpoints/aegis-gate-dev/invocations

    host:runtime.sagemaker.us-east-1.amazonaws.com
    x-amz-content-sha256:\(hash)
    x-amz-date:20261207T120000Z

    host;x-amz-content-sha256;x-amz-date
    \(hash)
    """)
    #expect(signed.signature == "39a9fbb4156e225451b3ac353bf482ed8ba372b92058b7b1f7de329315c01e61")
    #expect(signed.headers == ["x-amz-date": "20261207T120000Z", "x-amz-content-sha256": hash])
    var request = URLRequest(url: url)
    SigV4.apply(signed, to: &request)
    #expect(request.value(forHTTPHeaderField: "Authorization") == "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/20261207/us-east-1/sagemaker/aws4_request, SignedHeaders=host;x-amz-content-sha256;x-amz-date, Signature=39a9fbb4156e225451b3ac353bf482ed8ba372b92058b7b1f7de329315c01e61")
    #expect(request.value(forHTTPHeaderField: "x-amz-security-token") == nil)
}

@Test func gateSolverSignsTheSessionTokenOnlyWhenTokenised() throws {
    let url = try #require(GateSolverSettings().url)
    let date = Date(timeIntervalSince1970: 1_796_644_800)
    let body = Data(#"{"frame":"AAAA","task":"read"}"#.utf8)
    var temporary = keys
    temporary.sessionToken = "FQoGZXIvYXdzEXAMPLETOKEN"
    let signed = SigV4.sign(method: "POST", url: url, body: body, credentials: temporary, service: "sagemaker", region: "us-east-1", date: date)
    #expect(signed.headers["x-amz-security-token"] == "FQoGZXIvYXdzEXAMPLETOKEN")
    #expect(signed.authorization.contains("SignedHeaders=host;x-amz-content-sha256;x-amz-date;x-amz-security-token,"))
    #expect(signed.signature == "d4cd849103ca9b9b020e5c49577f1aa8c51451847f16b35d54a521ea9e4149b6")
    // An empty token is no token.
    temporary.sessionToken = ""
    #expect(!temporary.tokenised)
    let plain = SigV4.sign(method: "POST", url: url, body: body, credentials: temporary, service: "sagemaker", region: "us-east-1", date: date)
    #expect(plain.headers["x-amz-security-token"] == nil)
    #expect(!plain.authorization.contains("x-amz-security-token"))
    #expect(plain.signature == "39a9fbb4156e225451b3ac353bf482ed8ba372b92058b7b1f7de329315c01e61")
}

// MARK: - credentials

@Test func gateSolverRereadsCredentialsWithinFiveMinutesOfExpiry() async throws {
    let start = Date(timeIntervalSince1970: 1_796_644_800)
    let clock = Clock(start)
    let loads = Counter()
    let cache = AWSCredentialCache(now: { clock.now }) { _ in
        loads.bump()
        var c = keys
        c.sessionToken = "token-\(loads.n)"
        c.expiration = clock.now.addingTimeInterval(600) // ten minutes each
        return c
    }
    let source = AWSCredentialSource(profile: "aegis", roleArn: nil, region: "us-east-1")
    #expect(try await cache.current(source).sessionToken == "token-1")
    clock.now = start.addingTimeInterval(299) // 5 min 1 s left: kept
    #expect(try await cache.current(source).sessionToken == "token-1")
    #expect(loads.n == 1)
    clock.now = start.addingTimeInterval(301) // under 5 min left: read again
    #expect(try await cache.current(source).sessionToken == "token-2")
    #expect(loads.n == 2)
    // Another profile is another set; `forget` (AWS refused them) reads again.
    _ = try await cache.current(AWSCredentialSource(profile: "other", roleArn: nil, region: "us-east-1"))
    #expect(loads.n == 3)
    await cache.forget()
    _ = try await cache.current(AWSCredentialSource(profile: "other", roleArn: nil, region: "us-east-1"))
    #expect(loads.n == 4)
}

@Test func gateSolverFindsCredentialsAsTheCLIDoes() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("gate-solver-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home.appendingPathComponent(".aws"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: home) }
    try """
    [aegis]
    aws_access_key_id = AKIDFILE
    aws_secret_access_key = secretfile
    aws_session_token = tokenfile
    """.write(to: home.appendingPathComponent(".aws/credentials"), atomically: true, encoding: .utf8)
    try """
    # comment
    [profile other]
    region = us-east-1
    aws_access_key_id = AKIDCONFIG
    aws_secret_access_key = secretconfig
    s3 =
      max_concurrent_requests = 4
    """.write(to: home.appendingPathComponent(".aws/config"), atomically: true, encoding: .utf8)
    let loader = AWSCredentialLoader(env: [:], home: home, transport: Wire([]))
    let aegis = try await loader.baseCredentials("aegis")
    #expect(aegis == AWSCredentials(accessKeyId: "AKIDFILE", secretAccessKey: "secretfile", sessionToken: "tokenfile"))
    #expect(try await loader.baseCredentials("other") == AWSCredentials(accessKeyId: "AKIDCONFIG", secretAccessKey: "secretconfig"))
    await #expect(throws: GateSolverError.noCredentials("missing")) { try await loader.baseCredentials("missing") }
    // The environment's keys, with AWS_SESSION_TOKEN, come first.
    let env = AWSCredentialLoader(env: ["AWS_ACCESS_KEY_ID": "AKIDENV", "AWS_SECRET_ACCESS_KEY": "secretenv", "AWS_SESSION_TOKEN": "tokenenv"],
                                  home: home, transport: Wire([]))
    #expect(try await env.baseCredentials("aegis") == AWSCredentials(accessKeyId: "AKIDENV", secretAccessKey: "secretenv", sessionToken: "tokenenv"))
    // A profile with nothing to give falls to its spare.
    let spareHome = FileManager.default.temporaryDirectory.appendingPathComponent("gate-solver-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: spareHome.appendingPathComponent(".aws"), withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: spareHome) }
    try "[stale]\nregion = us-east-1\n" .write(to: spareHome.appendingPathComponent(".aws/config"), atomically: true, encoding: .utf8)
    try "[aegis]\naws_access_key_id = AKIDSPARE\naws_secret_access_key = secretshare\n"
        .write(to: spareHome.appendingPathComponent(".aws/credentials"), atomically: true, encoding: .utf8)
    let stale = AWSCredentialLoader(env: [:], home: spareHome, transport: Wire([]))
    let fell = try await stale.load(AWSCredentialSource(profile: "stale", spares: ["aegis"], roleArn: nil, region: "us-east-1"))
    #expect(fell == AWSCredentials(accessKeyId: "AKIDSPARE", secretAccessKey: "secretshare"))
    // Out of spares as well: the last one's error is the one reported.
    await #expect(throws: GateSolverError.noCredentials("also-gone")) {
        try await stale.load(AWSCredentialSource(profile: "gone", spares: ["also-gone"], roleArn: nil, region: "us-east-1"))
    }
    // credential_process's answer.
    let process = try AWSCredentialLoader.process(Data(#"{"Version":1,"AccessKeyId":"A","SecretAccessKey":"S","SessionToken":"T","Expiration":"2026-12-07T13:00:00Z"}"#.utf8), profile: "aegis")
    #expect(process.tokenised && process.expiration == Date(timeIntervalSince1970: 1_796_648_400))
}

// MARK: - settings

@Test func gateSolverShipsOff() throws {
    let store = try #require(UserDefaults(suiteName: "gate-solver-\(UUID().uuidString)"))
    let s = GateSolverSettings.read(store, env: [:])
    #expect(s.mode == .off && s.click == .confirm)
    #expect(s.hotkey?.text == "⇧⌘G")
    #expect(s.endpoint == "aegis-gate-dev" && s.region == "us-east-1" && s.profile == "aegis" && s.roleArn == nil)
    #expect(GateSolverSettings.read(store, env: ["AWS_PROFILE": "exowatt-sso"]).profile == "exowatt-sso")
    store.set("mine", forKey: GateSolverSettings.Key.profile)
    #expect(GateSolverSettings.read(store, env: [:]).profile == "mine")
    #expect(GateSolverSettings.read(store, env: ["AWS_PROFILE": "exowatt-sso"]).profile == "exowatt-sso")
    // The master switch: on is the last mode that wasn't off (hotkey the first time).
    GateSolverSettings.setOn(true, store)
    #expect(GateSolverSettings.read(store, env: [:]).mode == .hotkey)
    store.set("auto", forKey: GateSolverSettings.Key.mode)
    GateSolverSettings.setOn(false, store)
    #expect(GateSolverSettings.read(store, env: [:]).mode == .off)
    GateSolverSettings.setOn(true, store)
    #expect(GateSolverSettings.read(store, env: [:]).mode == .auto)
    // A name with something to escape in it is not sent anywhere.
    var bad = GateSolverSettings()
    bad.endpoint = "a/../b"
    #expect(bad.url == nil)
}

@Test func gateSolverMinConfidenceDefaultsToHalf() throws {
    let store = try #require(UserDefaults(suiteName: "gate-solver-\(UUID().uuidString)"))
    #expect(GateSolverSettings().minConfidence == 0.5)
    #expect(GateSolverSettings.read(store, env: [:]).minConfidence == 0.5)
}

@Test func gateSolverMinConfidenceHonoursStoredZeroAndOne() throws {
    let store = try #require(UserDefaults(suiteName: "gate-solver-\(UUID().uuidString)"))
    store.set(0.0, forKey: GateSolverSettings.Key.minConfidence)
    #expect(GateSolverSettings.read(store, env: [:]).minConfidence == 0)
    store.set(1.0, forKey: GateSolverSettings.Key.minConfidence)
    #expect(GateSolverSettings.read(store, env: [:]).minConfidence == 1)
    store.set(0.3, forKey: GateSolverSettings.Key.minConfidence)
    #expect(GateSolverSettings.read(store, env: [:]).minConfidence == 0.3)
}

@Test func gateSolverMinConfidenceClampsOutOfRangeNumbers() throws {
    let store = try #require(UserDefaults(suiteName: "gate-solver-\(UUID().uuidString)"))
    for (stored, read) in [(1.7, 1.0), (-0.2, 0.0), (42.0, 1.0), (-3.0, 0.0)] {
        store.set(stored, forKey: GateSolverSettings.Key.minConfidence)
        #expect(GateSolverSettings.read(store, env: [:]).minConfidence == read)
    }
    store.set(-5, forKey: GateSolverSettings.Key.minConfidence) // an integer
    #expect(GateSolverSettings.read(store, env: [:]).minConfidence == 0)
}

@Test func gateSolverMinConfidenceNonNumbersNaNInfAndBoolsFallBackToHalf() throws {
    let store = try #require(UserDefaults(suiteName: "gate-solver-\(UUID().uuidString)"))
    let garbage: [Any] = ["high", "", "0.3x", true, false, Double.nan, Double.infinity, -Double.infinity, [0.2], ["v": 0.2], Data([1])]
    for value in garbage {
        store.set(value, forKey: GateSolverSettings.Key.minConfidence)
        #expect(GateSolverSettings.read(store, env: [:]).minConfidence == 0.5, "stored \(value)")
    }
    #expect(GateSolverSettings.minConfidence(nil) == 0.5)
    #expect(GateSolverSettings.minConfidence(Double.nan) == 0.5)
    #expect(GateSolverSettings.minConfidence(Double.infinity) == 0.5)
    #expect(GateSolverSettings.minConfidence(true) == 0.5)
}

// MARK: - the flow

@MainActor @Test func gateSolverOffNeverTouchesTheNetwork() async {
    let wire = Wire([])
    let loads = Counter()
    let solver = GateSolver(client: client(wire, loads: loads), settings: { settings(.off) })
    solver.settle = 0.01
    let page = Board()
    #expect(await solver.run(page, trigger: .hotkey) == .off)
    #expect(await solver.run(page, trigger: .load) == .off)
    solver.loaded(page)
    try? await Task.sleep(nanoseconds: 80_000_000)
    #expect(page.events.isEmpty)
    #expect(wire.sent.isEmpty && loads.n == 0)
    #expect(solver.status == nil)
    // Hotkey mode ignores loads too.
    let keyOnly = GateSolver(client: client(wire, loads: loads), settings: { settings(.hotkey) })
    keyOnly.settle = 0.01
    keyOnly.loaded(page)
    try? await Task.sleep(nanoseconds: 80_000_000)
    #expect(await keyOnly.run(page, trigger: .load) == .off)
    #expect(page.events.isEmpty && wire.sent.isEmpty)
}

@MainActor @Test func gateSolverConfirmOutlinesFirstAndClicksOnTheSecondPress() async {
    let wire = Wire([.answer(200, good)])
    let solver = GateSolver(client: client(wire), settings: { settings(.hotkey) }) // confirm is the default
    let page = Board()
    #expect(await solver.run(page, trigger: .hotkey) == .highlighted([0, 4]))
    #expect(page.events == ["look", "outline 50,120 150,220"])
    #expect(solver.waiting(page.id) == [0, 4])
    #expect(solver.status?.text.contains("Press ⇧⌘G to click them") == true)
    #expect(wire.sent.count == 1)
    let request = wire.sent[0]
    #expect(request.httpMethod == "POST")
    #expect(request.value(forHTTPHeaderField: "Authorization")?.hasPrefix("AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/") == true)
    #expect(request.httpBody.map { String(decoding: $0, as: UTF8.self) } == #"{"frame":"iVBORw0KGgo=","grid":3,"instruction":"Select all images with buses","task":"select"}"#)

    #expect(await solver.run(page, trigger: .hotkey) == .clicked([0, 4]))
    #expect(page.events == ["look", "outline 50,120 150,220", "unoutline", "look", "click 100,170", "click 200,270"])
    #expect(wire.sent.count == 1) // the second press asks nothing
    #expect(solver.waiting(page.id) == nil && solver.status == nil)
}

@MainActor @Test func gateSolverConfirmDropsTilesWhenTheBoardMoved() async {
    let solver = GateSolver(client: client(Wire([])), settings: { settings(.hotkey) })
    let page = Board()
    #expect(await solver.run(page, trigger: .hotkey) == .highlighted([0, 4]))
    page.shown?.rect.origin.y += 40
    #expect(await solver.run(page, trigger: .hotkey) == .changed)
    #expect(!page.events.contains { $0.hasPrefix("click") })
}

@MainActor @Test func gateSolverAnswerModeClicksAtOnceUnlessUnsure() async {
    let sure = Board()
    let solver = GateSolver(client: client(Wire([])), settings: { settings(.hotkey, click: .answer) })
    #expect(await solver.run(sure, trigger: .hotkey) == .clicked([0, 4]))
    #expect(sure.events == ["look", "click 100,170", "click 200,270"])
    let unsure = Board()
    let doubt = #"{"answer":{"tiles":[1]},"confidence":0.3,"cells":[],"ms":2}"#
    let wary = GateSolver(client: client(Wire([.answer(200, doubt)])), settings: { settings(.hotkey, click: .answer) })
    #expect(await wary.run(unsure, trigger: .hotkey) == .highlighted([1]))
    #expect(!unsure.events.contains { $0.hasPrefix("click") })
}

private func settings(_ mode: GateSolverMode, click: GateSolverClick, minConfidence: Double) -> GateSolverSettings {
    var s = settings(mode, click: click)
    s.minConfidence = minConfidence
    return s
}

@MainActor @Test func gateSolverStoredZeroMinConfidenceClicksALowConfidenceAnswer() async throws {
    let store = try #require(UserDefaults(suiteName: "gate-solver-\(UUID().uuidString)"))
    store.set("hotkey", forKey: GateSolverSettings.Key.mode)
    store.set("answer", forKey: GateSolverSettings.Key.click)
    store.set(0.0, forKey: GateSolverSettings.Key.minConfidence)
    let stub = #"{"answer":{"tiles":[1]},"confidence":0.12,"cells":[],"ms":2}"#
    let solver = GateSolver(client: client(Wire([.answer(200, stub)])), settings: { GateSolverSettings.read(store, env: [:]) })
    let page = Board()
    #expect(await solver.run(page, trigger: .hotkey) == .clicked([1]))
    #expect(page.events.filter { $0.hasPrefix("click") }.count == 1)
    #expect(!page.events.contains { $0.hasPrefix("outline") })
}

@MainActor @Test func gateSolverStoredOneMinConfidenceNeverClicksANinetyPercentAnswer() async throws {
    let store = try #require(UserDefaults(suiteName: "gate-solver-\(UUID().uuidString)"))
    store.set("hotkey", forKey: GateSolverSettings.Key.mode)
    store.set("answer", forKey: GateSolverSettings.Key.click)
    store.set(1.0, forKey: GateSolverSettings.Key.minConfidence)
    let sure = #"{"answer":{"tiles":[1]},"confidence":0.9,"cells":[],"ms":2}"#
    let solver = GateSolver(client: client(Wire([.answer(200, sure)])), settings: { GateSolverSettings.read(store, env: [:]) })
    let page = Board()
    #expect(await solver.run(page, trigger: .hotkey) == .highlighted([1]))
    #expect(!page.events.contains { $0.hasPrefix("click") })
    #expect(solver.status?.text.contains("(not sure)") == true)
}

@MainActor @Test func gateSolverGarbageMinConfidenceActsAsHalf() async throws {
    let store = try #require(UserDefaults(suiteName: "gate-solver-\(UUID().uuidString)"))
    store.set("hotkey", forKey: GateSolverSettings.Key.mode)
    store.set("answer", forKey: GateSolverSettings.Key.click)
    store.set("lots", forKey: GateSolverSettings.Key.minConfidence)
    let read = { GateSolverSettings.read(store, env: [:]) }
    let below = Board()
    let doubt = #"{"answer":{"tiles":[1]},"confidence":0.49,"cells":[],"ms":2}"#
    #expect(await GateSolver(client: client(Wire([.answer(200, doubt)])), settings: read).run(below, trigger: .hotkey) == .highlighted([1]))
    #expect(!below.events.contains { $0.hasPrefix("click") })
    let at = Board()
    let half = #"{"answer":{"tiles":[1]},"confidence":0.5,"cells":[],"ms":2}"#
    #expect(await GateSolver(client: client(Wire([.answer(200, half)])), settings: read).run(at, trigger: .hotkey) == .clicked([1]))
}

@MainActor @Test func gateSolverConfirmOnlyOutlinesUnderTheThreshold() async {
    // Under the threshold, confirm outlines and waits, exactly as with the default; only the second press clicks.
    let doubt = #"{"answer":{"tiles":[1]},"confidence":0.3,"cells":[],"ms":2}"#
    for threshold in [0.5, 0.8, 1.0] {
        let page = Board()
        let solver = GateSolver(client: client(Wire([.answer(200, doubt)])), settings: { settings(.hotkey, click: .confirm, minConfidence: threshold) })
        #expect(await solver.run(page, trigger: .hotkey) == .highlighted([1]))
        #expect(!page.events.contains { $0.hasPrefix("click") })
        #expect(solver.waiting(page.id) == [1])
        #expect(solver.status?.text.contains("(not sure)") == true)
    }
    // Answer mode under the threshold: the same outline, no click.
    let page = Board()
    let wary = GateSolver(client: client(Wire([.answer(200, doubt)])), settings: { settings(.hotkey, click: .answer, minConfidence: 0.31) })
    #expect(await wary.run(page, trigger: .hotkey) == .highlighted([1]))
    #expect(!page.events.contains { $0.hasPrefix("click") })
}

@MainActor @Test func gateSolverRetriesOnceOnATransportErrorAndNeverOnA400() async {
    // One transport failure, then the answer: two sends, solved.
    let flaky = Wire([.fail(URLError(.networkConnectionLost)), .answer(200, good)])
    #expect(await GateSolver(client: client(flaky), settings: { settings(.hotkey) }).run(Board(), trigger: .hotkey) == .highlighted([0, 4]))
    #expect(flaky.sent.count == 2)
    // Two: given up after the one retry, quietly, with one line.
    let down = Wire([.fail(URLError(.cannotFindHost)), .fail(URLError(.cannotFindHost)), .answer(200, good)])
    let solver = GateSolver(client: client(down), settings: { settings(.hotkey) })
    let outcome = await solver.run(Board(), trigger: .hotkey)
    guard case .failed(.transport) = outcome else { Issue.record("expected a transport failure, got \(outcome)"); return }
    #expect(down.sent.count == 2)
    #expect(solver.status?.text == GateSolverError.transport("").line)
    // A 400 is an answer: never asked again.
    let refused = Wire([.answer(400, #"{"error":{"code":"bad_request","message":"grid must be an integer from 2 to 5"}}"#), .answer(200, good)])
    #expect(await GateSolver(client: client(refused), settings: { settings(.hotkey) }).run(Board(), trigger: .hotkey)
            == .failed(.http(status: 400, code: "bad_request", message: "grid must be an integer from 2 to 5")))
    #expect(refused.sent.count == 1)
    // Nor a 200 that isn't the contract.
    let skewed = Wire([.answer(200, #"{"answer":{"tiles":[0]}}"#)])
    #expect(await GateSolver(client: client(skewed), settings: { settings(.hotkey) }).run(Board(), trigger: .hotkey) == .failed(.malformed("confidence")))
    #expect(skewed.sent.count == 1)
}

@MainActor @Test func gateSolverWithoutASessionSaysSoInOneLine() async {
    let wire = Wire([])
    let solver = GateSolver(client: client(wire, failing: true), settings: { settings(.hotkey) })
    let page = Board()
    #expect(await solver.run(page, trigger: .hotkey) == .failed(.noCredentials("aegis")))
    #expect(wire.sent.isEmpty)
    #expect(solver.status?.text.contains("no working AWS session for profile aegis") == true)
    solver.dismiss()
    #expect(solver.status == nil)
    // Nothing left busy: the next press runs.
    #expect(await solver.run(page, trigger: .hotkey) == .failed(.noCredentials("aegis")))
}

@MainActor @Test func gateSolverRunsOneSolveATabAndNeedsTheWholeBoard() async {
    let slow = Wire([], delay: 0.3)
    let solver = GateSolver(client: client(slow), settings: { settings(.hotkey) })
    let page = Board()
    let first = Task { await solver.run(page, trigger: .hotkey) }
    try? await Task.sleep(nanoseconds: 50_000_000)
    #expect(await solver.run(page, trigger: .hotkey) == .busy)
    #expect(await solver.run(Board("tab-2"), trigger: .hotkey) == .highlighted([0, 4])) // another tab is free
    #expect(await first.value == .highlighted([0, 4]))
    // No board (no frame, instruction or lattice): nothing is sent.
    let bare = Board("tab-3")
    bare.shown = nil
    let before = slow.sent.count
    #expect(await solver.run(bare, trigger: .hotkey) == .noBoard)
    #expect(slow.sent.count == before)
}

@MainActor @Test func gateSolverAutoWaitsForTheLoadToSettleThenSolvesOnce() async {
    let wire = Wire([])
    let solver = GateSolver(client: client(wire), settings: { settings(.auto) })
    solver.settle = 0.1
    let page = Board()
    solver.loaded(page)
    try? await Task.sleep(nanoseconds: 40_000_000)
    solver.loaded(page) // a second load inside the wait: one solve, for the later one
    try? await Task.sleep(nanoseconds: 400_000_000)
    #expect(page.events.filter { $0 == "look" }.count == 1)
    #expect(wire.sent.count == 1)
    #expect(solver.waiting(page.id) == [0, 4])
    // The tile centres of a board, cut evenly.
    let board = page.shown!
    #expect(board.center(0) == CGPoint(x: 100, y: 170) && board.center(8) == CGPoint(x: 300, y: 370))
}

@MainActor @Test func gateSolverOnALoadTicksAClosedBoxAndLooksAgain() async {
    let wire = Wire([])
    let solver = GateSolver(client: client(wire), settings: { settings(.auto) })
    let page = Board()
    page.shown = nil
    page.boxed = true
    page.drawsAfter = 3 // a challenge that needs a beat after the tick
    #expect(await solver.run(page, trigger: .load) == .highlighted([0, 4]))
    #expect(page.opens == 1)
    #expect(page.events.filter { $0 == "look" }.count == 4)
    #expect(wire.sent.count == 1)
    #expect(solver.waiting(page.id) == [0, 4])
}

@MainActor @Test func gateSolverWaitsLongerThanAStudentWouldNeed() async {
    // A model that answers in tens of seconds and a slow page both make the
    // board arrive late; the look window has to outlast them.
    let wire = Wire([])
    let solver = GateSolver(client: client(wire), settings: { settings(.auto) })
    let page = Board()
    page.shown = nil
    page.boxed = true
    page.drawsAfter = 12
    #expect(await solver.run(page, trigger: .load) == .highlighted([0, 4]))
    #expect(page.events.filter { $0 == "look" }.count == 13)
}

@MainActor @Test func gateSolverOnAHotkeyPressDoesNotTickTheBox() async {
    let wire = Wire([])
    let solver = GateSolver(client: client(wire), settings: { settings(.hotkey) })
    let page = Board()
    page.shown = nil
    page.boxed = true
    page.drawsAfter = 99 // past the 20 looks: never drawn on its own
    // The person ticks the box themselves, then presses the key.
    #expect(await solver.run(page, trigger: .hotkey) == .noBoard)
    #expect(page.opens == 0)
    #expect(wire.sent.isEmpty)
}

// MARK: - where the board is: the page, or the vendor's frame

/// What one document measures: a 3×3 board of 100 px tiles 4 apart at (x, y)
/// in its own viewport, its instruction line above and Verify below.
private func scanned(x: CGFloat = 20, y: CGFloat = 80) -> Tools.GateDetect.Scan {
    var scan = Tools.GateDetect.Scan()
    for r in 0..<3 { for c in 0..<3 { scan.tiles.append(CGRect(x: x + CGFloat(c) * 104, y: y + CGFloat(r) * 104, width: 100, height: 100)) } }
    scan.lines = [CGRect(x: x, y: y - 60, width: 308, height: 56)]
    scan.controls = [CGRect(x: x + 228, y: y + 318, width: 80, height: 32)]
    return scan
}

/// A board both vendors really draw: one canvas with the prompt over its own
/// top band, a control under it and no tile elements at all.
private func painted(provider: String = "hcaptcha", at origin: CGPoint = CGPoint(x: 400, y: 150)) -> (scan: Tools.GateDetect.Scan, spot: CGPoint) {
    var scan = Tools.GateDetect.Scan()
    scan.boards = [CGRect(x: 10, y: 10, width: 500, height: 470)]
    scan.lines = [CGRect(x: 20, y: 21, width: 285, height: 21)]
    scan.controls = [CGRect(x: 426, y: 521, width: 84, height: 39)]
    return (scan, origin)
}

private func vendor(frame: Int?, within: Int? = nil, at origin: CGPoint = CGPoint(x: 400, y: 150),
                    provider: String = "hcaptcha") -> Tools.GateDetect.Finding {
    .init(provider: provider, label: provider, shape: .challenge, frame: frame, within: within,
          rect: CGRect(origin: origin, size: CGSize(width: 400, height: 600)))
}

@MainActor @Test func aVendorChallengeIsMeasuredInItsFrameAndPlacedOnThePage() async {
    var asked: [Int] = []
    let spot = await GateBoardSpot.locate([vendor(frame: 7)], page: { Issue.record("the page has no tile check"); return nil },
                                          inside: { asked.append($0); return $0 == 7 ? scanned() : nil })
    #expect(asked == [7])
    // The frame's (20, 80) grid, moved by the iframe's (400, 150): page coordinates.
    #expect(spot?.grid == CGRect(x: 420, y: 230, width: 308, height: 308))
    #expect(spot?.line == CGRect(x: 420, y: 170, width: 308, height: 56))
    #expect(spot?.frame == 7 && spot?.size == 3)
    // The words are still read in the frame's own coordinates.
    #expect(spot?.localGrid == CGRect(x: 20, y: 80, width: 308, height: 308))
    #expect(spot?.localLine == CGRect(x: 20, y: 20, width: 308, height: 56))
    // And what is clicked and outlined is on the page: tile 0's centre, tile 8's box.
    if let spot {
        let board = GateBoard(rect: spot.grid, columns: spot.size, instruction: "buses", frame: png)
        #expect(board.center(0) == CGPoint(x: 420 + 308.0 / 6, y: 230 + 308.0 / 6))
        #expect(board.cell(8).maxX == 728 && board.cell(8).maxY == 538)
    }
}

@MainActor @Test func aVendorFrameNotHeardFromGivesNoBoard() async {
    // The frame's number isn't one Copper can reach now: nothing, never a frame-local box.
    #expect(await GateBoardSpot.locate([vendor(frame: 7)], page: { nil }, inside: { $0 == 3 ? scanned() : nil }) == nil)
    // No number at all, or a box in a frame of a frame: not even asked.
    var asked = 0
    #expect(await GateBoardSpot.locate([vendor(frame: nil), vendor(frame: 7, within: 2)], page: { nil },
                                       inside: { _ in asked += 1; return scanned() }) == nil)
    #expect(asked == 0)
    // A frame with no whole board in it (here no instruction line): nothing either.
    var bare = scanned()
    bare.lines = []
    #expect(await GateBoardSpot.locate([vendor(frame: 7)], page: { nil }, inside: { _ in bare }) == nil)
    // Nor a line from the page lent to a grid from the frame.
    var lineless = scanned()
    lineless.lines = []
    var pageLine = Tools.GateDetect.Scan()
    pageLine.lines = [CGRect(x: 420, y: 170, width: 308, height: 56)]
    #expect(await GateBoardSpot.locate([vendor(frame: 7)], page: { pageLine }, inside: { _ in lineless }) == nil)
}

@MainActor @Test func aPaintedBoardIsFoundUnderItsOwnHeaderAndCutThreeAcross() async {
    // Nothing to lattice: one canvas, the prompt drawn over its top band.
    let (scan, origin) = painted()
    let spot = await GateBoardSpot.locate([vendor(frame: 7)], page: { nil }, inside: { _ in scan })
    let grid = try? #require(spot?.grid)
    // The header band (the line, 21 tall, 4 under it) is not part of the tiles.
    #expect(grid?.minY == 21 + 21 + 4 + origin.y)
    #expect(grid?.minX == 10 + origin.x && grid?.width == 500)
    #expect(spot?.size == 3)
    #expect(spot?.line.minY == 21 + origin.y)
}

@MainActor @Test func aPaintedBoardFourAcrossForRecaptcha() async {
    let (scan, _) = painted()
    let spot = await GateBoardSpot.locate([vendor(frame: 7, provider: "recaptcha")], page: { nil }, inside: { _ in scan })
    #expect(spot?.size == 4)
}

@MainActor @Test func aPaintedBoardWithNoControlUnderItGivesNoBoard() async {
    var (scan, _) = painted()
    scan.controls = []
    #expect(await GateBoardSpot.locate([vendor(frame: 7)], page: { nil }, inside: { _ in scan }) == nil)
}

@MainActor @Test func aTileCheckOnThePageWinsOverAVendorFrame() async {
    let onPage = Tools.GateDetect.Finding(provider: "tiles", label: "a 3×3 tile check", shape: .tiles, frame: nil, within: nil,
                                          rect: CGRect(x: 50, y: 120, width: 308, height: 308))
    var asked = 0
    // The detector ranks tiles first; the order here doesn't decide it either.
    let spot = await GateBoardSpot.locate([vendor(frame: 7), onPage], page: { scanned(x: 50, y: 120) },
                                          inside: { _ in asked += 1; return scanned() })
    #expect(spot?.grid == CGRect(x: 50, y: 120, width: 308, height: 308))
    #expect(spot?.frame == nil && spot?.offset == .zero)
    #expect(asked == 0)
    // The page's check, measured again somewhere else (it moved): no board, and no fallback to the frame.
    #expect(await GateBoardSpot.locate([onPage, vendor(frame: 7)], page: { scanned(x: 60, y: 120) },
                                       inside: { _ in asked += 1; return scanned() }) == nil)
    #expect(asked == 0)
}
