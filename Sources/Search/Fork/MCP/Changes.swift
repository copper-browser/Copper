import WebKit

// Fork (change-report): what an action changed, said in its own answer, so an
// agent needn't read the page again after every click. Ideas ported from
// Ardia's CLI (github.com/ardia-browser/plugins, Apache-2.0): the change
// report and its settle (browse/changes/report.ts, observe.ts), the budgeted
// snapshot (snapshot/budget.ts), the repeat snapshot as a diff
// (snapshot/since.ts) and error codes with a remedy (browse/remedies.ts).
//
// Everything works on the snapshot's lines ("- role "name" [ref=e3] …"):
// refs live on the elements (Page.helper), so a ref in both snapshots of one
// document is the same element.

extension Tools {
enum Changes {
    /// The page at one moment: its address, title, document and snapshot.
    struct Shot {
        let url: String
        let title: String
        let doc: String
        let text: String
    }

    /// A line of a snapshot: as printed, its ref, and its words without the indent.
    struct Line: Equatable {
        let text: String
        let ref: String?
        var key: String { text.trimmingCharacters(in: .whitespaces) }
        var depth: Int { text.prefix { $0 == " " }.count }

        init(_ text: String) {
            self.text = text
            if let open = text.range(of: "[ref=") {
                ref = String(text[open.upperBound...].prefix { $0 != "]" })
            } else {
                ref = nil
            }
        }
    }

    struct Diff: Equatable {
        var added: [Line] = []
        var changed: [(was: Line, now: Line)] = []
        var removed: [Line] = []
        var unchanged = 0
        var count: Int { added.count + changed.count + removed.count }
        var total: Int { unchanged + changed.count + max(added.count, removed.count) }

        static func == (a: Diff, b: Diff) -> Bool {
            a.added == b.added && a.removed == b.removed && a.unchanged == b.unchanged
                && a.changed.map(\.was) == b.changed.map(\.was) && a.changed.map(\.now) == b.changed.map(\.now)
        }
    }

    static func lines(_ text: String) -> [Line] {
        text.split(separator: "\n", omittingEmptySubsequences: true).map { Line(String($0)) }
    }

    /// Lines with a ref are matched by ref (changed when their words differ);
    /// the rest by their words, each matched once.
    static func diff(_ before: String, _ after: String) -> Diff {
        let old = lines(before), now = lines(after)
        var byRef: [String: Line] = [:]
        var words: [String: Int] = [:]
        for line in old {
            if let ref = line.ref { byRef[ref] = line } else { words[line.key, default: 0] += 1 }
        }
        var out = Diff()
        for line in now {
            if let ref = line.ref {
                if let was = byRef.removeValue(forKey: ref) {
                    if was.key == line.key { out.unchanged += 1 } else { out.changed.append((was, line)) }
                } else {
                    out.added.append(line)
                }
            } else if let n = words[line.key], n > 0 {
                words[line.key] = n - 1
                out.unchanged += 1
            } else {
                out.added.append(line)
            }
        }
        for line in old {
            if let ref = line.ref {
                if byRef[ref] != nil { out.removed.append(line) }
            } else if let n = words[line.key], n > 0 {
                words[line.key] = n - 1
                out.removed.append(line)
            }
        }
        return out
    }

    /// The diff as +/~/- lines, at most `cap` of them.
    static func render(_ d: Diff, cap: Int) -> [String] {
        func plain(_ l: Line) -> String { Tools.oneLine(l.key.hasPrefix("- ") ? String(l.key.dropFirst(2)) : l.key, limit: 200) }
        var out = d.added.map { "+ " + plain($0) }
            + d.changed.map { "~ " + plain($0.now) + " (was: " + Tools.oneLine(plain($0.was), limit: 80) + ")" }
            + d.removed.map { "- " + plain($0) }
        if out.count > cap {
            let more = out.count - cap
            out = Array(out.prefix(cap)) + ["… \(more) more changed lines: browser_snapshot for all"]
        }
        return out
    }

