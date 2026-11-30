import XCTest
@testable import HerdrVoiceCore

/// the three states of the audio session, as a pure type.
final class AudioSessionTests: XCTestCase {
    func testThreeNamedStatesAndWhatEachDoesToOtherApps() {
        XCTAssertEqual(AudioMode.allCases.count, 3)
        XCTAssertTrue(AudioMode.keepingAlive.mixesWithOthers)
        XCTAssertFalse(AudioMode.keepingAlive.pausesOthers)
        XCTAssertTrue(AudioMode.readingLine.pausesOthers)
        XCTAssertTrue(AudioMode.recording.pausesOthers)
    }

    func testNothingHeldMeansNoMode() {
        var s = AudioSessionState()
        XCTAssertNil(s.mode)
        XCTAssertNil(s.release())            // nothing changes
    }

    func testHoldingKeepsAliveAndMixes() {
        var s = AudioSessionState()
        let c = s.hold()
        XCTAssertEqual(c, .init(from: nil, to: .keepingAlive))
        XCTAssertFalse(c!.tellOthersTheyMayResume)
        XCTAssertNil(s.hold(), "holding twice changes nothing")
    }

    func testReadingALinePausesOthersAndLeavingTellsThemToResume() {
        var s = AudioSessionState(); _ = s.hold()
        let start = s.setReading(true)!
        XCTAssertEqual(start, .init(from: .keepingAlive, to: .readingLine))
        XCTAssertFalse(start.tellOthersTheyMayResume)
        let end = s.setReading(false)!
        XCTAssertEqual(end, .init(from: .readingLine, to: .keepingAlive))
        XCTAssertTrue(end.tellOthersTheyMayResume, "leaving reading tells the other apps")
        XCTAssertEqual(s.mode, .keepingAlive, "and the session returns to keeping alive")
    }

    func testRecordingPausesOthersAndLeavingTellsThemToResume() {
        var s = AudioSessionState(); _ = s.hold()
        XCTAssertEqual(s.setRecording(true), .init(from: .keepingAlive, to: .recording))
        let end = s.setRecording(false)!
        XCTAssertEqual(end, .init(from: .recording, to: .keepingAlive))
        XCTAssertTrue(end.tellOthersTheyMayResume)
    }

    func testTalkingOverAReadingLineNeverFreesOthersInBetween() {
        var s = AudioSessionState(); _ = s.hold(); _ = s.setReading(true)
        let toRec = s.setRecording(true)!                 // hold the button while a line is paused
        XCTAssertEqual(toRec, .init(from: .readingLine, to: .recording))
        XCTAssertFalse(toRec.tellOthersTheyMayResume, "still paused: no resume notice between the two")
        let back = s.setRecording(false)!                 // let go: the paused line goes on
        XCTAssertEqual(back, .init(from: .recording, to: .readingLine))
        XCTAssertFalse(back.tellOthersTheyMayResume)
        XCTAssertTrue(s.setReading(false)!.tellOthersTheyMayResume)
    }

    func testReleasingFromAPausingStateFreesOthers() {
        var s = AudioSessionState(); _ = s.hold(); _ = s.setReading(true)
        let c = s.release()!
        XCTAssertEqual(c, .init(from: .readingLine, to: nil))
        XCTAssertTrue(c.tellOthersTheyMayResume)
        XCTAssertNil(s.mode)
        XCTAssertFalse(s.reading)
    }

    func testReleasingFromKeepingAliveNeedsNoNotice() {
        var s = AudioSessionState(); _ = s.hold()
        XCTAssertFalse(s.release()!.tellOthersTheyMayResume)
    }

    func testEveryChangeHasALogLine() {
        var s = AudioSessionState()
        let lines = [s.hold(), s.setReading(true), s.setRecording(true), s.setRecording(false), s.setReading(false), s.release()]
            .compactMap { $0?.logText }
        XCTAssertEqual(lines.count, 6)
        XCTAssertEqual(lines[0], "audio session: not held -> keeping alive (others mixed)")
        XCTAssertEqual(lines[1], "audio session: keeping alive -> reading a line (others paused)")
        XCTAssertTrue(lines[4].hasSuffix("others told they may resume"))
        XCTAssertTrue(lines[5].contains("-> not held"))
    }
}
