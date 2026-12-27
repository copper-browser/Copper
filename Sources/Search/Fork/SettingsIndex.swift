import SwiftUI

// Every setting there is, as data: which page, which section, what it is
// called, what it says under its name, the other words people use for it,
// and the anchor on the row search lands on. Search reads only this.
//
// It can't drift silently: every row search can land on carries
// `.settingsAnchor(id)`, and `bench settings index check` opens every page
// and compares — an entry whose anchor (or fallback) isn't drawn, or an
// anchor drawn with no entry, fails the check.

struct SettingsEntry: Identifiable {
    let page: SettingsPanel.Page
    let section: String
    let title: String
    let subtitle: String
    let keywords: [String]
    /// The row's `.settingsAnchor` id.
    let anchor: String
    /// Drawn in its place when the row itself isn't (a Bitwarden row while
    /// the vault is locked, a Jev row while Jev is off, a card another build
    /// adds): the card or section that holds it.
    var fallback: String? = nil
    /// A switch the result can flip in place.
    var toggle: ((Browser) -> Binding<Bool>)? = nil
    /// The page itself rather than a row on it.
    var isPage = false

    var id: String { "\(page.rawValue)/\(anchor)/\(title)" }
}

extension SettingsPanel.Page {
    /// The rail's groups, in order.
    enum Group: String, CaseIterable {
        case browsing = "Browsing"
        case copper = "AI & agents"
        case data = "Data & privacy"
        case about = "Copper"
    }

    var group: Group {
        switch self {
        case .general, .tabs, .spaces, .extensions, .shortcuts: return .browsing // Fork (ardia-shortcuts)
        case .intelligence, .agents: return .copper
        case .profiles, .passwords, .privacy: return .data // Fork (browser-profiles): Profiles first
        case .cloud, .about: return .about // Fork (settings-merge): Copper Cloud beside About
        }
    }

    /// The rail's order inside each group. `allCases` keeps upstream's order
    /// (and the stored `settings.page` values); this is only how it is drawn.
    static let railOrder: [SettingsPanel.Page] = [
        .general, .tabs, .spaces, .extensions, .shortcuts,
        .intelligence, .agents,
        .profiles, .passwords, .privacy,
        .cloud, .about,
    ]

    /// What the page is for, in a line under its title.
    var blurb: String {
        switch self {
        case .general: return "The default browser, how Copper looks, downloads, and moving in."
        case .tabs: return "The sidebar, switching between tabs, and what happens to tabs you leave."
        case .spaces: return "Each space's name, look, icon and profile. Drag the chips to reorder."
        case .intelligence: return "The model the agent thinks with, Jev's quick clicks, and voice."
        case .agents: return "Let agents in your terminal, editor or other apps use this browser."
        case .cloud: return "iCloud sync with a recovery phrase, or a Copper Cloud you run: choose what follows you between Macs."
        case .extensions: return "Chrome extensions, and the addons your Copper Cloud assigns."
        case .passwords: return "Saved sign-ins, password managers, passkeys and what agents may use."
        case .privacy: return "Blocking ads and trackers, site permissions, and clearing what sites keep."
        case .about: return "The version you have, what's new and feedback."
        case .shortcuts: return "Every menu command and its keys. Click one to give it new ones."
        case .profiles: return "Copper as if freshly installed for every site, with the same tabs and settings. Switch between them here."
        }
    }

    /// Other words for the page as a whole.
    var keywords: [String] {
        switch self {
        case .general: return ["preferences", "basics", "options", "downloads", "files", "download folder"]
        case .tabs: return ["tab bar", "vertical tabs", "sidebar"]
        case .spaces: return ["workspaces", "profiles", "space look"]
        case .intelligence: return ["ai", "model", "llm", "claude", "anthropic", "openai", "gpt", "keys",
                                    "voice", "dictation", "dictate", "speech", "transcription", "push to talk", "hold to talk",
                                    "microphone", "mic", "talk", "conversational", "speech model"]
        case .agents: return ["mcp", "proxy", "bot", "bots", "automation", "agent"]
        case .cloud: return ["sync", "account", "canvas", "devices", "backup", "icloud", "icloud drive", "recovery phrase"]
        case .extensions: return ["add-ons", "addons", "addon", "plugins", "chrome web store", "agent sidebar", "web app"]
        case .passwords: return ["pw", "pwd", "logins", "keychain", "autofill", "credentials", "password manager"]
        case .privacy: return ["security", "tracking", "data", "clear"]
        case .about: return ["version", "credits", "help", "update", "updates", "upgrade", "release"]
        case .shortcuts: return ["keyboard shortcuts", "shortcuts", "hotkeys", "keys", "keyboard", "key bindings", "rebind", "remap", "cheat sheet"]
        case .profiles: return ["profile", "browser profile", "chrome profile", "arc profile", "switch profile", "work", "personal",
                                "accounts", "people", "users", "identity", "separate", "start fresh"]
        }
    }

    /// The invisible anchor at the top of every page's scroll.
    var topAnchor: String { "\(rawValue).top" }
}

@MainActor
enum SettingsIndex {
    /// Every entry, pages first (one per page), then the rows in page order.
    static let entries: [SettingsEntry] = [pages, rows].flatMap { $0 }

    static let pages: [SettingsEntry] = SettingsPanel.Page.allCases.map { page in
        SettingsEntry(page: page, section: "", title: page.title, subtitle: page.blurb,
                      keywords: page.keywords, anchor: page.topAnchor, isPage: true)
    }

    private static func e(
        _ page: SettingsPanel.Page, _ section: String, _ title: String, _ subtitle: String,
        _ keywords: [String], _ anchor: String, fallback: String? = nil,
        toggle: ((Browser) -> Binding<Bool>)? = nil
    ) -> SettingsEntry {
        SettingsEntry(page: page, section: section, title: title, subtitle: subtitle,
                      keywords: keywords, anchor: anchor, fallback: fallback, toggle: toggle)
    }

