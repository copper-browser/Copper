import Foundation
import Testing
@testable import Search

// Several clouds (Fork/Cloud/Clouds.swift): what a cloud's document says when
// some of its spaces live elsewhere on this Mac. Each of these is a way a
// space, or a pin, could be lost between two clouds.

private let home = Space(name: "Home"), work = Space(name: "Work"), play = Space(name: "Play")

private func tab(_ space: Space, _ host: String, pinned: Bool = false, in folder: UUID? = nil) -> CloudDocs.KeptTab {
    let url = "https://\(host)/"
    return .init(key: "\(space.id.uuidString.lowercased())|\(pinned ? "pin" : "saved")|\(host)|\(url)", space: space.id, url: url, title: host,
                 pinned: pinned, pin: pinned ? "P" : nil, group: folder)
}

private let filed = CloudDocs.Folder(id: UUID(), name: "Docs", hue: nil, space: work.id, slot: nil)

/// A cloud holding three spaces, a folder in one of them, and a pin filed under the first.
private let full = CloudDocs.Spaces(spaces: [home, work, play],
                                    tabs: [tab(home, "pin.example", pinned: true), tab(home, "h.example"), tab(work, "w.example", in: filed.id), tab(play, "p.example")].sorted { $0.key < $1.key },
                                    groups: [filed])

private func only(_ spaces: [Space], pins: Bool = true) -> CloudDocs.Spaces {
    let ids = Set(spaces.map(\.id))
    return .init(spaces: spaces, tabs: full.tabs.filter { $0.pinned ? pins : ids.contains($0.space) }, groups: ids.contains(work.id) ? [filed] : [])
}

@Suite("Several clouds: one document's share of this Mac")
struct CloudsTests {
    @Test func aSpaceThatLivesElsewhereGoesBackAsItWas() {
        let scope = CloudScope(mine: [home.id, play.id], others: [work.id], pins: true)
        #expect(scope.sent(only([home, play]), base: full, keys: [], folders: []) == full)
        // Editing it here, on its own cloud, says nothing to this one.
        #expect(scope.sent(only([home, play]), base: full, keys: [tab(work, "w.example").key], folders: []) == full)
    }

    @Test func aSpaceLeavesOnlyOnceItIsSafeOnTheOther() {
        let scope = CloudScope(mine: [home.id, play.id], others: [work.id], released: [work.id], pins: true)
        let out = scope.sent(only([home, play]), base: full, keys: [], folders: [])
        #expect(out == only([home, play]))
        // Its folder goes with it, and what went by hand is no loss to brake on.
        #expect(CloudMerge.losses(from: scope.received(full), to: scope.received(out)) == CloudMerge.Losses())
    }

    @Test func aSecondCloudsPinsAreLeftAlone() {
        let scope = CloudScope(mine: [home.id, work.id, play.id], others: [], pins: false)
        #expect(scope.sent(only([home, work, play], pins: false), base: full, keys: [], folders: []) == full)
        #expect(scope.received(full).tabs.allSatisfy { !$0.pinned })
    }

    @Test func pinsOutliveTheSpaceTheyAreFiledUnder() {
        // Home, which the pin is filed under, moves away.
        let scope = CloudScope(mine: [work.id, play.id], others: [home.id], released: [home.id], pins: false)
        let out = scope.sent(only([work, play], pins: false), base: full, keys: [], folders: [])
        #expect(out.spaces.map(\.id) == [work.id, play.id])
        #expect(out.tabs.first(where: \.pinned)?.space == work.id)
        // Keyed anew by another Copper, a pin is not a loss.
        var rekeyed = full
        rekeyed.tabs = full.tabs.filter { !$0.pinned } + [tab(work, "pin.example", pinned: true)]
        #expect(CloudMerge.losses(from: full, to: rekeyed).removed.isEmpty)
    }

    @Test func aCloudNeverGetsADocumentWithoutSpaces() {
        let scope = CloudScope(mine: [], others: [home.id, work.id, play.id], released: [home.id, work.id, play.id], pins: false)
        #expect(scope.sent(.init(spaces: [], tabs: [], groups: []), base: full, keys: [], folders: []) == full)
    }

    @Test func onlyThisCloudsSpacesArrive() {
        let got = CloudScope(mine: [home.id], others: [work.id], pins: true).received(full)
        #expect(got == only([home, play]))
    }

    @Test func oneCloudsOrderNeverMovesAnothersSpaces() {
        let mine = Space(name: "Mine")
        #expect(CloudScope.seated([play, home], among: [home, mine, play], keeping: [mine.id]) == [play, mine, home])
        #expect(CloudScope.seated([home, play, work], among: [home, mine], keeping: [mine.id]) == [home, mine, play, work])
    }

    @Test func aSpaceJustMovedHereWinsOverAnOldCopyOfIt() {
        // The cloud still has Work from before: a tab deleted since, another filed.
        var old = full
        old.tabs = (full.tabs + [tab(work, "gone.example")]).sorted { $0.key < $1.key }
        var live = only([home, work, play])
        live.tabs = live.tabs.map { t in var t = t; if t.space == work.id { t.group = nil }; return t }
        live.groups = []
        let scope = CloudScope(mine: [home.id, work.id, play.id], others: [], fresh: [work.id], pins: true)
        let out = scope.sent(live, base: old, keys: [], folders: [])
        #expect(out.tabs == live.tabs)
        #expect(out.groups == [])
        // Asked for by the move: nothing for the brake. In another space it still counts.
        #expect(CloudMerge.losses(from: scope.atStake(old), to: scope.atStake(out)) == CloudMerge.Losses())
        #expect(CloudMerge.losses(from: scope.atStake(old), to: scope.atStake(only([work, home]))).removed == [tab(play, "p.example").key])
    }
}
