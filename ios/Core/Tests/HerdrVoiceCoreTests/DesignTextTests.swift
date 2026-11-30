import XCTest
@testable import HerdrVoiceCore

/// The standing instruction the app installs is the one in host/, and it names the speak command, both of its channels and
/// the phrase for yes. The app holds no copy of its words.
final class DesignTextTests: XCTestCase {
    func testTheInstalledInstructionIsHostsAndNamesTheParts() throws {
        let t = String(decoding: try VoiceHost.resource("instruction"), as: UTF8.self)
        let repo = TestBed.repoRoot.appendingPathComponent("../host/instruction").standardized
        XCTAssertEqual(t, try String(contentsOf: repo, encoding: .utf8))
        for part in ["{say}", "{yes}", "--show", "--announce", "[voice]"] { XCTAssertTrue(t.contains(part), part) }
    }
}
