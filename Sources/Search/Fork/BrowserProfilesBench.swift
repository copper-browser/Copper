import AppKit
import Foundation
import WebKit

// Fork (browser-profiles): `./bench profile …` and `copper profile …` (the
// loopback server's `copper/profile` method), one handler for both.
//
//   list                        the profiles, which one runs, and where its
//                               stores, labels and files are
//   new NAME [--stay]           a new profile; switched to unless --stay
//   switch NAME                 restart in NAME (Main, a name, or an id)
//   ask NAME                    the switch's confirmation, held for the bench
//                               in a headless test run (answer it with
//                               `settings confirm answer 1`)
//   rename NAME NEW             a new name (Main's too)
//   delete NAME [--ask]         delete a profile (never Main nor the one
//                               running); --ask puts the question up instead
//   stores                      every WebKit store id this Copper has, and
//                               whose each is
//   ui [new|close]              Settings › Profiles open (with the name field)
//   picture switch|delete NAME PATH [light|dark]
//                               the confirmation as a PNG, drawn the way the
//                               sheet is (nothing is asked)
@MainActor
enum BrowserProfilesControl {
    /// One request: `op` and `args` (strings). Answers once.
    static func handle(_ op: String, _ args: [String], in browser: Browser, answer: @escaping ([String: Any]) -> Void) {
        let book = ProfileBook.shared
        func named(_ text: String?) -> UUID?? {
            guard let text, !text.isEmpty else { return .none }
            return book.find(text)
        }
        switch op {
        case "list", "status", "":
            answer(describe())

        case "new":
            let stay = args.contains("--stay")
            let name = args.filter { $0 != "--stay" }.joined(separator: " ")
            switch book.create(name) {
            case .failure(let problem): answer(["error": problem.message])
            case .success(let profile):
                var out = describe()
                out["created"] = ["id": profile.id.uuidString, "name": profile.name]
                out["switching"] = !stay
                answer(out)
                if !stay { book.switchTo(profile.id) }
            }

        case "switch":
            guard case .some(let id) = named(args.joined(separator: " ")) else {
                return answer(["error": "no profile “\(args.joined(separator: " "))” (see profile list)"])
            }
            guard id != BrowserProfiles.activeID else { return answer(describe().merging(["switching": false, "note": "already in it"]) { $1 }) }
            answer(describe().merging(["switching": true, "to": id?.uuidString ?? "main", "toName": book.name(id)]) { $1 })
            book.switchTo(id)

        case "ask":
            guard case .some(let id) = named(args.joined(separator: " ")) else {
                return answer(["error": "no profile “\(args.joined(separator: " "))”"])
            }
            book.askSwitch(id, in: browser)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { answer(["asking": TestConfirm.describe]) }

        case "rename":
            guard args.count == 2 else { return answer(["error": "profile rename NAME NEW"]) }
            guard case .some(let id) = named(args[0]) else { return answer(["error": "no profile “\(args[0])”"]) }
            if let problem = book.rename(id, to: args[1]) { return answer(["error": problem.message]) }
            answer(describe())

        case "delete":
            let ask = args.contains("--ask")
            let name = args.filter { $0 != "--ask" }.joined(separator: " ")
            guard case .some(let found) = named(name), let id = found else {
                return answer(["error": named(name) == nil ? "no profile “\(name)”" : "Main can't be deleted"])
            }
            if ask {
                book.askDelete(id, in: browser)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { answer(["asking": TestConfirm.describe]) }
                return
            }
            book.delete(id) { report in answer(report.merging(describe()) { a, _ in a }) }

        case "stores":
            let world = Store.world
            let registry = book.registry
            WKWebsiteDataStore.fetchAllDataStoreIdentifiers { ids in
                let rows: [[String: Any]] = ids.map { id in
                    let owner = registry.profiles.first { BrowserProfiles.owns(id, profile: $0.id, world: world) }
                    return ["id": id.uuidString, "profile": owner?.name ?? NSNull(), "profileID": owner?.id.uuidString ?? NSNull()]
                }
                let extensions = (try? FileManager.default.contentsOfDirectory(atPath: BrowserProfiles.Erase.extensionFolder?.path ?? "")) ?? []
                answer(["stores": rows, "extensionStorage": extensions.sorted()])
            }

        case "ui":
            browser.openSettings(.profiles)
            if args.first == "new" { DispatchQueue.main.async { ProfileDraft.shared.startNew() } }
            if args.first == "close" { browser.tuning = false }
            answer(["open": browser.tuning, "page": browser.settingsPage.rawValue, "naming": ProfileDraft.shared.naming])

        case "picture":
            var rest = args
            let look = ["light", "dark"].contains(rest.last ?? "") ? rest.removeLast() : nil
            guard rest.count >= 3, ["switch", "delete"].contains(rest[0]) else {
                return answer(["error": "profile picture switch|delete NAME PATH [light|dark]"])
            }
            let path = (rest.removeLast() as NSString).expandingTildeInPath
            let name = rest.dropFirst().joined(separator: " ")
            guard case .some(let id) = named(name) else { return answer(["error": "no profile “\(name)”"]) }
            let alert: NSAlert
            if rest[0] == "switch" {
                alert = book.switchAlert(id)
            } else {
                guard let id, let profile = book.registry.profile(id) else { return answer(["error": "Main can't be deleted"]) }
                alert = book.deleteAlert(profile)
            }
            answer(picture(alert, to: path, dark: look.map { $0 == "dark" }))

        default:
            answer(["error": "profile list|new NAME [--stay]|switch NAME|ask NAME|rename NAME NEW|delete NAME [--ask]|stores|ui [new|close]|picture switch|delete NAME PATH"])
        }
    }

