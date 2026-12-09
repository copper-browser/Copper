import Foundation
import Testing
@testable import Search

// Page voice (Fork/Voice/PageVoice.swift, docs/voice.md › On web pages): which
// sites may ask, and how a final's words get their times. Pure rules; no
// page, no model.

@Suite struct PageVoiceTests {
    @Test @MainActor func onlyListedHostsMayAsk() {
        let sites = PageVoice.defaultSites
        #expect(PageVoice.allows(host: "rgs.apps.exowatt.com", sites: sites))
        #expect(PageVoice.allows(host: "RGS.Apps.Exowatt.com", sites: sites))
        #expect(PageVoice.allows(host: "apps.exowatt.com", sites: sites))
        #expect(!PageVoice.allows(host: "evilapps.exowatt.com", sites: sites))
        #expect(!PageVoice.allows(host: "rgs.apps.exowatt.com.evil.com", sites: sites))
        #expect(!PageVoice.allows(host: "exowatt.com", sites: sites))
        #expect(!PageVoice.allows(host: "", sites: sites))
        #expect(PageVoice.allows(host: "127.0.0.1", sites: ["127.0.0.1"]))
        #expect(!PageVoice.allows(host: "127.0.0.1", sites: []))
    }

    @Test func httpsOnlyButThisMacAndAStoppingSessionWaitsOnTheModel() {
        // HTTPS only but this Mac.
        #expect(PageVoice.secure(scheme: "https", host: "rgs.apps.exowatt.com"))
        #expect(!PageVoice.secure(scheme: "http", host: "rgs.apps.exowatt.com"))
        #expect(PageVoice.secure(scheme: "http", host: "localhost"))
        #expect(PageVoice.secure(scheme: "http", host: "127.0.0.1"))
        #expect(!PageVoice.secure(scheme: "file", host: ""))

        // A stopping session waits on the model.
        // A page that went quiet is let go after 30 s; one that asked to stop
        // is waiting on a cold model (finals still to come) and gets 180 s.
        #expect(!PageVoice.abandoned(idle: 29, stopping: false))
        #expect(PageVoice.abandoned(idle: 31, stopping: false))
        #expect(!PageVoice.abandoned(idle: 90, stopping: true))
        #expect(PageVoice.abandoned(idle: 181, stopping: true))
    }

    @Test func wordTimingsAgreeWithTheFinalAndSpreadOverThePhrase() {
        // Word timings must agree with the final.
        #expect(PageVoice.agrees(5, "one two three four five"))
        #expect(PageVoice.agrees(4, "one two three four five"))
        #expect(!PageVoice.agrees(2, "one two three four five"))
        #expect(!PageVoice.agrees(0, "one"))

        // Spread words cover the phrase.
        let words = PageVoice.spread("Hello there, Kevin.", from: 10, to: 12.7)
        #expect(words.count == 3)
        #expect(words.first?["start"] as? Double == 10)
        #expect(words.last?["end"] as? Double == 12)
        #expect(words.allSatisfy { $0["approx"] as? Bool == true })
        #expect(PageVoice.spread("  ", from: 0, to: 1).isEmpty)
    }
}
