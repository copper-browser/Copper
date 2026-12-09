import SwiftUI
import WebKit

// A site's own icon, for the tabs that are set to wear one.
//
// WebKit doesn't hand these over, so the page is asked what it declares and
// the best of those is fetched once and kept as a small PNG next to the
// history. A tab brought back from yesterday's session has its icon before it
// has a page; a tab on a site never seen before shows a letter until the icon
// arrives, which is a second or so.

@MainActor
final class Favicons {
    static let shared = Favicons()

    /// Called with a host and its icon whenever one arrives, so every tab on
    /// that host can put it on at once.
    var arrived: ((String, NSImage) -> Void)?

    private var memory: [String: NSImage] = [:]
    private var busy: Set<String> = []
    private var missing: Set<String> = []
    /// Keys confirmed fresh this session, plus hosts confirmed to have no dark variant,
    /// avoiding stat() and JS probe IPC on every same-host page finish.
    private var freshKeys: Set<String> = []
    private var noDarkVariant: Set<String> = []
    /// Fork (new-tab-launcher): keys with no file on disk; see `known`.
    private var absent: Set<String> = []

    private static var folder: URL { Store.folder.appendingPathComponent("icons", isDirectory: true) }
    private static func file(_ key: String) -> URL { folder.appendingPathComponent(key + ".png") }

    /// Whether the chrome is dark right now. A site that declares an icon
    /// for `prefers-color-scheme: dark` is asked for that one, and it is
    /// kept apart from the light one, so switching looks switches icons.
    static var dark: Bool {
        NSApp.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    }

    /// The name an icon is kept under: the host, with a suffix for the dark
    /// variant a site offered. Sites without one keep one file for both.
    private static func key(_ host: String, dark: Bool) -> String { dark ? host + "@dark" : host }

    /// What is already known, and nothing fetched. In the dark, the dark
    /// variant when there is one, the ordinary icon otherwise.
    func cached(_ host: String) -> NSImage? {
        if Favicons.dark, let hit = known(Favicons.key(host, dark: true)) { return hit }
        return known(host)
    }

    private func known(_ key: String) -> NSImage? {
        if let hit = memory[key] { return IconInk.legible(hit, dark: Favicons.dark) } // Fork (icon-ink): a one-colour glyph in this look's ink
        // Fork (new-tab-launcher): a file found missing once is not looked
        // for again. ⌘T draws a mark for every row on every keystroke, and
        // in the dark each one asks for an "@dark" file most sites never
        // had — a failed disk read per row per redraw. An icon that arrives
        // later goes into `memory`, which is read first.
        guard !absent.contains(key) else { return nil }
        // Fork (navperf): read when first drawn, not here — a session coming
        // back asks for every tab's icon in the launch's first pass (~25 ms
        // of disk and decoding for 250 tabs), and only one space is on screen.
        let file = Favicons.file(key)
        guard FileManager.default.fileExists(atPath: file.path) else { absent.insert(key); return nil }
        let image = NSImage(byReferencing: file)
        memory[key] = image
        // Fork (icon-ink): whether it is a glyph to ink, from beside the file
        // or read off the main thread (Fork/IconInk.swift).
        IconInk.read(image, at: file)
        return IconInk.legible(image, dark: Favicons.dark) // Fork (icon-ink)
    }

    private static func fresh(_ key: String) -> Bool {
        guard let stamp = try? file(key).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        else { return false }
        return Date().timeIntervalSince(stamp) < 7 * 86_400
    }

    /// The look changed: every tab puts on the icon that goes with it, and
    /// asks again for one where the site may have a variant not yet seen.
    func relook(_ tabs: [Tab]) {
        missing = []
        noDarkVariant = []
        for tab in tabs {
            if let mark = CanvasTabs.mark(for: tab.pending ?? tab.address) { tab.icon = mark; continue } // Fork (canvas-hooks): the Canvas mark, in either look
            guard let host = tab.address?.host()?.lowercased() else { continue }
            tab.icon = cached(host)
            fetch(for: tab)
        }
    }

