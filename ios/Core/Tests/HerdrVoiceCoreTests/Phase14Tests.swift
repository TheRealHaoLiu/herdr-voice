import XCTest
@testable import HerdrVoiceCore

/// the headset button's rules, recordings without a finger, the tones, the log file, the audio session with
/// the button, and the guard around engine exceptions. No network, no audio hardware.
final class Phase14Tests: XCTestCase {

    // MARK: the rules of the button

    private func decide(_ c: HeadsetCommand, at t: Double = 100, enabled: Bool = true, thread: Bool = true,
                        _ a: HeadsetActivity = .idle, rules r: inout HeadsetButtonRules) -> HeadsetAction {
        r.handle(c, at: t, enabled: enabled, hasSpeakingThread: thread, activity: a).action
    }

    // changed expectation: the double press starts; one press during a recording no longer sends (hanging up sends)
    func testTheDoublePressStartsAndOnePressDoesNothing() {
        var r = HeadsetButtonRules()
        XCTAssertEqual(decide(.nextTrack, at: 10, .idle, rules: &r), .start)
        XCTAssertEqual(decide(.toggle, at: 12, .recording, rules: &r), .nothing)
    }

    // changed expectation: play, pause and toggle do nothing in every state but holding, where they cancel
    func testPlayPauseAndToggleAreAllOnePressAndDoNothing() {
        for c in [HeadsetCommand.play, .pause, .toggle] {
            for a in [HeadsetActivity.idle, .reading, .recording, .busy] {
                var r = HeadsetButtonRules()
                let d = r.handle(c, at: 100, enabled: true, hasSpeakingThread: true, activity: a)
                XCTAssertEqual(d.action, .nothing, "\(c) while \(a)")
                XCTAssertTrue(d.reason.contains("send play and pause by themselves"), d.reason)
            }
            var r4 = HeadsetButtonRules()
            XCTAssertEqual(decide(c, .holding, rules: &r4), .cancel, "\(c)")
        }
        // a stream of unasked pauses, as a two-device headset sends, changes nothing
        var r = HeadsetButtonRules()
        for t in stride(from: 0.0, to: 30.0, by: 5.0) {
            for a in [HeadsetActivity.idle, .reading, .recording] { XCTAssertEqual(decide(.pause, at: t, a, rules: &r), .nothing) }
        }
        XCTAssertEqual(decide(.nextTrack, at: 31, .idle, rules: &r), .start)
    }

    func testTheWholeTableOfTheButton() {
        // (command, activity) -> action, with inCall false (changed expectation: one press does nothing while reading or recording); holding is checked for every command
        let table: [(HeadsetCommand, HeadsetActivity, HeadsetAction)] = [
            (.play, .idle, .nothing), (.play, .reading, .nothing), (.play, .recording, .nothing), (.play, .busy, .nothing),
            (.pause, .idle, .nothing), (.pause, .reading, .nothing), (.pause, .recording, .nothing), (.pause, .busy, .nothing),
            (.toggle, .idle, .nothing), (.toggle, .reading, .nothing), (.toggle, .recording, .nothing), (.toggle, .busy, .nothing),
            (.nextTrack, .idle, .start), (.nextTrack, .reading, .start), (.nextTrack, .recording, .cancel), (.nextTrack, .busy, .nothing),
            (.previousTrack, .idle, .moveNext), (.previousTrack, .reading, .silence), (.previousTrack, .recording, .nothing), (.previousTrack, .busy, .nothing),
        ]
        for (c, a, want) in table {
            var r = HeadsetButtonRules()
            XCTAssertEqual(r.handle(c, at: 100, enabled: true, hasSpeakingThread: true, activity: a).action, want, "\(c) while \(a)")
            var off = HeadsetButtonRules()
            XCTAssertEqual(off.handle(c, at: 100, enabled: false, hasSpeakingThread: true, activity: a).action, .nothing, "off: \(c) while \(a)")
            var none = HeadsetButtonRules()
            XCTAssertEqual(none.handle(c, at: 100, enabled: true, hasSpeakingThread: false, activity: a).action, .nothing, "no thread: \(c) while \(a)")
        }
        for c in HeadsetCommand.allCases {
            var r = HeadsetButtonRules()
            XCTAssertEqual(r.handle(c, at: 100, enabled: true, hasSpeakingThread: true, activity: .holding).action, .cancel, "holding: \(c)")
        }
        // in the call way the double press during a recording does nothing
        var r = HeadsetButtonRules()
        XCTAssertEqual(r.handle(.nextTrack, at: 100, enabled: true, hasSpeakingThread: true, activity: .recording, inCall: true).action, .nothing)
    }

