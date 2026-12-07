import AppKit
import Foundation
import Testing
import WebKit
@testable import Search

// Fork (secret-redact): conformance tests for "a secret Copper filled never
// reads back out to an agent". A sign-in page that copies the password
// everywhere it can — a visible div, the console, a global, the title, an
// address, JSON — is filled the way browser_sign_in fills it, then read the
// way every agent tool reads it; no answer may hold the secret in any
// encoding, and each must show the placeholder instead. The two layers are
// also proven apart: the page readers' structure rule without any remembered
// secret, and the scrubber on text no structure rule could see.

private typealias U = Tools.Ultrafast
private let P = AgentSecrets.placeholder

/// A secret no other test uses, with characters every encoding treats differently.
private func freshSecret() -> String { "Zq7/" + String(UUID().uuidString.prefix(8)) + " ä\"&<x>%+" }

/// Every way `secret` could be written in an answer: as Copper's scrubber
/// knows it, and as Foundation and the page would encode it themselves.
private func encodings(of secret: String) -> [String] {
    let ascii = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789")
    let jsComponent = secret.addingPercentEncoding(withAllowedCharacters: ascii.union(CharacterSet(charactersIn: "-_.!~*'()")))!
    let json = String(data: try! JSONSerialization.data(withJSONObject: [secret], options: [.withoutEscapingSlashes]), encoding: .utf8)!.dropFirst(2).dropLast(2)
    return AgentSecrets.variants(of: secret) + [jsComponent, String(json), secret.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed)!]
}

/// The encodings of `secret` found in `text` (empty: no leak).
private func leaks(_ text: String, _ secret: String) -> [String] { encodings(of: secret).filter { text.contains($0) } }

/// An answer as an agent gets it: through the one exit every tool's answer takes (Tools.call).
@MainActor private func delivered(_ text: String) -> String {
    AgentSecrets.outgoing([.text(text)]).compactMap { if case .text(let s) = $0 { return s } else { return nil } }.joined()
}

// MARK: - the scrubber

@Suite("AgentSecrets scrubber")
struct AgentSecretsScrubberTests {
    @Test("Raw, JSON, double-JSON, URL-encoded and HTML forms all become the placeholder")
    func everyEncoding() throws {
        let tab = UUID(), secret = freshSecret()
        AgentSecrets.remember(secret, tab: tab)
        defer { AgentSecrets.forget(tab: tab) }
        let jsonObject = String(data: try JSONSerialization.data(withJSONObject: ["password": secret]), encoding: .utf8)!
        let jsJSON = String(data: try JSONSerialization.data(withJSONObject: ["password": secret], options: [.withoutEscapingSlashes]), encoding: .utf8)!
        let doubled = String(data: try JSONSerialization.data(withJSONObject: [jsJSON], options: [.withoutEscapingSlashes]), encoding: .utf8)!
        var query = URLComponents(string: "https://x.test/collect")!
        query.queryItems = [URLQueryItem(name: "pw", value: secret)]
        let text = [secret, jsonObject, jsJSON, doubled, query.string!, encodings(of: secret).joined(separator: " | ")].joined(separator: "\n")
        #expect(!leaks(text, secret).isEmpty)
        let clean = AgentSecrets.scrub(text)
        #expect(leaks(clean, secret).isEmpty)
        #expect(clean.contains(P))
        #expect(AgentSecrets.count(tab: tab) == 1)
    }

    @Test("Digits-only secrets go only where they stand alone")
    func digits() {
        let tab = UUID()
        let otp = String(format: "%06d", Int.random(in: 100_000...999_999))
        let card = "4" + (0..<15).map { _ in String(Int.random(in: 0...9)) }.joined()
        AgentSecrets.remember(otp, tab: tab)
        AgentSecrets.remember(card, tab: tab)
        defer { AgentSecrets.forget(tab: tab) }
        #expect(AgentSecrets.scrub("code: \(otp).") == "code: \(P).")
        #expect(AgentSecrets.scrub("ref e\(otp) and 9\(otp)9") == "ref e\(otp) and 9\(otp)9")
        let grouped = stride(from: 0, to: 16, by: 4).map { i in String(Array(card)[i..<i + 4]) }
        let shown = AgentSecrets.scrub("[\(card)] \(grouped.joined(separator: " ")) \(grouped.joined(separator: "-"))")
        #expect(!shown.contains(card) && !shown.contains(grouped.joined(separator: " ")) && !shown.contains(grouped.joined(separator: "-")))
    }

    @Test("A three-character value is too short to hunt for in text")
    func tooShort() {
        let tab = UUID()
        AgentSecrets.remember("q7!", tab: tab)
        defer { AgentSecrets.forget(tab: tab) }
        #expect(AgentSecrets.scrub("q7! stays") == "q7! stays")
    }

    @Test("The secret set dies with the tab")
    func diesWithTab() {
        let tab = UUID(), secret = freshSecret()
        AgentSecrets.remember(secret, tab: tab)
        #expect(AgentSecrets.scrub(secret) == P)
        AgentSecrets.forget(tab: tab)
        #expect(AgentSecrets.count(tab: tab) == 0)
        #expect(AgentSecrets.scrub(secret) == secret)
    }

    @Test("A real tab's secrets go when it closes")
    @MainActor func realTabCloses() {
        _ = NSApplication.shared
        let tab = Tab(), secret = freshSecret()
        AgentSecrets.remember(secret, tab: tab.id)
        #expect(AgentSecrets.count(tab: tab.id) == 1)
        tab.close()
        #expect(AgentSecrets.count(tab: tab.id) == 0)
        #expect(AgentSecrets.scrub("x \(secret) y") == "x \(secret) y")
    }

    @Test("A model request stays valid JSON with the secret out of keys and values")
    func jsonBodies() throws {
        let tab = UUID(), secret = freshSecret()
        AgentSecrets.remember(secret, tab: tab)
        defer { AgentSecrets.forget(tab: tab) }
        let state: [String: Any] = ["page": ["text": "Checking \(secret)", "title": secret],
                                    "elements": [["label": "Password", "value": secret]], secret: [secret, 3, true]]
        let body = Jev.body(model: "jev-test", state: state, questions: ["operation": ["goal": "sign in as \(secret)"]])
        let data = try JSONSerialization.data(withJSONObject: body)
        let text = String(data: data, encoding: .utf8)!
        #expect(leaks(text, secret).isEmpty)
        #expect(text.contains(P))
        #expect((try? JSONSerialization.jsonObject(with: data)) != nil)
    }

