import XCTest
@testable import HerdrVoiceCore

/// No network: records, words, speaking rules.
final class RecordLineTests: XCTestCase {
    func testEveryKindParses() {
        let agent = RecordLine.parse("1\t1790000000\tagent\t-\t-\thello")
        XCTAssertEqual(agent, RecordLine(seq: 1, at: 1790000000, who: .agent, words: "hello"))
        XCTAssertNil(agent?.fromTerminal)
        let announce = RecordLine.parse("2\t1790000001\tannounce\t-\t-\tdone")
        XCTAssertEqual(announce?.who, .announce)
        XCTAssertTrue(announce?.isAgent == true)
        let me = RecordLine.parse("3\t1790000002\tme\tphone-1\t-\tmy words")
        XCTAssertEqual(me?.who, .me); XCTAssertEqual(me?.device, "phone-1"); XCTAssertFalse(me?.isAgent ?? true)
        XCTAssertNil(me?.fromTerminal)
        let relayed = RecordLine.parse("4\t1790000003\tagent\tt7\t-\tfrom another")
        XCTAssertEqual(relayed?.fromTerminal, "t7")
        let relayedAnnounce = RecordLine.parse("5\t1790000004\tannounce\tt7\t/x/files/t1/5-a.png\tloud")
        XCTAssertEqual(relayedAnnounce?.fromTerminal, "t7"); XCTAssertEqual(relayedAnnounce?.file, "/x/files/t1/5-a.png")
    }
    func testFirstVersionLinesStillParse() {
        let text = "1\t1780000000\tagent\t-\t-\tfirst\n2\t1780000010\tme\tdev1\t-\tmine\n3\t1780000020\tagent\t-\t/p/f/3-pic.png\tpicture\n"
        let lines = RecordLine.parseAll(text)
        XCTAssertEqual(lines.map(\.seq), [1, 2, 3])
        XCTAssertEqual(lines.map(\.who), [.agent, .me, .agent])
        XCTAssertEqual(lines[2].file, "/p/f/3-pic.png")
    }
    func testUnknownKindOrDamageIsSkipped() {
        XCTAssertNil(RecordLine.parse("1\t1\tshout\t-\t-\tx"))
        XCTAssertNil(RecordLine.parse("junk"))
    }
    func testKeepNoneInTheConfigText() {
        XCTAssertEqual(Retention(keep: Retention.none, days: 7).configText, "KEEP=none\nDAYS=7\n")
        XCTAssertEqual(Retention(keep: 50, days: 0).configText, "KEEP=50\nDAYS=0\n")
        XCTAssertTrue(Retention(keep: -5).keepsNone)
    }
}

final class PhraseBySoundTests: XCTestCase {
    func testMisspeltPhraseAsAWholeMessageIsRecognised() {
        for v in ["Oscar Keelow", "oskar kelow", "Oscar Kilow.", "Oscar Quilo", "Oskar Keelo", "oscar kilo", "Oscar, Kilo."] {
            XCTAssertEqual(VoiceGuard.normaliseKeyword(v), "Oscar Kilo", v)
        }
    }
    func testOtherThingsAreNotTakenForIt() {
        for v in ["Oscar", "Kilo", "okay", "yeah", "Oscar Wilde", "Oscar is here", "Oscar Kilo Charlie", "kilo oscar", "Oscar Kyle is here"] {
            XCTAssertNotEqual(VoiceGuard.normaliseKeyword(v), "Oscar Kilo", v)
        }
        XCTAssertEqual(VoiceGuard.normaliseKeyword("Oscar"), "Oscar")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("Oscar Wilde"), "Oscar Wilde")
    }
    func testInsideALongerMessageOnlyTheKnownSpellingsAreRecognised() {
        XCTAssertEqual(VoiceGuard.normaliseKeyword("run it, Oscar Keelow"), "run it, Oscar Keelow")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("run it, Oscar Kilo"), "run it, Oscar Kilo")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("run it, oscar, kilo"), "run it, Oscar Kilo")
    }
    func testAChosenPhraseIsMatchedBySoundToo() {
        for v in ["tango yankey", "Tengo Yankee", "Tango Yankee.", "tango yanky"] {
            XCTAssertEqual(VoiceGuard.normaliseKeyword(v, phrase: "Tango Yankee"), "Tango Yankee", v)
        }
        XCTAssertEqual(VoiceGuard.normaliseKeyword("tango", phrase: "Tango Yankee"), "tango")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("yankee", phrase: "Tango Yankee"), "yankee")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("tango foxtrot", phrase: "Tango Yankee"), "tango foxtrot")
        // a short word is only taken when spelt the same
        XCTAssertEqual(VoiceGuard.normaliseKeyword("us", phrase: "yes"), "us")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("Yes.", phrase: "yes"), "yes")
    }
    func testJudgeUsesIt() {
        let loud = (0..<16000).map { Float(sin(Double($0) * 0.0785)) * 0.1 }
        XCTAssertEqual(VoiceGuard.judge(transcript: "oscar keelow", samples: loud), .send("Oscar Kilo"))
    }
}

