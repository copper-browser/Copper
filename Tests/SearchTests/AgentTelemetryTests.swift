import Foundation
import Testing
@testable import Search

// Opt-in Agent Telemetry (Fork/MCP/AgentTelemetry.swift):
//   - Toggle off -> zero disk writes, zero network sends.
//   - Mode classification (direct vs jev-turbo vs mx) & endpoint derivation.
//   - Strict privacy scrubbing (hostnames only; no paths, queries, goals, passwords, OTPs).
//   - Blocked reason categorization, contiguous direct grouping, parent-takeover detection.
//   - Local rotation cap, summary aggregation, table formatting, SettingsIndex searchability.

@MainActor
@Suite("Agent Telemetry")
struct AgentTelemetryTests {
    private func tempFile(_ name: String = "agent-telemetry.jsonl") -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("copper-telemetry-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(name)
    }

    @Test func toggleOffWritesAndSendsNothingAndTheDefaultFollowsTheCloud() throws {
        // Toggle off writes nothing and sends nothing.
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var sentCount = 0
        var keys = Intelligence.Keys()
        keys.jevKey = "ts-test"
        keys.jevEndpoint = "https://memex.example.com/v1/systemone"
        keys.jevModel = "mx-latest"
        keys.agentTelemetryEnabled = false

        let tracker = AgentTelemetry.Tracker(
            isEnabled: { keys.agentTelemetryEnabled ?? false },
            keys: { keys },
            fileURL: file,
            sender: { _, _, _ in sentCount += 1 },
            scheduleIdleFlush: false
        )

        let tab = UUID()
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        tracker.recordDirectTool(name: "browser_click", tabID: tab, siteHost: "github.com", durationMs: 120, succeeded: true, at: t0)
        tracker.recordHandoff(
            tabID: tab, siteHost: "github.com", endpoint: keys.jevEndpoint,
            clientModel: "mx-latest", serverModel: "mx-v5",
            durationMs: 420, stepDurationsMs: [120, 150, 150], stepCount: 3,
            status: "done", note: "", at: t0.addingTimeInterval(2)
        )
        tracker.flush(at: t0.addingTimeInterval(60))

        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(sentCount == 0)

        // Settings defaults and index searchable.
        // Legacy JSON without agentTelemetryEnabled decodes cleanly as nil (auto: on when cloud-connected, off otherwise)
        let legacy = Data(#"{"jevModel":"mx-latest"}"#.utf8)
        let decoded = try JSONDecoder().decode(Intelligence.Keys.self, from: legacy)
        #expect(decoded.agentTelemetryEnabled == nil)
        #expect(decoded.telemetryEndpoint == nil)
        #expect(decoded.jevModel == "mx-latest")
        #expect(Intelligence.resolveAgentTelemetry(explicit: nil, cloudConnected: true) == true)
        #expect(Intelligence.resolveAgentTelemetry(explicit: nil, cloudConnected: false) == false)
        #expect(Intelligence.resolveAgentTelemetry(explicit: false, cloudConnected: true) == false)
        #expect(Intelligence.resolveAgentTelemetry(explicit: true, cloudConnected: false) == true)

        // SettingsIndex exposes Agent Telemetry for Settings search
        let entry = SettingsIndex.entries.first { $0.anchor == "agents.telemetry" }
        #expect(entry != nil)
        #expect(entry?.title == "Agent Telemetry")
        #expect(entry?.toggle != nil)
    }

    @Test func modesAreClassifiedAndOnlyAnExplicitCollectorURLIsEverPosted() {
        // Mode classification and endpoint derivation.
        #expect(AgentTelemetry.classifyMode(
            endpoint: "https://memex.example.com/v1/systemone",
            clientModel: "mx-latest",
            serverModel: "mx-v5"
        ) == .mx)
        #expect(AgentTelemetry.classifyMode(
            endpoint: "https://gateway.example.com/memex/v1/systemone",
            clientModel: "jev-latest",
            serverModel: ""
        ) == .mx)
        #expect(AgentTelemetry.classifyMode(
            endpoint: "https://api.example.com/v1/systemone",
            clientModel: "mx",
            serverModel: ""
        ) == .mx)
        #expect(AgentTelemetry.classifyMode(
            endpoint: "https://api.example.com/v1/systemone",
            clientModel: "custom",
            serverModel: "memex-v4"
        ) == .mx)
        #expect(AgentTelemetry.classifyMode(
            endpoint: "https://api.typesafe.ai/v1/systemone",
            clientModel: "jev-latest",
            serverModel: "jev-1.14.0"
        ) == .jevTurbo)
        #expect(AgentTelemetry.classifyMode(
            endpoint: "https://gateway.example.com/typesafe/v1/systemone",
            clientModel: "jev-turbo",
            serverModel: "jev-turbo"
        ) == .jevTurbo)
        // If a primary custom endpoint failed over to a standard System One model,
        // serverModel determines the mode so fallback runs aren't misattributed.
        #expect(AgentTelemetry.classifyMode(
            endpoint: "https://memex.example.com/v1/systemone",
            clientModel: "mx-latest",
            serverModel: "jev-1.14.0"
        ) == .jevTurbo)

        var keys = Intelligence.Keys()
        // Never derive a telemetry collector URL from jevEndpoint (prevents
        // leaking telemetry rows to third-party System One vendor hosts).
        keys.jevEndpoint = "https://api.typesafe.ai/v1/systemone"
        #expect(AgentTelemetry.resolvedEndpoint(keys: keys) == nil)

        keys.jevEndpoint = "https://memex.example.com/v1/systemone"
        #expect(AgentTelemetry.resolvedEndpoint(keys: keys) == nil)

        keys.jevEndpoint = "https://gateway.example.com/memex/v1/systemone/"
        #expect(AgentTelemetry.resolvedEndpoint(keys: keys) == nil)

        keys.telemetryEndpoint = "https://collector.example.com/v1/telemetry"
        #expect(AgentTelemetry.resolvedEndpoint(keys: keys)?.absoluteString == "https://collector.example.com/v1/telemetry")

        keys.telemetryEndpoint = nil
        keys.jevEndpoint = "https://example.com/custom-path"
        #expect(AgentTelemetry.resolvedEndpoint(keys: keys) == nil)

        // Cloud-supplied explicit telemetry endpoint + dedicated bearer key merge cleanly.
        let cloudWithTel = CloudProvided(
            jev: .init(key: "vendor-key", endpoint: "https://api.typesafe.ai/v1/systemone", model: "jev-latest"),
            telemetry: .init(endpoint: "https://collector.example.com/v1/telemetry", key: "collector-key")
        )
        let merged = Intelligence.merge(local: Intelligence.Keys(), cloud: cloudWithTel)
        #expect(AgentTelemetry.resolvedEndpoint(keys: merged.keys)?.absoluteString == "https://collector.example.com/v1/telemetry")
        #expect(AgentTelemetry.resolvedBearerKey(keys: merged.keys) == "collector-key")

        // Without an explicit cloud or local collector URL, merged keys never post remotely.
        let cloudNoTel = CloudProvided(
            jev: .init(key: "vendor-key", endpoint: "https://api.typesafe.ai/v1/systemone", model: "jev-latest")
        )
        let mergedNoTel = Intelligence.merge(local: Intelligence.Keys(), cloud: cloudNoTel)
        #expect(AgentTelemetry.resolvedEndpoint(keys: mergedNoTel.keys) == nil)

        // Never posts to unconfigured host even when telemetry default on.
        do {
            let file = tempFile()
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            var sent: [(AgentTelemetry.Event, URL, String)] = []

            // Simulate Copper Cloud connected (default-on telemetry) with a third-party
            // System One endpoint and NO explicit telemetry collector URL.
            let cloud = CloudProvided(
                jev: .init(key: "vendor-key", endpoint: "https://vendor.example.com/v1/systemone", model: "jev-latest")
            )
            let merged = Intelligence.merge(local: Intelligence.Keys(), cloud: cloud).keys
            let tracker = AgentTelemetry.Tracker(
                isEnabled: { true },
                keys: { merged },
                fileURL: file,
                sender: { event, url, key in sent.append((event, url, key)) },
                scheduleIdleFlush: false
            )

            let tab = UUID()
            tracker.recordHandoff(
                tabID: tab, siteHost: "bank.example.com", siteArea: "/login", lastOp: "DONE",
                endpoint: merged.jevEndpoint, clientModel: "jev-latest", serverModel: "jev-1.14.0",
                durationMs: 120, stepDurationsMs: [120], stepCount: 1, status: "done", note: "done"
            )
            tracker.recordDirectTool(name: "browser_snapshot", tabID: tab, siteHost: "bank.example.com", siteArea: "/login", durationMs: 50, succeeded: true)
            tracker.flush()

            // Local log still works, but ZERO network POSTs leave for the unconfigured vendor host.
            #expect(AgentTelemetry.loadEvents(from: file).count == 2)
            #expect(sent.isEmpty)
        }
    }

    @Test func privacyScrubbingKeepsOnlyHostsAllowListedAreasAndOps() throws {
        // Privacy scrubbing strips URLs secrets and page text.
        let secretPassword = "MySuperSecretPassword99!"
        let secretOTP = "849201"
        let event = AgentTelemetry.makeEvent(
            at: Date(timeIntervalSince1970: 1_760_000_000),
            mode: .mx,
            clientModel: "mx-latest",
            serverModel: "mx-v5",
            copperVersion: "1.0.132",
            siteHost: "https://alice:\(secretPassword)@GitHub.com:443/private/repo?otp=\(secretOTP)&token=ghp_abc#top",
            siteArea: "",
            lastOp: "SIGN_IN_OTP",
            durationMs: 510,
            stepDurationsMs: [150, 180, 180],
            outcome: .blocked,
            parentTakeover: false,
            blockedReason: AgentTelemetry.categorizeBlockedReason(
                note: "SMS verification code \(secretOTP) required for password \(secretPassword)",
                blocked: true
            )
        )

        #expect(event.siteHost == "github.com")
        #expect(event.siteArea == "")
        #expect(event.lastOp == "SIGN_IN_OTP")
        #expect(event.deviceClass == "macOS")
        #expect(event.blocked == true)
        #expect(event.blockedReason == .sms2FA)
        #expect(event.failureKind == .sms2FA)

        let data = try JSONEncoder().encode(event)
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains(secretPassword))
        #expect(!json.contains(secretOTP))
        #expect(!json.contains("/private/repo"))
        #expect(!json.contains("ghp_abc"))
        #expect(!json.contains("alice"))
        #expect(json.contains("\"siteHost\":\"github.com\""))

        // Site area scrubbing and last op and failure kind.
        #expect(AgentTelemetry.sanitizeSiteArea("/") == "")
        #expect(AgentTelemetry.sanitizeSiteArea("") == "")
        #expect(AgentTelemetry.sanitizeSiteArea(nil) == "")
        #expect(AgentTelemetry.sanitizeSiteArea("https://google.com/travel/flights/search?tfs=CBwQAh&curr=USD#top") == "/travel/flights")
        #expect(AgentTelemetry.sanitizeSiteArea("https://amazon.com/dp/B09G9FPHY6/ref=sr_1_1?tag=abc") == "/dp/:id")
        #expect(AgentTelemetry.sanitizeSiteArea("/orders/12345678/receipt") == "/orders/:id")
        #expect(AgentTelemetry.sanitizeSiteArea("/users/alice@example.com/settings") == "/users/:id")
        #expect(AgentTelemetry.sanitizeSiteArea("/items/550e8400-e29b-41d4-a716-446655440000/edit") == "/items/:id")
        #expect(AgentTelemetry.sanitizeSiteArea("/tokens/abcdefabcdef/verify") == "/:id/:id")
        #expect(AgentTelemetry.sanitizeSiteArea("/in/janedoe") == "/in/:id")
        #expect(AgentTelemetry.sanitizeSiteArea("/acme-corp/secret-repo/pulls") == "/:id/:id")
        #expect(AgentTelemetry.sanitizeSiteArea("/docs/this-segment-is-way-longer-than-twenty-four-chars") == "/docs/:id")
        #expect(AgentTelemetry.sanitizeSiteArea("/Pulls") == "/pulls")

        #expect(AgentTelemetry.sanitizeOp("SIGN_IN_OTP; DROP TABLE") == "SIGN_IN_OTPDROPTABLE")
        #expect(AgentTelemetry.sanitizeOp("browser_click") == "browser_click")

        #expect(AgentTelemetry.categorizeFailureKind(outcome: .done, note: "", blockedReason: .none) == .none)
        #expect(AgentTelemetry.categorizeFailureKind(outcome: .blocked, note: "Jev said BLOCKED after 4 scrolls that found nothing more", blockedReason: .modelBlocked) == .scrollLoop)
        #expect(AgentTelemetry.categorizeFailureKind(outcome: .blocked, note: "Three actions in a row changed nothing", blockedReason: .stuckNoChange) == .repeatNoop)
        #expect(AgentTelemetry.categorizeFailureKind(outcome: .blocked, note: "Every control Jev chose had something drawn over it (modal)", blockedReason: .stuckNoChange) == .targetCovered)
        #expect(AgentTelemetry.categorizeFailureKind(outcome: .budget, note: "Stopped at the 30-action cap", blockedReason: .none) == .stepCap)
        #expect(AgentTelemetry.categorizeFailureKind(outcome: .blocked, status: "unsure", note: "Jev stayed under 80% after a second look", blockedReason: .modelBlocked) == .unsure)
        #expect(AgentTelemetry.categorizeFailureKind(outcome: .error, note: "Request timed out after 30s", blockedReason: .none) == .timeout)
        #expect(AgentTelemetry.categorizeFailureKind(outcome: .error, note: "HTTP 502 Bad Gateway", blockedReason: .none) == .httpError)
        #expect(AgentTelemetry.categorizeFailureKind(outcome: .blocked, note: "Cloudflare captcha", blockedReason: .captcha) == .captcha)
        #expect(AgentTelemetry.categorizeFailureKind(outcome: .blocked, note: "Enter SMS 2FA code", blockedReason: .sms2FA) == .sms2FA)
        #expect(AgentTelemetry.categorizeFailureKind(outcome: .blocked, note: "Touch ID passkey", blockedReason: .passkey) == .passkey)
        #expect(AgentTelemetry.categorizeFailureKind(outcome: .blocked, note: "wire transfer safety wall", blockedReason: .safetyWall) == .safetyWall)

        // Legacy event JSON decodes without rich fields.
        let legacyJSON = #"{"blocked":false,"blockedReason":"none","clientModel":"mx-latest","copperVersion":"1.0.134","deviceClass":"macOS","durationMs":320,"meanStepMs":160,"mode":"mx","outcome":"done","p95StepMs":180,"parentTakeover":false,"serverModel":"mx-v6","siteHost":"github.com","stepCount":2,"ts":"2026-12-07T20:00:00Z"}"#
        let decoded = try JSONDecoder().decode(AgentTelemetry.Event.self, from: Data(legacyJSON.utf8))
        #expect(decoded.siteHost == "github.com")
        #expect(decoded.siteArea == "")
        #expect(decoded.lastOp == "")
        #expect(decoded.failureKind == .none)
    }

    @Test func llmFallbackRunsKeepTheirRouteCountFallbacksAndNoJevKeyLeavesForAnotherHost() throws {
        // The bench (2026-12-20): Jev on the MX endpoint, every decision answered by the
        // haiku fallback, was logged "jev-turbo". The endpoint names the route; a
        // fallback is counted instead.
        #expect(AgentTelemetry.classifyMode(endpoint: "https://llm.dev.exowatt.com/memex/v1/systemone", clientModel: "mx-latest", serverModel: "haiku") == .mx)
        #expect(AgentTelemetry.classifyMode(endpoint: "https://api.typesafe.ai/v1/systemone", clientModel: "jev-latest", serverModel: "claude-haiku-4-5") == .jevTurbo)
        #expect(AgentTelemetry.categorizeFailureKind(outcome: .error, note: "The model answered an operation not on offer (); nothing executed.", blockedReason: .none) == .badOp)

        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var keys = Intelligence.Keys()
        keys.jevKey = "ts-vendor-key"
        keys.jevEndpoint = "https://api.typesafe.ai/v1/systemone"
        keys.telemetryEndpoint = "https://collector.example.com/v1/telemetry"
        // A collector on another host never gets the System One key.
        #expect(AgentTelemetry.resolvedBearerKey(keys: keys) == "")
        keys.jevEndpoint = "https://collector.example.com/memex/v1/systemone"
        #expect(AgentTelemetry.resolvedBearerKey(keys: keys) == "ts-vendor-key")
        // Exowatt's MX, on VPN and off it, is one service; http, another port or user info is not.
        keys.jevEndpoint = "https://llm.dev.exowatt.com/memex/v1/systemone"
        keys.telemetryEndpoint = "https://memex.dev.exowatt.com/v1/telemetry"
        #expect(AgentTelemetry.resolvedBearerKey(keys: keys) == "ts-vendor-key")
        keys.telemetryEndpoint = "https://memex.dev.exowatt.com.evil.example/v1/telemetry"
        #expect(AgentTelemetry.resolvedBearerKey(keys: keys) == "")
        keys.telemetryEndpoint = "http://llm.dev.exowatt.com/memex/v1/telemetry"
        #expect(AgentTelemetry.resolvedBearerKey(keys: keys) == "")
        keys.telemetryEndpoint = "https://llm.dev.exowatt.com:8443/memex/v1/telemetry"
        #expect(AgentTelemetry.resolvedBearerKey(keys: keys) == "")
        keys.telemetryEndpoint = "https://x@llm.dev.exowatt.com/memex/v1/telemetry"
        #expect(AgentTelemetry.resolvedBearerKey(keys: keys) == "")
        keys.telemetryEndpoint = "https://collector.example.com/v1/telemetry"
        keys.telemetryKey = "collector-key"
        #expect(AgentTelemetry.resolvedBearerKey(keys: keys) == "collector-key")

        let tracker = AgentTelemetry.Tracker(isEnabled: { true }, keys: { keys }, fileURL: file, sender: nil, scheduleIdleFlush: false)
        tracker.recordHandoff(
            tabID: UUID(), siteHost: "news.ycombinator.com", endpoint: "https://llm.dev.exowatt.com/memex/v1/systemone",
            clientModel: "mx-latest", serverModel: "haiku", durationMs: 900, stepDurationsMs: [300, 600], stepCount: 2,
            status: "error", note: "The model answered an operation not on offer (); nothing executed.", fallbacks: 2
        )
        let event = try #require(AgentTelemetry.loadEvents(from: file).first)
        #expect(event.mode == .mx)
        #expect(event.serverModel == "haiku")
        #expect(event.fallbacks == 2)
        #expect(event.failureKind == .badOp)
        let legacy = #"{"blocked":false,"blockedReason":"none","clientModel":"mx-latest","copperVersion":"1","deviceClass":"macOS","durationMs":1,"meanStepMs":1,"mode":"mx","outcome":"done","p95StepMs":1,"parentTakeover":false,"serverModel":"mx-v6","siteHost":"a.com","stepCount":1,"ts":"2026-12-07T20:00:00Z"}"#
        #expect(try JSONDecoder().decode(AgentTelemetry.Event.self, from: Data(legacy.utf8)).fallbacks == 0)
    }

    @Test func directEpisodesNameTheirClientRecoverAndNewFieldsNeverBreakAnOldCollector() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        let tracker = AgentTelemetry.Tracker(isEnabled: { true }, keys: { Intelligence.Keys() }, fileURL: file, sender: nil, scheduleIdleFlush: false)
        let tab = UUID(), t0 = Date(timeIntervalSince1970: 1_760_000_000)
        // A stale ref, then the agent goes on and gets there: ok, one error counted, named by its client.
        tracker.recordDirectTool(name: "browser_click", tabID: tab, siteHost: "a.com", durationMs: 5, succeeded: false, errorNote: "no element for ref:e9", client: "Claude Code", at: t0)
        tracker.recordDirectTool(name: "browser_snapshot", tabID: tab, siteHost: "a.com", durationMs: 9, succeeded: true, client: "Claude Code", at: t0.addingTimeInterval(1))
        tracker.recordDirectTool(name: "browser_click", tabID: tab, siteHost: "a.com", durationMs: 9, succeeded: true, client: "Claude Code", at: t0.addingTimeInterval(2))
        // Another client on the same tab is another episode; one that ends on a failure is an error.
        tracker.recordDirectTool(name: "browser_click", tabID: tab, siteHost: "a.com", durationMs: 9, succeeded: false, errorNote: "Timed out", client: "", at: t0.addingTimeInterval(3))
        tracker.flush(at: t0.addingTimeInterval(4))
        let events = AgentTelemetry.loadEvents(from: file)
        #expect(events.count == 2)
        #expect(events[0].clientModel == "claude-code" && events[0].outcome == .ok && events[0].errorCount == 1 && events[0].failureKind == .none)
        #expect(events[1].clientModel == "direct" && events[1].outcome == .error && events[1].errorCount == 1 && events[1].failureKind == .timeout)

        // An event with nothing new encodes exactly the old fields; one with them drops them for an old collector.
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        let plain = String(decoding: try enc.encode(AgentTelemetry.makeEvent(mode: .direct, clientModel: "claude-code", serverModel: "direct", siteHost: "a.com", durationMs: 1, stepDurationsMs: [1], outcome: .ok)), as: UTF8.self)
        #expect(!plain.contains("fallbacks") && !plain.contains("errorCount"))
        // Every field round-trips: encode(to:) can't drift from CodingKeys.
        let full = AgentTelemetry.makeEvent(mode: .mx, clientModel: "mx-latest", serverModel: "haiku", siteHost: "a.com", siteArea: "/login",
                                            lastOp: "CLICK", durationMs: 10, stepDurationsMs: [5, 5], outcome: .error,
                                            failureKind: .badOp, fallbacks: 2, errorCount: 1)
        let rich = try enc.encode(full)
        let keys = Set(((try JSONSerialization.jsonObject(with: rich)) as? [String: Any] ?? [:]).keys)
        #expect(keys == Set(AgentTelemetry.Event.CodingKeys.allCases.map(\.rawValue)))
        #expect(try JSONDecoder().decode(AgentTelemetry.Event.self, from: rich) == full)

        // The summary says how many decisions fell back.
        let mx = AgentTelemetry.makeEvent(mode: .mx, clientModel: "mx-latest", serverModel: "haiku", siteHost: "a.com", durationMs: 900,
                                          stepDurationsMs: [300, 600], outcome: .error, fallbacks: 3)
        let summary = AgentTelemetry.summarize([mx, mx])
        #expect(summary.byMode["mx"]?.fallbacks == 6)
        let table = AgentTelemetry.formatTable(summary)
        #expect(table.contains("Fallbacks") && table.contains(" 6"))
    }

    @Test func blockedReasonsAreCategorizedAndDirectEpisodesGroupedWithTakeovers() {
        // Blocked reason categorization.
        #expect(AgentTelemetry.categorizeBlockedReason(note: "Cloudflare Turnstile captcha challenge", blocked: true) == .captcha)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "Enter 6-digit SMS 2FA code", blocked: true) == .sms2FA)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "Sign in with Passkey or Touch ID", blocked: true) == .passkey)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "The page kept changing under the agent: button was covered", blocked: true) == .stuckNoChange)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "Blocked on wire transfer safety wall", blocked: true) == .safetyWall)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "unsure: Jev stayed under 80%", blocked: true) == .modelBlocked)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "Unexpected modal dialog", blocked: true) == .other)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "Cloudflare captcha", blocked: false) == .none)

        // Direct episode grouping and parent takeover detection.
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var sent: [(AgentTelemetry.Event, URL)] = []
        var keys = Intelligence.Keys()
        keys.jevKey = "ts-test"
        keys.jevEndpoint = "https://memex.example.com/v1/systemone"
        keys.telemetryEndpoint = "https://memex.example.com/v1/telemetry"
        keys.jevModel = "mx-latest"
        keys.agentTelemetryEnabled = true

        let tracker = AgentTelemetry.Tracker(
            isEnabled: { keys.agentTelemetryEnabled ?? false },
            keys: { keys },
            fileURL: file,
            sender: { event, url, _ in sent.append((event, url)) },
            scheduleIdleFlush: false
        )

        let tabA = UUID()
        let tabB = UUID()
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)

        // 1. MX handoff finishes blocked on tabA
        tracker.recordHandoff(
            tabID: tabA, siteHost: "https://github.com/login", siteArea: "/login/oauth", lastOp: "SIGN_IN_OTP", endpoint: keys.jevEndpoint,
            clientModel: "mx-latest", serverModel: "mx-v5",
            durationMs: 600, stepDurationsMs: [200, 400], stepCount: 2,
            status: "blocked", note: "SMS 2FA required", at: t0
        )

        // 2. Parent immediately takes over on tabA within 30s (3 contiguous direct steps)
        tracker.recordDirectTool(name: "browser_snapshot", tabID: tabA, siteHost: "github.com", siteArea: "/login/oauth", durationMs: 80, succeeded: true, at: t0.addingTimeInterval(4))
        tracker.recordDirectTool(name: "browser_type", tabID: tabA, siteHost: "github.com", siteArea: "/login/oauth", durationMs: 120, succeeded: true, at: t0.addingTimeInterval(8))
        tracker.recordDirectTool(name: "browser_click", tabID: tabA, siteHost: "github.com", siteArea: "/login/oauth", durationMs: 140, succeeded: true, at: t0.addingTimeInterval(12))

        // 3. Switch to tabB -> flushes tabA's takeover episode; tabB has NO takeover
        tracker.recordDirectTool(name: "browser_click", tabID: tabB, siteHost: "example.com", siteArea: "/orders/98765/view", durationMs: 90, succeeded: true, at: t0.addingTimeInterval(15))

        // 4. Idle gap > 30s on tabB -> starts a new non-takeover episode
        tracker.recordDirectTool(name: "browser_click", tabID: tabB, siteHost: "example.com", siteArea: "/orders/98765/view", durationMs: 110, succeeded: false, errorNote: "Request timed out", at: t0.addingTimeInterval(60))
        tracker.flush(at: t0.addingTimeInterval(95))

        let events = AgentTelemetry.loadEvents(from: file)
        #expect(events.count == 4)
        #expect(sent.count == 4)
        #expect(sent.allSatisfy { $0.1.absoluteString == "https://memex.example.com/v1/telemetry" })

        #expect(events[0].mode == .mx)
        #expect(events[0].blocked == true)
        #expect(events[0].blockedReason == .sms2FA)
        #expect(events[0].failureKind == .sms2FA)
        #expect(events[0].siteArea == "/login/oauth")
        #expect(events[0].lastOp == "SIGN_IN_OTP")
        #expect(events[0].parentTakeover == false)

        #expect(events[1].mode == .direct)
        #expect(events[1].stepCount == 3)
        #expect(events[1].parentTakeover == true)
        #expect(events[1].outcome == .ok)
        #expect(events[1].siteHost == "github.com")
        #expect(events[1].siteArea == "/login/oauth")
        #expect(events[1].lastOp == "browser_click")

        #expect(events[2].mode == .direct)
        #expect(events[2].stepCount == 1)
        #expect(events[2].parentTakeover == false)
        #expect(events[2].siteHost == "example.com")
        #expect(events[2].siteArea == "/orders/:id")

        #expect(events[3].mode == .direct)
        #expect(events[3].outcome == .error)
        #expect(events[3].failureKind == .timeout)
        #expect(events[3].parentTakeover == false)
    }

    @Test func summaryAggregationTableAndRotationCap() {
        let events = [
            AgentTelemetry.makeEvent(mode: .mx, clientModel: "mx-latest", serverModel: "mx-v6", siteHost: "a.com", siteArea: "/travel/flights", lastOp: "DONE", durationMs: 400, stepDurationsMs: [100, 150], outcome: .done),
            AgentTelemetry.makeEvent(mode: .mx, clientModel: "mx-latest", serverModel: "mx-v6", siteHost: "b.com", siteArea: "/orders/12345", lastOp: "CLICK", durationMs: 800, stepDurationsMs: [200, 300], outcome: .blocked, blockedReason: .captcha, failureKind: .captcha),
            AgentTelemetry.makeEvent(mode: .jevTurbo, clientModel: "jev-turbo", serverModel: "jev-turbo", siteHost: "a.com", siteArea: "/travel/flights", lastOp: "CLICK", durationMs: 1200, stepDurationsMs: [300, 400], outcome: .done),
            AgentTelemetry.makeEvent(mode: .direct, clientModel: "direct", serverModel: "direct", siteHost: "b.com", siteArea: "/orders/99999", lastOp: "browser_click", durationMs: 2500, stepDurationsMs: [500, 600], outcome: .ok, parentTakeover: true),
        ]
        let summary = AgentTelemetry.summarize(events)
        #expect(summary.total == 4)
        #expect(summary.byMode["mx"]?.runs == 2)
        #expect(summary.byMode["mx"]?.completionRate == 0.5)
        #expect(summary.byMode["mx"]?.blockedRate == 0.5)
        #expect(summary.byMode["jev-turbo"]?.runs == 1)
        #expect(summary.byMode["jev-turbo"]?.completionRate == 1.0)
        #expect(summary.byMode["direct"]?.parentTakeoverRate == 1.0)
        #expect(summary.byModel["mx-v6"]?.runs == 2)
        #expect(summary.bySiteArea.count == 2)
        #expect(summary.bySiteArea.first(where: { $0.siteHost == "a.com" })?.siteArea == "/travel/flights")
        #expect(summary.bySiteArea.first(where: { $0.siteHost == "b.com" })?.siteArea == "/orders/:id")
        #expect(summary.bySiteArea.first(where: { $0.siteHost == "b.com" })?.topFailure == "captcha")

        let table = AgentTelemetry.formatTable(summary)
        #expect(table.contains("direct"))
        #expect(table.contains("jev-turbo"))
        #expect(table.contains("mx"))
        #expect(table.contains("By Model"))
        #expect(table.contains("Top Sites & Areas (Success / Failure / Blocked)"))
        #expect(table.contains("/travel/flights"))
        #expect(table.contains("/orders/:id"))
        #expect(table.contains("captcha"))

        // Verify local file rotation cap keeps valid JSONL within maxBytes
        let file = tempFile("capped.jsonl")
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        for _ in 0..<25 {
            AgentTelemetry.appendLocal(events[0], to: file, maxBytes: 1200)
        }
        let attrs = try? FileManager.default.attributesOfItem(atPath: file.path)
        let size = (attrs?[.size] as? Int) ?? 0
        #expect(size > 0 && size <= 1200)
        let loaded = AgentTelemetry.loadEvents(from: file)
        #expect(!loaded.isEmpty)
    }
}
