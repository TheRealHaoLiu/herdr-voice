import XCTest
@testable import HerdrVoiceCore

/// the headset button after the trial. The call at the press, the name as a setting, the two seconds in which a message can
/// be cancelled, moving between favourite threads, the long silence, and the phrase that stops the agent. No audio, no network.
final class Phase17Tests: XCTestCase {

    // MARK: fakes (as in the headset flow tests)

    final class FakeEffects: HeadsetFlowEffects {
        var log: [String] = []
        func perform(_ step: HeadsetStep) {
            switch step {
            case .arm(let t): log.append("arm \(t.rawValue)")
            case .cancel: break
            case .sayName(let n): log.append("say \(n)")
            case .playTone(let c): log.append("tone \(c.rawValue)")
            case .cue(let o): log.append("cue \(o)")
            default: log.append(HeadsetFlowRunner.short(step))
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
    /// A call way recording that runs.
    private func recording(speakName: Bool = true) -> (HeadsetFlowRunner, FakeEffects, FakeCall) {
        let (r, e, c) = rig()
        r.send(.press(name: "api-refactor", speakName: speakName))
        r.send(.audioReleased); c.emit(.requestAnswered(error: nil)); c.emit(.audioActive)
        r.send(.engineStarted); r.send(.toneStarted); r.send(.timer(.tone))
        return (r, e, c)
    }
    /// The person hangs up: the message waits its two seconds.
    private func hungUp() -> (HeadsetFlowRunner, FakeEffects, FakeCall) {
        let (r, e, c) = recording()
        c.emit(.ended(byPerson: true)); c.emit(.audioDeactivated)
        return (r, e, c)
    }
    private func count(_ e: FakeEffects, _ s: String) -> Int { e.log.filter { $0 == s }.count }

    // MARK: the call at the press

    func testAPressInTheCallWayLetsGoOfTheAudioAndAsksForTheCallAtOnceWithNoNameBefore() {
        let (r, e, c) = rig()
        r.send(.press(name: "api-refactor"))
        XCTAssertEqual(e.log, ["releaseOwnAudio"], "no name, no waiting for it")
        XCTAssertTrue(c.log.isEmpty, "the call waits only for the audio to be let go")
        r.send(.audioReleased)
        XCTAssertEqual(c.log, ["start api-refactor"])
    }

    func testTheToneThenSoundThenTheNameOverTheCall() {
        let (r, e, c) = rig()
        r.send(.press(name: "api-refactor"))
        r.send(.audioReleased); c.emit(.audioActive)
        XCTAssertEqual(e.log.last, "startCallEngine")
        r.send(.engineStarted)
        XCTAssertEqual(e.log.last, "tone started", "the tone plays once the call's audio is active and the engine runs")
        XCTAssertFalse(e.log.contains { $0.hasPrefix("say") }, "the name is not said before sound is kept")
        r.send(.toneStarted); r.send(.timer(.tone))
        XCTAssertEqual(Array(e.log.suffix(2)), ["keepSound", "say api-refactor"], "sound is kept from the end of the tone, then the name is said over the call")
        XCTAssertEqual(r.flow.phase, .recording)
    }

    // MARK: the name as a setting

    func testWithTheNameOffTheToneAlone() {
        let (r2, e2, _) = recording(speakName: false)
        XCTAssertFalse(e2.log.contains { $0.hasPrefix("say") }, "no name is said over the call")
        XCTAssertEqual(r2.flow.phase, .recording)
        XCTAssertEqual(e2.log.last, "keepSound")
    }

    func testTheNameIsOnAtFirst() {
        // the press event's own default, and the app's setting default (Store) is the same: on
        let p = HeadsetFlowEvent.press(name: "x")
        XCTAssertEqual(p, .press(name: "x", speakName: true))
    }

    // MARK: the two seconds after a call

    func testHangingUpStopsTheClipAndHoldsTheMessageForTwoSecondsWhileTheSessionComesBack() {
        let (r, e, c) = recording()
        c.emit(.ended(byPerson: true))
        XCTAssertEqual(Array(e.log.suffix(3)), ["stopClip", "arm undo", "arm restore"])
        XCTAssertEqual(HeadsetFlowTimer.undo.seconds, 2)
        XCTAssertTrue(r.flow.isHolding)
        c.emit(.audioDeactivated)
        XCTAssertEqual(e.log.last, "restoreWaiting", "the session is given back while the message waits")
        XCTAssertEqual(r.flow.phase, .idle)
        XCTAssertTrue(r.flow.isHolding, "the message still waits")
        XCTAssertFalse(e.log.contains("deliverHeld"))
    }

    func testNoPressAndTheTextReadyBeforeTheTimeSendsAtTheEndOfTheTwoSeconds() {
        let (r, e, _) = hungUp()
        r.send(.textReady)
        XCTAssertFalse(e.log.contains("deliverHeld"), "nothing is sent while the window is open, even when the text is ready")
        r.send(.timer(.undo))
        XCTAssertEqual(e.log.last, "deliverHeld")
        XCTAssertFalse(r.flow.isHolding); XCTAssertEqual(r.flow.held, .none)
    }

    func testNoPressAndTheTextNotReadyAtTheEndSendsWhenTheTextIsReady() {
        let (r, e, _) = hungUp()
        r.send(.timer(.undo))
        XCTAssertFalse(e.log.contains("deliverHeld"), "the text is later than the two seconds: wait for it")
        XCTAssertEqual(r.flow.held, .late)
        XCTAssertFalse(r.flow.isHolding, "the window is over: a press can no longer cancel")
        r.send(.textReady)
        XCTAssertEqual(e.log.last, "deliverHeld")
        XCTAssertEqual(count(e, "deliverHeld"), 1)
    }

    func testAPressInTheWindowCancelsWithTheThirdToneAndTheClipIsThrownAway() {
        let (r, e, _) = hungUp()
        r.send(.textReady)
        r.send(.anyPress)
        XCTAssertEqual(Array(e.log.suffix(2)), ["discardHeld", "cue cancelled"])
        r.send(.timer(.undo))   // the timer was cancelled by the app; a stray one changes nothing
        XCTAssertFalse(e.log.contains("deliverHeld"))
        XCTAssertEqual(r.flow.held, .none)
    }

    func testAPressInTheWindowWhileTheTextIsNotReadyYetCancelsAndTheTextWhenItComesIsThrownAway() {
        let (r, e, _) = hungUp()
        r.send(.anyPress)
        XCTAssertEqual(Array(e.log.suffix(2)), ["discardHeld", "cue cancelled"])
        XCTAssertEqual(r.flow.held, .cancelled)
        r.send(.textReady)
        XCTAssertFalse(e.log.contains("deliverHeld"), "a cancelled message is never sent, whenever its text comes")
        XCTAssertEqual(r.flow.held, .none)
        r.send(.timer(.undo)); r.send(.textReady)
        XCTAssertFalse(e.log.contains("deliverHeld"))
    }

    func testAPressAfterTheWindowAndBeforeTheTextDoesNothing() {
        let (r, e, _) = hungUp()
        r.send(.timer(.undo))
        r.send(.anyPress)
        XCTAssertFalse(e.log.contains("discardHeld")); XCTAssertEqual(r.flow.held, .late)
        r.send(.textReady)
        XCTAssertEqual(e.log.last, "deliverHeld")
    }

    func testTheCallEndedOnTheCallScreenIsTheSameAsTheHeadsetButton() {
        // asked for by the app (a press while recording) or by the person on the screen: both give the window
        let (r, e, c) = recording()
        r.send(.sendPressed)
        XCTAssertEqual(c.log.last, "end")
        c.emit(.ended(byPerson: false))
        XCTAssertTrue(e.log.contains("stopClip")); XCTAssertTrue(r.flow.isHolding)
    }

    func testEveryCommandOfTheButtonCancelsInTheWindowAndTheRulesSayWhichActionComes() {
        var rules = HeadsetButtonRules()
        for (i, c) in HeadsetCommand.allCases.enumerated() {
            let d = rules.handle(c, at: Double(i) * 10, enabled: true, hasSpeakingThread: true, activity: .holding, inCall: true)
            XCTAssertEqual(d.action, .cancel, "\(c)")
        }
        // two commands of one touch, a few milliseconds apart, still cancel (the window closes after the first; the second finds none)
        var r2 = HeadsetButtonRules()
        XCTAssertEqual(r2.handle(.toggle, at: 1, enabled: true, hasSpeakingThread: true, activity: .holding).action, .cancel)
        XCTAssertEqual(r2.handle(.toggle, at: 1.05, enabled: true, hasSpeakingThread: true, activity: .holding).action, .cancel)
    }

    func testTheWindowDoesNotApplyWhenTheButtonIsOffOrThereIsNoSpeakingThread() {
        var r = HeadsetButtonRules()
        XCTAssertEqual(r.handle(.toggle, at: 1, enabled: false, hasSpeakingThread: true, activity: .holding).action, .nothing)
        XCTAssertEqual(r.handle(.toggle, at: 2, enabled: true, hasSpeakingThread: false, activity: .holding).action, .nothing)
    }

    func testANewFailureOrInterruptionWhileAMessageWaitsDoesNotDisturbIt() {
        let (r, e, _) = hungUp()
        r.send(.interrupted); r.send(.failed(.deliveryFailed))
        XCTAssertTrue(r.flow.isHolding)
        r.send(.textReady); r.send(.timer(.undo))
        XCTAssertEqual(e.log.last, "deliverHeld")
    }

    // MARK: a press during any recording without a finger

    // changed expectation: one press during a recording does nothing (hanging up sends); the double press still cancels
    func testThePressAndTheDoublePressDuringARecordingWithNoFingerOfAnyOrigin() {
        var r = HeadsetButtonRules()
        XCTAssertEqual(r.handle(.toggle, at: 1, enabled: true, hasSpeakingThread: true, activity: .recording).action, .nothing)
        XCTAssertEqual(r.handle(.nextTrack, at: 5, enabled: true, hasSpeakingThread: true, activity: .recording, inCall: false).action, .cancel)
        // a recording held with a finger stays busy for the button
        XCTAssertEqual(r.handle(.toggle, at: 9, enabled: true, hasSpeakingThread: true, activity: .busy).action, .nothing)
    }

    // MARK: favourites

    func testAStarSetAndTakenOffKeepsTheOrderOfStarring() {
        var l: [String] = []
        l = FavouriteRound.toggled(l, id: "a/1"); l = FavouriteRound.toggled(l, id: "b/2"); l = FavouriteRound.toggled(l, id: "a/3")
        XCTAssertEqual(l, ["a/1", "b/2", "a/3"])
        l = FavouriteRound.toggled(l, id: "b/2")
        XCTAssertEqual(l, ["a/1", "a/3"])
        l = FavouriteRound.toggled(l, id: "b/2")
        XCTAssertEqual(l, ["a/1", "a/3", "b/2"], "starred again: last in the round")
    }

    func testTheRoundGoesOneStepAndRoundAtTheEnds() {
        let fav = ["a", "b", "c"], alive: Set<String> = ["a", "b", "c", "x"]
        func t(_ cur: String?, _ d: FavouriteRound.Direction) -> String? { FavouriteRound.target(favourites: fav, alive: alive, current: cur, direction: d) }
        XCTAssertEqual(t("a", .next), "b"); XCTAssertEqual(t("b", .next), "c"); XCTAssertEqual(t("c", .next), "a")
        XCTAssertEqual(t("a", .previous), "c"); XCTAssertEqual(t("c", .previous), "b")
        XCTAssertEqual(t("x", .next), "a", "from a thread that is not a favourite: next is the first")
        XCTAssertEqual(t("x", .previous), "c", "and previous the last")
        XCTAssertEqual(t(nil, .next), "a")
    }

    func testOnlyFavouritesWhoseSessionIsStillThereTakePart() {
        let fav = ["a", "b", "c"], alive: Set<String> = ["a", "c"]
        XCTAssertEqual(FavouriteRound.round(favourites: fav, alive: alive), ["a", "c"])
        XCTAssertEqual(FavouriteRound.target(favourites: fav, alive: alive, current: "a", direction: .next), "c", "b is gone: skipped")
        XCTAssertEqual(FavouriteRound.target(favourites: fav, alive: alive, current: "b", direction: .next), "a", "the speaking thread went away: next is the first")
    }

    func testNoFavouriteMeansNowhereToGoAndOneMeansItself() {
        XCTAssertNil(FavouriteRound.target(favourites: [], alive: ["a"], current: "a", direction: .next))
        XCTAssertNil(FavouriteRound.target(favourites: ["gone"], alive: ["a"], current: "a", direction: .previous))
        XCTAssertEqual(FavouriteRound.target(favourites: ["a"], alive: ["a"], current: "a", direction: .next), "a")
        let p = HeadsetCues.plan(.noFavourites, muted: false)
        XCTAssertEqual(p.cue, .notSent); XCTAssertNotNil(p.words)
        XCTAssertNil(HeadsetCues.plan(.noFavourites, muted: true).words)
    }

    func testPreviousMovesAndNextStartsOnlyWhileNothingIsRecordedAndNoMessageWaits() {
        var r = HeadsetButtonRules()
        // idle: next track starts a recording, previous track moves; while a line is read, next starts a recording and previous silences the reading
        XCTAssertEqual(r.handle(.nextTrack, at: 1, enabled: true, hasSpeakingThread: true, activity: .idle).action, .start)
        XCTAssertEqual(r.handle(.previousTrack, at: 1, enabled: true, hasSpeakingThread: true, activity: .idle).action, .moveNext)
        XCTAssertEqual(r.handle(.nextTrack, at: 1, enabled: true, hasSpeakingThread: true, activity: .reading).action, .start)
        XCTAssertEqual(r.handle(.previousTrack, at: 1, enabled: true, hasSpeakingThread: true, activity: .reading).action, .silence)
        for a in [HeadsetActivity.busy] {
            XCTAssertEqual(r.handle(.nextTrack, at: 1, enabled: true, hasSpeakingThread: true, activity: a).action, .nothing)
            XCTAssertEqual(r.handle(.previousTrack, at: 1, enabled: true, hasSpeakingThread: true, activity: a).action, .nothing)
        }
        XCTAssertEqual(r.handle(.previousTrack, at: 1, enabled: true, hasSpeakingThread: true, activity: .recording).action, .nothing)
        XCTAssertEqual(r.handle(.nextTrack, at: 1, enabled: true, hasSpeakingThread: true, activity: .holding).action, .cancel, "in the two seconds it cancels instead")
    }

    // the flow

    func testTheCallWayHangsUpByItselfAndThenDoesWhatTheSettingSays() {
        func run(spoke: Bool, sends: Bool) -> (FakeEffects, FakeCall, HeadsetFlowRunner) {
            let (r, e, c) = recording()
            r.send(.recordingTimeout(spoke: spoke, sends: sends))
            XCTAssertEqual(c.log.last, "end", "the app ends the call itself")
            XCTAssertFalse(e.log.contains("keepClip") || e.log.contains("sendClip") || e.log.contains("dropClip"), "only once the call is over")
            c.emit(.ended(byPerson: false)); c.emit(.audioDeactivated)
            XCTAssertEqual(e.log.last, "restoreWaiting"); XCTAssertEqual(r.flow.phase, .idle)
            return (e, c, r)
        }
        let kept = run(spoke: true, sends: false)
        XCTAssertTrue(kept.0.log.contains("keepClip")); XCTAssertFalse(kept.2.flow.isHolding, "kept text has no two seconds")
        let sent = run(spoke: true, sends: true)
        XCTAssertTrue(sent.0.log.contains("sendClip")); XCTAssertFalse(sent.0.log.contains("stopClip"), "sent at once, no window")
        let nothing = run(spoke: false, sends: false)
        XCTAssertTrue(nothing.0.log.contains("dropClip")); XCTAssertTrue(nothing.0.log.contains("cue nothingHeard"))
    }

    func testATimeoutOutsideARecordingDoesNothing() {
        let (r, e, _) = rig()
        r.send(.recordingTimeout(spoke: true, sends: true))
        XCTAssertTrue(e.log.isEmpty)
        let (r2, e2, _) = hungUp()
        let n = e2.log.count
        r2.send(.recordingTimeout(spoke: true, sends: true))
        XCTAssertEqual(e2.log.count, n)
        _ = r
    }

    func testTheOutcomesAndTheirWords() {
        XCTAssertEqual(HeadsetCues.plan(.keptNotSent, muted: false).cue, .notSent)
        XCTAssertNotNil(HeadsetCues.plan(.keptNotSent, muted: false).words)
        XCTAssertNil(HeadsetCues.plan(.keptNotSent, muted: true).words)
        XCTAssertEqual(HeadsetCues.plan(.agentStopped, muted: false).cue, .sent)
        XCTAssertEqual(HeadsetCues.plan(.nothingToStop, muted: false).cue, .notSent)
    }

    // MARK: the phrase that stops the agent

    func testTheDefaultAndTheCleaning() {
        XCTAssertEqual(StopPhrase.defaultPhrase, "Sierra Tango")
        XCTAssertEqual(StopPhrase.resolve(nil), "Sierra Tango")
        XCTAssertEqual(StopPhrase.resolve("  "), "Sierra Tango")
        XCTAssertEqual(StopPhrase.resolve("sierra,  tango"), "Sierra Tango", "the default in other case or punctuation is the default")
        XCTAssertEqual(StopPhrase.resolve("Quebec Zulu"), "Quebec Zulu")
    }

    func testTheTwoPhrasesMayNotBeTheSameOrShareAWord() {
        XCTAssertNil(StopPhrase.conflict(yes: nil, stop: nil), "Oscar Kilo and Sierra Tango")
        XCTAssertEqual(StopPhrase.conflict(yes: "Sierra Tango", stop: nil), .same)
        XCTAssertEqual(StopPhrase.conflict(yes: "tango yankee", stop: nil), .sharedWord("tango"))
        XCTAssertEqual(StopPhrase.conflict(yes: "Sierra Whiskey", stop: nil), .sharedWord("sierra"))
        XCTAssertEqual(StopPhrase.conflict(yes: nil, stop: "Kilo Papa"), .sharedWord("kilo"), "the other way round")
        XCTAssertEqual(StopPhrase.conflict(yes: nil, stop: "oscar kilo"), .same)
        XCTAssertNotNil(StopPhrase.conflict(yes: "Serra Foxtrot", stop: nil), "a word that sounds like one of the stop phrase")
        XCTAssertNil(StopPhrase.conflict(yes: "Victor Delta", stop: "Quebec Zulu"))
        XCTAssertFalse(StopPhrase.Conflict.same.message(yes: "A", stop: "B", forStop: true).isEmpty)
    }

    func testAConflictMakesTheStopPhraseInactiveNotSilentlyActive() {
        XCTAssertEqual(StopPhrase.inUse(stop: nil, yes: nil), "Sierra Tango")
        XCTAssertNil(StopPhrase.inUse(stop: nil, yes: "Tango Yankee"), "a saved yes phrase that clashes with the new default")
    }

    func testTheWholeMessageAsHeardOrBySoundIsThePhrase() {
        for ok in ["Sierra Tango", "sierra tango.", "Sierra, Tango!", "SIERRA  TANGO", "Serra Tango", "Sierra Tengo", "Cierra Tango"] {
            XCTAssertTrue(StopPhrase.matches(ok, phrase: "Sierra Tango"), ok)
        }
    }

    func testNearMissesStopNothing() {
        for no in ["Sierra", "Tango", "Sierra Tango Foxtrot", "stop sierra tango", "Sierra Leone", "Tierra Tango",
                   "the Sierra Tango project", "Sierra and Tango", "Oscar Kilo", "stop", "", "   ", "Sierra Tango Sierra Tango"] {
            XCTAssertFalse(StopPhrase.matches(no, phrase: "Sierra Tango"), "\"\(no)\"")
        }
    }

    func testAPhraseTheOwnerChoseIsMatchedTheSameWay() {
        XCTAssertTrue(StopPhrase.matches("quebec zulu", phrase: "Quebec Zulu"))
        XCTAssertFalse(StopPhrase.matches("Sierra Tango", phrase: "Quebec Zulu"))
    }

    // the message as heard

    private let speechSamples: [Float] = (0..<16000).map { 0.1 * sinf(Float($0) * 0.05) }
    private func outcome(_ text: String, samples: [Float]? = nil, stopPhrase: String? = "Sierra Tango") -> VoiceMessageOutcome {
        VoiceMessageOutcome(heard: text, samples: samples ?? speechSamples, guardOn: true, phrase: nil, stopPhrase: stopPhrase)
    }

    func testAWholeMessageThatIsThePhraseStopsTheAgentAndSendsNoText() {
        XCTAssertEqual(outcome("Sierra Tango."), .stopAgent)
        XCTAssertEqual(outcome("um serra tango"), .stopAgent, "by sound, with a filler taken out")
    }

    func testInsideALongerMessageTheWordsAreOrdinaryAndTheMessageIsSent() {
        for said in ["please Sierra Tango the build", "Sierra", "Sierra Tango Foxtrot"] {
            XCTAssertEqual(outcome(said), .send(words: said), said)
        }
    }

    func testANearSilentOrPhantomMessageIsDroppedBeforeAnyStop() {
        XCTAssertEqual(outcome("Sierra Tango", samples: [Float](repeating: 0, count: 16000)), .dropped(heard: "Sierra Tango", reason: .nearSilent))
        XCTAssertEqual(outcome("thank you"), .dropped(heard: "thank you", reason: .phantom))
    }

    func testNoStopPhraseInUseMeansNoStop() {
        XCTAssertEqual(outcome("Sierra Tango", stopPhrase: nil), .send(words: "Sierra Tango"))
    }

    func testThePhraseForYesStillWorksAndIsNotAStop() {
        XCTAssertEqual(outcome("oscar keelow"), .send(words: "Oscar Kilo"))
    }
}
