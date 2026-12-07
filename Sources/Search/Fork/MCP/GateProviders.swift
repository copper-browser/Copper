import Foundation

// The human checks Copper knows by their frame: a vendor's widget is a
// cross-origin iframe served from the vendor's own host, and its address
// says which part of the check it is — the box to tick, the challenge that
// opens from it, or an invisible badge that asks the person nothing.
//
// browser_gate reads this table to find a check and hand it to the person
// (Gate.swift). Nothing here, or anywhere in Copper, answers one: a human
// check is the user's (Tools.snapshotHints, Ultrafast.humanCheck).
//
// A row is a host (or a parent domain), the paths its check frames live
// under, and the words in a frame's address that tell its parts apart.
// Hosts go stale as vendors move; a check this table misses still shows
// through the tile signature (GateDetect.swift) or its page's words
// (Read.humanCheck).

extension Tools {
enum GateProviders {
    /// What the person is asked to do, as far as the outside of the frame tells.
    /// How many across the vendor asks its board to be. Both vendors paint it
    /// into one canvas, so its shape is the only thing to go on and near-square
    /// boards cannot tell 3 from 4: the table does. Kept beside the provider
    /// table for the same reason, and checked against captured boards.
    static func columns(for provider: String) -> Int { provider == "recaptcha" ? 4 : 3 }

    enum Shape: String, Equatable {
        /// A box to tick ("I'm not a robot"), which may open a challenge.
        case checkbox
        /// The challenge itself: tiles to pick, characters to read, a puzzle.
        case challenge
        /// A square grid of tiles under one line of instruction, by its look alone (GateDetect).
        case tiles
        /// The whole page is the check ("Just a moment…", "Verify you are human").
        case page

        /// Most pressing first: an open challenge before a box before a page.
        var rank: Int {
            switch self {
            case .challenge: return 0
            case .tiles: return 1
            case .checkbox: return 2
            case .page: return 3
            }
        }
    }

    struct Row: Equatable {
        /// Short and stable, for the transcript: `recaptcha`, `hcaptcha` …
        let id: String
        /// For the person, in the handoff bar.
        let name: String
        /// The host, or a parent domain of it.
        let hosts: [String]
        /// Path prefixes a check frame is under; empty: any path on those hosts.
        let paths: [String]
        /// Address words of a frame that asks nothing (an invisible badge).
        let quiet: [String]
        /// Address words of the challenge part, as opposed to the box.
        let open: [String]
        /// What a frame of this row is when no word above says otherwise.
        let shape: Shape
    }

    struct Match: Equatable {
        let row: Row
        let shape: Shape
    }

    static let table: [Row] = [
        Row(id: "recaptcha", name: "Google reCAPTCHA", hosts: ["google.com", "recaptcha.net"],
            paths: ["/recaptcha/"], quiet: ["size=invisible"], open: ["/bframe"], shape: .checkbox),
        Row(id: "hcaptcha", name: "hCaptcha", hosts: ["hcaptcha.com"],
            paths: [], quiet: ["frame=checkbox-invisible"], open: ["frame=challenge"], shape: .checkbox),
        Row(id: "turnstile", name: "Cloudflare Turnstile", hosts: ["challenges.cloudflare.com"],
            paths: ["/cdn-cgi/challenge-platform/", "/turnstile/"], quiet: [], open: [], shape: .checkbox),
        Row(id: "arkose", name: "Arkose Labs", hosts: ["arkoselabs.com", "arkoselabs.cn", "funcaptcha.com"],
            paths: [], quiet: [], open: [], shape: .challenge),
        Row(id: "datadome", name: "DataDome", hosts: ["captcha-delivery.com"],
            paths: [], quiet: [], open: [], shape: .challenge),
        Row(id: "mtcaptcha", name: "MTCaptcha", hosts: ["mtcaptcha.com"],
            paths: [], quiet: [], open: [], shape: .challenge),
        Row(id: "smartcaptcha", name: "Yandex SmartCaptcha", hosts: ["smartcaptcha.yandexcloud.net"],
            paths: [], quiet: [], open: [], shape: .checkbox),
    ]

    /// The row a frame's address belongs to and the part of the check it is;
    /// nil for any other frame, and for a vendor frame that asks nothing.
    static func match(_ url: URL?) -> Match? {
        guard let url, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host?.lowercased() else { return nil }
        let path = url.path.lowercased()
        // The query and the fragment both carry the part's name (hCaptcha puts it after the #).
        let address = url.absoluteString.lowercased()
        for row in table where row.hosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            guard row.paths.isEmpty || row.paths.contains(where: { path.hasPrefix($0) }) else { continue }
            if row.quiet.contains(where: { address.contains($0) }) { return nil }
            let shape: Shape = row.open.contains(where: { address.contains($0) }) ? .challenge : row.shape
            return Match(row: row, shape: shape)
        }
        return nil
    }

    static func match(_ address: String) -> Match? { match(URL(string: address)) }
}
}
