import AppKit
import Combine
import Darwin
import WebKit

/// Samples the CPU used by WebKit's already-built helper processes. This is
/// deliberately a small observer: asking for `tab.web` here would make a cold
/// tab hot simply because it appeared in the sidebar.
@MainActor
final class Heat: ObservableObject {
    static let shared = Heat()

    struct Reading {
        let pid: pid_t
        let cpu: Double
        let sustained: Double
        let shared: Bool
    }

    /// Every built tab's last reading. Not published: it changes on every
    /// tick, and every sidebar row observes this object, so publishing it
    /// redrew the whole column every two seconds — under a board's pan, too.
    /// Rows only draw a reading while their tab is hot, and `hot` is
    /// published whenever that set changes.
    private(set) var readings: [UUID: Reading] = [:]
    @Published private(set) var hot: Set<UUID> = []
    /// Read on demand (the agent's probe), never drawn; not published either.
    private(set) var gpu: Double?
    /// Ticks sampled, and how many of them changed `hot` (and so redrew the
    /// rows) — for `bench heat`.
    private(set) var ticks = 0
    private(set) var published = 0

    private struct ProcessSample {
        let cpu: Double
        let time: Double
    }

    private struct Tick {
        let time: Double
        let cpu: Double
    }

    private weak var browser: Browser?
    private var timer: Timer?
    private var processSamples: [pid_t: ProcessSample] = [:]
    private var histories: [UUID: [Tick]] = [:]
    private var lastPIDs: [UUID: pid_t] = [:]
    private var gpuPID: pid_t?
    private var gpuSample: ProcessSample?
    private let timebase: mach_timebase_info_data_t

    private let period: Double = 2
    private let window: Double = 10

    private init() {
        var timebase = mach_timebase_info_data_t()
        _ = mach_timebase_info(&timebase)
        self.timebase = timebase
    }

