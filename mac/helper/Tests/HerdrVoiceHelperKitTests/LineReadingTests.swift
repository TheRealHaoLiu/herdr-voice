import XCTest
@testable import HerdrVoiceHelperKit

/// `LineReading` follows a line across readings. No voice is used: word and end reports are made by hand.
final class LineReadingTests: XCTestCase {
    /// The word ranges (UTF-16) of a text split at spaces.
    private func words(_ text: String) -> [NSRange] {
        let ns = text as NSString
        var out: [NSRange] = [], start: Int?
        for i in 0...ns.length {
            let space = i == ns.length || ns.character(at: i) == 32
            if !space, start == nil { start = i }
            if space, let s = start { out.append(NSRange(location: s, length: i - s)); start = nil }
        }
        return out
    }

    /// Reports the first `n` words of `reading`'s current text (the whole text is `text`), as the voice would.
    private func report(_ r: inout LineReading, _ text: String, _ n: Int) {
        for w in words(text).prefix(n) { r.word(w) }
    }

    /// A text of 67 words and `length` chars, built from made-up words.
    private func made(words count: Int, length: Int) -> String {
        let letters = length - (count - 1)
        let long = letters - count * 4   // words of 5 letters; the rest have 4
        return (0..<count).map { String(repeating: "a", count: $0 < long ? 5 : 4) }.joined(separator: " ")
    }

    func testALineReadToTheEndIsFinished() {
        let text = made(words: 67, length: 344)
        XCTAssertEqual((text as NSString).length, 344)
        var r = LineReading(line: text)
        report(&r, text, 67)
        XCTAssertEqual(r.heard, 344)
        XCTAssertEqual(r.ended(), .finished)
        XCTAssertEqual(r.continuations, 0)
    }

    func testTheFirstMeasuredCase() {
        let text = made(words: 67, length: 344)   // 53 of 67 words reported
        var r = LineReading(line: text)
        report(&r, text, 53)
        let w = words(text)[52]
        XCTAssertEqual(r.heard, w.location + w.length)
        guard case .read(let rest) = r.ended() else { return XCTFail("a line cut short must be read on") }
        XCTAssertEqual(rest, (text as NSString).substring(from: w.location), "the rest starts at the last word reported")
        XCTAssertEqual(r.continuations, 1)
        // the continuation reads the rest to the end, positions in full-line units
        report(&r, rest, words(rest).count)
        XCTAssertEqual(r.heard, 344)
        XCTAssertEqual(r.ended(), .finished)
    }

    func testTheSecondMeasuredCase() {
        let text = made(words: 120, length: 811)
        var r = LineReading(line: text)
        report(&r, text, 2)   // heard only the start, as after 1 second
        XCTAssertLessThan(r.heard, 20)
        guard case .read(let rest) = r.ended() else { return XCTFail("must read on") }
        XCTAssertEqual(rest, (text as NSString).substring(from: words(text)[1].location))
    }

    func testAnEndInsideTheFirstWordReadsTheLineOnceMore() {
        let text = "Extraordinarily long first word then more words"
        var r = LineReading(line: text)
        r.word(NSRange(location: 0, length: 6))   // cut in the middle of the first word
        XCTAssertEqual(r.heard, 6)
        XCTAssertEqual(r.ended(), .read(text), "the whole line again, once")
        XCTAssertEqual(r.continuations, 1)
        r.word(NSRange(location: 0, length: 6))   // and cut there again
        XCTAssertEqual(r.ended(), .finished, "twice in a row at the same place finishes the line")
        XCTAssertEqual(r.continuations, 1)
    }

    func testAfterAnEndInsideTheFirstWordTheLineCanStillBeReadToItsEnd() {
        let text = "Extraordinarily long first word then more words"
        var r = LineReading(line: text)
        r.word(NSRange(location: 0, length: 6))
        XCTAssertEqual(r.ended(), .read(text))
        report(&r, text, 3)   // progress this time, then cut
        guard case .read(let rest) = r.ended() else { return XCTFail("must read on") }
        XCTAssertEqual(rest, "first word then more words")
        r.word(NSRange(location: 0, length: 5))   // cut inside the first word of this reading: one more try is allowed again
        XCTAssertEqual(r.ended(), .read("first word then more words"))
        report(&r, "first word then more words", 5)
        XCTAssertEqual(r.heard, (text as NSString).length)
        XCTAssertEqual(r.ended(), .finished)
    }

    func testOnlyPunctuationQuotesBracketsOrEmojiLeftIsNotEarly() {
        for tail in [".", "...", " \"", ")", " ]  ", "!?", " 😀", " 😀 🎉", "\n", "—"] {
            let text = "Hello there" + tail
            var r = LineReading(line: text)
            report(&r, "Hello there", 2)
            XCTAssertEqual(r.ended(), .finished, "tail \(tail.debugDescription)")
        }
    }

    func testADigitOrAnyScriptLeftIsEarly() {
        for tail in [" 7", " x", " 你好", " ٣"] {
            let text = "Hello there" + tail
            var r = LineReading(line: text)
            report(&r, "Hello there", 2)
            guard case .read(let rest) = r.ended() else { XCTFail("tail \(tail.debugDescription) is early"); continue }
            XCTAssertEqual(rest, "there" + tail)
        }
    }

    func testNoWordReportMeansNoReadingOn() {
        var r = LineReading(line: "Words the voice never reports")
        XCTAssertEqual(r.ended(), .finished)
        XCTAssertEqual(r.heard, 0)
    }

