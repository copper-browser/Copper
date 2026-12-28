import AppKit
import Foundation
import Testing
@testable import Search

// Saved tabs, Arc's way (Fork/Sections.swift, Fork/SavedDrop.swift): a close
// puts a Saved row down and only its cross takes it out — in the session, in
// Copper Cloud's kept-tabs document, and in Reopen Closed Tab — and where a
// row dragged over the column would land.

// MARK: - where a drop lands

/// Saved as the column lays it out, in the column's own space: the space's
/// name, two loose rows, an open folder of two, the hairline, New Tab, Today.
private let a = UUID(), b = UUID(), c = UUID(), d = UUID(), work = UUID()

private func line(_ kind: SavedDrop.Line.Kind, _ top: CGFloat, depth: Int = 0, group: UUID? = nil) -> SavedDrop.Line {
    SavedDrop.Line(kind: kind, top: top, bottom: top + 37, depth: depth, group: group)
}

private let saved = SavedDrop.Layout(
    lines: [
        line(.tab(a), 34),
        line(.tab(b), 75),
        line(.folder(work, collapsed: false), 116),
        line(.tab(c), 157, depth: 1, group: work),
        line(.tab(d), 198, depth: 1, group: work),
    ],
    top: 32, bottom: 235, seamTop: 260, seamBottom: 297
)

private func spot(_ target: SavedDrop.Target?) -> SavedDrop.Spot? {
    if case .saved(let spot)? = target { return spot }
    return nil
}

// MARK: - closing against removing

/// A tab draws its mark from the app's appearance: the test process needs
/// an NSApplication for that, as the app has.
@MainActor
private func newTab() -> Tab {
    _ = NSApplication.shared
    return Tab()
}

@MainActor
private func restored(_ url: String, saved on: Bool) -> Tab {
    let tab = newTab()
    tab.restore(url: URL(string: url)!, title: "Title of \(url)")
    Sections.shared.restore(tab, saved: on, seen: nil)
    return tab
}

@MainActor
@Suite("Saved tabs: where a drop lands, close against removing")
struct SavedTabsTests {
    let pin = UUID(), t1 = UUID(), t2 = UUID()

    /// Saved rows only, for a row moved inside Saved.
    let ownRow: [(id: Tab.ID, pinned: Bool, saved: Bool)] = [(a, false, true), (b, false, true), (c, false, true), (d, false, true)]

    /// A favourite, the four Saved rows, then two Today rows.
    var row: [(id: Tab.ID, pinned: Bool, saved: Bool)] {
        [(pin, true, false), (a, false, true), (b, false, true), (c, false, true), (d, false, true), (t1, false, false), (t2, false, false)]
    }

    func inWork(_ id: Tab.ID, _ group: UUID) -> Bool { group == work && (id == c || id == d) }