    /// A switch on the shared preferences.
    private static func pref(_ path: ReferenceWritableKeyPath<Preferences, Bool>) -> (Browser) -> Binding<Bool> {
        { browser in
            Binding(get: { browser.prefs[keyPath: path] }, set: { browser.prefs[keyPath: path] = $0 })
        }
    }

    // A list joined rather than a chain of `+`: long chains are slow for
    // older type checkers (the release runner's).
    static let rows: [SettingsEntry] = [
        general, downloads, tabs, spaces, intelligence, voice, agents, cloud,
        extensions, passwords, privacy, updates, about,
        AirTrafficSettingsIndex.entries, // Fork (ardia: windows): Fork/AirTrafficSettings.swift
        ShortcutsSettingsIndex.entries, // Fork (ardia-shortcuts): Fork/ShortcutsSettings.swift
        profiles, // Fork (browser-profiles)
        AddonSettingsIndex.entries, // Fork (addons): Fork/Addons/AddonUI.swift — last, so Copper's own update rows win a tie
    ].flatMap { $0 }

    // MARK: general

    private static let general: [SettingsEntry] = [
        e(.general, "Copper on this Mac", "Open links from other apps", "Make Copper the default browser so links from Mail, Slack and the rest open here",
          ["default browser", "make default", "links", "handler", "open with", "system browser"], "general.default"),
        e(.general, "Copper on this Mac", "Correct spelling as you type", "macOS's autocorrect inside pages",
          ["spelling", "spellcheck", "spell check", "autocorrect", "auto correct", "typos", "capitalise", "capitalize"], "general.autocorrect",
          toggle: pref(\.autocorrect)),
        e(.general, "Copper on this Mac", "Morning page", "Opens once a day, in the first window after 3 AM",
          ["daily page", "newspaper", "morning", "start page", "home page", "homepage", "startup page", "first window"], "general.daily"),
        e(.general, "Appearance", "Appearance", "Light, dark, or whatever the Mac is doing — pages follow it too",
          ["dark mode", "light mode", "theme", "night mode", "colour scheme", "color scheme", "system appearance"], "general.appearance"),
        e(.general, "Appearance", "See-through window", "The desktop shows, blurred, through the sidebar and round the page",
          ["transparent", "transparency", "translucent", "vibrancy", "blur", "glass", "frosted", "wallpaper", "desktop", "see through", "opaque"], "general.sheer",
          toggle: pref(\.sheer)),
        e(.general, "Appearance", "Sidebar on the right", "The tabs and the window's buttons down the right edge",
          ["sidebar position", "right side", "right sidebar", "left sidebar", "sidebar side", "flip sidebar", "mirror", "left handed"], "general.side",
          toggle: pref(\.sideRight)),
        e(.general, "Appearance", "Interface size", "The sidebar and tab strip smaller or larger — small, default or large",
          ["interface size", "ui scale", "text size", "font size", "bigger text", "larger text", "smaller text", "zoom interface", "scale", "accessibility"], "general.size"),
        e(.general, "Appearance", "Page frame", "The margin round the page: default, thin or none",
          ["page frame", "frame thickness", "margin", "border", "borderless", "edge to edge", "padding", "card"], "general.frame"),
        e(.general, "Search", "Search engine", "Where words go when they aren't an address — Google, DuckDuckGo, Bing, Kagi, Perplexity, Ecosia, Brave or your own",
          ["search engine", "default search", "google", "duckduckgo", "ddg", "bing", "kagi", "perplexity", "ecosia", "brave", "custom search", "bangs", "calculator"], "general.search"),
        e(.general, "Search", "Search suggestions", "As you type in ⌘T, what you've typed goes to your search engine for suggestions; off, nothing leaves before Return",
          ["suggestions", "search suggestions", "autocomplete", "completions", "privacy", "sends what I type", "query suggestions"], "general.suggest",
          toggle: { _ in Binding(get: { SearchEngines.suggests }, set: { Store.settings.set($0, forKey: SearchEngines.suggestKey) }) }),
        e(.general, "Moving in", "Move in from another browser", "Tabs, spaces, bookmarks, history and passwords from the other browsers on this Mac",
          ["import", "flow", "chrome", "arc", "safari", "export", "reading list", "migrate", "switch browsers", "bookmarks import", "transfer"], "general.flow"),
        e(.general, "Moving in", "Browsing history", "Typed addresses complete from Arc or Chrome history",
          ["import history", "arc history", "chrome history", "browsing history", "autocomplete", "address completion"], "general.history"),
        e(.general, "Developer", "Let a script drive Copper", "A local socket for testing — see ./bench",
          ["bench", "automation", "socket", "testing", "script", "developer", "debug"], "general.bench",
          toggle: pref(\.bench)),
    ]

    // MARK: tabs

