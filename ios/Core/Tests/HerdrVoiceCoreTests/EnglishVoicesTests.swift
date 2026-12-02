import XCTest
@testable import HerdrVoiceCore

final class EnglishVoicesTests: XCTestCase {
    private func v(_ id: String, _ name: String, _ lang: String, _ q: Int) -> VoiceOption { VoiceOption(id: id, name: name, language: lang, quality: q) }
    private var phone: [VoiceOption] { [
        v("us-std-b", "Bob", "en-US", 1), v("gb-prem", "Daniel", "en-GB", 3), v("us-enh", "Zoe", "en-US", 2),
        v("us-std-a", "Alex", "en-US", 1), v("au-enh", "Karen", "en-AU", 2), v("cn", "Ting-Ting", "zh-CN", 3),
    ] }

    func testListedByQualityThenNameAndOnlyEnglish() {
        XCTAssertEqual(EnglishVoices.list(phone).map(\.id), ["gb-prem", "au-enh", "us-enh", "us-std-a", "us-std-b"])
    }
    func testAutomaticIsTheBestAmericanVoiceNotABetterBritishOne() {
        XCTAssertEqual(EnglishVoices.resolve(chosen: nil, in: phone)?.id, "us-enh")
        XCTAssertEqual(EnglishVoices.automatic(phone)?.id, "us-enh")
    }
    func testAutomaticWithoutAmericanTakesTheBestEnglish() {
        XCTAssertEqual(EnglishVoices.resolve(chosen: nil, in: phone.filter { $0.language != "en-US" })?.id, "gb-prem")
    }
    func testAnInstalledChoiceWins() {
        XCTAssertEqual(EnglishVoices.resolve(chosen: "au-enh", in: phone)?.id, "au-enh")
        XCTAssertEqual(EnglishVoices.resolve(chosen: "us-std-b", in: phone)?.id, "us-std-b")
    }
    func testAMissingChoiceFallsBackToAutomatic() {
        XCTAssertEqual(EnglishVoices.resolve(chosen: "gone", in: phone)?.id, "us-enh")
        XCTAssertEqual(EnglishVoices.resolve(chosen: "au-enh", in: phone.filter { $0.id != "au-enh" })?.id, "us-enh")
    }
    func testAChineseVoiceIsNeverAnEnglishChoice() {
        XCTAssertEqual(EnglishVoices.resolve(chosen: "cn", in: phone)?.id, "us-enh")
    }
    func testEmptyList() {
        XCTAssertTrue(EnglishVoices.list([]).isEmpty)
        XCTAssertNil(EnglishVoices.resolve(chosen: nil, in: []))
        XCTAssertNil(EnglishVoices.resolve(chosen: "us-enh", in: []))
    }
    func testNamesOfRegionAndQuality() {
        XCTAssertEqual(v("a", "A", "en-GB", 3).kind, "UK")
        XCTAssertEqual(v("a", "A", "en-US", 1).kind, "US")
        XCTAssertEqual(v("a", "A", "en-AU", 2).kind, "Australia")
        XCTAssertEqual([1, 2, 3].map { v("a", "A", "en-US", $0).qualityName }, ["Default", "Enhanced", "Premium"])
        XCTAssertEqual(v("a", "A", "zh-CN", 1).qualityName, "Standard", "the Chinese list keeps its own word")
    }

    func testTheIPhoneSettingChoiceIsRecognisedAndNothingElseIs() {
        XCTAssertTrue(EnglishVoices.isSystemChoice(EnglishVoices.systemChoice))
        XCTAssertFalse(EnglishVoices.isSystemChoice(nil))
        XCTAssertFalse(EnglishVoices.isSystemChoice(""))
        XCTAssertFalse(EnglishVoices.isSystemChoice("us-enh"))
        XCTAssertFalse(EnglishVoices.isSystemChoice("com.apple.voice.compact.en-US.Samantha"))
    }
    func testTheIPhoneSettingValueIsNoRealVoiceIdentifier() {
        XCTAssertFalse(EnglishVoices.systemChoice.hasPrefix("com.apple."))
        XCTAssertFalse(EnglishVoices.systemChoice.contains("."))
    }
    func testResolveForTheIPhoneSettingGivesAutomaticForTheNameShownWhereAVoiceIsWanted() {
        XCTAssertEqual(EnglishVoices.resolve(chosen: EnglishVoices.systemChoice, in: phone)?.id, "us-enh")
        XCTAssertNil(EnglishVoices.resolve(chosen: EnglishVoices.systemChoice, in: []))
    }
    func testResolveIsUnchangedForEveryOtherInput() {
        XCTAssertEqual(EnglishVoices.resolve(chosen: "au-enh", in: phone)?.id, "au-enh")
        XCTAssertEqual(EnglishVoices.resolve(chosen: "gone", in: phone)?.id, "us-enh")
        XCTAssertEqual(EnglishVoices.resolve(chosen: "cn", in: phone)?.id, "us-enh")
        XCTAssertEqual(EnglishVoices.resolve(chosen: nil, in: phone)?.id, "us-enh")
    }
    func testEnglishAlwaysFollowsThePhoneSettingsAndChineseNever() {
        XCTAssertTrue(EnglishVoices.alwaysFollowsPhoneSettings(language: .english))
        XCTAssertFalse(EnglishVoices.alwaysFollowsPhoneSettings(language: .chinese))
    }
    func testChineseIsReadWithTheChosenVoiceElseTheBestInstalledOne() {
        let zh = [v("m-std", "Mei", "zh-CN", 1), v("m-enh", "Lin", "zh-CN", 2), v("tw-prem", "Mia", "zh-TW", 3),
                  v("hk-prem", "Sin", "zh-HK", 3), v("us", "Sam", "en-US", 3)]
        XCTAssertEqual(ChineseVoices.resolve(chosen: "m-std", in: zh)?.id, "m-std", "the chosen voice")
        XCTAssertEqual(ChineseVoices.resolve(chosen: "hk-prem", in: zh)?.id, "hk-prem", "Cantonese when chosen")
        XCTAssertEqual(ChineseVoices.resolve(chosen: nil, in: zh)?.id, "tw-prem", "nothing chosen: the best Mandarin voice")
        XCTAssertEqual(ChineseVoices.resolve(chosen: "gone", in: zh)?.id, "tw-prem", "a voice no longer installed")
        XCTAssertEqual(ChineseVoices.resolve(chosen: "us", in: zh)?.id, "tw-prem", "an English voice is no Chinese choice")
        XCTAssertEqual(ChineseVoices.resolve(chosen: nil, in: [v("hk", "Sin", "zh-HK", 1)])?.id, "hk", "only Cantonese installed")
        XCTAssertNil(ChineseVoices.resolve(chosen: nil, in: [v("us", "Sam", "en-US", 3)]), "no Chinese voice at all")
        XCTAssertNil(ChineseVoices.resolve(chosen: "m-std", in: []))
    }
    func testTheChineseListHasTheBetterVoicesFirstAndNoEnglishOnes() {
        let zh = [v("a", "A", "zh-CN", 1), v("b", "B", "zh-HK", 3), v("c", "C", "en-US", 3), v("d", "D", "zh-CN", 3)]
        XCTAssertEqual(ChineseVoices.list(zh).map(\.id), ["d", "b", "a"])
    }
}
