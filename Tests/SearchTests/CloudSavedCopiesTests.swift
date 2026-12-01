import Foundation
import Testing
@testable import Search

// 2026-12-01: with a second window in front on another space, the main
// window's row was read as the front space's (CloudApply.kept), so every
// apply reopened that space's kept tabs as unfiled Saved copies — ~90 of
// each, keyed `url#2`, `url#3`, … The document heals: an unfiled copy of an
// address kept in the same space folds away (CloudMerge.oneSavedPerAddress),
// with nothing distinct lost and no brake for what only copies held.

private let exowatt = Space(name: "Exowatt")
private let apps = CloudDocs.Folder(id: UUID(), name: "Exowatt › Apps", hue: nil, space: exowatt.id, slot: nil)

private func kept(_ url: String, _ n: Int = 1, in folder: UUID? = nil, pinned: Bool = false) -> CloudDocs.KeptTab {
    let host = URL(string: url)?.host() ?? url
    let key = "\(exowatt.id.uuidString.lowercased())|\(pinned ? "pin" : "saved")|\(host)|\(url)\(n == 1 ? "" : "#\(n)")"
    return CloudDocs.KeptTab(key: key, space: exowatt.id, url: url, title: host, pinned: pinned, pin: pinned ? "L" : nil, group: folder)
}

private let filedURLs = ["https://lightspeed.exowatt.com/", "https://app.rippling.com/dashboard", "http://10.1.10.10/#/"]
private let looseURL = "https://mail.google.com/mail/u/2/#sent"

/// What every Mac had before: three filed tabs, one unfiled, one pin, and
/// the same address filed twice in one folder (two tabs, both meant).
private let clean: CloudDocs.Spaces = {
    var tabs = filedURLs.map { kept($0, in: apps.id) }
    tabs += [kept(looseURL), kept("https://github.com/", pinned: true),
             kept("https://whitepapers.exowatt.com/", in: apps.id), kept("https://whitepapers.exowatt.com/", 2, in: apps.id)]
    return CloudDocs.Spaces(spaces: [exowatt], tabs: tabs.sorted { $0.key < $1.key }, groups: [apps])
}()

/// After the loop: 90 unfiled copies of each filed tab, and of the unfiled one.
private let bloated: CloudDocs.Spaces = {
    var doc = clean
    for url in filedURLs + [looseURL] { doc.tabs += (2...91).map { kept(url, $0) } }
    doc.tabs.sort { $0.key < $1.key }
    return doc
}()

@Test func copiesFoldToOneAndTheFiledOneWins() {
    let out = CloudMerge.oneSavedPerAddress(bloated.tabs)
    #expect(out == clean.tabs)
    // Unfiled copies with no filed one: the lowest key stays.
    let loose = CloudMerge.oneSavedPerAddress([kept(looseURL, 3), kept(looseURL, 2)])
    #expect(loose.map(\.key) == [kept(looseURL, 2).key])
    // Another space's tab at the same address is another tab.
    let casual = Space(name: "Casual")
    var there = kept(looseURL)
    there.space = casual.id
    there.key = there.key.replacingOccurrences(of: exowatt.id.uuidString.lowercased(), with: casual.id.uuidString.lowercased())
    #expect(CloudMerge.oneSavedPerAddress([kept(looseURL), there]).count == 2)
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
    #expect(CloudMerge.losses(from: clean, to: gone).removed == [kept(looseURL).key])
}