    private static let tabs: [SettingsEntry] = [
        e(.tabs, "Layout", "Tabs in a sidebar", "Down the side instead of across the top",
          ["vertical tabs", "sidebar", "side bar", "left column", "tab bar", "horizontal tabs"], "tabs.sidebar",
          toggle: pref(\.sidebar)),
        e(.tabs, "Switching", "⌃Tab switches to", "Whether Control-Tab follows the row or your most recent tabs",
          ["control tab", "ctrl tab", "mru", "most recent", "recent tabs", "cycle tabs", "tab switching", "switch tabs"], "tabs.switching"),
        e(.tabs, "Switching", "Swipe between spaces", "Two fingers across the sidebar: natural, inverted, or like scrolling",
          ["trackpad", "gesture", "swipe", "natural scrolling", "inverted", "two fingers", "direction"], "tabs.swipe", fallback: "tabs.sidebar"),
        e(.tabs, "Pins", "Each space has its own pins", "A new pin stays in the space you pinned it in; right-click a pin to show it everywhere",
          ["pins", "pinned", "favourites", "per space", "space pins", "separate pins"], "tabs.perSpacePins",
          toggle: pref(\.perSpacePins)),
        e(.tabs, "Tabs you leave", "Automatic Picture-in-Picture", "Float playing videos when you switch tabs in this window",
          ["picture in picture", "pip", "float video", "playback", "mini player"], "tabs.automaticPictureInPicture",
          toggle: pref(\.automaticPictureInPicture)),
        e(.tabs, "Tabs you leave", "Sleep tabs you aren't using", "Only when more pages are open than this Mac keeps easily, or memory runs short",
          ["memory", "suspend", "discard", "energy", "battery", "idle", "performance", "hibernate"], "tabs.sleep",
          toggle: pref(\.sleepsTabs)),
        e(.tabs, "Tabs you leave", "Let big pins sleep", "When memory is short, a pinned page over 300 MB left two hours sleeps under its last picture (on by default); off, pins never sleep",
          ["pins", "pinned", "favourites", "memory", "sleep pins", "keep pins loaded"], "tabs.pins",
          toggle: { _ in Binding(get: { PinsAwake.bigPinsSleep }, set: { Store.settings.set($0, forKey: "pins.sleep") }) }),
        e(.tabs, "Tabs you leave", "Let pinned tabs sleep after 2 hours hidden", "Off by default: pins stay loaded. On, a pin you haven't looked at for two hours sleeps under its last picture, never while it plays sound, is on a call or holds something typed",
          ["pins", "pinned", "favourites", "memory", "sleep pins", "unload pins", "two hours"], "tabs.pins.hidden",
          toggle: { _ in Binding(get: { PinsHidden.on }, set: { Store.settings.set($0, forKey: "pins.sleep.hidden") }) }),
        e(.tabs, "Tabs you leave", "Archive Today after", "Untouched rows below the New Tab line close themselves",
          ["auto archive", "archive", "close old tabs", "today", "clean up", "12 hours", "24 hours", "cleanup", "recently cleaned"], "tabs.archive"),
    ]

    // MARK: spaces

    private static let spaces: [SettingsEntry] = [
        e(.spaces, "Spaces", "Your spaces", "Pick a space to edit, drag to reorder, or add a new one",
          ["workspaces", "new space", "add space", "reorder spaces", "switch space"], "spaces.picker"),
        e(.spaces, "Space", "Name", "What the space is called",
          ["rename", "space name", "title"], "spaces.name", fallback: "spaces.picker"),
        e(.spaces, "Space", "Look", "Colour, gradient, picture or an animated scene behind the column",
          ["theme", "gradient", "picture", "wallpaper", "background", "animated", "backdrop"], "spaces.look", fallback: "spaces.picker"),
        e(.spaces, "Space", "Space profile", "Its own sign-ins and cookies inside the browser profile, shared with spaces of the same space profile",
          ["cookies", "separate logins", "container", "isolation", "work profile", "sign-ins"], "spaces.profile", fallback: "spaces.picker"),
        e(.spaces, "Space", "Customize", "Icon, colours, picture and the column's grain and tone",
          ["customise", "customize", "theme", "look", "appearance"], "spaces.customize", fallback: "spaces.picker"),
        e(.spaces, "Space", "Icon", "A symbol, an emoji, or none",
          ["emoji", "symbol", "glyph"], "spaces.icon", fallback: "spaces.customize"),
        e(.spaces, "Space", "Colours", "The space's colour, gradient stops or tint",
          ["colour", "color", "tint", "palette", "hue"], "spaces.colours", fallback: "spaces.customize"),
        e(.spaces, "Space", "Adjust", "Intensity, grain, blur and tone of the column",
          ["intensity", "grain", "blur", "tone", "brightness", "contrast", "dark tone"], "spaces.adjust", fallback: "spaces.customize"),
        e(.spaces, "Space", "Delete this space", "Asks first, and can move its tabs to the space beside it",
          ["remove space", "delete"], "spaces.delete", fallback: "spaces.picker"),
    ]

    // MARK: intelligence

    private static let intelligence: [SettingsEntry] = [
        e(.intelligence, "Model access", "Use", "Your Claude account, or an API key for a model gateway",
          ["claude account", "api key", "gateway", "litellm", "provider", "openai", "lane", "model provider", "where the model comes from", "change provider"], "intelligence.lane"),
        e(.intelligence, "Model access", "Claude account", "Sign in with Claude Pro, Max, Team or Enterprise",
          ["sign in", "sign out", "anthropic", "pro", "max", "subscription", "claude.ai", "login", "logout", "oauth", "claude sign in"], "intelligence.account", fallback: "intelligence.lane"),
        e(.intelligence, "Model access", "API key", "From your gateway — anything that speaks /v1/chat/completions",
          ["gateway key", "sk", "token", "openai compatible", "router key", "paste key", "model key"], "intelligence.key", fallback: "intelligence.lane"),
        e(.intelligence, "Model access", "Gateway address", "Where the gateway lives",
          ["url", "base url", "endpoint", "litellm", "router url", "server"], "intelligence.gateway", fallback: "intelligence.lane"),
        e(.intelligence, "Model access", "Model", "Haiku, Sonnet or Opus — fast, balanced or most capable",
          ["haiku", "sonnet", "opus", "model size", "tier", "which model", "change model", "switch model", "smarter model", "smarter",
           "faster model", "faster", "cheaper model", "cheaper", "better model"], "intelligence.tier"),
        e(.intelligence, "Model access", "Model names", "What Haiku, Sonnet and Opus are called for your Claude account or on your gateway",
          ["model id", "alias", "model mapping", "custom model", "rename model"], "intelligence.names", fallback: "intelligence.more"),
        e(.intelligence, "Model access", "Check", "Asks Jev and the model one small question each, so you know they answer",
          ["test", "test key", "test connection", "ping", "verify", "diagnose", "is my key working", "key not working", "check key"], "intelligence.check"),
        e(.intelligence, "Jev, Copper's fast clicker", "Jev key", "Picks between choices in about a fifth of a second, for agents' quick decisions",
          ["jev key", "typesafe", "ts key", "system one", "fast lane"], "intelligence.jev"),
    ]

