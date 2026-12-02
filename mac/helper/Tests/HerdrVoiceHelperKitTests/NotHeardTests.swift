import Foundation
import HerdrVoiceCore
@testable import HerdrVoiceHelperKit
import XCTest

/// What an agent learns of what the person did not hear (a cut line kept for its thread, lines that only waited, and the
/// talk-over note, in one note), and a signal making this Mac the device that speaks. The rig and its helpers are
/// `SignalTests`'s (two threads: t7 is the speaking thread reading "First line.", t9's two lines wait).
extension SignalTests {
    /// The reading moves to t9 by a quick press in its pane while "First line." of t7 is read, with `heard` heard of it.
    func moveToT9(_ rig: Rig, heard: String) async {
        rig.voice.heardText = heard
        rig.focus.result = agent(t9, "other")
        await rig.client.followFocus()
        await rig.talk("", samples: Self.quick)
        XCTAssertEqual(rig.client.speakingThread, "t9")
    }

    /// The focus goes to t7 and the person says `words` to it.
    func tellT7(_ rig: Rig, _ words: String) async {
        rig.focus.result = agent(t7, "demo")
        await rig.talk(words)
    }

    // MARK: addition 1: a cut line, lines that only waited, the talk-over note: one note

    func testACutLineIsToldOnTheNextMessageHoweverLate() async throws {
        let rig = try await twoThreads()
        await moveToT9(rig, heard: "First")
        rig.voice.finishAll()                               // t9 is read meanwhile; time passes
        await rig.client.poll()
        await rig.client.poll()
        await tellT7(rig, "go on")
        XCTAssertEqual(rig.bed.sends().last,
                       ["--json", "t7", "[voice; interrupted after: \"…First\"; 1 spoken line not heard] go on"],
                       "the cut line's words, and Second line., which only waited")
        await tellT7(rig, "and then")
        XCTAssertEqual(rig.bed.sends().last, ["--json", "t7", "[voice] and then"], "told once")
    }

    func testACutLineWithNothingHeardCountsAsOneLine() async throws {
        let rig = try await twoThreads()
        await moveToT9(rig, heard: "")
        await tellT7(rig, "go on")
        XCTAssertEqual(rig.bed.sends().last, ["--json", "t7", "[voice; 2 spoken lines not heard] go on"])
    }

    func testLinesThatOnlyWaitedAreCounted() async throws {
        let rig = try await twoThreads()
        var lines: [String] = []
        rig.client.log = { lines.append($0) }
        rig.focus.result = agent(t9, "other")
        rig.voice.heardText = "First"
        await rig.talk("next please")
        XCTAssertEqual(rig.bed.sends().last, ["--json", "t9", "[voice; 2 spoken lines not heard] next please"],
                       "t9's two lines were never read; this message marks them heard")
        XCTAssertEqual(rig.client.unheardCount(t9), 0)
        XCTAssertTrue(lines.contains("send: not heard before this message: kept from a cut none; never read 2; "
                                     + "note tail absent, unheard 2"), "\(lines.filter { $0.hasPrefix("send:") })")
        XCTAssertTrue(lines.contains { $0.hasPrefix("read: cut t7 seq ") && $0.hasSuffix("heard words 1 of 2; kept for the next message to it: tail present, unheard 0") },
                      "talking to another agent cut t7's line: \(lines.filter { $0.hasPrefix("read: cut") })")
        XCTAssertFalse(lines.joined().contains("First line"), "counts only, never the words")
        // t7's cut line and its waiting line, on the next message to t7
        await tellT7(rig, "go on")
        XCTAssertEqual(rig.bed.sends().last, ["--json", "t7", "[voice; interrupted after: \"…First\"; 1 spoken line not heard] go on"])
    }

    func testACutLineLinesThatWaitedAndATalkOverMakeOneNote() async throws {
        let rig = try await twoThreads()
        try await rig.bed.say("t7", "Third line.")
        await rig.client.poll()
        await moveToT9(rig, heard: "First")
        // back to t7: Second line. is read, Third line. waits behind it
        rig.focus.result = agent(t7, "demo")
        await rig.client.followFocus()
        await rig.talk("", samples: Self.quick)
        XCTAssertEqual(rig.voice.spoken.last, "Second line.")
        // a line that came after the last look: never read
        try await rig.bed.say("t7", "Fourth line.")
        rig.voice.heardText = "Second"
        await rig.talk("stop there")
        XCTAssertEqual(rig.bed.sends().last,
                       ["--json", "t7", "[voice; interrupted after: \"…Second\"; 2 spoken lines not heard] stop there"],
                       "the newest cut line's words; Third line. (queued) and Fourth line. (never read), each once")
    }

