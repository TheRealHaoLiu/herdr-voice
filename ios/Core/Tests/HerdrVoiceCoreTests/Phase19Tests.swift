import XCTest
@testable import HerdrVoiceCore

/// idle silence off the headset with cues on it, drafts per thread, and where the conversation is scrolled. No audio, no network.
final class Phase19Tests: XCTestCase {

    // MARK: idle silence off the headset

    /// The whole table: off the Bluetooth route only while keeping alive, with the button wanted, the setting on, and no cue sounding.
    func testIdleSilenceRouteTable() {
        for m in [nil] + AudioMode.allCases.map(Optional.some) {
            for button in [false, true] {
                for on in [false, true] {
                    for cue in [false, true] {
                        let want = on && button && m == .keepingAlive && !cue
                        XCTAssertEqual(IdleSilenceRoute.onPhoneSpeaker(mode: m, button: button, switchOn: on, cueSounding: cue), want,
                                       "\(String(describing: m)) button \(button) setting \(on) cue \(cue)")
                    }
                }
            }
        }
    }

    /// The same table through the state itself, reached by its own steps.
    func testTheStateAnswersTheTableInEveryCombination() {
        for held in [false, true] {
            for reading in [false, true] {
                for recording in [false, true] {
                    for button in [false, true] {
                        for on in [false, true] {
                            for cue in [false, true] {
                                var s = AudioSessionState(idleSilenceOnSpeaker: on)
                                if held { _ = s.hold() }
                                _ = s.setButton(button)
                                if reading { _ = s.setReading(true) }
                                if recording { _ = s.setRecording(true) }
                                if cue { _ = s.beginCue() }
                                let keeping = held && !reading && !recording
                                XCTAssertEqual(s.silenceOnSpeaker, keeping && button && on && !cue,
                                               "held \(held) reading \(reading) recording \(recording) button \(button) setting \(on) cue \(cue)")
                            }
                        }
                    }
                }
            }
        }
    }

    private func waitingForTheButton(setting: Bool = true) -> AudioSessionState {
        var s = AudioSessionState(idleSilenceOnSpeaker: setting); _ = s.hold(); _ = s.setButton(true)
        return s
    }

    func testWithTheSettingOnTheWaitingSilenceGoesToTheSpeakerWhenTheButtonIsWanted() {
        var s = AudioSessionState(idleSilenceOnSpeaker: true)
        XCTAssertEqual(s.hold(), .init(from: nil, to: .keepingAlive), "no button: the silence is where it always was")
        let c = s.setButton(true)!
        XCTAssertEqual(c, .init(from: .keepingAlive, to: .keepingAlive, fromButton: false, toButton: true, fromSpeaker: false, toSpeaker: true))
        XCTAssertEqual(c.logText, "audio session: keeping alive -> keeping alive for the headset button, silence on the phone's speaker (others paused)")
    }

    func testTurningTheSettingOffOrOnIsAChange() {
        var s = waitingForTheButton()
        let off = s.setIdleSilenceOnSpeaker(false)!
        XCTAssertTrue(off.fromSpeaker); XCTAssertFalse(off.toSpeaker)
        XCTAssertFalse(off.tellOthersTheyMayResume, "still the player: nobody resumes")
        XCTAssertNil(s.setIdleSilenceOnSpeaker(false), "twice changes nothing")
        XCTAssertTrue(s.setIdleSilenceOnSpeaker(true)!.toSpeaker)
        var idle = AudioSessionState()
        XCTAssertNil(idle.setIdleSilenceOnSpeaker(true), "nothing held: the setting is kept, the session is not touched")
        XCTAssertTrue(idle.idleSilenceOnSpeaker)
    }

