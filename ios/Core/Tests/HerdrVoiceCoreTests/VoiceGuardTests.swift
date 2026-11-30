import XCTest
@testable import HerdrVoiceCore

/// no network, no audio.
final class VoiceGuardTests: XCTestCase {
    let phantoms = ["thank you", "thanks", "thank you very much", "thank you so much", "thanks for watching",
                    "yeah", "yes", "yep", "yup", "yeah yeah", "okay", "ok", "you", "bye", "bye bye",
                    "mm", "mhm", "mm hmm", "uh", "um", "hmm", "oh", "so"]

    /// A clip with speech-level energy: a 200 Hz tone at 0.1 amplitude, one second.
    var loud: [Float] { (0..<16000).map { 0.1 * sinf(Float($0) * 2 * .pi * 200 / 16000) } }

    func testEveryPhantomPhraseIsDroppedInAnyCaseAndWithPunctuation() {
        for p in phantoms {
            XCTAssertTrue(VoiceGuard.isPhantom(p), p)
            XCTAssertTrue(VoiceGuard.isPhantom(p.uppercased()), p)
            XCTAssertTrue(VoiceGuard.isPhantom("  " + p.capitalized + ".  "), p)
            XCTAssertTrue(VoiceGuard.isPhantom("\(p)!"), p)
            XCTAssertTrue(VoiceGuard.isPhantom("\"\(p)\"?"), p)
            XCTAssertEqual(VoiceGuard.judge(transcript: p, samples: loud), .drop(heard: p, reason: .phantom))
        }
        XCTAssertTrue(VoiceGuard.isPhantom("Thank   you,  very   much!"))
        XCTAssertTrue(VoiceGuard.isPhantom("Mm-hmm."))
    }

    func testRealMessagesAreSent() {
        for ok in ["no", "No.", "yes, download it", "thank you for checking, now run the tests", "okay run it"] {
            XCTAssertFalse(VoiceGuard.isPhantom(ok), ok)
            XCTAssertEqual(VoiceGuard.judge(transcript: ok, samples: loud), .send(ok))
        }
    }

    func testSilenceAndFaintNoiseAreDroppedSpeechIsNot() {
        XCTAssertTrue(VoiceGuard.isNearSilent([]))
        XCTAssertTrue(VoiceGuard.isNearSilent([Float](repeating: 0, count: 32000)))
        var seed: UInt32 = 12345
        let noise: [Float] = (0..<32000).map { _ in
            seed = seed &* 1664525 &+ 1013904223
            return (Float(seed >> 8) / Float(1 << 24) - 0.5) * 0.004 // about -55 dBFS peak
        }
        XCTAssertTrue(VoiceGuard.isNearSilent(noise))
        XCTAssertFalse(VoiceGuard.isNearSilent(loud))
        // quiet speech (amplitude 0.03) is still not near silent
        XCTAssertFalse(VoiceGuard.isNearSilent(loud.map { $0 * 0.3 }))
        // a short word in a long clip: 0.4 s of sound among 2 s of silence
        var mixed = [Float](repeating: 0, count: 32000); mixed.replaceSubrange(8000..<14400, with: loud[0..<6400])
        XCTAssertFalse(VoiceGuard.isNearSilent(mixed))
        XCTAssertEqual(VoiceGuard.judge(transcript: "run the tests", samples: [Float](repeating: 0, count: 16000)),
                       .drop(heard: "run the tests", reason: .nearSilent))
    }

    func testGuardSwitchedOffSendsEverything() {
        XCTAssertEqual(VoiceGuard.judge(transcript: "yeah", samples: [], enabled: false), .send("yeah"))
        XCTAssertEqual(VoiceGuard.judge(transcript: "oscar kilo.", samples: [], enabled: false), .send("Oscar Kilo"))
    }

    func testKeywordSpellingsNormalise() {
        for v in ["oscar kilo", "Oscar Kilo", "Oscar, Kilo.", "Oskar Kilo", "OSCAR KILO!", "oscar  kilo.", "Oscar-Kilo", "oscar killo"] {
            XCTAssertEqual(VoiceGuard.normaliseKeyword(v), "Oscar Kilo", v)
        }
        XCTAssertEqual(VoiceGuard.normaliseKeyword("ok, oscar kilo, go ahead"), "ok, Oscar Kilo, go ahead")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("kilo oscar"), "kilo oscar")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("no"), "no")
        XCTAssertEqual(VoiceGuard.judge(transcript: "oscar kilo.", samples: loud), .send("Oscar Kilo"))
    }
}