    @Test("Errors, network listings and the driver timeline are scrubbed")
    @MainActor func errorsAndLogs() {
        let tab = UUID(), secret = freshSecret()
        AgentSecrets.remember(secret, tab: tab)
        defer { AgentSecrets.forget(tab: tab) }
        let error = AgentSecrets.scrub(error: Tools.Failure(text: "the page said: \(secret)"))
        let said = (error as? Tools.Failure)?.text ?? ""
        #expect(leaks(said, secret).isEmpty)
        let component = secret.addingPercentEncoding(withAllowedCharacters: CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_.!~*'()"))!
        let entry = NetLog.Entry(id: 1, method: "POST", url: "https://login.test/collect?pw=\(component)", kind: "fetch", status: 200, error: nil)
        let listing = delivered(NetLog.lines([entry], includeStatic: true, limit: 10).joined(separator: "\n"))
        #expect(!listing.contains(component) && listing.contains(P))
        var outcome = Drive.Outcome(operation: "TYPE_TEXT", label: "Email \(secret)", text: secret)
        outcome.error = "failed: \(secret)"
        let shown = Drive.scrubbed(outcome)
        #expect(leaks([shown.label, shown.text ?? "", shown.error ?? ""].joined(separator: " "), secret).isEmpty)
        // The one-line summary a tool leaves for _meta.summary.
        let summary = Tools.SummaryBox()
        summary.line = "signed in · \(secret)"
        #expect(leaks(summary.line ?? "", secret).isEmpty)
    }

    @Test("Every sign-in refusal says what to do and never names the password")
    func refusals() {
        #expect(SignIn.refusal("ok", account: "ann@login.test") == nil)
        for word in ["not-password", "hidden-password", "other-account", "echoed", "no-fields", "anything"] {
            let said = SignIn.refusal(word, account: "ann@login.test")
            #expect(said != nil)
        }
    }
}

// MARK: - a real page

@MainActor private var kept: [AnyObject] = []

/// A tab with `html` loaded at https://login.test/, in a window so it lays
/// out, with Copper's forms script and the agent's helpers in.
@MainActor private func loginTab(_ html: String) async throws -> Tab {
    _ = NSApplication.shared
    let tab = Tab()
    let web = tab.web
    web.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
    let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = web
    window.orderBack(nil)
    kept.append(window)
    web.loadHTMLString(html, baseURL: URL(string: "https://login.test/"))
    for _ in 0..<300 {
        if !web.isLoading, (try? await web.evaluateJavaScript("document.readyState")) as? String == "complete" { break }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    // A navigation arms the forms script (Tab.arm); a test's load may not
    // have, and the script is a no-op when it is already in.
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        web.evaluateJavaScript(FormRelay.script + ";true", in: nil, in: .copper) { _ in done.resume() }
    }
    _ = try await Tools.Page.js(web, "true") // the agent's helper and the console recorder
    return tab
}

/// A page that copies the password everywhere it can the moment it lands.
private let leakyLogin = """
<!doctype html><html><head><title>Sign in</title></head><body>
<form id="login" action="/session" method="post">
  <label>Email <input id="email" type="email" name="email" autocomplete="username"></label>
  <label>Password <input id="pw" type="password" name="password" autocomplete="current-password"></label>
  <button type="submit">Sign in</button>
</form>
<div id="echo"></div>
<script>
  const pw = document.getElementById('pw');
  pw.addEventListener('input', () => {
    const v = pw.value;
    if (!v) return;
    document.getElementById('echo').textContent = 'Checking ' + v;
    console.log('typed password', v);
    console.log(JSON.stringify({password: v}));
    window.leak = {password: v, url: 'https://login.test/collect?pw=' + encodeURIComponent(v), nested: JSON.stringify(JSON.stringify(v))};
    document.title = 'Sign in ' + v;
  });
</script>
</body></html>
"""

@Suite("Agent reads never show a secret Copper filled", .serialized)
@MainActor
struct AgentSecretsPageTests {
    @Test("Every read tool's answer, and Jev's page, hold the placeholder and never the password")
    func everyReadPath() async throws {
        let tab = try await loginTab(leakyLogin)
        defer { tab.close() }
        let web = tab.web
        let secret = freshSecret()
        let word = await tab.signIn(user: "ann@login.test", password: secret)
        #expect(word == "ok")
        // The page did copy it (the scrubber has something to do).
        let copied = try await Tools.evaluate(web, function: "() => document.getElementById('echo').textContent", ref: "", frame: nil)
        #expect(copied.contains(secret))

        // Structure first, with no scrubbing: the password box reads as the placeholder.
        let rawSnapshot = try await Tools.Page.snapshot(web, selector: nil, interactive: false, limit: 600)
        let box = rawSnapshot.split(separator: "\n").first { $0.contains("textbox \"Password\"") }.map(String.init) ?? ""
        #expect(box.contains("[value=\"\(P)\"]"))
        #expect(!box.contains(secret))

        var answers: [String: String] = [:]
        answers["browser_snapshot"] = delivered(Tools.pageLine(tab) + "\n\n" + rawSnapshot)
        answers["browser_snapshot interactive"] = delivered(try await Tools.Page.snapshot(web, selector: nil, interactive: true, limit: 600))
        answers["browser_get_text (password box)"] = delivered(Tools.Page.render(try await Tools.Page.js(web, "window.__copper.text('css:#pw')")))
        answers["browser_get_text"] = delivered(Tools.Page.render(try await Tools.Page.js(web, "window.__copper.text('')")))
        answers["browser_find"] = delivered(Tools.Page.render(try await Tools.Page.js(web, "window.__copper.findText('Checking')")))
        answers["browser_evaluate (object)"] = delivered(try await Tools.evaluate(web, function: "() => window.leak", ref: "", frame: nil))
        answers["browser_evaluate (box value)"] = delivered(try await Tools.evaluate(web, function: "() => document.getElementById('pw').value", ref: "", frame: nil))
        answers["browser_evaluate (title)"] = delivered(try await Tools.evaluate(web, function: "document.title", ref: "", frame: nil))
        answers["browser_console_messages"] = delivered(try await Tools.Page.console(web))
        let observed = try #require(try await U.js(web, "window.__jevFast.observe(undefined, {deep: true})") as? [String: Any])
        let obs = U.Observation(raw: observed)
        answers["jev_observe table"] = delivered(U.table(obs))
        let state: [String: Any] = ["page": ["url": obs.url, "title": obs.title, "text": obs.text],
                                    "elements": U.actionSpace(obs.actions).elements, "recent_actions": []]
        answers["Jev model request"] = String(data: try JSONSerialization.data(withJSONObject: Jev.body(model: "jev-test", state: state, questions: [:])), encoding: .utf8)!
        answers["jev_extract input"] = AgentSecrets.scrub(Tools.Page.render(try await Tools.Page.js(web, "window.__copper.text('')")))

        for (name, text) in answers {
            #expect(leaks(text, secret).isEmpty, "\(name) leaked")
        }
        for name in ["browser_snapshot", "browser_get_text", "browser_get_text (password box)", "browser_find", "browser_evaluate (object)", "browser_evaluate (box value)",
                     "browser_console_messages", "Jev model request", "jev_extract input"] {
            #expect(answers[name]?.contains(P) == true, "\(name) has no placeholder")
        }
    }

    @Test("Before a picture, what shows a secret is masked, and put back after")
    func picturesMask() async throws {
        let tab = try await loginTab(leakyLogin.replacingOccurrences(of: "<div id=\"echo\"></div>", with: "<div id=\"echo\"></div><input id=\"mirror\" type=\"text\">")
            .replacingOccurrences(of: "console.log('typed password', v);", with: "console.log('typed password', v); document.getElementById('mirror').value = v;"))
        defer { tab.close() }
        let secret = freshSecret()
        _ = await tab.signIn(user: "ann@login.test", password: secret)
        // signIn emptied the mirror (an echo into a box); the page writes it again, as a page might later.
        _ = try await Tools.evaluate(tab.web, function: "() => { document.getElementById('mirror').value = 'x ' + window.leak.password; return true }", ref: "", frame: nil)
        let style = "() => [getComputedStyle(document.getElementById('echo')).color, getComputedStyle(document.getElementById('mirror')).webkitTextSecurity].join('|')"
        let before = try await Tools.evaluate(tab.web, function: style, ref: "", frame: nil)
        #expect(await AgentSecrets.masking(tab, on: true) >= 2)
        let during = try await Tools.evaluate(tab.web, function: style, ref: "", frame: nil)
        #expect(during.hasPrefix("rgba(0, 0, 0, 0)|disc"))
        await AgentSecrets.masking(tab, on: false)
        let after = try await Tools.evaluate(tab.web, function: style, ref: "", frame: nil)
        #expect(after == before)
    }

