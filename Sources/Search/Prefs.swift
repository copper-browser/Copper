import Security
import SwiftUI

// Everything there is to set, in one observable place.
//
// Each of these is a line in the settings file and nothing more; the object
// exists so that a panel can bind to them and the rest of the window can
// redraw when one changes. Defaults are chosen so that a browser nobody has
// configured behaves the way it always did.

/// What holding Control while pressing Tab should choose.
enum TabSwitching: String, CaseIterable, Identifiable {
    case row, recent

    var id: String { rawValue }

    var title: String {
        switch self {
        case .row: return "Next tab in the row"
        case .recent: return "Most recent tab"
        }
    }
}

@MainActor
final class Preferences: ObservableObject {
    private let store = Store.settings

    /// A local socket a script can drive the browser through, in tabs of its
    /// own. Off unless asked for.
    @Published var bench: Bool {
        didSet { store.set(bench, forKey: "bench") }
    }
    /// Light, dark, or the Mac's own.
    @Published var look: Look {
        didSet {
            store.set(look.rawValue, forKey: "look")
            look.apply()
        }
    }
    /// Titles down the left instead of across the top.
    @Published var sidebar: Bool {
        didSet { store.set(sidebar, forKey: "sidebar") }
    }
    /// How wide the column is. Pulled by its edge, and remembered.
    @Published var sideWidth: CGFloat {
        didSet { store.set(Double(sideWidth), forKey: "sidebar.width") }
    }
    /// Fork (ardia layout): the column down the right edge instead of the
    /// left, the window's buttons riding with it (Lights.swift).
    @Published var sideRight: Bool {
        didSet { store.set(sideRight, forKey: "sidebar.right") }
    }
    /// Fork (ardia layout): how big the chrome is drawn — the column's rows,
    /// titles and marks, the tab strip's (`Metrics.ui`). Pages keep their zoom.
    @Published var interfaceSize: InterfaceSize {
        // Before anything hears of the change: a view drawn in between would take the old scale.
        willSet { Metrics.ui = newValue.scale }
        didSet { store.set(interfaceSize.rawValue, forKey: "interface.size") }
    }
    /// Fork (ardia layout): the page card's frame — the margin round it.
    @Published var pageFrame: PageFrameSize {
        willSet { SplitMetrics.frame = newValue }
        didSet { store.set(pageFrame.rawValue, forKey: "page.frame") }
    }
    /// Fork (sheer): the desktop shows through the column and round the
    /// page (Fork/Sheer.swift). On unless turned off.
    @Published var sheer: Bool {
        didSet {
            store.set(sheer, forKey: "sheer")
            Sheer.shared.chosen = sheer
        }
    }
    /// Whether Control-Tab follows the row or the tabs used most recently.
    @Published var tabSwitching: TabSwitching {
        didSet { store.set(tabSwitching.rawValue, forKey: "tabs.switching") }
    }
    /// Fork (swipe-direction): which way two fingers across the column move
    /// it — with them, against them, or as the Mac scrolls (the default).
    @Published var swipeDirection: SwipeDirection {
        didSet { store.set(swipeDirection.rawValue, forKey: "spaces.swipe") }
    }
    /// Fork (tab-switch-pip): float a playing video when switching tabs.
    @Published var automaticPictureInPicture: Bool {
        didSet { store.set(automaticPictureInPicture, forKey: "tabs.automaticPictureInPicture") }
    }
    /// Tabs nobody has looked at for a while give their page back (Sleep.swift) and
    /// keep where they were. On unless turned off.
    @Published var sleepsTabs: Bool {
        didSet { store.set(sleepsTabs, forKey: "tabs.sleep") }
    }
    /// Fork (per-space pins): each space shows the pins kept to it and the ones
    /// in every space; a new pin is kept to the space it was pinned in. Off by default.
    @Published var perSpacePins: Bool {
        didSet {
            guard perSpacePins != oldValue else { return }
            store.set(perSpacePins, forKey: Spaces.perSpacePinsKey)
            Spaces.shared.pinScopeChanged()
        }
    }
    /// Fork (telemetry): the anonymous daily ping (Fork/Ping.swift). On unless turned off.
    @Published var pings: Bool {
        didSet { store.set(pings, forKey: "ping") }
    }
    /// The ad blocker. On unless turned off; there is nothing else to it.
    @Published var shielded: Bool {
        didSet { store.set(shielded, forKey: "shield") }
    }
    /// Whether sites may ask for a passkey here. Off sends them to the
    /// password instead — the only thing that works in a build without
    /// Apple's browser entitlement.
    @Published var passkeys: Bool {
        didSet { store.set(passkeys, forKey: "passkeys") }
    }
    /// Whether this build can actually do them: signed with the entitlement,
    /// its profile embedded. Fixed for the life of the process.
    let passkeysPossible: Bool