    // the setting "one press starts a recording": only play, pause and toggle change; the whole table for both values
    func testTheWholeTableForBothValuesOfOnePressStarts() {
        let activities: [HeadsetActivity] = [.idle, .reading, .recording, .busy, .holding]
        for on in [false, true] {
            for c in HeadsetCommand.allCases {
                for a in activities {
                    for inCall in [false, true] {
                        var r = HeadsetButtonRules()
                        let got = r.handle(c, at: 100, enabled: true, hasSpeakingThread: true, activity: a, inCall: inCall, onePressStarts: on).action
                        var want: HeadsetAction
                        switch (c, a) {
                        case (_, .holding): want = .cancel
                        case (.previousTrack, .idle): want = .moveNext
                        case (.previousTrack, .reading): want = .silence
                        case (.nextTrack, .idle), (.nextTrack, .reading): want = .start
                        case (.nextTrack, .recording): want = inCall ? .nothing : .cancel
                        case (.play, _), (.pause, _), (.toggle, _):
                            switch a {
                            case .idle, .reading: want = on ? .start : .nothing
                            case .recording: want = on ? (inCall ? .nothing : .send) : .nothing
                            default: want = .nothing
                            }
                        default: want = .nothing
                        }
                        XCTAssertEqual(got, want, "one press starts \(on): \(c) while \(a), inCall \(inCall)")
                        // the setting off, or no speaking thread, never does anything
                        var off = HeadsetButtonRules()
                        XCTAssertEqual(off.handle(c, at: 100, enabled: false, hasSpeakingThread: true, activity: a, inCall: inCall, onePressStarts: on).action, .nothing)
                        var none = HeadsetButtonRules()
                        XCTAssertEqual(none.handle(c, at: 100, enabled: true, hasSpeakingThread: false, activity: a, inCall: inCall, onePressStarts: on).action, .nothing)
                    }
                }
            }
        }
        // the reasons say what happens
        var r = HeadsetButtonRules()
        XCTAssertTrue(r.handle(.pause, at: 1, enabled: true, hasSpeakingThread: true, activity: .idle, onePressStarts: true).reason.contains("starts a recording"))
        XCTAssertTrue(r.handle(.pause, at: 1, enabled: true, hasSpeakingThread: true, activity: .recording, onePressStarts: true).reason.contains("sends it"))
    }

    func testTheDoublePressDuringARecordingCancelsItAndNeverElse() {
        var r = HeadsetButtonRules()
        XCTAssertEqual(decide(.nextTrack, .recording, rules: &r), .cancel)
        // changed expectation: with nothing recorded the double press starts a recording (it used to move between favourite threads)
        XCTAssertEqual(decide(.nextTrack, .idle, rules: &r), .start)
        XCTAssertEqual(decide(.nextTrack, .reading, rules: &r), .start)
        XCTAssertEqual(decide(.nextTrack, .busy, rules: &r), .nothing)
    }