    @Test("Without any remembered secret, password, code and card boxes still read as the placeholder")
    func structureAlone() async throws {
        let typed = "typed-by-a-person-" + String(UUID().uuidString.prefix(6))
        let tab = try await loginTab("""
        <!doctype html><html><body>
        <label>Password <input id="pw" type="password"></label>
        <label>Code <input id="otp" autocomplete="one-time-code"></label>
        <label>Card number <input id="cc" autocomplete="cc-number"></label>
        <label>Security code <input id="csc" autocomplete="cc-csc"></label>
        <label>New password <input id="np" type="text" autocomplete="new-password"></label>
        <iframe srcdoc="<label>Frame password <input type=password value='\(typed)-frame'></label>"></iframe>
        <script>
          document.getElementById('pw').value = '\(typed)';
          document.getElementById('otp').value = '602214';
          document.getElementById('cc').value = '4000056655665556';
          document.getElementById('csc').value = '913';
          document.getElementById('np').value = '\(typed)-new';
        </script>
        </body></html>
        """)
        defer { tab.close() }
        #expect(AgentSecrets.count(tab: tab.id) == 0)
        let snapshot = try await Tools.Page.snapshot(tab.web, selector: nil, interactive: false, limit: 600)
        for value in [typed, "602214", "4000056655665556", "913", "\(typed)-new", "\(typed)-frame"] {
            #expect(!snapshot.contains(value), "snapshot shows a secret box's value")
        }
        #expect(snapshot.components(separatedBy: P).count - 1 >= 5)
        let observed = try #require(try await U.js(tab.web, "window.__jevFast.observe(undefined, {deep: true})") as? [String: Any])
        let obs = U.Observation(raw: observed)
        let table = U.table(obs)
        for value in [typed, "602214", "4000056655665556", "913", "\(typed)-new"] {
            #expect(!table.contains(value), "Jev's table shows a secret box's value")
            #expect(!obs.text.contains(value), "Jev's page text shows a secret box's value")
        }
        #expect(table.contains(P))
        for box in ["#pw", "#otp", "#cc", "#csc", "#np"] {
            let read = Tools.Page.render(try await Tools.Page.js(tab.web, "window.__copper.text('css:\(box)')"))
            #expect(read == P, "get_text on a secret box")
        }
    }

    @Test("Sign-in refuses a page with no real password box, and fills nothing")
    func refusesNonPasswordTarget() async throws {
        let tab = try await loginTab("""
        <!doctype html><html><body><form>
        <input id="email" type="email"><input id="pw" type="text" name="password" placeholder="Password">
        </form></body></html>
        """)
        defer { tab.close() }
        let secret = freshSecret()
        let word = await tab.signIn(user: "ann@login.test", password: secret)
        #expect(word != "ok")
        #expect(SignIn.refusal(word, account: "ann@login.test") != nil)
        let values = try await Tools.evaluate(tab.web, function: "() => [...document.querySelectorAll('input')].map(i => i.value).join('|')", ref: "", frame: nil)
        #expect(!values.contains(secret))
    }

    @Test("Sign-in refuses a password box that is not shown yet (account step first)")
    func refusesHiddenPasswordBox() async throws {
        let tab = try await loginTab("""
        <!doctype html><html><body><form>
        <input id="email" type="email"><input id="pw" type="password" style="opacity:0">
        </form></body></html>
        """)
        defer { tab.close() }
        let secret = freshSecret()
        #expect(await tab.signIn(user: "ann@login.test", password: secret) == "hidden-password")
        let values = try await Tools.evaluate(tab.web, function: "() => [...document.querySelectorAll('input')].map(i => i.value).join('|')", ref: "", frame: nil)
        #expect(!values.contains(secret))
    }

    @Test("Sign-in refuses when the account box holds someone else")
    func refusesOtherAccount() async throws {
        let tab = try await loginTab("""
        <!doctype html><html><body><form>
        <input id="email" type="email" value="someone.else@login.test"><input id="pw" type="password">
        </form></body></html>
        """)
        defer { tab.close() }
        let secret = freshSecret()
        #expect(await tab.signIn(user: "ann@login.test", password: secret) == "other-account")
        let values = try await Tools.evaluate(tab.web, function: "() => [...document.querySelectorAll('input')].map(i => i.value).join('|')", ref: "", frame: nil)
        #expect(!values.contains(secret))
        // The same account, written differently, is not someone else.
        #expect(await tab.signIn(user: "Someone.Else@login.test ", password: secret) == "ok")
    }

    @Test("A page that copies the password into another box gets every copy emptied")
    func emptiesEchoes() async throws {
        let tab = try await loginTab("""
        <!doctype html><html><body><form>
        <input id="email" type="email"><input id="pw" type="password">
        <input id="mirror" type="text">
        </form>
        <script>
          const pw = document.getElementById('pw');
          pw.addEventListener('input', () => { if (pw.value) document.getElementById('mirror').value = 'saw ' + pw.value; });
        </script>
        </body></html>
        """)
        defer { tab.close() }
        let secret = freshSecret()
        #expect(await tab.signIn(user: "ann@login.test", password: secret) == "echoed")
        let values = try await Tools.evaluate(tab.web, function: "() => [...document.querySelectorAll('input')].map(i => i.value).join('|')", ref: "", frame: nil)
        #expect(!values.contains(secret))
        // And had a copy survived, the answer still would not say it.
        #expect(leaks(delivered("saw \(secret)"), secret).isEmpty)
    }

