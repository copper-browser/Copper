import Foundation
import Testing
@testable import Search

// Pages asking for the camera and the microphone (Fork/Capture/CaptureChoices.swift):
// requests wait their turn and are never refused for arriving second, one
// answer settles every request it covers, Allow is kept per site and per
// device, "Don't allow" is never written down, and the older per-type keys
// carry their grants over and drop their refusals.

/// Stands in for WebKit's decision handler.
private final class Handle {
    let name: String
    init(_ name: String) { self.name = name }
}

private func names(_ requests: [CaptureQueue<Handle>.Request]) -> [String] { requests.map(\.handle.name) }

private let meet = "meet.google.com"

/// A fresh queue and choices for one scenario.
private func scenario(_ body: (inout CaptureQueue<Handle>, inout CaptureChoices) -> Void) {
    var queue = CaptureQueue<Handle>(), choices = CaptureChoices()
    body(&queue, &choices)
}

private extension CaptureQueue<Handle> {
    @discardableResult
    mutating func add(_ name: String, _ devices: CaptureDevices, site: String = meet, tab: UUID? = nil,
                      in choices: CaptureChoices, keep: Bool = true) -> Settled {
        ask(site: site, devices: devices, tab: tab, handle: Handle(name), choices: choices, keep: keep)
    }
}

@Test func devicesSitesAndTheBarsWordsAreReadExactly() {
    // WebKit capture types map to devices.
    #expect(CaptureDevices(webKitType: 0) == .camera)
    #expect(CaptureDevices(webKitType: 1) == .microphone)
    #expect(CaptureDevices(webKitType: 2) == .both)
    // Anything newer is read as both, never as less.
    #expect(CaptureDevices(webKitType: 7) == .both)
    #expect(CaptureDevices.both.words == "camera and microphone")
    #expect(CaptureDevices(names: ["camera", "microphone", "telepathy"]) == .both)

    // Sites are hosts with their port when given.
    #expect(CaptureChoices.site(host: "Meet.Google.com", port: 0) == meet)
    #expect(CaptureChoices.site(host: "localhost", port: 8123) == "localhost:8123")

    // The bar's words are what an answer is checked against.
    let asked = CaptureQuestion(site: meet, devices: .microphone, tab: nil, settles: 1)
    // Another request from the site joining changes nothing you read.
    #expect(asked.reads(like: CaptureQuestion(site: meet, devices: .microphone, tab: nil, settles: 3)))
    // The page widening its question under the pointer does.
    #expect(!asked.reads(like: CaptureQuestion(site: meet, devices: .both, tab: nil, settles: 1)))
    #expect(!asked.reads(like: CaptureQuestion(site: "zoom.us", devices: .microphone, tab: nil, settles: 1)))
    #expect(!asked.reads(like: CaptureQuestion(site: meet, devices: .microphone, tab: nil, settles: 1, keep: false)))
    #expect(asked.asking(.camera) == CaptureQuestion(site: meet, devices: .camera, tab: nil, settles: 1))
}

