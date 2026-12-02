import Foundation
import HerdrVoiceCore
@testable import HerdrVoiceHelperKit
import XCTest

/// The double tap of the talk key: the recogniser, and send now in the client (against the real `host/hear`, `hc` stubbed).
final class DoubleTapRecognizerTests: XCTestCase {
    func testTheTimesAreInOnePlace() {
        XCTAssertEqual(TalkKeyTiming.holdSeconds, 0.35)
        XCTAssertEqual(TalkKeyTiming.doubleTapGap, 0.5)
        let r = DoubleTapRecognizer()
        XCTAssertEqual(r.hold, TalkKeyTiming.holdSeconds)
        XCTAssertEqual(r.gap, TalkKeyTiming.doubleTapGap)
    }

    func testTwoQuickTapsAreADoubleTap() {
        var r = DoubleTapRecognizer()
        XCTAssertEqual(r.keyDown(at: 10.0), .nothingYet)
        XCTAssertEqual(r.keyUp(at: 10.1), .nothingYet)
        XCTAssertTrue(r.awaitingSecondTap)
        XCTAssertEqual(r.keyDown(at: 10.55), .nothingYet, "within half a second of the first release")
        XCTAssertFalse(r.awaitingSecondTap)
        XCTAssertEqual(r.keyUp(at: 10.7), .doubleTap)
        XCTAssertTrue(r.isIdle)
        // a third tap starts again
        XCTAssertEqual(r.keyDown(at: 10.8), .nothingYet)
        XCTAssertEqual(r.keyUp(at: 10.9), .nothingYet)
        XCTAssertTrue(r.awaitingSecondTap)
    }

    func testASecondPressTooLateIsNotADoubleTap() {
        var r = DoubleTapRecognizer()
        _ = r.keyDown(at: 0); _ = r.keyUp(at: 0.1)
        XCTAssertEqual(r.keyDown(at: 0.65), .notDoubleTap, "more than half a second after the first release")
        XCTAssertEqual(r.keyUp(at: 0.7), .nothingYet, "the late press may be a new first tap")
        XCTAssertTrue(r.awaitingSecondTap)
        XCTAssertEqual(r.tick(at: 1.0), .nothingYet, "the window is still open")
        XCTAssertEqual(r.tick(at: 1.25), .notDoubleTap, "the window closed with no second press")
        XCTAssertTrue(r.isIdle)
    }

    func testAnotherKeySpoilsIt() {
        var r = DoubleTapRecognizer()
        _ = r.keyDown(at: 0); _ = r.keyUp(at: 0.1)
        XCTAssertEqual(r.otherKey(), .notDoubleTap, "another key between the taps")
        XCTAssertEqual(r.keyDown(at: 0.3), .nothingYet)
        XCTAssertEqual(r.keyUp(at: 0.4), .nothingYet, "a first tap again, not the second")
        // another key while the second press is down
        XCTAssertEqual(r.keyDown(at: 0.6), .nothingYet)
        XCTAssertEqual(r.otherKey(), .notDoubleTap)
        XCTAssertEqual(r.keyUp(at: 0.7), .nothingYet)
        XCTAssertFalse(r.awaitingSecondTap)
        XCTAssertEqual(r.otherKey(), .nothingYet, "nothing pending")
    }

    func testAHoldIsNotATap() {
        var r = DoubleTapRecognizer()
        _ = r.keyDown(at: 0)
        XCTAssertEqual(r.keyUp(at: 0.35), .notDoubleTap, "as long as the hold that starts a recording")
        XCTAssertFalse(r.awaitingSecondTap)
        _ = r.keyDown(at: 1); _ = r.keyUp(at: 1.1)
        _ = r.keyDown(at: 1.3)
        XCTAssertEqual(r.keyUp(at: 2.0), .notDoubleTap, "a tap then a hold")
        XCTAssertEqual(r.keyDown(at: 2.1), .nothingYet)
        XCTAssertEqual(r.keyDown(at: 2.15), .nothingYet, "the key repeating while it is down")
        XCTAssertEqual(r.keyUp(at: 2.2), .nothingYet)
        XCTAssertTrue(r.awaitingSecondTap)
    }
}

