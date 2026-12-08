import AppKit
import CryptoKit
import Foundation
import os
import WebKit

// The check solver: an optional helper for the person at the keyboard that
// asks Aegis (a SageMaker endpoint, `aegis-gate-<env>`) to answer a tile
// check on the tab in front, and clicks the tiles it picks. Off by default.
//
//   off    — nothing: no key, no page-load hook, no network (the default);
//   hotkey — only when the person presses the binding (⇧⌘G unless changed);
//   auto   — also a beat (600 ms, debounced) after a page loads, once a load.
//
// `click` says what happens to the answer: `confirm` (the default) outlines
// the chosen tiles and clicks them on a second press; `answer` clicks them
// at once (an answer the model isn't sure of, confidence under
// `gateSolver.minConfidence`, 0.5 by default, is only outlined, as in confirm).
//
// What it may solve is decided by browser_gate's own detector
// (GateDetect.swift), unchanged: a tile check on the page itself, with its
// lattice (the grid and its column count, as the signature measured them),
// the line of instruction above it and a picture of the board. Nothing less
// is sent. browser_gate itself still answers nothing: this is the person's
// own tool, never an agent's, and it is not in the MCP catalogue.
//
// Every failure is quiet: no dialog, no window brought forward, nothing left
// busy. What the person should know goes in one dismissible line at the foot
// of the window (GateSolverUI.swift). The log gets one info line per solve;
// credentials never reach it.
//
// Wire contract v1 (aegis docs/serving.md, aegis/serve/contract.py):
//   POST https://runtime.sagemaker.{region}.amazonaws.com/endpoints/{endpoint}/invocations
//   {"task":"select","instruction":"…","frame":"<base64 png>","grid":3} or {"task":"read","frame":"…"}
//   → {"answer":{"tiles":[0,4]}|{"text":"…"},"confidence":0.71,"cells":[…],"ms":63.2}
//   or {"error":{"code","message"}} with the matching status. SigV4, service "sagemaker".

// MARK: - settings

enum GateSolverMode: String, CaseIterable, Identifiable {
    case off, hotkey, auto
    var id: String { rawValue }
}

enum GateSolverClick: String, CaseIterable, Identifiable {
    case confirm, answer
    var id: String { rawValue }
}

/// The solver's settings, read from the settings file (Store.settings) each
/// time they are needed: nothing is cached, so a change in Settings or the
/// menu holds from the next press.
struct GateSolverSettings: Equatable {
    enum Key {
        static let mode = "gateSolver.mode"
        static let hotkey = "gateSolver.hotkey"
        static let click = "gateSolver.click"
        static let endpoint = "gateSolver.endpoint"
        static let region = "gateSolver.region"
        static let profile = "gateSolver.profile"
        static let roleArn = "gateSolver.roleArn"
        static let minConfidence = "gateSolver.minConfidence"
        /// The mode the menu's switch turns back on (it remembers the last one that wasn't off).
        static let lastMode = "gateSolver.lastMode"
    }

    static let defaultHotkey = "⇧⌘G"
    static let defaultEndpoint = "aegis-gate-dev"
    static let defaultRegion = "us-east-1"
    static let defaultProfile = "aegis"

    /// What to try when the first profile has nothing left to give: the
    /// setting, then the default, minus whatever was already tried.
    static func spares(profile: String) -> [String] {
        [defaultProfile]
    }
    static let defaultMinConfidence = 0.5

    var mode: GateSolverMode = .off
    var hotkey: KeyCombo? = KeyCombo(defaultHotkey)
    var click: GateSolverClick = .confirm
    var endpoint = defaultEndpoint
    var region = defaultRegion
    /// The AWS profile credentials come from: AWS_PROFILE, else the setting, else "aegis".
    var profile = defaultProfile
    /// A role assumed over those credentials (sts:AssumeRole); nil: none.
    var roleArn: String?
    /// Below this the answer is outlined for the person, never clicked unasked; 0 acts on every answer.
    var minConfidence = defaultMinConfidence

