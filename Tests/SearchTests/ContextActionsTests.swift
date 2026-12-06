import Foundation
import Testing
@testable import Search

// Right-click actions (Fork/ContextActions.swift): what a command is handed,
// and what another Mac may send through Settings sync.

@Test func contextActionPayloadNamesWhatWasClicked() {
    let page = ContextActions.payload([:], url: "https://a.com/", title: "A", device: "mini", action: "Go")
    #expect(page["kind"] == "page" && page["what"] == "https://a.com/" && page["device"] == "mini")
    let link = ContextActions.payload(["link": "https://b.com/x"], url: "https://a.com/", title: "A", device: "mini", action: "Go")
    #expect(link["kind"] == "link" && link["what"] == "https://b.com/x" && link["text"] == nil)
    let both = ContextActions.payload(["link": "https://b.com/x", "sel": "hello"], url: "u", title: "t", device: "d", action: "a")
    #expect(both["kind"] == "text" && both["what"] == "hello" && both["link"] == "https://b.com/x")
    let image = ContextActions.payload(["src": "https://c.com/i.png"], url: "u", title: "t", device: "d", action: "a")
    #expect(image["kind"] == "image" && image["image"] == "https://c.com/i.png")
}

@Test func contextActionsRoundTripAndRefuseJunk() {
    let list = [ContextAction(title: "Send to Intake", command: "~/bin/copper-to-intake")]
    #expect(ContextActions.decode(ContextActions.encode(list)) == list)
    #expect(ContextActions.decode("[]") == [])
    let long = ContextActions.clean([ContextAction(title: String(repeating: "x", count: 90) + "\n", command: "y")])
    #expect(ContextActions.decode(ContextActions.encode(long)) == long && long[0].title.count == 80)
    #expect(ContextActions.decode("not json") == nil)
    #expect(ContextActions.decode(ContextActions.encode([ContextAction(title: "two\nlines", command: "x")])) == nil)
    #expect(ContextActions.decode(ContextActions.encode(Array(repeating: ContextAction(title: "x", command: "y"), count: 21))) == nil)
}

@Test func contextActionsTravelWithSettings() {
    let json = ContextActions.encode([ContextAction(title: "Go", command: "true")])
    #expect(CloudSettingsKeys.filter(["menu.actions": json, "look": "dark"]) == ["menu.actions": json, "look": "dark"])
    #expect(CloudSettingsKeys.filter(["menu.actions": "{oops"]).isEmpty)
}

@Test func contextActionShellGetsStdinAndEnv() {
    let ran = ContextActions.shell("read -r line; print -r -- \"$COPPER_WHAT|$line\"", stdin: Data("{\"a\":1}\n".utf8), env: ["COPPER_WHAT": "hi", "PATH": "/usr/bin:/bin"], title: "t")
    #expect(ran.status == 0 && ran.output == "hi|{\"a\":1}")
    #expect(ContextActions.shell("echo nope >&2; exit 3", stdin: Data(), env: [:], title: "t").status == 3)
    // Its last line even past the 64 KB kept, and a background child holding the pipe doesn't hold the answer.
    #expect(ContextActions.shell("yes | head -c 200000; echo; echo last", stdin: Data(), env: ["PATH": "/usr/bin:/bin"], title: "t").output == "last")
    #expect(ContextActions.decode(ContextActions.encode(ContextActions.clean(Array(repeating: ContextAction(title: String(repeating: "\u{1}", count: 80), command: String(repeating: "\u{1}", count: 9_000)), count: 25)))) != nil)
    #expect(ContextActions.decode(ContextActions.encode(ContextActions.clean(Array(repeating: ContextAction(title: String(repeating: "👨‍👩‍👧‍👦", count: 80), command: "echo " + String(repeating: "👨‍👩‍👧‍👦", count: 1_995)), count: 20)))) != nil)
    #expect(ContextActions.shell("(yes &); echo up", stdin: Data(), env: ["PATH": "/usr/bin:/bin"], title: "t").status == 0) // a writer left running doesn't hold it
    #expect(ContextActions.shell("(sleep 30 &); echo up", stdin: Data(), env: ["PATH": "/usr/bin:/bin"], title: "t").output == "up")
    // Never reads its stdin, which is bigger than a pipe holds: no SIGPIPE, no wedge.
    #expect(ContextActions.shell("exit 0", stdin: Data(repeating: 65, count: 200_000), env: [:], title: "t").status == 0)
}
