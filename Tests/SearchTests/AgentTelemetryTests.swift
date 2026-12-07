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

    @Test func toggleOffWritesNothingAndSendsNothing() {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var sentCount = 0
        var keys = Intelligence.Keys()
        keys.jevKey = "ts-test"
        keys.jevEndpoint = "https://memex.dev.exowatt.com/v1/systemone"
        keys.jevModel = "mx-latest"
        keys.agentTelemetryEnabled = false

        let tracker = AgentTelemetry.Tracker(
            isEnabled: { keys.agentTelemetryEnabled },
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
    }

    @Test func modeClassificationAndEndpointDerivation() {
        #expect(AgentTelemetry.classifyMode(
            endpoint: "https://memex.dev.exowatt.com/v1/systemone",
            clientModel: "mx-latest",
            serverModel: "mx-v5"
        ) == .mx)
        #expect(AgentTelemetry.classifyMode(
            endpoint: "https://llm.dev.exowatt.com/memex/v1/systemone",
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
            endpoint: "https://llm.dev.exowatt.com/typesafe/v1/systemone",
            clientModel: "jev-turbo",
            serverModel: "jev-turbo"
        ) == .jevTurbo)

        var keys = Intelligence.Keys()
        keys.jevEndpoint = "https://memex.dev.exowatt.com/v1/systemone"
        #expect(AgentTelemetry.resolvedEndpoint(keys: keys)?.absoluteString == "https://memex.dev.exowatt.com/v1/telemetry")

        keys.jevEndpoint = "https://llm.dev.exowatt.com/memex/v1/systemone/"
        #expect(AgentTelemetry.resolvedEndpoint(keys: keys)?.absoluteString == "https://llm.dev.exowatt.com/memex/v1/telemetry")

        keys.telemetryEndpoint = "https://collector.example.com/v1/telemetry"
        #expect(AgentTelemetry.resolvedEndpoint(keys: keys)?.absoluteString == "https://collector.example.com/v1/telemetry")

        keys.telemetryEndpoint = nil
        keys.jevEndpoint = "https://example.com/custom-path"
        #expect(AgentTelemetry.resolvedEndpoint(keys: keys) == nil)
    }

    @Test func privacyScrubbingStripsURLsSecretsAndPageText() throws {
        let secretPassword = "MySuperSecretPassword99!"
        let secretOTP = "849201"
        let event = AgentTelemetry.makeEvent(
            at: Date(timeIntervalSince1970: 1_760_000_000),
            mode: .mx,
            clientModel: "mx-latest",
            serverModel: "mx-v5",
            copperVersion: "1.0.132",
            siteHost: "https://alice:\(secretPassword)@GitHub.com:443/private/repo?otp=\(secretOTP)&token=ghp_abc#top",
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
        #expect(event.deviceClass == "macOS")
        #expect(event.blocked == true)
        #expect(event.blockedReason == .sms2FA)

        let data = try JSONEncoder().encode(event)
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains(secretPassword))
        #expect(!json.contains(secretOTP))
        #expect(!json.contains("/private/repo"))
        #expect(!json.contains("ghp_abc"))
        #expect(!json.contains("alice"))
        #expect(json.contains("\"siteHost\":\"github.com\""))
    }

    @Test func blockedReasonCategorization() {
        #expect(AgentTelemetry.categorizeBlockedReason(note: "Cloudflare Turnstile captcha challenge", blocked: true) == .captcha)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "Enter 6-digit SMS 2FA code", blocked: true) == .sms2FA)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "Sign in with Passkey or Touch ID", blocked: true) == .passkey)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "The page kept changing under the agent: button was covered", blocked: true) == .stuckNoChange)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "Blocked on wire transfer safety wall", blocked: true) == .safetyWall)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "unsure: Jev stayed under 80%", blocked: true) == .modelBlocked)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "Unexpected modal dialog", blocked: true) == .other)
        #expect(AgentTelemetry.categorizeBlockedReason(note: "Cloudflare captcha", blocked: false) == .none)
    }

    @Test func directEpisodeGroupingAndParentTakeoverDetection() {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
        var sent: [(AgentTelemetry.Event, URL)] = []
        var keys = Intelligence.Keys()
        keys.jevKey = "ts-test"
        keys.jevEndpoint = "https://memex.dev.exowatt.com/v1/systemone"
        keys.jevModel = "mx-latest"
        keys.agentTelemetryEnabled = true

        let tracker = AgentTelemetry.Tracker(
            isEnabled: { keys.agentTelemetryEnabled },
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
            tabID: tabA, siteHost: "https://github.com/login", endpoint: keys.jevEndpoint,
            clientModel: "mx-latest", serverModel: "mx-v5",
            durationMs: 600, stepDurationsMs: [200, 400], stepCount: 2,
            status: "blocked", note: "SMS 2FA required", at: t0
        )

        // 2. Parent immediately takes over on tabA within 30s (3 contiguous direct steps)
        tracker.recordDirectTool(name: "browser_snapshot", tabID: tabA, siteHost: "github.com", durationMs: 80, succeeded: true, at: t0.addingTimeInterval(4))
        tracker.recordDirectTool(name: "browser_type", tabID: tabA, siteHost: "github.com", durationMs: 120, succeeded: true, at: t0.addingTimeInterval(8))
        tracker.recordDirectTool(name: "browser_click", tabID: tabA, siteHost: "github.com", durationMs: 140, succeeded: true, at: t0.addingTimeInterval(12))

        // 3. Switch to tabB -> flushes tabA's takeover episode; tabB has NO takeover
        tracker.recordDirectTool(name: "browser_click", tabID: tabB, siteHost: "example.com", durationMs: 90, succeeded: true, at: t0.addingTimeInterval(15))

        // 4. Idle gap > 30s on tabB -> starts a new non-takeover episode
        tracker.recordDirectTool(name: "browser_click", tabID: tabB, siteHost: "example.com", durationMs: 110, succeeded: false, at: t0.addingTimeInterval(60))
        tracker.flush(at: t0.addingTimeInterval(95))

        let events = AgentTelemetry.loadEvents(from: file)
        #expect(events.count == 4)
        #expect(sent.count == 4)
        #expect(sent.allSatisfy { $0.1.absoluteString == "https://memex.dev.exowatt.com/v1/telemetry" })

        #expect(events[0].mode == .mx)
        #expect(events[0].blocked == true)
        #expect(events[0].blockedReason == .sms2FA)
        #expect(events[0].parentTakeover == false)

        #expect(events[1].mode == .direct)
        #expect(events[1].stepCount == 3)
        #expect(events[1].parentTakeover == true)
        #expect(events[1].outcome == .ok)
        #expect(events[1].siteHost == "github.com")

        #expect(events[2].mode == .direct)
        #expect(events[2].stepCount == 1)
        #expect(events[2].parentTakeover == false)
        #expect(events[2].siteHost == "example.com")

        #expect(events[3].mode == .direct)
        #expect(events[3].outcome == .error)
        #expect(events[3].parentTakeover == false)
    }

    @Test func summaryAggregationTableAndRotationCap() {
        let events = [
            AgentTelemetry.makeEvent(mode: .mx, clientModel: "mx-latest", serverModel: "mx-v5", siteHost: "a.com", durationMs: 400, stepDurationsMs: [100, 150], outcome: .done),
            AgentTelemetry.makeEvent(mode: .mx, clientModel: "mx-latest", serverModel: "mx-v5", siteHost: "b.com", durationMs: 800, stepDurationsMs: [200, 300], outcome: .blocked, blockedReason: .captcha),
            AgentTelemetry.makeEvent(mode: .jevTurbo, clientModel: "jev-turbo", serverModel: "jev-turbo", siteHost: "a.com", durationMs: 1200, stepDurationsMs: [300, 400], outcome: .done),
            AgentTelemetry.makeEvent(mode: .direct, clientModel: "direct", serverModel: "direct", siteHost: "b.com", durationMs: 2500, stepDurationsMs: [500, 600], outcome: .ok, parentTakeover: true),
        ]
        let summary = AgentTelemetry.summarize(events)
        #expect(summary.total == 4)
        #expect(summary.byMode["mx"]?.runs == 2)
        #expect(summary.byMode["mx"]?.completionRate == 0.5)
        #expect(summary.byMode["mx"]?.blockedRate == 0.5)
        #expect(summary.byMode["jev-turbo"]?.runs == 1)
        #expect(summary.byMode["jev-turbo"]?.completionRate == 1.0)
        #expect(summary.byMode["direct"]?.parentTakeoverRate == 1.0)
        #expect(summary.byModel["mx-v5"]?.runs == 2)

        let table = AgentTelemetry.formatTable(summary)
        #expect(table.contains("direct"))
        #expect(table.contains("jev-turbo"))
        #expect(table.contains("mx"))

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

    @Test func settingsDefaultsAndIndexSearchable() throws {
        // Legacy JSON without agentTelemetryEnabled decodes cleanly as false
        let legacy = Data(#"{"jevModel":"mx-latest"}"#.utf8)
        let decoded = try JSONDecoder().decode(Intelligence.Keys.self, from: legacy)
        #expect(decoded.agentTelemetryEnabled == false)
        #expect(decoded.telemetryEndpoint == nil)
        #expect(decoded.jevModel == "mx-latest")

        // SettingsIndex exposes Agent Telemetry for Settings search
        let entry = SettingsIndex.entries.first { $0.anchor == "agents.telemetry" }
        #expect(entry != nil)
        #expect(entry?.title == "Agent Telemetry")
        #expect(entry?.toggle != nil)
    }
}