@Test("Requests wait their turn, one allow settles every request it covers, a refusal takes only what needs that device or what nobody waits on, every handle comes out exactly once")
func requestsWaitSettleAndAreRefusedExactlyOnce() {
    // A second request waits instead of being refused.
    scenario { queue, choices in
        let first = queue.add("mic", .microphone, in: choices)
        let second = queue.add("camera", .camera, in: choices)
        #expect(first.granted.isEmpty && first.denied.isEmpty && second.granted.isEmpty && second.denied.isEmpty)
        #expect(names(queue.waiting) == ["mic", "camera"])
        // The oldest is asked about first, for what it alone needs.
        #expect(queue.question(choices) == CaptureQuestion(site: meet, devices: .microphone, tab: nil, settles: 1))
    }
    // One allow settles every request for the same site and device.
    scenario { queue, choices in
        let tabA = UUID(), tabB = UUID()
        queue.add("a-mic", .microphone, tab: tabA, in: choices)
        queue.add("b-mic", .microphone, tab: tabB, in: choices)
        queue.add("zoom", .microphone, site: "zoom.us", tab: tabB, in: choices)
        queue.add("a-camera", .camera, tab: tabA, in: choices)
        let question = queue.question(choices)!
        #expect(question.settles == 2)
        let settled = queue.allow(question, choices: &choices)
        #expect(names(settled.granted) == ["a-mic", "b-mic"] && settled.denied.isEmpty)
        // The other site and the other device are still asked about, one at a time.
        #expect(names(queue.waiting) == ["zoom", "a-camera"])
        #expect(choices.covers(meet, .microphone) && !choices.covers(meet, .camera))
    }
    // Allowing both settles the single device requests too.
    scenario { queue, choices in
        queue.add("both", .both, in: choices)
        queue.add("mic", .microphone, in: choices)
        queue.add("camera", .camera, in: choices)
        let question = queue.question(choices)!
        #expect(question.devices == .both && question.settles == 3)
        #expect(names(queue.allow(question, choices: &choices).granted) == ["both", "mic", "camera"])
        #expect(queue.isEmpty)
    }
    // A remembered site is granted without waiting even behind others.
    scenario { queue, choices in
        choices.allow(meet, .microphone)
        queue.add("zoom", .microphone, site: "zoom.us", in: choices)
        #expect(names(queue.add("meet", .microphone, in: choices).granted) == ["meet"])
        #expect(names(queue.waiting) == ["zoom"])
    }
    // A site allowed the microphone is only asked about the camera.
    scenario { queue, choices in
        choices.allow(meet, .microphone)
        queue.add("both", .both, in: choices)
        let question = queue.question(choices)!
        #expect(question.devices == .camera)
        #expect(names(queue.allow(question, choices: &choices).granted) == ["both"])
        #expect(choices.allowed[meet] == .both)
    }
    // Another window's allow settles what it covers.
    scenario { queue, choices in
        queue.add("mic", .microphone, in: choices)
        queue.add("both", .both, in: choices)
        choices.allow(meet, .microphone)
        #expect(names(queue.settle(choices).granted) == ["mic"])
        #expect(names(queue.waiting) == ["both"])
    }

    // Don't allow refuses what needs that device and asks about the rest.
    scenario { queue, choices in
        queue.add("camera", .camera, in: choices)
        queue.add("both", .both, in: choices)
        queue.add("mic", .microphone, in: choices)
        queue.add("zoom", .camera, site: "zoom.us", in: choices)
        let settled = queue.deny(queue.question(choices)!)
        #expect(names(settled.denied) == ["camera", "both"] && settled.granted.isEmpty)
        // The microphone was not what you said no to: it is the next question.
        #expect(names(queue.waiting) == ["mic", "zoom"])
        #expect(queue.question(choices)?.devices == .microphone)
    }
    // Requests nobody waits on leave and are refused.
    scenario { queue, choices in
        let closed = UUID(), open = UUID()
        queue.add("gone", .microphone, tab: closed, in: choices)
        queue.add("here", .microphone, tab: open, in: choices)
        #expect(names(queue.drop { $0.tab == closed }.denied) == ["gone"])
        #expect(names(queue.waiting) == ["here"])
        #expect(names(queue.dropAll().denied) == ["here"])
        #expect(queue.isEmpty)
    }
    // macOS refusing one device costs the call only that device: the page asks for the microphone and has
    // the camera in flight; macOS lets Copper have the microphone but not the camera. Allow lets the
    // microphone in (and keeps it), and refuses only what needs the camera (CaptureDesk.admit).
    scenario { queue, choices in
        queue.add("mic", .microphone, in: choices)
        queue.add("both", .both, in: choices)
        let question = queue.question(choices) { _ in .camera }!
        #expect(question.devices == .both)
        let blocked: CaptureDevices = .camera
        let granted = queue.allow(question.asking(question.devices.subtracting(blocked)), choices: &choices)
        let denied = queue.deny(question.asking(blocked))
        #expect(names(granted.granted) == ["mic"] && names(denied.denied) == ["both"])
        #expect(choices.allowed[meet] == .microphone)
        #expect(queue.isEmpty)
    }

    // Whatever order things happen in, nothing is answered twice or lost.
    scenario { queue, choices in
        var answered: [String] = []
        func take(_ settled: CaptureQueue<Handle>.Settled) { answered += names(settled.granted) + names(settled.denied) }
        let sites = [meet, "zoom.us", "app.slack.com"]
        let devices: [CaptureDevices] = [.microphone, .camera, .both]
        var asked: [String] = []
        for i in 0..<30 {
            let name = "r\(i)"
            asked.append(name)
            take(queue.add(name, devices[(i / 3) % 3], site: sites[i % 3], in: choices))
            if i % 4 == 3, let question = queue.question(choices) {
                take(i % 8 == 3 ? queue.allow(question, choices: &choices) : queue.deny(question))
            }
        }
        while let question = queue.question(choices) { take(queue.deny(question)) }
        #expect(queue.isEmpty)
        #expect(answered.sorted() == asked.sorted())
    }
}