    func testACueLetsTheSilenceOntoTheHeadsetAndItsEndTakesItBack() {
        var s = waitingForTheButton()
        let (id, begin) = s.beginCue()
        XCTAssertEqual(begin, .init(from: .keepingAlive, to: .keepingAlive, fromButton: true, toButton: true, fromSpeaker: true, toSpeaker: false))
        XCTAssertTrue(s.isSounding(id))
        let end = s.endCue(id)!
        XCTAssertEqual(end, .init(from: .keepingAlive, to: .keepingAlive, fromButton: true, toButton: true, fromSpeaker: false, toSpeaker: true))
        XCTAssertNil(s.endCue(id), "ending it twice changes nothing")
        XCTAssertFalse(s.isSounding(id))
    }

    func testACueWithTheSettingOffChangesNothing() {
        var s = waitingForTheButton(setting: false)
        let (id, begin) = s.beginCue()
        XCTAssertNil(begin, "the silence already plays where the cue will: nothing to move, nothing to wait for")
        XCTAssertNil(s.endCue(id))
    }

    func testALaterCueTakesThePlaceOfAnEarlierOneAndOnlyItsEndCounts() {
        var s = waitingForTheButton()
        let (first, _) = s.beginCue()
        let (second, again) = s.beginCue()
        XCTAssertNil(again, "already on the headset")
        XCTAssertNil(s.endCue(first), "the earlier cue's words finishing late does not cut the later cue short")
        XCTAssertTrue(s.silenceOnSpeaker == false && s.isSounding(second))
        XCTAssertNotNil(s.endCue(second))
        XCTAssertTrue(s.silenceOnSpeaker)
    }

    func testAPressOrTheCallEndsWhateverCueSounds() {
        var s = waitingForTheButton()
        let (id, _) = s.beginCue()
        XCTAssertTrue(s.endAnyCue()!.toSpeaker)
        XCTAssertNil(s.endCue(id), "its own end later is nothing")
        XCTAssertNil(s.endAnyCue(), "nothing sounding: nothing to end")
    }

    func testReleasingTheSessionEndsTheCueSoItCannotStayOn() {
        var s = waitingForTheButton()
        let (id, _) = s.beginCue()
        _ = s.release()
        XCTAssertFalse(s.cueSounding)
        XCTAssertNil(s.endCue(id))
        _ = s.hold()
        XCTAssertTrue(s.silenceOnSpeaker, "taken again later: the silence goes back to the speaker")
    }

    /// A reading that starts while a cue sounds is the reading of today: same mode, same treatment of other apps, and the cue
    /// ending in the middle of it changes nothing. After the reading the silence goes where the cue says.
    func testAReadingDuringACueIsExactlyAsBefore() {
        var plain = AudioSessionState(); _ = plain.hold(); _ = plain.setButton(true)
        let plainReading = plain.setReading(true)!
        var s = waitingForTheButton()
        let (id, _) = s.beginCue()
        let reading = s.setReading(true)!
        XCTAssertEqual(reading, plainReading, "the reading's change is the one it always was")
        XCTAssertNil(s.endCue(id), "the cue ends during the reading: nothing changes for the reading")
        let back = s.setReading(false)!
        XCTAssertEqual(back.to, .keepingAlive); XCTAssertTrue(back.toSpeaker, "and after it the silence is on the speaker again")
        XCTAssertFalse(back.tellOthersTheyMayResume)
    }

    func testAReadingThatEndsWhileTheCueStillSoundsKeepsTheHeadset() {
        var s = waitingForTheButton()
        _ = s.setReading(true)
        let (id, begin) = s.beginCue()
        XCTAssertNil(begin, "a reading already has the Bluetooth route")
        let back = s.setReading(false)!
        XCTAssertFalse(back.toSpeaker, "the cue still sounds")
        XCTAssertTrue(s.endCue(id)!.toSpeaker)
    }

