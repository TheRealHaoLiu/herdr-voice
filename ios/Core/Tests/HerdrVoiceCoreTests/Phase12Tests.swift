import XCTest
@testable import HerdrVoiceCore

/// a line is split into stretches by language.
final class Phase12Tests: XCTestCase {
    private func split(_ s: String) -> [String] {
        LanguageSplit.stretches(s).map { ($0.language == .chinese ? "zh:" : "en:") + $0.text }
    }

    func testAnEnglishLineIsOneStretch() {
        XCTAssertEqual(split("All tests pass, 42 of 42."), ["en:All tests pass, 42 of 42."])
    }

    func testAChineseLineIsOneChineseStretch() {
        XCTAssertEqual(split("第三章，你会遇到他。"), ["zh:第三章，你会遇到他。"])
    }

    func testAMixedLineAlternatesInOrder() {
        let line = "The boss is called 七杀, you meet him in 第三章."
        let s = LanguageSplit.stretches(line)
        XCTAssertEqual(s.map(\.language), [.english, .chinese, .english, .chinese])
        XCTAssertEqual(s.map(\.text).joined(), line, "nothing lost, nothing repeated")
        XCTAssertEqual(s.map(\.text), ["The boss is called", " 七杀,", " you meet him in", " 第三章."])
    }

    func testAnEmptyLineGivesNothing() {
        XCTAssertEqual(LanguageSplit.stretches(""), [])
    }

    func testPunctuationDigitsAndSpacesNeverFormAStretchOfTheirOwn() {
        for line in ["七杀 , 3 ... 第三章", "Hi 7 ?! 你好", "(你好) hello (world)", "  你好  ", "12:30 - 你好", "你好 123 hello 456"] {
            let s = LanguageSplit.stretches(line)
            XCTAssertEqual(s.map(\.text).joined(), line, line)
            for st in s {
                XCTAssertTrue(st.text.contains { $0.isLetter }, "stretch \(st) of \(line) has a letter")
            }
            for pair in zip(s, s.dropFirst()) { XCTAssertNotEqual(pair.0.language, pair.1.language, "neighbours differ in \(line)") }
        }
    }

    func testAFullWidthMarkGoesWithTheChineseBesideIt() {
        // after Chinese
        XCTAssertEqual(split("你好，hello"), ["zh:你好，", "en:hello"])
        // before Chinese, from the full-width mark on
        XCTAssertEqual(split("hello（你好）"), ["en:hello", "zh:（你好）"])
        XCTAssertEqual(split("see me 「你好」"), ["en:see me ", "zh:「你好」"])
    }

    func testSpacesAtTheEndOfARunGoWithWhatComesNext() {
        XCTAssertEqual(split("chapter 3 第三章"), ["en:chapter 3", "zh: 第三章"])
        XCTAssertEqual(split("你好 world"), ["zh:你好", "en: world"])
    }

    func testOtherScriptsStayWithTheEnglishVoice() {
        XCTAssertEqual(split("こんにちは и 안녕"), ["en:こんにちは и 안녕"])
        XCTAssertEqual(split("café 你好 naïve"), ["en:café", "zh: 你好", "en: naïve"])
    }

    func testHanExtensionsAndCompatibilityCharactersCountAsChinese() {
        XCTAssertEqual(LanguageSplit.stretches("𠀀 a")[0].language, .chinese)   // U+20000, extension B
        XCTAssertEqual(LanguageSplit.stretches("豈")[0].language, .chinese)     // U+F900
    }

    func testALineWithNoLettersIsOneEnglishStretch() {
        XCTAssertEqual(split("... 123 ?!"), ["en:... 123 ?!"])
        XCTAssertEqual(split("。。。"), ["en:。。。"])
    }
}
