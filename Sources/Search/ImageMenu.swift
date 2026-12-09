import AppKit
import WebKit

// Right-click on an image, own menu.
//
// WebKit's own — Open Image in New Window, Download Image, Copy Image, Copy
// Subject, Look Up — is the same one Safari has, and two of those five do
// nothing on at least some sites: Download Image never asks WebKit for a
// download at all (it isn't a navigation, so nothing this app's own
// WKNavigationDelegate sees applies to it), and Copy Image writes the kind of
// pasteboard promise a "paste" — as opposed to a drag — doesn't always
// resolve, which is the empty box some apps show for what should have been a
// picture. Neither is a bug in this app's own downloading or copying; there
// simply isn't a public hook to fix WebKit's own menu from the outside.
//
// So the page's own menu is asked to step aside for exactly one element —
// an <img>, on its own contextmenu event, nothing else touched — and this
// app's own menu, doing the same two things a different way, stands in for
// it. Copy Subject and Look Up are the one real loss: both are system
// features with no public equivalent, so a picture with text or a
// recognisable object in it won't offer to lift either, here, the way
// Safari's own menu would.

final class ImageRelay: NSObject, WKScriptMessageHandler {
    static let name = "officeImages"

    weak var tab: Tab?

    /// Every frame: an image inside an ad or a map embed is still an image.
    /// Only a genuine <img> with something to point at is worth the trip —
    /// a broken one, or a 1×1 tracking pixel, isn't worth a menu at all.
    ///
    /// Fork (page-tools): the link under the pointer too, if any, for Copy
    /// Link without its trackers (`clean`) and the image menu's link items.
    static let watch = """
    (function () {
      if (window.__officeImages) return;
      window.__officeImages = true;
      document.addEventListener('contextmenu', function (e) {
        var a = e.target && e.target.closest ? e.target.closest('a[href], area[href]') : null;
        var link = a && typeof a.href === 'string' ? a.href : '';
        var m = e.target && e.target.closest ? e.target.closest('video, audio') : null;
        var sel = String(window.getSelection ? window.getSelection() : '').slice(0, 5000);
        var media = m ? (m.currentSrc || m.src || '') : '';
        var el = e.target;
        while (el && el.tagName !== 'IMG') el = el.parentElement;
        if (!el || !el.currentSrc || el.naturalWidth < 2) {
          window.webkit.messageHandlers.officeImages.postMessage({ link: link, sel: sel, media: media });
          return;
        }
        e.preventDefault();
        window.webkit.messageHandlers.officeImages.postMessage({ src: el.currentSrc, link: link, sel: sel });
      }, true);
    })();
    """

    /// Fork (page-tools): the link the last right-click was on, and when.
    @MainActor private static var link: (url: URL, at: TimeInterval)?

    /// That link, if the right-click was just now: a page that kept the
    /// event from Copper's listener must not get an older link copied.
    @MainActor static var recentLink: URL? {
        guard let link, ProcessInfo.processInfo.systemUptime - link.at < 2 else { return nil }
        return link.url
    }

    /// Fork (page-tools): WebKit's own Copy Link, in the menu it is about to
    /// show (PageView.willOpenMenu), swapped for one that copies the link
    /// without its trackers (Fork/CleanLinks.swift). Its place and title stay.
    @MainActor static func clean(_ menu: NSMenu) {
        guard let url = recentLink,
              let at = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierCopyLink" })
        else { return }
        let webkit = menu.items[at]
        let ours = ImageMenuItem(webkit.title) { CleanLinks.copy(url) }
        ours.identifier = webkit.identifier
        menu.removeItem(at: at)
        menu.insertItem(ours, at: at)
    }