    static func read(_ store: UserDefaults = Store.settings,
                     env: [String: String] = ProcessInfo.processInfo.environment) -> GateSolverSettings {
        func text(_ key: String) -> String? {
            let value = store.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines)
            return value?.isEmpty == false ? value : nil
        }
        var s = GateSolverSettings()
        s.mode = text(Key.mode).flatMap(GateSolverMode.init(rawValue:)) ?? .off
        s.hotkey = KeyCombo(text(Key.hotkey) ?? defaultHotkey) ?? KeyCombo(defaultHotkey)
        s.click = text(Key.click).flatMap(GateSolverClick.init(rawValue:)) ?? .confirm
        s.endpoint = text(Key.endpoint) ?? defaultEndpoint
        s.region = text(Key.region) ?? defaultRegion
        s.profile = defaultProfile(env: env, stored: text(Key.profile))
        s.roleArn = text(Key.roleArn)
        s.minConfidence = minConfidence(store.object(forKey: Key.minConfidence))
        return s
    }

    /// A stored threshold: a number, or a string holding one, clamped to 0–1
    /// (1.7 is 1, -0.2 is 0). Anything else (missing, text, a bool, NaN, ±inf) is 0.5.
    static func minConfidence(_ stored: Any?) -> Double {
        let value: Double?
        switch stored {
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID():
            value = number.doubleValue
        case let text as String:
            value = Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            value = nil
        }
        guard let value, value.isFinite else { return defaultMinConfidence }
        return min(max(value, 0), 1)
    }

    /// AWS_PROFILE when it is set, else the setting, else "aegis".
    static func defaultProfile(env: [String: String], stored: String? = nil) -> String {
        if let named = env["AWS_PROFILE"]?.trimmingCharacters(in: .whitespaces), !named.isEmpty { return named }
        return stored ?? defaultProfile
    }

    /// The menu's master switch: off, or back to the last mode that wasn't.
    static func setOn(_ on: Bool, _ store: UserDefaults = Store.settings) {
        let now = store.string(forKey: Key.mode).flatMap(GateSolverMode.init(rawValue:)) ?? .off
        if on {
            guard now == .off else { return }
            let last = store.string(forKey: Key.lastMode).flatMap(GateSolverMode.init(rawValue:)) ?? .hotkey
            store.set((last == .off ? .hotkey : last).rawValue, forKey: Key.mode)
        } else {
            if now != .off { store.set(now.rawValue, forKey: Key.lastMode) }
            store.set(GateSolverMode.off.rawValue, forKey: Key.mode)
        }
    }

    /// SageMaker's endpoint names and AWS's region names: nothing to escape in a URL.
    var valid: Bool {
        endpoint.range(of: #"^[A-Za-z0-9](-*[A-Za-z0-9]){0,62}$"#, options: .regularExpression) != nil
            && region.range(of: #"^[a-z]{2}(-[a-z]+)+-[0-9]+$"#, options: .regularExpression) != nil
    }

    var url: URL? {
        guard valid else { return nil }
        return URL(string: "https://runtime.sagemaker.\(region).amazonaws.com/endpoints/\(endpoint)/invocations")
    }
}

// MARK: - what went wrong

enum GateSolverError: Error, Equatable {
    /// No credentials for the profile, or none that work.
    case noCredentials(String)
    /// A setting that can't be used (an endpoint or region name).
    case setting(String)
    /// The request never got an answer: DNS, TLS, the connection.
    case transport(String)
    /// No answer inside the budget (8 s).
    case timeout
    /// An answer with an error status.
    case http(status: Int, code: String, message: String)
    /// A 200 that isn't the contract.
    case malformed(String)
    /// The board would make a body over the endpoint's 4 MB cap.
    case tooLarge
    /// An answer with no tile on this board.
    case nothingPicked

    /// The one line the person sees.
    var line: String {
        switch self {
        case .noCredentials(let profile): return "Check solver: no working AWS session for profile \(profile). Sign in to AWS, then try again."
        case .setting(let what): return "Check solver: \(what) in Settings › Agents isn't usable."
        case .transport: return "Check solver: couldn't reach the endpoint."
        case .timeout: return "Check solver: the endpoint didn't answer in time."
        case .http(let status, _, _) where status == 401 || status == 403:
            return "Check solver: AWS refused the session. Sign in again, then try again."
        case .http(let status, _, _) where status == 404: return "Check solver: the endpoint isn't there."
        case .http(let status, _, _) where status == 422: return "Check solver: the model can't answer this check."
        case .http: return "Check solver: the endpoint couldn't answer."
        case .malformed: return "Check solver: the endpoint's answer didn't make sense."
        case .tooLarge: return "Check solver: the board is too big to send."
        case .nothingPicked: return "Check solver: no tile picked on this board."
        }
    }

    /// For the log: a word, never a credential or the page's content.
    var word: String {
        switch self {
        case .noCredentials: return "no-credentials"
        case .setting: return "setting"
        case .transport: return "transport"
        case .timeout: return "timeout"
        case .http(let status, let code, _): return "http-\(status)-\(code)"
        case .malformed: return "malformed"
        case .tooLarge: return "too-large"
        case .nothingPicked: return "nothing-picked"
        }
    }
}

// MARK: - the wire

enum GateWire {
    /// SageMaker Serverless's request cap.
    static let maxBody = 4 * 1024 * 1024
    static let maxInstruction = 200

    enum Job: Equatable {
        /// Pick the tiles of a `grid`×`grid` board that match `instruction`; `frame` is the board, exactly.
        case select(instruction: String, frame: Data, grid: Int)
        /// Read the characters of a text check.
        case read(frame: Data)
    }

    /// The request body: compact JSON, keys sorted.
    static func body(_ task: Job) throws -> Data {
        var json: [String: Any]
        switch task {
        case .select(let instruction, let frame, let grid):
            let folded = fold(instruction)
            guard !folded.isEmpty else { throw GateSolverError.malformed("no instruction") }
            guard (2...5).contains(grid) else { throw GateSolverError.malformed("grid \(grid)") }
            json = ["task": "select", "instruction": folded, "frame": frame.base64EncodedString(), "grid": grid]
        case .read(let frame):
            json = ["task": "read", "frame": frame.base64EncodedString()]
        }
        let data = try JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes])
        guard data.count <= maxBody else { throw GateSolverError.tooLarge }
        return data
    }

    /// Whitespace folded to single spaces, at most 200 characters (the contract's).
    static func fold(_ text: String) -> String {
        String(text.split(whereSeparator: \.isWhitespace).joined(separator: " ").prefix(maxInstruction))
    }

    struct Reply: Equatable {
        struct Cell: Equatable {
            let index: Int
            let score: Double
            let selected: Bool
        }
        var tiles: [Int]?
        var text: String?
        var confidence: Double
        var cells: [Cell]
        var ms: Double
    }

    /// A 200's body, held to the contract: anything else is `malformed`.
    static func decode(_ data: Data) throws -> Reply {
        func bad(_ why: String) -> GateSolverError { .malformed(why) }
        guard let raw = try? JSONSerialization.jsonObject(with: data), let body = raw as? [String: Any] else { throw bad("not a JSON object") }
        guard let answer = body["answer"] as? [String: Any], answer.count == 1 else { throw bad("answer") }
        guard let confidence = number(body["confidence"]), (0...1).contains(confidence) else { throw bad("confidence") }
        guard let ms = number(body["ms"]), ms >= 0 else { throw bad("ms") }
        guard let rawCells = body["cells"] as? [Any] else { throw bad("cells") }
        var reply = Reply(confidence: confidence, cells: [], ms: ms)
        if let text = answer["text"] {
            guard let text = text as? String, !text.isEmpty else { throw bad("answer.text") }
            reply.text = text
        } else if let tiles = answer["tiles"] as? [Any] {
            reply.tiles = try tiles.map { value in
                guard let n = integer(value), n >= 0 else { throw bad("answer.tiles") }
                return n
            }
        } else {
            throw bad("answer")
        }
        reply.cells = try rawCells.map { value in
            guard let cell = value as? [String: Any], let index = integer(cell["index"]), index >= 0,
                  let score = number(cell["score"]), (0...1).contains(score),
                  let selected = cell["selected"] as? NSNumber, CFGetTypeID(selected) == CFBooleanGetTypeID() else { throw bad("cells") }
            return Reply.Cell(index: index, score: score, selected: selected.boolValue)
        }
        return reply
    }

    /// An error body's code and message, when it is one: the container's
    /// `{"error": {…}}`, or SageMaker's own `{"message": …}`.
    static func error(_ data: Data) -> (code: String, message: String)? {
        guard let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        if let error = body["error"] as? [String: Any] {
            return (error["code"] as? String ?? "error", error["message"] as? String ?? "")
        }
        if let message = (body["message"] ?? body["Message"]) as? String {
            return (body["__type"] as? String ?? "error", message)
        }
        return nil
    }

    /// The tiles to click on an n×n board: each picked index on the board
    /// (0 ..< n·n), once, in reading order. Anything else is dropped.
    static func tiles(_ reply: Reply, columns n: Int) -> [Int] {
        guard n > 0, let picked = reply.tiles else { return [] }
        return Array(Set(picked.filter { $0 >= 0 && $0 < n * n })).sorted()
    }

    /// A picture as PNG, for `frame`.
    static func png(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }

    private static func number(_ value: Any?) -> Double? {
        guard let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        return d.isFinite ? d : nil
    }

    private static func integer(_ value: Any?) -> Int? {
        guard let d = number(value), d == d.rounded(), abs(d) < 1e9 else { return nil }
        return Int(d)
    }
}