    /// What an action changed, from the page before it and after it. A new
    /// document (or one redrawn past `share`) gets its snapshot, fitted; the
    /// same one its changes, at most `cap` lines.
    static func report(_ before: Shot?, _ after: Shot, cap: Int = 40, pageBudget: Int = 6000, pageLines: Int = 150, share: Double = 0.6) -> String {
        if let before, !before.doc.isEmpty, before.doc == after.doc {
            let d = diff(before.text, after.text)
            guard d.count > 0 else { return "### Changes\nNothing on the page changed." }
            if Double(d.count) <= share * Double(max(d.total, 1)) {
                let head = "### Changes (\(d.added.count) added, \(d.changed.count) changed, \(d.removed.count) removed; other refs still valid)"
                return head + "\n" + Tools.fence(render(d, cap: cap).joined(separator: "\n"))
            }
        }
        let fitted = Budget.fit(after.text, limit: pageBudget, maxLines: pageLines)
        let head = before.map { $0.doc == after.doc ? "### Page redrawn" : "### New page (earlier refs are gone)" } ?? "### New page"
        return head + "\n" + Tools.fence(fitted.text) + (fitted.notice.map { "\n" + $0 } ?? "")
    }

    // MARK: - the page

    /// The main document's snapshot (600 nodes, no frames), or nil when the page can't answer.
    @MainActor
    static func capture(_ tab: Tab) async -> Shot? {
        let web = tab.web
        guard let result = try? await Page.js(web, "window.__copper.snapshot('', false, 600, '')") as? [String: Any],
              let text = result["text"] as? String else { return nil }
        return Shot(url: web.url?.absoluteString ?? "", title: tab.title, doc: result["doc"] as? String ?? "", text: text)
    }

    /// Until the page has been quiet a moment: 50 ms with no change, 120 ms
    /// after the last one, `cap` at most (Ardia's observe.ts).
    @MainActor
    static func quiet(_ web: WKWebView, cap: TimeInterval = 1.5) async {
        let body = """
        return await new Promise(done => {
          let timer, over = false;
          const end = () => { if (over) return; over = true; clearTimeout(timer); watcher.disconnect(); done(true); };
          const watcher = new MutationObserver(() => { clearTimeout(timer); timer = setTimeout(end, 120); });
          watcher.observe(document, { subtree: true, childList: true, characterData: true, attributes: true,
            attributeFilter: ['hidden', 'disabled', 'open', 'aria-hidden', 'aria-expanded', 'aria-selected', 'aria-checked'] });
          timer = setTimeout(end, 50);
          setTimeout(end, ms);
        });
        """
        let began = Date()
        defer { Tools.phases?.add("settle", since: began) }
        _ = try? await Page.call(web, body, ["ms": Int(cap * 1000)], timeout: cap + 0.3, late: "", counted: false)
    }

    /// Run an action, then answer with what it said and what it changed.
    /// `fresh`: the action loads a page (navigate), so there is no before.
    @MainActor
    static func reporting(_ tab: Tab, fresh: Bool = false, _ act: () async throws -> String) async throws -> [Content] {
        let before = fresh ? nil : await capture(tab)
        let said = try await act()
        guard fresh || before != nil else { return [.text(said)] }
        if let web = tab.built, Tools.pending(web) { return [.text(said)] }
        await quiet(tab.web)
        guard let after = await capture(tab) else { return [.text(said)] }
        return [.text(said + "\n\n" + report(before, after))]
    }

    // MARK: - repeat snapshots

    /// The last full snapshot each tab was shown, for a repeat to be a diff.
    @MainActor static var shown: [UUID: (doc: String, scope: String, text: String)] = [:]

    /// A repeat snapshot of the same document and scope as only its changes,
    /// when under `share` of it changed; nil when the whole snapshot should go.
    static func since(_ last: (doc: String, scope: String, text: String)?, doc: String, scope: String, text: String, share: Double = 0.4) -> String? {
        guard let last, !doc.isEmpty, last.doc == doc, last.scope == scope else { return nil }
        let d = diff(last.text, text)
        guard d.total > 0, Double(d.count) < share * Double(d.total) else { return nil }
        guard d.count > 0 else { return "No changes since your last snapshot of this page: all its refs are still valid. Pass full: true for the whole snapshot again." }
        let body = render(d, cap: 150).joined(separator: "\n")
        guard body.count * 2 < text.count else { return nil }
        return "Changes since your last snapshot of this page (\(d.unchanged) lines unchanged, their refs still valid; full: true for everything):\n" + Tools.fence(body)
    }
}

// MARK: - snapshot budget

/// A snapshot fitted to a number of characters in whole lines: controls
/// first, then headings and landmarks, then text, each with the lines it sits
/// under; and one line saying what was left out.
enum Budget {
    static let snapshotLimit = 12_000

