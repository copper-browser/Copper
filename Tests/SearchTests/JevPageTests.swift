import AppKit
import Foundation
import Testing
import WebKit
@testable import Search

// Jev's page script (Tools.Ultrafast.script) on a real page: what `deep`
// reads and where it acts, and what `calm` lets the settle ignore. Three
// tests, three pages: each WebKit spawn is slow, so related checks share one.

private typealias U = Tools.Ultrafast

@MainActor
private final class Loaded: NSObject, WKNavigationDelegate {
    var done: CheckedContinuation<Void, Never>?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { done?.resume(); done = nil }
}

@MainActor private var kept: [AnyObject] = []

@MainActor
private func page(_ html: String) async -> WKWebView {
    let web = WKWebView(frame: NSRect(x: 0, y: 0, width: 800, height: 600))
    // In a window, so the page draws and gets frames. A panel: kept open, an NSWindow would make
    // LaunchWindowTests' "app has an open window" question true for the whole run.
    let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600), styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = web
    window.orderBack(nil)
    let loaded = Loaded()
    web.navigationDelegate = loaded
    await withCheckedContinuation { c in loaded.done = c; web.loadHTMLString(html, baseURL: URL(string: "https://jev.test/")) }
    kept += [window, loaded]
    return web
}

private let framed = """
<html><body style="margin:0">
<button id="top">Top button</button>
<div id="host"></div>
<iframe id="f" style="position:absolute; left:100px; top:200px; width:300px; height:150px; border:5px solid black; padding:0"
  srcdoc="<body style='margin:0'><input id='q' placeholder='Frame field' style='position:absolute;left:10px;top:20px;width:120px;height:20px;box-sizing:border-box'></body>"></iframe>
<script>
  const root = document.getElementById('host').attachShadow({mode: 'open'});
  root.innerHTML = '<button id="inner">Shadow button</button>';
  root.getElementById('inner').addEventListener('click', () => { window.shadowClicked = true; });
</script>
</body></html>
"""

private func labels(_ obs: [String: Any]?) -> [String] {
    ((obs?["actions"] as? [[String: Any]]) ?? []).compactMap { $0["label"] as? String }
}