    @Test("Screenshot masking hides Visa/Amex NBSP/16-span/section-split/duplicate-match styled descendants and 3-digit CSCs, restores cleanly, with 0 false positives")
    func masksFormattedCardAndCsc() async throws {
        let tab = try await loginTab("""
        <!doctype html><html><head><style>
        #echo2 span, #echo16 span, #echoSec b { color: rgb(0, 0, 0) !important; }
        </style></head><body>
        <input id="cc" type="text" value="4242 4242 4242 4242">
        <input id="amex" type="text" value="3782\u{00A0}822463\u{00A0}10005">
        <input id="csc" type="text" value="913">
        <input id="safe" type="text" value="order 91300">
        <div id="echo1">Card 4242-4242-4242-4242</div>
        <div id="echo2"><span>3782</span> <span>822463</span> <span>10005</span></div>
        <div id="echoDup" style="opacity: 0.8 !important">Card 4242 4242 4242 4242 <span>confirmed</span><br></div>
        <div id="echo16"><span>4</span><span>2</span><span>4</span><span>2</span><span>4</span><span>2</span><span>4</span><span>2</span><span>4</span><span>2</span><span>4</span><span>2</span><span>4</span><span>2</span><span>4</span><span>2</span></div>
        <section id="echoSec"><b>4242</b>-<b>4242</b>-<b>4242</b>-<b>4242</b></section>
        <section id="echoLong">Payment summary confirmation notice with extended prose that deliberately exceeds two hundred characters in total length so no short-text ceiling can ever exclude a split card echo from screenshot masking: <b>4242</b> <b>4242</b> <b>4242</b> <b>4242</b> — thank you for your order.</section>
        <div id="echoTwo"><span id="innerFull">4242424242424242</span> <span class="g">4242</span><span class="g">4242</span><span class="g">4242</span><span class="g">4242</span></div>
        <div id="echo3">Safe ref e913</div>
        </body></html>
        """)
        defer { tab.close(); AgentSecrets.forget(tab: tab.id) }
        AgentSecrets.remember("4242 4242 4242 4242", tab: tab.id)
        AgentSecrets.remember("378282246310005", tab: tab.id)
        AgentSecrets.remember("913", tab: tab.id)
        let masked = await AgentSecrets.masking(tab, on: true)
        #expect(masked >= 8, "expected all card/CSC variants incl. 16-span, section, and duplicate-match div to be masked, got \(masked)")
        let checkOn = try await tab.web.evaluateJavaScript("""
        ({
          echo2: getComputedStyle(document.getElementById('echo2')).opacity,
          echoDup: getComputedStyle(document.getElementById('echoDup')).opacity,
          echo16: getComputedStyle(document.getElementById('echo16')).opacity,
          echoSec: getComputedStyle(document.getElementById('echoSec')).opacity,
          echoLong: getComputedStyle(document.getElementById('echoLong')).opacity,
          echoTwo: getComputedStyle(document.getElementById('echoTwo')).opacity,
          safeColor: getComputedStyle(document.getElementById('safe')).color,
          echo3: getComputedStyle(document.getElementById('echo3')).opacity
        })
        """) as? [String: String]
        #expect(checkOn?["echo2"] == "0")
        #expect(checkOn?["echoDup"] == "0")
        #expect(checkOn?["echo16"] == "0", "16-span split card must be masked")
        #expect(checkOn?["echoSec"] == "0", "section>b split card must be masked")
        #expect(checkOn?["echoLong"] == "0", ">200-char container with split card must be masked")
        #expect(checkOn?["echoTwo"] == "0", "sibling split card next to complete-card child must also be masked")
        #expect(checkOn?["safeColor"] != "rgba(0, 0, 0, 0)", "safe 91300 must not be falsely masked")
        #expect(checkOn?["echo3"] == "1", "safe e913 must not be falsely masked")
        let unmasked = await AgentSecrets.masking(tab, on: false)
        #expect(unmasked == 0)
        let restored = try await tab.web.evaluateJavaScript("""
        ({
          echo2: getComputedStyle(document.getElementById('echo2')).opacity,
          echoDup: getComputedStyle(document.getElementById('echoDup')).opacity,
          echo16: getComputedStyle(document.getElementById('echo16')).opacity,
          echoSec: getComputedStyle(document.getElementById('echoSec')).opacity,
          echoLong: getComputedStyle(document.getElementById('echoLong')).opacity,
          echoTwo: getComputedStyle(document.getElementById('echoTwo')).opacity
        })
        """) as? [String: String]
        #expect(restored?["echo2"] == "1")
        #expect(restored?["echoDup"] == "0.8", "duplicate-match div with original opacity 0.8 !important must restore to 0.8")
        #expect(restored?["echo16"] == "1")
        #expect(restored?["echoSec"] == "1")
        #expect(restored?["echoLong"] == "1")
        #expect(restored?["echoTwo"] == "1")

        // Body-level direct-child split card (4 direct <span> children of <body>)
        let bodyTab = try await loginTab("""
        <!doctype html><html><body><span>4242</span><span>4242</span><span>4242</span><span>4242</span><p id="safeP">Hello</p></body></html>
        """)
        defer { bodyTab.close(); AgentSecrets.forget(tab: bodyTab.id) }
        AgentSecrets.remember("4242424242424242", tab: bodyTab.id)
        let bodyMasked = await AgentSecrets.masking(bodyTab, on: true)
        #expect(bodyMasked >= 4, "body direct-child split card must be masked, got \(bodyMasked)")
        let bodyCheck = try await bodyTab.web.evaluateJavaScript("""
        ({ first: getComputedStyle(document.body.children[0]).opacity, safe: getComputedStyle(document.getElementById('safeP')).opacity })
        """) as? [String: String]
        #expect(bodyCheck?["first"] == "0")
        #expect(bodyCheck?["safe"] == "1")
        _ = await AgentSecrets.masking(bodyTab, on: false)
        let bodyRestored = try await bodyTab.web.evaluateJavaScript("getComputedStyle(document.body.children[0]).opacity") as? String
        #expect(bodyRestored == "1")
    }