    func testARecordingDuringACueIsExactlyAsBefore() {
        var plain = AudioSessionState(); _ = plain.hold(); _ = plain.setButton(true)
        let plainRec = plain.setRecording(true)!
        var s = waitingForTheButton()
        let (id, _) = s.beginCue()
        XCTAssertEqual(s.setRecording(true)!, plainRec)
        XCTAssertNil(s.endCue(id))
        XCTAssertTrue(s.setRecording(false)!.toSpeaker)
    }

    func testWithoutTheSettingEveryOldLogLineStaysTheSame() {
        var s = AudioSessionState(); _ = s.hold()
        XCTAssertEqual(s.setButton(true)!.logText, "audio session: keeping alive -> keeping alive for the headset button (others paused)")
    }

    func testTheOutputHasLeftThePhoneOnlyWhenSomethingElseHasIt() {
        XCTAssertFalse(CueRoute.leftThePhone(outputs: []), "no output known yet")
        XCTAssertFalse(CueRoute.leftThePhone(outputs: ["Speaker"]))
        XCTAssertFalse(CueRoute.leftThePhone(outputs: ["Receiver"]))
        XCTAssertFalse(CueRoute.leftThePhone(outputs: ["Speaker", "Receiver"]))
        XCTAssertTrue(CueRoute.leftThePhone(outputs: ["BluetoothA2DPOutput"]))
        XCTAssertTrue(CueRoute.leftThePhone(outputs: ["Headphones"]))
        XCTAssertTrue(CueRoute.leftThePhone(outputs: ["BluetoothHFP"]))
        XCTAssertEqual(CueRoute.waitLimit, 2.0, "the output took up to 1.4 s on a real phone: a wait of 2 s covers it")
        XCTAssertGreaterThan(CueRoute.waitLimit, 1.4)
    }

    // MARK: drafts

    private let t0 = Date(timeIntervalSince1970: 1_700_000_000)

    func testOneDraftPerThread() {
        var d = Drafts()
        XCTAssertNil(d.text(for: "a"))
        XCTAssertTrue(d.set("half a thought", for: "a", now: t0))
        XCTAssertTrue(d.set("another", for: "b", now: t0))
        XCTAssertEqual(d.text(for: "a"), "half a thought")
        XCTAssertEqual(d.text(for: "b"), "another")
        XCTAssertTrue(d.set("half a thought, finished", for: "a", now: t0))
        XCTAssertEqual(d.text(for: "a"), "half a thought, finished")
        XCTAssertEqual(d.count, 2)
    }

    func testAnEmptiedFieldIsNoDraft() {
        var d = Drafts()
        d.set("x", for: "a", now: t0)
        XCTAssertTrue(d.set("", for: "a", now: t0))
        XCTAssertNil(d.text(for: "a"))
        XCTAssertFalse(d.set("", for: "a", now: t0), "nothing to remove")
        XCTAssertEqual(d.count, 0)
    }

    func testWhatIsTypedIsKeptAsTyped() {
        var d = Drafts()
        d.set("  two spaces first\nand a second line ", for: "a", now: t0)
        XCTAssertEqual(d.text(for: "a"), "  two spaces first\nand a second line ")
    }

    func testClearRemovesOnlyThatThread() {
        var d = Drafts()
        d.set("x", for: "a", now: t0); d.set("y", for: "b", now: t0)
        XCTAssertTrue(d.clear("a"))
        XCTAssertFalse(d.clear("a"))
        XCTAssertNil(d.text(for: "a")); XCTAssertEqual(d.text(for: "b"), "y")
    }

    func testDraftsOlderThanThirtyDaysAreDropped() {
        var d = Drafts()
        let day = 86_400.0
        d.set("old", for: "old", now: t0)
        d.set("edge", for: "edge", now: t0.addingTimeInterval(1))
        d.set("new", for: "new", now: t0.addingTimeInterval(20 * day))
        XCTAssertEqual(Drafts.keepDays, 30)
        let now = t0.addingTimeInterval(30 * day)
        XCTAssertEqual(d.prune(now: now), 0, "exactly thirty days old is kept")
        XCTAssertEqual(d.prune(now: now.addingTimeInterval(0.5)), 1)
        XCTAssertNil(d.text(for: "old"))
        XCTAssertEqual(d.text(for: "edge"), "edge")
        XCTAssertEqual(d.text(for: "new"), "new")
    }

