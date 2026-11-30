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
}