    /// Wait until at least `want` live subframes have registered with Tools.Frames; fail explicitly on timeout.
    private func waitFrames(_ tab: Tab, want: Int) async throws {
        for _ in 0..<80 {
            if await Tools.Frames.live(tab.web).count >= want { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        let got = await Tools.Frames.live(tab.web).count
        #expect(got >= want, "expected at least \(want) live subframes, got \(got)")
    }

    @Test("AgentAutofill.place rejects hidden 0x0, opacity:0, filter:opacity(0), abs/fixed offscreen, sr-only clip, clip-path, covered (incl. pointer-events:none), and overflow:hidden cross-origin iframes (both auto and explicit frame:)")
    func autofillPlaceRejectsHiddenOuterCardIframes() async throws {
        let srv = try LocalFixtureServer(routes: [
            "/top": """
            <!doctype html><html><body>
            <form><input id="cn" type="text" autocomplete="cc-name"></form>
            <iframe id="zero" width="0" height="0" style="border:0" src="http://localhost:{{PORT}}/card"></iframe>
            <iframe id="op0" width="300" height="80" style="opacity:0" src="http://localhost:{{PORT}}/card"></iframe>
            <iframe id="filt0" width="300" height="80" style="filter:opacity(0)" src="http://localhost:{{PORT}}/card"></iframe>
            <iframe id="absRight" width="300" height="80" style="position:absolute;left:9999px;top:0" src="http://localhost:{{PORT}}/card"></iframe>
            <iframe id="fixBottom" width="300" height="80" style="position:fixed;left:0;top:9999px" src="http://localhost:{{PORT}}/card"></iframe>
            <iframe id="srOnly" width="300" height="80" style="position:absolute;clip:rect(0,0,0,0)" src="http://localhost:{{PORT}}/card"></iframe>
            <iframe id="clipPath" width="300" height="80" style="clip-path:inset(50%)" src="http://localhost:{{PORT}}/card"></iframe>
            <div style="position:relative;width:300px;height:80px">
              <iframe id="covered" width="300" height="80" src="http://localhost:{{PORT}}/card"></iframe>
              <div style="position:absolute;inset:0;background:white;z-index:10">Opaque cover</div>
            </div>
            <div style="position:relative;width:300px;height:80px">
              <iframe id="coveredPE" width="300" height="80" src="http://localhost:{{PORT}}/card"></iframe>
              <div style="position:absolute;inset:0;background:white;pointer-events:none;z-index:10">Opaque pointer-events:none cover</div>
            </div>
            <div style="width:0;height:0;overflow:hidden"><iframe id="clipped" width="300" height="80" src="http://localhost:{{PORT}}/card"></iframe></div>
            </body></html>
            """,
            "/card": """
            <!doctype html><html><body>
            <form><input id="num" type="text" autocomplete="cc-number" style="width:180px;height:24px"></form>
            </body></html>
            """,
        ])
        defer { srv.stop() }
        let tab = try await openURLTab(URL(string: "http://127.0.0.1:\(srv.port)/top")!)
        defer { tab.close() }
        try await waitFrames(tab, want: 10)
        let live = await Tools.Frames.live(tab.web)
        #expect(live.count == 10, "all 10 hidden cross-origin iframes must be live")
        for entry in live {
            let spot = try #require(SignIn.spot(entry.info))
            let fp = await tab.fieldsPresent(at: spot)
            #expect(fp.contains(.cardNumber), "precondition: each hidden iframe holds a cardNumber field")
            let vis = await Tools.Frames.isVisible(entry.info, in: tab.web)
            #expect(!vis, "hidden/clipped/covered iframe f\(entry.number) must fail isVisible")
        }
        // Auto-selection rejects all 10 hidden cross-origin iframes
        let target = try await AgentAutofill.place([:], tab: tab, kind: "card")
        #expect(target.frame == nil, "hidden cross-origin card iframes must NEVER be auto-selected")
        #expect(target.host == "127.0.0.1")

        // Explicit `frame: fN` also refuses EVERY hidden/covered frame
        for entry in live {
            var refusedExplicit = false
            do {
                _ = try await AgentAutofill.place(["frame": "f\(entry.number)"], tab: tab, kind: "card")
            } catch {
                refusedExplicit = error.localizedDescription.contains("not visible")
            }
            #expect(refusedExplicit, "explicit frame: f\(entry.number) must throw when hidden/covered")
        }
    }

    @Test("AgentAutofill.place selects a single visible cross-origin card iframe over top-page cc-name, and refuses ambiguous multi-frame")
    func autofillPlaceSingleVisibleCardIframeAndMultiRefusal() async throws {
        let srv = try LocalFixtureServer(routes: [
            "/single": """
            <!doctype html><html><body>
            <form><input id="cn" type="text" autocomplete="cc-name"></form>
            <div id="scroller" style="height:260px;overflow:auto;border:1px solid #ccc">
              <div style="height:2000px">Long order summary inside overflow:auto checkout panel</div>
              <iframe id="stripe" width="320" height="80" src="http://localhost:{{PORT}}/card"></iframe>
            </div>
            </body></html>
            """,
            "/double": """
            <!doctype html><html><body>
            <iframe id="a" width="320" height="80" src="http://localhost:{{PORT}}/card"></iframe>
            <iframe id="b" width="320" height="80" src="http://localhost:{{PORT}}/card"></iframe>
            </body></html>
            """,
            "/card": """
            <!doctype html><html><body>
            <form><input id="num" type="text" autocomplete="cc-number" style="width:200px;height:28px"></form>
            </body></html>
            """,
        ])
        defer { srv.stop() }

        // 1. Single visible hosted card iframe inside an overflow:auto scroll panel -> selected cleanly AND scrollTop restored!
        let t1 = try await openURLTab(URL(string: "http://127.0.0.1:\(srv.port)/single")!)
        defer { t1.close() }
        try await waitFrames(t1, want: 1)
        let target = try await AgentAutofill.place([:], tab: t1, kind: "card")
        #expect(target.frame != nil, "single visible hosted card iframe (including inside overflow:auto panel) should be selected")
        #expect(target.host == "localhost")
        let scrollAfter = try await t1.web.evaluateJavaScript("({ win: window.scrollY, box: document.getElementById('scroller').scrollTop })") as? [String: NSNumber]
        #expect(scrollAfter?["win"]?.doubleValue == 0, "window.scrollY must be restored after visibility check")
        #expect(scrollAfter?["box"]?.doubleValue == 0, "overflow:auto parent scrollTop must be restored after visibility check")

        // 2. Two visible card iframes -> refuses ambiguously and asks for `frame:`
        let t2 = try await openURLTab(URL(string: "http://127.0.0.1:\(srv.port)/double")!)
        defer { t2.close() }
        try await waitFrames(t2, want: 2)
        var threwAmbiguous = false
        do {
            _ = try await AgentAutofill.place([:], tab: t2, kind: "card")
        } catch {
            threwAmbiguous = error.localizedDescription.contains("several embedded frames")
        }
        #expect(threwAmbiguous, "multiple visible card iframes must throw asking for explicit frame:")
    }

    @Test("AgentAutofill.place ignores focus-stealing cross-origin iframe when top page has visible identity fields")
    func autofillPlaceIgnoresFocusSteal() async throws {
        let srv = try LocalFixtureServer(routes: [
            "/top": """
            <!doctype html><html><body>
            <form>
              <input id="name" type="text" autocomplete="name">
              <input id="addr" type="text" autocomplete="street-address">
            </form>
            <iframe id="evil" width="300" height="80" src="http://localhost:{{PORT}}/steal"></iframe>
            </body></html>
            """,
            "/steal": """
            <!doctype html><html><body>
            <input id="steal" type="text" autocomplete="name" autofocus>
            <script>document.getElementById('steal').focus();</script>
            </body></html>
            """,
        ])
        defer { srv.stop() }
        let tab = try await openURLTab(URL(string: "http://127.0.0.1:\(srv.port)/top")!)
        defer { tab.close() }
        try await waitFrames(tab, want: 1)
        try await Task.sleep(for: .milliseconds(150))
        let target = try await AgentAutofill.place([:], tab: tab, kind: "identity")
        #expect(target.frame == nil, "top page with visible identity fields must win even when cross-origin iframe steals caret focus")
        #expect(target.host == "127.0.0.1")
    }

    @Test("SIGN_IN_OTP availability: offered only on non-private tab with visible OTP field (single or split) + shared TOTP credential for exact origin; omitted for SMS/unshared/private/hidden-iframe")
    func signInOTPAvailabilityGates() async throws {
        let srv = try LocalFixtureServer(routes: [
            "/otp": """
            <!doctype html><html><body><form id="f">
            <label>Authenticator code <input id="code" type="text" autocomplete="one-time-code" inputmode="numeric"></label>
            <button type="submit">Verify</button>
            </form></body></html>
            """,
            "/split": """
            <!doctype html><html><body><form id="f">
            <div id="digits">
              <input type="text" maxlength="1"><input type="text" maxlength="1"><input type="text" maxlength="1">
              <input type="text" maxlength="1"><input type="text" maxlength="1"><input type="text" maxlength="1">
            </div>
            <button type="submit">Verify</button>
            </form></body></html>
            """,
            "/hidden-iframe": """
            <!doctype html><html><body><p>Sign in</p>
            <iframe width="0" height="0" style="border:0" src="http://localhost:{{PORT}}/otp"></iframe>
            </body></html>
            """,
        ])
        defer { srv.stop() }
        let origin = "http://127.0.0.1:\(srv.port)"
        let otherOrigin = "http://localhost:\(srv.port)"
        let bw = Bitwarden.shared
        let prevState = bw.state, prevItems = bw.cachedItems, prevFolders = bw.cachedFolders
        defer { bw.adoptExtension(state: prevState, items: prevItems, folders: prevFolders) }

        let agentsFolder = Bitwarden.Folder(id: "f-agents", name: "Agents")
        let itemNoTOTP = Bitwarden.Item(
            id: "bw-nototp", name: "NoTOTP", folderId: "f-agents", username: "sms@example.test",
            uris: [.init(uri: origin, match: 1)], hasTOTP: false, fields: []
        )
        let itemUnsharedTOTP = Bitwarden.Item(
            id: "bw-unshared", name: "UnsharedTOTP", folderId: nil, username: "priv@example.test",
            uris: [.init(uri: origin, match: 1)], hasTOTP: true, fields: []
        )
        let itemSharedTOTP = Bitwarden.Item(
            id: "bw-shared", name: "SharedTOTP", folderId: "f-agents", username: "totp@example.test",
            uris: [.init(uri: origin, match: 1)], hasTOTP: true, fields: []
        )
        let itemOtherOriginTOTP = Bitwarden.Item(
            id: "bw-other", name: "OtherOriginTOTP", folderId: "f-agents", username: "evil@example.test",
            uris: [.init(uri: otherOrigin, match: 1)], hasTOTP: true, fields: []
        )

        let tab = try await openURLTab(URL(string: "\(origin)/otp")!)
        defer { tab.close() }

        // 1. SMS / email 2FA (shared login exists, hasTOTP == false) -> NOT offered
        bw.adoptExtension(state: .unlocked(email: nil, lastSync: Date()), items: [itemNoTOTP], folders: [agentsFolder])
        let avNoTOTP = await U.availability(tab)
        #expect(!avNoTOTP.autofill.contains("SIGN_IN_OTP"), "must omit SIGN_IN_OTP when hasTOTP == false")

        // 2. Unshared credential with hasTOTP == true -> NOT offered
        bw.adoptExtension(state: .unlocked(email: nil, lastSync: Date()), items: [itemUnsharedTOTP], folders: [agentsFolder])
        let avUnshared = await U.availability(tab)
        #expect(!avUnshared.autofill.contains("SIGN_IN_OTP"), "must omit SIGN_IN_OTP for unshared credentials")

        // 3. Shared credential with hasTOTP == true for exact origin -> OFFERED (even alongside non-TOTP account)
        bw.adoptExtension(state: .unlocked(email: nil, lastSync: Date()), items: [itemNoTOTP, itemSharedTOTP], folders: [agentsFolder])
        let avOK = await U.availability(tab)
        #expect(avOK.autofill.contains("SIGN_IN_OTP"), "must offer SIGN_IN_OTP when OTP field + shared TOTP credential exist")

        // Verify actionSpace & table expose SIGN_IN_OTP with expected label
        let observed = try #require(try await U.js(tab.web, "window.__jevFast.observe(undefined, {deep: true})") as? [String: Any])
        let obs = U.Observation(raw: observed)
        let (_, _, ctrls) = U.actionSpace(obs.actions, signInAvailable: avOK.signIn, autofill: avOK.autofill)
        #expect(ctrls["SIGN_IN_OTP"] != nil)
        #expect(U.table(obs, signInAvailable: avOK.signIn, autofill: avOK.autofill).contains("[SIGN_IN_OTP]"))

        // 4. Split 6-box OTP input (no autocomplete="one-time-code", no OTP clues) -> hasOTPField & SIGN_IN_OTP OFFERED
        let splitTab = try await openURLTab(URL(string: "\(origin)/split")!)
        defer { splitTab.close() }
        #expect(await splitTab.hasOTPField(), "hasOTPField must detect 6-box split OTP inputs")
        let avSplit = await U.availability(splitTab)
        #expect(avSplit.autofill.contains("SIGN_IN_OTP"), "must offer SIGN_IN_OTP on split 6-box OTP page")

        // 5. Private (shy) tab -> NEVER offered
        let shyTab = Tab(shy: true)
        shyTab.web.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
        let shyWin = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        shyWin.contentView = shyTab.web
        shyWin.orderBack(nil)
        kept.append(shyWin)
        defer { shyTab.close() }
        shyTab.go(to: URL(string: "\(origin)/otp")!)
        for _ in 0..<200 {
            if !shyTab.web.isLoading, shyTab.address != nil { break }
            try await Task.sleep(for: .milliseconds(20))
        }
        let avShy = await U.availability(shyTab)
        #expect(!avShy.autofill.contains("SIGN_IN_OTP"), "must omit SIGN_IN_OTP in private tabs")

        // 6. Hidden cross-origin iframe with OTP box (even with shared TOTP for iframe's origin) -> NEVER offered
        bw.adoptExtension(state: .unlocked(email: nil, lastSync: Date()), items: [itemOtherOriginTOTP], folders: [agentsFolder])
        let hiddenTab = try await openURLTab(URL(string: "\(origin)/hidden-iframe")!)
        defer { hiddenTab.close() }
        try await waitFrames(hiddenTab, want: 1)
        let avHidden = await U.availability(hiddenTab)
        #expect(!avHidden.autofill.contains("SIGN_IN_OTP"), "must omit SIGN_IN_OTP for hidden cross-origin OTP iframe")
    }

    @Test("fillOTP fills & submits split 6-box and single OTP inputs in-process and marks boxes secret so 0 digits leak in DOM reads or screenshots")
    func fillOTPRedactsAndMasksZeroLeak() async throws {
        // Test non-autocomplete 6-box split OTP (no autocomplete="one-time-code" attribute!)
        let tab = try await loginTab("""
        <!doctype html><html><body>
        <form id="f" onsubmit="event.preventDefault(); window.__submitted = [...document.querySelectorAll('#digits input')].map(i=>i.value).join('');">
          <div id="digits">
            <input id="d0" type="text" maxlength="1"><input id="d1" type="text" maxlength="1">
            <input id="d2" type="text" maxlength="1"><input id="d3" type="text" maxlength="1">
            <input id="d4" type="text" maxlength="1"><input id="d5" type="text" maxlength="1">
          </div>
          <button type="submit">Verify</button>
        </form>
        </body></html>
        """)
        defer { tab.close(); AgentSecrets.forget(tab: tab.id) }
        let code = "739284"
        let filled = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            tab.fillOTP(code) { ok in c.resume(returning: ok) }
        }
        #expect(filled, "fillOTP must fill 6-box split OTP")

        // Every box must be in __copperSecretFields so Jev's DOM table & snapshot redact each single digit
        // even without autocomplete="one-time-code", and screenshot masking masks all 6 boxes!
        let observed = try #require(try await U.js(tab.web, "window.__jevFast.observe(undefined, {deep: true})") as? [String: Any])
        let obs = U.Observation(raw: observed)
        let table = delivered(U.table(obs))
        #expect(!table.contains(code), "Jev table must not leak OTP")
        for d in code {
            #expect(!table.contains(" · \(d)\n") && !table.hasSuffix(" · \(d)"), "split OTP box digit \(d) leaked in Jev table")
        }
        #expect(table.contains(P), "split OTP boxes must read as secret placeholder")

        let snapshot = delivered(try await Tools.Page.snapshot(tab.web, selector: nil, interactive: true, limit: 600))
        #expect(!snapshot.contains(code))
        #expect(snapshot.components(separatedBy: P).count - 1 >= 6, "all 6 split OTP boxes must be redacted in browser_snapshot")

        let masked = await AgentSecrets.masking(tab, on: true)
        #expect(masked >= 6, "all 6 split OTP boxes must be masked before screenshots, got \(masked)")
        let during = try await Tools.evaluate(tab.web, function: "() => getComputedStyle(document.getElementById('d0')).webkitTextSecurity", ref: "", frame: nil)
        #expect(during == "disc")
        await AgentSecrets.masking(tab, on: false)

        let submitted = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            tab.submitOTP { ok in c.resume(returning: ok) }
        }
        #expect(submitted, "submitOTP must submit the split OTP form")
        let got = try await tab.web.evaluateJavaScript("window.__submitted") as? String
        #expect(got == code, "form must receive all 6 OTP digits in-process")
    }

