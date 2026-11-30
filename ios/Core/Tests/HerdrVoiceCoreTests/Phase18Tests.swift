import XCTest
@testable import HerdrVoiceCore

/// silence in words, and a stop that is easier to say. No audio, no network.
final class Phase18Tests: XCTestCase {

    // MARK: silence in words

    /// Runs the watch the way the app does, one check per interval, with `says(t)` giving what the speech model made of the five
    /// seconds ending at `t` (nil = a stretch that is near silent, "FAIL" = the check failed). Returns when the recording ended
    /// and why, or nil when it was still going at `until`.
    private func run(seconds: Int, until: Double, says: (Double) -> String?) -> (at: Double, why: RecordingTimeout)? {
        var w = SilenceWatch()
        var t = 0.0
        while t < until {
            t += 0.25
            if w.checkIsDue(elapsed: t) {
                w.started(at: t)
                let check: SilenceCheck
                switch says(t) {
                case nil: check = .skippedSilent
                case "FAIL": check = .failed
                case let text?: check = SilenceCheck.from(text: text)
                }
                w.record(check, at: t)
            }
            if let due = SilenceRule.due(w, elapsed: t, seconds: seconds) { return (t, due) }
        }
        return nil
    }

    func testNoiseThatGivesNoWordsEndsTheRecording() {
        // children playing: loud enough to be transcribed, and the model makes nothing of it
        let r = run(seconds: 20, until: 120) { _ in "" }
        XCTAssertEqual(r?.why, .silence)
        XCTAssertEqual(r?.at ?? 0, 20, accuracy: 0.3, "counted from the tone when no check had words")
    }

    func testNoiseThatGivesAPhantomPhraseEndsIt() {
        for phantom in ["Thank you.", "you", "Thanks for watching!", "um", "Mm-hmm."] {
            let r = run(seconds: 10, until: 60) { _ in phantom }
            XCTAssertEqual(r?.why, .silence, phantom)
            XCTAssertEqual(r?.at ?? 0, 10, accuracy: 0.3, phantom)
        }
    }

    func testAQuietStretchIsNotTranscribedAndHasNoWords() {
        let r = run(seconds: 10, until: 60) { _ in nil }
        XCTAssertEqual(r?.why, .silence)
        XCTAssertEqual(SilenceCheck.skippedSilent.hasWords, false)
    }

    func testWordsEveryFewSecondsKeepItOpen() {
        // somebody says a sentence every 6 seconds; the checks in between hear it for five seconds after it
        let r = run(seconds: 10, until: 200) { t in (t.truncatingRemainder(dividingBy: 6) < 5) ? "run the tests" : "" }
        XCTAssertNil(r, "the recording is still open")
    }

    func testTheCountRunsFromTheEndOfTheLastCheckThatHadWords() {
        // words only in the check at 5.0 s; then nothing
        let r = run(seconds: 10, until: 60) { t in abs(t - 5.0) < 0.01 ? "hello there" : "" }
        XCTAssertEqual(r?.why, .silence)
        XCTAssertEqual(r?.at ?? 0, 15, accuracy: 0.3, "10 s after the check that had words ended")
    }

    func testAFailingCheckCountsAsNoWords() {
        let r = run(seconds: 10, until: 60) { _ in "FAIL" }
        XCTAssertEqual(r?.why, .silence)
        var w = SilenceWatch()
        w.record(.failed, at: 5)
        XCTAssertFalse(w.spoke)
        XCTAssertEqual(w.checks, 1)
        XCTAssertEqual(w.checksWithWords, 0)
    }

    func testAFailingCheckAfterWordsDoesNotErasethem() {
        var w = SilenceWatch()
        w.record(.transcribed(words: 3), at: 5)
        w.record(.failed, at: 7.5)
        XCTAssertEqual(w.silentFor(12), 7, accuracy: 0.001)
        XCTAssertTrue(w.spoke)
    }

    func testNeverAndTheDefaultAndTheChoices() {
        XCTAssertNil(run(seconds: 0, until: 250) { _ in "" }, "never: no end by silence")
        XCTAssertEqual(run(seconds: 7, until: 60) { _ in "" }?.at ?? 0, 20, accuracy: 0.3, "a value that is not a choice counts as twenty")
        XCTAssertEqual(SilenceRule.choices, [10, 20, 30, 60, 0])
        XCTAssertEqual(SilenceRule.defaultSeconds, 20)
        XCTAssertEqual(run(seconds: 60, until: 120) { _ in "" }?.at ?? 0, 60, accuracy: 0.3)
    }

    func testTheCapOfFiveMinutesHoldsWhateverTheSettingSays() {
        XCTAssertEqual(run(seconds: 0, until: 400) { _ in "talking all the time" }?.why, .tooLong)
        let r = run(seconds: 20, until: 400) { _ in "talking all the time" }
        XCTAssertEqual(r?.why, .tooLong)
        XCTAssertEqual(r?.at ?? 0, 300, accuracy: 0.3)
    }

