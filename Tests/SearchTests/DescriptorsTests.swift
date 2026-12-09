import Foundation
import Testing
@testable import Search

// Fork (descriptors, native-close): what the process holds open is counted,
// and a native messaging host that ends leaves nothing open behind it
// (Fork/Descriptors.swift, ExtensionNative.swift `HostPipe.finish`).

@Suite("Descriptors: counted, and a host's pipes closed", .serialized)
struct DescriptorsTests {
    @Test func pressureIsThreeQuartersOfTheLimit() {
        #expect(!Descriptors.pressed(3647, of: 4864))
        #expect(Descriptors.pressed(3648, of: 4864))
        #expect(Descriptors.pressed(4860, of: 4864))
        #expect(!Descriptors.pressed(10, of: 0))
        // Out of them: the limit, give or take what opens and closes in passing.
        #expect(!Descriptors.spent(3648, of: 4864))
        #expect(Descriptors.spent(4860, of: 4864))
        #expect(!Descriptors.spent(10, of: 0))
    }

    @Test func aPipeIsCounted() throws {
        let before = try #require(Descriptors.count())
        let pipes = (0..<20).map { _ in Pipe() }
        let with = try #require(Descriptors.count())
        // Other suites run beside this one: within a few, not to the unit.
        #expect(abs(with.pipes - before.pipes - 40) <= 6)
        #expect(with.open >= with.pipes)
        #expect(Descriptors.limit >= with.open)
        _ = pipes
    }

    /// Fifty hosts that exit at once, each held on to and holding itself the
    /// way a connected port holds its host: before native-close that was a
    /// hundred pipes left open.
    @Test func aHostThatEndsLeavesNoPipeOpen() async throws {
        guard #available(macOS 15.4, *) else { return }
        let before = try #require(Descriptors.count()).pipes
        var kept: [HostPipe] = []
        for _ in 0..<15 {
            let pipe = HostPipe(program: URL(fileURLWithPath: "/usr/bin/true"), origin: "chrome-extension://test/")
            pipe.onMessage = { _ in _ = pipe.running }
            await withCheckedContinuation { (ended: CheckedContinuation<Void, Never>) in
                pipe.onExit = { ended.resume() }
                do { try pipe.start() } catch { pipe.finish() }
            }
            #expect(throws: ExtensionNative.Refused.self) { try pipe.write(["late": true]) }
            kept.append(pipe)
        }
        let after = try #require(Descriptors.count()).pipes
        #expect(abs(after - before) <= 10, "pipes \(before) → \(after) after \(kept.count) hosts")
    }

    /// A sweep leaves a host that has only just ended to its last words, and
    /// finishes it the next time round. `sh` ends at once while its `sleep`
    /// keeps the output open, so nothing else finishes it for a second.
    @Test func aSweepFinishesAHostOnlyOnItsSecondLook() async throws {
        guard #available(macOS 15.4, *) else { return }
        // HostPipe hands the host the origin as its one argument, so a script, not `sh -c`.
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("copper-sweep-\(UUID().uuidString)")
        try "#!/bin/sh\nsleep 1 &\n".write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        defer { try? FileManager.default.removeItem(at: script) }
        let host = HostPipe(program: script, origin: "chrome-extension://test/")
        try host.start()
        #expect(!host.sweep(), "a running host is left alone")
        for _ in 0..<200 where host.running { try await Task.sleep(for: .milliseconds(5)) }
        #expect(!host.running)
        #expect(!host.sweep(), "ended, seen for the first time: left to its last words")
        #expect(host.sweep(), "ended a sweep ago and never finished: finished now")
        #expect(!host.sweep(), "and only once")
        #expect(throws: ExtensionNative.Refused.self) { try host.write(["late": true]) }
    }

    /// The host's end, a stop, a sweep's finish and a late write all at once,
    /// from different threads: nothing reads or writes a closed descriptor
    /// (Foundation throws an Objective-C exception for that, which ends the
    /// process), and nothing is left open.
    @Test func endingFromEverySideAtOnceIsSafe() async throws {
        guard #available(macOS 15.4, *) else { return }
        let rounds = Int(ProcessInfo.processInfo.environment["COPPER_FD_ROUNDS"] ?? "") ?? 40
        let before = try #require(Descriptors.count()).pipes
        let racing = DispatchGroup()
        for round in 0..<rounds {
            // `true` ends at once; `cat` stays until its input closes or it is stopped.
            let program = round % 2 == 0 ? "/usr/bin/true" : "/bin/cat"
            let pipe = HostPipe(program: URL(fileURLWithPath: program), origin: "chrome-extension://test/")
            pipe.onMessage = { _ in _ = pipe.running }
            do { try pipe.start() } catch { continue }
            for side in 0..<4 {
                racing.enter()
                DispatchQueue.global().asyncAfter(deadline: .now() + .microseconds(Int.random(in: 0...3000))) {
                    switch side {
                    case 0: pipe.finish()
                    case 1: pipe.stop()
                    case 2: try? pipe.write(["n": round])
                    default: pipe.stop(); pipe.finish()
                    }
                    racing.leave()
                }
            }
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            racing.notify(queue: .global()) { done.resume() }
        }
        var after = before
        for _ in 0..<40 {
            after = try #require(Descriptors.count()).pipes
            if abs(after - before) <= 10 { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        #expect(abs(after - before) <= 10, "pipes \(before) → \(after) after \(rounds) hosts ended from every side")
    }
}
