import CoreGraphics
import Foundation
import WebKit

// browser_gate's eyes: whether a human check is on a tab, and where.
//
// Three signals, cheapest first, all read from outside the check:
//   - a vendor's frame (GateProviders): the page's iframes, each with its
//     address and box, matched against the table. Only frames that are
//     drawn count — reCAPTCHA keeps its challenge frame on the page, hidden,
//     long before anyone opens it, and an invisible badge asks nothing;
//   - the tile signature, for checks no table knows: a square grid of 3×3 or
//     4×4 same-sized, evenly spaced tiles that are not links, exactly that
//     big (a photo wall is a grid that keeps going), one short line of text
//     just above it and a control just below. A product gallery fails on the
//     links, a captioned one on its row spacing, a thumbnail wall on its size;
//   - the page's own words, when the whole page is a check (Read.humanCheck:
//     its title, or its text when that is short).
//
// The page script only measures: boxes of iframes, of square candidate
// tiles, of short text lines and of controls. Which of them make a check is
// decided here in Swift (`grid`), where it is tested without a browser.
// The script never reads inside a vendor's frame, never reads what a tile
// shows, and never returns the page's words except the title and a short
// page's text, which only feed Read.humanCheck.

extension Tools {
enum GateDetect {
    /// What one document said: its title and short text, its iframes, and
    /// the boxes the tile signature is made of — viewport CSS pixels.
    struct Scan: Equatable {
        var title = ""
        var text = ""
        var frames: [Frame] = []
        /// Boards painted into one element (a canvas), biggest first.
        var boards: [CGRect] = []
        var tiles: [CGRect] = []
        var lines: [CGRect] = []
        var controls: [CGRect] = []

        struct Frame: Equatable {
            let src: String
            /// Nil when it is not drawn: hidden, see-through, tiny or off screen.
            let rect: CGRect?
        }

        /// The script's answer, as WebKit hands it over; nil when it isn't one.
        static func parse(_ value: Any?) -> Scan? {
            guard let said = value as? [String: Any] else { return nil }
            var scan = Scan()
            scan.title = said["title"] as? String ?? ""
            scan.text = said["text"] as? String ?? ""
            scan.boards = (said["boards"] as? [[String: Any]] ?? []).compactMap { rect($0) }
                .sorted { $0.width * $0.height > $1.width * $1.height }
            scan.frames = (said["frames"] as? [[String: Any]] ?? []).compactMap { frame in
                guard let src = frame["src"] as? String, !src.isEmpty else { return nil }
                return Frame(src: src, rect: rect(frame["rect"]))
            }
            scan.tiles = (said["tiles"] as? [Any] ?? []).compactMap(rect)
            scan.lines = (said["lines"] as? [Any] ?? []).compactMap(rect)
            scan.controls = (said["controls"] as? [Any] ?? []).compactMap(rect)
            return scan
        }

        static func rect(_ value: Any?) -> CGRect? {
            guard let box = value as? [String: Any],
                  let x = (box["x"] as? NSNumber)?.doubleValue, let y = (box["y"] as? NSNumber)?.doubleValue,
                  let w = (box["w"] as? NSNumber)?.doubleValue, let h = (box["h"] as? NSNumber)?.doubleValue,
                  [x, y, w, h].allSatisfy(\.isFinite), w > 0, h > 0 else { return nil }
            return CGRect(x: x, y: y, width: w, height: h)
        }
    }

    /// One check on the tab.
    struct Finding: Equatable {
        /// GateProviders' id, `tiles` for the signature, `page` for a check page.
        let provider: String
        /// For the person, in the handoff bar.
        let label: String
        let shape: GateProviders.Shape
        /// The check's own frame (f4), when Copper has heard from it.
        let frame: Int?
        /// The frame whose document holds it; nil: the page itself.
        let within: Int?
        /// Its box in `within`'s viewport (the page's when nil), CSS pixels.
        let rect: CGRect?
    }

