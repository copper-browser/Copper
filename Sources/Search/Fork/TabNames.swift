import AppKit
import SwiftUI

// Fork (tab-names): your own name for a tab, over the page's title.
//
// - Double-click a tab (a sidebar row or a tab in the strip), or Rename Tab…
//   on its right-click menu: the title turns into a field with the name
//   selected. Return keeps it, Escape leaves it, a click away keeps it.
//   An empty name gives the page's own title back (the field's placeholder
//   says which).
// - The name lives on the tab (`Tab.customName`, which `Tab.label` prefers,
//   so the row, the strip, ⌘K, ⌘T and the task manager all say it) and in
//   the session (`Session.Entry.name`), so it survives a relaunch.
// - A pinned square has no title to edit in place, so Rename Tab… asks in a
//   sheet; a double-click on a pin still changes its letter. A canvas's tab
//   renames the canvas itself (CanvasRenaming).
// - Why the double-click is caught here and not with a second tap gesture:
//   a row carrying a double tap has to wait out the double-click delay
//   before a single click can be answered (TabBar's OneClick). The row keeps
//   its one instant click and tells `TabDoubleClick` about it; the next
//   mouse-down, if the system counts it as that click's second, renames the
//   tab and goes no further.

@MainActor
@Observable
final class TabRenaming {
    static let shared = TabRenaming()

    /// The tab whose title is a field right now.
    private(set) var tab: Tab.ID?
    /// The window it is being renamed in (the same tab is drawn in every
    /// window that shows its space; only one of them gets the field).
    @ObservationIgnored private weak var browser: Browser?
    /// What the field holds, kept here too, so a field drawn again (the row
    /// rebuilt while its page wakes) comes back with what was typed.
    @ObservationIgnored var draft = ""
    /// What the field started with: while it still holds just that, it is
    /// all selected, ready to be typed over.
    @ObservationIgnored private(set) var started = ""
    /// How many times the field has taken the keyboard back from the app
    /// this rename (a page waking takes it); bounded, never a tug of war.
    @ObservationIgnored var reclaims = 0

    /// The tab being renamed in this window, for the rows to compare with.
    func target(in browser: Browser) -> Tab.ID? {
        guard let tab, self.browser === browser else { return nil }
        return tab
    }

    func isRenaming(_ id: Tab.ID) -> Bool { tab == id }

    /// Rename Tab… on the menu. After the menu has gone: a field asked for
    /// while the context menu is still closing loses the keyboard to it.
    func ask(_ tab: Tab, in browser: Browser) {
        DispatchQueue.main.async { self.begin(tab, in: browser) }
    }

    /// The title becomes a field (or, for a pin, a sheet asks).
    func begin(_ tab: Tab, in browser: Browser) {
        if let id = CanvasTabs.showing(tab) {
            if let entry = Canvases.shared.entry(id), CanvasRowActions.canRename(entry) {
                CanvasRenaming.shared.ask(tab, in: browser)
            }
            return
        }
        guard Self.renamable(tab) else { return }
        browser.cancelTabEdit()
        if tab.pin != nil {
            TabRenameSheet.ask(tab, in: browser)
            return
        }
        self.browser = browser
        draft = tab.label
        started = tab.label
        reclaims = 0
        self.tab = tab.id
    }

    /// Return (or a click away): the field's text becomes the name.
    func commit(_ typed: String, for tab: Tab, handBack: Bool) {
        guard self.tab == tab.id else { return }
        end(handBack: handBack)
        apply(typed, to: tab)
    }

    /// Escape: the name stays as it was.
    func cancel() {
        guard tab != nil else { return }
        end(handBack: true)
    }

    /// Escape in the window's key monitor (App.swift), which hears it before
    /// the field does.
    func escape(in browser: Browser) -> Bool {
        guard target(in: browser) != nil else { return false }
        cancel()
        return true
    }

    /// The name, set: nil when it is empty or just the page's title again.
    func apply(_ typed: String, to tab: Tab) {
        let name = Self.clean(typed, title: tab.title)
        guard name != tab.customName else { return }
        tab.customName = name
        Spaces.shared.keep(pins: false)
    }

    /// One line, trimmed, at most 200 characters; nothing when it is empty
    /// or the page's own title (so the tab follows the page again).
    nonisolated static func clean(_ typed: String, title: String) -> String? {
        let line = typed.components(separatedBy: .newlines).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, line != title else { return nil }
        return String(line.prefix(200))
    }