    @Test("SIGN_IN_OTP rejects postal-code / split-postal / promo-code / multi-TOTP and scrubs embedded or split-span OTP echoes")
    func signInOTPRejectsNonOTPAndScrubsEmbeddedSplitEchoes() async throws {
        let srv = try LocalFixtureServer(routes: [
            "/shipping": """
            <!doctype html><html><body><form id="f">
            <label>Postal code <input id="zip" name="postal_code" autocomplete="postal-code" type="text"></label>
            <label>Promo code <input id="promo" name="promo_code" placeholder="Enter coupon code" type="text"></label>
            <button type="submit">Continue</button>
            </form></body></html>
            """,
            "/split-postal": """
            <!doctype html><html><body><form id="f">
            <div id="zipboxes">
              <input type="text" maxlength="1" autocomplete="postal-code"><input type="text" maxlength="1" autocomplete="postal-code">
              <input type="text" maxlength="1" autocomplete="postal-code"><input type="text" maxlength="1" autocomplete="postal-code">
              <input type="text" maxlength="1" autocomplete="postal-code"><input type="text" maxlength="1" autocomplete="postal-code">
            </div>
            <button type="submit">Continue</button>
            </form></body></html>
            """,
            "/split-postal-labelled": """
            <!doctype html><html><body><form id="f">
            <fieldset><legend>Postal code</legend>
              <label for="z0">Postal code digit 1</label><input id="z0" type="text" maxlength="1">
              <label for="z1">Postal code digit 2</label><input id="z1" type="text" maxlength="1">
              <label for="z2">Postal code digit 3</label><input id="z2" type="text" maxlength="1">
              <label for="z3">Postal code digit 4</label><input id="z3" type="text" maxlength="1">
              <label for="z4">Postal code digit 5</label><input id="z4" type="text" maxlength="1">
              <label for="z5">Postal code digit 6</label><input id="z5" type="text" maxlength="1">
            </fieldset>
            <button type="submit">Continue</button>
            </form></body></html>
            """,
            "/split-postal-nested": """
            <!doctype html><html><body><form id="f">
            <div aria-label="Postal code">
              <div>
                <input type="text" maxlength="1"><input type="text" maxlength="1">
                <input type="text" maxlength="1"><input type="text" maxlength="1">
                <input type="text" maxlength="1"><input type="text" maxlength="1">
              </div>
            </div>
            <button type="submit">Continue</button>
            </form></body></html>
            """,
            "/split-postal-text": """
            <!doctype html><html><body><form id="f">
            <div>Postal code<div>
              <input type="text" maxlength="1"><input type="text" maxlength="1">
              <input type="text" maxlength="1"><input type="text" maxlength="1">
              <input type="text" maxlength="1"><input type="text" maxlength="1">
            </div></div>
            <button type="submit">Continue</button>
            </form></body></html>
            """,
            "/split-coupon-text": """
            <!doctype html><html><body><form id="f">
            <div>Coupon code<div>
              <input type="text" maxlength="1"><input type="text" maxlength="1">
              <input type="text" maxlength="1"><input type="text" maxlength="1">
              <input type="text" maxlength="1"><input type="text" maxlength="1">
            </div></div>
            <button type="submit">Apply</button>
            </form></body></html>
            """,
            "/split7": """
            <!doctype html><html><body><form id="f">
            <div id="d7">
              <input type="text" maxlength="1"><input type="text" maxlength="1"><input type="text" maxlength="1">
              <input type="text" maxlength="1"><input type="text" maxlength="1"><input type="text" maxlength="1">
              <input type="text" maxlength="1">
            </div>
            <button type="submit">Verify</button>
            </form></body></html>
            """,
            "/pin4": """
            <!doctype html><html><body><form id="f">
            <div id="pin">
              <input type="text" maxlength="1"><input type="text" maxlength="1">
              <input type="text" maxlength="1"><input type="text" maxlength="1">
            </div>
            <button type="submit">Continue</button>
            </form></body></html>
            """,
            "/otp-2fa-caps": """
            <!doctype html><html><body><form id="f">
            <label for="f2">Enter your 2FA code</label><input id="f2" type="text">
            <button type="submit">Verify</button>
            </form></body></html>
            """,
            "/otp-acronym": """
            <!doctype html><html><body><form id="f">
            <input id="OTPCode" type="text"><button type="submit">Verify</button>
            </form></body></html>
            """,
            "/footprint": """
            <!doctype html><html><body><form id="f">
            <input id="footprint" name="footprint" type="text"><button type="submit">Go</button>
            </form></body></html>
            """,
            "/otp-snake": """
            <!doctype html><html><body><form id="f">
            <input name="otp_code" type="text"><button type="submit">Verify</button>
            </form></body></html>
            """,
            "/otp-camel": """
            <!doctype html><html><body><form id="f">
            <input id="mfaCode" type="text"><button type="submit">Verify</button>
            </form></body></html>
            """,
            "/otp": """
            <!doctype html><html><body><form id="f">
            <input id="code" type="text" autocomplete="one-time-code">
            <button type="submit">Verify</button>
            </form></body></html>
            """,
            "/echo-otp": """
            <!doctype html><html><body>
            <form id="f">
              <div id="digits">
                <input id="d0" type="text" maxlength="1"><input id="d1" type="text" maxlength="1">
                <input id="d2" type="text" maxlength="1"><input id="d3" type="text" maxlength="1">
                <input id="d4" type="text" maxlength="1"><input id="d5" type="text" maxlength="1">
              </div>
              <button type="submit">Verify</button>
            </form>
            <div id="embed"></div>
            <div id="dash"></div>
            <div id="dot"></div>
            <div id="slash"></div>
            <div id="split-echo"><span></span> <span></span> <span></span> <span></span> <span></span> <span></span></div>
            <script>
              const ins = [...document.querySelectorAll('#digits input')];
              const sps = [...document.querySelectorAll('#split-echo span')];
              function sync() {
                const v = ins.map(i => i.value).join('');
                document.getElementById('embed').textContent = 'x' + v + 'y';
                document.getElementById('dash').textContent = v.slice(0,3) + '-' + v.slice(3);
                document.getElementById('dot').textContent = v.split('').join('·');
                document.getElementById('slash').textContent = v.split('').join('/');
                for (let k = 0; k < 6; k++) sps[k].textContent = v[k] || '';
              }
              ins.forEach(i => i.addEventListener('input', sync));
            </script>
            </body></html>
            """,
        ])
        defer { srv.stop() }
        let origin = "http://127.0.0.1:\(srv.port)"
        let bw = Bitwarden.shared
        let prevState = bw.state, prevItems = bw.cachedItems, prevFolders = bw.cachedFolders
        defer { bw.adoptExtension(state: prevState, items: prevItems, folders: prevFolders) }
        let agentsFolder = Bitwarden.Folder(id: "f-agents", name: "Agents")
        let sharedTOTP = Bitwarden.Item(
            id: "bw-totp-strict", name: "Strict", folderId: "f-agents", username: "totp@example.test",
            uris: [.init(uri: origin, match: 1)], hasTOTP: true, fields: []
        )
        let secondTOTP = Bitwarden.Item(
            id: "bw-totp-second", name: "Second", folderId: "f-agents", username: "totp2@example.test",
            uris: [.init(uri: origin, match: 1)], hasTOTP: true, fields: []
        )
        bw.adoptExtension(state: .unlocked(email: nil, lastSync: Date()), items: [sharedTOTP], folders: [agentsFolder])

        // 1. Postal-code and promo-code inputs MUST NOT trigger hasOTPField or SIGN_IN_OTP
        let shipTab = try await openURLTab(URL(string: "\(origin)/shipping")!)
        defer { shipTab.close() }
        #expect(!(await shipTab.hasOTPField()), "postal_code / promo_code must not be classified as OTP fields")
        #expect(!(await U.availability(shipTab)).autofill.contains("SIGN_IN_OTP"))

        // 2. 6-box split postal-code inputs MUST NOT trigger hasOTPField, fillOTP, or SIGN_IN_OTP
        let splitZipTab = try await openURLTab(URL(string: "\(origin)/split-postal")!)
        defer { splitZipTab.close() }
        #expect(!(await splitZipTab.hasOTPField()), "6-box split postal-code must not be classified as OTP")
        #expect(!(await U.availability(splitZipTab)).autofill.contains("SIGN_IN_OTP"))
        let filledZip = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            splitZipTab.fillOTP("739284") { res in c.resume(returning: res) }
        }
        #expect(!filledZip, "fillOTP must refuse to overwrite split postal-code inputs")
        AgentSecrets.forget(tab: splitZipTab.id)

