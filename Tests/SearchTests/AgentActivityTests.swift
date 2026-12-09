import Foundation
import Testing
@testable import Search

// Fork (uib): a turn that got past a problem is not a failed turn — its
// "1 step had a problem" is muted, red only when it ended on a failed step.

private func group(_ oks: [Bool], warning: Int? = nil) -> AgentActivityGroup {
    let items = oks.enumerated().map { index, ok in
        Agent.Item(kind: .tool, text: "", ok: ok, warning: index == warning ? "2 ops didn't work" : "")
    }
    return AgentActivityGroup(id: UUID(), items: items, started: Date(), running: false)
}

@Test func activityFailsOnlyWhenTheTurnEndedOnAFailure() {
    #expect(!group([true, true]).failed)
    #expect(!group([true, true], warning: 0).failed, "a warning is a problem it got past")
    #expect(!group([false, true]).failed, "a failed step followed by one that worked is recovered")
    #expect(group([true, false]).failed)
    #expect(!group([]).failed)
}

// Fork (hc6): nothing tracks a retry, so a failure the turn got past never claims one.
@Test func activityNeverClaimsARetryItDidNotTrack() {
    #expect(group([false, true]).trouble == " · 1 earlier step failed")
    #expect(group([false, false, true]).trouble == " · 2 earlier steps failed")
    #expect(group([true, false]).trouble == " · 1 step had a problem")
    #expect(group([true, true], warning: 0).trouble == " · 1 step had a problem")
    #expect(group([true, true]).trouble.isEmpty)
}

// Fork (hc6): a turn Copper split (Agent.tooLong) and finished is one quiet
// activity — the cut step is the split, not a failure; red only if it ends failed.
@Test @MainActor func aSplitTurnIsOneQuietActivity() {
    let items = [Agent.Item(kind: .user, text: "make 100 notes"),
                 Agent.Item(kind: .tool, text: "", ok: false),
                 Agent.Item(kind: .note, text: Agent.tooLong, ok: false),
                 Agent.Item(kind: .tool, text: "")]
    let blocks = AgentPane.blocks(items, busy: false)
    #expect(blocks.count == 2, "the note folds into the activity instead of splitting the turn")
    guard case .activity(let g) = blocks.last else { Issue.record("no activity"); return }
    #expect(g.split && !g.failed)
    #expect(g.trouble == " · split into smaller pieces")
    var broken = g; broken.items.append(Agent.Item(kind: .tool, text: "", ok: false))
    #expect(broken.failed && broken.trouble == " · 2 steps had problems")
}

@Test @MainActor func turnsBudgetConfigAndCloudOverride() {
    func decode(_ json: String) -> Agent.Config? { try? JSONDecoder().decode(Agent.Config.self, from: Data(json.utf8)) }

    #expect(Agent.Config().maxTurns == 60 && Agent.Config.defaultMaxTurns == 60)
    #expect(decode("{}")?.maxTurns == 60)
    #expect(decode(#"{"model":"","maxTurns":24,"pageContext":true}"#)?.maxTurns == 60)
    #expect(decode(#"{"maxTurns":25}"#)?.maxTurns == 25 && decode(#"{"maxTurns":100}"#)?.maxTurns == 100)
    #expect(decode(#"{"maxTurns":0}"#)?.maxTurns == 1 && decode(#"{"maxTurns":-3}"#)?.maxTurns == 1)
    #expect(decode(#"{"maxTurns":9999}"#)?.maxTurns == 500)
    #expect(decode(#"{"maxTurns":"lots","pageContext":false}"#).map { $0.maxTurns == 60 && !$0.pageContext } == true)

    var c = Agent.Config()
    c.maxTurns = 0; #expect(c.maxTurns == 1)
    c.maxTurns = 501; #expect(c.maxTurns == 500)
    #expect(decode(#"{"maxTurns":24,"version":2}"#)?.maxTurns == 24)
    c.maxTurns = 24
    if let data = try? JSONEncoder().encode(c), let back = try? JSONDecoder().decode(Agent.Config.self, from: data) {
        #expect(back.maxTurns == 24)
    } else { Issue.record("round trip 24") }
    c.maxTurns = 120
    if let data = try? JSONEncoder().encode(c), let back = try? JSONDecoder().decode(Agent.Config.self, from: data) {
        #expect(back == c)
    } else { Issue.record("round trip 120") }

    #expect(Agent.budget(local: 60, cloud: nil) == (60, false))
    #expect(Agent.budget(local: 60, cloud: 100) == (100, true) && Agent.budget(local: 300, cloud: 5) == (5, true))
    #expect(Agent.budget(local: 60, cloud: 0) == (60, false) && Agent.budget(local: 60, cloud: 501) == (60, false))
    #expect(Agent.budget(local: 0, cloud: nil) == (1, false))
    let local = Agent.stopNote(turns: 60, cloud: false), org = Agent.stopNote(turns: 100, cloud: true)
    #expect(local.hasPrefix("Stopped after 60 rounds of tool calls") && local.contains("Settings › Agents"))
    #expect(org.hasPrefix("Stopped after 100 rounds") && org.contains("Copper Cloud") && !org.contains("Settings"))
}