    // MARK: agents

    private static let mcpEnabled: (Browser) -> Binding<Bool> = { _ in
        Binding(get: { MCP.shared.config.enabled }, set: { MCP.shared.config.enabled = $0 })
    }
    private static let mcpAnnounces: (Browser) -> Binding<Bool> = { _ in
        Binding(get: { MCP.shared.config.announces }, set: { MCP.shared.config.announces = $0 })
    }
    private static let mcpJev: (Browser) -> Binding<Bool> = { _ in
        Binding(get: { MCP.shared.config.jev }, set: { MCP.shared.config.jev = $0 })
    }
    private static let pageContext: (Browser) -> Binding<Bool> = { _ in
        Binding(get: { Agent.shared.config.pageContext }, set: { Agent.shared.config.pageContext = $0 })
    }
    private static let coverage: (Browser) -> Binding<Bool> = { _ in
        Binding(get: { Agent.shared.config.coverage }, set: { Agent.shared.config.coverage = $0 })
    }
    private static let agentTelemetry: (Browser) -> Binding<Bool> = { _ in
        Binding(get: { Intelligence.shared.agentTelemetryEnabled }, set: { Intelligence.shared.agentTelemetryEnabled = $0 })
    }

    private static let agents: [SettingsEntry] = [
        e(.agents, "Outside agents", "Let agents drive this window", "Only apps on this Mac — agents in your terminal or editor act in your tabs",
          ["mcp", "mcp server", "automation", "playwright", "claude code", "cursor", "phi", "proxy", "bot", "remote control", "enable", "disable", "agent access",
           "mcp off", "mcp on", "turn off mcp", "turn off agents", "stop agents", "agents off"], "agents.server",
          toggle: mcpEnabled),
        e(.agents, "Outside agents", "Status", "Whether agents can reach this browser",
          ["listening", "running", "endpoint", "localhost", "127.0.0.1"], "agents.status"),
        e(.agents, "Outside agents", "Say what the agent does", "Each tool call, in the line at the bottom of the window",
          ["announce", "narrate", "status line", "notifications"], "agents.announce", toggle: mcpAnnounces),
        e(.agents, "Outside agents", "Agent Telemetry", "Record agent speed, completion and blocks (direct, Jev Turbo, MX) locally and send when an endpoint is set",
          ["telemetry", "agent telemetry", "metrics", "benchmark", "performance", "speed", "accuracy", "blocked", "takeover", "mx", "memex", "jev turbo", "direct"],
          "agents.telemetry", toggle: agentTelemetry),
        e(.agents, "Outside agents", "Port", "Where the MCP server listens; change it if another app already uses the port",
          ["port number", "4123", "listen port"], "agents.port", fallback: "agents.server.more"),
        e(.agents, "Jev", "Let the agent hand Copper a goal", "Adds jev_run, jev_step, jev_observe and jev_extract: Jev drives this window towards a goal",
          ["jev", "ultrafast", "jev_run", "browser-use", "goal", "fast mode"], "agents.jev", toggle: mcpJev),
        e(.agents, "Jev", "Jev key", "Kept in Intelligence › Jev; Jev mode points there while it is missing",
          ["typesafe", "ts key"], "agents.jevkey", fallback: "agents.jev"),
        e(.agents, "Jev", "Text model", "Writes what gets typed and answers jev_extract",
          ["type text", "extract model", "small model", "typing model"], "agents.textmodel", fallback: "agents.jev.more"),
        e(.agents, "Jev", "Fast mode", "Types quoted values without a model, fills forms in one go",
          ["turbo", "speed", "faster", "quick", "burst", "glide"], "agents.jevfast", fallback: "agents.jev.more"),
        e(.agents, "Jev", "What Jev sees", "Text only, a picture of the page, the picture with numbers, or a Box",
          ["screenshot", "image", "picture", "vision", "marks", "box", "set of marks", "bounding box"], "agents.jevvision", fallback: "agents.jev.more"),
        e(.agents, "Agent apps", "Connect an agent app", "Linked agent apps get these tools for the bots you grant",
          ["agent link", "linked app", "bots", "grant", "personal token", "remote", "agents app"], "agents.links"),
        e(.general, "Right-click actions", "Your actions", "Your own commands at the end of a page's right-click menu, handed what you clicked",
          ["context menu", "right click", "custom action", "send to", "script", "shell", "intake"], "general.actions"),
        e(.agents, "Agent apps", "Add an agent app", "Paste its address and a personal token",
          ["new link", "add app", "connect app"], "agents.add"),
        e(.agents, "The ⌘E agent", "Page in front of every question", "The current tab's address, title and text go with each question in the agent pane (⌘E)",
          ["context", "ask on page", "agent pane", "cmd e", "page text"], "agents.context", toggle: pageContext),
        e(.agents, "The ⌘E agent", "Tool-call rounds per question", "How many times the agent may use its tools before it stops and asks",
          ["max turns", "turns", "rounds", "tool calls", "limit", "budget", "stopped after", "steps", "max steps", "iterations"], "agents.turns", fallback: "agents.pane.more"),
        e(.agents, "The ⌘E agent", "Fill in missing rows", "After an answer of JSON rows, the agent asks again for the rows still missing a value or a source page",
          ["coverage", "missing rows", "fill gaps", "complete table", "research"], "agents.coverage", fallback: "agents.pane.more", toggle: coverage),
        e(.agents, "The ⌘E agent", "Your other tool servers", "mcp.json servers — http with headers, or a command to run",
          ["mcp.json", "servers", "tools", "stdio", "mcp client"], "agents.servers"),
        e(.agents, "Terminal agents", "phi", "Adds Copper to phi (~/.pi/agent/mcp.json) and a /jev prompt",
          ["pi", "set up phi", "terminal", "setup", "connect phi"], "agents.phi"),
        e(.agents, "Terminal agents", "Claude Code", "Adds Copper to Claude Code for your user (~/.claude.json) and a /jev command",
          ["claude code", "set up claude", "terminal", "cli", "connect claude code"], "agents.claude"),
        e(.agents, "Terminal agents", "copper CLI", "Puts the copper command in your PATH",
          ["command line", "install cli", "shell", "path", "terminal"], "agents.cli"),
        e(.agents, "Terminal agents", "Copy /jev", "A goal-first command for the agent in your terminal",
          ["slash command", "jev command", "copy for another agent"], "agents.copy"),
        e(.agents, "Terminal agents", "Copy prompt", "How to use Copper, for any agent — with the address and token",
          ["system prompt", "instructions", "agent prompt"], "agents.copy"),
        e(.agents, "Terminal agents", "Copy config", "The server's JSON, for a client set up by hand",
          ["json config", "client config", "http config"], "agents.copy"),
        e(.agents, "Terminal agents", "Copy install command", "The one line that installs the copper CLI on another Mac",
          ["install", "brew", "homebrew", "curl"], "agents.copy"),
        e(.agents, "Outside agents", "Bearer token", "Every request must carry it. A new token stops every client that has the old one",
          ["token", "secret", "rotate", "rotate token", "new token", "reset token", "auth", "authentication", "api key", "mcp token"], "agents.token", fallback: "agents.server.more"),
    ]

