import AppKit
import WebKit

// Fork (extension-popup-windows): `chrome.windows.create({ type: "popup" })`
// for an extension's own page, as Chrome does it — a small window of its own.
//
// Copper has one window as far as extensions know, and a new window's pages
// became tabs in it (Extensions.openNewWindowUsing). For most that is fine;
// for an extension whose page is a dialog it is not: Bitwarden's passkey
// window (popup/index.html#/fido2, opened when a site asks for a passkey)
// came up as a tab, `chrome.windows.remove(its window)` then reached for
// Copper's whole window and did nothing, so the tab stayed after the
// sign-in, and closing it never told Bitwarden (`windows.onRemoved`), so the
// site waited out its timeout instead of falling back to Copper's passkeys.
//
// Here such a window is a real one: the page in a view built from the
// extension's configuration (as the toolbar popup is, ExtensionPopup), told
// to WebKit as a window of type popup with that one tab. `windows.remove`
// closes it, closing it is `windows.onRemoved` with its id, `window.close()`
// in the page closes it, and while it is in front it is the focused window.
// A web address, several tabs, or a normal window still go to tabs.

@available(macOS 15.4, *)
@MainActor
final class ExtensionPopupWindow: NSObject, WKWebExtensionWindow, NSWindowDelegate, WKUIDelegate, WKNavigationDelegate {
    /// Every one up, in every profile.
    private(set) static var open: [ExtensionPopupWindow] = []

    static func windows(of owner: Extensions) -> [ExtensionPopupWindow] { open.filter { $0.owner === owner } }

    /// Whether this AppKit window is one of these.
    static func isOne(_ window: NSWindow) -> Bool { open.contains { $0.window === window } }

    /// The one in front, if it is the key window.
    static func focused(of owner: Extensions) -> ExtensionPopupWindow? {
        windows(of: owner).first { $0.window?.isKeyWindow == true }
    }

    /// A popup window of one page of the extension's own.
    static func wanted(_ configuration: WKWebExtension.WindowConfiguration, for context: WKWebExtensionContext) -> Bool {
        guard configuration.windowType == .popup, configuration.tabs.isEmpty, configuration.tabURLs.count == 1,
              let url = configuration.tabURLs.first, !configuration.shouldBePrivate else { return false }
        let base = context.baseURL
        return url.scheme?.lowercased() == base.scheme?.lowercased() && url.host()?.lowercased() == base.host()?.lowercased()
    }

    /// Chrome's size for a popup window it is given none for.
    private static let defaultSize = NSSize(width: 400, height: 600)

    unowned let owner: Extensions
    /// The extension whose page it shows.
    let extensionID: String
    private(set) var window: NSWindow?
    private(set) var page: PopupWindowTab?
    private(set) var web: WKWebView?
    private var titled: NSKeyValueObservation?
    private var closed = false
    /// The window in front when it opened: in front again when it closes, as
    /// Chrome does. A page waiting on it (Bitwarden's passkey hook falling back
    /// to Copper's authenticator waits for its page's focus) gets it back.
    private weak var opener: NSWindow?

    private init(owner: Extensions, extensionID: String) {
        self.owner = owner
        self.extensionID = extensionID
    }

    /// The page of the newest one an extension has up (`bench ext-popup`, `ext-shot`).
    static func view(for extensionID: String) -> WKWebView? {
        open.last { $0.extensionID == extensionID }?.web
    }

