import AppKit
import WebKit

// Fork (float-land): `./bench player land [tab|back|button]` — a floating
// video brought home (its tab picked, Copper back in front, or the little
// window's ↗), timed from the ask: when the page is back in the window, its
// next presentation, when it is seen (full opacity), and from the page
// itself (requestVideoFrameCallback) the first frame drawn, when the video
// stopped changing size, the longest gap between frames, any jump in the
// film against the clock, any pause, seek or stall, and how far the page
// moved from where it was left (`scrolled`). `player landed`
// reads the last one.

@MainActor
enum FloatLand {
    private static var last: [String: Any] = ["error": "no landing timed yet"]

    static func start(_ how: String, in browser: Browser) -> [String: Any] {
        guard let id = browser.floating, let tab = browser.tabs.first(where: { $0.id == id }), let web = tab.built else {
            return ["error": "nothing floating: `player away`, or leave a tab that plays"]
        }
        last = ["error": "still timing"]
        web.callAsyncJavaScript(arm, arguments: [:], in: nil, in: .page) { armed in // the page's world: it reads where Isolate left the page
            MainActor.assumeIsolated {
                guard (try? armed.get()) as? Bool == true else { last = ["error": "no video on the page"]; return }
                let t0 = Date().timeIntervalSince1970 * 1000
                let clock = { Date().timeIntervalSince1970 * 1000 - t0 }
                switch how {
                case "back": browser.away(false, now: true)
                case "button": browser.floater.onReturn?()
                default: browser.select(tab)
                }
                var out: [String: Any] = ["how": how, "landed_ms": clock()]
                let home = Windows.window(of: browser)
                // Every 2 ms until the page is in the window again (at most a second).
                var tries = 0
                Timer.scheduledTimer(withTimeInterval: 0.002, repeats: true) { timer in
                    MainActor.assumeIsolated {
                        tries += 1
                        if tries > 500 { timer.invalidate() }
                        guard web.window === home, web.window != nil else { return }
                        if out["attach_ms"] == nil {
                            out["attach_ms"] = clock()
                            out["size"] = "\(Int(web.frame.width))x\(Int(web.frame.height))"
                            (web as? PageView)?.afterNextPresentation { out["presented_ms"] = clock() }
                        }
                        // Seen: on the stage at full opacity (a held page waits at 0).
                        guard web.alphaValue == 1 else { return }
                        timer.invalidate()
                        out["shown_ms"] = clock()
                    }
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    web.callAsyncJavaScript(read, arguments: ["t0": t0], in: nil, in: .page) { result in
                        MainActor.assumeIsolated {
                            let page = (try? result.get()) as? [String: Any] ?? ["error": "the page did not answer"]
                            out.merge(page) { mine, _ in mine }
                            last = out
                        }
                    }
                }
            }
        }
        return ["timing": how, "read": "./bench player landed (in 2 s)"]
    }

    static func result() -> [String: Any] { last }

    /// Listens to the floating video: every frame it draws, and any pause, seek or stall.
    private static let arm = """
    var v = document.querySelector('video[data-office-float]') || document.querySelector('video');
    if (!v) return false;
    if (window.__copperLand) window.__copperLand.done = true;
    var L = window.__copperLand = { v: v, frames: [], events: [], done: false, at: window.__officeFloatAt ? window.__officeFloatAt[1] : scrollY };
    var box = function () { var r = v.getBoundingClientRect(); return Math.round(r.width) + 'x' + Math.round(r.height); };
    ['pause', 'seeking', 'waiting', 'stalled', 'emptied'].forEach(function (e) {
      v.addEventListener(e, function () { if (!L.done) L.events.push([Date.now(), e]); });
    });
    var frame = function (now, md) {
      if (L.done) return;
      L.frames.push([Date.now(), md.mediaTime, box(), document.documentElement.classList.contains('office-floating')]);
      v.requestVideoFrameCallback(frame);
    };
    v.requestVideoFrameCallback(frame);
    return true;
    """

