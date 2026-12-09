import Foundation
import Testing
@testable import Search

// Settings › Intelligence and Agents: the rules behind the rows, apart
// from any window or network — what Check says for each way a question can
// fail, when its verdict stops counting,
// which tabs a cancelled Claude sign-in closes, and that Copy and Open stay
// in a test world only when one is running.

@MainActor
@Suite("Settings › Intelligence and Agents")
struct SettingsAITests {
    private func setup() -> IntelligenceCheck.Setup {
        var keys = Intelligence.Keys()
        keys.jevKey = "ts-one"
        keys.routerKey = "sk-one"
        keys.routerURL = "https://gateway.example"
        keys.lane = .key
        return IntelligenceCheck.Setup(keys: keys, model: "sonnet", account: "")
    }

    @Test func checkWordsNameTheNextStepAndNeverEchoTheRawBody() throws {
        do { // networkFailuresNameTheNextStep
            let offline = IntelligenceCheck.network(URLError(.notConnectedToInternet), "Jev", waited: 4)
            #expect(offline == "This Mac is offline — Jev wasn't asked. Try again once you're connected.")
            let slow = IntelligenceCheck.network(URLError(.timedOut), "The gateway", waited: 15)
            #expect(slow == "The gateway didn't answer in 15 seconds. Try again; if it keeps happening, check the address.")
            let lost = IntelligenceCheck.network(URLError(.cannotFindHost), "The gateway", waited: 15)
            #expect(lost == "The gateway couldn't be found at that address — check it, or your network.")
            let refused = IntelligenceCheck.network(URLError(.cannotConnectToHost), "The gateway", waited: 15)
            #expect(refused == "Nothing answered at the gateway's address — check it.")
            let tls = IntelligenceCheck.network(URLError(.serverCertificateUntrusted), "Jev", waited: 4)
            #expect(tls == "Jev's address has a certificate this Mac doesn't trust.")
            #expect(IntelligenceCheck.network(Router.Failure(detail: "x"), "Jev", waited: 4) == nil)
        }

        do { // noStrayPeriodAfterTheScheme
            let words = try #require(IntelligenceCheck.network(URLError(.unsupportedURL), "The gateway", waited: 15))
            #expect(words.hasSuffix("https://"))
            #expect(!words.contains("https://."))
        }

        do { // jevFailures
            let refused = IntelligenceCheck.jevFailure(Jev.Failure(kind: "http_401", detail: "{\"error\":\"bad key\"}"))
            #expect(refused.refused && !refused.ok)
            #expect(refused.text == "Jev turned the key away — paste a new one below.")
            #expect(IntelligenceCheck.jevFailure(Jev.Failure(kind: "http_402", detail: "")).refused)
            let busy = IntelligenceCheck.jevFailure(Jev.Failure(kind: "http_429", detail: ""))
            #expect(!busy.refused && busy.text.contains("try again in a minute"))
            #expect(IntelligenceCheck.jevFailure(Jev.Failure(kind: "http_503", detail: "")).text == "Jev is having trouble on its side (503). Try again later.")
            #expect(IntelligenceCheck.jevFailure(Jev.Failure(kind: "bad_endpoint", detail: "")).text == "Jev's address isn't a web address.")
            // Never the raw body.
            #expect(!refused.text.contains("{"))
        }

        do { // gatewayFailures
            let refused = IntelligenceCheck.gatewayFailure(Router.Failure(detail: "router 401: {\"error\":…}", status: 401), model: "opus")
            #expect(refused.refused && refused.lane == "router")
            #expect(refused.text == "The gateway turned the key away — paste a new one above.")
            // An unknown model is named, whether the gateway says 400 or 404.
            for status in [400, 404] {
                let unknown = IntelligenceCheck.gatewayFailure(Router.Failure(detail: "Invalid model name passed", status: status), model: "no-such-model")
                #expect(unknown.text == "The gateway has no model called “no-such-model” — check Model names.")
                #expect(!unknown.refused)
            }
            let missing = IntelligenceCheck.gatewayFailure(Router.Failure(detail: "not found", status: 404), model: "opus")
            #expect(missing.text == "Nothing at that address answers like a gateway — check the address.")
            let other = IntelligenceCheck.gatewayFailure(Router.Failure(detail: "bad request", status: 400), model: "opus")
            #expect(other.text == "The gateway answered with an error (400).")
            #expect(IntelligenceCheck.gatewayFailure(Router.Failure(detail: "", status: 502), model: "opus").text.contains("(502)"))
            #expect(IntelligenceCheck.gatewayFailure(Router.Failure(detail: "garbled"), model: "opus").text == "The gateway's answer didn't make sense — is that the right address?")
        }

        do { // claudeFailures
            let out = IntelligenceCheck.claudeFailure(Claude.Failure(status: 401, text: "unauthorized"))
            #expect(out.refused && out.text == "Claude signed this Mac out — sign in again above.")
            #expect(IntelligenceCheck.claudeFailure(Claude.Failure(status: 429, text: "")).text == "Your Claude plan's limit is reached for now — try again later.")
            #expect(IntelligenceCheck.claudeFailure(ClaudeAccount.Failure(text: "Not signed in to Claude — Settings › Intelligence › Model access")).text == "Not signed in to Claude — Sign in above.")
        }

        do { // durations
            #expect(IntelligenceCheck.duration(361.4) == "361 ms")
            #expect(IntelligenceCheck.duration(1830) == "1.8 s")
        }
    }