    /// Up, told to WebKit, and handed back for `windows.create` to describe.
    static func make(_ configuration: WKWebExtension.WindowConfiguration, for context: WKWebExtensionContext, owner: Extensions) -> ExtensionPopupWindow? {
        guard let settings = context.webViewConfiguration, let url = configuration.tabURLs.first else { return nil }
        let popup = ExtensionPopupWindow(owner: owner, extensionID: context.uniqueIdentifier)
        popup.opener = NSApp.keyWindow ?? NSApp.mainWindow
        let frame = place(configuration.frame, near: owner.window)
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: frame.size), styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.setFrame(frame, display: false)
        window.title = context.webExtension.displayName ?? ""
        window.collectionBehavior.insert(.fullScreenAuxiliary)
        window.delegate = popup
        // Built in the window, before the load: WebKit suspends a page in none.
        let web = WKWebView(frame: window.contentLayoutRect, configuration: settings)
        web.autoresizingMask = [.width, .height]
        web.uiDelegate = popup
        web.navigationDelegate = popup
        window.contentView = web
        popup.window = window
        popup.web = web
        popup.page = PopupWindowTab(web: web, window: popup)
        popup.titled = web.observe(\.title, options: [.new]) { [weak window] view, _ in
            MainActor.assumeIsolated { if let title = view.title, !title.isEmpty { window?.title = title } }
        }
        web.load(URLRequest(url: url))
        open.append(popup)
        if configuration.windowState == .minimized {
            window.orderFront(nil)
            window.miniaturize(nil)
        } else if configuration.shouldBeFocused {
            NSApp.activate(ignoringOtherApps: true)
            window.makeKeyAndOrderFront(nil)
        } else {
            window.orderFront(nil)
        }
        owner.controller.didOpenWindow(popup)
        if window.isKeyWindow { owner.controller.didFocusWindow(popup) }
        return popup
    }

    /// Where it goes: the frame asked for (WebKit has turned its top-left
    /// corner into the screen's coordinates), else beside the browser's
    /// top-right corner as Chrome puts one; on a screen, whole.
    private static func place(_ asked: CGRect, near main: ExtensionWindow) -> NSRect {
        let ok = { (value: CGFloat) in !value.isNaN && value.isFinite }
        var size = defaultSize
        if ok(asked.size.width), asked.size.width >= 100 { size.width = asked.size.width }
        if ok(asked.size.height), asked.size.height >= 100 { size.height = asked.size.height }
        let browser = NSApp.windows.first { $0.isVisible && $0.frameAutosaveName == "search" } ?? NSApp.mainWindow
        var origin = NSPoint.zero
        if ok(asked.origin.x), ok(asked.origin.y) {
            origin = asked.origin
        } else if let browser {
            origin = NSPoint(x: browser.frame.maxX - size.width - 15, y: browser.frame.maxY - size.height - 90)
        } else if let screen = NSScreen.main {
            origin = NSPoint(x: screen.visibleFrame.midX - size.width / 2, y: screen.visibleFrame.midY - size.height / 2)
        }
        var frame = NSRect(origin: origin, size: size)
        let screen = NSScreen.screens.first { $0.visibleFrame.intersects(frame) } ?? browser?.screen ?? NSScreen.main
        if let visible = screen?.visibleFrame {
            frame.size.width = min(frame.width, visible.width)
            frame.size.height = min(frame.height, visible.height)
            frame.origin.x = min(max(frame.minX, visible.minX), visible.maxX - frame.width)
            frame.origin.y = min(max(frame.minY, visible.minY), visible.maxY - frame.height)
        }
        return frame
    }

    /// Closed, by the page, the extension or the person: WebKit told once.
    func close() {
        guard !closed else { return }
        window?.close()
    }

    private func finish() {
        guard !closed else { return }
        closed = true
        let wasKey = window?.isKeyWindow == true
        titled = nil
        owner.controller.didCloseWindow(self)
        ExtensionPopupWindow.open.removeAll { $0 === self }
        web?.uiDelegate = nil
        web?.navigationDelegate = nil
        if wasKey, let opener, opener.isVisible, !ExtensionPopupWindow.open.contains(where: { $0.window === opener }) {
            opener.makeKeyAndOrderFront(nil)
        }
        // Where the person goes next is the window extensions see in front.
        DispatchQueue.main.async { [owner] in
            if let next = ExtensionPopupWindow.focused(of: owner) { owner.controller.didFocusWindow(next) }
            else if NSApp.isActive { owner.controller.didFocusWindow(owner.window) }
        }
    }

    // MARK: - NSWindowDelegate

    func windowWillClose(_ notification: Notification) { finish() }

    func windowDidBecomeKey(_ notification: Notification) {
        guard !closed else { return }
        owner.controller.didFocusWindow(self)
    }

    func windowDidResignKey(_ notification: Notification) {
        guard !closed else { return }
        DispatchQueue.main.async { [owner] in
            guard !ExtensionPopupWindow.open.contains(where: { $0.window?.isKeyWindow == true }) else { return }
            owner.controller.didFocusWindow(NSApp.isActive ? owner.window : nil)
        }
    }

    // MARK: - the page asking

    func webViewDidClose(_ webView: WKWebView) { close() }

    /// A web address the page sends itself to opens in a tab, as from the
    /// toolbar popup (Fork/ExtensionPages.swift); the window stays.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url, action.targetFrame?.isMainFrame == true, ExtensionPages.refuses(url, in: webView) else { return .allow }
        owner.browser?.open(url, foreground: true)
        return .cancel
    }

    /// A link that asks for a new window becomes a tab.
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url { owner.browser?.open(url, foreground: true) }
        return nil
    }

    // MARK: - WKWebExtensionWindow

    func tabs(for context: WKWebExtensionContext) -> [any WKWebExtensionTab] { page.map { [$0] } ?? [] }
    func activeTab(for context: WKWebExtensionContext) -> (any WKWebExtensionTab)? { page }
    func windowType(for context: WKWebExtensionContext) -> WKWebExtension.WindowType { .popup }
    func isPrivate(for context: WKWebExtensionContext) -> Bool { false }

    func windowState(for context: WKWebExtensionContext) -> WKWebExtension.WindowState {
        guard let window else { return .normal }
        if window.isMiniaturized { return .minimized }
        if window.styleMask.contains(.fullScreen) { return .fullscreen }
        return window.isZoomed ? .maximized : .normal
    }

    func setWindowState(_ state: WKWebExtension.WindowState, for context: WKWebExtensionContext) async throws {
        guard let window else { return }
        switch state {
        case .minimized: window.miniaturize(nil)
        case .maximized: if window.isMiniaturized { window.deminiaturize(nil) }; if !window.isZoomed { window.zoom(nil) }
        case .fullscreen: if !window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        default:
            if window.isMiniaturized { window.deminiaturize(nil) }
            if window.styleMask.contains(.fullScreen) { window.toggleFullScreen(nil) }
        }
    }

    func frame(for context: WKWebExtensionContext) -> CGRect { window?.frame ?? .null }
    func screenFrame(for context: WKWebExtensionContext) -> CGRect { window?.screen?.frame ?? NSScreen.main?.frame ?? .null }

    func setFrame(_ frame: CGRect, for context: WKWebExtensionContext) async throws {
        window?.setFrame(frame, display: true)
    }

    func focus(for context: WKWebExtensionContext) async throws {
        guard let window else { return }
        NSApp.activate(ignoringOtherApps: true)
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }

    func close(for context: WKWebExtensionContext) async throws { close() }
}