@Test @MainActor func sealedHistoryAndBrokenArguments() {
    func call(_ id: String) -> [String: Any] { ["id": id, "type": "function", "function": ["name": "x", "arguments": "{}"]] }
    let dangling: [[String: Any]] = [
        ["role": "user", "content": "q"],
        ["role": "assistant", "tool_calls": [call("a"), call("b")]],
        ["role": "tool", "tool_call_id": "a", "content": "ok"],
        ["role": "user", "content": "next"],
    ]
    let s = Agent.sealed(dangling)
    #expect(s.count == 5 && s[3]["tool_call_id"] as? String == "b" && s[4]["role"] as? String == "user")
    let orphan: [[String: Any]] = [["role": "user", "content": "q"], ["role": "tool", "tool_call_id": "z", "content": "?"]]
    #expect(Agent.sealed(orphan).count == 1)
    let fine: [[String: Any]] = [["role": "assistant", "tool_calls": [call("a")]], ["role": "tool", "tool_call_id": "a", "content": "ok"],
                                 ["role": "user", "content": [["type": "text", "text": "pic"]]]]
    #expect(Agent.sealed(fine).count == 3)
    #expect(Agent.cutOff(["_stop": "length"]) && Agent.cutOff(["_stop": "max_tokens"]))
    #expect(!Agent.cutOff(["_stop": "stop"]) && !Agent.cutOff(["_stop": "tool_use"]) && !Agent.cutOff([:]))
    func args(_ raw: String) -> Result<[String: Any], Agent.Broken> { Agent.arguments(of: ["function": ["name": "x", "arguments": raw]]) }
    if case .success(let o) = args("{\"ops\":[1,2]}") { #expect((o["ops"] as? [Any])?.count == 2) } else { Issue.record("parses object") }
    if case .success(let o) = args("") { #expect(o.isEmpty) } else { Issue.record("empty as {}") }
    if case .failure(.invalid) = args("{\"ops\":[{\"op\":\"add\",\"shape\":{\"type\":\"sti") {} else { Issue.record("refuses truncated") }
    if case .failure(.invalid) = args("[1]") {} else { Issue.record("refuses non-object") }
    let emptiedCall = Agent.emptied(["id": "c", "function": ["name": "canvas_apply", "arguments": "{\"ops\":["]])
    #expect((emptiedCall["function"] as? [String: Any])?["arguments"] as? String == "{}" && emptiedCall["id"] as? String == "c")
    #expect(Agent.Broken.cutOff.forModel.contains("40 ops"))
    if let (n, errors) = Agent.applyErrors("{\"applied\":38,\"ids\":[],\"errors\":[{\"index\":6,\"op\":\"connect\",\"error\":\"`from`: no shape n7\"}]}") {
        #expect(n == 38 && errors == ["op 7 (connect): `from`: no shape n7"])
    } else { Issue.record("applyErrors reads board errors") }
    #expect(Agent.applyErrors("not json") == nil)
    #expect(Agent.announces("Let me do that now:") && !Agent.announces("Done — 100 notes."))
}

@Test @MainActor func interleavedOutsideDriverAndConcurrentDriveCalls() {
    let before = Agent.Item(kind: .tool, text: "before")
    let driver = Agent.Item(kind: .drive, text: "outside")
    let after = Agent.Item(kind: .tool, text: "after")
    #expect(AgentPane.blocks([before, driver, after], busy: false).count == 3)
    var pending = before; pending.running = true
    let interleaved = AgentPane.blocks([pending, driver], busy: true)
    if let first = interleaved.first, case .activity(let group) = first { #expect(group.running) } else { Issue.record("in-flight local tool") }

    let drive = Drive.shared
    let agent = Agent.shared
    agent.clear()
    let tab = Tab(bench: true)
    drive.begin(driver: .jev, goal: "regression", tab: tab)
    let jevID = drive.run?.id
    if let ticket = drive.began(call: "browser_get_text", args: [:], by: .agent("Probe peer"), tab: tab) {
        drive.ended(ticket, error: nil, summary: "Read alongside Jev", tab: tab)
        #expect(agent.run(ticket.run)?.cycles.first?.outcome?.result == "Read alongside Jev")
    } else { Issue.record("concurrent call missing") }
    if let ticket = drive.began(call: "browser_get_text", args: [:], by: .agent("Stopped peer"), tab: tab) {
        drive.stop(ticket.who)
        drive.ended(ticket, error: nil, summary: "Late after Stop", tab: tab)
        #expect(agent.run(ticket.run)?.status == .stopped)
    }
    drive.resume()
    #expect(drive.run?.id == jevID)
    drive.finish(.done, note: "regression")
    if let ticket = drive.began(call: "browser_get_text", args: [:], by: .agent("First"), tab: tab) {
        drive.begin(driver: .agent("Second"), tab: tab)
        drive.ended(ticket, error: nil, summary: "Late result", tab: tab)
        #expect(agent.run(ticket.run)?.cycles.first?.outcome?.result == "Late result")
    }
    drive.finish(.done, note: "regression")
    drive.dismiss()
    agent.clear()
    agent.open = false
    tab.close()
}