@MainActor
final class SendNowTests: XCTestCase {
    static let quick = FakeMic.speech(seconds: 0.2)
    static let nowKeys = ["--json", "t7", "ctrl+enter"]

    func keyCalls(_ rig: Rig) -> [[String]] { rig.bed.calls().filter { $0.sub == "keys" }.map(\.args) }

    /// A rig whose agent t7 was working when a message was sent to it: that message waits (`waitingThread`).
    func waiting(gate: Gate? = nil, app: String = "claude-code") async throws -> Rig {
        let focus = FakeFocus.agent("t7", working: true, turn: 3)
        let rig: Rig
        if let gate { rig = try await Rig(focus: focus, tapSleep: { _ in await gate.wait() }) }
        else { rig = try await Rig(focus: focus) }
        try rig.bed.status("working", app: app)
        let r = await rig.talk("check the logs")
        XCTAssertEqual(r, .sent(HearReply(status: "sent", detail: "instruction")))
        XCTAssertEqual(rig.client.waitingThread, "t7")
        // when the double tap looks again, the agent is still working in the same turn
        focus.described["t7"] = FocusedAgent(address: TerminalAddress("t7")!, name: "demo", working: true, turn: 3)
        return rig
    }

    /// `waiting`, with the agent's two lines arrived and the first being read.
    func waitingAndReading(gate: Gate) async throws -> Rig {
        let rig = try await waiting(gate: gate)
        try await rig.bed.say("t7", "The first line.")
        try await rig.bed.say("t7", "The second line.")
        await rig.client.poll()
        await rig.client.settle()
        XCTAssertEqual(rig.voice.spoken, ["The first line."])
        return rig
    }

    // MARK: rule 5: send now through hear, told like any notice

    func testADoubleTapSendsTheWaitingMessageNow() async throws {
        let rig = try await waiting()
        let sends = rig.bed.sends().count
        await rig.client.doubleTapped(endingPress: false)
        XCTAssertEqual(keyCalls(rig), [Self.nowKeys], "hear --now pressed the program's own key")
        XCTAssertEqual(rig.bed.sends().count, sends, "nothing was sent again")
        XCTAssertEqual(rig.client.lastNotice, "Sent now.")
        XCTAssertEqual(rig.voice.spoken, ["Sent now."])
        XCTAssertNil(rig.client.waitingThread, "it is not waiting any more")
        XCTAssertEqual(rig.client.phase, .idle)
        XCTAssertEqual(rig.mic.starts, 1, "only the message's own recording")
    }

    func testWhileMutedTheOutcomeIsOnlyShown() async throws {
        let rig = try await waiting()
        rig.client.setMuted(true)
        await rig.client.doubleTapped(endingPress: false)
        XCTAssertEqual(keyCalls(rig), [Self.nowKeys])
        XCTAssertEqual(rig.client.lastNotice, "Sent now.")
        XCTAssertEqual(rig.voice.spoken, [])
    }

    func testARefusalSaysWhatTheHostSaid() async throws {
        let rig = try await waiting(app: "codex")   // no key for send now in its description
        await rig.client.doubleTapped(endingPress: false)
        XCTAssertEqual(keyCalls(rig), [])
        let said = "Not sent now. " + HearReply.reason("no-key")
        XCTAssertEqual(rig.client.lastNotice, said)
        XCTAssertEqual(rig.voice.spoken, [said])
    }