    /// An icon from somewhere else — another browser's cache, at import —
    /// kept as if the site had handed it over, unless one is already here.
    func adopt(_ data: Data, for host: String) async {
        guard cached(host) == nil, case let (image, tone)? = await Favicons.square(data) else { return }
        memory[host] = image
        IconInk.learn(image, tone: tone) // Fork (icon-ink)
        Favicons.keep(image, for: host, tone: tone)
        arrived?(host, IconInk.legible(image, dark: Favicons.dark)) // Fork (icon-ink)
    }

    /// Asks the page which icon it wants to be known by, fetches it, and keeps
    /// it. Nothing happens if a fresh one is already on disk.
    func fetch(for tab: Tab) {
        guard let url = tab.address, let host = url.host()?.lowercased(),
              url.scheme?.hasPrefix("http") == true
        else { return }

        let dark = Favicons.dark
        let wantedKey = Favicons.key(host, dark: dark)
        let effectiveKey = (dark && noDarkVariant.contains(host)) ? host : wantedKey
        // Fresh and right for this look: nothing to do. In the dark, a fresh
        // light icon is not enough on its own — the site may offer a dark
        // one that has never been asked for — so the page is asked once.
        if (freshKeys.contains(effectiveKey) || Favicons.fresh(effectiveKey)), let known = known(effectiveKey) {
            freshKeys.insert(effectiveKey)
            if tab.icon !== known { tab.icon = known }
            return
        }
        guard !busy.contains(host), !missing.contains(host) else { return }
        busy.insert(host)

        tab.web.evaluateJavaScript(Favicons.probe) { [weak self, weak tab] answer, _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let declared = (answer as? [[String: String]]) ?? []
                let offersDark = declared.contains { Favicons.media($0["media"]) == .dark }
                let wantDark = dark && offersDark
                if dark && !offersDark { self.noDarkVariant.insert(host) }
                let key = Favicons.key(host, dark: wantDark)
                // No dark variant here after all, and the ordinary one is
                // fresh: it is the one to wear.
                if !wantDark, (self.freshKeys.contains(key) || Favicons.fresh(key)), let known = self.known(key) {
                    self.freshKeys.insert(key)
                    if tab?.icon !== known { tab?.icon = known }
                    self.busy.remove(host)
                    return
                }
                let candidates = Favicons.rank(declared, page: url, dark: wantDark)
                let shy = tab?.shy ?? false
                Task { await self.download(candidates, host: host, key: key, shy: shy) }
            }
        }
    }

    private enum Scheme { case any, light, dark }

    /// What a `media` attribute says about the scheme, if anything.
    private static func media(_ value: String?) -> Scheme {
        let text = (value ?? "").lowercased()
        if text.contains("prefers-color-scheme") {
            if text.contains("dark") { return .dark }
            if text.contains("light") { return .light }
        }
        return .any
    }

    private func download(_ candidates: [URL], host: String, key: String, shy: Bool) async {
        defer { busy.remove(host) }
        let session = URLSession(configuration: {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 8
            return config
        }())
        // Fork (perf): a session not invalidated is never freed.
        defer { session.finishTasksAndInvalidate() }
        for candidate in candidates {
            guard let (data, response) = try? await session.data(from: candidate),
                  (response as? HTTPURLResponse).map({ (200..<300).contains($0.statusCode) }) ?? true,
                  data.count > 60, data.count < 2_000_000
            else { continue }
            guard case let (image, tone)? = await Favicons.square(data) else { continue }
            memory[key] = image
            IconInk.learn(image, tone: tone) // Fork (icon-ink)
            if !shy { Favicons.keep(image, for: key, tone: tone) }
            arrived?(host, IconInk.legible(image, dark: Favicons.dark)) // Fork (icon-ink)
            return
        }
        // Not asked again this session: hammering a site for an icon it
        // doesn't have is exactly the kind of thing a quiet browser doesn't do.
        missing.insert(host)
    }

    /// Decoded and drawn into a square off the main thread — an .ico can hold
    /// a dozen sizes and take a moment to unpack. Fork (icon-ink): with its
    /// tone, read there too (Fork/IconInk.swift).
    private static func square(_ data: Data) async -> (NSImage, Int)? {
        await Task.detached(priority: .utility) { () -> (NSImage, Int)? in
            guard let image = NSImage(data: data), image.isValid,
                  image.size.width > 0, image.size.height > 0
            else { return nil }
            let side: CGFloat = 64
            let out = NSImage(size: NSSize(width: side, height: side))
            out.lockFocus()
            NSGraphicsContext.current?.imageInterpolation = .high
            let scale = min(side / image.size.width, side / image.size.height)
            let w = image.size.width * scale
            let h = image.size.height * scale
            image.draw(
                in: NSRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h),
                from: .zero,
                operation: .sourceOver,
                fraction: 1
            )
            out.unlockFocus()
            return (out, IconInk.code(IconInk.tone(of: out)))
        }.value
    }

    private static func keep(_ image: NSImage, for key: String, tone: Int) {
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:])
        else { return }
        let file = Favicons.file(key)
        DispatchQueue.global(qos: .utility).async {
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? png.write(to: file, options: .atomic)
            IconInk.keep(tone, at: file) // Fork (icon-ink)
        }
    }

    /// Best first. A crisp icon around 32–64 pixels is what a tab wants; the
    /// touch icon is a fine second; the file at the root is the fallback every
    /// site has had since 1999.
    private static func rank(_ declared: [[String: String]], page: URL, dark: Bool) -> [URL] {
        var scored: [(URL, Int)] = []
        for entry in declared {
            guard let href = entry["href"], let url = URL(string: href),
                  url.scheme?.hasPrefix("http") == true
            else { continue }
            let rel = entry["rel"] ?? ""
            let sizes = entry["sizes"] ?? ""
            let type = entry["type"] ?? ""
            // An icon meant for the other scheme is the last resort; one
            // meant for this scheme comes first whatever its size.
            let scheme = media(entry["media"])
            if scheme == (dark ? .light : .dark) { continue }
            var score = 25
            if rel.contains("apple-touch") { score = 40 }
            if let px = sizes.split(separator: " ").compactMap({ Int($0.split(separator: "x").first ?? "") }).max() {
                switch px {
                case ..<24: score = 10
                case 24..<48: score = 45
                case 48..<128: score = 50
                case 128..<260: score = 42
                default: score = 20
                }
            }
            if sizes == "any" || type.contains("svg") || url.pathExtension.lowercased() == "svg" { score = 35 }
            if scheme != .any { score += 40 }
            scored.append((url, score))
        }
        var list = scored.sorted { $0.1 > $1.1 }.map(\.0)
        if let host = page.host(), let root = URL(string: "\(page.scheme ?? "https")://\(host)/favicon.ico") {
            list.append(root)
        }
        // The same address twice is a wasted request.
        var seen = Set<String>()
        return list.filter { seen.insert($0.absoluteString).inserted }
    }

    private static let probe = """
    (function () {
      var out = [];
      var links = document.querySelectorAll('link[rel]');
      for (var i = 0; i < links.length; i++) {
        var l = links[i];
        var rel = (l.getAttribute('rel') || '').toLowerCase();
        if (rel.indexOf('icon') < 0) continue;
        out.push({
          href: l.href,
          rel: rel,
          sizes: (l.getAttribute('sizes') || '').toLowerCase(),
          type: (l.getAttribute('type') || '').toLowerCase(),
          media: (l.getAttribute('media') || '').toLowerCase()
        });
      }
      return out;
    })();
    """
}

/// What stands for a page when there is no room for its title: the site's
/// icon if there is one, and a plain globe until there is (Fork, polish r5:
/// never a letter — `Marks` asks the site hard for its real icon first).
struct Mark: View {
    let icon: NSImage?
    var size: CGFloat = 16
    var dim = false

    var body: some View {
        Group {
            if let icon {
                Image(nsImage: icon)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: size, height: size)
                    .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            } else {
                Globe(size: size, ink: Palette.muted)
            }
        }
        // Fork (uichrome): asleep is a little greyer and 0.6 (was 0.45, too faint to tell sites apart)
        .saturation(dim ? 0.7 : 1)
        .opacity(dim ? 0.6 : 1)
        .transition(.opacity)
        .animation(Motion.quick, value: icon == nil)
    }
}

/// Fork (polish r5): a site with no icon yet — a neutral globe, the size of
/// an icon, in the surface's quiet ink. Never a letter tile.
struct Globe: View {
    let size: CGFloat
    let ink: Color

    var body: some View {
        Image(systemName: "globe")
            .font(.system(size: size * 0.8, weight: .regular))
            .foregroundStyle(ink)
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
