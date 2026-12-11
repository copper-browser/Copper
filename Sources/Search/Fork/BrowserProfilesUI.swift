import AppKit
import SwiftUI

// Fork (browser-profiles): Settings › Profiles, Copper › Profile ›, the ⌘K
// rows and the quiet tag that says which profile a window is in when it is
// not Main. The profiles themselves are Fork/BrowserProfiles.swift.

/// What the page is doing: naming a new profile, renaming one, and the last
/// thing that went wrong. Shared so ⌘K's "New Profile…" can open the field.
@MainActor
final class ProfileDraft: ObservableObject {
    static let shared = ProfileDraft()

    @Published var naming = false
    @Published var name = ""
    /// The profile being renamed: `.some(nil)` is Main.
    @Published var renaming: UUID?? = .none
    @Published var rename = ""
    @Published var problem: String?

    func startNew() {
        renaming = .none
        name = ""
        problem = nil
        naming = true
    }

    func startRename(_ entry: ProfileBook.Entry) {
        naming = false
        problem = nil
        rename = entry.name
        renaming = .some(entry.id)
    }

    func cancel() {
        naming = false
        renaming = .none
        problem = nil
    }

    /// Makes the profile and asks to switch to it.
    func create(in browser: Browser) {
        switch ProfileBook.shared.create(name) {
        case .failure(let trouble): problem = trouble.message
        case .success(let profile):
            cancel()
            ProfileBook.shared.askSwitch(profile.id, in: browser)
        }
    }

    func commitRename() {
        guard case .some(let id) = renaming else { return }
        if let trouble = ProfileBook.shared.rename(id, to: rename) { problem = trouble.message; return }
        cancel()
    }
}

// MARK: - Settings › Profiles

struct ProfilesSettingsPage: View {
    let browser: Browser
    @ObservedObject private var book = ProfileBook.shared
    @ObservedObject private var draft = ProfileDraft.shared
    @FocusState private var focus: Field?

    private enum Field: Hashable { case new, rename }

    var body: some View {
        // A stack of its own, so a section's spacing is the same in Settings
        // and in the bench's picture of the page.
        VStack(alignment: .leading, spacing: 26) {
            VStack(alignment: .leading, spacing: 8) {
            SettingsSection("Profiles", note: "A profile is Copper as if freshly installed for every site: its own cookies, sign-ins, saved passwords and history. Switching restarts Copper in that profile.") {
                ForEach(Array(book.entries.enumerated()), id: \.element.key) { i, entry in
                    if i > 0 { Rule() }
                    row(entry)
                        .settingsAnchor("profiles.\(entry.key)")
                }
                Rule()
                newRow
                    .settingsAnchor("profiles.new")
            }
            .settingsAnchor("profiles.list")

            if let problem = draft.problem {
                Text(problem)
                    .font(.system(size: 11.5))
                    .foregroundStyle(Palette.danger)
                    .padding(.horizontal, 16)
                    .accessibilityAddTraits(.updatesFrequently)
            }
            }

            SettingsSection("In every profile") {
                Line("Its own", "Cookies and site data, caches, saved passwords, passkeys and two-step codes, history, the downloads list, extensions' data, and Bitwarden's and 1Password's sign-ins.") { EmptyView() }
                Rule()
                Line("The same everywhere", "Spaces, tabs, pins, folders, bookmarks, every setting, themes, the extensions installed, agents, and your Copper Cloud account. History syncs with Copper Cloud and iCloud in Main only.") { EmptyView() }
            }
            .settingsAnchor("profiles.kept")
        }
        .onDisappear { draft.cancel() }
    }

