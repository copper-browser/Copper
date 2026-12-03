import Foundation
import Testing
@testable import Search

// Report This Crash's address (Fork/CrashReportLink.swift): GitHub's new-issue
// page, encoded so nothing in a report reads as query syntax, cut to fit
// under GitHub's URL limit, with the trail's sites and the home folder out.

private func entry(trail: Int, reason: String? = nil) -> Crashes.Entry {
    var crash = Crashes.Entry(id: "t", kind: .report, time: Date(timeIntervalSince1970: 1_790_000_000))
    crash.version = "1.0.20261203.131"
    crash.os = "macOS 27.1 (27B5)"
    crash.exception = "EXC_BAD_ACCESS"
    crash.signal = "SIGSEGV"
    crash.reason = reason
    crash.file = "Copper-2026-12-03-101010.ips"
    crash.trail = (0..<trail).map { "2026-12-03T10:00:\(String(format: "%02d", $0 % 60)).000Z 42 webcontent-gone host=mail.google.com front=no n=\($0)" }
    return crash
}

private func query(_ url: URL) -> [String: String] {
    let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
    return Dictionary(items.map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
}

@Suite struct CrashReportLinkTests {
    @Test func opensANewIssueOnCoppersRepo() {
        let url = CrashReportLink.url(for: entry(trail: 3), home: "/Users/someone")
        #expect(url.absoluteString.hasPrefix("https://github.com/copper-browser/Copper/issues/new?title="))
        let items = query(url)
        #expect(items["title"] == "Crash: EXC_BAD_ACCESS (SIGSEGV) (Copper 1.0.20261203.131)")
        let body = items["body"] ?? ""
        #expect(body.contains("**Copper version:** 1.0.20261203.131"))
        #expect(body.contains("**macOS:** macOS 27.1 (27B5)"))
        #expect(body.contains("EXC_BAD_ACCESS (SIGSEGV)"))
        #expect(body.contains("n=2"))
        #expect(!body.contains("cut to fit"))
    }

    @Test func querySyntaxInAReportStaysText() {
        let reason = "a+b & c=d #e %41 ü 🚀"
        let url = CrashReportLink.url(title: "t", version: "v", macOS: "m", report: reason)
        let raw = url.absoluteString
        // Only two parameters, and no literal + (a space to GitHub) or # (a fragment).
        #expect(raw.components(separatedBy: "&").count == 2)
        #expect(!raw.contains("+") && !raw.contains("#"))
        #expect(query(url)["body"]?.contains(reason) == true)
        #expect(CrashReportLink.encode("a+b&c=d #") == "a%2Bb%26c%3Dd%20%23")
    }

    @Test func aLongTrailIsCutOldestFirstToFit() {
        let url = CrashReportLink.url(for: entry(trail: 2000))
        #expect(url.absoluteString.count <= CrashReportLink.limit)
        let body = query(url)["body"] ?? ""
        #expect(body.contains("n=1999"))     // the line nearest the crash stays
        #expect(!body.contains("n=0 "))      // the oldest went
        #expect(body.contains("older left out"))
        #expect(body.contains("cut to fit"))
        #expect(body.contains("EXC_BAD_ACCESS"))
    }

    @Test func aHugeReportWithNoTrailIsCutToo() {
        let url = CrashReportLink.url(for: entry(trail: 0, reason: String(repeating: "ü&", count: 9000)), limit: 3000)
        #expect(url.absoluteString.count <= 3000)
        #expect(query(url)["body"]?.contains("cut to fit") == true)
    }

    @Test func sitesAndTheHomeFolderStayOut() {
        let body = query(CrashReportLink.url(for: entry(trail: 2)))["body"] ?? ""
        #expect(!body.contains("mail.google.com"))
        #expect(body.contains("Report: "))
        #expect(!body.contains(NSHomeDirectory() + "/"))
        #expect(body.contains("host=[site] front=no"))
        #expect(CrashReportLink.withoutSites("x launch version=1.0.2026 macos=27.0.0 class=Failure") == "x launch version=1.0.2026 macos=27.0.0 class=Failure")
        #expect(CrashReportLink.withoutSites("x space-warm cooled=a.b-c.co.uk") == "x space-warm cooled=[site]")
    }
}