    /// Starts the one sampler used by the window. Calling this more than once
    /// is harmless, which keeps the Browser hook safe during app restoration.
    func start(for browser: Browser) {
        self.browser = browser
        guard timer == nil else { return }
        sample()
        let timer = Timer(timeInterval: period, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer.tolerance = period * 0.25
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func reading(for tab: Tab) -> Reading? { readings[tab.id] }
    func isHot(_ tab: Tab) -> Bool { hot.contains(tab.id) }

    /// Fork (tab-memory): what a tab's page weighs — its web process and
    /// that process's physical footprint. Nil with no page built; read when
    /// asked, never sampled.
    func weight(of tab: Tab) -> (pid: pid_t, bytes: UInt64)? {
        guard let web = tab.built, let pid = webProcessID(web), let bytes = Breadcrumbs.footprint(of: pid) else { return nil }
        return (pid, bytes)
    }

    /// Total unique web-process bytes across loaded tabs, caching per-PID
    /// footprints so shared processes are weighed once.
    func looseFootprint(_ tabs: [Tab]) -> (total: UInt64, byTab: [Tab.ID: UInt64]) {
        var byPID: [pid_t: UInt64] = [:]
        var byTab: [Tab.ID: UInt64] = [:]
        for tab in tabs where tab.built != nil && !tab.asleep {
            guard let web = tab.built, let pid = webProcessID(web) else { continue }
            let bytes = byPID[pid] ?? { let v = Breadcrumbs.footprint(of: pid) ?? 0; byPID[pid] = v; return v }()
            byTab[tab.id] = bytes
        }
        return (byPID.values.reduce(0, +), byTab)
    }

    /// Bench's `heat` verb: only already-built tabs are reported, preserving
    /// the same no-side-effects rule as the sampler. Every window's and every
    /// space's, with what each weighs (Fork: tab-memory); CPU is sampled for
    /// the front window's row only.
    func bench(_ request: [String: Any] = [:], in browser: Browser) -> [String: Any] {
        var byPID: [pid_t: UInt64] = [:]
        let tabs = AgentTabs.all.filter { $0.built != nil }.map { tab -> [String: Any] in
            let reading = readings[tab.id]
            let pid = reading?.pid ?? tab.built.flatMap(webProcessID)
            let bytes = pid.flatMap { p in byPID[p] ?? Breadcrumbs.footprint(of: p).map { byPID[p] = $0; return $0 } }
            return [
                "id": tab.id.uuidString,
                "title": tab.label,
                "mb": bytes.map { Int($0 / 1_048_576) } ?? NSNull(),
                "pid": pid.map { $0 } ?? NSNull(),
                "cpu": reading?.cpu ?? 0,
                "sustained": reading?.sustained ?? 0,
                "shared": reading?.shared ?? false
            ]
        }
        return ["tabs": tabs, "gpu": gpu.map { $0 } ?? NSNull(), "ticks": ticks, "published": published]
    }

    private func sample() {
        guard let browser else {
            timer?.invalidate()
            timer = nil
            return
        }

        // Only built pages can have a web process; checking `built != nil` first
        // avoids KVC lookups on asleep tabs.
        let built = browser.tabs.compactMap { tab -> (Tab, PageView, pid_t)? in
            guard let web = tab.built,
                  let pid = webProcessID(web), pid > 0 else { return nil }
            return (tab, web, pid)
        }
        let now = nanoseconds(mach_absolute_time())
        let pids = Set(built.map { $0.2 })
        var usage: [pid_t: Double] = [:]
        for pid in pids {
            if let cpu = processCPU(pid) {
                usage[pid] = cpu
            } else {
                processSamples.removeValue(forKey: pid)
            }
        }

        var newReadings: [UUID: Reading] = [:]
        var newHot: Set<UUID> = []
        let counts = Dictionary(grouping: built, by: { $0.2 }).mapValues(\.count)
        var activeTabs = Set<UUID>()

        for (tab, _, pid) in built {
            activeTabs.insert(tab.id)
            guard let cpu = usage[pid] else {
                histories.removeValue(forKey: tab.id)
                lastPIDs.removeValue(forKey: tab.id)
                continue
            }
            if lastPIDs[tab.id] != pid {
                histories.removeValue(forKey: tab.id)
                lastPIDs[tab.id] = pid
            }
            guard let previous = processSamples[pid] else { continue }
            let elapsed = max(now - previous.time, 1)
            let current = max((cpu - previous.cpu) / elapsed * 100, 0)
            var history = histories[tab.id, default: []]
            history.append(Tick(time: now, cpu: current))
            history.removeAll { now - $0.time > window * 1_000_000_000 }
            histories[tab.id] = history
            let sustained = history.map { $0.cpu }.reduce(0, +) / Double(max(history.count, 1))
            let reading = Reading(pid: pid, cpu: current, sustained: sustained, shared: (counts[pid] ?? 0) > 1)
            newReadings[tab.id] = reading
            // Five two-second deltas cover approximately the requested ten
            // second window; do not call a tab hot on the first noisy tick.
            if history.count >= 5, sustained >= 30 { newHot.insert(tab.id) }
        }

        for pid in processSamples.keys.filter({ !pids.contains($0) }) {
            processSamples.removeValue(forKey: pid)
        }
        for pid in usage {
            processSamples[pid.key] = ProcessSample(cpu: pid.value, time: now)
        }
        for id in histories.keys.filter({ !activeTabs.contains($0) }) {
            histories.removeValue(forKey: id)
            lastPIDs.removeValue(forKey: id)
        }

        readings = newReadings
        ticks += 1
        if hot != newHot {
            hot = newHot
            published += 1
        }
        sampleGPU(now: now, built: built, usage: &usage)
    }

    private func sampleGPU(now: Double, built: [(Tab, PageView, pid_t)], usage: inout [pid_t: Double]) {
        let privateGPU = built.lazy.compactMap { self.gpuProcessID($0.1) }.first
        let candidate = privateGPU ?? gpuPID
        guard let pid = candidate, let cpu = usage[pid] ?? processCPU(pid) else {
            gpuPID = nil
            gpuSample = nil
            gpu = nil
            return
        }
        gpuPID = pid
        guard let previous = gpuSample else {
            gpuSample = ProcessSample(cpu: cpu, time: now)
            gpu = nil
            return
        }
        let elapsed = max(now - previous.time, 1)
        gpu = max((cpu - previous.cpu) / elapsed * 100, 0)
        gpuSample = ProcessSample(cpu: cpu, time: now)
    }

    /// Shared WebKit process-id lookup (used by Heat, Sleep, PinsAwake, TaskManager).
    func webProcessID(_ web: WKWebView) -> pid_t? {
        privateProcessID(web, selector: "_webProcessIdentifier")
    }

    private func gpuProcessID(_ web: PageView) -> pid_t? {
        privateProcessID(web, selector: "_gpuProcessIdentifier")
            ?? privateProcessID(web.configuration.processPool, selector: "_gpuProcessIdentifier")
    }

    /// Private WebKit selectors are optional implementation details. Checking
    /// `responds(to:)` first makes a future WebKit without them a no-reading
    /// case instead of an exception or a forced web-view build.
    private func privateProcessID(_ object: NSObject, selector name: String) -> pid_t? {
        let selector = NSSelectorFromString(name)
        guard object.responds(to: selector),
              let value = object.value(forKey: name) as? NSNumber else { return nil }
        let pid = value.int32Value
        return pid > 0 ? pid : nil
    }

    /// CPU time a process has used, in nanoseconds (also Fork/TaskManager.swift).
    func processCPU(_ pid: pid_t) -> Double? {
        var info = rusage_info_current()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_CURRENT, $0)
            }
        }
        guard result == 0 else { return nil }
        return nanoseconds(info.ri_user_time &+ info.ri_system_time)
    }

    private func nanoseconds(_ absolute: UInt64) -> Double {
        Double(absolute) * Double(timebase.numer) / Double(timebase.denom)
    }
}