/// One page: `deep` reads and acts in shadow roots and frames, `calm`'s filter on
/// real mutation records, and an input bound to a document that is gone.
@MainActor @Test func deepReadsFramesCalmSettleAndInputsStayInTheDocumentRead() async throws {
    let web = await page(framed)

    // `calm`'s filter on real mutation records: a class written with the value it
    // had is no change, a second style write within 200 ms is not one either, a
    // real class change and the first style write are; without calm all count.
    _ = try await U.js(web, "(document.body.insertAdjacentHTML('beforeend', \"<div id='a' class='x'>a</div><div id='b'>b</div>\"), true)")
    let counted = try await U.js(web, """
    (() => { const a = document.getElementById('a'), b = document.getElementById('b');
      const o = new MutationObserver(() => {}); o.observe(document.body, {subtree: true, attributes: true, attributeOldValue: true});
      a.setAttribute('class', 'x'); b.style.width = '10px'; b.style.width = '11px';
      const records = o.takeRecords(); a.setAttribute('class', 'y'); records.push(...o.takeRecords()); o.disconnect();
      const calm = window.__jevFast.change(true), plain = window.__jevFast.change(false);
      return [records.filter(calm).length, records.filter(plain).length]; })()
    """) as? [NSNumber]
    #expect(counted?.map(\.intValue) == [2, 4])

    let flat = try await U.js(web, "window.__jevFast.observe(undefined, {deep: false})") as? [String: Any]
    #expect(labels(flat).contains("Top button"))
    #expect(!labels(flat).contains("Shadow button") && !labels(flat).contains("Frame field"))

    let deep = try await U.js(web, "window.__jevFast.observe(undefined, {deep: true})") as? [String: Any]
    let actions = (deep?["actions"] as? [[String: Any]]) ?? []
    #expect(labels(deep).contains("Top button") && labels(deep).contains("Shadow button"))
    // The frame's field, at its place on the top page: frame 100+5 border, field 10 → x 115…235.
    let field = try #require(actions.first { $0["label"] as? String == "Frame field" && $0["kind"] as? String == "fill" })
    let rect = try #require(field["rect"] as? [String: Any])
    #expect((rect["x"] as? NSNumber)?.doubleValue == 115 && (rect["y"] as? NSNumber)?.doubleValue == 225)

    // act's point: the field's centre on the top page, hit-tested in its own frame.
    let point = try #require(try await U.js(web, "window.__jevFast.resolve(\(U.encode(field)))") as? [String: Any])
    #expect((point["x"] as? NSNumber)?.doubleValue == 175 && (point["y"] as? NSNumber)?.doubleValue == 235)
    // typing goes into the frame's field
    let node = try #require((field["node"] as? NSNumber)?.intValue)
    let held = try await U.js(web, "window.__jevFast.insert(\(node), 'hello')") as? String
    #expect(held == "hello")
    #expect(try await U.js(web, "document.getElementById('f').contentDocument.getElementById('q').value") as? String == "hello")

    // a shadow root's button resolves (hit-tested in its own tree) and takes a click
    let button = try #require(actions.first { $0["label"] as? String == "Shadow button" })
    #expect(try await U.js(web, "window.__jevFast.resolve(\(U.encode(button)))") is [String: Any])
    let bnode = try #require((button["node"] as? NSNumber)?.intValue)
    _ = try await U.js(web, "window.__jevFast.domClick(\(bnode))")
    #expect(try await Tools.Page.raw(web, "window.shadowClicked === true", world: .page) as? Bool == true)

    // a frame covered on the top page is no place to click
    _ = try await Tools.Page.raw(web, "const c=document.createElement('div'); c.style.cssText='position:fixed;inset:0;background:white'; document.body.append(c); true", world: .page)
    #expect(try await U.js(web, "window.__jevFast.resolve(\(U.encode(field)))") == nil)

    // An input bound to the document Jev read (Observation.doc) never runs in the
    // next one: a field whose focus sends the page away gets nothing typed there.
    let read = try #require(try await U.js(web, "window.__jevFast.observe(undefined, {deep: false})") as? [String: Any])
    let doc = try #require(read["doc"] as? String)
    #expect(try await U.js(web, in: doc, "1+1") as? Int == 2)
    #expect(try await U.js(web, in: nil, "1+1") as? Int == 2)

    let loaded = Loaded()
    kept.append(loaded)
    web.navigationDelegate = loaded
    await withCheckedContinuation { c in loaded.done = c; web.loadHTMLString("<input id='q' autofocus>", baseURL: URL(string: "https://jev.test/next")) }
    await #expect(throws: U.Stale.self) { try await U.js(web, in: doc, "(document.getElementById('q').value='typed', true)") }
    #expect(try await U.js(web, "document.getElementById('q').value") as? String == "")
    // the new document names itself anew
    let again = try await U.js(web, "window.__jevFast.observe(undefined, {deep: false})") as? [String: Any]
    #expect((again?["doc"] as? String).map { !$0.isEmpty && $0 != doc } == true)

    // the read carries both through copies (a burst's fields check against its generation)
    var raw = read
    raw["gen"] = 7
    let obs = U.Observation(raw: raw)
    #expect(obs.doc == doc && obs.gen == 7)
    #expect(U.Observation(raw: obs.raw).gen == 7)
}

