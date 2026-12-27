import SwiftUI

// Several clouds, to look at (Clouds.swift): the card in Settings › Cloud that
// adds another cloud and says where each space lives, the one that asks what
// becomes of a disconnected cloud's spaces, and the space menu's Cloud ›.

/// The clouds beside the main one, a way to add one, and each space's home.
struct CloudsCard: View {
    let browser: Browser
    @ObservedObject private var clouds = Clouds.shared
    @ObservedObject private var spaces = Spaces.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            VStack(alignment: .leading, spacing: 8) {
                Caption("Other clouds")
                Card {
                    ForEach(clouds.others, id: \.cloud.slot) { sync in
                        CloudOtherLine(sync: sync, cloud: sync.cloud)
                        Rule()
                    }
                    Line("Add another cloud", "Work on one, home on another: each space syncs with the cloud you pick. Everything else stays with \(Cloud.shared.link?.host ?? "this one").") {
                        Pill(clouds.adding == nil ? "Add…" : "Cancel") {
                            if let draft = clouds.adding { clouds.discard(draft) } else { clouds.add() }
                        }
                    }
                }
                if let draft = clouds.adding { CloudAdding(cloud: draft.cloud, browser: browser) }
                if let problem = clouds.problem { CloudProblem(problem) }
            }
            if !clouds.others.isEmpty || !clouds.homes.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Caption("Where each space lives")
                    Card {
                        ForEach(Array(spaces.all.enumerated()), id: \.element.id) { index, space in
                            if index > 0 { Rule() }
                            Line(space.title, clouds.movable(space.id) ? nil : "The only space there, so it stays") {
                                Menu(clouds.home(of: space.id)) { CloudHomeChoices(space: space) }
                                    .frame(width: 190)
                                    .disabled(!clouds.movable(space.id))
                                    .accessibilityLabel("Where \(space.title) lives")
                            }
                        }
                    }
                }
                .settingsAnchor("cloud.homes", card: true)
            }
        }
    }
}

/// One of the others: how it is doing, and Disconnect.
private struct CloudOtherLine: View {
    @ObservedObject var sync: CloudSync
    @ObservedObject var cloud: Cloud
    @State private var confirm = false

    private var detail: String {
        guard cloud.isSignedIn else { return "Signed out" }
        return [cloud.account?.email, sync.on ? sync.state.text : "Sync is off"].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        Line(cloud.link?.host ?? "Cloud", detail) {
            HStack(spacing: 8) {
                if cloud.isSignedIn, !sync.on { Pill("Turn on sync") { Task { await sync.turnOn([.spaces]) } } }
                if !cloud.isSignedIn { Pill("Sign in", filled: true) { Clouds.shared.add(sync) } }
                Pill("Disconnect", tint: Palette.danger) { confirm = true }
            }
        }
        .confirmationDialog("Disconnect from \(cloud.link?.host ?? "this cloud")?", isPresented: $confirm) {
            Button("Disconnect", role: .destructive) { Clouds.shared.remove(sync) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Its spaces stay on this Mac. You choose next whether each one moves to another cloud, goes to a folder, or is deleted.")
        }
    }
}

/// Connect, then sign in, as for the main cloud; then it is one of the clouds.
private struct CloudAdding: View {
    @ObservedObject var cloud: Cloud
    let browser: Browser

    var body: some View {
        if !cloud.isLinked { CloudConnectCard(browser: browser, cloud: cloud) } else { CloudAccountForm(browser: browser, cloud: cloud) }
    }
}

private struct CloudHomeChoices: View {
    let space: Space
    @ObservedObject private var clouds = Clouds.shared

    var body: some View {
        ForEach(clouds.homesOnOffer, id: \.id) { home in choice(home.name, home.id) }
        Divider()
        choice("This Mac only", Clouds.thisMac)
    }

    private func choice(_ title: String, _ home: UUID) -> some View {
        Button { clouds.move(space.id, to: home) } label: {
            Label(title, systemImage: clouds.lives(space.id, at: home) ? "checkmark" : "")
        }
    }
}

/// Cloud › in a space's menu, once there is more than one to pick from.
struct CloudHomeMenu: View {
    let space: Space
    @ObservedObject private var clouds = Clouds.shared

    var body: some View {
        if !clouds.others.isEmpty || !clouds.homes.isEmpty {
            Menu("Cloud") { CloudHomeChoices(space: space) }.disabled(!clouds.movable(space.id))
        }
    }
}

/// A cloud is gone and its spaces are still here: what becomes of each.
struct CloudGoneCard: View {
    let gone: Clouds.Gone
    let browser: Browser
    @ObservedObject private var clouds = Clouds.shared
    @State private var fates: [UUID: Clouds.Fate] = [:]
    @State private var confirm = false

    private func fate(_ id: UUID) -> Clouds.Fate { fates[id] ?? .keep }
    private var deleting: Int { gone.spaces.filter { fate($0.id) == .delete }.count }

    private func title(_ fate: Clouds.Fate) -> String {
        switch fate {
        case .move(let home): return "Move to \(clouds.homesOnOffer.first { $0.id == home }?.name ?? "another cloud")"
        case .archive: return "Archive to a folder"
        case .delete: return "Delete from this Mac"
        case .keep: return "Keep on this Mac only"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Caption("Signed out of \(gone.name)")
            Card {
                Text("These spaces lived there. They are still on this Mac and sync nowhere until you choose. The cloud keeps its own copy.")
                    .font(.system(size: 12))
                    .foregroundStyle(Palette.muted)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14).padding(.vertical, 10)
                ForEach(gone.spaces) { space in
                    let count = Spaces.shared.count(of: space.id, in: browser)
                    Rule()
                    Line(space.title, count == 1 ? "1 tab" : "\(count) tabs") {
                        Menu(title(fate(space.id))) {
                            ForEach(clouds.homesOnOffer.map { Clouds.Fate.move($0.id) } + [.archive, .delete, .keep], id: \.self) { choice in
                                Button { fates[space.id] = choice } label: { Label(title(choice), systemImage: fate(space.id) == choice ? "checkmark" : "") }
                            }
                        }
                        .frame(width: 190)
                        .accessibilityLabel("What happens to \(space.title)")
                    }
                }
                Rule()
                HStack(spacing: 8) {
                    Text("Archived tabs go to a folder in the Archive space, which stays on this Mac.")
                        .font(.system(size: 11.5))
                        .foregroundStyle(Palette.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Pill("Done", filled: true) { if deleting > 0 { confirm = true } else { settle() } }
                }
                .padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
        .confirmationDialog(deleting == 1 ? "Delete a space from this Mac?" : "Delete \(deleting) spaces from this Mac?", isPresented: $confirm) {
            Button("Delete", role: .destructive, action: settle)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Their tabs close here. What was already on \(gone.name) stays there.")
        }
    }

    private func settle() {
        for space in gone.spaces { clouds.settle(space.id, fate(space.id), in: browser) }
    }
}
