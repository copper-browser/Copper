import Foundation
import Testing
@testable import Search

// Who hears a page's microphone request (Fork/Capture/PageMicRules.swift):
// WebKit, which pauses every other page's capture when it starts one, or
// Copper's own microphone, which pauses nothing.

private func route(main: Bool = true, audio: Bool = true, video: Bool = false, others: Bool = true, me: Bool = false,
                   macOS: Bool = true, headless: Bool = false) -> PageMicRules.Route {
    PageMicRules.route(mainFrame: main, audio: audio, video: video, othersCapturing: others, selfCapturing: me,
                       macOSAllows: macOS, headless: headless)
}

@Test func onlyASecondPageAskingForSoundAloneGetsCoppersMicrophone() {
    // A second page asking for the microphone gets Copper's own.
    // Meet is on a call in one tab; a transcriber asks for the microphone in another.
    #expect(route() == .copper)

    // With no other page capturing WebKit has its own way.
    #expect(route(others: false) == .webkit)

    // The camera too is WebKit's as before.
    // WebKit would pause the call for the camera anyway; the page keeps its
    // echo cancellation and its device choice.
    #expect(route(video: true) == .webkit)
    #expect(route(audio: false, video: true) == .webkit)
    #expect(route(audio: false) == .webkit)

    // A frame a page already capturing macOS and headless are WebKit's.
    #expect(route(main: false) == .webkit)
    #expect(route(me: true) == .webkit)
    #expect(route(macOS: false) == .webkit)
    #expect(route(headless: true) == .webkit)
}

@Test func theMicrophoneIsFoundNamedAndLetGo() {
    // The chosen microphone is found by the name WebKit gave it.
    let names = ["MacBook Pro Microphone", "AirPods Pro", "Shure MV7"]
    #expect(PageMicRules.device(named: "AirPods Pro", among: names) == "AirPods Pro")
    #expect(PageMicRules.device(named: "shure mv7", among: names) == "Shure MV7")
    #expect(PageMicRules.device(named: "  AirPods Pro ", among: names) == "AirPods Pro")
    // Unknown, empty or not given: the Mac's default input.
    #expect(PageMicRules.device(named: "Studio Display Microphone", among: names) == nil)
    #expect(PageMicRules.device(named: "", among: names) == nil)
    #expect(PageMicRules.device(named: nil, among: names) == nil)

    // The track is named for the device it hears.
    #expect(PageMicRules.label(device: "AirPods Pro", fallback: "MacBook Pro Microphone") == "AirPods Pro")
    #expect(PageMicRules.label(device: nil, fallback: "MacBook Pro Microphone") == "MacBook Pro Microphone")
    #expect(PageMicRules.label(device: nil, fallback: nil) == "Microphone")

    // A page that stops asking for sound lets the microphone go.
    #expect(!PageMicRules.quiet(sinceAsked: 1))
    #expect(PageMicRules.quiet(sinceAsked: PageMicRules.quietSeconds + 1))
}
