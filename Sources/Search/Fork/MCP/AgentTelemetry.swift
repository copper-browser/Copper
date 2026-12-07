import AppKit
import Foundation

// Fork (agent-telemetry): opt-in performance telemetry comparing three ways
// agents drive Copper — direct browser_* tools, Jev Turbo, and MX (Memex).
//
// Privacy invariants (strict):
//   - Disabled by default (Intelligence.Keys.agentTelemetryEnabled == false).
//     When off: zero disk writes, zero network calls, zero timers.
//   - Records ONLY timing, step counts, outcome, coarse blocked reason enum,
//     model identifiers, Copper version, device class ("macOS"), and bare
//     domain hostname (siteHost). NEVER URLs, paths, query strings, page text,
//     goals, form values, passwords, or OTP codes.
//   - Local JSONL is capped at 5 MB (0600). Remote POST is fire-and-forget
//     with a 3 s timeout and silently ignores offline/HTTP failures.

enum AgentTelemetry {
    static let maxFileBytes = 5 * 1024 * 1024
    static let idleGapSeconds: TimeInterval = 30
    static let takeoverWindowSeconds: TimeInterval = 30
    static let maxEpisodeSteps = 50
    static let postTimeoutSeconds: TimeInterval = 3

    enum Mode: String, Codable, CaseIterable, Sendable {
        case direct = "direct"
        case jevTurbo = "jev-turbo"
        case mx = "mx"
    }

    enum Outcome: String, Codable, CaseIterable, Sendable {
        case done
        case blocked
        case error
        case budget
        case ok
    }

    enum BlockedReason: String, Codable, CaseIterable, Sendable {
        case captcha
        case sms2FA = "sms_2fa"
        case passkey
        case stuckNoChange = "stuck_no_change"
        case safetyWall = "safety_wall"
        case modelBlocked = "model_blocked"
        case other
        case none
    }

    struct Event: Codable, Equatable, Sendable {
        let ts: String
        let mode: Mode
        let clientModel: String
        let serverModel: String
        let copperVersion: String
        let deviceClass: String
        let siteHost: String
        let durationMs: Double
        let stepCount: Int
        let meanStepMs: Double
        let p95StepMs: Double
        let outcome: Outcome
        let parentTakeover: Bool
        let blocked: Bool
        let blockedReason: BlockedReason
    }

    struct Bucket: Codable, Equatable, Sendable {
        let runs: Int
        let medianDurationMs: Double
        let p95DurationMs: Double
        let medianStepMs: Double
        let p95StepMs: Double
        let meanSteps: Double
        let completionRate: Double
        let blockedRate: Double
        let parentTakeoverRate: Double
    }

    struct Summary: Codable, Equatable, Sendable {
        let total: Int
        let byMode: [String: Bucket]
        let byModel: [String: Bucket]
    }

    /// Tools that count as direct parent-agent browser driving.
    static let directTools: Set<String> = [
        "browser_click", "browser_mouse_click_xy", "browser_type", "browser_fill_form",
        "browser_select_option", "browser_press_key", "browser_hover", "browser_drag",
        "browser_scroll", "browser_navigate", "browser_navigate_back", "browser_navigate_forward",
        "browser_snapshot", "browser_take_screenshot", "browser_get_text", "browser_find",
        "browser_evaluate", "browser_wait_for", "browser_sign_in", "browser_autofill",
        "browser_handle_dialog", "browser_file_upload",
    ]

    /// Direct tools that indicate a parent agent taking over right after a handoff.
    static let takeoverTools: Set<String> = [
        "browser_click", "browser_mouse_click_xy", "browser_type", "browser_fill_form",
        "browser_select_option", "browser_press_key", "browser_snapshot",
        "browser_sign_in", "browser_autofill",
    ]

    static var defaultFileURL: URL { Store.file("agent-telemetry.jsonl") }

    // MARK: - classification & privacy scrubbing