    // changed expectation: the triple press (previous track) now moves to the next starred thread (action moveNext)
    func testPreviousTrackMovesOnlyWhileNothingIsRecordedAndDoesNothingElse() {
        var r = HeadsetButtonRules()
        XCTAssertEqual(decide(.previousTrack, .idle, rules: &r), .moveNext)
        XCTAssertEqual(decide(.previousTrack, .reading, rules: &r), .silence)
        for a in [HeadsetActivity.recording, .busy] { XCTAssertEqual(decide(.previousTrack, a, rules: &r), .nothing) }
    }

    func testAPressWhileTranscribingOrSendingDoesNothing() {
        var r = HeadsetButtonRules()
        XCTAssertEqual(decide(.toggle, .busy, rules: &r), .nothing)
    }

    func testNothingHappensWithTheSettingOffOrWithNoSpeakingThread() {
        var r = HeadsetButtonRules()
        XCTAssertEqual(decide(.toggle, enabled: false, .idle, rules: &r), .nothing)
        XCTAssertEqual(decide(.toggle, at: 50, thread: false, .idle, rules: &r), .nothing)
        XCTAssertEqual(decide(.nextTrack, enabled: false, .recording, rules: &r), .nothing)
        // and the ignored ones did not count as presses
        XCTAssertEqual(decide(.nextTrack, at: 50.1, .idle, rules: &r), .start)
    }

    func testAPressLeavesTheDoublePressAlone() {
        // a press, then the headset's double press a moment later: the press did nothing, the double press cancels
        var r = HeadsetButtonRules()
        XCTAssertEqual(decide(.toggle, at: 0, .recording, rules: &r), .nothing)
        XCTAssertEqual(decide(.nextTrack, at: 0.2, .recording, rules: &r), .cancel)
    }

    // MARK: recordings with no finger

    func testAHeldRecordingEndsOnEveryEventAsBefore() {
        for e in [RecordingEvent.sceneChange, .noFinger, .systemInterruption] {
            XCTAssertTrue(RecordingGuard.ends(origin: .finger, locked: false, event: e), "\(e)")
        }
    }

    func testALockedRecordingWithAFingerOriginIsNotTouched() {
        for e in [RecordingEvent.sceneChange, .noFinger, .systemInterruption] {
            XCTAssertFalse(RecordingGuard.ends(origin: .finger, locked: true, event: e), "\(e)")
        }
    }

    func testRecordingsFromTheHeadsetAreNotEndedByTheScreenOrTheStuckGuard() {
        for o in [RecordingOrigin.headset] {
            XCTAssertFalse(RecordingGuard.ends(origin: o, locked: true, event: .sceneChange), "\(o)")
            XCTAssertFalse(RecordingGuard.ends(origin: o, locked: true, event: .noFinger), "\(o)")
            XCTAssertFalse(RecordingGuard.ends(origin: o, locked: false, event: .sceneChange), "\(o)")
            XCTAssertTrue(RecordingGuard.ends(origin: o, locked: true, event: .systemInterruption), "the system taking the audio ends it: \(o)")
        }
    }

    // MARK: the sounds

    func testThreeTonesAreValidWavAndClearlyDifferent() {
        var seen: [Double] = []
        for cue in Cue.allCases {
            let d = Tones.wav(cue)
            XCTAssertEqual(String(decoding: d.prefix(4), as: UTF8.self), "RIFF")
            XCTAssertEqual(String(decoding: d[8..<12], as: UTF8.self), "WAVE")
            let pcm = Tones.samples(cue)
            XCTAssertEqual(d.count, 44 + pcm.count * 2)
            XCTAssertEqual(Double(pcm.count) / Double(Tones.sampleRate), Tones.duration(cue), accuracy: 0.01)
            XCTAssertGreaterThan(pcm.map { abs($0) }.max() ?? 0, 0.3, "audible")
            XCTAssertLessThan(pcm.map { abs($0) }.max() ?? 2, 0.95, "no clipping")
            XCTAssertLessThan(Tones.duration(cue), 0.5, "short enough to be over before the person speaks")
            XCTAssertEqual(abs(pcm.first ?? 1), 0, accuracy: 0.01, "starts at zero: no click")
            XCTAssertEqual(abs(pcm.last ?? 1), 0, accuracy: 0.01, "ends at zero: no click")
            // pitch by zero crossings of the first 0.08 s
            let n = Int(0.08 * Double(Tones.sampleRate))
            var crossings = 0
            for i in 1..<n where (pcm[i - 1] < 0) != (pcm[i] < 0) { crossings += 1 }
            seen.append(Double(crossings) / 2 / 0.08)
        }
        XCTAssertEqual(Set(Cue.allCases.map { Tones.duration($0) }).count, 3, "three different lengths")
        // started high (about 1320 Hz), sent starts lower (660), notSent starts lowest (330)
        XCTAssertGreaterThan(seen[0], seen[1] * 1.5)
        XCTAssertGreaterThan(seen[1], seen[2] * 1.5)
    }

