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
    /// The page at one moment: its document and snapshot.
    struct Shot {
        let doc: String
        let text: String
        /// The snapshot stopped at its node limit: what is past it was not checked.
        var cut: Bool { text.contains("… (truncated at ") }
    }

    /// A line of a snapshot: as printed, its ref, and its words without the indent.
    struct Line: Equatable {
        let text: String
        let ref: String?
        var key: String { text.trimmingCharacters(in: .whitespaces) }

        init(_ text: String) {
            self.text = text
            ref = Line.ref(in: text)
        }

        /// The ref Copper printed: `- role "name" [ref=e3]`, right after the role
        /// and its quoted name — never one inside the name, which the page wrote.
        static func ref(in text: String) -> String? {
            var rest = Substring(text).drop { $0 == " " }
            guard rest.hasPrefix("- ") else { return nil }
            rest = rest.dropFirst(2)
            let role = rest.prefix { $0.isLetter || $0 == "-" }
            guard !role.isEmpty else { return nil }
            rest = rest.dropFirst(role.count)
            if rest.hasPrefix(" \"") {
                // Past the JSON string the snapshot quoted the name in (\" and \\ escaped).
                rest = rest.dropFirst(2)
                var escaped = false
                while let c = rest.first {
                    rest = rest.dropFirst()
                    if escaped { escaped = false } else if c == "\\" { escaped = true } else if c == "\"" { break }
                }
            }
            guard rest.hasPrefix(" [ref=") else { return nil }
            let ref = rest.dropFirst(6).prefix { $0 != "]" }
            return ref.isEmpty ? nil : String(ref)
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
            // The snapshot is the page's main document, to its node limit: frames and what is past it are not seen.
            let unseen = before.cut || after.cut ? "; beyond the first 600 nodes, not checked" : ""
            let d = diff(before.text, after.text)
            guard d.count > 0 else { return "### Changes\nNo change seen in the page's snapshot (its main document\(unseen))." }
            if Double(d.count) <= share * Double(max(d.total, 1)) {
                let head = "### Changes (\(d.added.count) added, \(d.changed.count) changed, \(d.removed.count) removed; other refs still valid\(unseen))"
                return head + "\n" + Tools.fence(render(d, cap: cap).joined(separator: "\n"))
            }
        }
        let fitted = Budget.fit(after.text, limit: pageBudget, maxLines: pageLines)
        let head = before.map { $0.doc == after.doc ? "### Page redrawn" : "### New page (earlier refs are gone)" } ?? "### New page"
        return head + "\n" + Tools.fence(fitted.text) + (fitted.notice.map { "\n" + $0 } ?? "")
    }

    // MARK: - the page

    /// The main document's snapshot (600 nodes, no frames), or nil when the page can't answer
    /// within a second. Not counted (Page.waiting): an alert the action raised stays open
    /// for the agent instead of being answered for it, and a page stopped in one just times out.
    @MainActor
    static func capture(_ tab: Tab) async -> Shot? {
        let body = "if (typeof window.__copper !== 'object') { \(Page.helper); } return window.__copper.snapshot('', false, 600, '');"
        guard let result = try? await Page.call(tab.web, body, timeout: 1, late: "", counted: false) as? [String: Any],
              let text = result["text"] as? String else { return nil }
        return Shot(doc: result["doc"] as? String ?? "", text: text)
    }

    /// Until the page has been quiet a moment: 50 ms with no change, 120 ms
    /// after the last one, `cap` at most (Ardia's observe.ts). Elements coming
    /// and going and their state count; Copper's own trail layer (the pointer
    /// and its click rings) and text ticking over (a clock) do not.
    @MainActor
    static func quiet(_ web: WKWebView, cap: TimeInterval = 1.5) async {
        let body = """
        return await new Promise(done => {
          let timer, over = false;
          const end = () => { if (over) return; over = true; clearTimeout(timer); watcher.disconnect(); done(true); };
          const ours = n => { const e = n && (n.nodeType === 1 ? n : n.parentElement); return !!(e && (e.id === '\(Trail.layerID)' || e.closest?.('#\(Trail.layerID)'))); };
          const watcher = new MutationObserver(records => {
            // Text swapped for text (a clock's textContent) is a ticker, not the page answering.
            const ticking = r => r.type === 'childList' && [...r.addedNodes, ...r.removedNodes].every(n => n.nodeType === 3);
            if (records.every(r => ours(r.target) || ticking(r) || (r.type === 'childList' && [...r.addedNodes, ...r.removedNodes].every(ours)))) return;
            clearTimeout(timer); timer = setTimeout(end, 120);
          });
          watcher.observe(document, { subtree: true, childList: true, attributes: true,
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
    /// `framed`: it acts in a frame, which the page's snapshot doesn't see — no report.
    /// A question the page asked (alert, confirm, prompt) ends it there: it stays
    /// open for browser_handle_dialog, and the answer says so (AgentDialogs.report).
    @MainActor
    static func reporting(_ tab: Tab, fresh: Bool = false, framed: Bool = false, asking: (UUID) -> Bool = AgentDialogs.isOpen,
                          _ act: () async throws -> String) async throws -> [Content] {
        if framed { return [.text(try await act())] }
        let before = fresh ? nil : await capture(tab)
        let said = try await act()
        guard fresh || before != nil, !asking(tab.id) else { return [.text(said)] }
        if let web = tab.built, Tools.pending(web) { return [.text(said)] }
        await quiet(tab.web)
        guard !asking(tab.id), let after = await capture(tab), !asking(tab.id) else { return [.text(said)] }
        return [.text(said + "\n\n" + report(before, after))]
    }

    // MARK: - repeat snapshots

    /// The last full snapshot each caller was shown of each tab, for a repeat
    /// to be a diff: another session never gets a diff against one it never saw,
    /// and two minutes on it gets the whole snapshot again.
    @MainActor static var shown: [String: (doc: String, scope: String, text: String, at: Date)] = [:]
    static let shownFor: TimeInterval = 120

    static func shownKey(_ tab: UUID, caller: String?) -> String { (caller ?? "-") + "|" + tab.uuidString }

    /// The last snapshot this caller was shown of this tab, while it is fresh.
    @MainActor
    static func lastShown(_ tab: UUID, caller: String?, now: Date = Date()) -> (doc: String, scope: String, text: String)? {
        shown = shown.filter { now.timeIntervalSince($0.value.at) < shownFor }
        return shown[shownKey(tab, caller: caller)].map { ($0.doc, $0.scope, $0.text) }
    }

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
        if Tools.Changes.Line.ref(in: line) != nil || t.hasPrefix("…") { return 1 }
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

/// Common failures with a stable code, set where they are thrown
/// (`Failure.code`), and a one-line remedy said under the error.
enum Remedies {
    static let remedy: [String: String] = [
        "stale_ref": "take a fresh browser_snapshot and use a ref from it",
        "covered": "close or scroll away what covers it (its button is in browser_snapshot), then retry",
        "not_visible": "open or scroll to what reveals it, or use another ref from browser_snapshot",
        "no_tab": "browser_tabs list, then pass tab (or browser_tabs select)",
        "timeout": "browser_snapshot to see where the page is, then retry or browser_wait_for",
        "unknown_key": "use a key name such as Enter, Tab, Escape, ArrowDown, or browser_type for text",
        "unknown_tool": "use a tool from tools/list",
        "js_error": "fix the function: one arrow function such as () => document.title",
        "not_filled": "take a fresh browser_snapshot and retry those fields with its refs",
    ]

    static func code(of error: Error) -> String? { (error as? Failure)?.code ?? (error as? Page.Failure)?.code }

    /// The failure's words, and its code and remedy when it has one — once.
    static func tagged(_ error: Error) -> String {
        let text = (error as? Failure)?.text ?? error.localizedDescription
        guard let code = code(of: error), let fix = remedy[code], !text.contains("\nremedy:") else { return text }
        return "\(text) (\(code))\nremedy: \(fix)"
    }
}
}