// MARK: - SigV4

struct AWSCredentials: Equatable {
    var accessKeyId: String
    var secretAccessKey: String
    var sessionToken: String?
    /// When they stop working; nil: long-lived keys.
    var expiration: Date?

    /// Temporary credentials carry a session token, signed as x-amz-security-token.
    var tokenised: Bool { sessionToken?.isEmpty == false }

    /// Good for now: no expiry, or more than five minutes left of it.
    func fresh(at now: Date) -> Bool {
        guard let expiration else { return true }
        return now < expiration.addingTimeInterval(-300)
    }
}

/// Signature Version 4, by hand with CryptoKit: the headers it signs are
/// host, x-amz-date, x-amz-content-sha256 and, for temporary credentials,
/// x-amz-security-token.
enum SigV4 {
    static let algorithm = "AWS4-HMAC-SHA256"

    struct Signed: Equatable {
        /// Lower-cased names → values, to set on the request (host aside: URLSession writes it).
        let headers: [String: String]
        let authorization: String
        let signature: String
        let canonicalRequest: String
    }

    /// Signs a request to `url` with `body`: the headers to add, and the Authorization.
    static func sign(method: String, url: URL, body: Data, credentials: AWSCredentials,
                     service: String, region: String, date: Date) -> Signed {
        var host = url.host ?? ""
        if let port = url.port, !(url.scheme == "https" && port == 443) && !(url.scheme == "http" && port == 80) { host += ":\(port)" }
        var headers = [
            "host": host,
            "x-amz-date": amzDate(date),
            "x-amz-content-sha256": hex(SHA256.hash(data: body)),
        ]
        if credentials.tokenised, let token = credentials.sessionToken { headers["x-amz-security-token"] = token }
        let path = url.path(percentEncoded: true)
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedQueryItems ?? []
        return sign(method: method, path: path, query: query.map { ($0.name, $0.value ?? "") },
                    headers: headers, payloadHash: headers["x-amz-content-sha256"]!,
                    credentials: credentials, service: service, region: region, date: date)
    }

    /// The signature over exactly `headers` (every one of them signed).
    static func sign(method: String, path: String, query: [(String, String)], headers: [String: String], payloadHash: String,
                     credentials: AWSCredentials, service: String, region: String, date: Date) -> Signed {
        let names = headers.keys.map { $0.lowercased() }.sorted()
        let lowered = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
        let canonicalHeaders = names.map { "\($0):\(trim(lowered[$0] ?? ""))\n" }.joined()
        let signedHeaders = names.joined(separator: ";")
        // Held apart: one array of six members is more than the checker will take in one go.
        let verb: String = method.uppercased()
        let uri: String = canonicalURI(path)
        let queryLine: String = canonicalQuery(query)
        let canonical = [verb, uri, queryLine, canonicalHeaders, signedHeaders, payloadHash].joined(separator: "\n")
        let day = dateStamp(date)
        let scope = "\(day)/\(region)/\(service)/aws4_request"
        let toSign = [algorithm, amzDate(date), scope, hex(SHA256.hash(data: Data(canonical.utf8)))].joined(separator: "\n")
        var key = SymmetricKey(data: Data(("AWS4" + credentials.secretAccessKey).utf8))
        for part in [day, region, service, "aws4_request"] { key = SymmetricKey(data: hmac(key, part)) }
        let signature = hex(hmac(key, toSign))
        let authorization = "\(algorithm) Credential=\(credentials.accessKeyId)/\(scope), SignedHeaders=\(signedHeaders), Signature=\(signature)"
        var out = lowered
        out["host"] = nil
        return Signed(headers: out, authorization: authorization, signature: signature, canonicalRequest: canonical)
    }

    /// The request with the signature on it.
    static func apply(_ signed: Signed, to request: inout URLRequest) {
        for (name, value) in signed.headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue(signed.authorization, forHTTPHeaderField: "Authorization")
    }

    /// Each segment of the path as sent, encoded again (every service but S3).
    static func canonicalURI(_ path: String) -> String {
        guard !path.isEmpty else { return "/" }
        return path.split(separator: "/", omittingEmptySubsequences: false).map { encode(String($0)) }.joined(separator: "/")
    }

    static func canonicalQuery(_ items: [(String, String)]) -> String {
        let encoded: [(String, String)] = items.map { (encode($0.0), encode($0.1)) }
        let sorted = encoded.sorted { (a: (String, String), b: (String, String)) -> Bool in
            a.0 == b.0 ? a.1 < b.1 : a.0 < b.0
        }
        return sorted.map { "\($0.0)=\($0.1)" }.joined(separator: "&")
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    static func encode(_ text: String) -> String { text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? text }

    private static func trim(_ value: String) -> String {
        value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    private static func hmac(_ key: SymmetricKey, _ text: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(text.utf8), using: key))
    }

    static func hex<D: Sequence>(_ bytes: D) -> String where D.Element == UInt8 {
        bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func formatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(identifier: "UTC")
        f.dateFormat = format
        return f
    }
    private static let stamp = formatter("yyyyMMdd'T'HHmmss'Z'")
    private static let day = formatter("yyyyMMdd")
    static func amzDate(_ date: Date) -> String { stamp.string(from: date) }
    static func dateStamp(_ date: Date) -> String { day.string(from: date) }
}

// MARK: - the network, behind a protocol

/// One HTTP exchange. A thrown error is a transport failure (no answer at
/// all); any answer, whatever its status, comes back.
protocol GateTransport: Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

struct URLSessionGateTransport: GateTransport {
    /// Its own ephemeral session: no cookies, no cache, nothing of the browser's.
    static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 65
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, response) = try await Self.session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }
}

enum GateRetry {
    /// The whole solve's budget: credentials, the request and its one retry.
    static let budget: TimeInterval = 55

    /// `request` through `transport` before `deadline`, tried again once
    /// when the first try got no answer at all; an answer — a 400 as much as
    /// a 200 — is never asked again, nor a timeout (the budget is spent).
    static func post(_ request: URLRequest, via transport: GateTransport, deadline: Date,
                     now: @escaping @Sendable () -> Date = { Date() }) async throws -> (Data, HTTPURLResponse) {
        var attempt = 0
        while true {
            attempt += 1
            let left = deadline.timeIntervalSince(now())
            guard left > 0.05 else { throw GateSolverError.timeout }
            do {
                return try await within(left) { try await transport.send(request) }
            } catch let error as GateSolverError {
                throw error
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                guard attempt < 2 else { throw GateSolverError.transport((error as NSError).domain + " \((error as NSError).code)") }
                GateSolver.log.info("gate-solver: transport failure, retrying once (\((error as NSError).code, privacy: .public))")
            }
        }
    }