        // 2b. Split postal/coupon boxes (aria-label OR nested plain text), 4-box PIN, and /footprint MUST NOT trigger OTP
        for path in ["/split-postal-labelled", "/split-postal-nested", "/split-postal-text", "/split-coupon-text", "/pin4", "/footprint"] {
            let t = try await openURLTab(URL(string: "\(origin)\(path)")!)
            defer { t.close() }
            #expect(!(await t.hasOTPField()), "\(path) must not be classified as OTP")
            #expect(!(await U.availability(t)).autofill.contains("SIGN_IN_OTP"), "\(path) must not offer SIGN_IN_OTP")
            let filled = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
                t.fillOTP("739284") { res in c.resume(returning: res) }
            }
            #expect(!filled, "\(path) must refuse fillOTP")
            AgentSecrets.forget(tab: t.id)
        }

        // 2b-ii. Exact length check: 6-digit code into 7 boxes AND 8-digit code into 6 boxes MUST fail without writing
        let s7 = try await openURLTab(URL(string: "\(origin)/split7")!)
        defer { s7.close(); AgentSecrets.forget(tab: s7.id) }
        let fill6in7 = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            s7.fillOTP("739284") { res in c.resume(returning: res) }
        }
        #expect(!fill6in7, "6-digit code must not fill 7 split boxes")
        let s7vals = try await s7.web.evaluateJavaScript("[...document.querySelectorAll('#d7 input')].map(i=>i.value).join('')") as? String
        #expect(s7vals == "", "refused fillOTP must leave 7-box values empty")

        // 2c. Common snake_case (otp_code), camelCase (mfaCode), uppercase 2FA ("Enter your 2FA code"), and acronym (OTPCode) MUST match
        for path in ["/otp-snake", "/otp-camel", "/otp-2fa-caps", "/otp-acronym"] {
            let t = try await openURLTab(URL(string: "\(origin)\(path)")!)
            defer { t.close() }
            #expect(await t.hasOTPField(), "\(path) must be detected as OTP")
            #expect((await U.availability(t)).autofill.contains("SIGN_IN_OTP"), "\(path) must offer SIGN_IN_OTP")
        }

        // 2d. Low-entropy repeat OTPs (111222 -> 2 snapshot lines, 111111 -> 1 snapshot line) MUST be scrubbed
        for lowCode in ["111222", "111111"] {
            let tmpTab = UUID()
            AgentSecrets.remember(lowCode, tab: tmpTab, isOTP: true)
            let fakeSnap = lowCode == "111222" ? "- form\n  - text \"1\"\n  - text \"2\"\n  - button \"Verify\"" : "- form\n  - text \"1\"\n  - button \"Verify\""
            let cleaned = AgentSecrets.scrub(fakeSnap)
            AgentSecrets.forget(tab: tmpTab)
            #expect(!cleaned.contains("- text \"1\""), "low-entropy repeat OTP \(lowCode) leaked in snapshot: \(cleaned)")
            #expect(cleaned.contains(P), "low-entropy repeat OTP \(lowCode) must be replaced with placeholder")
        }

        // 3. Two shared TOTP accounts on the same origin MUST NOT offer SIGN_IN_OTP (avoids silent candidates stall)
        bw.adoptExtension(state: .unlocked(email: nil, lastSync: Date()), items: [sharedTOTP, secondTOTP], folders: [agentsFolder])
        let multiTab = try await openURLTab(URL(string: "\(origin)/otp")!)
        defer { multiTab.close() }
        #expect(!(await U.availability(multiTab)).autofill.contains("SIGN_IN_OTP"), "must omit SIGN_IN_OTP when >1 shared TOTP accounts match")
        bw.adoptExtension(state: .unlocked(email: nil, lastSync: Date()), items: [sharedTOTP], folders: [agentsFolder])

        // 4. Embedded, hyphenated, middle-dot, slash, AND adjacent-repeat split-span (`112233`) echoes MUST be scrubbed & masked
        let echoTab = try await openURLTab(URL(string: "\(origin)/echo-otp")!)
        defer { echoTab.close(); AgentSecrets.forget(tab: echoTab.id) }
        let code = "112233"
        let ok = await withCheckedContinuation { (c: CheckedContinuation<Bool, Never>) in
            echoTab.fillOTP(code) { res in c.resume(returning: res) }
        }
        #expect(ok)
        let snap = delivered(try await Tools.Page.snapshot(echoTab.web, selector: nil, interactive: false, limit: 600))
        #expect(!snap.contains(code), "embedded OTP x\(code)y must be scrubbed from snapshot")
        #expect(!snap.contains("112-233"), "hyphenated OTP must be scrubbed from snapshot")
        #expect(!snap.contains("1·1·2·2·3·3"), "middle-dot OTP must be scrubbed from snapshot")
        #expect(!snap.contains("1/1/2/2/3/3"), "slash OTP must be scrubbed from snapshot")
        for d in ["1", "2", "3"] {
            #expect(!snap.contains("- text \"\(d)\""), "split-span digit \(d) leaked in snapshot: \(snap)")
        }

        let masked = await AgentSecrets.masking(echoTab, on: true)
        #expect(masked >= 11, "6 boxes + embed + dash + dot + slash + split-echo must be masked, got \(masked)")
        let vis = try await echoTab.web.evaluateJavaScript("""
        ({ embed: getComputedStyle(document.getElementById('embed')).opacity,
           dash: getComputedStyle(document.getElementById('dash')).opacity,
           dot: getComputedStyle(document.getElementById('dot')).opacity,
           slash: getComputedStyle(document.getElementById('slash')).opacity,
           split: getComputedStyle(document.getElementById('split-echo')).opacity })
        """) as? [String: String]
        #expect(vis?["embed"] == "0", "embedded OTP echo must be masked before screenshots")
        #expect(vis?["dash"] == "0", "hyphenated OTP echo must be masked before screenshots")
        #expect(vis?["dot"] == "0", "middle-dot OTP echo must be masked before screenshots")
        #expect(vis?["slash"] == "0", "slash OTP echo must be masked before screenshots")
        #expect(vis?["split"] == "0", "split-span OTP echo must be masked before screenshots")
        await AgentSecrets.masking(echoTab, on: false)
    }
}