    @Test func aDropLandsAtTheSeamBetweenRowsInAndOutOfFoldersAndOnShutOrEmptySaved() {
        #expect(SavedDrop.target(y: 320, from: .today, in: saved) == nil)
        #expect(SavedDrop.target(y: 298, from: .today, in: saved) == nil)
        // The anchors: a short drag past the seam lands at the end of Saved; between rows the line is
        // in the gap; above the first row is the top of Saved; a folder's top edge, its middle and its
        // first row are three places; the last row of a folder and below it are two; inside Saved a row lands at the gap as a Today row does.
        let anchors: [(CGFloat, SavedDrop.Block, SavedDrop.Anchor)] = [
            (290, .today, .end), (250, .today, .end),
            (40, .today, .before(a)), (60, .today, .before(b)), (80, .today, .before(b)), (10, .today, .before(a)),
            (118, .today, .beforeFolder(work)), (134, .today, .into(work)), (150, .today, .before(c)),
            (225, .today, .after(d)), (240, .today, .end),
            (200, .saved, .before(d)), (238, .saved, .end), (270, .saved, .end),
        ]
        for (y, from, anchor) in anchors { #expect(spot(SavedDrop.target(y: y, from: from, in: saved))?.anchor == anchor, "y \(y) from \(from)") }
        // And the folder and depth each lands in (nil: not checked).
        let places: [(CGFloat, UUID?, Int?)] = [(290, nil, 0), (118, nil, nil), (134, work, 1), (150, work, 1), (225, work, 1), (240, nil, nil)]
        for (y, group, depth) in places {
            let landed = spot(SavedDrop.target(y: y, from: .today, in: saved))
            #expect(landed?.group == group, "y \(y)")
            if let depth { #expect(landed?.depth == depth, "y \(y)") }
        }
        // The line sits in the gap, half way between the two rows.
        #expect(spot(SavedDrop.target(y: 80, from: .today, in: saved))?.y == 73)

        var shut = saved
        shut.lines = [line(.tab(a), 34), line(.folder(work, collapsed: true), 75)]
        shut.bottom = 112
        for (y, anchor) in [(108, SavedDrop.Anchor.into(work)), (92, .into(work)), (77, .beforeFolder(work))] {
            #expect(spot(SavedDrop.target(y: CGFloat(y), from: .today, in: shut))?.anchor == anchor, "shut y \(y)")
        }

        let empty = SavedDrop.Layout(lines: [], top: 52, bottom: 52, seamTop: 90, seamBottom: 127)
        let slot = spot(SavedDrop.target(y: 100, from: .today, in: empty))
        #expect(slot?.anchor == .end && slot?.y == 52)
        #expect(SavedDrop.target(y: 140, from: .today, in: empty) == nil)

        #expect(SavedDrop.target(y: 280, from: .saved, in: saved) == .today(y: 299))
        #expect(SavedDrop.target(y: 400, from: .saved, in: saved) == .today(y: 299))
    }

    @Test func aRowMovedInsideSavedLeavesAFolderOrStaysPutAndTheDropIndexCountsItOutOfItsOwnPlace() {
        // d, the folder's last row, dragged a little down past its own line; c dragged up above the folder's line: both out.
        #expect(spot(SavedDrop.target(y: 240, from: .saved, in: saved))?.anchor == .end)
        #expect(spot(SavedDrop.target(y: 240, from: .saved, in: saved))?.group == nil)
        #expect(spot(SavedDrop.target(y: 118, from: .saved, in: saved))?.anchor == .beforeFolder(work))
        #expect(spot(SavedDrop.target(y: 118, from: .saved, in: saved))?.group == nil)
        // d over its own line, either half; c's lower half is the gap above d (the same place); a over b's lower half moves.
        let stays: [(CGFloat, Tab.ID, UUID?, Bool)] = [(240, d, work, false), (118, c, work, false),
                                                       (205, d, work, true), (225, d, work, true), (185, c, work, true), (105, a, nil, false)]
        for (y, moving, group, expected) in stays {
            let landed = spot(SavedDrop.target(y: y, from: .saved, in: saved))
            #expect(landed.map { SavedDrop.stays($0, moving: moving, in: group, row: ownRow, inFolder: inWork) } == expected, "y \(y)")
        }
        // A Today row (t1, t2) and a Saved row (a, b) dropped by anchor: the index counts the row out of its own place.
        let indexes: [(SavedDrop.Anchor, Tab.ID, Int)] = [(.before(b), t2, 2), (.after(d), t2, 5), (.end, t2, 5), (.into(work), t2, 3),
                                                          (.beforeFolder(work), t2, 3), (.before(a), t1, 1), (.end, a, 4), (.before(a), b, 1)]
        for (anchor, moving, index) in indexes {
            #expect(SavedDrop.index(for: anchor, moving: moving, row: row, inFolder: inWork) == index, "\(anchor)")
        }
    }

    @Test func aCloseOnlyPutsDownASavedRowOnAPageAndItStaysKept() throws {
        let sections = Sections.shared
        #expect(sections.putsDown(restored("https://example.com/kept", saved: true)))
        #expect(!sections.putsDown(restored("https://example.com/today", saved: false)))
        let favourite = restored("https://example.com/pin", saved: true)
        favourite.pin = "P"
        #expect(!sections.putsDown(favourite))
        let blank = newTab()
        sections.restore(blank, saved: true, seen: nil)
        #expect(!sections.putsDown(blank))

        let tab = restored("https://example.com/put-down", saved: true)
        tab.rest()
        #expect(tab.asleep)
        #expect(sections.isSaved(tab))
        let entry = try #require(Session.Entry(tab))
        #expect(entry.url == "https://example.com/put-down")
        #expect(entry.title == "Title of https://example.com/put-down")
        // The flag Spaces.shape writes for it, and back.
        var written = entry
        written.saved = sections.isSaved(tab)
        let read = try JSONDecoder().decode(Session.Entry.self, from: JSONEncoder().encode(written))
        #expect(read.saved == true)
        #expect(CloudApply.keptURL(of: tab, saved: sections.isSaved(tab))?.absoluteString == "https://example.com/put-down")
        // Today's rows were never kept; a favourite always is.
        #expect(CloudApply.keptURL(of: restored("https://example.com/loose", saved: false), saved: false) == nil)
        let kept = restored("https://example.com/favourite", saved: false)
        kept.pin = "F"
        #expect(CloudApply.keptURL(of: kept, saved: false) != nil)
    }

    @Test func aFileOnThisMacIsKeptInTheSessionAndNeverSynced() {
        let tab = restored("file:///Users/me/notes.html", saved: true)
        #expect(Session.Entry(tab)?.url == "file:///Users/me/notes.html")
        #expect(CloudApply.keptURL(of: tab, saved: true) == nil)
        #expect(Session.Entry(restored("about:blank", saved: true)) == nil)
    }

    @Test func theCrossRemovesAndTheCloudMergeKeepsOnePinPerSiteAndTheAccountsExtra() {
        let home = Space(name: "Home")
        func keep(_ name: String) -> CloudDocs.KeptTab {
            CloudDocs.KeptTab(key: "\(home.id.uuidString.lowercased())|saved|example.com|\(name)", space: home.id,
                              url: "https://example.com/\(name)", title: name, pinned: false, pin: nil)
        }
        let base = CloudDocs.Spaces(spaces: [home], tabs: [keep("closed"), keep("crossed")])
        // ⌘W on "closed": the row is still kept, so this Mac's document is unchanged.
        #expect(CloudMerge.spaces(base: base, local: base, server: base).tabs.map(\.key) == base.tabs.map(\.key))
        // The cross on "crossed": gone from this Mac's document, and so from the merge.
        let crossed = CloudDocs.Spaces(spaces: [home], tabs: [keep("closed")])
        #expect(CloudMerge.spaces(base: base, local: crossed, server: base).tabs.map(\.key) == [keep("closed").key])

        let casual = Space(name: "Casual"), job = Space(name: "Work")
        func pinned(_ space: Space, _ url: String, _ n: String = "") -> CloudDocs.KeptTab {
            let host = URL(string: url)?.host() ?? ""
            return CloudDocs.KeptTab(key: "\(space.id.uuidString.lowercased())|pin|\(host)|\(url)\(n)", space: space.id,
                                     url: url, title: host, pinned: true, pin: "X")
        }
        let loose = CloudDocs.KeptTab(key: "\(casual.id.uuidString.lowercased())|saved|x.com|https://x.com/a", space: casual.id,
                                      url: "https://x.com/a", title: "a", pinned: false, pin: nil)
        let x = pinned(casual, "https://x.com/home"), y = pinned(casual, "https://www.youtube.com/watch?v=1")
        let tabs = [pinned(job, "https://x.com/home"), x, pinned(casual, "https://x.com/home", "#2"), y,
                    pinned(casual, "https://www.youtube.com/watch?v=1", "#3"), loose]
        let folded = CloudMerge.onePinPerSite(tabs)
        let low = [x, pinned(job, "https://x.com/home")].map(\.key).min()!
        #expect(folded.filter(\.pinned).count == 2)
        #expect(folded.contains { $0.key == low })
        #expect(folded.contains { $0.key == y.key })
        #expect(folded.contains(loose)) // a Saved row on a pinned site stays
        // The merge folds too, whatever either side sent.
        let doc = CloudDocs.Spaces(spaces: [casual, job], tabs: tabs)
        #expect(CloudMerge.spaces(base: nil, local: doc, server: doc).tabs.filter(\.pinned).count == 2)

        let folder = UUID()
        func orgPin(_ prefix: String, _ url: String, group: UUID? = nil) -> CloudDocs.KeptTab {
            CloudDocs.KeptTab(key: "\(prefix)|pin|example.org|\(url)", space: home.id, url: url, title: "e", pinned: true, pin: "E", group: group)
        }
        let shared = orgPin("f", "https://example.org/p"), filed = orgPin("f", "https://example.org/a", group: folder)
        let server = CloudDocs.Spaces(spaces: [home], tabs: [shared], extra: [filed])
        // The joining copy's key sorts first (another first space), unfiled.
        let joining = CloudDocs.Spaces(spaces: [home], tabs: [orgPin("0", "https://example.org/p")], extra: [orgPin("0", "https://example.org/a")])
        let merged = CloudMerge.spaces(base: nil, local: joining, server: server)
        #expect(merged.tabs.filter(\.pinned).map(\.key) == [shared.key])
        #expect(merged.extra == [filed])
    }

    @Test func strayPinsComeBack() {
        func entry(_ url: String, _ pin: String?) -> Session.Entry { Session.Entry(url: url, title: url, pin: pin) }
        let github = entry("https://github.com/", "G")
        let rows = [github, entry("https://mail.google.com/mail/u/0/#inbox", "M"),
                    entry("https://mail.google.com/mail/u/0/#sent", "M"), entry("https://example.com/", nil)]
        // github.com is the rows' copy of `pins`; #inbox and #sent are one
        // pin (pinKey drops the fragment); example.com is no pin at all.
        let shape = Session.Shape(tabs: rows, active: 0, pins: [github])
        #expect(Spaces.strayPins(shape).map(\.entry.url) == ["https://mail.google.com/mail/u/0/#inbox"])
        #expect(Spaces.strayPins(Session.Shape(tabs: rows, active: 0, pins: [])).map(\.entry.url)
            == ["https://github.com/", "https://mail.google.com/mail/u/0/#inbox"])
    }

    @Test func reopenClosedTabBringsASavedRowBackButNotATodayRow() {
        let sections = Sections.shared
        let folder = Groups.shared.create(named: "Reopen test \(UUID().uuidString.prefix(6))", hue: nil)
        defer { Groups.shared.dissolve(folder.id) }
        let ghost = UUID()
        sections.remember(.init(group: folder.id), for: ghost, keeping: [ghost])
        #expect(sections.removedPlace(ghost) == .init(group: folder.id))
        let back = newTab()
        back.restore(url: URL(string: "https://example.com/back")!, title: "Back")
        sections.reopened(ghost, as: back)
        #expect(sections.isSaved(back))
        #expect(Groups.shared.membership[back.id] == folder.id)
        // Used once: the same entry again changes nothing.
        #expect(sections.removedPlace(ghost) == nil)
        // An entry the browser no longer lists is let go.
        let old = UUID(), new = UUID()
        sections.remember(.init(group: nil), for: old, keeping: [old])
        sections.remember(.init(group: nil), for: new, keeping: [new])
        #expect(sections.removedPlace(old) == nil)
        #expect(sections.removedPlace(new) != nil)

        let tab = newTab()
        tab.restore(url: URL(string: "https://example.com/today-back")!, title: "Today")
        sections.reopened(UUID(), as: tab)
        #expect(!sections.isSaved(tab))
    }
}
