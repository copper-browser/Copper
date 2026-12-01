// The control for perf/sites.py: a bare WKWebView — Safari's engine with none of
// a browser around it — opening one URL N times in fresh views, its window parked
// off every screen but ordered in (as headless Copper's is), so WebKit treats the
// page as visible without taking anyone's screen. Prints one JSON line per load:
// usable_ms (until MARKER, a JS expression, is true; polled every 25 ms), fcp_ms, load_ms.
// Build: swiftc -O perf/webkitbase.swift -o WebKitBase.app/Contents/MacOS/WebKitBase (+ an Info.plist)
// Run:   open -W -n -g WebKitBase.app --stdout out.txt --args URL N 'MARKER'
import AppKit
import WebKit

let args = CommandLine.arguments
let url = URL(string: args[1])!
let runs = Int(args[2]) ?? 3
let marker = args.count > 3 ? args[3] : "document.readyState === 'complete'"
// --rules A.json,B.json: content rule lists (WebKit JSON) on every load, as Copper's Shield puts them on.
// --late: a configuration of its own per load, the lists added when the first navigation is decided (Copper's Shield.tune);
// --early: the same, but added before the view is made.
let report = args.contains("--report")
// --extctl: a WKWebExtensionController on the configuration (no extensions in it), as Copper's every tab has.
let extctl = args.contains("--extctl")
// --same: one view, navigated again each run (a page's process and memory cache kept, as Copper's tabs share a site's process)
let same = args.contains("--same")
let late = args.contains("--late"), early = args.contains("--early")
var compiled: [WKContentRuleList] = []
let rules = args.firstIndex(of: "--rules").map { args[$0 + 1].split(separator: ",").map(String.init) } ?? []

final class Runner: NSObject, WKNavigationDelegate {
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if late, action.targetFrame?.isMainFrame ?? true, !added.contains(ObjectIdentifier(webView)) {
            added.insert(ObjectIdentifier(webView))
            for list in compiled { webView.configuration.userContentController.add(list) }
        }
        decisionHandler(.allow)
    }
    var added = Set<ObjectIdentifier>()
    var reported = 0
    // --report: WKNavigationDelegatePrivate's per-action callback, as Copper's Shield counts blocked loads with it.
    override func responds(to sel: Selector!) -> Bool {
        if sel == NSSelectorFromString("_webView:contentRuleListWithIdentifier:performedAction:forURL:") { return report }
        return super.responds(to: sel)
    }
    @objc(_webView:contentRuleListWithIdentifier:performedAction:forURL:)
    func webView(_ webView: WKWebView, contentRuleListWithIdentifier identifier: String, performedAction action: NSObject, forURL url: URL) {
        reported += 1
    }
    let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1440, height: 900),
                          styleMask: [.borderless], backing: .buffered, defer: false)
    let config: WKWebViewConfiguration = {
        let c = WKWebViewConfiguration()
        // What Safari and Copper send (Tab.swift `Web.userAgentName`): without it YouTube serves another page.
        let safari = Bundle(path: "/Applications/Safari.app")?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "26.5"
        c.applicationNameForUserAgent = "Version/\(safari) Safari/605.1.15"
        if extctl, #available(macOS 15.4, *) { c.webExtensionController = WKWebExtensionController(configuration: .nonPersistent()) }
        c.websiteDataStore = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "5E4C0000-0000-4000-8000-0000000000AB")!)
        return c
    }()
    var web: WKWebView?
    var t0 = Date()
    var run = 0

    func next() {
        guard run < runs else { NSApp.terminate(nil); return }
        if same, let w = web {
            t0 = Date()
            w.load(URLRequest(url: url))
            poll()
            return
        }
        web?.removeFromSuperview()
        var made = config
        if late || early {
            made = config.copy() as! WKWebViewConfiguration
            made.userContentController = WKUserContentController()
            if early { for list in compiled { made.userContentController.add(list) } }
        }
        let w = WKWebView(frame: window.contentView!.bounds, configuration: made)
        w.navigationDelegate = self
        // As headless Copper does (Fork/Headless.swift): an off-screen window is "occluded", and WebKit would treat the page as a background tab.
        let off = NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")
        if w.responds(to: off) {
            typealias Setter = @convention(c) (AnyObject, Selector, Bool) -> Void
            unsafeBitCast(w.method(for: off), to: Setter.self)(w, off, false)
        }
        window.contentView!.addSubview(w)
        web = w
        t0 = Date()
        w.load(URLRequest(url: url))
        poll()
    }

    func poll() {
        let js = "(() => JSON.stringify({ready: !!(\(marker)), origin: performance.timeOrigin, fcp: (performance.getEntriesByType('paint').find(e => e.name === 'first-contentful-paint') || {}).startTime, load: (performance.getEntriesByType('navigation')[0] || {}).loadEventEnd, title: document.title.slice(0, 60), di: (performance.getEntriesByType('navigation')[0] || {}).domInteractive, re: (performance.getEntriesByType('navigation')[0] || {}).responseEnd}))()"
        web?.evaluateJavaScript(js) { value, _ in
            let s = (value as? String).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] } ?? [:]
            let ms = Date().timeIntervalSince(self.t0) * 1000
            let fresh = (s["origin"] as? Double ?? 0) >= self.t0.timeIntervalSince1970 * 1000 - 50  // the new document, not the last one
            if (fresh && s["ready"] as? Bool == true) || ms > 45000 {
                let base = (s["origin"] as? Double ?? 0) - self.t0.timeIntervalSince1970 * 1000
                let fcp = (s["fcp"] as? Double).map { Int(base + $0) }
                let load = (s["load"] as? Double).flatMap { $0 > 0 ? Int(base + $0) : nil }
                print("{\"case\": \"webkit\", \"run\": \(self.run), \"usable_ms\": \(ms > 45000 ? "null" : String(Int(ms))), \"fcp_ms\": \(fcp.map(String.init) ?? "null"), \"load_ms\": \(load.map(String.init) ?? "null"), \"overhead_ms\": \(Int(base)), \"responseEnd\": \(Int(s["re"] as? Double ?? -1)), \"domInteractive\": \(Int(s["di"] as? Double ?? -1)), \"reported\": \(self.reported), \"title\": \"\((s["title"] as? String ?? "").replacingOccurrences(of: "\"", with: ""))\"}")
                fflush(stdout)
                self.run += 1
                DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.next() }
            } else {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) { self.poll() }
            }
        }
    }
}

func compileRules(_ done: @escaping () -> Void) {
    guard let path = rules.first else { return done() }
    let store = WKContentRuleListStore(url: URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("wkb-rules"))!
    var left = rules.count
    for (n, file) in rules.enumerated() {
        let json = try! String(contentsOfFile: file, encoding: .utf8)
        store.compileContentRuleList(forIdentifier: "r\(n)-\(json.count)", encodedContentRuleList: json) { list, error in
            if let list { compiled.append(list); if !late && !early { runner.config.userContentController.add(list) } } else { FileHandle.standardError.write("rules \(file): \(String(describing: error))\n".data(using: .utf8)!) }
            left -= 1
            if left == 0 { done() }
        }
    }
    _ = path
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)  // no Dock icon, never takes focus
let runner = Runner()
runner.window.orderFrontRegardless()
DispatchQueue.main.async { compileRules { runner.next() } }
app.run()
