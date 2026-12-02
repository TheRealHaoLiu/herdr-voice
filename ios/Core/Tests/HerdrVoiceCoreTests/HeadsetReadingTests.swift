import XCTest
@testable import HerdrVoiceCore

/// Headset commands while a line is read aloud: next track starts a recording (as everywhere), previous track silences the reading
/// and the next message to that thread carries what was not heard. Everything else is as before. No audio.
final class HeadsetReadingTests: XCTestCase {
    private func act(_ c: HeadsetCommand, _ a: HeadsetActivity, inCall: Bool = false, onePress: Bool = false) -> HeadsetDecision {
        var r = HeadsetButtonRules()
        return r.handle(c, at: 1, enabled: true, hasSpeakingThread: true, activity: a, inCall: inCall, onePressStarts: onePress)
    }

    func testNextTrackWhileReadingStartsARecording() {
        for onePress in [false, true] {
            let d = act(.nextTrack, .reading, onePress: onePress)
            XCTAssertEqual(d.action, .start)
            XCTAssertFalse(d.reason.isEmpty)
        }
    }

    func testPreviousTrackWhileReadingSilencesAndDoesNotMove() {
        for onePress in [false, true] {
            let d = act(.previousTrack, .reading, onePress: onePress)
            XCTAssertEqual(d.action, .silence)
            XCTAssertNotEqual(d.action, .moveNext)
        }
    }

    func testNextAndPreviousWhileIdleAreUnchanged() {
        XCTAssertEqual(act(.nextTrack, .idle).action, .start)
        XCTAssertEqual(act(.previousTrack, .idle).action, .moveNext)
    }

    func testPlayPauseToggleWhileReadingUnchangedWithTheSettingOffAndOn() {
        for c in [HeadsetCommand.play, .pause, .toggle] {
            XCTAssertEqual(act(c, .reading, onePress: false).action, .nothing, "\(c)")
            XCTAssertEqual(act(c, .reading, onePress: true).action, .start, "\(c)")
        }
    }

    func testEveryCommandDuringARecordingAndInTheTwoSecondsAfterIsUnchanged() {
        for onePress in [false, true] {
            for inCall in [false, true] {
                XCTAssertEqual(act(.nextTrack, .recording, inCall: inCall, onePress: onePress).action, inCall ? .nothing : .cancel)
                XCTAssertEqual(act(.previousTrack, .recording, inCall: inCall, onePress: onePress).action, .nothing)
                for c in [HeadsetCommand.play, .pause, .toggle] {
                    let want: HeadsetAction = onePress && !inCall ? .send : .nothing
                    XCTAssertEqual(act(c, .recording, inCall: inCall, onePress: onePress).action, want, "\(c)")
                }
            }
            for c in HeadsetCommand.allCases { XCTAssertEqual(act(c, .holding, onePress: onePress).action, .cancel, "\(c)") }
        }
    }

    func testBusyIsUnchanged() {
        for c in [HeadsetCommand.nextTrack, .previousTrack, .play, .pause, .toggle] {
            XCTAssertEqual(act(c, .busy).action, .nothing, "\(c)")
        }
    }

    // MARK: what the app does with the two actions (the queue and the marks)

    private typealias Item = SpeechQueue.Item
    private func queue() -> SpeechQueue {
        var q = SpeechQueue()
        q.add(Item(thread: "a", seq: 1, text: "one"), .speak)
        q.add(Item(thread: "a", seq: 2, text: "two"), .speak)
        q.add(Item(thread: "b", seq: 7, text: "other"), .speak)
        _ = q.advance()   // "one" is being read
        return q
    }

    func testSilenceDropsTheSpeakingThreadsLinesAndKeepsOtherThreadsAndLaterLines() {
        var q = queue()
        q.stop(thread: "a")   // the app's silence, as the tap on a line does
        XCTAssertNil(q.current)
        XCTAssertEqual(q.pending.map(\.seq), [7])
        q.add(Item(thread: "a", seq: 3, text: "later"), .speak)   // lines that arrive later are read as usual
        XCTAssertEqual(q.pending.map(\.seq), [7, 3])
    }