    func testTheChecksFallEveryTwoAndAHalfSecondsAndLookAtFiveSeconds() {
        var w = SilenceWatch()
        XCTAssertFalse(w.checkIsDue(elapsed: 2.4))
        XCTAssertTrue(w.checkIsDue(elapsed: 2.5))
        w.started(at: 2.5)
        XCTAssertFalse(w.checkIsDue(elapsed: 4.9))
        XCTAssertTrue(w.checkIsDue(elapsed: 5.0))
        w.started(at: 9.0)   // a slow check: the next is one interval after it, never a burst
        XCTAssertFalse(w.checkIsDue(elapsed: 11.0))
        XCTAssertTrue(w.checkIsDue(elapsed: 11.5))
        XCTAssertEqual(SilenceWatch.windowRange(total: 1000), 0..<1000)
        XCTAssertEqual(SilenceWatch.windowRange(total: 200_000), 120_000..<200_000)
        XCTAssertEqual(SilenceWatch.windowSamples, 80_000)
    }

    func testAnEmptyWordIsClassifiedByTheFinishedMessageRules() {
        XCTAssertEqual(SilenceCheck.from(text: "  "), .transcribed(words: 0))
        XCTAssertEqual(SilenceCheck.from(text: "um uh"), .transcribed(words: 0), "only filler")
        XCTAssertEqual(SilenceCheck.from(text: "Thank you."), .transcribed(words: 0), "a phantom phrase")
        XCTAssertEqual(SilenceCheck.from(text: "um run the tests"), .transcribed(words: 3))
        XCTAssertEqual(SilenceCheck.from(text: "no"), .transcribed(words: 1), "\"no\" is a word")
        XCTAssertTrue(SilenceCheck.transcribed(words: 1).hasWords)
        XCTAssertFalse(SilenceCheck.transcribed(words: 0).hasWords)
    }

    func testTheLogNamesHoldNoWords() {
        for c in [SilenceCheck.skippedSilent, .transcribed(words: 4), .failed] { XCTAssertFalse(c.logName.contains("4")) }
    }

    func testASlowOrFailingCheckGivesUpAndAFastOneAnswers() async {
        let fast = await runWithin(seconds: 1) { "words" }
        XCTAssertEqual(fast, "words")
        let t0 = Date()
        let slow = await runWithin(seconds: 0.2) { () async throws -> String in try await Task.sleep(nanoseconds: 3_000_000_000); return "late" }
        XCTAssertNil(slow)
        XCTAssertLessThan(Date().timeIntervalSince(t0), 1.5, "did not wait for the slow one")
        struct Boom: Error {}
        let bad = await runWithin(seconds: 1) { () async throws -> String in throw Boom() }
        XCTAssertNil(bad)
    }

    // MARK: the stop phrase, matched more loosely

    func testNearMissesNowStop() {
        for ok in ["Sierra Tangle", "Sierra Tangos", "sierra, tangle.", "Sierra Tangoh", "Serra Tangle", "Sierra Tanga", "Sierra Tingo", "Sierra Tango"] {
            XCTAssertTrue(StopPhrase.matches(ok, phrase: "Sierra Tango"), ok)
        }
    }

    func testMessagesThatMustNotStop() {
        for no in ["Sierra", "Tango", "Tangle", "Sierra Tango Foxtrot", "stop sierra tango", "Sierra Leone", "Tierra Tango", "the Sierra Tango project",
                   "Sierra and Tango", "stop", "", "   ", "Sierra Tango Sierra Tango", "Sierra Tangled Up", "go home", "thank you", "run it", "okay sure",
                   "Oscar Kilo", "oskar keelow", "Oscar Kilo.", "yes please", "no thanks", "Sierra Tangerine"] {
            XCTAssertFalse(StopPhrase.matches(no, phrase: "Sierra Tango", yes: nil), "\"\(no)\"")
        }
    }

    func testAMessageThatIsTheYesPhraseIsAYesAndNeverAStop() {
        // the person's phrase for yes is near the stop phrase: the yes wins
        XCTAssertFalse(StopPhrase.matches("Sierra Tangle", phrase: "Sierra Tango", yes: "Sierra Tangle"))
        XCTAssertFalse(StopPhrase.matches("sierra tangle.", phrase: "Sierra Tango", yes: "Sierra Tangle"))
        XCTAssertFalse(StopPhrase.matches("Sierra Tangel", phrase: "Sierra Tango", yes: "Sierra Tangle"), "the yes phrase by sound")
        XCTAssertFalse(StopPhrase.matches("Oscar Keelow", phrase: "Sierra Tango", yes: nil))
        XCTAssertTrue(StopPhrase.matches("Sierra Tango", phrase: "Sierra Tango", yes: "Oscar Kilo"))
    }