@Test @MainActor func onlyAllowIsKeptAndOlderKeysCarryTheirGrantsOverDropTheirRefusalsAndLeavePageVoiceAlone() {
    // Only allow is kept per site and device, and revoked one device at a time.
    var kept = CaptureChoices()
    kept.allow(meet, .microphone)
    kept.allow("zoom.us", .both)
    kept.allow("example.com", [])
    #expect(kept.encoded == [meet: ["microphone"], "zoom.us": ["microphone", "camera"]])
    let (back, none) = CaptureChoices.load(from: [CaptureChoices.key: kept.encoded])
    #expect(back == kept && none.isEmpty)
    kept.forget(meet)
    #expect(!kept.covers(meet, .microphone))
    var revoked = CaptureChoices()
    revoked.allow("example.com", .both)
    revoked.revoke("example.com", .camera)
    #expect(revoked.covers("example.com", .microphone) && !revoked.covers("example.com", .camera))
    revoked.revoke("example.com", .microphone)
    #expect(revoked.allowed["example.com"] == nil)

    // Older keys carry their grants over and drop their refusals.
    let old: [String: Any] = [
        "capture.meet.google.com|1": true,           // microphone allowed
        "capture.meet.google.com|0": false,          // camera refused — forgotten, asked again
        "capture.zoom.us|2": true,                   // camera and microphone allowed
        "capture.app.slack.com|2": false,            // the permanent silent "no": gone
        "capture.This page|1": true,                 // no site to keep
        "capture.mock": true,                        // not a choice
        "sidebar": true,
    ]
    let (choices, spent) = CaptureChoices.load(from: old)
    #expect(choices.allowed == [meet: .microphone, "zoom.us": .both])
    #expect(!choices.covers(meet, .camera))
    #expect(!choices.covers("app.slack.com", .microphone))
    #expect(spent == ["capture.This page|1", "capture.app.slack.com|2", "capture.meet.google.com|0",
                      "capture.meet.google.com|1", "capture.zoom.us|2"])
    // Older keys join what is already kept.
    let (joined, _) = CaptureChoices.load(from: [CaptureChoices.key: [meet: ["camera"]], "capture.meet.google.com|1": true])
    #expect(joined.allowed[meet] == .both)
    // Page voice (Fork/Voice/PageVoice.swift) keeps its yes or no under `capture.<host>|voice`, beside the old
    // shape: reading the camera and microphone choices never spends it, and never reads it as a device.
    let host = "rgs.apps.exowatt.com"
    #expect(PageVoice.consentKey(host) == "capture.rgs.apps.exowatt.com|voice")
    let (voiced, voiceSpent) = CaptureChoices.load(from: [
        PageVoice.consentKey(host): true,
        PageVoice.consentKey("other.apps.exowatt.com"): false,
        "capture.meet.google.com|1": true,
    ])
    #expect(voiced.allowed == [meet: .microphone])
    #expect(voiceSpent == ["capture.meet.google.com|1"])
    #expect(!voiced.covers(host, .microphone))
}

