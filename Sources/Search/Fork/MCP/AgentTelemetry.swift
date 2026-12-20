import AppKit
import Foundation

// Fork (agent-telemetry): opt-in performance telemetry comparing direct
// browser_* calls, Jev Turbo, and MX (Memex). Disabled by default: when off,
// zero disk writes, zero network calls, zero timers. Records only timings,
// step counts, outcome, coarse blocked/failure reason, last op, model ids,
// Copper version, deviceClass ("macOS"), bare siteHost, and scrubbed coarse
// siteArea (max 2 segments, IDs/tokens/emails replaced with :id) — never
// query strings, fragments, page text, or secrets.

enum AgentTelemetry {
    static let maxFileBytes = 5 * 1024 * 1024
    static let idleGapSeconds: TimeInterval = 30
    static let takeoverWindowSeconds: TimeInterval = 30
    static let maxEpisodeSteps = 50
    static let postTimeoutSeconds: TimeInterval = 3

    enum Mode: String, Codable, CaseIterable, Sendable { case direct, jevTurbo = "jev-turbo", mx }
    enum Outcome: String, Codable, CaseIterable, Sendable { case done, blocked, error, budget, ok }
    enum BlockedReason: String, Codable, CaseIterable, Sendable {
        case captcha, sms2FA = "sms_2fa", passkey, stuckNoChange = "stuck_no_change"
        case safetyWall = "safety_wall", modelBlocked = "model_blocked", other, none
    }
    enum FailureKind: String, Codable, CaseIterable, Sendable {
        case none, scrollLoop = "scroll_loop", repeatNoop = "repeat_noop", stepCap = "step_cap"
        case targetCovered = "target_covered", captcha, sms2FA = "sms_2fa", passkey
        case safetyWall = "safety_wall", unsure, timeout, httpError = "http_error"
        /// The decider answered nothing on offer (an empty or cut-short reply).
        case badOp = "bad_op"
        case other
    }

    struct Event: Codable, Equatable, Sendable {
        let ts: String
        let mode: Mode
        let clientModel, serverModel, copperVersion, deviceClass, siteHost: String
        let siteArea, lastOp: String
        let durationMs: Double
        let stepCount: Int
        let meanStepMs, p95StepMs: Double
        let outcome: Outcome
        let parentTakeover, blocked: Bool
        let blockedReason: BlockedReason
        let failureKind: FailureKind
        /// Decisions a backup endpoint or the LLM fallback answered, not the configured System One.
        let fallbacks: Int
        /// Steps that failed: a direct episode whose last step went through is `ok` with these counted.
        let errorCount: Int

        init(
            ts: String, mode: Mode, clientModel: String, serverModel: String,
            copperVersion: String, deviceClass: String, siteHost: String,
            siteArea: String = "", lastOp: String = "",
            durationMs: Double, stepCount: Int, meanStepMs: Double, p95StepMs: Double,
            outcome: Outcome, parentTakeover: Bool, blocked: Bool,
            blockedReason: BlockedReason, failureKind: FailureKind = .none, fallbacks: Int = 0, errorCount: Int = 0
        ) {
            self.ts = ts; self.mode = mode; self.clientModel = clientModel; self.serverModel = serverModel
            self.copperVersion = copperVersion; self.deviceClass = deviceClass; self.siteHost = siteHost
            self.siteArea = siteArea; self.lastOp = lastOp
            self.durationMs = durationMs; self.stepCount = stepCount; self.meanStepMs = meanStepMs; self.p95StepMs = p95StepMs
            self.outcome = outcome; self.parentTakeover = parentTakeover; self.blocked = blocked
            self.blockedReason = blockedReason; self.failureKind = failureKind; self.fallbacks = fallbacks
            self.errorCount = errorCount
        }

        enum CodingKeys: String, CodingKey, CaseIterable {
            case ts, mode, clientModel, serverModel, copperVersion, deviceClass, siteHost
            case siteArea, lastOp, durationMs, stepCount, meanStepMs, p95StepMs
            case outcome, parentTakeover, blocked, blockedReason, failureKind, fallbacks, errorCount
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            ts = try c.decode(String.self, forKey: .ts)
            mode = try c.decode(Mode.self, forKey: .mode)
            clientModel = try c.decode(String.self, forKey: .clientModel)
            serverModel = try c.decode(String.self, forKey: .serverModel)
            copperVersion = try c.decode(String.self, forKey: .copperVersion)
            deviceClass = try c.decode(String.self, forKey: .deviceClass)
            siteHost = try c.decode(String.self, forKey: .siteHost)
            siteArea = try c.decodeIfPresent(String.self, forKey: .siteArea) ?? ""
            lastOp = try c.decodeIfPresent(String.self, forKey: .lastOp) ?? ""
            durationMs = try c.decode(Double.self, forKey: .durationMs)
            stepCount = try c.decode(Int.self, forKey: .stepCount)
            meanStepMs = try c.decode(Double.self, forKey: .meanStepMs)
            p95StepMs = try c.decode(Double.self, forKey: .p95StepMs)
            outcome = try c.decode(Outcome.self, forKey: .outcome)
            parentTakeover = try c.decode(Bool.self, forKey: .parentTakeover)
            blocked = try c.decode(Bool.self, forKey: .blocked)
            blockedReason = try c.decode(BlockedReason.self, forKey: .blockedReason)
            failureKind = try c.decodeIfPresent(FailureKind.self, forKey: .failureKind) ?? .none
            fallbacks = try c.decodeIfPresent(Int.self, forKey: .fallbacks) ?? 0
            errorCount = try c.decodeIfPresent(Int.self, forKey: .errorCount) ?? 0
        }

