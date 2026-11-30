import XCTest
@testable import HerdrVoiceCore

/// recording through a call as a pure machine run against fakes of the call framework and of everything the app does.
/// No audio hardware, no network.
final class Phase15Tests: XCTestCase {

    // MARK: fakes

    final class FakeEffects: HeadsetFlowEffects {
        var log: [String] = []
        var timers: [HeadsetFlowTimer: Double] = [:]
        func perform(_ step: HeadsetStep) {
            switch step {
            case .arm(let t): timers[t] = t.seconds; log.append("arm \(t.rawValue)")
            case .cancel(let t): timers[t] = nil   // not logged: only what the person can hear or see matters
            case .sayName(let n): log.append("say \(n)")
            case .playTone(let c): log.append("tone \(c.rawValue)")
            case .cue(let o): log.append("cue \(o)")
            default: log.append("\(HeadsetFlowRunner.short(step))")
            }
        }
    }

    final class FakeCall: CallFramework {
        var onEvent: ((CallFrameworkEvent) -> Void)?
        var log: [String] = []
        func requestStart(name: String) { log.append("start \(name)") }
        func requestEnd() { log.append("end") }
        func emit(_ e: CallFrameworkEvent) { onEvent?(e) }
    }

    private func rig() -> (HeadsetFlowRunner, FakeEffects, FakeCall) {
        let e = FakeEffects(), c = FakeCall()
        return (HeadsetFlowRunner(effects: e, call: c), e, c)
    }

    // MARK: the name

    func testTheNameIsSaidWhenMutedButAReasonIsNot() {
        XCTAssertEqual(HeadsetCues.nameWords("build-agent"), "build-agent")
        XCTAssertEqual(HeadsetCues.nameWords("  "), "Unnamed session")
        XCTAssertEqual(HeadsetCues.plan(.recordingStarted, muted: true).cue, .started)
        XCTAssertNil(HeadsetCues.plan(.phantom, muted: true).words)
        XCTAssertNotNil(HeadsetCues.plan(.phantom, muted: false).words)
        XCTAssertEqual(HeadsetCues.plan(.callWayFailed, muted: false).words, "The call way did not work.")
        XCTAssertEqual(HeadsetCues.plan(.sent, muted: false).cue, .sent)
        XCTAssertNil(HeadsetCues.plan(.sent, muted: false).words, "the spoken \"Sent to\" is gone")
    }

    // MARK: the call way

    private func startCall(_ r: HeadsetFlowRunner, _ c: FakeCall) {
        r.send(.press(name: "api-refactor"))   // no name before the call
        r.send(.audioReleased)
    }

    func testTheCallWayStepsInOrder() {
        let (r, e, c) = rig()
        r.send(.press(name: "api-refactor"))
        XCTAssertEqual(e.log, ["releaseOwnAudio"], "at the press the app's own audio is let go, with no name before the call")
        XCTAssertTrue(c.log.isEmpty, "no call before the audio is let go")
        r.send(.audioReleased)
        XCTAssertEqual(c.log, ["start api-refactor"], "the call is named for the thread")
        c.emit(.requestAnswered(error: nil))
        XCTAssertFalse(e.log.contains("startCallEngine"), "no engine before the system says the call's audio is active")
        c.emit(.audioActive)
        XCTAssertEqual(e.log.last, "startCallEngine")
        r.send(.engineStarted)
        XCTAssertEqual(e.log.last, "tone started")
        XCTAssertFalse(e.log.contains("keepSound"))
        r.send(.timer(.tone))
        XCTAssertEqual(Array(e.log.suffix(2)), ["keepSound", "say api-refactor"], "the name is said over the call, after sound is kept")
        XCTAssertEqual(r.flow.phase, .recording)
    }

    func testHangingUpSendsTheClipThenRestoresTheWaitingState() {
        let (r, e, c) = rig()
        startCall(r, c); c.emit(.audioActive); r.send(.engineStarted); r.send(.timer(.tone))
        c.emit(.ended(byPerson: true))
        let tail = Array(e.log.suffix(3))
        XCTAssertEqual(tail, ["stopClip", "arm undo", "arm restore"], "the clip is stopped, the message waits two seconds")
        XCTAssertFalse(e.log.contains("restoreWaiting"), "the session is given back by the system first")
        c.emit(.audioDeactivated)
        XCTAssertEqual(e.log.last, "restoreWaiting")
        XCTAssertEqual(r.flow.phase, .idle)
        XCTAssertFalse(e.log.contains { $0.hasPrefix("cue") }, "the sent tone is the app's, after delivery")
    }

    func testAHangUpThatIsNeverConfirmedStillSendsOnce() {
        let (r, e, c) = rig()
        startCall(r, c); c.emit(.audioActive); r.send(.engineStarted); r.send(.timer(.tone))
        r.send(.sendPressed)
        r.send(.timer(.callEnd)); r.send(.timer(.restore))
        XCTAssertEqual(e.log.filter { $0 == "stopClip" }.count, 1)
        XCTAssertEqual(e.log.last, "restoreWaiting")
        XCTAssertEqual(r.flow.phase, .idle)
    }

    func testTheSystemNotGivingTheSessionBackDoesNotStrandTheApp() {
        let (r, e, c) = rig()
        startCall(r, c); c.emit(.audioActive); r.send(.engineStarted); r.send(.timer(.tone))
        c.emit(.ended(byPerson: true))
        r.send(.timer(.restore))
        XCTAssertEqual(e.log.last, "restoreWaiting")
    }