    /// A tile grid the signature found: its box and its side in tiles (3 or 4).
    struct Grid: Equatable {
        let rect: CGRect
        let size: Int
    }

    // MARK: - the tile signature

    /// The first grid in `tiles` that has the whole signature, or nil.
    static func grid(tiles: [CGRect], lines: [CGRect], controls: [CGRect]) -> Grid? {
        var grouped = Set<Int>()
        for (i, seed) in tiles.enumerated() where !grouped.contains(i) {
            let tol = max(3, seed.width * 0.06)
            let same = tiles.indices.filter { abs(tiles[$0].width - seed.width) <= tol && abs(tiles[$0].height - seed.height) <= tol }
            grouped.formUnion(same)
            guard same.count >= 9 else { continue }
            let cells = same.map { tiles[$0] }
            for found in lattices(cells, tol: tol) where line(above: found.rect, lines) && control(below: found.rect, controls, cells: cells) {
                return found
            }
        }
        return nil
    }

    /// Every n×n run (4 first, then 3) of evenly spaced, nearly touching
    /// cells that has all its cells and does not continue past its edges.
    static func lattices(_ cells: [CGRect], tol: CGFloat) -> [Grid] {
        let side = cells.map(\.width).sorted()[cells.count / 2]
        let xs = columns(cells.map(\.minX), tol: tol)
        let ys = columns(cells.map(\.minY), tol: tol)
        func has(_ x: CGFloat, _ y: CGFloat) -> Bool { cells.contains { abs($0.minX - x) <= tol && abs($0.minY - y) <= tol } }
        // From one tile's edge to the next one's: a tile and at most a sixth of one again.
        func spaced(_ step: CGFloat) -> Bool { step >= side - tol && step <= side * 1.16 + tol }
        var out: [Grid] = []
        for n in [4, 3] where xs.count >= n && ys.count >= n {
            for i in 0...(xs.count - n) {
                let run = Array(xs[i..<(i + n)])
                guard let dx = even(run, tol: tol), spaced(dx) else { continue }
                for j in 0...(ys.count - n) {
                    let rows = Array(ys[j..<(j + n)])
                    guard let dy = even(rows, tol: tol), spaced(dy), abs(dy - dx) <= tol else { continue }
                    guard run.allSatisfy({ x in rows.allSatisfy { y in has(x, y) } }) else { continue }
                    // A grid that keeps going is a wall of pictures, not a check.
                    let more = rows.contains { has(run[0] - dx, $0) || has(run[n - 1] + dx, $0) }
                        || run.contains { has($0, rows[0] - dy) || has($0, rows[n - 1] + dy) }
                    guard !more else { continue }
                    let rect = CGRect(x: run[0], y: rows[0], width: run[n - 1] - run[0] + side, height: rows[n - 1] - rows[0] + side)
                    guard rect.width <= 640, rect.height <= 640 else { continue }
                    out.append(Grid(rect: rect, size: n))
                }
            }
        }
        return out
    }

    /// Positions within `tol` of each other as one, smallest first.
    static func columns(_ values: [CGFloat], tol: CGFloat) -> [CGFloat] {
        var out: [CGFloat] = []
        for v in values.sorted() where out.last.map({ v - $0 > tol }) ?? true { out.append(v) }
        return out
    }

    /// The step of an evenly spaced run, or nil when it isn't one.
    static func even(_ run: [CGFloat], tol: CGFloat) -> CGFloat? {
        guard run.count >= 2 else { return nil }
        let steps = zip(run.dropFirst(), run).map { $0 - $1 }
        guard let first = steps.first, steps.allSatisfy({ abs($0 - first) <= tol }) else { return nil }
        return steps.reduce(0, +) / CGFloat(steps.count)
    }