final class TidyingTests: XCTestCase {
    func testTheGuardLeavesTidyingToTheMachine() {
        let loud = (0..<16000).map { Float(sin(Double($0) * 0.0785)) * 0.1 }
        XCTAssertEqual(VoiceGuard.judge(transcript: "um so uh run the the tests", samples: loud), .send("um so uh run the the tests"))
        // sounds that are never words do not hide the phrase for yes or a phantom
        XCTAssertEqual(VoiceGuard.judge(transcript: "um oscar keelow", samples: loud), .send("Oscar Kilo"))
        XCTAssertEqual(VoiceGuard.judge(transcript: "uh, thank you", samples: loud), .drop(heard: "thank you", reason: .phantom))
        XCTAssertEqual(VoiceGuard.withoutSounds("Um, run it, uhm, now. Erm"), "run it, now.")
        XCTAssertEqual(VoiceGuard.withoutSounds("I like the umbrella"), "I like the umbrella")
        XCTAssertEqual(VoiceGuard.droppedNotice(heard: "", reason: .nearSilent), "I heard nothing clear. Not sent. The word for yes is \u{201C}Oscar Kilo\u{201D}.")
    }
}

final class InterruptionRuleTests: XCTestCase {
    func testAFirstReadingGivesANote() {
        let p = PlayingLine(text: "one two three four five six", heardText: "one two three", firstReading: true)
        let i = Interruption.forTalkingOver(playing: p, queuedLines: 2)
        XCTAssertEqual(i?.heardTail, "one two three")
        XCTAssertEqual(i?.unheardLines, 2)
        let call = HearCall.message(terminal: "t1", device: "d", words: "stop", typed: false, interruption: i)
        XCTAssertEqual(call.arguments.suffix(2), ["--unheard", "2"])
        XCTAssertTrue(String(decoding: call.input ?? Data(), as: UTF8.self).contains("interrupted\tone two three\n"))
    }
    func testAReplayGivesNoCutOffNote() {
        let p = PlayingLine(text: "one two three four five six", heardText: "one two three", firstReading: false)
        XCTAssertNil(Interruption.forTalkingOver(playing: p, queuedLines: 0))
        let call = HearCall.message(terminal: "t1", device: "d", words: "stop", typed: true,
                                    interruption: Interruption.forTalkingOver(playing: p, queuedLines: 0))
        XCTAssertEqual(call.arguments, ["--stdin", "--terminal", "t1", "--device", "d", "--typed"])
        XCTAssertEqual(String(decoding: call.input ?? Data(), as: UTF8.self), "words\tstop\n")
    }
    func testAFinishedLineAndAStartedLineWithNothingHeard() {
        XCTAssertNil(Interruption.forTalkingOver(playing: PlayingLine(text: "a b", heardText: "a b", firstReading: true), queuedLines: 0))
        XCTAssertEqual(Interruption.forTalkingOver(playing: PlayingLine(text: "a b", heardText: "", firstReading: true), queuedLines: 0)?.unheardLines, 1)
        XCTAssertNil(Interruption.forTalkingOver(playing: nil, queuedLines: 0))
        XCTAssertEqual(Interruption.forTalkingOver(playing: nil, queuedLines: 3)?.unheardLines, 3)
    }
}