    func testSeveralEarlyEndsInARowAddUpInFullLineUnits() {
        let text = "one two three four five six seven eight nine ten"
        let all = words(text)
        var r = LineReading(line: text)
        report(&r, text, 3)   // heard to the end of "three"
        guard case .read(let rest1) = r.ended() else { return XCTFail() }
        XCTAssertEqual(rest1, "three four five six seven eight nine ten")
        // in the second reading, words 1 and 2 of rest1 are "three" and "four"
        report(&r, rest1, 3)   // three four five
        XCTAssertEqual(r.heard, all[4].location + all[4].length)
        guard case .read(let rest2) = r.ended() else { return XCTFail() }
        XCTAssertEqual(rest2, "five six seven eight nine ten")
        report(&r, rest2, 2)
        XCTAssertEqual(r.heard, all[5].location + all[5].length)
        guard case .read(let rest3) = r.ended() else { return XCTFail() }
        XCTAssertEqual(rest3, "six seven eight nine ten")
        report(&r, rest3, words(rest3).count)
        XCTAssertEqual(r.heard, (text as NSString).length)
        XCTAssertEqual(r.ended(), .finished)
        XCTAssertEqual(r.continuations, 3)
    }

    func testAtMostFiveContinuations() {
        let text = (1...40).map { "w\($0)" }.joined(separator: " ")
        var r = LineReading(line: text)
        var current = text
        for k in 1...5 {
            report(&r, current, 3)
            guard case .read(let rest) = r.ended() else { return XCTFail("continuation \(k)") }
            current = rest
        }
        XCTAssertEqual(r.continuations, 5)
        report(&r, current, 3)
        XCTAssertEqual(r.ended(), .finished, "after 5 continuations the line is finished")
        XCTAssertEqual(r.continuations, 5)
    }

    func testNoProgressTwiceInARowFinishesTheLine() {
        let text = "alpha beta gamma delta epsilon"
        var r = LineReading(line: text)
        report(&r, text, 3)
        guard case .read(let rest) = r.ended() else { return XCTFail() }
        XCTAssertEqual(rest, "gamma delta epsilon")
        r.word(NSRange(location: 0, length: 5))   // only the first word of the continuation, cut
        XCTAssertEqual(r.ended(), .read("gamma delta epsilon"), "the same rest once more")
        r.word(NSRange(location: 0, length: 5))   // and again
        XCTAssertEqual(r.ended(), .finished)
        XCTAssertEqual(r.continuations, 2)
    }

    func testEmojiAndChineseUseUTF16OffsetsAndNeverSplitAPair() {
        let text = "Hi 😀 你好 世界 end 🎉 more"   // the emoji take 2 UTF-16 units each
        let ns = text as NSString
        let ws = words(text)
        var r = LineReading(line: text)
        report(&r, text, 3)   // Hi, emoji, 你好
        XCTAssertEqual(r.heard, ws[2].location + ws[2].length)
        guard case .read(let rest) = r.ended() else { return XCTFail() }
        XCTAssertEqual(rest, ns.substring(from: ws[2].location))
        XCTAssertEqual(rest, "你好 世界 end 🎉 more")
        report(&r, rest, words(rest).count)
        XCTAssertEqual(r.heard, ns.length)
        XCTAssertEqual(r.ended(), .finished)
    }

    func testAWordReportedInTheMiddleOfAPairStartsTheRestAtTheEmoji() {
        let text = "ab 😀cd ef gh"
        var r = LineReading(line: text)
        r.word(NSRange(location: 0, length: 2))
        r.word(NSRange(location: 4, length: 2))   // location 4 is the emoji's second unit
        guard case .read(let rest) = r.ended() else { return XCTFail() }
        XCTAssertEqual(rest, "😀cd ef gh")
    }

    func testLeadingSpacesOfTheRestAreTrimmedAndCounted() {
        let text = "first  second   third fourth"
        var r = LineReading(line: text)
        r.word(NSRange(location: 0, length: 5))
        r.word(NSRange(location: 7, length: 6))
        // the voice reports a range that begins on spaces for the last word
        r = LineReading(line: text)
        r.word(NSRange(location: 0, length: 5))
        r.word(NSRange(location: 5, length: 8))   // "  second" as one report: its start is the spaces
        guard case .read(let rest) = r.ended() else { return XCTFail() }
        XCTAssertEqual(rest, "second   third fourth")
        r.word(NSRange(location: 0, length: 6))
        r.word(NSRange(location: 9, length: 5))   // third, within the rest
        XCTAssertEqual(r.heard, (text as NSString).range(of: "third").location + 5)
    }

    func testTheProbeCommandLine() {
        XCTAssertEqual(HelperCommandLine.parse(["--voice-cut-probe", "--after-words", "8"]),
                       .voiceCutProbe(VoiceCutProbeArguments(afterWords: 8)))
        XCTAssertEqual(HelperCommandLine.parse(["--voice-cut-probe", "--after-words", "8", "--text", "Hello there", "--out", "/tmp/p.txt"]),
                       .voiceCutProbe(VoiceCutProbeArguments(afterWords: 8, text: "Hello there", out: "/tmp/p.txt")))
        for wrong in [["--voice-cut-probe"], ["--voice-cut-probe", "--after-words"], ["--voice-cut-probe", "--after-words", "0"],
                      ["--voice-cut-probe", "--after-words", "x"], ["--voice-cut-probe", "--after-words", "3", "--out", "rel.txt"],
                      ["--voice-cut-probe", "--after-words", "3", "--bogus"],
                      ["--voice-cut-probe", "--after-words", "3", "--microphone-probe", "x", "--out", "/o"]] {
            guard case .wrong(let why) = HelperCommandLine.parse(wrong) else { return XCTFail("\(wrong) was taken") }
            XCTAssertTrue(why.hasSuffix(HelperCommandLine.usage), why)
        }
        let sample = VoiceCutProbeArguments.sampleText.split(separator: " ").count
        XCTAssertTrue((38...45).contains(sample), "the sample has about 40 words, has \(sample)")
    }
}