    /// What the page saw after `t0`.
    private static let read = """
    var L = window.__copperLand;
    if (!L) return { error: 'not armed' };
    L.done = true;
    var f = L.frames.filter(function (x) { return x[0] >= t0; });
    if (!f.length) return { error: 'no frame drawn after the landing', paused: L.v.paused };
    var size = function (x) { return x[2] + (x[3] ? ' (floated)' : ''); };
    var sizes = [], gap = f[0][0] - t0, drift = 0, settled = 0, i;
    for (i = 0; i < f.length; i++) {
      if (!sizes.length || sizes[sizes.length - 1] !== size(f[i])) sizes.push(size(f[i]));
      if (i) {
        gap = Math.max(gap, f[i][0] - f[i - 1][0]);
        drift = Math.max(drift, Math.abs((f[i][1] - f[i - 1][1]) * 1000 - (f[i][0] - f[i - 1][0])));
      }
      if (size(f[i]) !== size(f[f.length - 1])) settled = 0; else if (!settled) settled = f[i][0] - t0;
    }
    return { first_frame_ms: f[0][0] - t0, settled_ms: settled, sizes: sizes, frames: f.length, max_gap_ms: gap,
             drift_ms: Math.round(drift), events: L.events.filter(function (e) { return e[0] >= t0; }).map(function (e) { return e[1]; }),
             paused: L.v.paused, scrolled: Math.round(scrollY - L.at) };
    """
}

/// Fork (float-land): the floating window holds the page at the size it had
/// in its tab, scaled down to fill the window. Squeezed to the window's own
/// size, the page saw a 440-wide viewport: YouTube laid its player out for
/// it, and on landing laid it out again over ~350 ms through two sizes. Now
/// the page never changes size, so it lands as it left.
final class FloatFit: NSView {
    private let page: NSView
    private let held: NSSize

    /// The page just put down. Its last picture is still the floated one
    /// (the video over the whole page) until WebKit draws it in the tab, so
    /// the stage keeps the page it had under it until then (page-hold).
    static weak var landed: NSView?

    /// Once: whether `page` is the one just put down.
    static func landing(_ page: NSView) -> Bool {
        guard page === landed else { return false }
        landed = nil
        return true
    }

    init(_ page: NSView, frame: NSRect) {
        self.page = page
        // A page not on a stage (no size yet) takes the window's.
        held = page.frame.width > 1 && page.frame.height > 1 ? page.frame.size : frame.size
        super.init(frame: frame)
        autoresizingMask = [.width, .height]
        page.removeFromSuperview()
        page.autoresizingMask = []
        addSubview(page)
        fit()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        fit()
    }

    /// Fill, centred: the floated video is the page's whole width or height
    /// (object-fit: contain), so the window shows all of it and no page edge.
    private func fit() {
        guard frame.width > 0, frame.height > 0 else { return }
        let scale = max(frame.width / held.width, frame.height / held.height)
        setBoundsSize(NSSize(width: frame.width / scale, height: frame.height / scale))
        page.frame = NSRect(x: (bounds.width - held.width) / 2, y: (bounds.height - held.height) / 2,
                            width: held.width, height: held.height)
    }
}

extension FloatFit {
    /// Fork (float-land): coming back to the tab already in front (Copper
    /// back from another app), the page is drawn once without its float
    /// styling, out of sight in the little window, before it lands — so
    /// the tab never shows the floated picture (the video over the whole
    /// page) for the frames until WebKit draws it there. No later than
    /// 0.15 s.
    static func unfloat(_ web: WKWebView, then land: @escaping () -> Void) {
        guard web.superview is FloatFit, let window = web.window else { return land() }
        window.alphaValue = 0
        var done = false
        let once = {
            guard !done else { return }
            done = true
            land()
        }
        web.evaluateJavaScript(Isolate.off) { _, _ in
            MainActor.assumeIsolated {
                if let page = web as? PageView { page.afterNextPresentation(once) } else { once() }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: once)
    }
}