    // MARK: voice

    private static let voiceEnabled: (Browser) -> Binding<Bool> = { _ in
        Binding(get: { VoicePrefs.shared.enabled }, set: { on in
            guard VoicePrefs.supported else { return }
            VoicePrefs.shared.enabled = on
        })
    }

    private static let voice: [SettingsEntry] = [
        e(.intelligence, "Voice", "Talk to the agent", "Voice in the ⌘E pane. Speech is turned into text on this Mac; audio is never saved or sent",
          ["voice", "dictation", "dictate", "speech", "speech to text", "transcription", "mic", "talk",
           "push to talk", "hold to talk", "agent pane", "cmd e"], "voice.enabled", toggle: voiceEnabled),
        // Drawn while voice is on or a model is on disk; until then search
        // lands on the switch that brings it.
        e(.intelligence, "Voice", "Speech model", "Phonon-2, a one-time 345 MB download kept on this Mac until you remove it",
          ["speech model", "phonon", "remove model", "delete model", "free space", "disk space", "model size",
           "transcription", "on device", "offline"], "voice.model", fallback: "voice.enabled"),
        e(.intelligence, "Voice", "Talk", "Hold to talk, or press to start and stop — ⌃⇧D or the mic button",
          ["push to talk", "hold to talk", "ptt", "toggle", "press to talk", "shortcut", "control shift d", "mic button",
           "dictate", "dictation", "talk"], "voice.trigger", fallback: "voice.enabled"),
        e(.intelligence, "Voice", "When you stop", "Insert the words into the message, or send it right away",
          ["send", "auto send", "send right away", "insert", "conversational", "conversation", "dictation", "review before sending"],
          "voice.finish", fallback: "voice.enabled"),
        e(.intelligence, "Voice", "Let agents read the Listen transcript",
          "phi, Claude Code and other agents connected to Copper can read what Listen writes down while this is on. They can't start Listen or hear audio",
          ["transcript", "listen", "mcp", "agents", "share", "share transcript", "read transcript", "phi", "claude code",
           "terminal agents", "voice_transcript", "copper transcript", "live transcript"], "voice.shareTranscript", fallback: "voice.enabled"),
        e(.intelligence, "Voice", "Speech model credits", "Phonon-2 by Fermion Research, derived from NVIDIA Parakeet TDT 0.6B v3 · CC BY 4.0; runtime phonon-coreml · Apache-2.0",
          ["license", "licence", "attribution", "credits", "fermion", "nvidia", "parakeet", "cc by", "phonon", "speech model",
           "phonon-coreml", "apache", "speech runtime", "notice"],
          "voice.credits"),
    ]

    // MARK: cloud

