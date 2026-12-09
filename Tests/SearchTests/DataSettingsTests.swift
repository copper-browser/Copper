import Foundation
import Testing
@testable import Search

// Settings › Copper Cloud, Updates and About: the pure rules behind what
// those pages say and do (Passwords CSV lives in PasswordCSVTests). Nothing
// here touches the keychain, the network or a real file outside a temporary
// folder.

@Test func cloudSyncStatusAndLinkCodeAreReportedHonestly() {
    do { // cloudSaysOfflineWhenAPassFailedEvenIfALaterStepHadNothingToSend
        // Server down: the pull failed, the history push had nothing to send.
        let down = CloudSync.settled(signedIn: true, failure: "offline", answered: false, before: .idle)
        #expect(down.state == .offline)
        #expect(down.stamp == false)
        #expect(down.state.text == "Can't reach the cloud — will retry")
        // Nothing went out at all: the status stays what it was, no new "last synced".
        let quiet = CloudSync.settled(signedIn: true, failure: nil, answered: false, before: .offline)
        #expect(quiet.state == .offline)
        #expect(quiet.stamp == false)
        // The server answered and nothing failed: up to date, stamped.
        let good = CloudSync.settled(signedIn: true, failure: nil, answered: true, before: .offline)
        #expect(good.state == .idle)
        #expect(good.stamp == true)
        #expect(CloudSync.settled(signedIn: true, failure: "Changed elsewhere first", answered: true, before: .idle).state == .error("Changed elsewhere first"))
        #expect(CloudSync.settled(signedIn: false, failure: "offline", answered: false, before: .idle).state == .idle)
        #expect(CloudSync.settled(signedIn: true, failure: nil, answered: false, before: .syncing).state == .idle)
    }

    do { // aLinkCodeWithoutItsFingerprintIsCalledIncomplete
        let untrusted = URLError(.serverCertificateUntrusted)
        #expect(Cloud.lacksFingerprint(untrusted, pinned: false, https: true))
        #expect(Cloud.lacksFingerprint(URLError(.serverCertificateHasUnknownRoot), pinned: false, https: true))
        #expect(!Cloud.lacksFingerprint(untrusted, pinned: true, https: true))
        #expect(!Cloud.lacksFingerprint(untrusted, pinned: false, https: false))
        #expect(!Cloud.lacksFingerprint(URLError(.cannotConnectToHost), pinned: false, https: true))
        #expect(!Cloud.lacksFingerprint(URLError(.serverCertificateHasBadDate), pinned: false, https: true))
        #expect(Cloud.incompleteLinkCode.hasPrefix("This link code is incomplete"))
    }
}

@Test func updatesStageOnlyTheSameReleaseAndHomebrewIsOnlyTheCasksInstall() {
    do { // aReCutReleaseUnderTheSameVersionIsNotTheStagedOne
        let sha = String(repeating: "a", count: 64)
        let other = String(repeating: "b", count: 64)
        let staged = Updates.Staged(version: "1.0.99", path: "/tmp/x", sha256: sha, at: Date())
        func latest(_ version: String, _ sum: String?) -> Updates.Latest {
            Updates.Latest(version: version, releaseId: "r", commit: "c", publishedAt: "", sha256: sum, archiveUrl: nil, notes: nil)
        }
        #expect(Updates.stagedMatches(staged, latest("1.0.99", sha)))
        #expect(Updates.stagedMatches(staged, latest("1.0.99", sha.uppercased())))
        #expect(!Updates.stagedMatches(staged, latest("1.0.99", other)))
        #expect(!Updates.stagedMatches(staged, latest("1.0.100", sha)))
        #expect(Updates.stagedMatches(staged, latest("1.0.99", nil)))
    }

    do { // homebrewIsOnlyTheCasksOwnInstall
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(Updates.caskPlace(URL(fileURLWithPath: "/Applications/Copper.app"), home: home))
        #expect(Updates.caskPlace(URL(fileURLWithPath: "/Users/someone/Applications/Copper.app"), home: home))
        #expect(!Updates.caskPlace(URL(fileURLWithPath: "/Users/someone/src/copper/build/Copper.app"), home: home))
    }
}

@Test func probeSeamsAreOffOutsideATestWorld() {
    do { // probeSeamsAreOffOutsideATestWorld
        // The file keychain: only a test run, in a named world, with the bench on, that asked.
        #expect(!ProbeKeychain.decide(testing: false, world: nil, bench: true, asked: "file"))
        #expect(!ProbeKeychain.decide(testing: false, world: "w", bench: true, asked: "file"))
        #expect(!ProbeKeychain.decide(testing: true, world: "w", bench: false, asked: "file"))
        #expect(!ProbeKeychain.decide(testing: true, world: "w", bench: true, asked: nil))
        #expect(!ProbeKeychain.decide(testing: true, world: "", bench: true, asked: "file"))
        #expect(ProbeKeychain.decide(testing: true, world: "w", bench: true, asked: "FILE"))
        // The update log: the real one for the browser somebody uses, the world's own otherwise.
        let folder = URL(fileURLWithPath: "/tmp/Copper (w)")
        let home = URL(fileURLWithPath: "/Users/someone")
        #expect(Updates.logFile(world: nil, folder: folder, home: home).path == "/Users/someone/Library/Logs/Copper/update.log")
        #expect(Updates.logFile(world: "w", folder: folder, home: home).path == "/tmp/Copper (w)/update.log")
    }
}