    /// An alert's panel drawn to a PNG, laid out as it would be shown: the
    /// panel's own drawing over its background colour (the material behind
    /// a sheet draws nothing offscreen).
    private static func picture(_ alert: NSAlert, to path: String, dark: Bool?) -> [String: Any] {
        if let dark { alert.window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua) }
        alert.layout()
        guard let view = alert.window.contentView else { return ["error": "no alert view"] }
        view.layoutSubtreeIfNeeded()
        let size = view.bounds.size
        var data: Data?
        let draw = {
            guard let content = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: content)
            guard let out = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: content.pixelsWide, pixelsHigh: content.pixelsHigh,
                                             bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return }
            out.size = size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: out)
            NSColor.windowBackgroundColor.setFill()
            NSRect(origin: .zero, size: size).fill()
            content.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            data = out.representation(using: .png, properties: [:])
        }
        (alert.window.appearance ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance(draw)
        guard let data else { return ["error": "no picture"] }
        do { try data.write(to: URL(fileURLWithPath: path)) } catch { return ["error": "\(error)"] }
        return ["path": path, "width": size.width, "height": size.height, "message": alert.messageText]
    }

    /// The profiles, the one running, and what makes it its own.
    static func describe() -> [String: Any] {
        let book = ProfileBook.shared
        let active = BrowserProfiles.activeID
        let id: (BrowserProfiles.Kind) -> Any = { BrowserProfiles.store($0)?.uuidString ?? "main" }
        return [
            "active": book.activeName,
            "activeID": active?.uuidString ?? "main",
            "isMain": BrowserProfiles.isMain,
            "next": book.registry.active?.uuidString ?? "main",
            "pid": Int(ProcessInfo.processInfo.processIdentifier),
            "profiles": book.entries.map { entry -> [String: Any] in
                var row: [String: Any] = ["id": entry.id?.uuidString ?? "main", "name": entry.name, "active": entry.active]
                if let made = entry.created { row["created"] = ISO8601DateFormatter().string(from: made) }
                return row
            },
            "folder": BrowserProfiles.folder.path,
            "stores": ["websites": Store.sharedWebsites.identifier?.uuidString ?? "default", "extensions": id(.extensions), "addons": id(.addons)],
            "keychain": ["vault": BrowserProfiles.label(Vault.baseLabel), "passkeys": PasskeyStore.service, "codes": KeychainCodes.service],
            "files": ["history": BrowserProfiles.file("history.json").path, "downloads": BrowserProfiles.file("downloads.json").path,
                      "probeKeychain": ProbeKeychain.file.path],
            "historySyncs": BrowserProfiles.syncs("history"),
        ]
    }

    /// The bench's request: `op` and `args`.
    static func bench(_ request: [String: Any], in browser: Browser, answer: @escaping ([String: Any]) -> Void) {
        let op = request["op"] as? String ?? "list"
        let args = request["args"] as? [String] ?? (request["arg"] as? String).map { $0.split(separator: " ").map(String.init) } ?? []
        handle(op, args, in: browser, answer: answer)
    }

    /// `copper/profile`'s params: `op`, `args`.
    static func control(_ params: [String: Any], in browser: Browser?) async -> [String: Any] {
        let op = params["op"] as? String ?? "list"
        let args = params["args"] as? [String] ?? []
        return await withCheckedContinuation { done in
            handle(op, args, in: browser ?? Windows.current) { done.resume(returning: $0) }
        }
    }
}