    /// One short line of text ends just above the grid, over it.
    static func line(above grid: CGRect, _ lines: [CGRect]) -> Bool {
        lines.contains { l in
            l.height <= 90 && l.maxY <= grid.minY + 2 && l.maxY >= grid.minY - 160
                && overlap(l, grid) >= 0.4 * min(l.width, grid.width)
        }
    }

    /// A control (Verify, Skip, Next…) starts just below the grid, under it.
    static func control(below grid: CGRect, _ controls: [CGRect], cells: [CGRect]) -> Bool {
        controls.contains { c in
            c.minY >= grid.maxY - 2 && c.minY <= grid.maxY + 160
                && c.midX >= grid.minX - 40 && c.midX <= grid.maxX + 40
                && !cells.contains { abs($0.minX - c.minX) < 2 && abs($0.minY - c.minY) < 2 }
        }
    }

    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat { max(0, min(a.maxX, b.maxX) - max(a.minX, b.minX)) }

    // MARK: - on the tab

    /// Every check on the tab, most pressing first. Throws only when the
    /// page itself can't be read; a frame that doesn't answer is skipped.
    @MainActor
    static func detect(_ web: WKWebView) async throws -> [Finding] {
        let top: Scan
        do {
            guard let said = Scan.parse(try await run(web, in: nil)) else { throw Tools.Failure(text: "the page gave no answer") }
            top = said
        } catch {
            throw Tools.Failure(text: "Couldn't look for a human check: the page can't be read now (\(error.localizedDescription)). Wait for it to load (browser_wait_for) and call again.")
        }
        let frames = await Frames.live(web)
        var found: [Finding] = []

        // The frames each document holds; `within` nil for the page's own.
        func vendors(_ scan: Scan, within: Int?) {
            for frame in scan.frames {
                guard let rect = frame.rect, let match = GateProviders.match(frame.src) else { continue }
                let own = frames.first { $0.info.request.url?.absoluteString == frame.src }
                    ?? frames.first { same($0.info.request.url, frame.src) }
                found.append(Finding(provider: match.row.id, label: match.row.name, shape: match.shape,
                                     frame: own?.number, within: within, rect: rect))
            }
        }
        func tiles(_ scan: Scan, within: Int?) {
            guard let grid = grid(tiles: scan.tiles, lines: scan.lines, controls: scan.controls) else { return }
            found.append(Finding(provider: "tiles", label: "a \(grid.size)×\(grid.size) tile check", shape: .tiles,
                                 frame: within, within: within, rect: grid.rect))
        }

        vendors(top, within: nil)
        tiles(top, within: nil)
        // The page's other documents (a sign-in in its own frame can hold a
        // check), but never the inside of a vendor's: that one is known already.
        for entry in frames.prefix(12) where GateProviders.match(entry.info.request.url) == nil {
            guard let scan = Scan.parse(try? await run(web, in: entry.info)) else { continue }
            vendors(scan, within: entry.number)
            tiles(scan, within: entry.number)
        }
        if found.isEmpty, let words = Read.humanCheck(title: top.title, text: top.text) {
            found.append(Finding(provider: "page", label: "a check page (\(Tools.pageWords(words, limit: 40)))", shape: .page,
                                 frame: nil, within: nil, rect: nil))
        }
        return found.sorted { $0.shape.rank < $1.shape.rank }
    }

    /// The same frame by host and path when its address changed after it was
    /// made (a fragment or a query the widget rewrote).
    static func same(_ url: URL?, _ src: String) -> Bool {
        guard let url, let other = URL(string: src) else { return false }
        return url.host?.lowercased() == other.host?.lowercased() && url.path == other.path
    }

    @MainActor
    static func run(_ web: WKWebView, in frame: WKFrameInfo?) async throws -> Any? {
        try await Page.call(web, "return \(script);", timeout: 1.5,
                            late: "the page took longer than 1.5 s to measure", in: frame)
    }