final class SpeakingRuleTests: XCTestCase {
    func testTheSpeakingThreadKeepsSpeakingAfterTheListIsShownAndMovesWhenAnotherIsOpened() {
        var s = SpeakingState()
        XCTAssertNil(s.open("A"))
        s.showList()
        XCTAssertEqual(s.speakingThread, "A")
        XCTAssertEqual(SpeakingRules.decide(ArrivingLine(thread: "A"), state: s), .speak)
        XCTAssertEqual(SpeakingRules.decide(ArrivingLine(thread: "B"), state: s), .leaveUnheard)
        XCTAssertEqual(s.open("B"), "A", "A's voice stops at once")
        XCTAssertEqual(s.speakingThread, "B")
        XCTAssertEqual(SpeakingRules.decide(ArrivingLine(thread: "A"), state: s), .leaveUnheard)
        XCTAssertEqual(SpeakingRules.decide(ArrivingLine(thread: "B"), state: s), .speak)
        XCTAssertNil(s.open("B"))
        s.close("B")
        XCTAssertNil(s.speakingThread)
        XCTAssertEqual(SpeakingRules.decide(ArrivingLine(thread: "B"), state: s), .leaveUnheard, "nobody speaks")
    }
    func testMuteSilencesEverythingAndTurningItOffReadsTheSpeakingThread() {
        var s = SpeakingState(speakingThread: "A", muted: false, announcements: true)
        XCTAssertNil(s.setMuted(true))
        XCTAssertEqual(SpeakingRules.decide(ArrivingLine(thread: "A"), state: s), .leaveUnheard)
        XCTAssertEqual(SpeakingRules.decide(ArrivingLine(thread: "C", isAnnouncement: true), state: s), .leaveUnheard)
        XCTAssertEqual(s.setMuted(false), "A")
        XCTAssertNil(s.setMuted(false), "already off")
        XCTAssertEqual(SpeakingRules.decide(ArrivingLine(thread: "A"), state: s), .speak)
    }
    func testAnAnnouncementDoesNotPassEarlierLinesOfItsOwnThread() {
        // a thread opened with unheard lines, some of them announcements: they are read in the record's order
        var q = SpeechQueue()
        q.add(.init(thread: "A", seq: 1, text: "one"), .speak)
        q.add(.init(thread: "A", seq: 2, text: "A. two"), .speakNext)
        q.add(.init(thread: "A", seq: 3, text: "three"), .speak)
        q.add(.init(thread: "A", seq: 4, text: "A. four"), .speakNext)
        XCTAssertEqual(q.pending.map(\.seq), [1, 2, 3, 4])
        // another thread's announcements still go in front, in their own order
        q.add(.init(thread: "C", seq: 7, text: "C. done"), .speakNext)
        q.add(.init(thread: "C", seq: 9, text: "C. blocked"), .speakNext)
        XCTAssertEqual(q.pending.map(\.seq), [7, 9, 1, 2, 3, 4])
        // C is opened while its announcements wait: its earlier lines go in front of them
        q.add(.init(thread: "C", seq: 5, text: "five"), .speak)
        q.add(.init(thread: "C", seq: 8, text: "eight"), .speak)
        q.add(.init(thread: "C", seq: 10, text: "ten"), .speak)
        XCTAssertEqual(q.pending.map(\.seq), [5, 7, 8, 9, 1, 2, 3, 4, 10])
    }