    private static let cloud: [SettingsEntry] = [
        e(.cloud, "iCloud sync", "iCloud sync", "End-to-end encrypted through your iCloud Drive, keyed by a 24-word recovery phrase",
          ["icloud", "icloud drive", "recovery phrase", "recovery kit", "end-to-end", "e2e", "encrypted sync", "sync folder",
           "dropbox", "turn on sync", "enter recovery phrase", "stop syncing"], "icloud.sync"),
        e(.cloud, "Copper Cloud", "Where you are", "Connect, sign in, then choose what syncs",
          ["steps", "setup", "progress"], "cloud.steps"),
        e(.cloud, "Connect", "Connect to an instance", "Paste a link code, a join link or a pairing code from another Mac",
          ["link code", "pairing code", "join link", "server", "instance", "self-hosted", "address", "certificate"], "cloud.connect", fallback: "cloud.steps"),
        e(.cloud, "Account", "Your account on this instance", "Sign in — with your company's Google account, or a password — or create the account",
          ["sign in", "sign up", "email", "password", "create account", "login", "copper cloud sign in", "cloud sign in", "cloud login", "cloud account",
           "google account", "google sign in", "continue with google", "sso", "single sign-on", "company account", "work account"], "cloud.signin", fallback: "cloud.steps"),
        e(.cloud, "Sync", "Browser sync", "Spaces, settings, bookmarks, open tabs and history — each on its own switch",
          ["sync", "turn on sync", "spaces sync", "bookmarks sync", "history sync", "settings sync", "tabs sync", "pause sync", "sync now"], "cloud.sync", fallback: "cloud.steps"),
        e(.cloud, "Sync", "Personal canvas", "Your Personal canvas follows you between Macs",
          ["canvas", "whiteboard", "board"], "cloud.sync", fallback: "cloud.steps"),
        e(.cloud, "Devices", "On your other devices", "The tabs open on your other Macs",
          ["other macs", "devices", "remote tabs", "handoff"], "cloud.devices", fallback: "cloud.steps"),
        e(.cloud, "Other clouds", "Add another cloud", "Work on one, home on another: each space syncs with the cloud you pick",
          ["second cloud", "two clouds", "several clouds", "work cloud", "where a space lives", "move a space", "archive a space"], "cloud.others", fallback: "cloud.steps"),
        e(.cloud, "Delete history on cloud", "Delete history on cloud", "The last hour, day or week, or all of it — or only one site. History on this Mac stays",
          ["delete cloud history", "erase history", "remove history", "clear synced history", "forget site", "privacy", "last hour", "all time"], "cloud.history", fallback: "cloud.steps"),
        e(.cloud, "Account", "Account", "Who you're signed in as, and this Mac's name",
          ["this mac", "device name", "sign out", "display name"], "cloud.account", fallback: "cloud.steps"),
        e(.cloud, "Pair another Mac", "One-time code", "Signs another Mac in as you with one paste",
          ["pair", "pairing code", "another mac", "new mac"], "cloud.pair", fallback: "cloud.steps"),
        e(.cloud, "Instance", "Disconnect", "Signs out and forgets this instance. Nothing is deleted",
          ["disconnect", "forget instance", "fingerprint", "instance details"], "cloud.instance", fallback: "cloud.steps"),
    ]

    // MARK: updates

    private static let updates: [SettingsEntry] = [
        e(.about, "Updates", "Check for updates", "Which Copper you have and whether a newer one is out",
          ["check for updates", "check now", "version", "latest", "new version", "upgrade", "release"], "updates.check"),
        e(.about, "Updates", "Install the update", "Downloads, verifies, backs up your tabs and relaunches",
          ["update", "relaunch", "install update", "download update", "restart"], "updates.install", fallback: "updates.check"),
        e(.about, "Updates", "What's new", "What the newer Copper brings, before you update",
          ["release notes", "changelog", "what's new", "whats new", "notes", "new features"], "updates.notes", fallback: "updates.check"),
        e(.about, "Updates", "Where updates come from", "The feed, and whether Homebrew manages this copy",
          ["feed", "homebrew", "brew", "source", "last checked", "update channel", "channel", "release channel", "nightly"], "updates.source"),
    ]

    // MARK: extensions

    private static let extensions: [SettingsEntry] = [
        e(.extensions, "Extensions", "Search extensions", "Find an installed extension by name, id or what it does",
          ["filter extensions", "find extension"], "extensions.tools", fallback: "extensions.top"),
        e(.extensions, "Extensions", "Chrome Web Store", "Get more from the Chrome Web Store, or load an unpacked folder",
          ["install extension", "web store", "load unpacked", "developer mode", "add extension"], "extensions.tools", fallback: "extensions.top"),
        e(.extensions, "Extensions", "Installed extensions", "Turn on or off, pin to the address bar, site access, permissions, remove",
          ["enable", "disable", "pin", "site access", "permissions", "remove extension", "uninstall", "options"], "extensions.list", fallback: "extensions.top"),
        e(.extensions, "Extensions", "Add by link", "Paste a Chrome Web Store link or an extension id",
          ["extension id", "store link", "paste link"], "extensions.adder", fallback: "extensions.top"),
    ]

    // MARK: passwords

