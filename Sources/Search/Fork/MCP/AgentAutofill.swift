import Foundation

/// Fill a shared Bitwarden or 1Password card, identity, or custom field
/// without returning its value — or make, save and fill a new password
/// (`kind=new-password`) without ever returning it.
enum AgentAutofill {
    struct Failure: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @MainActor
    static func run(_ args: [String: Any], in browser: Browser, source: Source) async throws -> [String: Any] {
        // Fork (ardia profiles): the vault items of the agent tab's own profile.
        if Profiles.bound == nil, let tab = AgentTabs.target(in: browser) {
            return try await Profiles.$bound.withValue(Profiles.key(Profiles.of(tab))) { try await run(args, in: browser, source: source) }
        }
        guard let tab = AgentTabs.target(in: browser) else { throw Failure(message: AgentTabs.missing()) }
        AgentTabs.prepare(tab)
        guard !tab.shy else { throw Failure(message: "autofill is unavailable in private tabs") }
        let rawKind = (args["kind"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? ""
        let isNewPassword = ["new-password", "new_password", "newpassword"].contains(rawKind)
        let target = try await place(args, tab: tab, kind: isNewPassword ? "new-password" : rawKind)
        // Fork (new-password): saved where NewPassword.destination says — a
        // vault that is set up but locked refuses rather than the keychain.
        if isNewPassword {
            return try await newPassword(args, tab: tab, target: target, in: browser)
        }
        var bitwardenOpen = false
        if case .unlocked = Bitwarden.shared.state { bitwardenOpen = true }
        guard bitwardenOpen || OnePassword.shared.isUnlocked else {
            if OnePassword.shared.isLocked, Bitwarden.shared.state == .unauthenticated || Bitwarden.shared.state == .missing {
                throw Failure(message: "1password is locked — unlock it in Settings › Passwords")
            }
            throw Failure(message: "bitwarden is locked — unlock it in Settings › Passwords")
        }

        guard let rawKind = args["kind"] as? String else {
            throw Failure(message: "kind is required (card, identity, field, or new-password)")
        }
        let kind = rawKind.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard ["card", "identity", "field"].contains(kind) else {
            throw Failure(message: "kind must be card, identity, field, or new-password")
        }
        let shouldSubmit = (args["submit"] as? Bool) ?? false
        let first = (args["first"] as? Bool) ?? false
        let requestedName = (args["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let name = requestedName.flatMap { $0.isEmpty ? nil : $0 }

        switch kind {
        case "card":
            let all = Autofill.cards
            let permitted = all.filter { Autofill.isAllowed($0.id) }
            guard !permitted.isEmpty else {
                if !all.isEmpty {
                    throw Failure(message: "card exists but is not shared with agents — enable it in Settings › Passwords › Agent access")
                }
                throw Failure(message: "no saved card")
            }
            let matches: [AutofillCard]
            if let name {
                matches = permitted.filter { card in
                    [card.name, card.label, card.last4, card.cardholderName].contains {
                        $0.caseInsensitiveCompare(name) == .orderedSame
                    }
                }
                guard !matches.isEmpty else {
                    throw Failure(message: "no shared card named \(name); saved: \(permitted.map(\.name).joined(separator: ", "))")
                }
            } else {
                matches = permitted
            }
            guard first || matches.count == 1 else {
                return ["candidates": matches.map(\.name), "kind": kind]
            }
            guard let card = matches.first else { throw Failure(message: "no saved card") }
            guard await tab.hasFields(.card, at: target) else { throw Failure(message: "no card fields on the page\(gone(tab, target))") }
            let filled = await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
                tab.fillValues(card.values(), at: target) { count in continuation.resume(returning: count) }
            }
            // The boxes were there but already held values: nothing was
            // overwritten, and that is a result, not a failure.
            let submitted = shouldSubmit ? await submit(tab, at: target) : false
            var result: [String: Any] = ["filled": filled, "kind": kind, "name": card.name, "submitted": submitted, "origin": target.origin,
                                         "source": Autofill.source(of: card.id) == .onePassword ? "onepassword" : "bitwarden"]
            if filled == 0 { result["note"] = "the card fields already hold values; nothing overwritten" }
            return result

        case "identity":
            let all = Autofill.identities
            let permitted = all.filter { Autofill.isAllowed($0.id) }
            guard !permitted.isEmpty else {
                if !all.isEmpty {
                    throw Failure(message: "identity exists but is not shared with agents — enable it in Settings › Passwords › Agent access")
                }
                throw Failure(message: "no saved identity")
            }
            let matches: [AutofillIdentity]
            if let name {
                matches = permitted.filter { identity in
                    [identity.name, identity.fullName, identity.email].contains {
                        $0.caseInsensitiveCompare(name) == .orderedSame
                    }
                }
                guard !matches.isEmpty else {
                    throw Failure(message: "no shared identity named \(name); saved: \(permitted.map(\.name).joined(separator: ", "))")
                }
            } else {
                matches = permitted
            }
            guard first || matches.count == 1 else {
                return ["candidates": matches.map(\.name), "kind": kind]
            }
            guard let identity = matches.first else { throw Failure(message: "no saved identity") }
            guard await tab.hasFields(.identity, at: target) else { throw Failure(message: "no identity fields on the page\(gone(tab, target))") }
            let filled = await withCheckedContinuation { (continuation: CheckedContinuation<Int, Never>) in
                tab.fillValues(identity.values(), at: target) { count in continuation.resume(returning: count) }
            }
            let submitted = shouldSubmit ? await submit(tab, at: target) : false
            var result: [String: Any] = ["filled": filled, "kind": kind, "name": identity.name, "submitted": submitted, "origin": target.origin,
                                         "source": Autofill.source(of: identity.id) == .onePassword ? "onepassword" : "bitwarden"]
            if filled == 0 { result["note"] = "the identity fields already hold values; nothing overwritten" }
            return result

        case "field":
            guard let name else { throw Failure(message: "name is required for field") }
            // Fork (form-target, form-origin): a field belongs to a login, as
            // a password does — only a login saved for this document's exact
            // address (scheme, host and port), filled only into that frame.
            let all = Autofill.fields(for: target.host, matching: name)
            let owned = all.filter { Credentials.owns(autofillID: $0.itemID, origin: target.origin) }
            guard let field = owned.first(where: { Autofill.isAllowed($0.itemID) }) else {
                if !owned.isEmpty {
                    throw Failure(message: "field exists but is not shared with agents — enable it in Settings › Passwords › Agent access")
                }
                if !all.isEmpty {
                    throw Failure(message: "the field \(name) is saved with a login for another address than \(target.origin) — agents fill it only on the exact address (scheme, host and port) the login was saved for. Add this address to the item to use it here")
                }
                throw Failure(message: "no saved field named \(name)")
            }
            let filled = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                tab.fillField(label: name, value: field.value, secret: field.hidden, at: target) { ok in continuation.resume(returning: ok) }
            }
            if !filled {
                let focused = await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
                    tab.fillFocused(field.value, secret: field.hidden, at: target) { ok in continuation.resume(returning: ok) }
                }
                guard focused else { throw Failure(message: "no field named \(name) on the page") }
            }
            return ["filled": 1, "kind": kind, "name": field.name, "item": field.itemName, "origin": target.origin]

        default:
            throw Failure(message: "kind must be card, identity, or field")
        }
    }

    /// A strong password for the page's sign-up or change form: made, saved,
    /// read back from the store, and only then filled into the new and
    /// confirm boxes and an empty current box (Fork: new-password-must-save:
    /// a save or read-back that fails fills nothing). The answer says whose
    /// it is and where it is kept — store and item — never the password. An
    /// existing login's password changes only when it is shared with agents.
    @MainActor
    private static func newPassword(_ args: [String: Any], tab: Tab, target: Tab.FormTarget, in browser: Browser) async throws -> [String: Any] {
        let host = target.host
        let shouldSubmit = (args["submit"] as? Bool) ?? false
        let named = (args["account"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        // Filling a password nobody kept is what lost accounts: there is no
        // fill-only way any more.
        guard (args["save"] as? Bool) ?? true else {
            throw Failure(message: "save: false is not supported — Copper saves a new password and reads it back before it fills anything. \(NewPassword.nothing)")
        }
        let store: Credentials.Backend
        do { store = try NewPassword.destination.get() } catch { throw Failure(message: error.localizedDescription) }
        guard let page = await tab.newPasswordPage(at: target) else {
            throw Failure(message: "no new-password form on the page (sign-up or change-password)\(gone(tab, target))")
        }
        let account = NewPassword.account(host: host, named: named.flatMap { $0.isEmpty ? nil : $0 } ?? page.user,
                                          target: store, pickedHere: browser.pickedCredential(in: tab), change: page.hasCurrent)
        guard !account.user.isEmpty else {
            throw Failure(message: "the page names no account for this password — pass account (the username it is for). \(NewPassword.nothing)")
        }
        if let existing = account.existing, !AgentAccess.isAllowed(existing) {
            throw Failure(message: "the saved login \(existing.user.isEmpty ? host : existing.user) is not shared with agents — enable it in Settings › Passwords › Agent access")
        }
        // Fork (form-origin): an agent changes (and reads the current
        // password of) only a login saved for this exact address — never the
        // same host's login on another port or over https when this is http.
        if let existing = account.existing, !Credentials.owns(existing, origin: target.origin) {
            let saved = existing.sites.prefix(3).joined(separator: ", ")
            throw Failure(message: "the saved login \(existing.user.isEmpty ? host : existing.user) is for \(saved), not \(target.origin) — agents change a password only on the exact address (scheme, host and port) it was saved for. Nothing was made or filled")
        }
        let (made, filled) = try await browser.makeNewPassword(in: tab, at: target, page: page, named: account.user, agent: true)
        let submitted = shouldSubmit ? await submit(tab, at: target) : false
        let kept = made.kept
        return [
            "kind": "new-password", "filled": filled, "saved": true, "readBack": true,
            "store": kept.store.rawValue, "target": kept.store.rawValue, "item": kept.name, "itemId": kept.itemID,
            "uris": kept.uris, "user": made.user, "created": kept.created, "updated": !kept.created,
            "history": kept.replaced, "keychainUpdated": kept.keychain, "current": made.current != nil,
            "length": made.password.count, "submitted": submitted, "note": made.sentence,
        ]
    }

    @MainActor
    private static func submit(_ tab: Tab, at target: Tab.FormTarget) async -> Bool {
        await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            tab.submitSignIn(at: target) { ok in continuation.resume(returning: ok) }
        }
    }

    /// Fork (agent-frames): where an autofill goes — the named `frame`, else
    /// the page when it holds the fields, else the single live embedded frame
    /// that holds them (supporting Stripe/Adyen card iframes without letting a
    /// focus-stealing cross-origin iframe hijack fills). Multiple matching
    /// frames refuse and ask for `frame:`. The caret never picks a frame.
    @MainActor
    static func place(_ args: [String: Any], tab: Tab, kind: String) async throws -> Tab.FormTarget {
        if let named = (args["frame"] as? String)?.trimmingCharacters(in: .whitespaces), !named.isEmpty {
            let entry: Tools.Frames.Entry
            do { entry = try Tools.Frames.frame(named: named, in: tab.web) } catch { throw Failure(message: error.localizedDescription) }
            guard let target = SignIn.spot(entry.info) else { throw Failure(message: "frame \(named) has no address autofill can target") }
            guard await Tools.Frames.isVisible(entry.info, in: tab.web) else {
                throw Failure(message: "frame \(named) is not visible on the page; refusing to autofill into a hidden or covered frame")
            }
            return target
        }
        guard let page = tab.pageTarget else { throw Failure(message: "current tab has no host") }
        let group: FieldKind.Group? = kind == "card" ? .card : kind == "identity" ? .identity : nil
        if let group {
            // For card/identity: prefer the top page when it holds visible fields
            // (and for card specifically, when it holds cardNumber or no single
            // visible iframe holds cardNumber — so a top-page cc-name doesn't shadow
            // a Stripe/Adyen hosted cc-number iframe!).
            let pagePresent = await tab.fieldsPresent(at: page)
            let pageHas = pagePresent.contains(where: { $0.group == group })
            if pageHas && (group != .card || pagePresent.contains(.cardNumber)) { return page }
            var found: [(number: Int, target: Tab.FormTarget, hasCardNum: Bool)] = []
            for entry in await Tools.Frames.live(tab.web) {
                guard let target = SignIn.spot(entry.info) else { continue }
                let fp = await tab.fieldsPresent(at: target)
                guard fp.contains(where: { $0.group == group }) else { continue }
                // Verify the embedding <iframe> element itself is visible through
                // its ancestor chain (rejects 0x0, opacity:0, offscreen cross-origin iframes).
                guard await Tools.Frames.isVisible(entry.info, in: tab.web) else { continue }
                found.append((entry.number, target, fp.contains(.cardNumber)))
            }
            if group == .card {
                let cardNumFrames = found.filter(\.hasCardNum)
                if cardNumFrames.count == 1 { return cardNumFrames[0].target }
                if cardNumFrames.count > 1 {
                    let list = cardNumFrames.map { "f\($0.number) (\($0.target.origin))" }.joined(separator: ", ")
                    throw Failure(message: "several embedded frames hold \(kind) fields: \(list) — pass frame to say which")
                }
            }
            if pageHas { return page }
            if found.count > 1 {
                let list = found.map { "f\($0.number) (\($0.target.origin))" }.joined(separator: ", ")
                throw Failure(message: "several embedded frames hold \(kind) fields: \(list) — pass frame to say which")
            }
            return found.first?.target ?? page
        }
        if kind == "new-password" {
            if await tab.newPasswordPage(at: page) != nil { return page }
            var found: [(number: Int, target: Tab.FormTarget)] = []
            for entry in await Tools.Frames.live(tab.web) {
                guard let target = SignIn.spot(entry.info), await tab.newPasswordPage(at: target) != nil else { continue }
                guard await Tools.Frames.isVisible(entry.info, in: tab.web) else { continue }
                found.append((entry.number, target))
            }
            if found.count > 1 {
                let list = found.map { "f\($0.number) (\($0.target.origin))" }.joined(separator: ", ")
                throw Failure(message: "several embedded frames hold a new-password form: \(list) — pass frame to say which")
            }
            return found.first?.target ?? page
        }
        return page
    }

    /// For a refusal: the form's document changed under the call.
    @MainActor
    private static func gone(_ tab: Tab, _ target: Tab.FormTarget) -> String {
        if target.frame == nil {
            guard tab.pageTarget?.origin != target.origin else { return "" }
            return " (the form's document at \(target.origin) changed during the call — nothing was filled; take a fresh browser_snapshot and call again)"
        }
        return " (if the embedded frame at \(target.origin) navigated during the call, nothing was filled; take a fresh browser_snapshot and call again)"
    }
}