    // MARK: the notes after a silence

    private func cut() -> PlayingLine { PlayingLine(text: "one two three four five six", heardText: "one two three", firstReading: true) }

    func testOneSilenceThenAMessageCarriesBothNotes() {
        var s = SilencedReplies()
        s.silence(thread: "a", playing: cut(), queuedLines: 2)
        let n = s.take(thread: "a")
        XCTAssertEqual(n, Interruption(heardTail: "one two three", unheardLines: 2))
        let call = HearCall.message(terminal: "t", device: "d", words: "hello", typed: false, interruption: n)
        XCTAssertTrue(call.arguments.contains("--unheard") && call.arguments.contains("2"))
        XCTAssertTrue(String(decoding: call.input ?? Data(), as: UTF8.self).contains("interrupted\tone two three"))
    }

    func testNothingWaitingGivesOnlyTheCutLine() {
        var s = SilencedReplies()
        s.silence(thread: "a", playing: cut(), queuedLines: 0)
        XCTAssertEqual(s.take(thread: "a"), Interruption(heardTail: "one two three", unheardLines: 0))
    }

    func testALineThatBarelyStartedCountsAsNotHeard() {
        var s = SilencedReplies()
        s.silence(thread: "a", playing: PlayingLine(text: "one two", heardText: "", firstReading: true), queuedLines: 1)
        XCTAssertEqual(s.take(thread: "a"), Interruption(heardTail: nil, unheardLines: 2))
    }

    func testNothingMissedStoresNothing() {
        var s = SilencedReplies()
        XCTAssertNil(s.silence(thread: "a", playing: nil, queuedLines: 0))
        XCTAssertNil(s.silence(thread: "a", playing: PlayingLine(text: "one", heardText: "one", firstReading: true), queuedLines: 0))
        XCTAssertFalse(s.holds(thread: "a"))
    }

    func testTwoSilencesAddUpAndTheNewestCutLineWins() {
        var s = SilencedReplies()
        s.silence(thread: "a", playing: cut(), queuedLines: 2)
        s.silence(thread: "a", playing: PlayingLine(text: "x y z w", heardText: "x y", firstReading: true), queuedLines: 1)
        XCTAssertEqual(s.take(thread: "a"), Interruption(heardTail: "x y", unheardLines: 3))
        // a later silence with no cut line keeps the earlier words
        s.silence(thread: "a", playing: cut(), queuedLines: 0)
        s.silence(thread: "a", playing: nil, queuedLines: 4)
        XCTAssertEqual(s.take(thread: "a"), Interruption(heardTail: "one two three", unheardLines: 4))
    }

    func testTheNotesGoOutOnceOnly() {
        var s = SilencedReplies()
        s.silence(thread: "a", playing: cut(), queuedLines: 1)
        XCTAssertNotNil(s.take(thread: "a"))
        XCTAssertNil(s.take(thread: "a"))
    }

    func testAMessageToAnotherThreadDoesNotCarryThem() {
        var s = SilencedReplies()
        s.silence(thread: "a", playing: cut(), queuedLines: 1)
        XCTAssertNil(s.take(thread: "b"))
        XCTAssertTrue(s.holds(thread: "a"))
    }

    func testTheNotesJoinWhatTalkingOverAddsToTheSameMessage() {
        let kept = Interruption(heardTail: "old words", unheardLines: 2)
        let now = Interruption(heardTail: "new words", unheardLines: 1)
        XCTAssertEqual(Interruption.combine(kept, now), Interruption(heardTail: "new words", unheardLines: 3))
        XCTAssertEqual(Interruption.combine(kept, nil), kept)
        XCTAssertEqual(Interruption.combine(nil, now), now)
        XCTAssertNil(Interruption.combine(nil, nil))
    }
}