    private static let passwords: [SettingsEntry] = [
        e(.passwords, "Saved passwords", "Your passwords", "In the macOS keychain, shown with Touch ID",
          ["keychain", "saved passwords", "logins", "show passwords", "touch id", "manage passwords", "pw", "password list"], "passwords.list"),
        e(.passwords, "Saved passwords", "Offer to save passwords", "Asked once per site, never again for a site you refuse",
          ["save passwords", "remember passwords", "password prompt"], "passwords.save", toggle: pref(\.savesPasswords)),
        e(.passwords, "Saved passwords", "Fill in sign-ins", "Click a sign-in box to see the accounts saved for that site",
          ["autofill", "auto fill", "autocomplete", "fill logins", "login fill", "sign in"], "passwords.fill", toggle: pref(\.fillsPasswords)),
        e(.passwords, "Saved passwords", "Fill two-step codes", "The code page fills itself right after a sign-in with an account whose code Copper keeps",
          ["2fa", "two factor", "two-step", "one-time code", "otp", "totp", "authenticator", "verification code", "mfa"], "passwords.codes", toggle: pref(\.fillsCodes)),
        e(.passwords, "Saved passwords", "Fill addresses and cards", "Checkout and address forms fill from your Bitwarden and 1Password identities and cards",
          ["credit card", "address", "identity", "checkout", "autofill forms", "payment"], "passwords.everything", toggle: pref(\.fillsEverything)),
        e(.passwords, "Saved passwords", "Offer passkeys", "Touch ID to sign in on sites that offer a passkey",
          ["passkey", "webauthn", "fido", "touch id", "passwordless"], "passwords.passkeys", toggle: pref(\.passkeys)),
        e(.passwords, "Saved passwords", "Sites never asked", "Each site told to stop offering to save, with its own Forget",
          ["never save", "never ask", "exceptions", "blocked sites", "forget", "let a site ask again"], "passwords.never", fallback: "passwords.save"),
        e(.passwords, "Password managers", "Bitwarden", "Connect an existing Bitwarden or Vaultwarden vault",
          ["bitwarden", "bw", "vault", "vaultwarden", "password manager", "unlock", "master password", "sync vault", "lock", "sign out bitwarden", "log out", "switch account"], "bitwarden"),
        // Fork (bundled-bitwarden)
        e(.passwords, "Password managers", "Bitwarden extension", "Bitwarden's own extension: one sign-in in its popup also fills and saves in Copper",
          ["bitwarden extension", "bitwarden plugin", "browser extension", "one sign-in", "bitwarden popup"], "bitwarden.extension", fallback: "bitwarden"),
        // Fork (bitwarden-passkeys)
        e(.passwords, "Password managers", "Bitwarden passkeys", "Sign in with passkeys saved in Bitwarden, and save new ones there, in Bitwarden's own window",
          ["passkeys", "bitwarden passkeys", "webauthn", "fido2", "fido", "passkey vault", "save passkeys to bitwarden"], "bitwarden.passkeys", fallback: "bitwarden"),
        e(.passwords, "Password managers", "Bitwarden server", "bitwarden.com, EU, or a self-hosted Vaultwarden server",
          ["self-hosted", "vaultwarden", "eu server", "server url"], "bitwarden.server", fallback: "bitwarden"),
        e(.passwords, "Password managers", "Save new passwords to", "Keychain, Bitwarden or 1Password — where a password saved from a page goes",
          ["backend", "default store", "save to bitwarden", "save to 1password", "save to keychain", "where passwords go", "save target"],
          "passwords.backend", fallback: "passwords.managers"),
        e(.passwords, "Password managers", "Stay unlocked between launches", "Keeps the Bitwarden session on this Mac between launches",
          ["remember unlock", "session", "keep unlocked"], "bitwarden.stay", fallback: "bitwarden"),
        e(.passwords, "Password managers", "Auto-lock", "Lock the Bitwarden session after inactivity",
          ["autolock", "lock timeout", "inactivity", "lock after"], "bitwarden.autolock", fallback: "bitwarden"),
        e(.passwords, "Password managers", "1Password", "Fill from 1Password — unlock with Touch ID in the 1Password app, the account password, or a service account",
          ["1password", "one password", "op", "touch id", "vault", "unlock", "password manager", "agilebits", "op cli"], "onepassword"),
        e(.passwords, "Password managers", "Unlock 1Password", "Touch ID in 1Password's own window, or the account password",
          ["unlock 1password", "1password touch id", "1password app", "integrate with 1password cli", "lock 1password"],
          "onepassword.unlock", fallback: "onepassword"),
        e(.passwords, "Password managers", "1Password account", "The account Copper reads — email and sign-in address; sign out",
          ["1password account", "sign-in address", "my.1password.com", "secret key", "sign out 1password", "add account"],
          "onepassword.account", fallback: "onepassword"),
        e(.passwords, "Password managers", "1Password sign-in method", "The 1Password app, the account password, or a service account",
          ["sign in with", "1password password", "1password method", "app integration"],
          "onepassword.method", fallback: "onepassword"),
        e(.passwords, "Password managers", "Keep 1Password unlocked between launches", "Opens 1Password again at launch without asking",
          ["remember 1password", "1password session", "keep 1password unlocked", "stay unlocked"],
          "onepassword.stay", fallback: "onepassword"),
        e(.passwords, "Password managers", "Sync 1Password", "Read the vaults again now",
          ["sync 1password", "refresh 1password", "reload vault", "1password vaults"],
          "onepassword.sync", fallback: "onepassword"),
        e(.passwords, "Password managers", "1Password vault for new logins", "The vault a login saved from a page is created in",
          ["save to vault", "1password vault", "private vault", "personal vault", "new logins"],
          "onepassword.vault", fallback: "onepassword"),
        e(.passwords, "Password managers", "1Password service account", "An ops_ token for a Mac nobody sits at",
          ["service account", "ops_", "token", "headless", "op_service_account_token", "automation"],
          "onepassword.service", fallback: "onepassword"),
        e(.passwords, "Agent access", "Share every saved account with agents", "Agents use saved sign-ins in Copper without ever receiving the password",
          ["agents", "ai", "automation", "share logins", "bot sign in", "agent access"], "passwords.agents"),
        e(.passwords, "Agent access", "Accounts, identities and cards agents may use", "Allow each saved account, Bitwarden or 1Password identity or card on its own",
          ["allow agent", "per account", "identities", "cards", "agent permissions"], "passwords.agents"),
        e(.passwords, "Saved passwords", "Import passwords", "From the other browsers on this Mac, in the Passwords window",
          ["import passwords", "bring yours in", "chrome", "arc", "brave", "edge", "dia", "migrate", "transfer passwords"], "passwords.list"),
        e(.passwords, "Import and export", "From a CSV file", "A passwords export from Chrome, Safari, Apple Passwords or a password manager",
          ["csv", "import csv", "apple passwords", "icloud keychain", "safari passwords", "chrome passwords", "password manager export", "import file"], "passwords.csv"),
        e(.passwords, "Import and export", "Export to a CSV file", "Every password Copper keeps, after Touch ID",
          ["export passwords", "export csv", "backup passwords", "download passwords", "save passwords to file"], "passwords.export"),
        e(.passwords, "Passkeys", "Copper passkeys", "The passkeys Copper keeps and the ones in Bitwarden, and forgetting one",
          ["passkeys", "forget passkey", "webauthn credentials", "bitwarden passkeys"], "passwords.passkeylist", fallback: "passwords.passkeys"),
    ]

    // MARK: downloads

