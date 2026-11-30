import XCTest
@testable import HerdrVoiceCore

/// What a stop came to, and when the voice is warmed again. No audio, no network.
final class StopLogicTests: XCTestCase {
    private func reply(_ line: String) -> HearReply { HearReply(output: line)! }

    func testTheOutcomeIsWhatHearAnswered() {
        XCTAssertEqual(StopReport.outcome(reply("stopped presses=1")), .agentStopped)
        XCTAssertEqual(StopReport.outcome(reply("not-stopped not-working")), .nothingToStop)
        XCTAssertEqual(StopReport.outcome(reply("not-stopped still-working")), .couldNotStop)
        XCTAssertEqual(StopReport.outcome(reply("something-else")), .couldNotStop)
        XCTAssertEqual(StopReport.outcome(nil), .couldNotStop, "the call failed")
    }

    func testEachOutcomeIsSaidAndShownInPlainWords() {
        XCTAssertEqual(StopReport.notice(.agentStopped), "The agent was stopped.")
        XCTAssertEqual(StopReport.notice(.nothingToStop), "The agent was not working, so there was nothing to stop.")
        XCTAssertEqual(StopReport.notice(.couldNotStop, why: "The agent has not stopped yet."),
                       "The agent could not be stopped. The agent has not stopped yet.")
        XCTAssertEqual(StopReport.notice(.couldNotStop), "The agent could not be stopped.")
        XCTAssertEqual(HeadsetCues.plan(.couldNotStop, muted: false), HeadsetCuePlan(cue: .notSent, words: "Could not stop the agent."))
        XCTAssertNil(HeadsetCues.plan(.couldNotStop, muted: true).words)
    }
}

final class WarmUpLogicTests: XCTestCase {
    func testTheVoiceIsWarmedAgainAtMostOnceAMinute() {
        var w = VoiceWarmUp()
        XCTAssertTrue(w.shouldWarm(now: 100, busy: false), "at launch")
        XCTAssertFalse(w.shouldWarm(now: 130, busy: false))
        XCTAssertFalse(w.shouldWarm(now: 159.9, busy: false))
        XCTAssertTrue(w.shouldWarm(now: 160, busy: false), "back in the foreground a minute later")
        XCTAssertEqual(w.lastAt, 160)
    }

    func testNeverWhileALineIsSpokenOrAboutToBe() {
        var w = VoiceWarmUp()
        XCTAssertFalse(w.shouldWarm(now: 100, busy: true))
        XCTAssertNil(w.lastAt, "a refused warm-up does not count")
        XCTAssertTrue(w.shouldWarm(now: 101, busy: false))
        XCTAssertFalse(w.shouldWarm(now: 500, busy: true))
        XCTAssertEqual(w.lastAt, 101)
    }
}