    static let context: Set<String> = [
        "heading", "banner", "navigation", "main", "complementary", "contentinfo", "region", "form", "search", "dialog",
        "alertdialog", "label", "table", "grid", "list", "listbox", "menu", "menubar", "toolbar", "tablist", "tabpanel",
        "article", "alert", "status", "group", "iframe", "feed",
    ]

    /// 1: a control (or Copper's own note); 2: a heading or landmark; 3: text.
    static func tier(_ line: String) -> Int {
        let t = line.trimmingCharacters(in: .whitespaces)
        if t.contains("[ref=") || t.hasPrefix("…") { return 1 }
        let role = t.hasPrefix("- ") ? String(t.dropFirst(2).prefix { $0 != " " }) : ""
        return context.contains(role) ? 2 : 3
    }

    static func fit(_ text: String, limit: Int, maxLines: Int = .max) -> (text: String, notice: String?) {
        let rows = text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        guard text.count > limit || rows.count > maxLines else { return (text, nil) }
        let tiers = rows.map(tier)
        let depth = rows.map { $0.prefix { $0 == " " }.count }
        var parent = [Int](repeating: -1, count: rows.count), stack: [Int] = []
        for i in rows.indices {
            while let top = stack.last, depth[top] >= depth[i] { stack.removeLast() }
            parent[i] = stack.last ?? -1
            stack.append(i)
        }
        let room = limit - 220 // the notice
        var kept = [Bool](repeating: false, count: rows.count)
        var used = 0, count = 0
        for want in 1...3 {
            for i in rows.indices where tiers[i] == want && !kept[i] {
                var chain: [Int] = []
                var at = i
                while at >= 0, !kept[at] { chain.append(at); at = parent[at] }
                let need = chain.reduce(0) { $0 + rows[$1].count + 1 }
                guard used + need <= room, count + chain.count <= maxLines else { continue }
                used += need; count += chain.count
                for c in chain { kept[c] = true }
            }
        }
        func shown(_ t: Int) -> String {
            let all = tiers.indices.filter { tiers[$0] == t }
            return "\(all.filter { kept[$0] }.count)/\(all.count)"
        }
        let body = rows.indices.filter { kept[$0] }.map { rows[$0] }.joined(separator: "\n")
        let notice = "[fit to \(limit) chars, controls first: \(shown(1)) controls, \(shown(2)) headings and landmarks, \(shown(3)) text lines; pass selector, interactive: true or full: true for the rest]"
        return (body, notice)
    }
}

// MARK: - error codes

/// Common failures with a stable code and a one-line remedy, matched on
/// their words so every tool's errors get them.
enum Remedies {
    static let table: [(code: String, says: [String], remedy: String)] = [
        ("stale_ref", ["no element for ref:", "is not on the page any more", "not on the page any more"], "take a fresh browser_snapshot and use a ref from it"),
        ("covered", ["covered by ", "Something else is on top"], "close or scroll away what covers it (its button is in browser_snapshot), then retry"),
        ("not_visible", ["not visible (", "outside the visible page", "outside the page's viewport"], "open or scroll to what reveals it, or use another ref from browser_snapshot"),
        ("no_tab", ["no tab ", "your tab was closed", "the tab you named was closed", "no active tab", "no tab of your own"], "browser_tabs list, then pass tab (or browser_tabs select)"),
        ("timeout", ["Timed out", "timed out", "No answer after"], "browser_snapshot to see where the page is, then retry or browser_wait_for"),
        ("unknown_key", ["Unknown key"], "use a key name such as Enter, Tab, Escape, ArrowDown, or browser_type for text"),
        ("unknown_tool", ["Unknown tool"], "use a tool from tools/list"),
        ("js_error", ["JavaScript:", "did not parse"], "fix the function: one arrow function such as () => document.title"),
        ("not_filled", ["fields not filled"], "take a fresh browser_snapshot and retry those fields with its refs"),
    ]

    static func code(for text: String) -> (code: String, remedy: String)? {
        table.first { row in row.says.contains { text.contains($0) } }.map { ($0.code, $0.remedy) }
    }

    /// The failure's words with its code and remedy, once.
    static func tagged(_ text: String) -> String {
        guard let hit = code(for: text), !text.contains("(\(hit.code))") else { return text }
        return "\(text) (\(hit.code))\nremedy: \(hit.remedy)"
    }
}
}
