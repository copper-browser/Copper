import Foundation
import Testing
@testable import Search

// Copper Cloud's spaces document only says what this Mac changed by hand
// (CloudMerge.intended), and the brake holds a publish or an apply that
// takes too much away at once (CloudMerge.losses). The incident they answer:
// 2026-10-28, a device whose live state had no folders "won" the merge and
// unfiled all 36 of the Exowatt space's Saved tabs on every Mac.

private let exowatt = Space(name: "Exowatt")
private let apps = CloudDocs.Folder(id: UUID(), name: "Exowatt › Apps", hue: nil, space: exowatt.id, slot: nil)
private let docs = CloudDocs.Folder(id: UUID(), name: "Exowatt › Docs & HR", hue: nil, space: exowatt.id, slot: nil)
private let tools = CloudDocs.Folder(id: UUID(), name: "Exowatt › Tools", hue: nil, space: exowatt.id, slot: nil)

private func kept(_ n: Int, in folder: UUID?) -> CloudDocs.KeptTab {
    let url = "https://site\(n).exowatt.com/"
    return CloudDocs.KeptTab(key: "\(exowatt.id.uuidString.lowercased())|saved|site\(n).exowatt.com|\(url)",
                             space: exowatt.id, url: url, title: "Site \(n)", pinned: false, pin: nil, group: folder)
}

/// 36 Saved tabs, twelve in each folder — the document every Mac had.
private let filed: CloudDocs.Spaces = {
    let folders = [apps, docs, tools]
    let tabs = (0..<36).map { kept($0, in: folders[$0 / 12].id) }.sorted { $0.key < $1.key }
    return CloudDocs.Spaces(spaces: [exowatt], tabs: tabs, groups: folders)
}()

/// The drifted device: the same tabs, filed nowhere, and no folders at all.
private let drifted: CloudDocs.Spaces = {
    var doc = filed
    for i in doc.tabs.indices { doc.tabs[i].group = nil }
    doc.groups = []
    return doc
}()

@Test func driftedDeviceSendsNothingAndUnfilesNothing() {
    let out = CloudMerge.intended(drifted, base: filed, tabs: [], folders: [])
    #expect(out == filed)
    #expect(!CloudMerge.losses(from: filed, to: out).big)
    // On the server, and on a receiver that merges it in: every tab still filed.
    let server = CloudMerge.spaces(base: filed, local: out, server: filed)
    #expect(server.tabs.allSatisfy { $0.group != nil })
    #expect(CloudMerge.spaces(base: filed, local: filed, server: server) == filed)
}

@Test func withoutIntentsTheOldMergeWouldHaveUnfiledThemAll() {
    // What happened: the drifted copy taken as this Mac's word.
    let server = CloudMerge.spaces(base: filed, local: drifted, server: filed)
    #expect(server.tabs.allSatisfy { $0.group == nil })
    #expect(CloudMerge.losses(from: filed, to: server).big)
}

@Test func oneUnfiledByHandIsSent() {
    var local = filed
    local.tabs[0].group = nil
    let out = CloudMerge.intended(local, base: filed, tabs: [local.tabs[0].key], folders: [])
    #expect(out.tabs[0].group == nil)
    #expect(out.tabs.dropFirst().allSatisfy { $0.group != nil })
    let losses = CloudMerge.losses(from: filed, to: out)
    #expect(losses.unfiled == [local.tabs[0].key])
    #expect(!losses.big)
    #expect(CloudMerge.spaces(base: filed, local: out, server: filed).tabs[0].group == nil)
}

@Test func elevenUnfiledByHandAreHeld() {
    var local = filed
    for i in 0..<11 { local.tabs[i].group = nil }
    let out = CloudMerge.intended(local, base: filed, tabs: Set(local.tabs.prefix(11).map(\.key)), folders: [])
    let losses = CloudMerge.losses(from: filed, to: out)
    #expect(losses.unfiled.count == 11)
    #expect(losses.big)
    // Ten is still fine.
    #expect(!CloudMerge.Losses(unfiled: Array(losses.unfiled.prefix(10))).big)
}

@Test func anotherDeviceUnfilingEverythingIsHeldHere() {
    // An older build elsewhere publishes the drifted copy; this Mac has
    // changed nothing, so its own copy is the base.
    let local = CloudMerge.intended(filed, base: filed, tabs: [], folders: [])
    let merged = CloudMerge.spaces(base: filed, local: local, server: drifted)
    let losses = CloudMerge.losses(from: local, to: merged)
    #expect(losses.unfiled.count == 36)
    #expect(losses.folders.count == 3)
    #expect(losses.big)
    #expect(CloudSync.Hold.incoming(losses, version: 7, payload: Data()).text.hasPrefix("Another device unfiled 36 tabs"))
}

@Test func keptTabsAndFoldersMissingHereStayUnlessRemovedHere() {
    var local = filed
    let gone = local.tabs.removeFirst()
    local.groups = [docs, tools]
    // Missing without a word from the person: the base's stand.
    let kept = CloudMerge.intended(local, base: filed, tabs: [], folders: [])
    #expect(kept.tabs.contains { $0.key == gone.key })
    #expect(kept.groups?.contains { $0.id == apps.id } == true)
    // Removed here by hand, and the folder dissolved: gone from what is sent.
    let removed = CloudMerge.intended(local, base: filed, tabs: [gone.key], folders: [apps.id])
    #expect(!removed.tabs.contains { $0.key == gone.key })
    #expect(removed.groups?.contains { $0.id == apps.id } == false)
    let losses = CloudMerge.losses(from: filed, to: removed)
    #expect(losses.removed == [gone.key])
    #expect(losses.folders == [apps.id]) // still held tabs: the brake asks
}