    func testAFailureSaysWhatTheHostSaidAndTheMessageStillWaits() async throws {
        let rig = try await waiting()
        try rig.bed.stubFile("keys.json", "no such terminal")
        try rig.bed.stubFile("keys.rc", "1")
        var lines: [String] = []
        rig.client.log = { lines.append($0) }
        await rig.client.doubleTapped(endingPress: false)
        let notice = try XCTUnwrap(rig.client.lastNotice)
        XCTAssertTrue(notice.hasPrefix("Could not send it now. "), notice)
        XCTAssertTrue(notice.contains("no such terminal"), "the host's words: \(notice)")
        XCTAssertEqual(rig.voice.spoken, [notice])
        XCTAssertEqual(rig.client.waitingThread, "t7", "a double tap may try again")
        let logged = lines.filter { $0.hasPrefix("send now:") }
        XCTAssertEqual(logged.count, 1, "one line: \(lines)")
        XCTAssertFalse(lines.joined().contains("no such terminal"), "the host's error is logged as a count")
        XCTAssertFalse(lines.joined().contains("check the logs"), "never the person's words")
    }

    // MARK: rule 4: only for a waiting message, on its own thread

    func testWithNothingWaitingADoubleTapDoesNothingAndSaysNothing() async throws {
        let rig = try await Rig(focus: .agent("t7"))   // not working
        try rig.bed.status("idle")
        await rig.talk("check the logs")
        XCTAssertNil(rig.client.waitingThread, "a message to an agent that was not working does not wait")
        let calls = rig.bed.calls().count
        await rig.client.doubleTapped(endingPress: false)
        XCTAssertEqual(rig.bed.calls().count, calls, "nothing reached the machine")
        XCTAssertNil(rig.client.lastNotice)
        XCTAssertEqual(rig.voice.spoken, [])
    }

    func testTheWaitingMessagesThreadGetsItWhateverIsInFocus() async throws {
        let rig = try await waiting()
        rig.focus.result = .agent(FocusedAgent(address: TerminalAddress("t9")!, name: "other", working: true))
        await rig.client.doubleTapped(endingPress: false)
        XCTAssertEqual(keyCalls(rig), [Self.nowKeys], "t7, where the message waits, not t9 in focus")
        XCTAssertEqual(rig.bed.calls().filter { $0.sub == "get" }.last?.args, ["--json", "t7"])
        XCTAssertEqual(rig.client.lastNotice, "Sent now.")
    }

    func testAnAgentThatFinishedHasNothingWaiting() async throws {
        for later in [FocusedAgent(address: TerminalAddress("t7")!, working: false, turn: 4),
                      FocusedAgent(address: TerminalAddress("t7")!, working: true, turn: 4)] {
            let rig = try await waiting()
            rig.focus.described["t7"] = later   // idle now, or working on a later turn (the message was taken)
            let calls = rig.bed.calls().count
            await rig.client.doubleTapped(endingPress: false)
            XCTAssertEqual(rig.bed.calls().count, calls, "nothing pressed")
            XCTAssertNil(rig.client.lastNotice)
            XCTAssertEqual(rig.voice.spoken, [])
            XCTAssertNil(rig.client.waitingThread)
        }
    }

    func testAMessageWhileIdleOrAStopMeansNothingWaits() async throws {
        let rig = try await waiting()
        rig.focus.result = .agent(FocusedAgent(address: TerminalAddress("t7")!, name: "demo"))
        try rig.bed.status("idle")
        await rig.talk("and the slow ones")
        XCTAssertNil(rig.client.waitingThread)

        let rig2 = try await waiting()
        try rig2.bed.status("working", call: rig2.bed.calls().filter { $0.sub == "get" }.count + 1)
        try rig2.bed.status("idle")
        await rig2.talk("Sierra Tango.")
        XCTAssertNil(rig2.client.waitingThread)
    }

    // MARK: rule 3: a key combination's first short press waits for the window