    /// A tab with a page — a blank one isn't kept, so its name wouldn't be.
    static func renamable(_ tab: Tab) -> Bool {
        !tab.isBlank || tab.pending != nil
    }

    private func end(handBack: Bool) {
        let browser = self.browser
        tab = nil
        self.browser = nil
        guard handBack else { return }
        // The keyboard back to the page, as the address field gives it back.
        DispatchQueue.main.async {
            guard let browser, !browser.fieldShowing, browser.editingTab == nil,
                  let web = browser.active?.web, let window = web.window else { return }
            window.makeFirstResponder(web)
        }
    }
}

// MARK: - the double-click

@MainActor
enum TabDoubleClick {
    private struct Armed {
        let tab: Tab.ID
        weak var browser: Browser?
        let window: Int
        let time: TimeInterval
    }

    private static var armed: Armed?
    private static var monitor: Any?

    /// A tab's row answered a single click (on its mouse-up). If the next
    /// mouse-down is that click's second, the tab is renamed.
    static func clicked(_ tab: Tab, in browser: Browser) {
        let event = NSApp.currentEvent
        let mouse = event.map { $0.type == .leftMouseUp || $0.type == .leftMouseDown } ?? false
        // A second click answered as a single one (nothing was armed) is
        // not the first of a new pair.
        if mouse, let event, event.clickCount != 1 {
            armed = nil
            return
        }
        watch()
        let window = mouse ? event?.windowNumber ?? -1 : Windows.window(of: browser)?.windowNumber ?? -1
        let time = mouse ? event?.timestamp ?? 0 : ProcessInfo.processInfo.systemUptime
        armed = Armed(tab: tab.id, browser: browser, window: window, time: time)
    }

    /// `bench sections click ID double`: a hand's double-click at `point`
    /// (window base coordinates), through the app's queue so the app's own
    /// monitors see it, the second click a hand's beat after the first.
    static func bench(at point: NSPoint, in window: NSWindow) {
        func post(_ type: NSEvent.EventType, _ count: Int, _ n: Int) {
            guard let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [],
                                                 timestamp: ProcessInfo.processInfo.systemUptime,
                                                 windowNumber: window.windowNumber, context: nil, eventNumber: n,
                                                 clickCount: count, pressure: type == .leftMouseUp ? 0 : 1) else { return }
            NSApp.postEvent(event, atStart: false)
        }
        post(.leftMouseDown, 1, 0)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { post(.leftMouseUp, 1, 1) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { post(.leftMouseDown, 2, 2) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { post(.leftMouseUp, 2, 3) }
    }

    private static func watch() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated { take(event) } ? nil : event
        }
    }

    /// The second click's mouse-down: the tab it followed is renamed, and the
    /// click goes no further (it would start the address edit, or select a
    /// word of the field the first click opened).
    static func take(_ event: NSEvent) -> Bool {
        guard let was = armed else { return false }
        armed = nil
        guard event.clickCount == 2, event.windowNumber == was.window,
              event.timestamp - was.time <= NSEvent.doubleClickInterval,
              let browser = was.browser,
              let tab = browser.tabs.first(where: { $0.id == was.tab }) else { return false }
        TabRenaming.shared.begin(tab, in: browser)
        return true
    }
}

// MARK: - the menu

/// Rename Tab… on any tab's right-click menu (TabMenu). A canvas has its own
/// Rename Canvas… above it.
struct RenameTabItem: View {
    let browser: Browser
    @ObservedObject var tab: Tab

    var body: some View {
        if CanvasTabs.showing(tab) == nil {
            Button("Rename Tab…") { TabRenaming.shared.ask(tab, in: browser) }
                .disabled(!TabRenaming.renamable(tab))
        }
    }
}

// MARK: - the field

/// The title, as a field: the name selected, ready to be typed over.
struct TabNameField: View {
    let tab: Tab
    var size: CGFloat = 12.5
    var weight: NSFont.Weight = .regular

    var body: some View {
        TabNameEditor(tab: tab, size: size, weight: weight)
            .fixedSize(horizontal: false, vertical: true) // the field's own line height, so its text sits where the title's did
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 5)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Palette.ink.opacity(0.06))
                    .overlay {
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(Palette.ink.opacity(0.22), lineWidth: 1)
                    }
                    .padding(.vertical, -3)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .padding(.leading, -5)
    }
}