        /// The fields a collector has always had, then `fallbacks` and
        /// `errorCount` only when not 0: most events read exactly as before.
        func encode(to encoder: Encoder) throws {
            var c = encoder.container(keyedBy: CodingKeys.self)
            try c.encode(ts, forKey: .ts); try c.encode(mode, forKey: .mode)
            try c.encode(clientModel, forKey: .clientModel); try c.encode(serverModel, forKey: .serverModel)
            try c.encode(copperVersion, forKey: .copperVersion); try c.encode(deviceClass, forKey: .deviceClass)
            try c.encode(siteHost, forKey: .siteHost); try c.encode(siteArea, forKey: .siteArea); try c.encode(lastOp, forKey: .lastOp)
            try c.encode(durationMs, forKey: .durationMs); try c.encode(stepCount, forKey: .stepCount)
            try c.encode(meanStepMs, forKey: .meanStepMs); try c.encode(p95StepMs, forKey: .p95StepMs)
            try c.encode(outcome, forKey: .outcome); try c.encode(parentTakeover, forKey: .parentTakeover)
            try c.encode(blocked, forKey: .blocked); try c.encode(blockedReason, forKey: .blockedReason)
            try c.encode(failureKind, forKey: .failureKind)
            if fallbacks != 0 { try c.encode(fallbacks, forKey: .fallbacks) }
            if errorCount != 0 { try c.encode(errorCount, forKey: .errorCount) }
        }
    }

    struct Bucket: Codable, Equatable, Sendable {
        let runs: Int
        let medianDurationMs, p95DurationMs, medianStepMs, p95StepMs, meanSteps: Double
        let completionRate, blockedRate, parentTakeoverRate: Double
        /// Decisions answered by a backup endpoint or the LLM fallback, over the bucket's runs.
        var fallbacks = 0
    }

    struct SiteAreaBucket: Codable, Equatable, Sendable {
        let siteHost, siteArea: String
        let runs, doneCount, failedCount, blockedCount: Int
        let completionRate, blockedRate: Double
        let topFailure: String
    }

    struct Summary: Codable, Equatable, Sendable {
        let total: Int
        let byMode, byModel: [String: Bucket]
        let bySiteArea: [SiteAreaBucket]
    }

    static let directTools: Set<String> = [
        "browser_click", "browser_mouse_click_xy", "browser_type", "browser_fill_form",
        "browser_select_option", "browser_press_key", "browser_hover", "browser_drag",
        "browser_scroll", "browser_navigate", "browser_navigate_back", "browser_navigate_forward",
        "browser_snapshot", "browser_take_screenshot", "browser_get_text", "browser_find",
        "browser_evaluate", "browser_wait_for", "browser_sign_in", "browser_autofill",
        "browser_handle_dialog", "browser_file_upload",
    ]
    static let takeoverTools: Set<String> = [
        "browser_click", "browser_mouse_click_xy", "browser_type", "browser_fill_form",
        "browser_select_option", "browser_press_key", "browser_snapshot", "browser_sign_in", "browser_autofill",
    ]

    static var defaultFileURL: URL { Store.file("agent-telemetry.jsonl") }

    // MARK: - classification & privacy scrubbing

    static func classifyMode(endpoint: String, clientModel: String, serverModel: String) -> Mode {
        let srv = serverModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if srv == "mx" || srv.hasPrefix("mx-") || srv == "memex" || srv.hasPrefix("memex-") { return .mx }
        // A System One model that answered (a backup endpoint's) names the mode. Any other
        // (the LLM fallback: haiku) says nothing about the route: the endpoint does (Fork: telemetry-mode).
        if srv.hasPrefix("jev") || srv.hasPrefix("typesafe") { return .jevTurbo }
        let cli = clientModel.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if cli == "mx" || cli.hasPrefix("mx-") || cli == "memex" || cli.hasPrefix("memex-") { return .mx }
        let ep = endpoint.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if let url = URL(string: ep) {
            let host = (url.host ?? "").lowercased(), path = url.path.lowercased()
            if host.contains("memex") || path.contains("/memex/") || path.hasSuffix("/memex") || path.contains("/mx/") { return .mx }
        } else if ep.contains("memex") || ep.contains("/mx/") {
            return .mx
        }
        return .jevTurbo
    }

    /// Returns the remote collector URL ONLY when explicitly configured (via
    /// local `telemetryEndpoint` or Copper Cloud `telemetry.endpoint`). Never
    /// derives a collector URL from `jevEndpoint` so telemetry can never be
    /// posted to a third-party System One vendor host.
    static func resolvedEndpoint(keys: Intelligence.Keys) -> URL? {
        guard let explicit = keys.telemetryEndpoint?.trimmingCharacters(in: .whitespacesAndNewlines),
              !explicit.isEmpty else { return nil }
        return validWebURL(explicit)
    }

