import Foundation
import JavaScriptCore
import Testing
@testable import Search

// Bitwarden's popup that never learnt it had signed in. WebKit delivers an
// event to an extension page through the page's own `browser` global, or
// else `chrome`, and only if that is WebKit's namespace object. The shim gave
// the manifest's popup page a `chrome` of its own (for getViews) and put it
// in both globals, so no storage change or message ever reached a popup: the
// login waited a second for the new account to show in storage, threw
// "Account does not exist", and stayed on the form. And WebKit has no
// Symbol.dispose, which Bitwarden's vault code needs. ExtensionShims.script
// runs here in JavaScriptCore against a stand-in for WebKit's APIs.

private let popupPage = #"""
var window = this;
var document = {};
var navigator = { userAgent: "Mozilla/5.0 AppleWebKit/605.1.15 Chrome/140.0.0.0 Safari/537.36" };
var location = { protocol: "chrome-extension:", origin: "chrome-extension://abc", href: "chrome-extension://abc/popup/index.html",
  pathname: "/popup/index.html", ancestorOrigins: [] };
window.top = window;
window.setTimeout = function (f) { f(); };
// JavaScriptCore alone has no URL; the popup check needs only a path.
window.URL = window.URL || function (path) { this.pathname = "/" + String(path).replace(/^\//, ""); };
function event() { return { addListener: function () {}, removeListener: function () {}, hasListener: function () { return false; } }; }
function answer(value) { return function () { return Promise.resolve(value); }; }
var webkits = {
  runtime: {
    id: "abc", onMessage: event(), onConnect: event(), onInstalled: event(), onStartup: event(),
    getManifest: function () { return { manifest_version: 3, permissions: [], action: { default_popup: "popup/index.html" } }; },
    getURL: function (p) { return "chrome-extension://abc/" + p; },
    sendMessage: answer(undefined), sendNativeMessage: answer({}),
    connect: function () { return { onMessage: event(), onDisconnect: event(), postMessage: function () {} }; }
  },
  tabs: { getCurrent: answer(undefined), query: answer([]), get: answer(undefined), onUpdated: event() },
  storage: { local: { get: answer({}), set: answer(undefined) }, onChanged: event() },
  extension: { getViews: function () { return []; }, getBackgroundPage: function () { return null; } }
};
// WebKit's getViews and chrome.extension ignore a redefinition.
Object.freeze(webkits.extension);
window.browser = webkits;
window.chrome = webkits;
"""#

@available(macOS 15.4, *)
@MainActor private func popup() throws -> JSContext {
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("popup-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let js = try #require(JSContext())
    js.evaluateScript(popupPage)
    js.evaluateScript(ExtensionShims.shim(for: folder))
    return js
}

private func value(_ js: JSContext, _ script: String) -> String {
    js.evaluateScript(script)?.toString() ?? "undefined"
}

@available(macOS 15.4, *)
@MainActor @Test func aPopupKeepsWebKitsNamespaceWhereWebKitLooks() throws {
    let js = try popup()
    #expect(value(js, "window.__searchShim === true") == "true")
    // WebKit's object stays in `browser`, so events still reach the page…
    #expect(value(js, "window.browser === webkits") == "true")
    // …and the page's own `chrome` still lists the popup among popup views.
    #expect(value(js, "window.chrome !== webkits && chrome.extension.getViews({ type: 'popup' }).includes(window)") == "true")
    #expect(value(js, "chrome.runtime === webkits.runtime") == "true")
    // A polyfill put in `browser` now would leave WebKit neither global.
    js.evaluateScript("window.browser = { runtime: { id: 'abc' } }")
    #expect(value(js, "window.browser === webkits") == "true")
}

@available(macOS 15.4, *)
@MainActor @Test func anExtensionPageKeepsTakingAPolyfillWhileChromeIsWebKits() throws {
    let js = try popup()
    // Not the popup: `chrome` stays WebKit's, so `browser` may be replaced.
    js.evaluateScript("""
        var polyfill = { runtime: { id: 'abc' } };
        Object.getOwnPropertyDescriptor(window, 'chrome').set.call(window, webkits);
        """)
    #expect(value(js, "window.chrome === webkits") == "true")
    js.evaluateScript("window.browser = polyfill")
    #expect(value(js, "window.browser === polyfill") == "true")
    // A replacement that hides the APIs is still refused.
    js.evaluateScript("window.browser = {}")
    #expect(value(js, "window.browser === polyfill") == "true")
}

@available(macOS 15.4, *)
@MainActor @Test func symbolDisposeIsThereBeforeTheExtensionsCode() throws {
    let js = try popup()
    #expect(value(js, "typeof Symbol.dispose") == "symbol")
    #expect(value(js, "typeof Symbol.asyncDispose") == "symbol")
    // A class naming the method gets it under the symbol, not "undefined".
    #expect(value(js, "(class { [Symbol.dispose]() {} }).prototype.hasOwnProperty('undefined')") == "false")
}