    func testTheLooserRuleNeverTakesAWordOfThePhraseForYes() {
        // a yes phrase whose second word is one sound from "tango" but is not refused as a conflict by being spelt the same
        XCTAssertFalse(StopPhrase.wordMatches(heard: "tangle", wanted: "tango", yesWords: ["tangle"]))
        XCTAssertFalse(StopPhrase.wordMatches(heard: "tangel", wanted: "tango", yesWords: ["tangle"]), "same sound key as a yes word")
        XCTAssertTrue(StopPhrase.wordMatches(heard: "tangle", wanted: "tango", yesWords: ["kilo"]))
    }

    func testTheWordRuleItself() {
        // a wanted key of two letters is only taken when spelt or sounding the same, never one apart
        XCTAssertTrue(StopPhrase.wordMatches(heard: "serra", wanted: "sierra", yesWords: []))
        XCTAssertFalse(StopPhrase.wordMatches(heard: "tierra", wanted: "sierra", yesWords: []))
        XCTAssertFalse(StopPhrase.wordMatches(heard: "star", wanted: "sierra", yesWords: []))
        // three letters or more: one added, one left out, one changed
        XCTAssertTrue(StopPhrase.wordMatches(heard: "tangle", wanted: "tango", yesWords: []))
        XCTAssertTrue(StopPhrase.wordMatches(heard: "tangos", wanted: "tango", yesWords: []))
        XCTAssertTrue(StopPhrase.wordMatches(heard: "tano", wanted: "tango", yesWords: []))
        XCTAssertTrue(StopPhrase.wordMatches(heard: "mango", wanted: "tango", yesWords: []))
        XCTAssertFalse(StopPhrase.wordMatches(heard: "tangled", wanted: "tango", yesWords: []), "two sounds off")
        XCTAssertFalse(StopPhrase.wordMatches(heard: "tinsel", wanted: "tango", yesWords: []))
        XCTAssertTrue(StopPhrase.oneApart("tngl", "tng"))
        XCTAssertTrue(StopPhrase.oneApart("tng", "tngl"))
        XCTAssertTrue(StopPhrase.oneApart("tng", "ng"))
        XCTAssertTrue(StopPhrase.oneApart("tng", "tmg"))
        XCTAssertFalse(StopPhrase.oneApart("tng", "tng"))
        XCTAssertFalse(StopPhrase.oneApart("tng", "tlgs"))
        XCTAssertFalse(StopPhrase.oneApart("", "tng"))
        XCTAssertTrue(StopPhrase.oneApart("", "t"))
    }

    func testTheTwoPhrasesMayNotMeetByTheLooserRuleEither() {
        XCTAssertNil(StopPhrase.conflict(yes: nil, stop: nil), "the two defaults live together")
        XCTAssertEqual(StopPhrase.conflict(yes: "Victor Tangle", stop: nil), .sharedWord("tango"), "a yes word the looser rule would take")
        XCTAssertEqual(StopPhrase.conflict(yes: "Victor Tangos", stop: nil), .sharedWord("tango"))
        XCTAssertNil(StopPhrase.conflict(yes: "Victor Delta", stop: "Quebec Zulu"))
        XCTAssertNil(StopPhrase.inUse(stop: nil, yes: "Victor Tangle"), "inactive, not silently active")
        // the exact rules of before still hold
        XCTAssertEqual(StopPhrase.conflict(yes: "tango yankee", stop: nil), .sharedWord("tango"))
        XCTAssertEqual(StopPhrase.conflict(yes: nil, stop: "Kilo Papa"), .sharedWord("kilo"))
    }

    func testTheLooserRuleIsOnlyForTheStopPhraseNotTheYes() {
        // the phrase for yes keeps exactly its sound rule: a word off by one sound is not a yes
        XCTAssertFalse(VoiceGuard.soundsLikePhrase("Oscar Kilos", phrase: "Oscar Kilo"))
        XCTAssertEqual(VoiceGuard.normaliseKeyword("Oscar Kilos"), "Oscar Kilos")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("Oscar Keelow"), "Oscar Kilo")
    }

    func testTheWholePathStopsOnANearMissAndNeverOnAYes() {
        let samples: [Float] = (0..<16000).map { 0.1 * sinf(Float($0) * 0.05) }
        func outcome(_ t: String) -> VoiceMessageOutcome {
            VoiceMessageOutcome(heard: t, samples: samples, guardOn: true, phrase: nil, stopPhrase: "Sierra Tango")
        }
        XCTAssertEqual(outcome("Sierra Tangle."), .stopAgent)
        XCTAssertEqual(outcome("oscar keelow"), .send(words: "Oscar Kilo"))
        XCTAssertNotEqual(outcome("Sierra Tangle please"), .stopAgent)
    }
}