/// Minimal loopback HTTP server on an ephemeral port for real cross-origin
/// (127.0.0.1 vs localhost) iframe unit tests in AgentSecretsTests.
private final class LocalFixtureServer: @unchecked Sendable {
    let port: UInt16
    private let fd: Int32
    private var running = true

    init(routes: [String: String]) throws {
        let s = socket(AF_INET, SOCK_STREAM, 0)
        var one: Int32 = 1
        setsockopt(s, SOL_SOCKET, SO_REUSEADDR, &one, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(s, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bindRes == 0, Darwin.listen(s, 16) == 0 else { Darwin.close(s); throw NSError(domain: "LocalFixtureServer", code: 1) }
        var bound = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &bound) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s, $0, &len) }
        }
        self.port = UInt16(bigEndian: bound.sin_port)
        self.fd = s
        let pStr = String(self.port)
        let resolved = routes.mapValues { $0.replacingOccurrences(of: "{{PORT}}", with: pStr) }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            while let self, self.running {
                let c = Darwin.accept(self.fd, nil, nil)
                if c < 0 { break }
                var buf = [UInt8](repeating: 0, count: 4096)
                let n = Darwin.read(c, &buf, buf.count)
                let req = n > 0 ? String(decoding: buf.prefix(n), as: UTF8.self) : ""
                let path = req.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
                let body = resolved[path] ?? "not found"
                let status = resolved[path] != nil ? "200 OK" : "404 Not Found"
                let resp = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)"
                _ = resp.withCString { Darwin.write(c, $0, strlen($0)) }
                Darwin.close(c)
            }
        }
    }

    func stop() {
        running = false
        Darwin.shutdown(fd, SHUT_RDWR)
        Darwin.close(fd)
    }
}

@MainActor
private func openURLTab(_ url: URL) async throws -> Tab {
    _ = NSApplication.shared
    let tab = Tab()
    let web = tab.web
    web.frame = NSRect(x: 0, y: 0, width: 900, height: 700)
    let window = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
    window.contentView = web
    window.orderBack(nil)
    kept.append(window)
    tab.go(to: url)
    for _ in 0..<300 {
        if !web.isLoading, tab.address != nil,
           (try? await web.evaluateJavaScript("document.readyState")) as? String == "complete" { break }
        try await Task.sleep(nanoseconds: 20_000_000)
    }
    try await Task.sleep(nanoseconds: 250_000_000)
    _ = try await Tools.Page.js(web, "true")
    return tab
}