    /// Asked of the running process's own signature, which is the only thing
    /// that decides it — a profile file in the bundle proves nothing on its
    /// own, and an ad-hoc build has neither.
    static var entitledToPasskeys: Bool {
        guard let task = SecTaskCreateFromSelf(nil) else { return false }
        let value = SecTaskCopyValueForEntitlement(
            task, "com.apple.developer.web-browser.public-key-credential" as CFString, nil
        )
        return (value as? Bool) == true
    }
    @Published var downloads: URL {
        didSet { store.set(downloads.path, forKey: "downloads") }
    }
    @Published var asksWhereToSave: Bool {
        didSet { store.set(asksWhereToSave, forKey: "downloads.ask") }
    }
    /// Offer to keep a password the first time a site sees it.
    @Published var savesPasswords: Bool {
        didSet { store.set(savesPasswords, forKey: "passwords.save") }
    }
    /// Put a kept name and password into a sign-in as soon as one appears.
    @Published var fillsPasswords: Bool {
        didSet { store.set(fillsPasswords, forKey: "passwords.fill") }
    }
    /// Fork (auto-codes): put the two-step code in on its own on the page
    /// that asks for it, right after a sign-in with an account that has one.
    @Published var fillsCodes: Bool {
        didSet { store.set(fillsCodes, forKey: "passwords.codes") }
    }
    /// Fill identities, cards, usernames and matching custom fields as well as sign-ins.
    @Published var fillsEverything: Bool {
        didSet { store.set(fillsEverything, forKey: "autofill.everything") }
    }
    /// Where newly saved passwords go. Fills always merge both backends; the
    /// selected backend only changes the destination of a save offer.
    @Published var passwordsBackend: Credentials.Backend {
        didSet { store.set(passwordsBackend.rawValue, forKey: "passwords.backend") }
    }
    /// The first launch has been walked through. Until then the welcome
    /// stands over the window.
    @Published var welcomed: Bool {
        didSet { store.set(welcomed, forKey: "welcomed") }
    }
    /// macOS's own autocorrect, inside web pages: the little "Not ×" that
    /// capitalises what you meant to leave lower-case. Off unless asked for.
    @Published var autocorrect: Bool {
        didSet {
            store.set(autocorrect, forKey: "autocorrect")
            Preferences.tellWebKit(autocorrect: autocorrect)
        }
    }

