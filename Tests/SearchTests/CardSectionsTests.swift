import Foundation
import Testing
@testable import Search

// ⌘T's and ⌘K's card in sections (Fork/CardSections.swift, Fork/Launcher.swift,
// Fork/CommandBar.swift): one fixed order — Open Tabs → History → Bookmarks →
// Canvases → Commands → Search — the first row of the first section
// highlighted, and Tab / ⇧Tab jumping a section at a time, round the end.

private func row(_ key: String, _ kind: Suggestion.Kind, _ url: String = "https://example.com/") -> Suggestion {
    Suggestion(key: key, title: "", url: URL(string: url)!, kind: kind)
}

private func titles(_ headings: [Int: String]) -> [String] {
    headings.sorted { $0.key < $1.key }.map(\.value)
}

// MARK: - sections: order, headers, and Tab / ⇧Tab

/// Open Tabs 0–2, History 3–4, Search 5–7.
private let three: [Int: String] = [0: "Open Tabs", 3: "History", 5: "Search"]

@Test("Sections are ordered and headed, and Tab and ⇧Tab jump a section at a time and wrap")
func sectionsAreOrderedHeadedAndJumped() {
    // Laid out in the fixed order whatever order they were found in.
    let found: [CardSection: [String]] = [
        .search: ["search-a", "search-b"], .commands: ["command"], .history: ["history-a", "history-b"],
        .canvases: ["canvas"], .tabs: ["tab-a", "tab-b"], .bookmarks: ["bookmark"],
    ]
    let all = CardSections.lay(sections: found)
    #expect(all.rows == ["tab-a", "tab-b", "history-a", "history-b", "bookmark", "canvas", "command", "search-a", "search-b"])
    #expect(all.headings == [0: "Open Tabs", 2: "History", 4: "Bookmarks", 5: "Canvases", 6: "Commands", 7: "Search"])
    // An empty section draws nothing, not even its heading.
    let sparse = CardSections.lay(sections: [.search: ["search"], .tabs: [], .history: ["history"], .bookmarks: []] as [CardSection: [String]])
    #expect(sparse.rows == ["history", "search"] && sparse.headings == [0: "History", 1: "Search"])
    let none = CardSections.lay(sections: [:] as [CardSection: [String]])
    #expect(none.rows.isEmpty && none.headings.isEmpty)
    // The shelves never sit above Open Tabs or History.
    for shelf in [CardSection.bookmarks, .canvases, .commands] { #expect(shelf > .tabs && shelf > .history && shelf < .search) }
    #expect(CardSection.allCases.map(\.title) == ["Open Tabs", "History", "Bookmarks", "Canvases", "Commands", "Search"])

    // ⌘K ranks everything together; the sections cut it without reordering the rows inside one.
    func section(_ name: String) -> CardSection {
        switch name.first {
        case "t": return .tabs
        case "h": return .history
        case "b": return .bookmarks
        case "c": return .commands
        default: return .search
        }
    }
    let grouped = CardSections.group(["h1", "t1", "s1", "h2", "b1", "t2", "c1", "h3"], by: section)
    #expect(grouped.rows == ["t1", "t2", "h1", "h2", "h3", "b1", "c1", "s1"])
    #expect(titles(grouped.headings) == ["Open Tabs", "History", "Bookmarks", "Commands", "Search"])

    // Each kind of row has its section; an open canvas is an open tab like any other.
    #expect(CardSection.of(row("Tab", .open)) == .tabs)
    #expect(CardSection.of(row("Visited", .visited)) == .history && CardSection.of(row("Known", .known)) == .history)
    #expect(CardSection.of(row("Bookmark", .bookmark)) == .bookmarks)
    #expect(CardSection.of(row("Split View", .command, "copper://command/split")) == .commands)
    #expect(CardSection.of(row("Open Canvas · Plan", .command, "copper://canvas/abc")) == .canvases)
    #expect(CardSection.of(row("Plan", .open, "copper://canvas/abc")) == .tabs)
    #expect(CardSection.of(row("weather", .search, "https://www.google.com/search?q=weather")) == .search)
    // The first row of the first non-empty section is highlighted.
    #expect(CardSections.first(count: 0) == nil && CardSections.first(count: 1) == 0 && CardSections.first(count: 9) == 0)

    // Tab moves to the first row of the next section and wraps; ⇧Tab to the previous one (from inside a section, the one before it, not the top of its own) and wraps.
    for (from, by, to) in [(0, 1, 3), (1, 1, 3), (3, 1, 5), (4, 1, 5), (5, 1, 0), (7, 1, 0),
                           (5, -1, 3), (4, -1, 0), (7, -1, 3), (0, -1, 5), (2, -1, 5)] {
        #expect(CardSections.jump(from: from, by: by, count: 8, headings: three) == to, "from \(from) by \(by)")
    }
    // Nothing highlighted yet.
    #expect(CardSections.jump(from: nil, by: 1, count: 8, headings: three) == 0)
    #expect(CardSections.jump(from: nil, by: -1, count: 8, headings: three) == 5)
    // Sections with no rows are skipped: Bookmarks, Canvases and Commands found nothing, so Tab goes straight from History to Search, and back.
    let skipped = CardSections.lay(sections: [
        .tabs: ["t1"], .history: ["h1", "h2"], .bookmarks: [], .canvases: [], .commands: [], .search: ["s1"],
    ] as [CardSection: [String]])
    #expect(CardSections.starts(count: skipped.rows.count, headings: skipped.headings) == [0, 1, 3])
    #expect(CardSections.jump(from: 1, by: 1, count: skipped.rows.count, headings: skipped.headings) == 3)
    #expect(CardSections.jump(from: 3, by: -1, count: skipped.rows.count, headings: skipped.headings) == 1)
    // No open tabs at all: the card starts at History, and Tab round the end comes back to it.
    let noTabs = CardSections.lay(sections: [.history: ["h1"], .search: ["s1", "s2"]] as [CardSection: [String]])
    #expect(CardSections.jump(from: 1, by: 1, count: noTabs.rows.count, headings: noTabs.headings) == 0)
    // The lead row is a section of its own: ⌘T with an address is "Open github.com", then Open Tabs at 1, Search at 3.
    let lead = [1: "Open Tabs", 3: "Search"]
    #expect(CardSections.starts(count: 5, headings: lead) == [0, 1, 3])
    #expect(CardSections.jump(from: 0, by: 1, count: 5, headings: lead) == 1)
    #expect(CardSections.jump(from: 4, by: 1, count: 5, headings: lead) == 0)
    #expect(CardSections.jump(from: 1, by: -1, count: 5, headings: lead) == 0)
    // One section or none keeps the highlight put; a heading past the end of the rows (a stale one) is not a stop.
    #expect(CardSections.jump(from: 2, by: 1, count: 4, headings: [0: "Open Tabs"]) == 0)
    #expect(CardSections.jump(from: 0, by: -1, count: 4, headings: [0: "Open Tabs"]) == 0)
    #expect(CardSections.jump(from: nil, by: 1, count: 0, headings: [:]) == nil)
    #expect(CardSections.jump(from: 0, by: -1, count: 0, headings: [0: "Open Tabs"]) == nil)
    #expect(CardSections.starts(count: 2, headings: [0: "Open Tabs", 5: "Search"]) == [0])
    // The empty card's Recent Tabs and Recently Closed.
    let recent = CardSections.lay([(title: "Recent Tabs", rows: ["r1", "r2", "r3"]), (title: "Recently Closed", rows: ["c1"])])
    #expect(recent.headings == [0: "Recent Tabs", 3: "Recently Closed"])
    #expect(CardSections.first(count: recent.rows.count) == 0)
    #expect(CardSections.jump(from: 0, by: 1, count: 4, headings: recent.headings) == 3)
    #expect(CardSections.jump(from: 3, by: 1, count: 4, headings: recent.headings) == 0)
}

// MARK: - ⌘T: where the words themselves go

@Test func theLauncherLaysOutLeadSearchTabsAndHistory() throws {
    // A search goes last and Open Tabs come first; Return takes the best open tab, not the search.
    let git = row("Search Google for “git”", .search, "https://www.google.com/search?q=git")
    let laid = Launcher.layout(top: git, [
        .tabs: [row("GitHub", .open, "https://github.com/")],
        .history: [row("Gitea", .visited, "https://gitea.io/")],
        .search: [row("github copilot", .search, "https://www.google.com/search?q=github+copilot")],
    ])
    #expect(laid.rows.map(\.key) == ["GitHub", "Gitea", "Search Google for “git”", "github copilot"])
    #expect(laid.headings == [0: "Open Tabs", 1: "History", 2: "Search"])
    #expect(CardSections.first(count: laid.rows.count).map { laid.rows[$0].kind } == .open)
    // With nothing but the search, Return searches.
    let zzqx = Launcher.layout(top: row("Search Google for “zzqx”", .search, "https://www.google.com/search?q=zzqx"), [:])
    #expect(zzqx.rows.map(\.key) == ["Search Google for “zzqx”"] && zzqx.headings == [0: "Search"])
    #expect(CardSections.first(count: zzqx.rows.count) == 0)
    // With no tabs, history is what Return takes.
    let wiki = Launcher.layout(top: row("Search Google for “wiki”", .search, "https://www.google.com/search?q=wiki"),
                               [.history: [row("Wikipedia", .visited, "https://wikipedia.org/")]])
    #expect(wiki.rows.first?.key == "Wikipedia" && wiki.headings[0] == "History")
    // An address typed in full leads the card, so Return goes there.
    for typed in ["github.com", "localhost:3000", "https://example.com/path", "192.168.1.10:8080"] {
        let url = try #require(Address.url(from: typed), "\(typed) should read as an address")
        let addressed = Launcher.layout(top: row("Open \(typed)", .known, url.absoluteString), [
            .tabs: [row("GitHub", .open, "https://github.com/exowatt")],
            .search: [row("Search Google for “\(typed)”", .search, "https://www.google.com/search?q=x")],
        ])
        #expect(addressed.rows.first?.url == url)
        // The lead row wears no heading; the sections follow in order.
        #expect(addressed.headings[0] == nil && addressed.headings == [1: "Open Tabs", 2: "Search"])
        #expect(CardSections.first(count: addressed.rows.count) == 0)
    }
    // The row says where Return goes, port and all.
    #expect(Launcher.spoken(URL(string: "http://localhost:3000")!) == "localhost:3000")
    #expect(Launcher.spoken(URL(string: "http://localhost:3000/api/x")!) == "localhost:3000/api/x")
    #expect(Launcher.spoken(URL(string: "https://www.github.com/exowatt")!) == "github.com/exowatt")
    // Words are not an address: they are searched.
    #expect(Address.url(from: "weather tomorrow") == nil && Address.url(from: "todo") == nil)
}