/// the phrase for yes is a setting.
final class YesPhraseTests: XCTestCase {
    let loud = (0..<16000).map { Float(sin(Double($0) * 0.0785)) * 0.1 }

    func testThePhraseGoesToConfigAsTheMachineReadsIt() {
        XCTAssertEqual(VoiceHost.configText(retention: Retention(), yes: nil), "KEEP=50\nDAYS=7\nYES=Oscar Kilo\n")
        XCTAssertEqual(VoiceHost.configText(retention: Retention(), yes: "  "), "KEEP=50\nDAYS=7\nYES=Oscar Kilo\n")
        XCTAssertEqual(VoiceHost.configText(retention: Retention(keep: -1, days: 0), yes: "  Tango   Yankee \n"), "KEEP=none\nDAYS=0\nYES=Tango Yankee\n")
    }

    func testRecogniserForAChosenPhrase() {
        for v in ["tango yankee.", "Tango, Yankee", "TANGO  YANKEE", "Tango-Yankee!", "tango yankee"] {
            XCTAssertEqual(VoiceGuard.normaliseKeyword(v, phrase: "Tango Yankee"), "Tango Yankee", v)
        }
        XCTAssertEqual(VoiceGuard.normaliseKeyword("ok tango yankee, go", phrase: "Tango Yankee"), "ok Tango Yankee, go")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("yankee tango", phrase: "Tango Yankee"), "yankee tango")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("tangos yankee", phrase: "Tango Yankee"), "tangos yankee")
        // the default's special spelling is not special for another phrase, and the default is not recognised then
        XCTAssertEqual(VoiceGuard.normaliseKeyword("oscar kilo", phrase: "Tango Yankee"), "oscar kilo")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("Oskar Kilo", phrase: nil), "Oscar Kilo")
        // sent as written in the setting
        XCTAssertEqual(VoiceGuard.normaliseKeyword("tango yankee", phrase: "TANGO yankee"), "TANGO yankee")
        // one word, digits, regex characters
        XCTAssertEqual(VoiceGuard.normaliseKeyword("banana.", phrase: "Banana"), "Banana")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("agent 7!", phrase: "Agent 7"), "Agent 7")
        XCTAssertEqual(VoiceGuard.judge(transcript: "tango yankee.", samples: loud, phrase: "Tango Yankee"), .send("Tango Yankee"))
    }

    func testEmptyAndBlankMeanTheDefault() {
        for p in ["", "   ", "\n\t", "!!!", "oscar kilo", "OSCAR, KILO."] { XCTAssertEqual(VoiceGuard.resolvePhrase(p), "Oscar Kilo", p) }
        XCTAssertEqual(VoiceGuard.resolvePhrase(nil), "Oscar Kilo")
        XCTAssertEqual(VoiceGuard.normaliseKeyword("oscar kilo.", phrase: "   "), "Oscar Kilo")
    }

    func testPhraseIsTrimmedCappedAndSafe() {
        XCTAssertEqual(VoiceGuard.resolvePhrase("  Tango   Yankee \n"), "Tango Yankee")
        XCTAssertEqual(VoiceGuard.resolvePhrase("say \"go\" now"), "say 'go' now")
        let long = String(repeating: "alpha ", count: 20)
        let r = VoiceGuard.resolvePhrase(long)
        XCTAssertLessThanOrEqual(r.count, 40)
        XCTAssertEqual(r, String(repeating: "alpha ", count: 6) + "alph")
    }

    func testNoticeNamesThePhrase() {
        XCTAssertEqual(VoiceGuard.droppedNotice(heard: "Yeah.", reason: .phantom),
                       "I heard \u{201C}Yeah\u{201D}. Not sent. The word for yes is \u{201C}Oscar Kilo\u{201D}.")
        let n = VoiceGuard.droppedNotice(heard: "Yeah.", reason: .phantom, phrase: "Tango Yankee")
        XCTAssertTrue(n.contains("\u{201C}Tango Yankee\u{201D}"))
        XCTAssertFalse(n.contains("Oscar"))
        XCTAssertTrue(VoiceGuard.droppedNotice(heard: "", reason: .nearSilent, phrase: "Tango Yankee").hasPrefix("I heard nothing clear."))
    }
}