    /// Exowatt's MX routes, on and off VPN: one service, so its Jev key may go to its collector on either.
    static let mxHosts: Set<String> = ["llm.dev.exowatt.com", "memex.dev.exowatt.com"]

    /// The collector's bearer: its own key, else the Jev key only when the
    /// collector is the Jev endpoint's own origin (or both are Exowatt's MX),
    /// over https — never a System One key (TypeSafe's) sent anywhere else.
    /// Empty: nothing is posted.
    static func resolvedBearerKey(keys: Intelligence.Keys) -> String {
        if let explicit = keys.telemetryKey?.trimmingCharacters(in: .whitespacesAndNewlines), !explicit.isEmpty {
            return explicit
        }
        guard let collector = resolvedEndpoint(keys: keys),
              let jev = URL(string: keys.jevEndpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              sameService(collector, jev) else { return "" }
        return keys.jevKey.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Both https, no user info, and the same host and port — or both on Exowatt's MX hosts, default port.
    static func sameService(_ a: URL, _ b: URL) -> Bool {
        func parts(_ u: URL) -> (host: String, port: Int)? {
            guard u.scheme?.lowercased() == "https", u.user == nil, u.password == nil, let host = u.host?.lowercased(), !host.isEmpty else { return nil }
            return (host, u.port ?? 443)
        }
        guard let x = parts(a), let y = parts(b) else { return false }
        if x.host == y.host, x.port == y.port { return true }
        return mxHosts.contains(x.host) && mxHosts.contains(y.host) && x.port == 443 && y.port == 443
    }

    private static func validWebURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased(),
              ["http", "https"].contains(scheme), url.host != nil else { return nil }
        return url
    }

    /// Bare lowercase ASCII hostname only — strips scheme, userinfo, port, path, query, fragment.
    static func sanitizeHost(_ raw: String?) -> String {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(), !s.isEmpty else { return "" }
        if s.contains("://") {
            guard let host = URL(string: s)?.host?.lowercased() else { return "" }
            s = host
        } else {
            if let cut = s.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) { s = String(s[..<cut]) }
            if let at = s.lastIndex(of: "@") { s = String(s[s.index(after: at)...]) }
            if !s.hasPrefix("["), let colon = s.firstIndex(of: ":") { s = String(s[..<colon]) }
        }
        s = s.trimmingCharacters(in: CharacterSet(charactersIn: "."))
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyz0123456789.-")
        guard !s.isEmpty, s.count <= 128, s.unicodeScalars.allSatisfy({ allowed.contains($0) }),
              let first = s.first, let last = s.last,
              first != ".", first != "-", last != ".", last != "-" else { return "" }
        return s
    }