    func testTheAgeIsThatOfTheLastRealChange() {
        var d = Drafts()
        let day = 86_400.0
        d.set("x", for: "a", now: t0)
        XCTAssertFalse(d.set("x", for: "a", now: t0.addingTimeInterval(29 * day)), "the same text again is not a change")
        XCTAssertEqual(d.prune(now: t0.addingTimeInterval(31 * day)), 1, "so it is still as old as its last change")
        d.set("y", for: "b", now: t0)
        d.set("y!", for: "b", now: t0.addingTimeInterval(29 * day))
        XCTAssertEqual(d.prune(now: t0.addingTimeInterval(31 * day)), 0, "an edit makes it new")
    }

    func testDraftsSurviveBeingStored() {
        var d = Drafts()
        d.set("first", for: "m1|t1", now: t0)
        d.set("zweite Zeile\n二", for: "m1|t2", now: t0.addingTimeInterval(5))
        let back = Drafts.decode(d.encoded())
        XCTAssertEqual(back, d)
        XCTAssertEqual(back.text(for: "m1|t2"), "zweite Zeile\n二")
    }

    func testNothingOrSomethingUnreadableStoredIsNoDrafts() {
        XCTAssertEqual(Drafts.decode(nil), Drafts())
        XCTAssertEqual(Drafts.decode(Data("not json".utf8)), Drafts())
        XCTAssertEqual(Drafts.decode(Data()), Drafts())
    }

    // MARK: where the conversation is scrolled

    private func scrolledUp() -> ConversationFollow {
        var f = ConversationFollow()
        _ = f.handle(.opened)
        _ = f.handle(.moved(distance: 600, by: .person))
        return f
    }

    func testOpeningGoesToTheNewestLineWithNoButton() {
        var f = ConversationFollow()
        XCTAssertEqual(f.handle(.opened), .toEnd(animated: false))
        XCTAssertTrue(f.following); XCTAssertFalse(f.showsButton)
    }

    func testLateContentWhileAtTheBottomKeepsTheViewThere() {
        var f = ConversationFollow()
        _ = f.handle(.opened)
        // records read after the thread opened, a written text under a bubble, a picture: the end moves away by itself
        XCTAssertEqual(f.handle(.moved(distance: 900, by: .still)), .toEnd(animated: false))
        XCTAssertTrue(f.following); XCTAssertFalse(f.showsButton)
        XCTAssertEqual(f.handle(.moved(distance: 0, by: .still)), .none)
        XCTAssertEqual(f.handle(.newAgentLine), .none, "the growth of the content keeps it at the end")
        XCTAssertEqual(f.handle(.moved(distance: 120, by: .still)), .toEnd(animated: false))
        XCTAssertFalse(f.showsDot)
    }

    func testWithinTheSmallDistanceIsAtTheBottom() {
        var f = ConversationFollow()
        _ = f.handle(.opened)
        XCTAssertEqual(f.handle(.moved(distance: ConversationFollow.nearEnd, by: .person)), .none)
        XCTAssertTrue(f.following, "a finger that rests a few points short of the end is still at the bottom")
        XCTAssertFalse(f.showsButton)
        _ = f.handle(.moved(distance: ConversationFollow.nearEnd + 1, by: .person))
        XCTAssertFalse(f.following)
        XCTAssertTrue(f.showsButton)
    }

    func testScrolledUpNothingThatArrivesPullsTheViewDown() {
        var f = scrolledUp()
        XCTAssertTrue(f.showsButton); XCTAssertFalse(f.showsDot)
        XCTAssertEqual(f.handle(.moved(distance: 900, by: .still)), .none, "content grew below")
        XCTAssertEqual(f.handle(.newAgentLine), .none)
        XCTAssertEqual(f.handle(.settled), .none)
        XCTAssertFalse(f.following)
        XCTAssertTrue(f.showsButton)
        XCTAssertTrue(f.showsDot, "a new line arrived while scrolled up")
    }

