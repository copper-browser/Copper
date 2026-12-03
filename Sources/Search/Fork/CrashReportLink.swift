import Foundation

// Settings › About › Diagnostics › Report This Crash: Send Feedback's GitHub
// new-issue page (Fork/Feedback.swift) with the crash filled in, for the
// person to read, edit and submit — or not. Nothing is sent by Copper itself. The issue is public,
// so the trail's sites and the home folder are taken out first.

enum CrashReportLink {
    /// Measured 2026-12-03: signed out, GitHub sends issues/new to its login
    /// page with the address in `return_to` (each % again as %25) and drops
    /// it there past about 3,900 characters of a fully encoded address (a
    /// 500 or a bare login page); 414 from about 8 KB signed in.
    static let limit = 3800

    /// The address to open for one crash, at most `limit` characters long.
    static func url(for entry: Crashes.Entry, n: Int = 1, of count: Int = 1, home: String = NSHomeDirectory(),
                    limit: Int = limit) -> URL {
        // A run with no report (killed, force-quit) names no macOS: this Mac's, said so.
        let now = "macOS \(Feedback.macOS(ProcessInfo.processInfo.operatingSystemVersion)) (this Mac now)"
        var clean = entry
        clean.trail = entry.trail?.map(withoutSites)
        let report = Crashes.text(clean, n: n, of: count).replacingOccurrences(of: home, with: "~")
            // The frames' column padding: three characters a space once encoded.
            .replacingOccurrences(of: " {3,}", with: "  ", options: .regularExpression)
        return url(title: "Crash: \(entry.headline.prefix(100)) (Copper \(entry.version ?? "unknown"))",
                   version: entry.version, macOS: entry.os ?? now, report: report, limit: limit)
    }

    /// The address with `report` cut until it fits: the oldest breadcrumbs go
    /// first (the lines nearest the crash matter most), then the report's end.
    static func url(title: String, version: String?, macOS: String?, report: String, limit: Int = limit) -> URL {
        let lines = report.components(separatedBy: "\n")
        let crumbs = (lines.firstIndex { $0.hasPrefix("Breadcrumbs") } ?? lines.count) + 1
        func address(_ text: String, cut: Bool) -> String {
            let note = cut ? "\n… cut to fit. Copy Report in Settings › About has all of it." : ""
            let body = """
            **Copper version:** \(version ?? "unknown")
            **macOS:** \(macOS ?? "unknown")

            **What were you doing when it crashed?**


            **Crash report** (from Settings › About; read it before you submit, the issue is public):

            ```
            \(text)\(note)
            ```
            """
            return Feedback.newIssue + "?title=" + encode(title) + "&body=" + encode(body)
        }
        func cut(_ dropped: Int) -> String {
            var kept = lines
            if dropped > 0 { kept.replaceSubrange(crumbs..<crumbs + dropped, with: ["  … \(dropped) older left out"]) }
            return kept.joined(separator: "\n")
        }
        var dropped = 0
        while address(cut(dropped), cut: dropped > 0).count > limit, crumbs + dropped < lines.count { dropped += 1 }
        let text = cut(dropped)
        var result = address(text, cut: dropped > 0)
        // Still too long without any breadcrumbs: the longest prefix that fits.
        if result.count > limit {
            var low = 0, high = text.count
            while low < high {
                let mid = (low + high + 1) / 2
                if address(String(text.prefix(mid)), cut: true).count <= limit { low = mid } else { high = mid - 1 }
            }
            result = address(String(text.prefix(low)), cut: true)
        }
        // Only unreserved characters and %XX are left, so this always parses.
        return URL(string: result) ?? URL(string: Feedback.newIssue)!
    }

    /// Every character but RFC 3986's unreserved ones as %XX — `+`, `&`, `=`
    /// and `#` included, which a query would otherwise read as syntax.
    static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    /// A breadcrumb with every site name (`host=mail.google.com`) as `[site]`.
    static func withoutSites(_ line: String) -> String {
        line.replacingOccurrences(of: #"=(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}(?=\s|$)"#, with: "=[site]", options: .regularExpression)
    }
}