    func testAPressWhileRecordingInTheCallWayEndsTheCallAndThenSends() {
        let (r, e, c) = rig()
        startCall(r, c); c.emit(.audioActive); r.send(.engineStarted); r.send(.timer(.tone))
        r.send(.sendPressed)
        XCTAssertEqual(c.log.last, "end")
        XCTAssertFalse(e.log.contains("stopClip"))
        c.emit(.ended(byPerson: false))   // our own request coming back
        XCTAssertEqual(e.log.suffix(3), ["stopClip", "arm undo", "arm restore"], "stopped once the end is confirmed")
        r.send(.callAudioDeactivated)
        XCTAssertEqual(e.log.filter { $0 == "stopClip" }.count, 1)
        XCTAssertEqual(e.log.last, "restoreWaiting")
        XCTAssertEqual(r.flow.phase, .idle)
    }

    func testThereIsNoCancelInTheCallWay() {
        var rules = HeadsetButtonRules()
        let d = rules.handle(.nextTrack, at: 1, enabled: true, hasSpeakingThread: true, activity: .recording, inCall: true)
        XCTAssertEqual(d.action, .nothing)
        var rules2 = HeadsetButtonRules()
        XCTAssertEqual(rules2.handle(.nextTrack, at: 1, enabled: true, hasSpeakingThread: true, activity: .recording).action, .cancel)
    }

    func testARefusedCallSendsNothingAndTellsThePerson() {
        let (r, e, c) = rig()
        startCall(r, c)
        c.emit(.requestAnswered(error: "The operation couldn't be completed."))
        XCTAssertTrue(e.log.contains("restoreWaiting"))
        XCTAssertEqual(e.log.last, "cue callWayFailed")
        XCTAssertFalse(e.log.contains("sendClip")); XCTAssertFalse(e.log.contains("keepSound"))
        XCTAssertFalse(c.log.contains("end"), "there is no call to end")
        XCTAssertEqual(r.flow.phase, .idle)
    }

    func testNoAudioInFourSecondsEndsTheCallAndSendsNothing() {
        XCTAssertEqual(HeadsetFlowTimer.callAudio.seconds, 4)
        let (r, e, c) = rig()
        startCall(r, c); c.emit(.requestAnswered(error: nil))
        XCTAssertEqual(e.timers[.callAudio], 4)
        r.send(.timer(.callAudio))
        XCTAssertEqual(c.log.last, "end")
        c.emit(.ended(byPerson: false)); c.emit(.audioDeactivated)
        XCTAssertEqual(e.log.suffix(2), ["restoreWaiting", "cue callWayFailed"])
        XCTAssertFalse(e.log.contains("startCallEngine")); XCTAssertFalse(e.log.contains("sendClip"))
        XCTAssertEqual(r.flow.phase, .idle)
    }

    func testTheCallEndingForAnotherReasonWhileRecordingSendsNothing() {
        let (r, e, c) = rig()
        startCall(r, c); c.emit(.audioActive); r.send(.engineStarted); r.send(.timer(.tone))
        c.emit(.ended(byPerson: false))
        XCTAssertTrue(e.log.contains("dropClip"))
        c.emit(.audioDeactivated)
        XCTAssertEqual(e.log.suffix(2), ["restoreWaiting", "cue callWayFailed"])
        XCTAssertFalse(e.log.contains("sendClip"))
    }

    func testTheEngineNotStartingOnTheCallRouteEndsTheCall() {
        let (r, e, c) = rig()
        startCall(r, c); c.emit(.audioActive)
        r.send(.engineFailed("no"))
        XCTAssertEqual(c.log.last, "end")
        c.emit(.ended(byPerson: false)); c.emit(.audioDeactivated)
        XCTAssertEqual(e.log.last, "cue callWayFailed")
    }

    func testHangingUpBeforeRecordingBeganIsACancelNotAFailure() {
        let (r, e, c) = rig()
        startCall(r, c); c.emit(.requestAnswered(error: nil))
        c.emit(.ended(byPerson: true))
        c.emit(.audioDeactivated)
        XCTAssertEqual(e.log.suffix(2), ["restoreWaiting", "cue cancelled"])
        XCTAssertFalse(e.log.contains("sendClip"))
    }

    func testAnswersThatComeInAnyOrderAreHandledOneAtATime() {
        // the system may say "audio active" before it answers the request
        let (r, e, c) = rig()
        startCall(r, c)
        c.emit(.audioActive); c.emit(.requestAnswered(error: nil))
        XCTAssertEqual(e.log.filter { $0 == "startCallEngine" }.count, 1)
        XCTAssertEqual(r.flow.phase, .startingCallEngine)
    }

    func testAFailureAfterRecordingBeganEndsTheCallAndSendsNothing() {
        let (r, e, c) = rig()
        startCall(r, c); c.emit(.audioActive); r.send(.engineStarted); r.send(.timer(.tone))
        r.send(.failed(.couldNotStart("The microphone gave no sound.")))
        XCTAssertEqual(c.log.last, "end")
        c.emit(.ended(byPerson: false)); c.emit(.audioDeactivated)
        XCTAssertEqual(e.log.last, "cue couldNotStart(\"The microphone gave no sound.\")")
        XCTAssertFalse(e.log.contains("sendClip"))
    }

    func testTheLogTraceNamesNoWords() {
        let (r, _, _) = rig()
        var lines: [String] = []
        r.trace = { lines.append($0) }
        r.send(.press(name: "secret-session"))
        r.send(.audioReleased)
        XCTAssertFalse(lines.joined().contains("secret"), lines.joined(separator: "\n"))
        XCTAssertTrue(lines.joined().contains("requestCall"))
    }

}
