import XCTest
@testable import HerdrVoiceCore

/// The permission request on its way to `hear`, and what the lock-screen card shows. No network.
final class CardLogicTests: XCTestCase {
    // MARK: the request named by Allow

    func testAllowSendsTheRequestUnchangedButForControlCharacters() {
        let request = "approve  Bash: echo \"a\"\techo\u{00A0}b\r\n\u{2003}日本\u{1B}[0m\u{7F}  "
        let call = HearCall.answer(terminal: "t7", allow: true, shown: request)
        XCTAssertEqual(String(decoding: call.input ?? Data(), as: UTF8.self),
                       "shown\tapprove  Bash: echo \"a\" echo\u{00A0}b  \u{2003}日本 [0m   \n")
        XCTAssertEqual(HearCall.shownLine("a\nb"), "a b")
        XCTAssertEqual(HearCall.shownLine("x\u{00A0}\u{00A0}y "), "x\u{00A0}\u{00A0}y ", "nothing else is tidied")
    }

    func testThePermissionRequestKeepsHerdrCoresTextAndTidiesOnlyWhatIsShown() throws {
        let msg = "approve Edit:\u{00A0}café\n  über"
        let t = Terminal(address: "t7", state: "live", status: .init(state: "blocked", app: "claude-code", kind: "permission", msg: msg))
        let p = try XCTUnwrap(PermissionRequest(terminal: t))
        XCTAssertEqual(p.request, msg)
        XCTAssertEqual(p.what, "Edit: café über")
    }

    // MARK: the lock-screen card

    func testAllowIsOfferedOnlyWhereTheRequestIsShown() {
        XCTAssertTrue(ActivityCard.offersAnswer(.lockScreen, request: "Bash: ls"))
        XCTAssertTrue(ActivityCard.offersAnswer(.expandedIsland, request: "Bash: ls"))
        XCTAssertFalse(ActivityCard.offersAnswer(.compactIsland, request: "Bash: ls"))
        XCTAssertFalse(ActivityCard.offersAnswer(.minimalIsland, request: "Bash: ls"))
        for p in ActivityCard.Presentation.allCases {
            XCTAssertEqual(ActivityCard.offersAnswer(p, request: "x"), ActivityCard.showsRequest(p), p.rawValue)
            XCTAssertFalse(ActivityCard.offersAnswer(p, request: nil), "no request, no Allow")
            XCTAssertFalse(ActivityCard.offersAnswer(p, request: ""), "nothing to show, no Allow")
        }
    }

    func testTheCardsRequestTextIsTidiedAndCutWithTheStartKept() {
        XCTAssertEqual(ActivityCard.requestText("approve  Bash:\n  ls\t-la"), "Bash: ls -la")
        XCTAssertEqual(ActivityCard.requestText("Edit\u{00A0}file"), "Edit file")
        let long = "approve Bash: " + (1...60).map { "word\($0)" }.joined(separator: " ")
        let cut = ActivityCard.requestText(long, limit: 80)
        XCTAssertTrue(cut.hasPrefix("Bash: word1 word2 "), cut)
        XCTAssertTrue(cut.hasSuffix("\u{2026}"), cut)
        XCTAssertLessThanOrEqual(cut.count, 81)
        XCTAssertFalse(cut.dropLast().hasSuffix(" "), "cut between words: \(cut)")
        XCTAssertTrue(long.contains(String(cut.dropLast())), "the start, unchanged: \(cut)")
        // one long word is cut inside it
        XCTAssertEqual(ActivityCard.requestText(String(repeating: "x", count: 200), limit: 10), "xxxxxxxxxx\u{2026}")
        XCTAssertEqual(ActivityCard.requestText("short", limit: 10), "short")
    }
}