/// One page, one read: query forms are marked, sponsored links are left out, and
/// labels are collapsed with selects not named by their options.
@MainActor @Test func queryFormsSponsoredLinksAndLabelsAreReadAsTheyAre() async throws {
    let web = await page("""
    <form action="/s"><input name="q" placeholder="Search the shop"><button>Go</button></form>
    <form id="r"><input name="review" placeholder="Your review"><button>Post review</button></form>
    <div role="search"><input placeholder="Find docs"><button type="button">Find</button></div>
    <a href="https://shop.test/stores/page/X?store_ref=SB_1">Brand store banner</a>
    <a href="https://shop.test/sspa/click?x=1">Sponsored pick</a>
    <div aria-label="Sponsored"><a href="https://shop.test/dp/2">Boxed ad</a></div>
    <a href="https://shop.test/dp/1">The product</a>
    <a href="/p">Planetary
                     system</a>
    <select id="period">
                 <option>year</option>
                 <option selected>month</option>
                 <option>week</option>
    </select>
    <label>Region <select><option>North</option><option>South</option></select></label>
    """)
    let obs = try await U.js(web, "window.__jevFast.observe(undefined, {deep: false})") as? [String: Any]
    let actions = (obs?["actions"] as? [[String: Any]]) ?? []

    // A search form's controls are marked `query` (searchControl lets them go
    // again once); a review form's are not.
    func marked(_ label: String) -> Bool { actions.first { $0["label"] as? String == label }?["query"] as? Bool == true }
    #expect(marked("Go") && marked("Search the shop") && marked("Find") && marked("Find docs"))
    #expect(!marked("Post review") && !marked("Your review"))
    let inForm = { (label: String) in actions.first { $0["label"] as? String == label }?["inForm"] as? Bool == true }
    #expect(inForm("Post review") && !inForm("Go") && !inForm("Find"))

    // Ads are not offered: a sponsored brand-store banner is not the product.
    let all = labels(obs)
    #expect(all.contains("The product"))
    #expect(!all.contains("Brand store banner") && !all.contains("Sponsored pick") && !all.contains("Boxed ad"))

    // Labels Jev is sent: indentation collapsed to one space, and a select named
    // by its label (or nothing) — never by its options' text, which rode on every option.
    #expect(all.contains("Planetary system"))
    #expect(all.contains("combobox → year") && all.contains("combobox → week"))
    #expect(all.contains("Region → South"))
    #expect(!all.contains { $0.contains("  ") || $0.contains("\n") || $0.hasPrefix("year") })
}

/// One page: something drawn over a target is named, and a plain text field that
/// is its form's query box goes in with Return (the lone search below the overlay).
@MainActor @Test func coveredTargetsAreNamedAndQueryTextBoxesAreLoneSearches() async throws {
    let web = await page("""
    <button id="a">Under</button> <button id="b" style="position:absolute;left:400px;top:400px">Clear</button>
    <div id="ov" style="position:fixed;left:0;top:0;width:300px;height:200px;background:rgba(0,0,0,.4)"></div>
    <div role="search" style="position:absolute;left:0;top:460px"><form action="https://arxiv.test/search"><input type="text" name="query" id="q">
      <input type="hidden" name="searchtype" value="all"></form></div>
    <form action="/notes" style="position:absolute;left:0;top:520px"><input type="text" name="title" id="t"></form>
    """)
    let obs = try await U.js(web, "window.__jevFast.observe(undefined, {deep: false})") as? [String: Any]
    let actions = (obs?["actions"] as? [[String: Any]]) ?? []

    // Something drawn over the target (arXiv's search panel over its page): resolve
    // says so instead of a bare null, and `covered` names every control under it.
    let under = try #require(actions.first { $0["label"] as? String == "Under" })
    let clear = try #require(actions.first { $0["label"] as? String == "Clear" })
    let said = try await U.js(web, "window.__jevFast.resolve(\(U.encode(under)))") as? [String: Any]
    #expect(said?["covered"] as? String == "div#ov")
    #expect((try await U.js(web, "window.__jevFast.resolve(\(U.encode(clear)))") as? [String: Any])?["x"] != nil)
    let nodes = [under, clear].compactMap { ($0["node"] as? NSNumber)?.intValue }
    let covered = try await U.js(web, "window.__jevFast.covered(\(U.encode(nodes)))") as? [NSNumber]
    #expect(covered?.map(\.intValue) == [nodes[0]])

    // A plain text field that is its form's query box goes in with Return, as a
    // type=search one does; a text field in another kind of form does not.
    let fills = actions.filter { $0["kind"] as? String == "fill" }
    #expect(fills.count == 2)
    var lone: [Bool] = []
    for field in fills {
        let node = try #require((field["node"] as? NSNumber)?.intValue)
        _ = try await U.js(web, "window.__jevFast.insert(\(node), '1706.03762')")
        lone.append(try await U.js(web, "window.__jevFast.loneSearch(\(node))") as? Bool == true)
    }
    #expect(lone == [true, false])
}