    /// Measures one document. Self-contained (it needs no helper in the
    /// frame) and read-only: boxes, an iframe's address, the title, and the
    /// text of a short page.
    static let script = #"""
    (function () {
      var W = window.innerWidth, H = window.innerHeight;
      function box(r) { return { x: Math.round(r.left), y: Math.round(r.top), w: Math.round(r.width), h: Math.round(r.height) }; }
      // Drawn: some size, inside the viewport, nothing on the way up hidden or see-through.
      function shown(el, min) {
        var r = el.getBoundingClientRect();
        if (r.width < min || r.height < min || r.right <= 0 || r.bottom <= 0 || r.left >= W || r.top >= H) return null;
        if (getComputedStyle(el).visibility !== 'visible') return null;
        for (var n = el, i = 0; n && n.nodeType === 1 && i < 40; i++) {
          var s = getComputedStyle(n);
          if (s.display === 'none' || parseFloat(s.opacity) < 0.05) return null;
          n = n.parentElement || (n.parentNode && n.parentNode.host) || null;
        }
        return box(r);
      }
      var all = [];
      (function walk(root) {
        var list = root.querySelectorAll('*');
        for (var i = 0; i < list.length && all.length < 15000; i++) {
          all.push(list[i]);
          if (list[i].shadowRoot) walk(list[i].shadowRoot);
        }
      })(document);
      var frames = [], tiles = [], lines = [], controls = [], boards = [], seen = {};
      for (var i = 0; i < all.length; i++) {
        var el = all[i], tag = el.tagName;
        if (tag === 'IFRAME' || tag === 'FRAME') {
          var src = String(el.src || '');
          if (/^https?:/i.test(src) && frames.length < 60) frames.push({ src: src.slice(0, 2000), rect: shown(el, 20) });
          continue;
        }
        var r = el.getBoundingClientRect();
        if (r.width < 8 || r.height < 8 || r.right <= 0 || r.bottom <= 0 || r.left >= W || r.top >= H) continue;
        // A board painted into one element: the vendors draw the whole grid
        // into a canvas, so there are no tile elements to measure.
        if (boards.length < 8 && (tag === 'CANVAS' || tag === 'IMG' || tag === 'SVG')
            && r.width >= 120 && r.height >= 120 && r.width * r.height >= 20000) {
          var b = shown(el, 100);
          if (b && b.w * b.h >= 20000) boards.push(b);
        }
        var control = tag === 'BUTTON' || (tag === 'INPUT' && /^(submit|button|image)$/i.test(el.type || '')) || el.getAttribute('role') === 'button';
        var side = Math.max(r.width, r.height);
        if (tiles.length < 400 && side >= 30 && side <= 220 && Math.abs(r.width - r.height) <= side * 0.12) {
          var pickable = tag === 'IMG' || tag === 'CANVAS' || tag === 'TD' || control || el.hasAttribute('tabindex')
            || (getComputedStyle(el).backgroundImage || 'none') !== 'none';
          if (pickable && !el.closest('a[href]')) {
            var t = shown(el, 30);
            var key = t && (t.x + ',' + t.y + ',' + t.w + ',' + t.h);
            if (t && !seen[key]) { seen[key] = 1; tiles.push(t); }
          }
        }
        if (control && controls.length < 200) { var c = shown(el, 8); if (c) controls.push(c); }
        if (lines.length < 300 && r.height <= 90) {
          var own = '';
          for (var k = el.firstChild; k; k = k.nextSibling) if (k.nodeType === 3) own += k.nodeValue;
          own = own.replace(/\s+/g, ' ').trim();
          if (own.length >= 3 && own.length <= 160) { var l = shown(el, 8); if (l) lines.push(l); }
        }
      }
      var text = document.body ? String(document.body.innerText || '') : '';
      return { title: String(document.title || ''), text: text.slice(0, 1600), frames: frames, tiles: tiles, lines: lines, controls: controls, boards: boards };
    })()
    """#
}
}