    private static let downloads: [SettingsEntry] = [
        e(.general, "Downloads", "Save to", "The folder downloads go to",
          ["downloads folder", "download location", "directory", "path", "save location", "destination"], "downloads.folder"),
        e(.general, "Downloads", "Ask where to save each file", "A save panel for every download",
          ["save as", "prompt", "choose location", "ask", "ask before download", "confirm download", "save dialog"],
          "downloads.ask", toggle: pref(\.asksWhereToSave)),
    ]

    // MARK: profiles (Fork: browser-profiles)

    private static let profiles: [SettingsEntry] = [
        e(.profiles, "Profiles", "Switch profile", "Restart Copper in another profile: its own cookies, sign-ins, passwords and history",
          ["switch", "change profile", "work profile", "personal profile", "restart"], "profiles.list"),
        e(.profiles, "Profiles", "New profile", "Signed out of every site, with the same tabs and settings",
          ["add profile", "create profile", "fresh", "start from zero", "clean slate"], "profiles.new", fallback: "profiles.list"),
        e(.profiles, "Profiles", "Rename or delete a profile", "Deleting one deletes its cookies, passwords and history from this Mac",
          ["rename profile", "delete profile", "remove profile"], "profiles.list"),
        e(.profiles, "In every profile", "What a profile keeps", "Its own site data and passwords; spaces, tabs, settings and Copper Cloud are shared",
          ["shared", "separate", "isolation", "cookies", "history sync"], "profiles.kept", fallback: "profiles.list"),
    ]

    // MARK: privacy

    private static let privacy: [SettingsEntry] = [
        e(.privacy, "Blocking", "Block ads and trackers", "Third parties whose only job is to watch",
          ["adblock", "ad blocker", "ads", "trackers", "tracking", "privacy shield", "shield", "content blocker", "ublock", "tracking protection", "anti-tracking", "privacy protection", "block tracking"], "privacy.shield",
          toggle: pref(\.shielded)),
        e(.privacy, "Blocking", "Block on this site", "Turn off on a site that breaks — the page reloads",
          ["pause blocking", "allow site", "allowlist", "whitelist", "broken site", "exception"], "privacy.site", fallback: "privacy.shield"),
        // Fork (ardia-shield): the lists under the main switch (Fork/PrivacySettings.swift ShieldListLines).
        e(.privacy, "Blocking", "Ads", "EasyList and uBlock filters",
          ["easylist", "ublock filters", "ad list", "ads list"], "privacy.shield.ads", fallback: "privacy.shield"),
        e(.privacy, "Blocking", "Trackers", "EasyPrivacy and uBlock privacy",
          ["easyprivacy", "tracker list", "ublock privacy"], "privacy.shield.trackers", fallback: "privacy.shield"),
        e(.privacy, "Blocking", "Cookie banners", "Hides consent pop-ups",
          ["cookie banner", "cookie consent", "cookie popup", "gdpr", "consent", "i don't care about cookies", "annoyances"], "privacy.shield.cookies", fallback: "privacy.shield"),
        e(.privacy, "Blocking", "Regional lists", "Block lists for the languages your Mac reads",
          ["regional", "language", "easylist germany", "country", "local ads"], "privacy.shield.regional", fallback: "privacy.shield"),
        e(.privacy, "Blocking", "Your own filters", "Rules, or a filter list's address",
          ["custom filters", "filter list", "my filters", "easylist", "ublock filters", "block rules", "subscribe"], "privacy.shield.custom", fallback: "privacy.shield"),
        e(.privacy, "Permissions", "Camera and microphone", "What each site was allowed",
          ["permissions", "webcam", "mic", "site permissions", "forget choices"], "privacy.capture"),
        // Fork (telemetry): Fork/Ping.swift
        e(.privacy, "Usage", "Send an anonymous daily ping", "Once a day: Copper version, macOS version, chip. No ID, no addresses",
          ["telemetry", "analytics", "usage", "ping", "statistics", "stats", "phone home", "active users"], "privacy.ping",
          toggle: pref(\.pings)),
        e(.privacy, "Clear browsing data", "History", "Every address you have been to",
          ["clear history", "delete history", "browsing data", "erase"], "privacy.history"),
        e(.privacy, "Clear browsing data", "Cookies and sign-ins", "Signs you out of every site, in every space",
          ["clear cookies", "sign out everywhere", "sign out of everything", "sign out of every site", "log out everywhere", "log out of everything", "site data", "storage", "local storage"], "privacy.cookies"),
        e(.privacy, "Clear browsing data", "Cache", "Only what was fetched to draw pages",
          ["clear cache", "cached files", "empty cache"], "privacy.cache"),
    ]

    // MARK: about

    private static let about: [SettingsEntry] = [
        e(.about, "Copper", "Copper", "Who made it",
          ["version", "build", "credits", "collin", "felipe"], "about.identity"),
        e(.about, "Help", "Send Feedback", "Opens a new issue on Copper’s page, with the version already in it",
          ["feedback", "bug", "report a problem", "issue", "file an issue", "new issue", "contact", "support"], "about.feedback"),
        // Drawn only after a crash; until then search lands on Send Feedback.
        e(.about, "Diagnostics", "Last crash", "When Copper last quit unexpectedly, and what it was",
          ["crash", "crashed", "crash report", "quit unexpectedly", "diagnostics", "logs", "breadcrumbs"],
          "about.crash", fallback: "about.feedback"),
        e(.about, "Diagnostics", "Copy crash report", "Copies the last crash's summary and breadcrumbs, or shows its report in Finder",
          ["copy report", "reveal in finder", "ips", "diagnostic report", "crash log", "symbolicate"],
          "about.crash", fallback: "about.feedback"),
        e(.about, "Diagnostics", "Report this crash", "Opens a GitHub issue filled in with the last crash, for you to check and send",
          ["report crash", "send crash", "github issue", "bug report", "file a bug"],
          "about.crash", fallback: "about.feedback"),
    ]
}
