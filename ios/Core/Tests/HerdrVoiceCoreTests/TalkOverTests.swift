import XCTest
@testable import HerdrVoiceCore

/// Talking over a reply: how the recording ended decides whether the paused line resumes, is skipped, or is dropped by the send.
/// No audio, no network.
final class TalkOverTests: XCTestCase {

    /// The whole table, row by row. A new ending fails here until it has its row.
    func testEveryEndingHasItsAnswer() {
        let want: [TalkOverEnding: TalkOverAnswer] = [
            .sent: .drop,
            .tooShort: .skip, .nothingHeard: .skip,
            .cancelled: .resume, .noFinger: .resume, .leftForeground: .resume, .leftThread: .resume, .interrupted: .resume,
            .couldNotStart: .resume, .phantom: .resume, .transcriptionFailed: .resume, .sendFailed: .resume,
            .stopPhrase: .resume, .keptNotSent: .resume,
        ]
        XCTAssertEqual(Set(want.keys), Set(TalkOverEnding.allCases), "every ending is in the table above")
        for e in TalkOverEnding.allCases {
            XCTAssertEqual(TalkOverRule.answer(e, replyPaused: true), want[e], "\(e)")
        }
    }

    /// With no line paused by the recording there is nothing to decide, whatever the ending.
    func testNoPausedReplyNoAnswer() {
        for e in TalkOverEnding.allCases { XCTAssertNil(TalkOverRule.answer(e, replyPaused: false), "\(e)") }
    }

    /// Only a send drops, and only a quick press with nothing said skips: a choice of the person to stop, or an ending that was nobody's
    /// choice, never loses the line.
    func testOnlyTheseSkipOrDrop() {
        let skips = TalkOverEnding.allCases.filter { TalkOverRule.answer($0, replyPaused: true) == .skip }
        let drops = TalkOverEnding.allCases.filter { TalkOverRule.answer($0, replyPaused: true) == .drop }
        XCTAssertEqual(Set(skips), [.tooShort, .nothingHeard])
        XCTAssertEqual(drops, [.sent])
    }

    // MARK: the answer applied to the queue, as the app applies it

    private func item(_ seq: Int, _ thread: String = "a") -> SpeechQueue.Item { .init(thread: thread, seq: seq, text: "line \(seq)") }

    /// What the app does with an answer: a skip ends the line being read and the next one starts; a drop stops that thread's voice;
    /// a resume changes nothing. Returns the line read next.
    private func apply(_ ending: TalkOverEnding, _ q: inout SpeechQueue) -> SpeechQueue.Item? {
        let paused = q.current
        switch TalkOverRule.answer(ending, replyPaused: paused != nil) {
        case .skip?: return q.advance()
        case .drop?: if let p = paused { q.stop(thread: p.thread) }; return q.current
        case .resume?, nil: return q.current
        }
    }

    /// A too-short press while a reply is read: the reply is not read again and the next waiting line is.
    func testATooShortPressSkipsToTheNextLine() {
        var q = SpeechQueue()
        for s in 1...2 { q.add(item(s), .speak) }
        XCTAssertEqual(q.advance(), item(1))
        XCTAssertEqual(apply(.tooShort, &q), item(2))
        XCTAssertTrue(q.pending.isEmpty)
    }

    /// Three quick presses get through three waiting lines; a fourth finds nothing left.
    func testThreeQuickPressesGetThroughThreeLines() {
        var q = SpeechQueue()
        for s in 1...4 { q.add(item(s), .speak) }
        XCTAssertEqual(q.advance(), item(1))
        XCTAssertEqual(apply(.tooShort, &q), item(2))
        XCTAssertEqual(apply(.nothingHeard, &q), item(3))
        XCTAssertEqual(apply(.tooShort, &q), item(4))
        XCTAssertNil(apply(.tooShort, &q))
    }

    /// Cancel resumes the same line; nothing waiting is touched.
    func testCancelResumesTheSameLine() {
        var q = SpeechQueue()
        for s in 1...2 { q.add(item(s), .speak) }
        _ = q.advance()
        XCTAssertEqual(apply(.cancelled, &q), item(1))
        XCTAssertEqual(q.pending, [item(2)])
    }

    /// A send drops the rest of the line and that thread's waiting lines; another thread's waiting announcement stays.
    func testASendDropsTheThreadsLines() {
        var q = SpeechQueue()
        q.add(item(1), .speak); q.add(item(2), .speak); q.add(item(7, "b"), .speak)
        _ = q.advance()
        XCTAssertNil(apply(.sent, &q))
        XCTAssertEqual(q.pending, [item(7, "b")])
    }

    /// The note a sent message carries is made from how far the person had heard when the recording started, so it does not change
    /// with what the voice did afterwards.
    func testTheNoteIsWhatWasHeardAtThePress() {
        let atPress = PlayingLine(text: "one two three four five six", heardText: "one two", firstReading: true)
        let note = Interruption.forTalkingOver(playing: atPress, queuedLines: 1)
        XCTAssertEqual(note, Interruption(heardTail: "one two", unheardLines: 1))
    }
}