    func testWhatIsSaidWithEachOutcome() {
        XCTAssertEqual(HeadsetCues.plan(.recordingStarted, muted: false), .init(cue: .started, words: nil))
        // the spoken "Sent to ..." is gone; the sent tone stays
        XCTAssertEqual(HeadsetCues.plan(.sent, muted: false), .init(cue: .sent, words: nil))
        XCTAssertEqual(HeadsetCues.plan(.cancelled, muted: false).cue, .notSent)
        XCTAssertNil(HeadsetCues.plan(.cancelled, muted: false).words)
        XCTAssertNil(HeadsetCues.plan(.interrupted, muted: false).words)
        for o in [HeadsetOutcome.tooShort, .nothingHeard, .phantom, .deliveryFailed, .couldNotStart("The microphone would not start."), .callWayFailed] {
            let p = HeadsetCues.plan(o, muted: false)
            XCTAssertEqual(p.cue, .notSent, "\(o)")
            XCTAssertNotNil(p.words, "one short spoken reason for \(o)")
        }
    }

    func testMutingDropsTheWordsAndKeepsTheTones() {
        for o in [HeadsetOutcome.recordingStarted, .sent, .cancelled, .interrupted, .tooShort, .nothingHeard, .phantom, .deliveryFailed, .couldNotStart("x"), .callWayFailed] {
            XCTAssertNil(HeadsetCues.plan(o, muted: true).words, "\(o)")
            XCTAssertEqual(HeadsetCues.plan(o, muted: true).cue, HeadsetCues.plan(o, muted: false).cue, "\(o)")
        }
    }

    // MARK: the audio session with the button

    func testWaitingForTheButtonDoesNotMixAndTurningItOffGivesTheAudioBack() {
        var s = AudioSessionState(); _ = s.hold()
        let on = s.setButton(true)!
        XCTAssertEqual(on, .init(from: .keepingAlive, to: .keepingAlive, fromButton: false, toButton: true))
        XCTAssertTrue(on.toPausesOthers)
        XCTAssertFalse(on.tellOthersTheyMayResume)
        XCTAssertTrue(on.logText.contains("for the headset button"), on.logText)
        XCTAssertNil(s.setButton(true), "twice changes nothing")
        let off = s.setButton(false)!
        XCTAssertTrue(off.tellOthersTheyMayResume, "the other apps are told when the app lets go of the button")
    }

    func testTheButtonOnlyChangesHowWaitingTreatsOthers() {
        var s = AudioSessionState(); _ = s.hold(); _ = s.setButton(true)
        let reading = s.setReading(true)!
        XCTAssertEqual(reading.from, .keepingAlive); XCTAssertEqual(reading.to, .readingLine)
        XCTAssertFalse(reading.tellOthersTheyMayResume)
        let end = s.setReading(false)!
        XCTAssertEqual(end.to, .keepingAlive)
        XCTAssertTrue(end.toButton)
        XCTAssertFalse(end.tellOthersTheyMayResume, "after a line the app still holds the button: nobody resumes")
        let gone = s.release()!
        XCTAssertTrue(gone.tellOthersTheyMayResume, "the quiet time ends it all and tells the others")
    }