    /// WebKit's own Search with Google goes through the system's web-search
    /// service, which opens the default browser; this one searches the
    /// selection with Copper's engine, in a new tab next to the page.
    @MainActor static func searchHere(_ menu: NSMenu, from view: WKWebView) {
        guard let at = menu.items.firstIndex(where: { $0.identifier?.rawValue == "WKMenuItemIdentifierSearchWeb" }),
              let browser = Windows.all.first(where: { $0.tabs.contains { $0.built === view } })
        else { return }
        let noted = ContextActions.clicked
        let sel = noted.view.view === view && ProcessInfo.processInfo.systemUptime - noted.at < 2 ? noted.info["sel"] : nil
        let engine = SearchEngines.current
        let ours = ImageMenuItem("Search with \(engine.name)") { [weak browser, weak view] in
            @MainActor func go(_ text: String?) {
                let words = (text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty, let url = engine.url(for: words) else { return }
                browser?.open(url, foreground: true)
            }
            if let sel, !sel.isEmpty { return go(sel) }
            // The listener missed it (a page that stops the event): ask the page now.
            view?.evaluateJavaScript("String(window.getSelection())") { value, _ in
                let text = value as? String
                MainActor.assumeIsolated { go(text) } // WebKit answers on the main thread
            }
        }
        ours.identifier = menu.items[at].identifier
        menu.removeItem(at: at)
        menu.insertItem(ours, at: at)
    }

    func userContentController(
        _ controller: WKUserContentController,
        didReceive message: WKScriptMessage
    ) {
        guard let body = message.body as? [String: Any] else { return }
        MainActor.assumeIsolated {
            ContextActions.note(body, from: message.webView) // Fork (ctx-actions): what right-click actions are handed
            ImageRelay.link = (body["link"] as? String).flatMap(URL.init(string:)).map { (url: $0, at: ProcessInfo.processInfo.systemUptime) }
        }
        guard let src = body["src"] as? String,
              let url = URL(string: src)
        else { return }
        MainActor.assumeIsolated { [weak self] in
            guard let self, let tab else { return }
            tab.onImageMenu?(tab, url)
        }
    }
}

extension Browser {
    /// The menu itself, popped where the pointer already is — the click that
    /// asked for this one happened a moment ago, in JavaScript, with no
    /// native event left to hang an NSMenu off of.
    func showImageMenu(for tab: Tab, at url: URL) {
        guard let webView = tab.built else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        // Fork (page-tools): an image inside a link is the link's too.
        if let link = ImageRelay.recentLink {
            menu.addItem(ImageMenuItem("Open Link in New Tab") { [weak self] in
                self?.open(link, foreground: true)
            })
            menu.addItem(ImageMenuItem("Copy Link") { CleanLinks.copy(link) })
            menu.addItem(.separator())
        }
        menu.addItem(ImageMenuItem("Open Image in New Tab") { [weak self] in
            self?.open(url, foreground: true)
        })
        menu.addItem(.separator())
        menu.addItem(ImageMenuItem("Copy Image") { [weak self] in
            self?.copyImage(at: url)
        })
        menu.addItem(ImageMenuItem("Download Image") { [weak self] in
            self?.downloadImage(at: url, from: webView)
        })
        menu.addItem(.separator())
        menu.addItem(ImageMenuItem("Copy Image Address") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(url.absoluteString, forType: .string)
        })

        ContextActions.add(to: menu, from: webView) // Fork (ctx-actions)

        let screen = NSEvent.mouseLocation
        guard let window = webView.window else { return }
        let atWindow = window.convertPoint(fromScreen: screen)
        let atView = webView.convert(atWindow, from: nil)
        menu.popUp(positioning: nil, at: atView, in: webView)
    }

    /// Fetched once, written as an actual image rather than a reference to
    /// one — an NSImage hands a receiving app real bytes to choose from
    /// (TIFF, PNG, whatever it asks for), which is the thing a pasteboard
    /// promise doesn't always give it back on a paste.
    func copyImage(at url: URL) {
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let image = NSImage(data: data)
            else {
                announce("Couldn't copy that image")
                return
            }
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([image])
            announce("Image copied")
        }
    }

    /// The same WKDownload this app already knows how to finish — asked for
    /// directly, since a context menu's "Download Image" never reaches
    /// WKNavigationDelegate to ask for one on its own.
    func downloadImage(at url: URL, from webView: WKWebView) {
        webView.startDownload(using: URLRequest(url: url)) { [weak self] download in
            self?.keep(download)
        }
    }
}

/// A menu item that runs a closure. NSMenuItem wants a target and a
/// selector; being both itself is simpler here than a second object to
/// keep alive alongside it.
private final class ImageMenuItem: NSMenuItem {
    private let act: () -> Void

    init(_ title: String, act: @escaping () -> Void) {
        self.act = act
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
    }

    required init(coder: NSCoder) { fatalError() }

    @objc private func run() { act() }
}