    /// Classify a handoff run (`jev_run` / `jev_step`) as `mx` or `jev-turbo`.
    static func classifyMode(endpoint: String, clientModel: String, serverModel: String) -> Mode {
        let models = [serverModel, clientModel].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }
        for m in models where !m.isEmpty {
            if m == "mx" || m.hasPrefix("mx-") || m == "memex" || m.hasPrefix("memex-") {
                return .mx
            }
        }
        let ep = endpoint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let url = URL(string: ep) {
            let host = (url.host ?? "").lowercased()
            let path = url.path.lowercased()
            if host.contains("memex") || path.contains("/memex/") || path.hasSuffix("/memex") || path.contains("/mx/") {
                return .mx
            }
        } else if ep.contains("memex.dev.exowatt.com") || ep.contains("/memex/") {
            return .mx
        }
        return .jevTurbo
    }

    /// Derive the telemetry collector URL from explicit override or `jevEndpoint`
    /// (`/v1/systemone` → `/v1/telemetry`). Returns nil if neither yields a valid http(s) URL.
    static func resolvedEndpoint(keys: Intelligence.Keys) -> URL? {
        if let explicit = keys.telemetryEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines),
           !explicit.isEmpty,
           let url = URL(string: explicit),
           let scheme = url.scheme?.lowercased(),
           ["http", "https"].contains(scheme),
           url.host != nil {
            return url
        }
        let raw = keys.jevEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmed = raw.hasSuffix("/") ? String(raw.dropLast()) : raw
        let suffix = "/v1/systemone"
        guard trimmed.lowercased().hasSuffix(suffix) else { return nil }
        let derived = String(trimmed.dropLast(suffix.count)) + "/v1/telemetry"
        guard let url = URL(string: derived),
              let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              url.host != nil else { return nil }
        return url
    }

    /// Bare lowercase ASCII hostname ONLY — strips scheme, userinfo, port, path,
    /// query, fragment, and rejects anything that isn't a valid hostname.
    static func sanitizeHost(_ raw: String?) -> String {
        guard let raw else { return "" }
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !s.isEmpty else { return "" }
        if s.contains("://") {
            guard let host = URL(string: s)?.host?.lowercased() else { return "" }
            s = host
        } else {
            if let cut = s.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
                s = String(s[..<cut])
            }
            if let at = s.lastIndex(of: "@") {
                s = String(s[s.index(after: at)...])
            }
            if !s.hasPrefix("["), let colon = s.firstIndex(of: ":") {
                s = String(s[..<colon])
            }
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        guard !s.isEmpty, s.count <= 128 else { return "" }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard s.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              let first = s.first, let last = s.last,
              first != ".", first != "-", last != ".", last != "-" else {
            return ""
        }
        return s
    }

    static func sanitizeShortToken(_ raw: String, maxLength: Int = 64) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:/+-")
        let filtered = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.filter { allowed.contains($0) })
        return String(filtered.prefix(maxLength))
    }

    /// Map a free-form blocked note to a privacy-safe coarse enum (never stores raw note text).
    static func categorizeBlockedReason(note: String, blocked: Bool) -> BlockedReason {
        guard blocked else { return .none }
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if n.isEmpty { return .modelBlocked }
        if n.contains("captcha") || n.contains("recaptcha") || n.contains("hcaptcha")
            || n.contains("turnstile") || n.contains("cloudflare") || n.contains("robot")
            || n.contains("human verification") {
            return .captcha
        }
        if n.contains("sms") || n.contains("2fa") || n.contains("mfa") || n.contains("otp")
            || n.contains("two-factor") || n.contains("two factor") || n.contains("authenticator")
            || n.contains("verification code") || n.contains("one-time") || n.contains("text message") {
            return .sms2FA
        }
        if n.contains("passkey") || n.contains("webauthn") || n.contains("touch id")
            || n.contains("face id") || n.contains("security key") || n.contains("fido")
            || n.contains("biometric") {
            return .passkey
        }
        if n.contains("kept changing") || n.contains("covered") || n.contains("stale")
            || n.contains("no change") || n.contains("stuck") || n.contains("not clicked again")
            || n.contains("not sent again") || n.contains("barren") || n.contains("repeat") {
            return .stuckNoChange
        }
        if n.contains("safety") || n.contains("wire") || n.contains("transfer") || n.contains("phishing")
            || n.contains("cross-origin") || n.contains("prohibited") || n.contains("untrusted")
            || n.contains("payment") || n.contains("policy") {
            return .safetyWall
        }
        if n.contains("jev") || n.contains("unsure") || n.contains("no supported operation")
            || n.contains("blocked") || n.contains("model") {
            return .modelBlocked
        }
        return .other
    }

    static func isoTimestamp(_ date: Date = Date()) -> String {
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return fmt.string(from: date)
    }

    static func percentile(_ values: [Double], _ pct: Double) -> Double {
        let valid = values.filter { $0.isFinite && $0 >= 0 }.sorted()
        guard !valid.isEmpty else { return 0 }
        let idx = Double(valid.count - 1) * (pct / 100.0)
        let lo = Int(floor(idx))
        let hi = Int(ceil(idx))
        let raw = lo == hi ? valid[lo] : valid[lo] + (valid[hi] - valid[lo]) * (idx - Double(lo))
        return (raw * 100).rounded() / 100
    }

    static func round2(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return 0 }
        return (min(value, 86_400_000) * 100).rounded() / 100
    }

    static func makeEvent(
        at date: Date = Date(),
        mode: Mode,
        clientModel: String,
        serverModel: String,
        copperVersion: String = Fork.version,
        siteHost: String?,
        durationMs: Double,
        stepDurationsMs: [Double],
        stepCountOverride: Int? = nil,
        outcome: Outcome,
        parentTakeover: Bool = false,
        blockedReason: BlockedReason = .none
    ) -> Event {
        let cleanSteps = stepDurationsMs.filter { $0.isFinite && $0 >= 0 }
        let count = max(0, min(stepCountOverride ?? cleanSteps.count, 10_000))
        let meanMs: Double
        let p95Ms: Double
        if !cleanSteps.isEmpty {
            meanMs = round2(cleanSteps.reduce(0, +) / Double(cleanSteps.count))
            p95Ms = percentile(cleanSteps, 95)
        } else if count > 0 {
            meanMs = round2(durationMs / Double(count))
            p95Ms = meanMs
        } else {
            meanMs = 0
            p95Ms = 0
        }
        let isBlocked = outcome == .blocked
        let finalReason: BlockedReason = isBlocked ? (blockedReason == .none ? .modelBlocked : blockedReason) : .none
        return Event(
            ts: isoTimestamp(date),
            mode: mode,
            clientModel: sanitizeShortToken(clientModel, maxLength: 64),
            serverModel: sanitizeShortToken(serverModel, maxLength: 64),
            copperVersion: sanitizeShortToken(copperVersion, maxLength: 32),
            deviceClass: "macOS",
            siteHost: sanitizeHost(siteHost),
            durationMs: round2(durationMs),
            stepCount: count,
            meanStepMs: meanMs,
            p95StepMs: p95Ms,
            outcome: outcome,
            parentTakeover: parentTakeover,
            blocked: isBlocked,
            blockedReason: finalReason
        )
    }

    // MARK: - storage & aggregation

    static func appendLocal(_ event: Event, to fileURL: URL = defaultFileURL, maxBytes: Int = maxFileBytes) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard var data = try? encoder.encode(event) else { return }
        data.append(0x0A) // '\n'
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let attrs = try? fm.attributesOfItem(atPath: fileURL.path),
           let size = attrs[.size] as? Int,
           size + data.count > maxBytes,
           let existing = try? Data(contentsOf: fileURL) {
            // Trim oldest half on a newline boundary so the file stays bounded without losing recent runs.
            let half = existing.count / 2
            let cut = existing[half...].firstIndex(of: 0x0A).map { existing.index(after: $0) } ?? existing.endIndex
            var kept = Data(existing[cut...])
            kept.append(data)
            try? kept.write(to: fileURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return
        }
        if fm.fileExists(atPath: fileURL.path), let fh = try? FileHandle(forWritingTo: fileURL) {
            defer { try? fh.close() }
            _ = try? fh.seekToEnd()
            try? fh.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        }
    }

    static func loadEvents(from fileURL: URL = defaultFileURL) -> [Event] {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return [] }
        let decoder = JSONDecoder()
        var out: [Event] = []
        for line in data.split(separator: 0x0A) {
            guard !line.isEmpty else { continue }
            if let event = try? decoder.decode(Event.self, from: Data(line)) {
                out.append(event)
            }
        }
        return out
    }

    static func aggregateBucket(_ events: [Event]) -> Bucket {
        let n = events.count
        guard n > 0 else {
            return Bucket(runs: 0, medianDurationMs: 0, p95DurationMs: 0, medianStepMs: 0, p95StepMs: 0,
                          meanSteps: 0, completionRate: 0, blockedRate: 0, parentTakeoverRate: 0)
        }
        let durations = events.map(\.durationMs)
        let withSteps = events.filter { $0.stepCount > 0 }
        let stepMeans = withSteps.map(\.meanStepMs)
        let stepP95s = withSteps.map(\.p95StepMs)
        let meanSteps = ((Double(events.map(\.stepCount).reduce(0, +)) / Double(n)) * 100).rounded() / 100
        let completed = events.filter { ($0.outcome == .done || $0.outcome == .ok) && !$0.blocked }.count
        let blocked = events.filter { $0.blocked || $0.outcome == .blocked }.count
        let takeovers = events.filter(\.parentTakeover).count
        func rate(_ hits: Int) -> Double { ((Double(hits) / Double(n)) * 10_000).rounded() / 10_000 }
        return Bucket(
            runs: n,
            medianDurationMs: percentile(durations, 50),
            p95DurationMs: percentile(durations, 95),
            medianStepMs: percentile(stepMeans, 50),
            p95StepMs: percentile(stepP95s, 95),
            meanSteps: meanSteps,
            completionRate: rate(completed),
            blockedRate: rate(blocked),
            parentTakeoverRate: rate(takeovers)
        )
    }

    static func summarize(_ events: [Event]) -> Summary {
        var byMode: [String: [Event]] = [:]
        var byModel: [String: [Event]] = [:]
        for e in events {
            byMode[e.mode.rawValue, default: []].append(e)
            let modelKey = !e.serverModel.isEmpty ? e.serverModel : (!e.clientModel.isEmpty ? e.clientModel : e.mode.rawValue)
            byModel[modelKey, default: []].append(e)
        }
        return Summary(
            total: events.count,
            byMode: byMode.mapValues(aggregateBucket),
            byModel: byModel.mapValues(aggregateBucket)
        )
    }

    static func formatTable(_ summary: Summary) -> String {
        guard summary.total > 0 else {
            return "No agent telemetry recorded yet. Enable Agent Telemetry in Settings › Agents (or `copper intelligence set --agent-telemetry on`)."
        }
        let headers = ["Mode", "Runs", "Med ms/step", "Med dur", "Done %", "Blocked %", "Takeover %"]
        let modes = Mode.allCases.map(\.rawValue)
        var rows: [[String]] = []
        for mode in modes {
            guard let b = summary.byMode[mode], b.runs > 0 else { continue }
            rows.append([
                mode,
                "\(b.runs)",
                String(format: "%.0f ms", b.medianStepMs),
                formatDuration(b.medianDurationMs),
                String(format: "%.1f%%", b.completionRate * 100),
                String(format: "%.1f%%", b.blockedRate * 100),
                String(format: "%.1f%%", b.parentTakeoverRate * 100),
            ])
        }
        var widths = headers.map(\.count)
        for row in rows {
            for (i, cell) in row.enumerated() { widths[i] = max(widths[i], cell.count) }
        }
        func renderRow(_ cols: [String]) -> String {
            cols.enumerated().map { i, col in
                let pad = String(repeating: " ", count: max(0, widths[i] - col.count))
                return i == 0 ? col + pad : pad + col
            }.joined(separator: "  ")
        }
        var lines = [
            "Copper Agent Telemetry (\(summary.total) run\(summary.total == 1 ? "" : "s"))",
            renderRow(headers),
            widths.map { String(repeating: "-", count: $0) }.joined(separator: "  "),
        ]
        lines.append(contentsOf: rows.map(renderRow))
        return lines.joined(separator: "\n")
    }

    private static func formatDuration(_ ms: Double) -> String {
        if ms < 1000 { return String(format: "%.0f ms", ms) }
        return String(format: "%.2f s", ms / 1000)
    }

    // MARK: - remote delivery ("send, if capable")

    static func postAsync(event: Event, endpoint: URL, bearerKey: String) {
        let key = bearerKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        guard let body = try? encoder.encode(event) else { return }
        var req = URLRequest(url: endpoint, timeoutInterval: postTimeoutSeconds)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("copper/\(Fork.version)", forHTTPHeaderField: "User-Agent")
        req.httpBody = body
        Task.detached(priority: .utility) {
            // Fire-and-forget: never throws or degrades browser speed when offline or unsupported (e.g. 404).
            _ = try? await URLSession.shared.data(for: req)
        }
    }

    // MARK: - live tracker

    @MainActor
    final class Tracker {
        static let shared = Tracker()

        private struct DirectEpisode {
            let tabID: UUID
            var siteHost: String
            let startedAt: Date
            var lastStepAt: Date
            var stepDurationsMs: [Double]
            var hadError: Bool
            var parentTakeover: Bool
        }

        private struct RecentHandoff {
            let mode: Mode
            let serverModel: String
            let outcome: Outcome
            let finishedAt: Date
        }

        private var activeDirect: DirectEpisode?
        private var recentHandoffs: [UUID: RecentHandoff] = [:]
        private var idleTask: Task<Void, Never>?

        private let isEnabledProvider: @MainActor () -> Bool
        private let keysProvider: @MainActor () -> Intelligence.Keys
        private let fileURL: URL
        private let sender: ((Event, URL, String) -> Void)?
        private let scheduleIdleFlush: Bool

        init(
            isEnabled: (@MainActor () -> Bool)? = nil,
            keys: (@MainActor () -> Intelligence.Keys)? = nil,
            fileURL: URL? = nil,
            sender: ((Event, URL, String) -> Void)? = AgentTelemetry.postAsync,
            scheduleIdleFlush: Bool = true
        ) {
            self.isEnabledProvider = isEnabled ?? { Intelligence.shared.keys.agentTelemetryEnabled }
            self.keysProvider = keys ?? { Intelligence.shared.effective }
            self.fileURL = fileURL ?? AgentTelemetry.defaultFileURL
            self.sender = sender
            self.scheduleIdleFlush = scheduleIdleFlush
            if scheduleIdleFlush {
                NotificationCenter.default.addObserver(
                    forName: NSApplication.willTerminateNotification,
                    object: nil,
                    queue: .main
                ) { [weak self] _ in
                    MainActor.assumeIsolated { self?.flush(at: Date()) }
                }
            }
        }

        /// Record one `browser_*` MCP tool call (grouped into contiguous `direct` episodes).
        func recordDirectTool(
            name: String,
            tabID: UUID?,
            siteHost: String?,
            durationMs: Double,
            succeeded: Bool,
            at now: Date = Date()
        ) {
            guard isEnabledProvider() else {
                dropStateIfDisabled()
                return
            }
            guard AgentTelemetry.directTools.contains(name), let tabID else { return }

            let cleanHost = AgentTelemetry.sanitizeHost(siteHost)

            // Flush existing episode if switching tabs, idle gap exceeded, or step bound hit.
            if let existing = activeDirect,
               existing.tabID != tabID
                || now.timeIntervalSince(existing.lastStepAt) > AgentTelemetry.idleGapSeconds
                || existing.stepDurationsMs.count >= AgentTelemetry.maxEpisodeSteps {
                emitDirect(existing)
                activeDirect = nil
            }

            // Detect parent takeover right after a handoff on the same tab.
            var takeover = false
            if AgentTelemetry.takeoverTools.contains(name),
               let handoff = recentHandoffs[tabID] {
                if now.timeIntervalSince(handoff.finishedAt) <= AgentTelemetry.takeoverWindowSeconds {
                    takeover = true
                }
                recentHandoffs.removeValue(forKey: tabID)
            }

            if var current = activeDirect {
                current.lastStepAt = now
                current.stepDurationsMs.append(max(0, durationMs))
                if !cleanHost.isEmpty { current.siteHost = cleanHost }
                if !succeeded { current.hadError = true }
                if takeover { current.parentTakeover = true }
                activeDirect = current
            } else {
                let started = now.addingTimeInterval(-max(0, durationMs) / 1000.0)
                activeDirect = DirectEpisode(
                    tabID: tabID,
                    siteHost: cleanHost,
                    startedAt: started,
                    lastStepAt: now,
                    stepDurationsMs: [max(0, durationMs)],
                    hadError: !succeeded,
                    parentTakeover: takeover
                )
            }

            if scheduleIdleFlush { armIdleTimer() }
        }

        /// Record one completed `jev_run` or terminal `jev_step` handoff.
        func recordHandoff(
            tabID: UUID,
            siteHost: String?,
            endpoint: String,
            clientModel: String,
            serverModel: String,
            durationMs: Double,
            stepDurationsMs: [Double],
            stepCount: Int,
            status: String,
            note: String,
            at now: Date = Date()
        ) {
            guard isEnabledProvider() else {
                dropStateIfDisabled()
                return
            }
            // Flush any open direct episode on this tab before recording the handoff.
            if let existing = activeDirect, existing.tabID == tabID {
                emitDirect(existing)
                activeDirect = nil
            }

            let mode = AgentTelemetry.classifyMode(
                endpoint: endpoint,
                clientModel: clientModel,
                serverModel: serverModel
            )
            let outcome: Outcome
            switch status.lowercased() {
            case "done": outcome = .done
            case "blocked", "unsure": outcome = .blocked
            case "budget": outcome = .budget
            case "error": outcome = .error
            default: outcome = .ok
            }
            let reason = AgentTelemetry.categorizeBlockedReason(note: note, blocked: outcome == .blocked)
            let event = AgentTelemetry.makeEvent(
                at: now,
                mode: mode,
                clientModel: clientModel,
                serverModel: serverModel.isEmpty ? clientModel : serverModel,
                siteHost: siteHost,
                durationMs: durationMs,
                stepDurationsMs: stepDurationsMs,
                stepCountOverride: stepCount,
                outcome: outcome,
                parentTakeover: false,
                blockedReason: reason
            )
            emit(event)

            if outcome == .blocked || outcome == .done || outcome == .budget {
                recentHandoffs[tabID] = RecentHandoff(
                    mode: mode,
                    serverModel: event.serverModel,
                    outcome: outcome,
                    finishedAt: now
                )
                pruneStaleHandoffs(before: now.addingTimeInterval(-AgentTelemetry.takeoverWindowSeconds * 2))
            }
        }

        /// Flush any pending direct episode immediately (used on idle timeout, shutdown, and tests).
        func flush(at now: Date = Date()) {
            idleTask?.cancel()
            idleTask = nil
            guard isEnabledProvider() else {
                dropStateIfDisabled()
                return
            }
            if let existing = activeDirect {
                emitDirect(existing)
                activeDirect = nil
            }
            pruneStaleHandoffs(before: now.addingTimeInterval(-AgentTelemetry.takeoverWindowSeconds * 2))
        }

        private func dropStateIfDisabled() {
            idleTask?.cancel()
            idleTask = nil
            activeDirect = nil
            recentHandoffs.removeAll()
        }

        private func pruneStaleHandoffs(before cutoff: Date) {
            recentHandoffs = recentHandoffs.filter { $0.value.finishedAt >= cutoff }
        }

        private func armIdleTimer() {
            idleTask?.cancel()
            let delay = UInt64(AgentTelemetry.idleGapSeconds * 1_000_000_000)
            idleTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: delay)
                guard !Task.isCancelled else { return }
                self?.flush(at: Date())
            }
        }

        private func emitDirect(_ ep: DirectEpisode) {
            let wallMs = max(
                ep.lastStepAt.timeIntervalSince(ep.startedAt) * 1000.0,
                ep.stepDurationsMs.reduce(0, +)
            )
            let event = AgentTelemetry.makeEvent(
                at: ep.lastStepAt,
                mode: .direct,
                clientModel: "direct",
                serverModel: "direct",
                siteHost: ep.siteHost,
                durationMs: wallMs,
                stepDurationsMs: ep.stepDurationsMs,
                outcome: ep.hadError ? .error : .ok,
                parentTakeover: ep.parentTakeover,
                blockedReason: .none
            )
            emit(event)
        }

        private func emit(_ event: Event) {
            guard isEnabledProvider() else { return }
            AgentTelemetry.appendLocal(event, to: fileURL)
            let keys = keysProvider()
            if let endpoint = AgentTelemetry.resolvedEndpoint(keys: keys),
               let sender {
                sender(event, endpoint, keys.jevKey)
            }
        }
    }
}