    @Test func aVerdictHoldsForTheSameSetupOnly() {
        do { // holdsForTheSameSetupOnly
            let asked = setup()
            #expect(IntelligenceCheck.holds(asked.whole, now: asked))
            #expect(!IntelligenceCheck.holds(nil, now: asked))
        }

        do { // changingTheLaneTheModelOrAKeyEndsIt
            let asked = setup()
            var lane = asked
            lane.keys.lane = .claude
            #expect(!IntelligenceCheck.holds(asked.whole, now: lane))
            var model = asked
            model.model = "opus"
            #expect(!IntelligenceCheck.holds(asked.whole, now: model))
            var jev = asked
            jev.keys.jevKey = "ts-two"
            #expect(!IntelligenceCheck.holds(asked.whole, now: jev))
            var router = asked
            router.keys.routerKey = "sk-two"
            #expect(!IntelligenceCheck.holds(asked.whole, now: router))
            var address = asked
            address.keys.routerURL = "https://other.example"
            #expect(!IntelligenceCheck.holds(asked.whole, now: address))
            // Signing in to another account matters only on the account lane.
            var account = asked
            account.account = "someone@example.com#2"
            #expect(IntelligenceCheck.holds(asked.whole, now: account))
            var claude = asked
            claude.keys.lane = .claude
            var claudeAgain = claude
            claudeAgain.account = "someone@example.com#2"
            #expect(!IntelligenceCheck.holds(claude.whole, now: claudeAgain))
        }

        do { // somethingElseLeavesItStanding
            let asked = setup()
            var other = asked
            other.keys.textModel = "haiku"
            #expect(IntelligenceCheck.holds(asked.whole, now: other))
        }

        do { // aRefusalFollowsItsOwnKey
            let asked = setup()
            var router = asked
            router.keys.routerKey = "sk-two"
            #expect(router.key("jev") == asked.key("jev"))
            #expect(router.key("router") != asked.key("router"))
            var model = asked
            model.model = "opus"
            #expect(model.key("router") == asked.key("router"))
        }
    }

    @Test func aCancelledClaudeSignInClosesOnlyTabsStillSigningInAndWebAddressesAreChecked() {
        do { // closesOnlyTabsStillSigningIn
            #expect(ClaudeAccount.isSignInHost("claude.ai"))
            #expect(ClaudeAccount.isSignInHost("CLAUDE.AI"))
            #expect(ClaudeAccount.isSignInHost("platform.claude.com"))
            #expect(ClaudeAccount.isSignInHost("console.anthropic.com"))
            #expect(ClaudeAccount.isSignInHost("localhost"))
            #expect(ClaudeAccount.isSignInHost(nil))
            #expect(!ClaudeAccount.isSignInHost("example.com"))
            #expect(!ClaudeAccount.isSignInHost("notclaude.ai"))
        }

        do { // webAddresses
            #expect(IntelligencePage.isWebAddress("https://gateway.example"))
            #expect(IntelligencePage.isWebAddress(" http://127.0.0.1:4000 "))
            #expect(!IntelligencePage.isWebAddress("gateway.example"))
            #expect(!IntelligencePage.isWebAddress("ftp://gateway.example"))
            #expect(!IntelligencePage.isWebAddress(""))
        }
    }

    @Test func copyAndOpenStayInATestWorldOnlyWhenOneIsRunning() {
        do { // offOutsideAProbe
            #expect(!SettingsActions.seams(world: nil, bench: true))
            #expect(!SettingsActions.seams(world: nil, bench: false))
            #expect(!SettingsActions.seams(world: "", bench: true))
            #expect(!SettingsActions.seams(world: "cux-ai", bench: false))
            #expect(SettingsActions.seams(world: "cux-ai", bench: true))
        }
    }

