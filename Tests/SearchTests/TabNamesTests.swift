import Foundation
import Testing
@testable import Search

// Fork (tab-names): your own name for a tab (Fork/TabNames.swift) — what a
// typed name becomes, that the tab says it over the page's title, that the
// session keeps it, and the rename's begin / commit / cancel.

@Test("A typed name is one trimmed line; empty or the page's own title follows the page again")
func typedNamesAreCleaned() {
    #expect(TabRenaming.clean("  Inbox  ", title: "Gmail") == "Inbox")
    #expect(TabRenaming.clean("two\nlines", title: "Gmail") == "two lines")
    #expect(TabRenaming.clean("", title: "Gmail") == nil)
    #expect(TabRenaming.clean("   \n ", title: "Gmail") == nil)
    #expect(TabRenaming.clean("Gmail", title: "Gmail") == nil)
    #expect(TabRenaming.clean(String(repeating: "x", count: 500), title: "")?.count == 200)
}

@MainActor
@Test("A named tab says its name over the page's title, and goes back when the name is cleared")
func namedTabLabel() {
    let tab = Tab()
    tab.restore(url: URL(string: "https://example.com/a")!, title: "Example Domain", adoptIcon: false)
    #expect(tab.label == "Example Domain")
    TabRenaming.shared.apply("Docs", to: tab)
    #expect(tab.customName == "Docs" && tab.label == "Docs")
    TabRenaming.shared.apply("", to: tab)
    #expect(tab.customName == nil && tab.label == "Example Domain")
    TabRenaming.shared.apply("Example Domain", to: tab)
    #expect(tab.customName == nil)
}

@MainActor
@Test("The session keeps the name, and a file without one reads as before")
func sessionKeepsTheName() throws {
    let tab = Tab()
    tab.restore(url: URL(string: "https://example.com/b")!, title: "Example", adoptIcon: false)
    tab.customName = "Mine"
    let entry = try #require(Session.Entry(tab))
    #expect(entry.name == "Mine" && entry.title == "Example")
    let data = try JSONEncoder().encode(entry)
    let back = try JSONDecoder().decode(Session.Entry.self, from: data)
    #expect(back.name == "Mine")
    let old = try JSONDecoder().decode(Session.Entry.self, from: Data(#"{"url":"https://example.com/","title":"T"}"#.utf8))
    #expect(old.name == nil)
    tab.customName = nil
    #expect(Session.Entry(tab)?.name == nil)
}