    /// `work`, or `timeout` once `seconds` have passed.
    static func within<T>(_ seconds: TimeInterval, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask { try await work() }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
                throw GateSolverError.timeout
            }
            defer { group.cancelAll() }
            guard let first = try await group.next() else { throw GateSolverError.timeout }
            return first
        }
    }
}

// MARK: - credentials

/// What the credentials are for: a change of any of these is a new set.
struct AWSCredentialSource: Hashable, Sendable {
    var profile: String
    /// Tried in order when the first profile yields nothing: AWS_PROFILE is
    /// often a session name that has gone stale, and the setting beside it
    /// still works.
    var spares: [String] = []
    var roleArn: String?
    var region: String
}

/// The last credentials, kept until five minutes before they expire; then
/// read again. Long-lived keys are kept until AWS refuses them (`forget`).
actor AWSCredentialCache {
    typealias Loader = @Sendable (AWSCredentialSource) async throws -> AWSCredentials
    private let load: Loader
    private let now: @Sendable () -> Date
    private var held: (source: AWSCredentialSource, credentials: AWSCredentials)?

    init(now: @escaping @Sendable () -> Date = { Date() }, load: @escaping Loader) {
        self.now = now
        self.load = load
    }

    func current(_ source: AWSCredentialSource) async throws -> AWSCredentials {
        if let held, held.source == source, held.credentials.fresh(at: now()) { return held.credentials }
        held = nil
        let credentials = try await load(source)
        held = (source, credentials)
        return credentials
    }

    func forget() { held = nil }
}

/// Credentials as the AWS CLI finds them, for one profile: the environment's
/// keys (AWS_ACCESS_KEY_ID, AWS_SECRET_ACCESS_KEY, AWS_SESSION_TOKEN), then
/// ~/.aws/credentials, then ~/.aws/config — its keys, its
/// `credential_process`, or its IAM Identity Center (SSO) session from the
/// CLI's token cache — and then, when a role is named, sts:AssumeRole over them.
struct AWSCredentialLoader: Sendable {
    var env: [String: String] = ProcessInfo.processInfo.environment
    var home: URL = FileManager.default.homeDirectoryForCurrentUser
    var transport: GateTransport = URLSessionGateTransport()
    var now: @Sendable () -> Date = { Date() }

    func load(_ source: AWSCredentialSource) async throws -> AWSCredentials {
        var failure: Error = GateSolverError.noCredentials(source.profile)
        var base: AWSCredentials?
        for profile in ([source.profile] + source.spares).reduce(into: [String]()) { seen, one in
            if !seen.contains(one) { seen.append(one) }
        } {
            do { base = try await baseCredentials(profile); break } catch let error as GateSolverError {
                failure = error
                if case .noCredentials = error { continue }
                throw error
            }
        }
        guard let base else { throw failure }
        guard let role = source.roleArn else { return base }
        return try await assume(role, over: base, region: source.region, profile: source.profile)
    }

    func baseCredentials(_ profile: String) async throws -> AWSCredentials {
        let missing = GateSolverError.noCredentials(profile)
        if let id = env["AWS_ACCESS_KEY_ID"], let secret = env["AWS_SECRET_ACCESS_KEY"], !id.isEmpty, !secret.isEmpty {
            return AWSCredentials(accessKeyId: id, secretAccessKey: secret, sessionToken: env["AWS_SESSION_TOKEN"].flatMap { $0.isEmpty ? nil : $0 })
        }
        let credentialsFile = env["AWS_SHARED_CREDENTIALS_FILE"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".aws/credentials")
        let configFile = env["AWS_CONFIG_FILE"].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(".aws/config")
        let shared = Self.ini((try? String(contentsOf: credentialsFile, encoding: .utf8)) ?? "")
        if let section = shared[profile], let keys = Self.keys(section) { return keys }
        let config = Self.ini((try? String(contentsOf: configFile, encoding: .utf8)) ?? "")
        guard let section = config[profile == "default" ? "default" : "profile \(profile)"] ?? config["profile \(profile)"] else { throw missing }
        if let keys = Self.keys(section) { return keys }
        if let command = section["credential_process"], !command.isEmpty {
            return try Self.process(try await run(command), profile: profile)
        }
        if let account = section["sso_account_id"], let role = section["sso_role_name"] {
            let sessionName = section["sso_session"]
            let session = sessionName.flatMap { config["sso-session \($0)"] } ?? [:]
            guard let ssoRegion = session["sso_region"] ?? section["sso_region"] else { throw missing }
            guard let cacheKey = sessionName ?? section["sso_start_url"] else { throw missing }
            return try await sso(cacheKey: cacheKey, region: ssoRegion, account: account, role: role, profile: profile)
        }
        throw missing
    }