    func testAnAnnouncementIsSpokenInAnyThreadAfterTheCurrentLineWithTheNameFirst() {
        var s = SpeakingState(speakingThread: "B")
        let line = ArrivingLine(thread: "C", isAnnouncement: true)
        let d = SpeakingRules.decide(line, state: s)
        XCTAssertEqual(d, .speakNext)
        XCTAssertEqual(SpeakingRules.spokenText(words: "all done", line: line, decision: d, sessionName: "Build box", fromName: nil), "Build box. all done")
        // queue: current line first, then the announcement ahead of lines already waiting
        var q = SpeechQueue()
        q.add(.init(thread: "B", seq: 1, text: "reading"), .speak); q.advance()
        q.add(.init(thread: "B", seq: 2, text: "waiting"), .speak)
        q.add(.init(thread: "C", seq: 7, text: "Build box. all done"), d)
        XCTAssertEqual(q.current?.seq, 1)
        XCTAssertEqual(q.advance()?.seq, 7)
        XCTAssertEqual(q.advance()?.seq, 2)
        // off: waits unheard in another thread, and is an ordinary line in the speaking thread
        s.announcements = false
        XCTAssertEqual(SpeakingRules.decide(line, state: s), .leaveUnheard)
        let own = ArrivingLine(thread: "B", isAnnouncement: true)
        let d2 = SpeakingRules.decide(own, state: s)
        XCTAssertEqual(d2, .speak)
        XCTAssertEqual(SpeakingRules.spokenText(words: "x", line: own, decision: d2, sessionName: "Name", fromName: nil), "x")
        // muted app: not read
        s.announcements = true; s.setMuted(true)
        XCTAssertEqual(SpeakingRules.decide(line, state: s), .leaveUnheard)
    }
    func testAQueueDropsAThreadsLinesWhenItsVoiceStops() {
        var q = SpeechQueue()
        q.add(.init(thread: "A", seq: 1, text: "a1"), .speak); q.advance()
        q.add(.init(thread: "A", seq: 2, text: "a2"), .speak)
        q.add(.init(thread: "B", seq: 1, text: "b1"), .speak)
        q.add(.init(thread: "A", seq: 2, text: "a2 again"), .speak)   // the same line is not queued twice
        q.stop(thread: "A")
        XCTAssertNil(q.current)
        XCTAssertEqual(q.pending.map(\.text), ["b1"])
        q.stopAll()
        XCTAssertTrue(q.pending.isEmpty)
    }
    func testALineFromAnotherSessionIsSpokenWithFromAndTheName() {
        let line = ArrivingLine(thread: "A", fromTerminal: "t7")
        XCTAssertEqual(SpeakingRules.spokenText(words: "check this", line: line, decision: .speak, sessionName: "A", fromName: "Docs writer"),
                       "From Docs writer. check this")
        XCTAssertEqual(SpeakingRules.spokenText(words: "check this", line: line, decision: .speak, sessionName: "A", fromName: nil),
                       "From another session. check this")
        XCTAssertEqual(SpeakingRules.spokenText(words: "x", line: line, decision: .speak, sessionName: "A", fromName: "  "), "From another session. x")
        XCTAssertEqual(SpeakingRules.fromLabel(fromName: "Docs writer"), "Docs writer")
        XCTAssertEqual(SpeakingRules.fromLabel(fromName: nil), "another session")
        let ann = ArrivingLine(thread: "A", isAnnouncement: true, fromTerminal: "t7")
        XCTAssertEqual(SpeakingRules.spokenText(words: "x", line: ann, decision: .speakNext, sessionName: "A", fromName: "Docs writer"),
                       "A. From Docs writer. x")
    }
}

final class CardAndCountTests: XCTestCase {
    let loud = (0..<16000).map { Float(sin(Double($0) * 0.0785)) * 0.1 }
    func testUnheardCountIsTheLinesAboveTheMarkStillInTheRecord() {
        func l(_ n: Int, _ who: RecordLine.Who = .agent) -> RecordLine { RecordLine(seq: n, at: 1, who: who, words: "x") }
        XCTAssertEqual(UnheardCount.count(lines: [l(3), l(4), l(5)], heard: 5), 0)
        XCTAssertEqual(UnheardCount.count(lines: [l(3), l(4), l(5)], heard: 3), 2)
        XCTAssertEqual(UnheardCount.count(lines: [l(3), l(4), l(5)], heard: nil), 3)
        XCTAssertEqual(UnheardCount.count(lines: [l(3), l(4, .me), l(5, .announce)], heard: 3), 1, "the person's own line is not unheard")
        XCTAssertEqual(UnheardCount.count(lines: [l(9)], heard: 20), 0, "a mark past what is left")
        XCTAssertEqual(UnheardCount.count(lines: [], heard: 4), 0)
    }
}