/// The window's one page, as WebKit finds it.
@available(macOS 15.4, *)
@MainActor
final class PopupWindowTab: NSObject, WKWebExtensionTab {
    weak var web: WKWebView?
    unowned let popup: ExtensionPopupWindow

    init(web: WKWebView, window: ExtensionPopupWindow) {
        self.web = web
        self.popup = window
    }

    func window(for context: WKWebExtensionContext) -> (any WKWebExtensionWindow)? { popup }
    func indexInWindow(for context: WKWebExtensionContext) -> Int { 0 }
    func webView(for context: WKWebExtensionContext) -> WKWebView? { web }
    func title(for context: WKWebExtensionContext) -> String? { web?.title }
    func url(for context: WKWebExtensionContext) -> URL? { web?.url }
    func isLoadingComplete(for context: WKWebExtensionContext) -> Bool { !(web?.isLoading ?? false) }
    func isSelected(for context: WKWebExtensionContext) -> Bool { true }
    func activate(for context: WKWebExtensionContext) async throws { try await popup.focus(for: context) }
    func loadURL(_ url: URL, for context: WKWebExtensionContext) async throws { web?.load(URLRequest(url: url)) }
    func reload(fromOrigin: Bool, for context: WKWebExtensionContext) async throws { if fromOrigin { web?.reloadFromOrigin() } else { web?.reload() } }
    func goBack(for context: WKWebExtensionContext) async throws { web?.goBack() }
    func goForward(for context: WKWebExtensionContext) async throws { web?.goForward() }
    func close(for context: WKWebExtensionContext) async throws { popup.close() }
}