    // INI, as the AWS files write it: [section], key = value, # and ; comments.
    static func ini(_ text: String) -> [String: [String: String]] {
        var out: [String: [String: String]] = [:]
        var section: String?
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.isEmpty || line.hasPrefix("#") || line.hasPrefix(";") { continue }
            if line.hasPrefix("["), line.hasSuffix("]") {
                section = String(line.dropFirst().dropLast()).split(whereSeparator: \.isWhitespace).joined(separator: " ")
                if let section, out[section] == nil { out[section] = [:] }
                continue
            }
            // A nested block (an indented line under `s3 =`) is not ours.
            guard let section, raw.first?.isWhitespace != true, let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            out[section]?[key] = value
        }
        return out
    }

    static func keys(_ section: [String: String]) -> AWSCredentials? {
        guard let id = section["aws_access_key_id"], let secret = section["aws_secret_access_key"], !id.isEmpty, !secret.isEmpty else { return nil }
        let token = section["aws_session_token"] ?? section["aws_security_token"]
        return AWSCredentials(accessKeyId: id, secretAccessKey: secret, sessionToken: token?.isEmpty == false ? token : nil)
    }

    /// A credential_process's answer: {"Version": 1, "AccessKeyId", "SecretAccessKey", "SessionToken"?, "Expiration"?}.
    static func process(_ data: Data, profile: String) throws -> AWSCredentials {
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = json["AccessKeyId"] as? String, let secret = json["SecretAccessKey"] as? String,
              !id.isEmpty, !secret.isEmpty else { throw GateSolverError.noCredentials(profile) }
        return AWSCredentials(accessKeyId: id, secretAccessKey: secret,
                              sessionToken: (json["SessionToken"] as? String).flatMap { $0.isEmpty ? nil : $0 },
                              expiration: (json["Expiration"] as? String).flatMap(isoDate))
    }

    static func isoDate(_ text: String) -> Date? {
        let plain = ISO8601DateFormatter()
        let fractional = ISO8601DateFormatter()
        fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let cleaned = text.replacingOccurrences(of: "UTC", with: "Z").replacingOccurrences(of: " ", with: "")
        return plain.date(from: cleaned) ?? fractional.date(from: cleaned)
    }

    /// A shell command, as the CLI runs credential_process; its output only. 6 s at most.
    private func run(_ command: String) async throws -> Data {
        var environment = env
        environment["PATH"] = (env["PATH"].map { $0 + ":" } ?? "") + "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"
        let finalEnvironment = environment
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let t0 = Date()
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/bin/sh")
                task.arguments = ["-c", command]
                task.environment = finalEnvironment
                let out = Pipe()
                task.standardOutput = out
                task.standardError = FileHandle.nullDevice
                task.standardInput = FileHandle.nullDevice
                do { try task.run() } catch {
                    continuation.resume(throwing: GateSolverError.noCredentials("credential_process"))
                    return
                }
                let killer = DispatchWorkItem { if task.isRunning { task.terminate() } }
                DispatchQueue.global().asyncAfter(deadline: .now() + 6, execute: killer)
                let data = out.fileHandleForReading.readDataToEndOfFile()
                task.waitUntilExit()
                killer.cancel()
                GateSolver.log.info("credential_process exit \(task.terminationStatus, privacy: .public) in \(Int(Date().timeIntervalSince(t0) * 1000), privacy: .public) ms")
                if task.terminationStatus == 0 { continuation.resume(returning: data) } else {
                    continuation.resume(throwing: GateSolverError.noCredentials("credential_process"))
                }
            }
        }
    }

    /// IAM Identity Center: the CLI's cached token (`aws sso login`) traded for the role's credentials.
    private func sso(cacheKey: String, region: String, account: String, role: String, profile: String) async throws -> AWSCredentials {
        let missing = GateSolverError.noCredentials(profile)
        let name = SigV4.hex(Insecure.SHA1.hash(data: Data(cacheKey.utf8))) + ".json"
        let file = home.appendingPathComponent(".aws/sso/cache").appendingPathComponent(name)
        guard let data = try? Data(contentsOf: file),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let token = json["accessToken"] as? String,
              let expires = (json["expiresAt"] as? String).flatMap(Self.isoDate), expires > now() else { throw missing }
        guard region.range(of: #"^[a-z0-9-]+$"#, options: .regularExpression) != nil,
              var components = URLComponents(string: "https://portal.sso.\(region).amazonaws.com/federation/credentials") else { throw missing }
        components.queryItems = [URLQueryItem(name: "account_id", value: account), URLQueryItem(name: "role_name", value: role)]
        guard let url = components.url else { throw missing }
        var request = URLRequest(url: url)
        request.setValue(token, forHTTPHeaderField: "x-amz-sso_bearer_token")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (body, response) = try await transport.send(request)
        guard response.statusCode == 200,
              let answer = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let creds = answer["roleCredentials"] as? [String: Any],
              let id = creds["accessKeyId"] as? String, let secret = creds["secretAccessKey"] as? String else { throw missing }
        let expiry = (creds["expiration"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
        return AWSCredentials(accessKeyId: id, secretAccessKey: secret, sessionToken: creds["sessionToken"] as? String, expiration: expiry)
    }

    /// sts:AssumeRole, signed with the base credentials.
    private func assume(_ role: String, over base: AWSCredentials, region: String, profile: String) async throws -> AWSCredentials {
        let missing = GateSolverError.noCredentials(profile)
        guard region.range(of: #"^[a-z0-9-]+$"#, options: .regularExpression) != nil,
              let url = URL(string: "https://sts.\(region).amazonaws.com/") else { throw missing }
        let form = [("Action", "AssumeRole"), ("Version", "2011-06-15"), ("RoleArn", role),
                    ("RoleSessionName", "copper-gate-solver"), ("DurationSeconds", "3600")]
            .map { "\(SigV4.encode($0.0))=\(SigV4.encode($0.1))" }.joined(separator: "&")
        let body = Data(form.utf8)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/x-www-form-urlencoded; charset=utf-8", forHTTPHeaderField: "Content-Type")
        SigV4.apply(SigV4.sign(method: "POST", url: url, body: body, credentials: base, service: "sts", region: region, date: now()), to: &request)
        let (answer, response) = try await transport.send(request)
        let xml = String(decoding: answer, as: UTF8.self)
        guard response.statusCode == 200, let id = Self.tag("AccessKeyId", xml), let secret = Self.tag("SecretAccessKey", xml) else { throw missing }
        return AWSCredentials(accessKeyId: id, secretAccessKey: secret, sessionToken: Self.tag("SessionToken", xml),
                              expiration: Self.tag("Expiration", xml).flatMap(Self.isoDate))
    }

    static func tag(_ name: String, _ xml: String) -> String? {
        guard let open = xml.range(of: "<\(name)>"), let close = xml.range(of: "</\(name)>", range: open.upperBound..<xml.endIndex) else { return nil }
        let value = String(xml[open.upperBound..<close.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }
}

// MARK: - the client

/// One solve against the endpoint: credentials, the signed POST, its one
/// retry, the answer held to the contract — all inside the 8 s budget.
struct GateSolverClient: Sendable {
    var transport: GateTransport
    var credentials: AWSCredentialCache
    var now: @Sendable () -> Date = { Date() }

    static func live() -> GateSolverClient {
        let transport = URLSessionGateTransport()
        let loader = AWSCredentialLoader(transport: transport)
        return GateSolverClient(transport: transport, credentials: AWSCredentialCache { try await loader.load($0) })
    }

    func solve(_ job: GateWire.Job, settings: GateSolverSettings) async throws -> GateWire.Reply {
        let deadline = now().addingTimeInterval(GateRetry.budget)
        guard let url = settings.url else {
            throw GateSolverError.setting(settings.valid ? "the endpoint" : "the endpoint or region name")
        }
        let body = try GateWire.body(job)
        let source = AWSCredentialSource(profile: settings.profile, spares: GateSolverSettings.spares(profile: settings.profile),
                                         roleArn: settings.roleArn, region: settings.region)
        let keys: AWSCredentials
        do {
            keys = try await GateRetry.within(max(0, deadline.timeIntervalSince(now()))) { try await credentials.current(source) }
        } catch let error as GateSolverError where error == .timeout {
            throw error
        } catch {
            throw GateSolverError.noCredentials(settings.profile)
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        SigV4.apply(SigV4.sign(method: "POST", url: url, body: body, credentials: keys, service: "sagemaker",
                               region: settings.region, date: now()), to: &request)
        let (data, response) = try await GateRetry.post(request, via: transport, deadline: deadline, now: now)
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode == 401 || response.statusCode == 403 { await credentials.forget() }
            let said = GateWire.error(data)
            throw GateSolverError.http(status: response.statusCode, code: said?.code ?? "error", message: said?.message ?? "")
        }
        return try GateWire.decode(data)
    }
}

// MARK: - the board, and the page it is on

/// A tile check the solver may answer: all three parts, or it isn't one.
struct GateBoard: Equatable {
    /// The lattice's box, viewport CSS pixels of the page.
    var rect: CGRect
    /// Its side in tiles, as the detector's signature counted it.
    var columns: Int
    /// The line above it ("Select all images with buses").
    var instruction: String
    /// The board alone, as PNG.
    var frame: Data

    /// Tile `index`'s box: the board cut evenly, in reading order (as the endpoint cuts it).
    func cell(_ index: Int) -> CGRect {
        let n = CGFloat(columns)
        let w = rect.width / n, h = rect.height / n
        return CGRect(x: rect.minX + CGFloat(index % columns) * w, y: rect.minY + CGFloat(index / columns) * h, width: w, height: h)
    }

    func center(_ index: Int) -> CGPoint { let c = cell(index); return CGPoint(x: c.midX, y: c.midY) }

    /// The same check still: the same lattice where it was (the picture may have changed).
    func same(_ other: GateBoard?) -> Bool {
        guard let other else { return false }
        return other.columns == columns && abs(other.rect.minX - rect.minX) <= 2 && abs(other.rect.minY - rect.minY) <= 2
            && abs(other.rect.width - rect.width) <= 2 && abs(other.rect.height - rect.height) <= 2
    }
}

/// What the solver needs of a tab; the live one is `TabGatePage`, tests bring their own.
@MainActor
protocol GateSolverPage: AnyObject {
    /// Stable for the tab.
    var id: String { get }
    /// The board on the page now, when there is one with all its parts.
    func board() async -> GateBoard?
    func highlight(_ cells: [CGRect]) async
    func unhighlight() async
    /// One click at a viewport point (CSS pixels).
    func click(_ point: CGPoint) async throws
    /// Tick a closed checkbox so the check asks something, when there is one.
    /// True when a box was ticked; every page without them says false.
    func open() async -> Bool
}

extension GateSolverPage {
    func open() async -> Bool { false }
}

// MARK: - the solver

@MainActor
final class GateSolver: ObservableObject {
    static let shared = GateSolver()
    nonisolated static let log = Logger(subsystem: "com.collinrijock.copper", category: "gate-solver")

    enum Trigger: String { case hotkey, load }

    enum Outcome: Equatable {
        case off, busy, noBoard, changed
        case highlighted([Int])
        case clicked([Int])
        case failed(GateSolverError)
    }

    /// The one line at the foot of the window.
    struct Status: Equatable, Identifiable {
        let id = UUID()
        let tab: String
        let text: String
    }

    @Published private(set) var status: Status?

    var client: GateSolverClient
    var settings: () -> GateSolverSettings
    /// How long after a load auto waits for the page to stop changing.
    var settle: TimeInterval = 0.6

    /// Tabs with a solve under way: at most one each.
    private var busy: Set<String> = []
    /// Tiles outlined and waiting for the second press, by tab.
    private var pending: [String: (board: GateBoard, tiles: [Int])] = [:]
    /// Auto's wait after a load, by tab.
    private var waits: [String: Task<Void, Never>] = [:]
    private var clearing: Task<Void, Never>?

    init(client: GateSolverClient = .live(), settings: @escaping () -> GateSolverSettings = { GateSolverSettings.read() }) {
        self.client = client
        self.settings = settings
    }

    /// Tiles waiting for a second press on this tab.
    func waiting(_ id: String) -> [Int]? { pending[id]?.tiles }

    // MARK: triggers

    /// The binding was pressed on `tab`.
    func press(_ tab: Tab) {
        let page = TabGatePage(tab)
        Task { _ = await run(page, trigger: .hotkey) }
    }

    /// `tab` finished loading a page.
    func loaded(_ tab: Tab) {
        let id = tab.id.uuidString
        pending[id] = nil
        guard settings().mode == .auto, AgentTabs.onScreen(tab) else { return }
        loaded(TabGatePage(tab))
    }

    /// A load on `page`: one solve once the page has been still for `settle`.
    func loaded(_ page: GateSolverPage) {
        let id = page.id
        pending[id] = nil
        guard settings().mode == .auto else { return }
        waits[id]?.cancel()
        let pause = settle
        waits[id] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.waits[id] = nil
            _ = await self.run(page, trigger: .load)
        }
    }

    // MARK: one solve

    func run(_ page: GateSolverPage, trigger: Trigger) async -> Outcome {
        let s = settings()
        guard s.mode != .off, trigger == .hotkey || s.mode == .auto else { return .off }
        let id = page.id
        guard !busy.contains(id) else { return .busy }
        busy.insert(id)
        defer { busy.remove(id) }
        let began = Date()

        // The second press: the outlined tiles, clicked — if the board is still the one they were picked on.
        if trigger == .hotkey, let held = pending.removeValue(forKey: id) {
            await page.unhighlight()
            guard held.board.same(await page.board()) else {
                say("Check solver: the check changed. Press \(keys(s)) again to answer the new one.", on: id)
                note(trigger, "changed", since: began)
                return .changed
            }
            await click(held.tiles, on: held.board, page: page)
            dismiss()
            note(trigger, "clicked", since: began, tiles: held.tiles.count)
            return .clicked(held.tiles)
        }

        var board = await page.board()
        if board == nil, trigger == .load, await page.open() {
            // The box asked nothing on its own: the challenge draws a beat
            // after it is ticked, and its frame has to be heard from before
            // anything can be measured inside it. Look again a few times,
            // bounded, rather than give up on a page that clearly has a check.
            // A slow page can take several seconds to paint the grid once the
            // box is ticked, and a model that answers in tens of seconds does
            // not change that; wait for the board rather than race it.
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 800_000_000)
                if let found = await page.board() { board = found; break }
            }
        }
        guard let board else {
            if trigger == .hotkey { say("Check solver: no tile check it can answer on this page.", on: id) }
            note(trigger, "no-board", since: began)
            return .noBoard
        }
        let reply: GateWire.Reply
        do {
            reply = try await client.solve(.select(instruction: board.instruction, frame: board.frame, grid: board.columns), settings: s)
        } catch {
            let failure = error as? GateSolverError ?? .transport("unknown")
            GateSolver.log.info("failed: \(String(describing: failure), privacy: .public)")
            say(failure.line, on: id)
            note(trigger, "failed", since: began, reason: failure.word)
            return .failed(failure)
        }
        let tiles = GateWire.tiles(reply, columns: board.columns)
        guard !tiles.isEmpty else {
            say(GateSolverError.nothingPicked.line, on: id)
            note(trigger, "failed", since: began, reason: "nothing-picked")
            return .failed(.nothingPicked)
        }
        if s.click == .answer, reply.confidence >= s.minConfidence {
            await click(tiles, on: board, page: page)
            note(trigger, "clicked", since: began, tiles: tiles.count, confidence: reply.confidence)
            return .clicked(tiles)
        }
        await page.highlight(tiles.map(board.cell))
        pending[id] = (board, tiles)
        let sure = reply.confidence < s.minConfidence ? " (not sure)" : ""
        say("Check solver picked \(tiles.count) tile\(tiles.count == 1 ? "" : "s")\(sure). Press \(keys(s)) to click them.", on: id)
        note(trigger, "highlighted", since: began, tiles: tiles.count, confidence: reply.confidence)
        return .highlighted(tiles)
    }

    private func click(_ tiles: [Int], on board: GateBoard, page: GateSolverPage) async {
        for index in tiles {
            do { try await page.click(board.center(index)) } catch {
                Self.log.info("gate-solver: a tile click failed; stopping")
                return
            }
        }
    }

    private func keys(_ s: GateSolverSettings) -> String { s.hotkey?.text ?? GateSolverSettings.defaultHotkey }

    // MARK: the line

    func say(_ text: String, on tab: String) {
        status = Status(tab: tab, text: text)
        clearing?.cancel()
        clearing = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled else { return }
            self?.status = nil
        }
    }

    func dismiss() {
        clearing?.cancel()
        status = nil
    }

    private func note(_ trigger: Trigger, _ outcome: String, since: Date, reason: String? = nil, tiles: Int? = nil, confidence: Double? = nil) {
        let ms = Int(Date().timeIntervalSince(since) * 1000)
        let extra = [reason.map { "reason=\($0)" }, tiles.map { "tiles=\($0)" }, confidence.map { String(format: "confidence=%.2f", $0) }]
            .compactMap { $0 }.joined(separator: " ")
        Self.log.info("gate-solver: \(trigger.rawValue, privacy: .public) \(outcome, privacy: .public) \(ms) ms \(extra, privacy: .public)")
    }
}

// MARK: - where the board is

/// Where a board is on the tab, decided from the detector's findings and
/// the scans it is made of; no browser, so it is tested without one.
///
/// A tile check on the page itself comes first. Otherwise the vendor's
/// challenge frame (hCaptcha, reCAPTCHA): the detector reports it from the
/// outside and never measures its inside, so it is measured here, in that
/// frame, and moved into page coordinates by the iframe's own box. The
/// instruction line always comes from the same document as the grid.
enum GateBoardSpot {
    struct Spot: Equatable {
        /// The grid's box in the page's viewport: what is pictured, outlined and clicked.
        let grid: CGRect
        let size: Int
        /// The instruction line, in the page's viewport.
        let line: CGRect
        /// The frame the board is drawn in (nil: the page), and where its document starts on the page.
        let frame: Int?
        let offset: CGPoint
        /// The grid and the line as their own document measures them, for reading the words there.
        var localGrid: CGRect { grid.offsetBy(dx: -offset.x, dy: -offset.y) }
        var localLine: CGRect { line.offsetBy(dx: -offset.x, dy: -offset.y) }
    }

    typealias D = Tools.GateDetect

    @MainActor
    static func locate(_ found: [D.Finding], page: () async -> D.Scan?, inside: (Int) async -> D.Scan?) async -> Spot? {
        // A tile check on the page itself, measured again to be sure it is the one found.
        if let check = found.first(where: { $0.shape == .tiles && $0.within == nil }), let rect = check.rect {
            if let scan = await page(), let spot = spot(scan, provider: check.provider, frame: nil, offset: .zero),
               spot.grid == rect { return spot }
            return nil
        }
        // The vendor's challenge, drawn in its own frame on the page (one in
        // a frame of a frame has a box in coordinates this can't place).
        guard let check = found.first(where: { $0.shape == .challenge && $0.within == nil && $0.frame != nil && $0.rect != nil }),
              let number = check.frame, let box = check.rect else {
            GateSolver.log.info("board: findings \(found.count, privacy: .public), none is a challenge on the page")
            return nil
        }
        guard let scan = await inside(number) else {
            GateSolver.log.info("board: frame \(number, privacy: .public) gave no answer")
            return nil
        }
        GateSolver.log.info("board: frame \(number, privacy: .public) tiles \(scan.tiles.count, privacy: .public) boards \(scan.boards.count, privacy: .public) lines \(scan.lines.count, privacy: .public) controls \(scan.controls.count, privacy: .public)")
        return spot(scan, provider: check.provider, frame: number, offset: box.origin)
    }

    /// The grid in `scan` and its nearest instruction line above, moved by `offset`.
    static func spot(_ scan: D.Scan, provider: String, frame: Int?, offset: CGPoint) -> Spot? {
        if let grid = D.grid(tiles: scan.tiles, lines: scan.lines, controls: scan.controls),
           let line = scan.lines.filter({ D.line(above: grid.rect, [$0]) }).max(by: { $0.maxY < $1.maxY }) {
            return Spot(grid: grid.rect.offsetBy(dx: offset.x, dy: offset.y), size: grid.size,
                        line: line.offsetBy(dx: offset.x, dy: offset.y), frame: frame, offset: offset)
        }
        // No tile elements: both vendors paint the board into one canvas, so a
        // big painted board with a line above it and a control under it is one.
        for board in scan.boards {
            // The prompt is drawn over the top of the canvas rather than above
            // it, the way a person reads it: a band of the board's own top is
            // the header, and the tiles are what is left under it. A control
            // still has to start below the board.
            guard scan.controls.contains(where: { $0.minY >= board.maxY }) else { continue }
            let band = scan.lines.filter { $0.minY >= board.minY - 60 && $0.maxY <= board.minY + 140 }
            guard let line = band.max(by: { $0.maxY < $1.maxY }) else { continue }
            let top = min(line.maxY + 4, board.maxY - 120)
            let tiles = CGRect(x: board.minX, y: top, width: board.width, height: board.maxY - top)
            let columns = Tools.GateProviders.columns(for: provider)
            let rows = max(2, Int((tiles.height / (tiles.width / Double(columns))).rounded()))
            GateSolver.log.info("board: painted \(Int(board.width), privacy: .public)x\(Int(board.height), privacy: .public), header \(Int(top - board.minY), privacy: .public) px, \(max(columns, rows), privacy: .public) across")
            return Spot(grid: tiles.offsetBy(dx: offset.x, dy: offset.y), size: max(columns, rows),
                        line: line.offsetBy(dx: offset.x, dy: offset.y), frame: frame, offset: offset)
        }
        return nil
    }
}

// MARK: - the live page

/// A tab, as the solver sees it: browser_gate's detector for the board,
/// a snapshot of it for the frame, browser_mouse_click_xy's click for the tiles.
@MainActor
final class TabGatePage: GateSolverPage {
    private weak var tab: Tab?
    let id: String

    init(_ tab: Tab) {
        self.tab = tab
        id = tab.id.uuidString
    }

    func board() async -> GateBoard? {
        guard let tab, let web = tab.built else { return nil }
        typealias D = Tools.GateDetect
        // The detector, as browser_gate runs it.
        guard let found = try? await D.detect(web) else { return nil }
        var frames: [Int: WKFrameInfo] = [:]
        let spot = await GateBoardSpot.locate(found, page: { D.Scan.parse(try? await D.run(web, in: nil)) }, inside: { number in
            // The vendor's own frame, by the number the detector gave it; not heard from: nothing.
            guard let info = await Tools.Frames.live(web, where: { $0.number == number }).first?.info else { return nil }
            frames[number] = info
            return D.Scan.parse(try? await D.run(web, in: info))
        })
        guard let spot else { return nil }
        let info = spot.frame.flatMap { frames[$0] }
        guard spot.frame == nil || info != nil else { return nil }
        // The words are read where the line is, in that document's own coordinates.
        guard let instruction = await instruction(web, line: spot.localLine, grid: spot.localGrid, in: info), !instruction.isEmpty,
              let frame = await picture(web, spot.grid) else { return nil }
        return GateBoard(rect: spot.grid, columns: spot.size, instruction: instruction, frame: frame)
    }

    func highlight(_ cells: [CGRect]) async {
        guard let web = tab?.built else { return }
        let rects = cells.map { ["x": $0.minX, "y": $0.minY, "w": $0.width, "h": $0.height] }
        _ = try? await Tools.Page.call(web, Self.outline, ["rects": rects], timeout: 1, late: "outline", counted: false)
    }

    func unhighlight() async {
        guard let web = tab?.built else { return }
        _ = try? await Tools.Page.call(web, Self.outline, ["rects": [[String: Double]]()], timeout: 1, late: "outline", counted: false)
    }

    func click(_ point: CGPoint) async throws {
        guard let tab else { throw GateSolverError.transport("tab gone") }
        _ = try await Tools.clickPoint(tab, x: point.x, y: point.y, label: "tile", settling: 1)
    }

    /// Tick the box when the only thing there is one: its left edge is the
    /// tick, the middle is the wording, and the wording is inert on reCAPTCHA.
    func open() async -> Bool {
        guard let tab, let web = tab.built, let found = try? await Tools.GateDetect.detect(web),
              let box = found.first(where: { $0.shape == .checkbox })?.rect else {
            GateSolver.log.info("open: no checkbox to tick")
            return false
        }
        GateSolver.log.info("open: ticking the box at \(Int(box.minX), privacy: .public),\(Int(box.midY), privacy: .public)")
        let point = CGPoint(x: box.minX + 28, y: box.midY)
        guard (try? await Tools.clickPoint(tab, x: point.x, y: point.y, label: "box", settling: 1)) != nil else { return false }
        return true
    }

    /// The words of the instruction line: the element the scan measured
    /// there, widened to the block that holds the whole sentence above the grid.
    private func instruction(_ web: WKWebView, line: CGRect, grid: CGRect, in frame: WKFrameInfo?) async -> String? {
        let args: [String: Any] = ["line": ["x": line.minX, "y": line.minY, "w": line.width, "h": line.height], "top": grid.minY]
        let said: Any?? = try? await Tools.Page.call(web, Self.words, args, timeout: 1, late: "instruction", in: frame)
        guard let text = said.flatMap({ $0 }) as? String else { return nil }
        return GateWire.fold(text)
    }

    /// The board as PNG: at most 1024 px a side, 512 if that would pass the body cap.
    private func picture(_ web: WKWebView, _ rect: CGRect) async -> Data? {
        for side in [1024.0, 512.0] {
            let config = WKSnapshotConfiguration()
            let zoom = web.pageZoom
            config.rect = CGRect(x: rect.minX * zoom, y: rect.minY * zoom, width: rect.width * zoom, height: rect.height * zoom)
            let scale = web.window?.backingScaleFactor ?? 2
            if config.rect.width * scale > side { config.snapshotWidth = NSNumber(value: Double(side / scale)) }
            guard let image = try? await web.takeSnapshot(configuration: config),
                  let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
                  let png = GateWire.png(cg) else { return nil }
            if (png.count + 2) / 3 * 4 + 512 <= GateWire.maxBody { return png }
        }
        return nil
    }

    static let words = #"""
    var all = document.querySelectorAll('*'), el = null;
    for (var i = 0; i < all.length && i < 15000; i++) {
      var r = all[i].getBoundingClientRect();
      if (Math.abs(Math.round(r.left) - line.x) <= 1 && Math.abs(Math.round(r.top) - line.y) <= 1
          && Math.abs(Math.round(r.width) - line.w) <= 1 && Math.abs(Math.round(r.height) - line.h) <= 1) { el = all[i]; break; }
    }
    if (!el) return '';
    for (var up = el.parentElement, n = 0; up && n < 4; up = up.parentElement, n++) {
      var b = up.getBoundingClientRect(), t = String(up.innerText || '');
      if (b.bottom > top + 2 || b.height > 160 || t.length > 200) break;
      el = up;
    }
    return String(el.innerText || el.textContent || '').replace(/\s+/g, ' ').trim().slice(0, 200);
    """#

    /// The chosen tiles outlined, over the page and touching nothing; no rects: gone.
    static let outline = #"""
    var old = document.getElementById('__copperGateSolver'); if (old) old.remove();
    if (!rects.length) return true;
    var host = document.createElement('div');
    host.id = '__copperGateSolver';
    host.style.cssText = 'position:absolute;left:0;top:0;width:0;height:0;pointer-events:none;z-index:2147483647';
    rects.forEach(function (r) {
      var d = document.createElement('div');
      d.style.cssText = 'position:absolute;box-sizing:border-box;pointer-events:none;border-radius:6px;'
        + 'box-shadow:inset 0 0 0 3px rgba(47,124,246,0.95);background:rgba(47,124,246,0.16);'
        + 'left:' + (r.x + window.scrollX) + 'px;top:' + (r.y + window.scrollY) + 'px;width:' + r.w + 'px;height:' + r.h + 'px';
      host.appendChild(d);
    });
    document.documentElement.appendChild(host);
    return true;
    """#
}