    func testWithTheButtonOffNothingIsDifferentFromBefore() {
        var s = AudioSessionState()
        XCTAssertEqual(s.hold(), .init(from: nil, to: .keepingAlive))
        XCTAssertEqual(s.hold()?.logText, nil)
        var t = AudioSessionState(); _ = t.hold()
        XCTAssertEqual(t.setReading(true)!.logText, "audio session: keeping alive -> reading a line (others paused)")
    }

    // MARK: the engine guard and the stop that races a start

    func testAnObjectiveCExceptionIsCaughtAndBecomesAnError() {
        XCTAssertThrowsError(try ExceptionGuard.run {
            NSException(name: NSExceptionName("com.apple.coreaudio.avfaudio"), reason: "required condition is false: format.sampleRate == hwFormat.sampleRate", userInfo: nil).raise()
        }) { e in
            XCTAssertTrue(e is EngineException)
            XCTAssertTrue((e as? EngineException)?.text.contains("format.sampleRate") ?? false)
        }
        XCTAssertNoThrow(try ExceptionGuard.run { })
        struct Mine: Error {}
        XCTAssertThrowsError(try ExceptionGuard.run { throw Mine() }) { XCTAssertTrue($0 is Mine) }
    }

    func testAStopFromAnEarlierTurnCannotSwitchOffALaterOne() {
        var t = MicTurn()
        let first = t.begin()
        let ticket = t.current                 // a stop is asked for in turn 1 ...
        XCTAssertTrue(t.mayTearDown(turn: ticket))
        let second = t.begin()                 // ... but the next recording starts before it runs
        XCTAssertNotEqual(first, second)
        XCTAssertFalse(t.mayTearDown(turn: ticket), "the late stop must leave the new microphone alone")
        XCTAssertTrue(t.mayTearDown(turn: t.current))
    }

    // MARK: the log file

    func testScrubRemovesQuotedWordsAndNames() {
        let line = "speak thread=t1 seq=4 kind=line text=\"Skip the slow tests for now.\" and heard \"thank you\""
        let out = LogScrub.forFile(line)
        XCTAssertFalse(out.contains("slow"), out); XCTAssertFalse(out.contains("thank"), out)
        XCTAssertTrue(out.contains("thread=t1 seq=4"), out)
        XCTAssertEqual(LogScrub.forFile("wake: trying Kitchen Mini again", hide: ["Kitchen Mini", "ab"]), "wake: trying <name> again")
        XCTAssertEqual(LogScrub.forFile("no words here"), "no words here")
        XCTAssertFalse(LogScrub.forFile("open \"never closed words").contains("words"))
        // the notice the app logs quotes what was heard with typographic quotes
        let notice = LogScrub.forFile("notice: I heard \u{201C}thank you\u{201D}. Not sent. The word for yes is \u{201C}Oscar Kilo\u{201D}.")
        XCTAssertFalse(notice.contains("thank"), notice); XCTAssertFalse(notice.contains("Oscar"), notice)
        XCTAssertTrue(notice.contains("Not sent."), notice)
    }

    func testTheRollingLogNeverGrowsPastItsLimit() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hv-roll-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = RollingLog(directory: dir, name: "events.log", limit: 2000)
        for i in 0..<400 { log.append("line \(i) " + String(repeating: "x", count: 30)) }
        let size = { (u: URL) in (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0 }
        XCTAssertLessThanOrEqual(size(log.current) + size(log.previous), 2000)
        XCTAssertGreaterThan(size(log.previous), 0, "the older half is kept")
        let text = try String(contentsOf: log.current, encoding: .utf8)
        XCTAssertTrue(text.contains("line 399 "), "the newest line is there")
        XCTAssertFalse(text.contains("line 0 "), "the oldest is gone")
    }

}