    static func sanitizeShortToken(_ raw: String, maxLength: Int = 64) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:/+-")
        return String(String(raw.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.filter { allowed.contains($0) }).prefix(maxLength))
    }

    /// Generic structural URL path segments safe to retain in `siteArea`.
    /// Anything outside this allow-list (usernames, person slugs like `/in/jane-doe`,
    /// private repo/org names, order IDs, tokens) becomes `:id`.
    private static let safeAreaWords: Set<String> = [
        "about", "account", "accounts", "actions", "activity", "admin", "ads",
        "analytics", "api", "app", "apps", "archive", "articles", "auth",
        "bag", "billing", "blog", "boards", "book", "booking", "bookings", "browse", "buy",
        "calendar", "cart", "catalog", "categories", "category", "channels", "chat", "checkout",
        "client", "collections", "comments", "commit", "commits", "community", "company", "compare",
        "compose", "config", "confirm", "contact", "contacts", "create",
        "dashboard", "data", "deals", "detail", "details", "directory", "discover", "discussions",
        "doc", "docs", "document", "documents", "download", "downloads", "dp", "drive",
        "edit", "email", "emails", "events", "explore",
        "feed", "file", "files", "filter", "flights", "folder", "folders", "form", "forms", "forum",
        "gp", "group", "groups",
        "help", "history", "home", "hotels",
        "images", "in", "inbox", "index", "info", "insights", "install", "integrations",
        "inventory", "invite", "invoice", "invoices", "issue", "issues", "item", "items",
        "jobs", "join", "kids",
        "learn", "library", "list", "lists", "live", "locations", "login", "logout",
        "mail", "main", "main_page", "manage", "map", "maps", "market", "marketplace", "media",
        "member", "members", "men", "menu", "message", "messages", "metrics", "models", "music",
        "new", "newest", "news", "notes", "notifications",
        "oauth", "offers", "order", "orders", "org", "orgs", "overview",
        "page", "pages", "pay", "payment", "payments", "people", "permissions", "photos",
        "plan", "plans", "play", "playlist", "policies", "policy", "post", "posts", "preferences",
        "pricing", "privacy", "product", "products", "profile", "profiles", "project", "projects",
        "public", "pull", "pulls", "purchase", "purchases",
        "questions", "quote", "quotes",
        "read", "register", "releases", "repo", "repos", "repositories", "report", "reports",
        "request", "requests", "reset", "resources", "results", "review", "reviews", "runs",
        "s", "sale", "saved", "schedule", "search", "security", "select", "send", "sent",
        "service", "services", "sessions", "setting", "settings", "share", "shared", "shipping",
        "shop", "shopping", "sign-in", "sign-up", "signin", "signup", "spaces", "sr", "sso",
        "start", "status", "store", "stories", "subscribe", "subscriptions", "summary", "support",
        "tab", "tabs", "tag", "tags", "task", "tasks", "team", "teams", "templates", "terms",
        "thread", "threads", "tickets", "timeline", "tools", "top", "topics", "tracking", "travel",
        "trending", "trips", "u", "upload", "usage", "user", "users",
        "verify", "video", "videos", "view",
        "wallet", "watch", "wiki", "wishlist", "women", "work", "workflows", "workspace", "workspaces",
    ]

    /// Coarse, strictly anonymized URL path area (max 2 segments, lowercase).
    /// Strips query/fragment/userinfo; only keeps generic structural route words
    /// from `safeAreaWords` and replaces everything else (usernames, person slugs,
    /// repo names, IDs, tokens) with `:id`. Returns "" for root `/` or empty input.
    static func sanitizeSiteArea(_ raw: String?) -> String {
        guard var s = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return "" }
        if s.contains("://") {
            guard let url = URL(string: s) else { return "" }
            s = url.path
        } else {
            if let cut = s.firstIndex(where: { $0 == "?" || $0 == "#" }) { s = String(s[..<cut]) }
            if !s.hasPrefix("/") {
                if let slash = s.firstIndex(of: "/") { s = String(s[slash...]) } else { return "" }
            }
        }
        let rawSegments = s.split(separator: "/", omittingEmptySubsequences: true)
        guard !rawSegments.isEmpty else { return "" }
        let scrubbed: [String] = rawSegments.prefix(2).map { seg in
            let lower = seg.lowercased()
            return safeAreaWords.contains(lower) ? lower : ":id"
        }
        return "/" + scrubbed.joined(separator: "/")
    }

    /// An MCP client's name as one short token: "Claude Code" → "claude-code"; "direct" when there is none.
    static func clientToken(_ raw: String) -> String {
        let dashed = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            .split(whereSeparator: { $0.isWhitespace }).joined(separator: "-")
        let clean = sanitizeShortToken(dashed, maxLength: 40)
        return clean.isEmpty ? "direct" : clean
    }

    static func sanitizeOp(_ raw: String?) -> String {
        guard let raw else { return "" }
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_")
        let cleaned = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).unicodeScalars.filter { allowed.contains($0) })
        return String(cleaned.prefix(32))
    }

    static func categorizeFailureKind(outcome: Outcome, status: String = "", note: String, blockedReason: BlockedReason) -> FailureKind {
        if (outcome == .done || outcome == .ok) && blockedReason == .none { return .none }
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let st = status.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        func any(_ words: [String]) -> Bool { words.contains { n.contains($0) } }
        if blockedReason == .captcha || any(["captcha", "recaptcha", "hcaptcha", "turnstile", "human check", "human verification"]) { return .captcha }
        if blockedReason == .sms2FA || any(["sms", "2fa", "mfa", "otp", "two-factor", "authenticator", "verification code"]) { return .sms2FA }
        if blockedReason == .passkey || any(["passkey", "webauthn", "touch id", "face id", "security key", "fido", "biometric"]) { return .passkey }
        if blockedReason == .safetyWall || any(["safety", "wire", "transfer", "phishing", "cross-origin", "prohibited", "untrusted", "payment", "policy"]) { return .safetyWall }
        if any(["not on offer"]) { return .badOp }
        if any(["covered", "drawn over", "obscured"]) { return .targetCovered }
        if any(["scroll", "barren"]) { return .scrollLoop }
        if any(["three actions", "changed nothing", "no progress", "no change", "clicked", "not clicked again", "not sent again", "repeat", "stale", "kept changing", "stuck"]) { return .repeatNoop }
        if outcome == .budget || any(["budget", "action cap", "decision budget", "step cap", "max steps", "maxsteps"]) { return .stepCap }
        if any(["timed out", "timeout", "time out"]) { return .timeout }
        if any(["http ", "status 4", "status 5", "401", "403", "404", "429", "500", "502", "503", "504", "network", "connection", "could not connect", "server error"]) { return .httpError }
        if st == "unsure" || any(["unsure", "under 80%", "second look", "no confirmation shown"]) { return .unsure }
        return .other
    }

    static func categorizeBlockedReason(note: String, blocked: Bool) -> BlockedReason {
        guard blocked else { return .none }
        let n = note.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if n.isEmpty { return .modelBlocked }
        func any(_ words: [String]) -> Bool { words.contains { n.contains($0) } }
        if any(["captcha", "recaptcha", "hcaptcha", "turnstile", "cloudflare", "robot", "human verification"]) { return .captcha }
        if any(["sms", "2fa", "mfa", "otp", "two-factor", "two factor", "authenticator", "verification code", "one-time", "text message"]) { return .sms2FA }
        if any(["passkey", "webauthn", "touch id", "face id", "security key", "fido", "biometric"]) { return .passkey }
        if any(["kept changing", "covered", "stale", "no change", "stuck", "not clicked again", "not sent again", "barren", "repeat"]) { return .stuckNoChange }
        if any(["safety", "wire", "transfer", "phishing", "cross-origin", "prohibited", "untrusted", "payment", "policy"]) { return .safetyWall }
        if any(["jev", "unsure", "no supported operation", "blocked", "model"]) { return .modelBlocked }
        return .other
    }

    static func percentile(_ values: [Double], _ pct: Double) -> Double {
        let sorted = values.filter { $0.isFinite && $0 >= 0 }.sorted()
        guard !sorted.isEmpty else { return 0 }
        let idx = Double(sorted.count - 1) * (pct / 100.0)
        let lo = Int(floor(idx)), hi = Int(ceil(idx))
        let raw = lo == hi ? sorted[lo] : sorted[lo] + (sorted[hi] - sorted[lo]) * (idx - Double(lo))
        return (raw * 100).rounded() / 100
    }

    static func round2(_ v: Double) -> Double { (v.isFinite && v > 0) ? (min(v, 86_400_000) * 100).rounded() / 100 : 0 }

    static func makeEvent(
        at date: Date = Date(), mode: Mode, clientModel: String, serverModel: String,
        copperVersion: String = Fork.version, siteHost: String?, siteArea: String? = nil,
        lastOp: String? = nil, durationMs: Double,
        stepDurationsMs: [Double], stepCountOverride: Int? = nil, outcome: Outcome,
        parentTakeover: Bool = false, blockedReason: BlockedReason = .none,
        failureKind: FailureKind? = nil, fallbacks: Int = 0, errorCount: Int = 0
    ) -> Event {
        let clean = stepDurationsMs.filter { $0.isFinite && $0 >= 0 }
        let count = max(0, min(stepCountOverride ?? clean.count, 10_000))
        let meanMs = !clean.isEmpty ? round2(clean.reduce(0, +) / Double(clean.count)) : (count > 0 ? round2(durationMs / Double(count)) : 0)
        let p95Ms = !clean.isEmpty ? percentile(clean, 95) : meanMs
        let isBlocked = outcome == .blocked
        let resolvedBlockedReason: BlockedReason = isBlocked ? (blockedReason == .none ? .modelBlocked : blockedReason) : .none
        let resolvedFailureKind: FailureKind = {
            if let fk = failureKind {
                return (outcome == .done || outcome == .ok) && !isBlocked ? .none : fk
            }
            return categorizeFailureKind(outcome: outcome, note: "", blockedReason: resolvedBlockedReason)
        }()
        let fmt = ISO8601DateFormatter()
        fmt.formatOptions = [.withInternetDateTime]
        return Event(
            ts: fmt.string(from: date), mode: mode,
            clientModel: sanitizeShortToken(clientModel, maxLength: 64),
            serverModel: sanitizeShortToken(serverModel, maxLength: 64),
            copperVersion: sanitizeShortToken(copperVersion, maxLength: 32),
            deviceClass: "macOS", siteHost: sanitizeHost(siteHost),
            siteArea: sanitizeSiteArea(siteArea ?? siteHost),
            lastOp: sanitizeOp(lastOp),
            durationMs: round2(durationMs), stepCount: count, meanStepMs: meanMs, p95StepMs: p95Ms,
            outcome: outcome, parentTakeover: parentTakeover, blocked: isBlocked,
            blockedReason: resolvedBlockedReason,
            failureKind: resolvedFailureKind,
            fallbacks: max(0, min(fallbacks, 10_000)),
            errorCount: max(0, min(errorCount, 10_000))
        )
    }

    // MARK: - storage & summary

    static func appendLocal(_ event: Event, to fileURL: URL = defaultFileURL, maxBytes: Int = maxFileBytes) {
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        guard var data = try? enc.encode(event) else { return }
        data.append(0x0A)
        let fm = FileManager.default
        try? fm.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        if let size = (try? fm.attributesOfItem(atPath: fileURL.path))?[.size] as? Int,
           size + data.count > maxBytes, let existing = try? Data(contentsOf: fileURL) {
            let cut = existing[(existing.count / 2)...].firstIndex(of: 0x0A).map { existing.index(after: $0) } ?? existing.endIndex
            var kept = Data(existing[cut...]); kept.append(data)
            try? kept.write(to: fileURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
            return
        }
        if fm.fileExists(atPath: fileURL.path), let fh = try? FileHandle(forWritingTo: fileURL) {
            defer { try? fh.close() }
            _ = try? fh.seekToEnd(); try? fh.write(contentsOf: data)
        } else {
            try? data.write(to: fileURL, options: .atomic)
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        }
    }

    static func loadEvents(from fileURL: URL = defaultFileURL) -> [Event] {
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else { return [] }
        let dec = JSONDecoder()
        return data.split(separator: 0x0A).compactMap { $0.isEmpty ? nil : try? dec.decode(Event.self, from: Data($0)) }
    }

    static func aggregateBucket(_ events: [Event]) -> Bucket {
        let n = events.count
        guard n > 0 else { return Bucket(runs: 0, medianDurationMs: 0, p95DurationMs: 0, medianStepMs: 0, p95StepMs: 0, meanSteps: 0, completionRate: 0, blockedRate: 0, parentTakeoverRate: 0) }
        let fallbacks = events.reduce(0) { $0 + $1.fallbacks }
        let withSteps = events.filter { $0.stepCount > 0 }
        let rate: (Int) -> Double = { ((Double($0) / Double(n)) * 10_000).rounded() / 10_000 }
        return Bucket(
            runs: n,
            medianDurationMs: percentile(events.map(\.durationMs), 50),
            p95DurationMs: percentile(events.map(\.durationMs), 95),
            medianStepMs: percentile(withSteps.map(\.meanStepMs), 50),
            p95StepMs: percentile(withSteps.map(\.p95StepMs), 95),
            meanSteps: ((Double(events.map(\.stepCount).reduce(0, +)) / Double(n)) * 100).rounded() / 100,
            completionRate: rate(events.filter { ($0.outcome == .done || $0.outcome == .ok) && !$0.blocked }.count),
            blockedRate: rate(events.filter { $0.blocked || $0.outcome == .blocked }.count),
            parentTakeoverRate: rate(events.filter(\.parentTakeover).count),
            fallbacks: fallbacks
        )
    }

    static func summarize(_ events: [Event]) -> Summary {
        var byMode: [String: [Event]] = [:], byModel: [String: [Event]] = [:]
        var byArea: [String: (host: String, area: String, events: [Event])] = [:]
        for e in events {
            byMode[e.mode.rawValue, default: []].append(e)
            let key = !e.serverModel.isEmpty ? e.serverModel : (!e.clientModel.isEmpty ? e.clientModel : e.mode.rawValue)
            byModel[key, default: []].append(e)
            if !e.siteHost.isEmpty {
                let areaKey = "\(e.siteHost)\(e.siteArea)"
                if var existing = byArea[areaKey] {
                    existing.events.append(e)
                    byArea[areaKey] = existing
                } else {
                    byArea[areaKey] = (e.siteHost, e.siteArea, [e])
                }
            }
        }
        let siteAreas: [SiteAreaBucket] = byArea.values.map { entry in
            let n = entry.events.count
            let done = entry.events.filter { ($0.outcome == .done || $0.outcome == .ok) && !$0.blocked }.count
            let blocked = entry.events.filter { $0.blocked || $0.outcome == .blocked }.count
            let failed = max(0, n - done - blocked)
            var failCounts: [String: Int] = [:]
            for ev in entry.events where ev.failureKind != .none {
                failCounts[ev.failureKind.rawValue, default: 0] += 1
            }
            let topFailure = failCounts.sorted { a, b in a.value != b.value ? a.value > b.value : a.key < b.key }.first?.key ?? "-"
            let rate: (Int) -> Double = { n > 0 ? ((Double($0) / Double(n)) * 10_000).rounded() / 10_000 : 0 }
            return SiteAreaBucket(
                siteHost: entry.host, siteArea: entry.area,
                runs: n, doneCount: done, failedCount: failed, blockedCount: blocked,
                completionRate: rate(done), blockedRate: rate(blocked), topFailure: topFailure
            )
        }.sorted { a, b in
            if a.runs != b.runs { return a.runs > b.runs }
            let ka = "\(a.siteHost)\(a.siteArea)", kb = "\(b.siteHost)\(b.siteArea)"
            return ka < kb
        }
        return Summary(
            total: events.count,
            byMode: byMode.mapValues(aggregateBucket),
            byModel: byModel.mapValues(aggregateBucket),
            bySiteArea: Array(siteAreas.prefix(15))
        )
    }

    static func formatTable(_ summary: Summary) -> String {
        guard summary.total > 0 else {
            return "No agent telemetry recorded yet. Enable Agent Telemetry in Settings › Agents (or `copper intelligence set --agent-telemetry on`)."
        }
        func formatGrid(title: String, headers: [String], rows: [[String]], leftCols: Set<Int>) -> String {
            var widths = headers.map(\.count)
            for row in rows { for (i, cell) in row.enumerated() { widths[i] = max(widths[i], cell.count) } }
            let render: ([String]) -> String = { cols in
                cols.enumerated().map { i, c in
                    let pad = String(repeating: " ", count: max(0, widths[i] - c.count))
                    return leftCols.contains(i) ? c + pad : pad + c
                }.joined(separator: "  ")
            }
            return ([title, render(headers), widths.map { String(repeating: "-", count: $0) }.joined(separator: "  ")]
                    + rows.map(render)).joined(separator: "\n")
        }
        let modeHeaders = ["Mode", "Runs", "Med ms/step", "Med dur", "Done %", "Blocked %", "Takeover %", "Fallbacks"]
        let modeRows: [[String]] = Mode.allCases.compactMap { mode in
            guard let b = summary.byMode[mode.rawValue], b.runs > 0 else { return nil }
            let dur = b.medianDurationMs < 1000 ? String(format: "%.0f ms", b.medianDurationMs) : String(format: "%.2f s", b.medianDurationMs / 1000)
            return [mode.rawValue, "\(b.runs)", String(format: "%.0f ms", b.medianStepMs), dur,
                    String(format: "%.1f%%", b.completionRate * 100), String(format: "%.1f%%", b.blockedRate * 100),
                    String(format: "%.1f%%", b.parentTakeoverRate * 100), "\(b.fallbacks)"]
        }
        var sections = [formatGrid(
            title: "Copper Agent Telemetry (\(summary.total) run\(summary.total == 1 ? "" : "s"))",
            headers: modeHeaders, rows: modeRows, leftCols: [0]
        )]
        let modelRows: [[String]] = summary.byModel.sorted { $0.value.runs != $1.value.runs ? $0.value.runs > $1.value.runs : $0.key < $1.key }.map { key, b in
            let dur = b.medianDurationMs < 1000 ? String(format: "%.0f ms", b.medianDurationMs) : String(format: "%.2f s", b.medianDurationMs / 1000)
            return [key, "\(b.runs)", String(format: "%.0f ms", b.medianStepMs), dur,
                    String(format: "%.1f%%", b.completionRate * 100), String(format: "%.1f%%", b.blockedRate * 100),
                    String(format: "%.1f%%", b.parentTakeoverRate * 100), "\(b.fallbacks)"]
        }
        if !modelRows.isEmpty {
            sections.append(formatGrid(
                title: "By Model",
                headers: ["Model", "Runs", "Med ms/step", "Med dur", "Done %", "Blocked %", "Takeover %", "Fallbacks"],
                rows: modelRows, leftCols: [0]
            ))
        }
        if !summary.bySiteArea.isEmpty {
            let siteRows: [[String]] = summary.bySiteArea.map { s in
                let area = s.siteArea.isEmpty ? "/" : s.siteArea
                return [s.siteHost, area, "\(s.runs)", "\(s.doneCount)", "\(s.failedCount)", "\(s.blockedCount)",
                        String(format: "%.1f%%", s.completionRate * 100), s.topFailure]
            }
            sections.append(formatGrid(
                title: "Top Sites & Areas (Success / Failure / Blocked)",
                headers: ["Site", "Area", "Runs", "Success", "Failure", "Blocked", "Done %", "Top Failure"],
                rows: siteRows, leftCols: [0, 1, 7]
            ))
        }
        return sections.joined(separator: "\n\n")
    }

    static func postAsync(event: Event, endpoint: URL, bearerKey: String) {
        let key = bearerKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else { return }
        let enc = JSONEncoder(); enc.outputFormatting = [.sortedKeys]
        guard let body = try? enc.encode(event) else { return }
        var req = URLRequest(url: endpoint, timeoutInterval: postTimeoutSeconds)
        req.httpMethod = "POST"
        req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue("copper/\(Fork.version)", forHTTPHeaderField: "User-Agent")
        req.httpBody = body
        Task.detached(priority: .utility) { _ = try? await URLSession.shared.data(for: req) }
    }

    // MARK: - live tracker

    @MainActor
    final class Tracker {
        static let shared = Tracker()

        private struct DirectEpisode {
            let tabID: UUID
            var siteHost: String
            var siteArea: String
            var lastOp: String
            let startedAt: Date
            var lastStepAt: Date
            var stepDurationsMs: [Double]
            var hadError, parentTakeover: Bool
            var lastErrorNote: String
            /// The MCP client driving (clientInfo.name, as `claude-code`); "direct" when unknown.
            var client = "direct"
            var errors = 0
            var lastFailed = false
        }

        private var activeDirect: DirectEpisode?
        private var warnedNoKey = false
        private var recentHandoffs: [UUID: Date] = [:]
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
            self.isEnabledProvider = isEnabled ?? { Intelligence.shared.agentTelemetryEnabled }
            self.keysProvider = keys ?? { Intelligence.shared.effective }
            self.fileURL = fileURL ?? AgentTelemetry.defaultFileURL
            self.sender = sender
            self.scheduleIdleFlush = scheduleIdleFlush
            if scheduleIdleFlush {
                NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.flush(at: Date()) }
                }
            }
        }

        func recordDirectTool(name: String, tabID: UUID?, siteHost: String?, siteArea: String? = nil, durationMs: Double, succeeded: Bool, errorNote: String = "",
                              client: String = "", at now: Date = Date()) {
            guard isEnabledProvider() else { dropState(); return }
            guard AgentTelemetry.directTools.contains(name), let tabID else { return }
            let cleanHost = AgentTelemetry.sanitizeHost(siteHost)
            let cleanArea = AgentTelemetry.sanitizeSiteArea(siteArea ?? siteHost)
            let cleanOp = AgentTelemetry.sanitizeOp(name)
            let cleanClient = AgentTelemetry.clientToken(client)
            if let ep = activeDirect,
               ep.tabID != tabID || ep.client != cleanClient || now.timeIntervalSince(ep.lastStepAt) > AgentTelemetry.idleGapSeconds || ep.stepDurationsMs.count >= AgentTelemetry.maxEpisodeSteps {
                emitDirect(ep); activeDirect = nil
            }
            var takeover = false
            if AgentTelemetry.takeoverTools.contains(name), let finishedAt = recentHandoffs.removeValue(forKey: tabID),
               now.timeIntervalSince(finishedAt) <= AgentTelemetry.takeoverWindowSeconds {
                takeover = true
            }
            if var current = activeDirect {
                current.lastStepAt = now
                current.stepDurationsMs.append(max(0, durationMs))
                if !cleanHost.isEmpty { current.siteHost = cleanHost }
                if !cleanArea.isEmpty { current.siteArea = cleanArea }
                if !cleanOp.isEmpty { current.lastOp = cleanOp }
                if !succeeded {
                    current.hadError = true
                    current.errors += 1
                    if !errorNote.isEmpty { current.lastErrorNote = errorNote }
                }
                current.lastFailed = !succeeded
                if takeover { current.parentTakeover = true }
                activeDirect = current
            } else {
                activeDirect = DirectEpisode(
                    tabID: tabID, siteHost: cleanHost, siteArea: cleanArea, lastOp: cleanOp,
                    startedAt: now.addingTimeInterval(-max(0, durationMs) / 1000.0), lastStepAt: now,
                    stepDurationsMs: [max(0, durationMs)], hadError: !succeeded, parentTakeover: takeover,
                    lastErrorNote: succeeded ? "" : errorNote
                )
                activeDirect?.client = cleanClient
                activeDirect?.errors = succeeded ? 0 : 1
                activeDirect?.lastFailed = !succeeded
            }
            if scheduleIdleFlush {
                idleTask?.cancel()
                let delay = UInt64(AgentTelemetry.idleGapSeconds * 1_000_000_000)
                idleTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: delay)
                    if !Task.isCancelled { self?.flush(at: Date()) }
                }
            }
        }

        func recordHandoff(
            tabID: UUID, siteHost: String?, siteArea: String? = nil, lastOp: String? = nil,
            endpoint: String, clientModel: String, serverModel: String,
            durationMs: Double, stepDurationsMs: [Double], stepCount: Int, status: String, note: String,
            fallbacks: Int = 0, at now: Date = Date()
        ) {
            guard isEnabledProvider() else { dropState(); return }
            if let ep = activeDirect, ep.tabID == tabID { emitDirect(ep); activeDirect = nil }
            let mode = AgentTelemetry.classifyMode(endpoint: endpoint, clientModel: clientModel, serverModel: serverModel)
            let outcome: Outcome = switch status.lowercased() {
            case "done": .done
            case "blocked", "unsure": .blocked
            case "budget": .budget
            case "error": .error
            default: .ok
            }
            let blockedReason = AgentTelemetry.categorizeBlockedReason(note: note, blocked: outcome == .blocked)
            let failureKind = AgentTelemetry.categorizeFailureKind(outcome: outcome, status: status, note: note, blockedReason: blockedReason)
            let event = AgentTelemetry.makeEvent(
                at: now, mode: mode, clientModel: clientModel,
                serverModel: serverModel.isEmpty ? clientModel : serverModel,
                siteHost: siteHost, siteArea: siteArea, lastOp: lastOp,
                durationMs: durationMs, stepDurationsMs: stepDurationsMs,
                stepCountOverride: stepCount, outcome: outcome, parentTakeover: false,
                blockedReason: blockedReason, failureKind: failureKind, fallbacks: fallbacks
            )
            emit(event)
            if outcome == .blocked || outcome == .done || outcome == .budget {
                recentHandoffs[tabID] = now
                let cutoff = now.addingTimeInterval(-AgentTelemetry.takeoverWindowSeconds * 2)
                recentHandoffs = recentHandoffs.filter { $0.value >= cutoff }
            }
        }

        func flush(at now: Date = Date()) {
            idleTask?.cancel(); idleTask = nil
            guard isEnabledProvider() else { dropState(); return }
            if let ep = activeDirect { emitDirect(ep); activeDirect = nil }
            let cutoff = now.addingTimeInterval(-AgentTelemetry.takeoverWindowSeconds * 2)
            recentHandoffs = recentHandoffs.filter { $0.value >= cutoff }
        }

        private func dropState() { idleTask?.cancel(); idleTask = nil; activeDirect = nil; recentHandoffs.removeAll() }

        private func emitDirect(_ ep: DirectEpisode) {
            let wallMs = max(ep.lastStepAt.timeIntervalSince(ep.startedAt) * 1000.0, ep.stepDurationsMs.reduce(0, +))
            // An agent that got past a failed step (its last one went through) did not fail: ok, with the errors counted.
            let outcome: Outcome = ep.lastFailed ? .error : .ok
            let fk = AgentTelemetry.categorizeFailureKind(outcome: outcome, note: ep.lastErrorNote, blockedReason: .none)
            emit(AgentTelemetry.makeEvent(
                at: ep.lastStepAt, mode: .direct, clientModel: ep.client, serverModel: "direct",
                siteHost: ep.siteHost, siteArea: ep.siteArea, lastOp: ep.lastOp,
                durationMs: wallMs, stepDurationsMs: ep.stepDurationsMs,
                outcome: outcome, parentTakeover: ep.parentTakeover, blockedReason: .none, failureKind: fk,
                errorCount: ep.errors
            ))
        }

        private func emit(_ event: Event) {
            guard isEnabledProvider() else { return }
            let url = fileURL
            if scheduleIdleFlush {
                DispatchQueue.global(qos: .utility).async {
                    AgentTelemetry.appendLocal(event, to: url)
                }
            } else {
                AgentTelemetry.appendLocal(event, to: url)
            }
            let keys = keysProvider()
            if let endpoint = AgentTelemetry.resolvedEndpoint(keys: keys), let sender {
                let key = AgentTelemetry.resolvedBearerKey(keys: keys)
                if key.isEmpty, !warnedNoKey {
                    // Said once: a collector is set, but no key may go to it (telemetryKey, or a Jev endpoint of its own service).
                    warnedNoKey = true
                    Headless.log("agent telemetry: not posted to \(endpoint.host ?? "the collector"): no key for it (set telemetryKey); kept in the local log")
                }
                sender(event, endpoint, key)
            }
        }
    }
}