    func testWithASecondTapThePausedLineGoesOnAndIsNotSkipped() async throws {
        let gate = Gate()
        let rig = try await waitingAndReading(gate: gate)
        let sends = rig.bed.sends().count
        rig.ears.text = ""; rig.mic.samples = Self.quick
        await rig.client.talkBegan()
        let r = await rig.client.talkEnded(mayBeFirstTap: true)
        XCTAssertEqual(r, .tooShort)
        XCTAssertTrue(rig.voice.isPaused, "the line stays paused through the window")
        XCTAssertNotEqual(rig.client.lastNotice, "Skipped", "not skipped yet")
        XCTAssertNotNil(rig.client.deferredWindow)
        // the second tap: a press like any (the microphone opens), then the double tap in place of its release
        await rig.client.talkBegan()
        await rig.client.doubleTapped(endingPress: true)
        XCTAssertFalse(rig.voice.isPaused)
        XCTAssertEqual(rig.voice.resumes, 1, "the paused line goes on")
        XCTAssertFalse(rig.mic.open, "the second press's recording is thrown away")
        XCTAssertEqual(rig.client.phase, .idle)
        XCTAssertEqual(rig.bed.sends().count, sends, "no message")
        XCTAssertEqual(keyCalls(rig), [Self.nowKeys])
        XCTAssertEqual(rig.client.lastNotice, "Sent now.")
        // the window closing later changes nothing
        gate.open()
        await rig.client.deferredWindow?.value
        XCTAssertEqual(rig.voice.spoken, ["The first line."], "the line was neither skipped nor read again")
        rig.voice.finish()
        XCTAssertEqual(rig.voice.spoken, ["The first line.", "Sent now."], "the notice comes when the line has ended")
        rig.voice.finish()
        XCTAssertEqual(rig.voice.spoken.last, "The second line.")
    }

    func testWithoutASecondTapTheSkipHappensWhenTheWindowCloses() async throws {
        let gate = Gate()
        let rig = try await waitingAndReading(gate: gate)
        rig.ears.text = ""; rig.mic.samples = Self.quick
        await rig.client.talkBegan()
        let r = await rig.client.talkEnded(mayBeFirstTap: true)
        XCTAssertEqual(r, .tooShort)
        XCTAssertTrue(rig.voice.isPaused)
        XCTAssertEqual(rig.voice.spoken, ["The first line."])
        gate.open()
        await rig.client.deferredWindow?.value
        XCTAssertEqual(rig.voice.spoken, ["The first line.", "The second line."], "skipped, exactly as a quick press")
        XCTAssertEqual(rig.client.lastNotice, "Skipped")
        XCTAssertEqual(rig.voice.resumes, 0)
        XCTAssertEqual(keyCalls(rig), [], "no send now")
        XCTAssertEqual(rig.client.waitingThread, "t7")
    }

    func testWithNothingWaitingAShortPressSkipsAtOnceAndASecondTapIsAnotherQuickPress() async throws {
        let gate = Gate()   // never opened: nothing may wait for it
        let rig = try await Rig(focus: .agent("t7"), tapSleep: { _ in await gate.wait() })
        try rig.bed.status("idle")
        await rig.talk("hello")
        for l in ["One.", "Two.", "Three."] { try await rig.bed.say("t7", l) }
        await rig.client.poll()
        await rig.client.settle()
        XCTAssertEqual(rig.voice.spoken, ["One."])
        rig.ears.text = ""; rig.mic.samples = Self.quick
        await rig.client.talkBegan()
        let r = await rig.client.talkEnded(mayBeFirstTap: true)
        XCTAssertEqual(r, .tooShort)
        XCTAssertNil(rig.client.deferredWindow, "no wait")
        XCTAssertEqual(rig.voice.spoken, ["One.", "Two."], "skipped at once")
        await rig.client.talkBegan()
        await rig.client.doubleTapped(endingPress: true)
        XCTAssertEqual(rig.voice.spoken, ["One.", "Two.", "Three."], "the second tap skips like any quick press")
        XCTAssertEqual(rig.client.phase, .idle)
        XCTAssertFalse(rig.mic.open)
    }

    func testAModifierTapStartsNothingAndAHoldStillTalks() async throws {
        // the modifier keys' taps never reach talkBegan: a double tap is only the double tap, and the press after it talks
        let rig = try await waiting()
        await rig.client.doubleTapped(endingPress: false)
        XCTAssertEqual(rig.mic.starts, 1)
        let r = await rig.talk("one more thing")
        XCTAssertEqual(r, .sent(HearReply(status: "sent")))
    }
}