    func testACutLineReadToItsEndLaterIsNotTold() async throws {
        let rig = try await twoThreads()
        try await rig.bed.say("t9", "--announce", "Build done.")
        await rig.client.poll()
        // First line. ends; t9's announcement is read next or after Second line., not marked heard (t9's lines wait before it)
        var n = 0
        repeat { rig.voice.finish(); n += 1 } while !(rig.voice.spoken.last ?? "").contains("Build done.") && n < 3
        let announcement = try XCTUnwrap(rig.voice.spoken.last)
        XCTAssertTrue(announcement.contains("Build done."), announcement)
        // the reading moves to t9 while its announcement is read: it is cut, then read again in its place, to its end
        rig.voice.heardText = "other. Build"
        rig.focus.result = agent(t9, "other")
        await rig.client.followFocus()
        await rig.talk("", samples: Self.quick)
        rig.voice.finishAll()
        XCTAssertTrue(rig.voice.spoken.suffix(3).contains { $0.contains("Build done.") }, "\(rig.voice.spoken)")
        XCTAssertEqual(rig.client.unheardCount(t9), 0)
        await rig.talk("carry on")
        XCTAssertEqual(rig.bed.sends().last, ["--json", "t9", "[voice] carry on"], "no stale words of the cut line")
    }

    func testNoLineIsCountedTwiceWhenTheReadingComesBack() async throws {
        let rig = try await twoThreads()
        await moveToT9(rig, heard: "First")
        rig.focus.result = agent(t7, "demo")
        await rig.client.followFocus()
        await rig.talk("", samples: Self.quick)          // back to t7: Second line. is read, to its end
        XCTAssertEqual(rig.voice.spoken.last, "Second line.")
        rig.voice.finish()
        await tellT7(rig, "go on")
        XCTAssertEqual(rig.bed.sends().last, ["--json", "t7", "[voice; interrupted after: \"…First\"] go on"],
                       "Second line. was read: only the cut line is told")
    }

    func testAMessageThatDidNotGoKeepsTheCutForTheNextOne() async throws {
        let rig = try await twoThreads()
        await moveToT9(rig, heard: "First")
        try rig.bed.status("blocked", kind: "question")
        rig.focus.result = agent(t7, "demo")
        let r = await rig.talk("yes the first")
        XCTAssertEqual(r, .refused(HearReply(status: "not-sent", detail: "blocked-question")))
        try rig.bed.status("idle")
        await tellT7(rig, "go on")
        XCTAssertEqual(rig.bed.sends().last, ["--json", "t7", "[voice; interrupted after: \"…First\"; 1 spoken line not heard] go on"])
    }

    // MARK: addition 2: a signal makes this Mac the speaker, unless another device is pinned

    /// t7 is the speaking thread; t9 was last talked to from a phone, which is online, and has a line waiting.
    func t9OnThePhone() async throws -> Rig {
        let rig = try await Rig(focus: FakeFocus(agent(t7, "demo")))
        try rig.bed.status("idle")
        await rig.talk("hello")
        try await rig.bed.say("t9", "For the phone.")
        _ = try await rig.hosts.notes.update {
            $0.markFrom("t9", device: "phone-1", at: nowMs()); $0.touchDevice("phone-1", name: "Phone", now: nowMs())
        }
        await rig.client.refreshNotes()
        rig.focus.result = agent(t9, "other")
        await rig.client.followFocus()
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken, [], "the phone speaks for t9")
        XCTAssertEqual(panel(rig).count, 1)
        return rig
    }

    func testAQuickPressMakesThisMacTheSpeaker() async throws {
        let rig = try await t9OnThePhone()
        await rig.talk("", samples: Self.quick)
        XCTAssertEqual(rig.client.speakingThread, "t9")
        XCTAssertEqual(rig.voice.spoken, ["For the phone."], "read here now")
        XCTAssertEqual(rig.note.marks("t9")?.from, "mac-test1", "the note says this Mac, as after a message from here")
        XCTAssertNil(rig.client.lastNotice)
    }

    func testACountClickMakesThisMacTheSpeakerToo() async throws {
        let rig = try await t9OnThePhone()
        rig.client.countClicked()
        await rig.client.settle()
        XCTAssertEqual(rig.voice.spoken, ["For the phone."])
        XCTAssertEqual(rig.note.marks("t9")?.from, "mac-test1")
    }

    func testAnotherDevicePinnedWinsAndNothingMoves() async throws {
        let rig = try await t9OnThePhone()
        _ = try await rig.hosts.notes.update { $0.pin = Pin(device: "phone-1", at: nowMs()) }
        await rig.client.refreshNotes()
        let before = rig.voice.spoken.count
        await rig.talk("", samples: Self.quick)
        XCTAssertEqual(rig.client.speakingThread, "t7", "nothing moved")
        XCTAssertEqual(rig.client.lastNotice, "Pinned to Phone. Nothing moved.")
        XCTAssertEqual(rig.voice.spoken.count, before, "the notice is shown, not read, and no too-short words")
        XCTAssertEqual(rig.note.marks("t9")?.from, "phone-1", "the note is not touched")
        XCTAssertEqual(panel(rig).detail, "Pinned to Phone. Nothing moved.")
        rig.client.countClicked()
        XCTAssertEqual(rig.client.speakingThread, "t7")
        XCTAssertEqual(rig.voice.spoken.count, before)
    }

    func testThisMacPinnedMovesAsUsual() async throws {
        let rig = try await t9OnThePhone()
        await rig.client.setPinned(true)
        await rig.client.poll()
        await rig.talk("", samples: Self.quick)
        XCTAssertEqual(rig.client.speakingThread, "t9")
        XCTAssertEqual(rig.voice.spoken.last, "For the phone.")
        XCTAssertNil(rig.client.lastNotice)
        XCTAssertEqual(rig.note.marks("t9")?.from, "mac-test1", "the same note write as a message from here")
    }
}