@Test func whatWebKitHoldsBackIsAskedAboutAtOnceAndARequestNotToBeKeptIsNeverRemembered() {
    // One question covers what the page still has in flight: WebKit passes the microphone request on and
    // holds the camera one back; the page said it asked for both, so both are asked about at once.
    scenario { queue, choices in
        var wants = CaptureWants()
        wants.began(.microphone)
        wants.began(.camera)
        queue.add("mic", .microphone, in: choices)
        let question = queue.question(choices) { _ in wants.devices }!
        #expect(question.devices == .both)
        #expect(names(queue.allow(question, choices: &choices).granted) == ["mic"])
        // The camera request, when WebKit passes it on, is granted on the spot.
        #expect(names(queue.add("camera", .camera, in: choices).granted) == ["camera"])
    }
    // Wants are counted per call.
    var wants = CaptureWants()
    wants.began(.microphone)
    wants.began(.both)
    #expect(wants.devices == .both)
    wants.ended(.both)
    #expect(wants.devices == .microphone)
    wants.ended(.microphone)
    wants.ended(.microphone)   // an extra end never goes below nothing
    #expect(wants.isEmpty)
    wants.began(.camera)
    #expect(wants.devices == .camera)
    // A refusal covers what was held back for a few seconds only.
    let now = Date()
    let refusal = CaptureRefusal(site: meet, devices: .both, until: now.addingTimeInterval(10))
    #expect(refusal.refuses(meet, .camera, at: now))
    #expect(refusal.refuses(meet, .microphone, at: now.addingTimeInterval(9)))
    #expect(!refusal.refuses("zoom.us", .camera, at: now))
    #expect(!refusal.refuses(meet, .camera, at: now.addingTimeInterval(10)))
    #expect(!CaptureRefusal(site: meet, devices: .microphone, until: now.addingTimeInterval(10)).refuses(meet, .camera, at: now))

    // A request not to be kept is always asked and never remembered: a "camera" request the page never made
    // through getUserMedia (a screen share, on WebKit versions that ask that way).
    scenario { queue, choices in
        choices.allow(meet, .camera)
        #expect(queue.add("share", .camera, in: choices, keep: false).granted.isEmpty) // the camera's Allow doesn't let a screen share in
        queue.add("mic", .microphone, in: choices)
        let question = queue.question(choices)!
        #expect(question.keep == false && question.devices == .camera && question.settles == 1)
        var after = CaptureChoices()
        #expect(names(queue.allow(question, choices: &after).granted) == ["share"])
        #expect(after.allowed.isEmpty)   // nothing written down
        #expect(names(queue.waiting) == ["mic"])
        // Refusing one touches only it.
        queue.add("share2", .camera, in: choices, keep: false)
        let next = queue.question(choices)!
        #expect(next.keep)               // the microphone came first
        _ = queue.allow(next, choices: &choices)
        #expect(names(queue.deny(queue.question(choices)!).denied) == ["share2"])
        #expect(queue.isEmpty)
    }
    // Pages with no host are asked about one by one: a file or data: page has no site to tell it from another,
    // so one Allow lets in the page it was asked for, and nothing is remembered.
    scenario { queue, choices in
        let fileA = UUID(), fileB = UUID()
        queue.add("a", .microphone, site: "", tab: fileA, in: choices, keep: false)
        queue.add("b", .microphone, site: "", tab: fileB, in: choices, keep: false)
        let question = queue.question(choices)!
        #expect(question.keep == false && question.settles == 1 && question.tab == fileA)
        #expect(names(queue.allow(question, choices: &choices).granted) == ["a"])
        #expect(choices.allowed.isEmpty)
        #expect(names(queue.waiting) == ["b"])
        // Refusing touches only the page asked about, too.
        queue.add("a2", .microphone, site: "", tab: fileA, in: choices, keep: false)
        #expect(names(queue.deny(queue.question(choices)!).denied) == ["b"])
        #expect(names(queue.waiting) == ["a2"])
    }
    // A question not to be kept answers its own tab's request only: two possible screen shares from one site
    // in two tabs are each their own question.
    scenario { queue, choices in
        let tabA = UUID(), tabB = UUID()
        queue.add("b", .camera, tab: tabB, in: choices, keep: false)
        queue.add("a", .camera, tab: tabA, in: choices, keep: false)
        let question = queue.question(choices)!
        #expect(question.tab == tabB)
        #expect(names(queue.allow(question, choices: &choices).granted) == ["b"])
        #expect(names(queue.waiting) == ["a"])
    }
}

@Test func aPagesOwnMuteAndTheTabOnScreenTakeDevicesBackOnlyWhenSeenOrFree() {
    // A page's own mute is taken on its word its unmute only when seen.
    var own = CaptureOwnMutes(live: .both)
    // The page mutes both, one call after the other; the camera is still
    // live when the microphone's mute is first seen. That is not an unmute.
    own.said(muted: .microphone)
    own.said(muted: .camera)
    own.saw(live: .camera)
    #expect(own.muted == .both)
    own.saw(live: [])
    #expect(own.muted == .both)
    // Live again since last looked at: the page unmuted itself.
    own.saw(live: .microphone)
    #expect(own.muted == .camera)
    // Muted before it ever captured, then it starts: afresh.
    var early = CaptureOwnMutes()
    early.said(muted: .microphone)
    early.saw(live: .microphone)
    #expect(early.muted.isEmpty)
    early.said(muted: .camera)
    early.forget()
    #expect(early.muted.isEmpty)

    // The page on screen takes its devices back on its own only when nobody else captures.
    #expect(CaptureTurn.on(paused: [], othersLive: .microphone) == .nothing)
    #expect(CaptureTurn.on(paused: .microphone, othersLive: []) == .resume)
    #expect(CaptureTurn.on(paused: .microphone, othersLive: .microphone) == .offer)
    // An audio-only call in another tab is never paused because the tab on
    // screen had its camera paused: the bar offers it instead.
    #expect(CaptureTurn.on(paused: .camera, othersLive: .microphone) == .offer)
}