/// Fork (jev-password): password boxes are Jev's only in a run given a
/// `password` (else hidden, as before); what is typed goes into that one box,
/// reads back as SECRET with no length, and only on the origin it was given for;
/// no other field ever takes it, and it is never a literal to type.
@MainActor @Test func passwordBoxesOnlyForARunGivenOneAndOnlyOnItsOrigin() async throws {
    let web = await page("""
    <form><label>Username <input id="u" name="username"></label>
    <label>Password <input id="p" type="password" name="password"></label>
    <label>Password hint <input id="decoy" type="text"></label>
    <input type="hidden" name="csrf" value="tok"><label>Avatar <input type="file"></label>
    <button type="submit">Login</button></form>
    """)
    func read(_ secrets: Bool) async throws -> [[String: Any]] {
        let obs = try await U.js(web, "window.__jevFast.observe(undefined, {deep: false, secrets: \(secrets)})") as? [String: Any]
        return (obs?["actions"] as? [[String: Any]]) ?? []
    }
    // No password given: the box is not offered, as on base.
    #expect(try await read(false).contains { $0["password"] as? Bool == true } == false)
    let actions = try await read(true)
    let box = try #require(actions.first { $0["label"] as? String == "Password" })
    #expect(box["role"] as? String == "textbox" && box["password"] as? Bool == true && box["sensitive"] as? Bool == true)
    #expect(!actions.contains { ["Avatar", "csrf"].contains($0["label"] as? String ?? "") })
    let node = try #require((box["node"] as? NSNumber)?.intValue)
    let decoy = try #require((actions.first { $0["label"] as? String == "Password hint" }?["node"] as? NSNumber)?.intValue)

    // Only into a password box: the decoy text field refuses typeSecret.
    #expect(try await U.js(web, "window.__jevFast.typeSecret(\(decoy), 'Hunter2!pw')") as? Bool == false)
    #expect(try await U.js(web, "window.__jevFast.typeSecret(\(node), 'Hunter2!pw')") as? Bool == true)
    #expect(try await web.evaluateJavaScript("document.getElementById('p').value") as? String == "Hunter2!pw")
    #expect(try await web.evaluateJavaScript("document.getElementById('decoy').value") as? String == "")
    // Read back: SECRET, no length; still SECRET after a show-password toggle turns it to text.
    let again = try await read(true)
    #expect(again.first { $0["node"] as? NSNumber == NSNumber(value: node) }?["value"] as? String == AgentSecrets.placeholder)
    _ = try await web.evaluateJavaScript("document.getElementById('p').type = 'text'")
    let shown = String(decoding: try JSONSerialization.data(withJSONObject: try await read(true)), as: UTF8.self)
    #expect(!shown.contains("Hunter2!pw"))

    // Where it may go: the origin it was given for, over https (or this Mac); never another field.
    let given = "https://the-internet.herokuapp.com"
    #expect(U.typingRefusal("pw!", password: "pw!", passwordBox: true, origin: given, page: "https://the-internet.herokuapp.com/login", label: "Password") == nil)
    #expect(U.typingRefusal("pw!", password: "pw!", passwordBox: true, origin: given, page: "https://evil.example/login", label: "Password")?.contains("evil.example") == true)
    #expect(U.typingRefusal("pw!", password: "pw!", passwordBox: true, origin: "http://site.test", page: "http://site.test/login", label: "Password")?.contains("not https") == true)
    #expect(U.typingRefusal("pw!", password: "pw!", passwordBox: true, origin: "http://127.0.0.1:8080", page: "http://127.0.0.1:8080/x", label: "Password") == nil)
    #expect(U.typingRefusal(nil, password: nil, passwordBox: true, origin: nil, page: "https://a.test/", label: "Password") != nil)
    #expect(U.typingRefusal("my pw! here", password: "pw!", passwordBox: false, origin: given, page: given, label: "Password hint")?.contains("not a password box") == true)
    #expect(U.typingRefusal("tomsmith", password: "pw!", passwordBox: false, origin: given, page: given, label: "Username") == nil)

    // A run's password is never a literal to type, even quoted in a goal.
    let tabID = UUID()
    AgentSecrets.remember("Quoted#Pw9", tab: tabID)
    defer { AgentSecrets.forget(tab: tabID) }
    #expect(!U.literals(in: #"Log in as "tomsmith" with "Quoted#Pw9""#).contains("Quoted#Pw9"))
    #expect(U.literals(in: #"Log in as "tomsmith" with "Quoted#Pw9""#).contains("tomsmith"))
}
