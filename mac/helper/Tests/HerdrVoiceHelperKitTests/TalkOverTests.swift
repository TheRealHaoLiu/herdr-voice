import Foundation
import HerdrVoiceCore
@testable import HerdrVoiceHelperKit
import XCTest

/// What the talk key does to the line being read: it pauses at the press; another key resumes it, a quick press with
/// nothing said skips it, a message to its thread drops it with the interrupted note, and anything else resumes it.
@MainActor
final class TalkOverTests: XCTestCase {
    static let quick = FakeMic.speech(seconds: 0.2)

    /// A rig whose speaking thread t7 has `lines` waiting and the first of them being read.
    func reading(_ lines: [String], focus: FakeFocus = .agent("t7")) async throws -> Rig {
        let rig = try await Rig(focus: focus)
        try rig.bed.status("idle")
        await rig.talk("hello")
        for l in lines { try await rig.bed.say("t7", l) }
        await rig.client.poll()
        await rig.client.settle()
        XCTAssertEqual(rig.voice.spoken, [lines[0]])
        return rig
    }

    func testCancelResumesTheSameLine() async throws {
        let rig = try await reading(["The first line.", "The second line."])
        await rig.client.talkBegan()
        XCTAssertTrue(rig.voice.isPaused)
        rig.client.talkCancelled()
        XCTAssertEqual(rig.voice.resumes, 1, "resumed")
        XCTAssertFalse(rig.voice.isPaused)
        XCTAssertEqual(rig.voice.spoken, ["The first line."], "not spoken again")
        rig.voice.finish()
        XCTAssertEqual(rig.voice.spoken, ["The first line.", "The second line."])
    }

    func testAQuickPressSkipsToTheNextLineWithoutWords() async throws {
        let rig = try await reading(["The first line.", "The second line."])
        let r = await rig.talk("", samples: Self.quick)
        XCTAssertEqual(r, .tooShort)
        XCTAssertEqual(rig.voice.spoken, ["The first line.", "The second line."], "skipped: the next line is read, no notice")
        XCTAssertEqual(rig.voice.resumes, 0)
        XCTAssertEqual(rig.client.lastNotice, "Skipped")
        XCTAssertEqual(rig.client.lastNoticeLasts, 2)
        let first = try XCTUnwrap(rig.bed.record("t7").first { $0.words == "The first line." }?.seq)
        XCTAssertGreaterThanOrEqual(rig.note.marks("t7")?.heard ?? 0, first, "the skipped line stays heard")
        // nothing heard is a quick press too
        let r2 = await rig.talk("")
        XCTAssertEqual(r2, .nothingHeard)
        XCTAssertEqual(rig.voice.spoken.count, 2, "nothing left to read, and no notice")
    }

    func testThreeQuickPressesGetThroughThreeLines() async throws {
        let lines = ["One.", "Two.", "Three.", "Four."]
        let rig = try await reading(lines)
        for _ in 0..<3 { await rig.talk("", samples: Self.quick) }
        XCTAssertEqual(rig.voice.spoken, lines)
    }

    func testASentMessageCarriesWhatWasHeardBeforeThePressAndDropsTheQueue() async throws {
        let rig = try await reading(["Here is a long answer about the build.", "And a second line."])
        rig.voice.heardText = "Here is a long"
        rig.ears.text = "wait, try the other one"
        await rig.client.talkBegan()
        rig.voice.heardText = "Here is a long answer about"   // whatever the voice says later is not what was heard
        let r = await rig.client.talkEnded()
        await rig.client.settle()
        XCTAssertEqual(r, .sent(HearReply(status: "sent")))
        XCTAssertEqual(rig.bed.sends().last,
                       ["--json", "t7", "[voice; interrupted after: \"…Here is a long\"; 1 spoken line not heard] wait, try the other one"])
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken.count, 1, "the rest of the line and the waiting line are dropped")
    }

    func testNoAgentResumesTheLine() async throws {
        let rig = try await reading(["The first line.", "The second line."])
        rig.focus.result = .notAgent(TerminalAddress("t9")!)
        await rig.talk("run it")
        XCTAssertEqual(rig.voice.resumes, 1)
        XCTAssertEqual(rig.voice.spoken, ["The first line."])
        rig.voice.finish()
        XCTAssertEqual(rig.voice.spoken.last, "The terminal selected in Herdr is not an agent, so nothing was sent.",
                       "the notice comes after the line, then the next line")
        rig.voice.finish()
        XCTAssertEqual(rig.voice.spoken.last, "The second line.")
    }

    func testAPhantomResumesTheLine() async throws {
        let rig = try await reading(["The first line."])
        let r = await rig.talk("Thank you.")
        XCTAssertEqual(r, .dropped(.phantom))
        XCTAssertEqual(rig.voice.resumes, 1)
        XCTAssertNotEqual(rig.client.lastNotice, "Skipped")
    }

    func testAQuickPressWithNothingReadSaysWhatItAlwaysSaid() async throws {
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.status("idle")
        await rig.talk("hello")   // t7 is the speaking thread: a quick press in its pane is not a signal to move
        let r = await rig.talk("run it", samples: Self.quick)
        XCTAssertEqual(r, .tooShort)
        XCTAssertEqual(rig.voice.spoken.count, 1, "the too-short words are said")
        XCTAssertNotEqual(rig.client.lastNotice, "Skipped")
    }

    func testANoticeResumesOnCancelAndIsDroppedOtherwise() async throws {
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.status("idle")
        await rig.talk("hello")   // t7 is the speaking thread
        rig.focus.result = .herdrNotRunning
        await rig.talk("hello")
        let notice = try XCTUnwrap(rig.voice.spoken.last)
        rig.focus.result = .agent(FocusedAgent(address: TerminalAddress("t7")!))
        await rig.client.talkBegan()
        rig.client.talkCancelled()
        XCTAssertEqual(rig.voice.resumes, 1)
        XCTAssertTrue(rig.voice.isBusy)
        // a quick press over the notice drops it, and says what a quick press always said
        await rig.talk("", samples: Self.quick)
        XCTAssertEqual(rig.voice.spoken.filter { $0 == notice }.count, 1, "the notice is not read again")
        XCTAssertNotEqual(rig.voice.spoken.last, notice)
    }
}