    @Test func aLocalJevKeySwitchesBackAndFallbackKeysIgnoreDuplicates() {
        do { // localJevKeyResetsCloudEndpointAndModel
            let cloud = CloudProvided(
                jev: .init(
                    key: "custom-cloud-key",
                    endpoint: "https://custom.example/v1/systemone",
                    model: "custom-latest",
                    fallbackKey: "ts-backup-key",
                    fallbackEndpoint: "https://api.typesafe.ai/v1/systemone",
                    fallbackModel: "jev-latest"
                )
            )
            // Default local keys adopt cloud's endpoint, model, and fallback.
            let cloudMerged = Intelligence.merge(local: Intelligence.Keys(), cloud: cloud)
            #expect(cloudMerged.keys.jevKey == "custom-cloud-key")
            #expect(cloudMerged.keys.jevEndpoint == "https://custom.example/v1/systemone")
            #expect(cloudMerged.keys.jevModel == "custom-latest")
            #expect(cloudMerged.keys.jevFallbackKey == "ts-backup-key")
            #expect(cloudMerged.keys.fallbackJevKeys?.jevKey == "ts-backup-key")
            #expect(cloudMerged.keys.fallbackJevKeys?.jevEndpoint == "https://api.typesafe.ai/v1/systemone")
            #expect(cloudMerged.keys.fallbackJevKeys?.jevModel == "jev-latest")

            // Pasting a local key switches back cleanly: both endpoint and model
            // revert to defaults instead of sending the cloud's custom model to
            // the default endpoint.
            var local = Intelligence.Keys()
            local.jevKey = "ts-my-own-key"
            let switched = Intelligence.merge(local: local, cloud: cloud)
            #expect(switched.keys.jevKey == "ts-my-own-key")
            #expect(switched.keys.jevEndpoint == Intelligence.Keys().jevEndpoint)
            #expect(switched.keys.jevModel == Intelligence.Keys().jevModel)
            #expect(switched.sources["jevKey"] == "local")
            #expect(switched.sources["jevEndpoint"] == "default")
            #expect(switched.sources["jevModel"] == "default")
            #expect(switched.keys.fallbackJevKeys == nil)
        }

        do { // fallbackKeysIgnoreIdenticalEndpointAndKey
            var keys = Intelligence.Keys()
            keys.jevKey = "same-key"
            keys.jevEndpoint = "https://api.typesafe.ai/v1/systemone"
            keys.jevFallbackKey = "same-key"
            keys.jevFallbackEndpoint = "https://api.typesafe.ai/v1/systemone/"
            #expect(keys.fallbackJevKeys == nil)
        }
    }

    @Test func cloudProvidedParsesFallbackAndFallbackFollowsTransientErrors() throws {
        do { // cloudProvidedParsesNestedAndFlatFallback
            let nested = try #require(CloudProvided.parse(Data(#"""
            {
              "jev": {
                "key": "primary-key",
                "endpoint": "https://primary.example/v1/systemone",
                "model": "primary-model",
                "fallback": {
                  "key": "backup-key",
                  "endpoint": "https://backup.example/v1/systemone",
                  "model": "backup-model"
                }
              }
            }
            """#.utf8)))
            #expect(nested.jev?.fallbackKey == "backup-key")
            #expect(nested.jev?.fallbackEndpoint == "https://backup.example/v1/systemone")
            #expect(nested.jev?.fallbackModel == "backup-model")

            let flat = try #require(CloudProvided.parse(Data(#"""
            {
              "jev": {
                "key": "primary-key",
                "fallback_key": "backup-flat-key",
                "fallback_endpoint": "https://backup-flat.example/v1/systemone",
                "fallback_model": "backup-flat-model"
              }
            }
            """#.utf8)))
            #expect(flat.jev?.fallbackKey == "backup-flat-key")
            #expect(flat.jev?.fallbackEndpoint == "https://backup-flat.example/v1/systemone")
            #expect(flat.jev?.fallbackModel == "backup-flat-model")
        }

        do { // shouldFallbackMatchesTransientAndUnreachableErrors
            #expect(Jev.shouldFallback(URLError(.cannotConnectToHost)))
            #expect(Jev.shouldFallback(URLError(.timedOut)))
            #expect(Jev.shouldFallback(Jev.Failure(kind: "http_502", detail: "bad gateway")))
            #expect(Jev.shouldFallback(Jev.Failure(kind: "http_503", detail: "unavailable")))
            #expect(Jev.shouldFallback(Jev.Failure(kind: "http_429", detail: "rate limit")))
            #expect(Jev.shouldFallback(Jev.Failure(kind: "transport", detail: "")))
            #expect(!Jev.shouldFallback(Jev.Failure(kind: "not_configured", detail: "")))
            #expect(!Jev.shouldFallback(Jev.Failure(kind: "http_400", detail: "bad request")))
        }
    }
}
