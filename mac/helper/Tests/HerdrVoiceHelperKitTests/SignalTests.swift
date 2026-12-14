import Foundation
import HerdrVoiceCore
@testable import HerdrVoiceHelperKit
import XCTest

/// The reading moves only on a signal: talking to an agent, a quick press in the pane of an agent that is not the speaking
/// thread, or a click on the panel's count. Following the focus alone moves nothing. Against the real `host/hear` and
/// `host/say` (`hc` stubbed), with the fakes of the test bed.
@MainActor
final class SignalTests: XCTestCase {
    static let quick = FakeMic.speech(seconds: 0.2)
    let t7 = TerminalAddress("t7")!, t9 = TerminalAddress("t9")!

    func agent(_ a: TerminalAddress, _ name: String, working: Bool = false, turn: Int? = nil) -> FocusResult {
        .agent(FocusedAgent(address: a, name: name, working: working, turn: turn, space: "web"))
    }

    /// Two threads this Mac has talked to: t9 ("other") first, then t7 ("demo"), which is the speaking thread. t7's first
    /// line is being read, its second waits; t9's two lines wait as unheard. The focus is on t7.
    func twoThreads(gate: Gate? = nil, t7Working: Bool = false) async throws -> Rig {
        let focus = FakeFocus(agent(t9, "other"))
        let rig: Rig
        if let gate { rig = try await Rig(focus: focus, tapSleep: { _ in await gate.wait() }) } else { rig = try await Rig(focus: focus) }
        try rig.bed.status("idle")
        await rig.talk("hello")
        focus.result = agent(t7, "demo", working: t7Working, turn: t7Working ? 3 : nil)
        if t7Working { try rig.bed.status("working") }
        await rig.talk("hello")
        if t7Working {
            XCTAssertEqual(rig.client.waitingThread, "t7")
            focus.described["t7"] = FocusedAgent(address: t7, name: "demo", working: true, turn: 3)
        }
        for l in ["Other one.", "Other two."] { try await rig.bed.say("t9", l) }
        for l in ["First line.", "Second line."] { try await rig.bed.say("t7", l) }
        await rig.client.poll()
        await rig.client.settle()
        XCTAssertEqual(rig.client.speakingThread, "t7")
        XCTAssertEqual(rig.voice.spoken, ["First line."])
        XCTAssertEqual(rig.client.unheardCount(t9), 2)
        return rig
    }

    func seq(_ rig: Rig, _ terminal: String, _ words: String) throws -> Int {
        try XCTUnwrap(rig.bed.record(terminal).first { $0.words == words }?.seq)
    }

    func panel(_ rig: Rig) -> IndicatorState {
        IndicatorState.make(IndicatorState.Input(client: rig.client, problems: [], key: "Option+Command"), now: Date())
    }

    // MARK: following the focus moves nothing

    func testAClickIntoAnotherPaneMovesOnlyThePanel() async throws {
        let rig = try await twoThreads()
        XCTAssertEqual(panel(rig).symbol, "speaker.wave.2.fill", "the focused agent's line is read")
        XCTAssertEqual(panel(rig).title, "demo")
        rig.focus.result = agent(t9, "other")
        await rig.client.followFocus()
        XCTAssertEqual(rig.client.focusedThread, "t9")
        XCTAssertEqual(rig.client.speakingThread, "t7", "the reading did not move")
        XCTAssertTrue(rig.voice.isBusy)
        XCTAssertEqual(rig.voice.stops, 0, "the line being read goes on")
        let p = panel(rig)
        XCTAssertEqual(p.title, "other")
        XCTAssertEqual(p.space, "web")
        XCTAssertEqual(p.count, 2, "t9's unheard lines")
        XCTAssertEqual(p.symbol, "waveform", "another agent is read: the idle symbol")
        rig.voice.finish()
        XCTAssertEqual(rig.voice.spoken, ["First line.", "Second line."], "t7's later lines keep being read")
        await rig.client.poll(all: false)
        XCTAssertEqual(rig.voice.spoken.count, 2, "nothing of t9 is read")
    }

    // MARK: a quick press