@Test func newTabsGoAsTheyAre() {
    var local = drifted
    let fresh = kept(99, in: nil)
    local.tabs.append(fresh)
    let out = CloudMerge.intended(local, base: filed, tabs: [], folders: [])
    #expect(out.tabs.contains(fresh))
    #expect(CloudMerge.intended(local, base: nil, tabs: [], folders: []) == local) // no base: all new
}

// Saved copies (2026-12-01): with a second window in front on another space, the main
// window's row was read as the front space's (CloudApply.kept), so every
// apply reopened that space's kept tabs as unfiled Saved copies — ~90 of
// each, keyed `url#2`, `url#3`, … The document heals: an unfiled copy of an
// address kept in the same space folds away (CloudMerge.oneSavedPerAddress),
// with nothing distinct lost and no brake for what only copies held.

private func saved(_ url: String, _ n: Int = 1, in folder: UUID? = nil, pinned: Bool = false) -> CloudDocs.KeptTab {
    let host = URL(string: url)?.host() ?? url
    let key = "\(exowatt.id.uuidString.lowercased())|\(pinned ? "pin" : "saved")|\(host)|\(url)\(n == 1 ? "" : "#\(n)")"
    return CloudDocs.KeptTab(key: key, space: exowatt.id, url: url, title: host, pinned: pinned, pin: pinned ? "L" : nil, group: folder)
}

private let filedURLs = ["https://lightspeed.exowatt.com/", "https://app.rippling.com/dashboard", "http://10.1.10.10/#/"]
private let looseURL = "https://mail.google.com/mail/u/2/#sent"

/// What every Mac had before: three filed tabs, one unfiled, one pin, and
/// the same address filed twice in one folder (two tabs, both meant).
private let clean: CloudDocs.Spaces = {
    var tabs = filedURLs.map { saved($0, in: apps.id) }
    tabs += [saved(looseURL), saved("https://github.com/", pinned: true),
             saved("https://whitepapers.exowatt.com/", in: apps.id), saved("https://whitepapers.exowatt.com/", 2, in: apps.id)]
    return CloudDocs.Spaces(spaces: [exowatt], tabs: tabs.sorted { $0.key < $1.key }, groups: [apps])
}()

/// After the loop: 90 unfiled copies of each filed tab, and of the unfiled one.
private let bloated: CloudDocs.Spaces = {
    var doc = clean
    for url in filedURLs + [looseURL] { doc.tabs += (2...91).map { saved(url, $0) } }
    doc.tabs.sort { $0.key < $1.key }
    return doc
}()

@Test func copiesFoldToOneAndTheFiledOneWins() {
    let out = CloudMerge.oneSavedPerAddress(bloated.tabs)
    #expect(out == clean.tabs)
    // Unfiled copies with no filed one: the lowest key stays.
    let loose = CloudMerge.oneSavedPerAddress([saved(looseURL, 3), saved(looseURL, 2)])
    #expect(loose.map(\.key) == [saved(looseURL, 2).key])
    // Another space's tab at the same address is another tab.
    let casual = Space(name: "Casual")
    var there = saved(looseURL)
    there.space = casual.id
    there.key = there.key.replacingOccurrences(of: exowatt.id.uuidString.lowercased(), with: casual.id.uuidString.lowercased())
    #expect(CloudMerge.oneSavedPerAddress([saved(looseURL), there]).count == 2)
}

@Test func aBloatedDocumentHealsInOneSendWithoutTheBrake() {
    // This Mac still holds every copy, the synced copy too: what it sends is the clean set.
    let out = CloudMerge.intended(bloated, base: bloated, tabs: [], folders: [])
    #expect(out == clean)
    let losses = CloudMerge.losses(from: bloated, to: out)
    #expect(losses.removed.isEmpty)
    #expect(!losses.big)
    // Its first pull after the fix: the merge drops the copies (closed on apply).
    #expect(CloudMerge.spaces(base: bloated, local: out, server: bloated) == clean)
    // A Mac that never had the copies, taking the healed document: nothing changes.
    #expect(CloudMerge.spaces(base: bloated, local: CloudMerge.intended(clean, base: bloated, tabs: [], folders: []), server: clean) == clean)
}

@Test func removingTheLastTabAtAnAddressStillCounts() {
    var gone = clean
    gone.tabs.removeAll { $0.url == looseURL }
    #expect(CloudMerge.losses(from: clean, to: gone).removed == [saved(looseURL).key])
}

// A lost session.json: the Mac starts with one new space while the synced copy
// is still beside it. Its missing spaces say nothing; only one deleted by hand goes.

@Test func aLostSessionDeletesNoSpaces() {
    let casual = Space(name: "Casual"), fresh = Space(name: "Home")
    let base = CloudDocs.Spaces(spaces: [exowatt, casual], tabs: [saved(looseURL)], groups: [])
    let lost = CloudDocs.Spaces(spaces: [fresh], tabs: [], groups: [])
    let out = CloudMerge.intended(lost, base: base, tabs: [], folders: [])
    let server = CloudMerge.spaces(base: base, local: out, server: base)
    #expect(server.spaces.map(\.id) == [exowatt.id, casual.id, fresh.id])
    #expect(server.tabs == base.tabs)
}

@Test func aSpaceDeletedByHandGoesWithItsTabs() {
    let casual = Space(name: "Casual")
    let base = CloudDocs.Spaces(spaces: [exowatt, casual], tabs: [saved(looseURL)], groups: [])
    let after = CloudDocs.Spaces(spaces: [casual], tabs: [], groups: [])
    let out = CloudMerge.intended(after, base: base, tabs: [], folders: [], spaces: [exowatt.id])
    #expect(out == after)
}