    private func detail(_ entry: ProfileBook.Entry) -> String {
        var parts: [String] = []
        if let made = entry.created {
            parts.append("Made \(made.formatted(date: .abbreviated, time: .omitted))")
        } else {
            parts.append("The profile Copper started with")
        }
        if entry.active { parts.append("in use now") }
        return parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func row(_ entry: ProfileBook.Entry) -> some View {
        if case .some(let id) = draft.renaming, id == entry.id {
            Line("Rename “\(entry.name)”", nil) {
                HStack(spacing: 6) {
                    nameField("Profile name", text: $draft.rename, field: .rename) { draft.commitRename() }
                    Pill("Save", filled: true) { draft.commitRename() }
                    Pill("Cancel") { draft.cancel() }
                }
            }
            .onAppear { focus = .rename }
        } else {
            Line(entry.name, detail(entry)) {
                HStack(spacing: 6) {
                    if entry.active {
                        Label("In use", systemImage: "checkmark")
                            .labelStyle(.titleAndIcon)
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(Palette.muted)
                            .padding(.trailing, 4)
                            .accessibilityLabel("\(entry.name) is in use")
                    }
                    Pill("Rename") { draft.startRename(entry) }
                        .accessibilityLabel("Rename \(entry.name)")
                    if !entry.active {
                        if let id = entry.id {
                            Pill("Delete…", tint: Palette.danger) { book.askDelete(id, in: browser) }
                                .accessibilityLabel("Delete \(entry.name)")
                        }
                        Pill(book.switching == .some(entry.id) ? "Restarting…" : "Switch", filled: true) { book.askSwitch(entry.id, in: browser) }
                            .disabled(book.switching != nil)
                            .accessibilityLabel("Switch to \(entry.name)")
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var newRow: some View {
        if draft.naming {
            Line("New profile", "Signed out of every site, with the same tabs and settings") {
                HStack(spacing: 6) {
                    nameField("Name", text: $draft.name, field: .new) { draft.create(in: browser) }
                    Pill("Create and Switch", filled: true) { draft.create(in: browser) }
                        .disabled(draft.name.trimmingCharacters(in: .whitespaces).isEmpty)
                    Pill("Cancel") { draft.cancel() }
                }
            }
            .onAppear { focus = .new }
        } else {
            Line("New profile", "Signed out of every site, with the same tabs and settings") {
                Pill("New Profile…") { draft.startNew() }
            }
        }
    }

    private func nameField(_ prompt: String, text: Binding<String>, field: Field, submit: @escaping () -> Void) -> some View {
        TextField(prompt, text: text)
            .textFieldStyle(.plain)
            .font(.system(size: 12.5))
            .focused($focus, equals: field)
            .padding(.horizontal, 9)
            .frame(width: 170, height: 28)
            .settingsField()
            .onSubmit(submit)
            .onExitCommand { draft.cancel() }
    }
}

// MARK: - which profile a window is in

/// The sidebar's: a quiet line above the space strip, only when the window
/// is not in Main. A click opens Settings › Profiles.
struct ProfileTagSlot: View {
    let browser: Browser

    var body: some View {
        if let name = ProfileTag.name {
            SlideInk(browser: browser) { tint in
                ProfileTag(name: name, ink: tint.muted, wash: tint.chip) { browser.openSettings(.profiles) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, SideBar.inset)
            .padding(.top, 4)
            .padding(.bottom, 2)
        }
    }
}

/// The tab strip's, among the doors at its far end.
struct ProfileToolbarTag: View {
    let browser: Browser

    var body: some View {
        if let name = ProfileTag.name {
            ProfileTag(name: name, ink: Palette.muted, wash: Palette.wash) { browser.openSettings(.profiles) }
                .padding(.trailing, 4)
        }
    }
}

struct ProfileTag: View {
    let name: String
    let ink: Color
    let wash: Color
    let action: () -> Void
    @State private var hovering = false

    /// Shown only outside Main, and the name it had when this launch began
    /// (a rename shows from the next one, as the switch would).
    @MainActor static var name: String? {
        BrowserProfiles.isMain ? nil : ProfileBook.shared.activeName
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 11, weight: .medium))
                Text(name)
                    .font(.system(size: 11.5, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            .foregroundStyle(ink)
            .padding(.horizontal, 8)
            .frame(height: 22)
            .background(hovering ? wash.opacity(1.6) : wash, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(PillPress())
        .onHover { hovering = $0 }
        .help("Profile: \(name). Click to switch in Settings › Profiles.")
        .accessibilityLabel("Profile \(name)")
        .accessibilityHint("Opens Settings › Profiles")
    }
}

// MARK: - Copper › Profile ›

struct ProfileCommands: Commands {
    let browser: Browser

    var body: some Commands {
        CommandGroup(after: .appSettings) {
            ProfileMenu(browser: browser)
        }
    }
}

struct ProfileMenu: View {
    let browser: Browser
    @ObservedObject private var book = ProfileBook.shared

    var body: some View {
        Menu("Profile") {
            ForEach(book.entries, id: \.key) { entry in
                Button { book.askSwitch(entry.id, in: Windows.current) } label: {
                    if entry.active {
                        Label(entry.name, systemImage: "checkmark")
                    } else {
                        Text(entry.name)
                    }
                }
                .disabled(entry.active)
            }
            Divider()
            Button("New Profile…") { ProfilePalette.newProfile(in: Windows.current) }
            Button("Manage Profiles…") { Windows.current.openSettings(.profiles) }
        }
    }
}

// MARK: - ⌘K

enum ProfilePalette {
    @MainActor static func commands() -> [CommandBar.Command] {
        var list: [CommandBar.Command] = [
            .init(id: "profiles", name: "Profiles…", glyph: "person.crop.circle") { $0.openSettings(.profiles) },
            .init(id: "profile-new", name: "New Profile…", glyph: "person.crop.circle.badge.plus") { newProfile(in: $0) },
        ]
        for entry in ProfileBook.shared.entries where !entry.active {
            list.append(.init(id: "profile-switch-\(entry.key)", name: "Switch to Profile · \(entry.name)", glyph: "person.crop.circle") { browser in
                ProfileBook.shared.askSwitch(entry.id, in: browser)
            })
        }
        return list
    }

    /// Settings › Profiles with the new profile's name field open.
    @MainActor static func newProfile(in browser: Browser) {
        browser.openSettings(.profiles, at: "profiles.new")
        DispatchQueue.main.async { ProfileDraft.shared.startNew() }
    }
}