    func testAQuickPressInAnotherAgentsPaneMovesTheReadingThere() async throws {
        let rig = try await twoThreads()
        rig.focus.result = agent(t9, "other")
        await rig.client.followFocus()
        var lines: [String] = []
        rig.client.log = { lines.append($0) }
        let r = await rig.talk("", samples: Self.quick)
        XCTAssertEqual(r, .tooShort)
        XCTAssertEqual(rig.client.speakingThread, "t9", "the focused agent is the speaking thread")
        XCTAssertEqual(rig.voice.spoken, ["First line.", "Other one."], "its unheard lines are read, oldest first; no words")
        XCTAssertNil(rig.client.lastNotice, "not skipped, nothing told")
        XCTAssertEqual(rig.voice.resumes, 0)
        XCTAssertFalse(lines.contains { $0.contains("skipped a line") })
        XCTAssertTrue(lines.contains("read: reading moves to t9 (a quick press in its pane), was t7"), "\(lines)")
        // t7: its waiting line stays unheard; the line that was cut had been marked heard when it started (the contract's
        // "a line counts as heard when it starts playing"), and is not read again
        XCTAssertEqual(rig.client.unheardCount(t7), 1)
        XCTAssertEqual(rig.note.marks("t7")?.heard, try seq(rig, "t7", "First line."))
        rig.voice.finish()
        XCTAssertEqual(rig.voice.spoken.last, "Other two.")
        rig.voice.finish()
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken.count, 3, "t7's line waits as unheard")
    }

    func testLetGoBeforeTheMicrophoneWasUpIsAQuickPressToo() async throws {
        let rig = try await twoThreads()
        rig.focus.result = agent(t9, "other")
        await rig.client.followFocus()
        let gate = Gate()
        rig.mic.accessGate = gate
        let begun = Task { await rig.client.talkBegan() }
        var n = 0
        while rig.client.phase != .starting && n < 500 { await Task.yield(); n += 1 }
        XCTAssertEqual(rig.client.phase, .starting)
        _ = await rig.client.talkEnded()   // up before the microphone was started
        gate.open()
        await begun.value
        XCTAssertEqual(rig.client.speakingThread, "t9")
        XCTAssertEqual(rig.voice.spoken, ["First line.", "Other one."])
        XCTAssertEqual(rig.mic.starts, 2, "only the two messages' recordings")
    }

    func testAQuickPressInTheSpeakingThreadsPaneStillSkips() async throws {
        let rig = try await twoThreads()
        await rig.client.followFocus()   // the focus stays on t7
        let r = await rig.talk("", samples: Self.quick)
        XCTAssertEqual(r, .tooShort)
        XCTAssertEqual(rig.client.speakingThread, "t7")
        XCTAssertEqual(rig.voice.spoken, ["First line.", "Second line."], "skipped to the next line")
        XCTAssertEqual(rig.client.lastNotice, "Skipped")
        XCTAssertEqual(rig.client.unheardCount(t9), 2, "t9 is not touched")
    }

    func testWithNoSpeakingThreadAQuickPressOpensTheFocusedAgent() async throws {
        let rig = try await Rig(focus: FakeFocus(agent(t7, "demo")))
        try rig.bed.status("idle")
        XCTAssertNil(rig.client.speakingThread)
        let r = await rig.talk("run it", samples: Self.quick)
        XCTAssertEqual(r, .tooShort)
        XCTAssertEqual(rig.client.speakingThread, "t7", "no speaking thread is not the focused agent: the reading moves there")
        XCTAssertEqual(rig.voice.spoken, [], "without the too-short words")
        XCTAssertEqual(rig.bed.callSeq(), "", "nothing reached the machine")
    }

    // MARK: the count button

    func testAClickOnTheCountMovesTheReading() async throws {
        let rig = try await twoThreads()
        rig.focus.result = agent(t9, "other")
        await rig.client.followFocus()
        rig.client.countClicked()
        XCTAssertEqual(rig.client.speakingThread, "t9")
        XCTAssertEqual(rig.voice.spoken, ["First line.", "Other one."])
        XCTAssertNil(rig.client.lastNotice)
        XCTAssertEqual(rig.client.unheardCount(t7), 1, "t7's waiting line stays unheard")
        XCTAssertEqual(panel(rig).symbol, "speaker.wave.2.fill", "now the focused agent is read")
        XCTAssertEqual(panel(rig).count, 2, "the line being read and the one more of t9 that waits")
        XCTAssertEqual(rig.voice.stops, 1, "only t7's line was stopped")
    }

    func testAClickOnTheCountWhileItsLineIsReadSkipsTheLine() async throws {
        let rig = try await twoThreads()
        XCTAssertEqual(panel(rig).count, 2, "t7's line being read and its second line")
        rig.client.countClicked()
        XCTAssertEqual(rig.voice.spoken, ["First line.", "Second line."], "skipped to the next line")
        XCTAssertEqual(rig.voice.stops, 1)
        XCTAssertEqual(rig.client.speakingThread, "t7")
        XCTAssertEqual(rig.client.lastNotice, "Skipped")
        XCTAssertEqual(panel(rig).count, 1, "the last line, being read")
        rig.client.countClicked()
        XCTAssertEqual(rig.voice.spoken, ["First line.", "Second line."], "nothing more to read")
        XCTAssertEqual(rig.voice.stops, 2)
        XCTAssertNil(panel(rig).count, "no line left: no button")
        XCTAssertEqual(rig.client.unheardCount(t7), 0, "the skipped lines stay heard")
        XCTAssertEqual(rig.client.unheardCount(t9), 2, "the other thread is untouched")
    }

    func testAClickOnTheCountOverAnAnnouncementOfAnotherThreadReadsThatThreadNext() async throws {
        let rig = try await twoThreads()
        try await rig.bed.say("t9", "--announce", "Build done.")
        await rig.client.poll()
        rig.voice.finish()
        XCTAssertEqual(rig.voice.spoken.last, "other. Build done.", "the announcement is read next")
        rig.focus.result = agent(t9, "other")
        await rig.client.followFocus()
        rig.client.countClicked()
        XCTAssertEqual(rig.client.lastNotice, "Skipped")
        XCTAssertEqual(rig.client.speakingThread, "t9", "the click moved the reading to the agent it skipped")
        XCTAssertEqual(rig.voice.spoken.last, "Other one.", "its own lines come next, not t7's")
        rig.voice.finishAll()
        XCTAssertEqual(rig.voice.spoken.suffix(2), ["Other one.", "Other two."], "the skipped announcement is not read again")
        await rig.client.settle()
        XCTAssertEqual(rig.client.unheardCount(t9), 0, "the heard mark steps over the skipped announcement")
        XCTAssertNil(panel(rig).count)
        XCTAssertEqual(rig.client.unheardCount(t7), 1, "t7's second line waits")
    }

    /// Seen in use: a thread with unheard lines and announcements among them was opened with a click on its count. The
    /// newest announcement was read first and marked heard, so the count fell to 1 while the older lines still waited,
    /// and the announcements already read to their end were read again.
    func testAThreadOpenedWithAnnouncementsAmongItsUnheardLinesIsReadInOrderAndCounted() async throws {
        let rig = try await twoThreads()
        try await rig.bed.say("t9", "--announce", "Build done.")
        await rig.client.poll()
        rig.voice.finish()
        XCTAssertEqual(rig.voice.spoken.last, "other. Build done.", "read next, not marked heard: t9's lines wait before it")
        rig.voice.finish()   // read to its end
        XCTAssertEqual(rig.voice.spoken.last, "Second line.")
        try await rig.bed.say("t9", "Other three.")
        try await rig.bed.say("t9", "--announce", "Blocked now.")
        await rig.client.poll()   // this announcement waits behind Second line.
        rig.focus.result = agent(t9, "other")
        await rig.client.followFocus()
        XCTAssertEqual(rig.client.unheardCount(t9), 5, "by the heard mark alone")
        XCTAssertEqual(panel(rig).count, 4, "what a click would read: not the announcement already read to its end")
        rig.client.countClicked()
        XCTAssertEqual(rig.client.speakingThread, "t9")
        var counts: [Int?] = [panel(rig).count]
        for _ in 0..<4 { rig.voice.finish(); counts.append(panel(rig).count) }
        XCTAssertEqual(rig.voice.spoken.suffix(4), ["Other one.", "Other two.", "Other three.", "other. Blocked now."],
                       "oldest first: the announcement that waited does not pass the lines before it")
        XCTAssertEqual(counts, [4, 3, 2, 1, nil], "the count is the line being read and the lines that wait")
        XCTAssertEqual(rig.voice.spoken.filter { $0.contains("Build done.") }.count, 1, "read once")
        await rig.client.settle()
        XCTAssertEqual(rig.note.marks("t9")?.heard, try seq(rig, "t9", "Blocked now."))
        XCTAssertEqual(rig.client.unheardCount(t9), 0)
    }

    func testAClickOnTheCountWithNoAgentInFocusDoesNothing() async throws {
        let rig = try await twoThreads()
        rig.focus.result = .noFocus
        await rig.client.followFocus()
        rig.client.countClicked()
        XCTAssertEqual(rig.client.speakingThread, "t7")
        XCTAssertEqual(rig.voice.spoken, ["First line."])
        XCTAssertNil(panel(rig).count)
        XCTAssertEqual(panel(rig).title, "Herdr Voice")
    }

    // MARK: the double tap keeps its window, then acts by these rules

    func testAFirstTapInAnotherPaneWaitsForTheWindowThenMovesTheReading() async throws {
        let gate = Gate()
        let rig = try await twoThreads(gate: gate, t7Working: true)
        rig.focus.result = agent(t9, "other")
        await rig.client.followFocus()
        rig.ears.text = ""; rig.mic.samples = Self.quick
        await rig.client.talkBegan()
        let r = await rig.client.talkEnded(mayBeFirstTap: true)
        XCTAssertEqual(r, .tooShort)
        XCTAssertTrue(rig.voice.isPaused, "the line stays paused through the window")
        XCTAssertEqual(rig.client.speakingThread, "t7", "nothing moved yet")
        gate.open()
        await rig.client.deferredWindow?.value
        XCTAssertEqual(rig.client.speakingThread, "t9")
        XCTAssertEqual(rig.voice.spoken, ["First line.", "Other one."])
        XCTAssertNil(rig.client.lastNotice)
        XCTAssertEqual(rig.client.waitingThread, "t7", "the message still waits for send now")
    }

    func testASecondTapInAnotherPaneIsStillSendNow() async throws {
        let gate = Gate()
        let rig = try await twoThreads(gate: gate, t7Working: true)
        rig.focus.result = agent(t9, "other")
        await rig.client.followFocus()
        rig.ears.text = ""; rig.mic.samples = Self.quick
        await rig.client.talkBegan()
        _ = await rig.client.talkEnded(mayBeFirstTap: true)
        await rig.client.talkBegan()
        await rig.client.doubleTapped(endingPress: true)
        XCTAssertEqual(rig.client.lastNotice, "Sent now.")
        XCTAssertEqual(rig.voice.resumes, 1, "the paused line goes on")
        XCTAssertEqual(rig.client.speakingThread, "t7", "the reading did not move")
        gate.open()
        await rig.client.deferredWindow?.value
        XCTAssertEqual(rig.client.speakingThread, "t7")
    }

    // MARK: the notes on the next message: NotHeardTests.swift

    // MARK: lines that nothing would read

    func testAQuickPressReadsTheSpeakingThreadsStrandedLines() async throws {
        let rig = try await Rig(focus: FakeFocus(agent(t7, "demo")))
        try rig.bed.status("idle")
        await rig.talk("hello")
        for l in ["One.", "Two."] { try await rig.bed.say("t7", l) }
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken, ["One."])
        // a message the machine refuses: the queue was dropped for it, and the waiting line was never marked heard
        try rig.bed.status("blocked", kind: "question")
        let refused = await rig.talk("yes the first one")
        XCTAssertEqual(refused, .refused(HearReply(status: "not-sent", detail: "blocked-question")))
        rig.voice.finishAll()
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken.last, HearReply.reason("blocked-question"))
        XCTAssertEqual(rig.client.unheardCount(t7), 1, "Two. is unheard, and nothing would read it")
        let r = await rig.talk("", samples: Self.quick)
        XCTAssertEqual(r, .tooShort)
        XCTAssertEqual(rig.voice.spoken.last, "Two.", "the quick press reads it, without the too-short words")
    }
}
