import AppKit
import Foundation
import Testing
import WebKit
@testable import Search

// browser_gate finds a human check and hands it to the user (Gate.swift).
// The vendor table and the tile signature on their own, then the page script
// on real pages (Fixtures/gate): which frames count, which grids do.

private typealias P = Tools.GateProviders
private typealias D = Tools.GateDetect

// MARK: - the vendor table

@Test("A vendor's check is known part by part; other frames, look-alike hosts and other schemes are left alone")
func gateProvidersKnowTheirFramesAndLeaveOthersAlone() {
    // gate providers know each part of a vendors check
    do {
        #expect(P.match("https://www.google.com/recaptcha/api2/anchor?ar=1&k=key&size=normal")?.shape == .checkbox)
        #expect(P.match("https://www.google.com/recaptcha/api2/bframe?hl=en&k=key")?.shape == .challenge)
        #expect(P.match("https://www.recaptcha.net/recaptcha/enterprise/bframe?k=key")?.row.id == "recaptcha")
        #expect(P.match("https://newassets.hcaptcha.com/captcha/v1/x/static/hcaptcha.html#frame=checkbox&id=1")?.shape == .checkbox)
        #expect(P.match("https://newassets.hcaptcha.com/captcha/v1/x/static/hcaptcha.html#frame=challenge&id=1")?.shape == .challenge)
        #expect(P.match("https://challenges.cloudflare.com/cdn-cgi/challenge-platform/h/b/turnstile/if/ov2/av0/rcv/x/normal/auto/")?.row.id == "turnstile")
        #expect(P.match("https://client-api.arkoselabs.com/fc/gc/?token=x")?.shape == .challenge)
        #expect(P.match("https://geo.captcha-delivery.com/captcha/?initialCid=x")?.row.id == "datadome")
    }
    // gate providers leave other frames alone
    do {
        // A badge that asks nothing.
        #expect(P.match("https://www.google.com/recaptcha/api2/anchor?k=key&size=invisible") == nil)
        #expect(P.match("https://newassets.hcaptcha.com/captcha/v1/x/static/hcaptcha.html#frame=checkbox-invisible") == nil)
        // The same hosts' other frames, look-alike hosts, other schemes.
        #expect(P.match("https://www.google.com/maps/embed?pb=x") == nil)
        #expect(P.match("https://www.youtube.com/embed/x") == nil)
        #expect(P.match("https://notgoogle.com/recaptcha/api2/anchor?size=normal") == nil)
        #expect(P.match("https://hcaptcha.com.evil.test/captcha/v1/") == nil)
        #expect(P.match("about:blank") == nil)
        #expect(P.match("javascript:void(0)") == nil)
        // Ids are the transcript's: one each.
        #expect(Set(P.table.map(\.id)).count == P.table.count)
    }
}

// MARK: - the tile signature

/// An n×m grid of `side` tiles `gap` apart (rows `rowGap` apart), with its
/// instruction line above and a control below unless told otherwise.
private func board(_ n: Int, rows: Int? = nil, side: CGFloat = 100, gap: CGFloat = 4, rowGap: CGFloat? = nil,
                   line: Bool = true, control: Bool = true) -> (tiles: [CGRect], lines: [CGRect], controls: [CGRect]) {
    let x0: CGFloat = 50, y0: CGFloat = 120
    var tiles: [CGRect] = []
    for r in 0..<(rows ?? n) {
        for c in 0..<n {
            tiles.append(CGRect(x: x0 + CGFloat(c) * (side + gap), y: y0 + CGFloat(r) * (side + (rowGap ?? gap)), width: side, height: side))
        }
    }
    let width = CGFloat(n) * side + CGFloat(n - 1) * gap
    let bottom = tiles.map(\.maxY).max() ?? y0
    return (tiles,
            line ? [CGRect(x: x0, y: y0 - 60, width: width, height: 56)] : [],
            control ? [CGRect(x: x0 + width - 80, y: bottom + 10, width: 80, height: 32)] : [])
}

