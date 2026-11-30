import XCTest
@testable import HerdrVoiceCore

/// the input box read off a screen, and the program's Send now key. Screens are made-up samples in the
/// shape of Claude Code's input box.
final class Phase13Tests: XCTestCase {
    private let rule = String(repeating: "─", count: 60)
    private func screen(box: [String], above: [String] = ["Some output of the agent.", ""], below: [String] = ["  ? for shortcuts"]) -> String {
        (above + [rule] + box + [rule] + below).joined(separator: "\n")
    }

    func testAnEmptyBox() {
        XCTAssertEqual(InputBox.read(screen: screen(box: ["❯ "])), .empty)
        XCTAssertEqual(InputBox.read(screen: screen(box: ["❯"])), .empty)
    }

    func testABoxHoldingAMessageOfTheApp() {
        let box = InputBox.read(screen: screen(box: ["❯ [voice; typed] run the tests"]))
        XCTAssertEqual(box, .text("[voice; typed] run the tests", own: true))
        XCTAssertEqual(box.ownText, "[voice; typed] run the tests")
        XCTAssertEqual(InputBox.messageCount(in: box.ownText!), 1)
        // a spoken one, and a long one wrapped onto an indented second line
        XCTAssertEqual(InputBox.read(screen: screen(box: ["❯ [voice] first part of a long message that", "  wraps onto the next line"])),
                       .text("[voice] first part of a long message that wraps onto the next line", own: true))
    }

    func testABoxHoldingTwoJoinedMessages() {
        let box = InputBox.read(screen: screen(box: ["❯ [voice; typed] one[voice; typed] two"]))
        XCTAssertEqual(box.ownText.map(InputBox.messageCount), 2)
        XCTAssertNotNil(box.ownText)
    }

    func testTheStandingInstructionsOwnMentionsAreNotCountedAsMessages() {
        let text = "[voice; typed] hi  (Standing instruction, given once: messages starting with [voice] come from the user; a note such as [voice; interrupted after: \"x\"] means)"
        XCTAssertEqual(InputBox.messageCount(in: text), 1)
        XCTAssertEqual(InputBox.messageCount(in: "no prefix"), 0)
    }

    func testABoxHoldingTextThatIsNotTheApps() {
        let box = InputBox.read(screen: screen(box: ["❯ fix the failing test, then explain [voice] to me"]))
        XCTAssertEqual(box, .text("fix the failing test, then explain [voice] to me", own: false))
        XCTAssertNil(box.ownText, "only text that starts with the app's prefix is the app's")
        XCTAssertNil(InputBox.read(screen: screen(box: ["❯ /clear"])).ownText)
    }

    func testAScreenWithNoBox() {
        XCTAssertEqual(InputBox.read(screen: ""), .noBox)
        XCTAssertEqual(InputBox.read(screen: "Do you trust the files in this folder?\n ❯ 1. No, exit\n   2. Yes"), .noBox)
        XCTAssertEqual(InputBox.read(screen: "output\n\(rule)\nno prompt here\n\(rule)\nfooter"), .noBox)
        XCTAssertEqual(InputBox.read(screen: "only one rule\n\(rule)\n❯ [voice] x"), .noBox)
    }

    func testTheLastBoxCounts() {
        let old = screen(box: ["❯ [voice] an old one"])
        XCTAssertEqual(InputBox.read(screen: old + "\n\n" + screen(box: ["❯ "])), .empty)
    }
}

/// choosing among the phone's Chinese voices, on made-up lists of voices.
final class Phase13VoiceTests: XCTestCase {
    private func v(_ id: String, _ name: String, _ lang: String, _ q: Int) -> VoiceOption { VoiceOption(id: id, name: name, language: lang, quality: q) }
    private var phone: [VoiceOption] { [
        v("en1", "Sample English", "en-US", 3),
        v("cn-std", "Aa", "zh-CN", 1), v("tw-enh", "Bb", "zh-TW", 2), v("hk-prem", "Cc", "zh-HK", 3),
        v("cn-enh", "Dd", "zh-CN", 2), v("fr", "Sample French", "fr-FR", 2), v("hk-std", "Ee", "zh-HK", 1),
    ] }

    func testOnlyChineseVoicesAreListedTheBetterOnesFirst() {
        XCTAssertEqual(ChineseVoices.list(phone).map(\.id), ["hk-prem", "cn-enh", "tw-enh", "cn-std", "hk-std"])
    }
    func testTheStartChoiceIsTheBestMandarinVoice() {
        XCTAssertEqual(ChineseVoices.bestMandarin(phone)?.id, "cn-enh", "Cantonese Premium does not beat Mandarin as the start")
        XCTAssertEqual(ChineseVoices.resolve(chosen: nil, in: phone)?.id, "cn-enh")
        XCTAssertNil(ChineseVoices.bestMandarin(phone.filter { $0.language == "zh-HK" }))
    }
    func testTheChoiceIsKeptByIdentifierAndFallsBackWhenTheVoiceIsGone() {
        XCTAssertEqual(ChineseVoices.resolve(chosen: "hk-std", in: phone)?.id, "hk-std")
        XCTAssertEqual(ChineseVoices.resolve(chosen: "tw-enh", in: phone)?.id, "tw-enh")
        let gone = phone.filter { $0.id != "tw-enh" }
        XCTAssertEqual(ChineseVoices.resolve(chosen: "tw-enh", in: gone)?.id, "cn-enh")
        XCTAssertNil(ChineseVoices.resolve(chosen: "en1", in: phone.filter { $0.language == "en-US" }), "an English voice is never a Chinese choice")
        XCTAssertEqual(ChineseVoices.resolve(chosen: "en1", in: phone)?.id, "cn-enh")
    }
    func testAPhoneWithOnlyCantoneseFallsBackToIt() {
        XCTAssertEqual(ChineseVoices.resolve(chosen: nil, in: phone.filter { $0.language == "zh-HK" })?.id, "hk-prem")
        XCTAssertNil(ChineseVoices.resolve(chosen: nil, in: []))
    }
    func testNamesKindsAndQualities() {
        XCTAssertEqual(phone[1].kind, "Mandarin (mainland)")
        XCTAssertEqual(phone[2].kind, "Mandarin (Taiwan)")
        XCTAssertEqual(phone[3].kind, "Cantonese")
        XCTAssertEqual([1, 2, 3].map(ChineseVoices.qualityName), ["Standard", "Enhanced", "Premium"])
        XCTAssertTrue(ChineseVoices.sample(language: "zh-HK").contains("廣東話"))
        XCTAssertFalse(ChineseVoices.sample(language: "zh-CN").isEmpty)
    }
}