    init() {
        // Carried over from when there were four ways of holding the browser
        // and this was one of them.
        // Light unless asked otherwise — the browser was only ever light
        // before this was a choice.
        bench = store.bool(forKey: "bench")
        let chosen = store.string(forKey: "look").flatMap(Look.init) ?? .light
        look = chosen
        // Before the first window, and not deferred: the window that is about
        // to be made should be made in the right appearance.
        NSApp.appearance = chosen.appearance
        sidebar = store.object(forKey: "sidebar") as? Bool
            ?? (store.string(forKey: "manner") == "side")
        // Fork (first-run): a fresh profile starts in the sidebar, Arc's way;
        // written down so it stays once the welcome has been walked through.
        if Preferences.freshProfile(store) {
            sidebar = true
            store.set(true, forKey: "sidebar")
            store.set(true, forKey: "start.offer") // Fork (first-run): the start card, Fork/StartCard.swift
        }
        let width = store.object(forKey: "sidebar.width") as? Double ?? Double(Metrics.side)
        sideWidth = min(Metrics.sideMax, max(Metrics.sideMin, CGFloat(width)))
        sideRight = store.bool(forKey: "sidebar.right")
        let size = store.string(forKey: "interface.size").flatMap(InterfaceSize.init(rawValue:)) ?? .standard
        interfaceSize = size
        Metrics.ui = size.scale
        let frame = store.string(forKey: "page.frame").flatMap(PageFrameSize.init(rawValue:)) ?? .standard
        pageFrame = frame
        SplitMetrics.frame = frame
        let sheers = store.object(forKey: "sheer") as? Bool ?? true
        sheer = sheers
        Sheer.shared.chosen = sheers
        // Fork (polish r5): tabs always wear the site's icon; the old
        // "glyph" choice (letters or icons) is gone, and a stored "letters"
        // is simply not read. The key itself still marks an older install (below).
        tabSwitching = store.string(forKey: "tabs.switching").flatMap(TabSwitching.init) ?? .row
        swipeDirection = store.string(forKey: "spaces.swipe").flatMap(SwipeDirection.init) ?? .system
        automaticPictureInPicture = store.object(forKey: "tabs.automaticPictureInPicture") as? Bool ?? true
        sleepsTabs = store.object(forKey: "tabs.sleep") as? Bool ?? true
        perSpacePins = store.bool(forKey: Spaces.perSpacePinsKey) // Fork (per-space pins)
        shielded = store.object(forKey: "shield") as? Bool ?? true
        pings = store.object(forKey: "ping") as? Bool ?? true // Fork (telemetry)
        // Offered by default only in a build that can actually do them —
        // one with Apple's browser entitlement and its profile embedded. A
        // choice made while they couldn't work is not a choice about them:
        // the first run of a build that can offers them, whatever was set
        // before; from then on the switch is the person's.
        let entitled = Preferences.entitledToPasskeys
        passkeysPossible = entitled
        if entitled, !store.bool(forKey: "passkeys.entitled") {
            passkeys = true
            store.set(true, forKey: "passkeys")
        } else {
            passkeys = store.object(forKey: "passkeys") as? Bool ?? entitled
        }
        store.set(entitled, forKey: "passkeys.entitled")
        // A test run downloads into its own folder: ~/Downloads would have
        // macOS stop it to ask for access, with a dialog on the screen of
        // whoever is working beside it.
        let testDownloads = Store.folder.appendingPathComponent("Downloads", isDirectory: true)
        if Store.testing { try? FileManager.default.createDirectory(at: testDownloads, withIntermediateDirectories: true) }
        downloads = Store.testing
            ? (Preferences.testFolder(store.string(forKey: "downloads"), world: Store.folder.path) ?? testDownloads) // Fork (settings-browse)
            : (store.string(forKey: "downloads")).map { URL(fileURLWithPath: $0) }
                ?? FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
        asksWhereToSave = store.bool(forKey: "downloads.ask")
        savesPasswords = store.object(forKey: "passwords.save") as? Bool ?? true
        fillsPasswords = store.object(forKey: "passwords.fill") as? Bool ?? true
        fillsEverything = store.object(forKey: "autofill.everything") as? Bool ?? true
        fillsCodes = store.object(forKey: "passwords.codes") as? Bool ?? true // Fork (auto-codes)
        passwordsBackend = store.string(forKey: "passwords.backend")
            .flatMap(Credentials.Backend.init(rawValue:)) ?? .keychain
        // Anyone who already has a session was here before the welcome
        // existed; they are not asked to sit through it.
        welcomed = store.bool(forKey: "welcomed") || store.object(forKey: "glyph") != nil
        let corrects = store.bool(forKey: "autocorrect")
        autocorrect = corrects
        // Before the first web view exists: WebKit reads these once.
        Preferences.tellWebKit(autocorrect: corrects)
        // Left behind by an assistant this browser no longer has.
        for key in ["mind.model", "mind.effort", "mind.acting", "mind.width", "mind.open"] {
            store.removeObject(forKey: key)
        }
    }

    /// Fork (ardia layout): the column's side, for paddings and popovers.
    var columnEdge: Edge.Set { sideRight ? .trailing : .leading }
    /// The page's side of the column: where a popover off the column opens.
    var awayEdge: Edge { sideRight ? .leading : .trailing }
    /// +1 with the column on the left, −1 on the right: an x shift toward it.
    var columnSign: CGFloat { sideRight ? -1 : 1 }
    /// The width of a right column the window's buttons ride on; nil when
    /// they stay in the window's own corner (Lights.swift).
    var lightsColumn: CGFloat? { sidebar && sideRight ? sideWidth : nil }

    /// Fork (settings-browse): a folder a test run chose for itself — inside
    /// its own world folder or under /tmp — is kept across its relaunch like
    /// a person's choice; anything else (~/Downloads above all) still is not.
    static func testFolder(_ path: String?, world: String) -> URL? {
        guard let path, !path.contains("/../") else { return nil }
        let inside = [world + "/", "/tmp/", "/private/tmp/"].contains { path.hasPrefix($0) }
        return inside ? URL(fileURLWithPath: path, isDirectory: true) : nil
    }

    /// WebKit's text checker takes its orders from the app's standard
    /// defaults — the real ones, not the test suite, because it is WebKit
    /// reading them and not us. Smart quotes and dashes go off outright: in a
    /// browser they are wrong in every code field and wanted in almost none.
    static func tellWebKit(autocorrect: Bool) {
        let values = [
            "WebAutomaticSpellingCorrectionEnabled": autocorrect,
            "WebAutomaticQuoteSubstitutionEnabled": false,
            "WebAutomaticDashSubstitutionEnabled": false,
        ]
        // Fork (settings-browse): a test run shares this app's own defaults
        // with the Copper somebody is using (same bundle id), so it tells
        // WebKit in the launch's volatile domain, which WebKit reads first
        // and nothing writes to disk.
        if Store.testing {
            let defaults = UserDefaults.standard
            var launch = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
            for (key, value) in values { launch[key] = value }
            defaults.setVolatileDomain(launch, forName: UserDefaults.argumentDomain)
            return
        }
        let defaults = UserDefaults.standard
        for (key, value) in values { defaults.set(value, forKey: key) }
    }
}