@Test("The tile signature finds three and four square grids and needs the whole signature; the scan reads what the script says")
func tileSignatureAndScanParsing() {
    // the tile signature finds three and four square grids
    do {
        let three = board(3)
        #expect(D.grid(tiles: three.tiles, lines: three.lines, controls: three.controls) == D.Grid(rect: CGRect(x: 50, y: 120, width: 308, height: 308), size: 3))
        let four = board(4, side: 90, gap: 8)
        #expect(D.grid(tiles: four.tiles, lines: four.lines, controls: four.controls)?.size == 4)
        // Shuffled, and with a few strays of another size: the same grid.
        let strays = [CGRect(x: 600, y: 40, width: 40, height: 40), CGRect(x: 10, y: 10, width: 150, height: 150)]
        #expect(D.grid(tiles: (three.tiles + strays).shuffled(), lines: three.lines, controls: three.controls)?.size == 3)
    }
    // the tile signature needs the whole signature
    do {
        func none(_ b: (tiles: [CGRect], lines: [CGRect], controls: [CGRect]), _ why: Comment) {
            #expect(D.grid(tiles: b.tiles, lines: b.lines, controls: b.controls) == nil, why)
        }
        none(board(3, line: false), "no instruction line above")
        none(board(3, control: false), "no control below")
        none(board(3, rowGap: 30), "rows further apart than columns: captioned cards")
        none(board(3, rows: 5), "a grid that keeps going: a photo wall")
        none(board(4, rows: 6, side: 40, gap: 3), "a thumbnail wall")
        none(board(3, side: 100, gap: 40), "tiles far apart")
        none(board(3, side: 215), "too big to be one check")
        var holed = board(3)
        holed.tiles.remove(at: 4)
        none(holed, "a cell missing")
    }
    // the scan reads what the script says
    do {
        let said: [String: Any] = [
            "title": "T", "text": "x",
            "frames": [
                ["src": "https://a.test/", "rect": ["x": 1, "y": 2, "w": 3, "h": 4]] as [String: Any],
                ["src": "https://b.test/", "rect": NSNull()] as [String: Any],
                ["src": ""] as [String: Any],
            ] as [[String: Any]],
            "tiles": [["x": 0, "y": 0, "w": 50, "h": 50], ["x": 0, "y": 0, "w": 0, "h": 50], "junk"] as [Any],
            "lines": [Any](), "controls": [["x": 0, "y": 0, "w": 60, "h": 20]],
        ]
        let scan = D.Scan.parse(said)
        #expect(scan?.frames == [D.Scan.Frame(src: "https://a.test/", rect: CGRect(x: 1, y: 2, width: 3, height: 4)), D.Scan.Frame(src: "https://b.test/", rect: nil)])
        #expect(scan?.tiles == [CGRect(x: 0, y: 0, width: 50, height: 50)])
        #expect(scan?.controls.count == 1)
        #expect(D.Scan.parse("not a scan") == nil)
    }
}

// MARK: - on real pages (Fixtures/gate)

@MainActor
private final class Loaded: NSObject, WKNavigationDelegate {
    var done: CheckedContinuation<Void, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { done?.resume(); done = nil }
}

@MainActor private var kept: [AnyObject] = []
/// One 800×600 page in a window (so it lays out and draws) for every fixture:
/// WebKit starts once, not once per fixture.
@MainActor private var shared: WKWebView?

@MainActor
private func fixture(_ name: String) async throws -> WKWebView {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: "html", subdirectory: "Fixtures/gate"))
    let html = try String(contentsOf: url, encoding: .utf8)
    if shared == nil {
        let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
        let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = web
        window.orderBack(nil)
        kept.append(window)
        shared = web
    }
    let web = try #require(shared)
    let loaded = Loaded()
    web.navigationDelegate = loaded
    await withCheckedContinuation { c in loaded.done = c; web.loadHTMLString(html, baseURL: URL(string: "https://gate.test/")) }
    kept.append(loaded)
    return web
}

/// Serialized: the fixtures take turns in the one page.
@MainActor @Suite("browser_gate: on real pages", .serialized)
struct GatePageTests {
    @Test func gateFindsDrawnVendorFramesAndTileChecksNoTableKnows() async throws {
        // The box and the open challenge; not the hidden challenge frame, the
        // invisible badge, the video or the map. The open challenge first.
        let found = try await D.detect(try await fixture("frames"))
        #expect(found.map(\.provider) == ["hcaptcha", "recaptcha"])
        #expect(found.map(\.shape) == [.challenge, .checkbox])
        #expect(found.map(\.rect) == [CGRect(x: 380, y: 20, width: 400, height: 500), CGRect(x: 20, y: 120, width: 304, height: 78)])
        #expect(found.allSatisfy { $0.within == nil })

        let tiles = try await D.detect(try await fixture("tiles"))
        #expect(tiles.map(\.provider) == ["tiles"])
        #expect(tiles.first?.rect == CGRect(x: 40, y: 90, width: 386, height: 386))
        #expect(tiles.first?.label == "a 3×3 tile check")
    }

    @Test func galleriesWallsAndArticlesAreNotChecksButACheckPageIs() async throws {
        let web = try await fixture("gallery")
        // The captioned cards and the wall were measured (the links never are):
        // the signature, not the script, is what says no.
        let scan = try #require(D.Scan.parse(try await D.run(web, in: nil)))
        #expect(scan.tiles.count == 9 + 24)
        #expect(try await D.detect(web).isEmpty)

        // A check page is one, and an article about them is not.
        let page = try await D.detect(try await fixture("interstitial"))
        #expect(page.map(\.provider) == ["page"])
        #expect(page.first?.shape == .page)
        #expect(try await D.detect(try await fixture("article")).isEmpty)
    }
}