private struct TabNameEditor: NSViewRepresentable {
    let tab: Tab
    let size: CGFloat
    let weight: NSFont.Weight

    func makeCoordinator() -> Coordinator { Coordinator(tab: tab) }

    func makeNSView(context: Context) -> NSTextField {
        let field = NSTextField()
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: size, weight: weight)
        field.textColor = Palette.NS.ink
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.lineBreakMode = .byClipping
        field.stringValue = TabRenaming.shared.isRenaming(tab.id) ? TabRenaming.shared.draft : tab.label
        // Emptied, the field says what the tab goes back to.
        field.placeholderString = tab.title.isEmpty ? nil : tab.title
        field.setAccessibilityLabel("Tab name")
        return field
    }

    func updateNSView(_ field: NSTextField, context: Context) {
        let coordinator = context.coordinator
        guard !coordinator.claimed else { return }
        coordinator.claimed = true
        DispatchQueue.main.async {
            field.window?.makeFirstResponder(field)
            guard let editor = field.currentEditor() as? NSTextView else { return }
            editor.selectedTextAttributes = [
                .backgroundColor: NSColor(Palette.ink.opacity(0.14)),
                .foregroundColor: Palette.NS.ink,
            ]
            editor.selectAll(nil)
        }
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        let tab: Tab
        var claimed = false

        init(tab: Tab) { self.tab = tab }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.insertNewline(_:)):
                TabRenaming.shared.commit(textView.string, for: tab, handBack: true)
                return true
            case #selector(NSResponder.cancelOperation(_:)):
                TabRenaming.shared.cancel()
                return true
            default:
                return false
            }
        }

        func controlTextDidChange(_ note: Notification) {
            guard let field = note.object as? NSTextField, TabRenaming.shared.isRenaming(tab.id) else { return }
            TabRenaming.shared.draft = field.stringValue
        }

        /// A click anywhere else keeps what was typed (Finder's and Arc's
        /// rename); after Return or Escape there is nothing left to keep.
        func controlTextDidEndEditing(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            let text = field.stringValue
            let tab = tab
            // Not the person: the app took the keyboard (a sleeping page
            // woken by the first click makes itself first responder, or the
            // row was drawn again). The field takes it back, a few times at
            // most; a new field claims it on its own (updateNSView).
            if !TabNameEditor.byHand(NSApp.currentEvent), TabRenaming.shared.isRenaming(tab.id), TabRenaming.shared.reclaims < 4 {
                TabRenaming.shared.reclaims += 1
                DispatchQueue.main.async {
                    guard TabRenaming.shared.isRenaming(tab.id), let window = field.window else { return }
                    window.makeFirstResponder(field)
                    guard let editor = field.currentEditor() as? NSTextView else { return }
                    // Nothing typed yet: all of it selected still, ready to be typed over.
                    if field.stringValue == TabRenaming.shared.started { editor.selectAll(nil) } else { editor.moveToEndOfDocument(nil) }
                }
                return
            }
            DispatchQueue.main.async { TabRenaming.shared.commit(text, for: tab, handBack: false) }
        }
    }

    /// A press or a click: the person moved on, so what was typed is kept.
    static func byHand(_ event: NSEvent?) -> Bool {
        guard let event else { return false }
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown, .keyDown: return true
        default: return false
        }
    }
}

// MARK: - a pin's sheet

/// Rename Tab… on a pin, which has no title on screen to edit in place.
@MainActor
enum TabRenameSheet {
    static func ask(_ tab: Tab, in browser: Browser) {
        let alert = NSAlert()
        alert.messageText = "Rename Tab"
        alert.informativeText = tab.title.isEmpty ? "" : "Leave it empty to use the page's title."
        let field = NSTextField(string: tab.label)
        field.placeholderString = tab.title.isEmpty ? nil : tab.title
        field.frame = NSRect(x: 0, y: 0, width: 260, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        CanvasSheets.present(alert, in: browser, decide: { response in
            guard response == .alertFirstButtonReturn else { return }
            TabRenaming.shared.apply(field.stringValue, to: tab)
        }, hold: { _ in })
    }
}