    func testThePersonsOwnActionsReturnToTheBottom() {
        for e in [ConversationFollow.Event.ownSend, .recordingStarted, .jumpTapped] {
            var f = scrolledUp()
            _ = f.handle(.newAgentLine)
            XCTAssertEqual(f.handle(e), .toEnd(animated: true), "\(e)")
            XCTAssertTrue(f.following); XCTAssertFalse(f.showsButton, "\(e)"); XCTAssertFalse(f.showsDot)
        }
    }

    func testTheJumpIsNotCutShortOnItsWayAndIsFinishedWhenItRests() {
        var f = scrolledUp()
        XCTAssertEqual(f.handle(.jumpTapped), .toEnd(animated: true))
        XCTAssertEqual(f.handle(.moved(distance: 400, by: .animating)), .none, "on its way: left alone")
        XCTAssertFalse(f.showsButton, "the button goes at the tap")
        XCTAssertEqual(f.handle(.moved(distance: 80, by: .animating)), .none)
        // the lazy list grew while it moved: at rest it is still short of the end, so it goes the rest of the way
        XCTAssertEqual(f.handle(.settled), .toEnd(animated: false))
        XCTAssertEqual(f.handle(.moved(distance: 0, by: .still)), .none)
        XCTAssertEqual(f.handle(.settled), .none)
    }

    func testScrollingBackDownByHandIsAtTheBottomAgain() {
        var f = scrolledUp()
        _ = f.handle(.newAgentLine)
        XCTAssertEqual(f.handle(.moved(distance: 10, by: .person)), .none)
        XCTAssertTrue(f.following); XCTAssertFalse(f.showsButton); XCTAssertFalse(f.showsDot, "the dot goes once the newest line is seen")
        XCTAssertEqual(f.handle(.moved(distance: 300, by: .still)), .toEnd(animated: false), "and follows the end again")
    }

    func testOnlyThePersonLeavesTheBottom() {
        var f = ConversationFollow()
        _ = f.handle(.opened)
        XCTAssertEqual(f.handle(.moved(distance: 500, by: .animating)), .none)
        XCTAssertTrue(f.following, "a scroll the app made is not the person scrolling up")
        XCTAssertEqual(f.handle(.settled), .toEnd(animated: false))
    }

    func testNoButtonWithNowhereToJump() {
        var f = scrolledUp()
        XCTAssertEqual(f.handle(.moved(distance: 0, by: .still)), .none, "the content shrank to fit")
        XCTAssertFalse(f.showsButton); XCTAssertTrue(f.following)
    }

    func testDistanceFromTheEnd() {
        XCTAssertEqual(ConversationFollow.distanceFromEnd(contentHeight: 2000, viewportHeight: 500, offsetY: 1500), 0)
        XCTAssertEqual(ConversationFollow.distanceFromEnd(contentHeight: 2000, viewportHeight: 500, offsetY: 1000), 500)
        XCTAssertEqual(ConversationFollow.distanceFromEnd(contentHeight: 2000, viewportHeight: 500, offsetY: 1520), 0, "a bounce past the end")
        XCTAssertEqual(ConversationFollow.distanceFromEnd(contentHeight: 300, viewportHeight: 500, offsetY: 0), 0, "shorter than the view")
        XCTAssertEqual(ConversationFollow.distanceFromEnd(contentHeight: 2000, viewportHeight: 500, offsetY: 1500, insetBottom: 30), 30)
        XCTAssertEqual(ConversationFollow.distanceFromEnd(contentHeight: 300, viewportHeight: 500, offsetY: -20, insetTop: 20), 0)
    }
}
