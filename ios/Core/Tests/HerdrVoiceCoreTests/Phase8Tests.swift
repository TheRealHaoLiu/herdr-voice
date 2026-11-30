import XCTest
@testable import HerdrVoiceCore

/// the pure rules of the thread and the list.
final class Phase8Tests: XCTestCase {
    // MARK: B1, C11

    func testLocalAddressesAreTheOnesOnThePersonsOwnNetwork() {
        for h in ["192.0.2.10".replacingOccurrences(of: "192.0.2.10", with: "192.168.1.5"), "10.1.2.3", "172.16.0.9", "172.31.255.1", "169.254.3.4",
                  "example-host", "example-host.local", "example-host.lan", "fd12:3456::1", "fe80::1", "[fd00::5]"] {
            XCTAssertTrue(LocalNetwork.isLocalAddress(h), h)
        }
        for h in ["192.0.2.10", "8.8.8.8", "172.32.0.1", "example.com", "host.example.org", ""] {
            XCTAssertFalse(LocalNetwork.isLocalAddress(h), h)
        }
    }

    func testTheFailureWithoutLocalNetworkAccessIsRecognised() {
        let noRoute = SSHError.connectFailed("IOError (errno: 65): No route to host connect(descriptor:addr:size:)")
        XCTAssertTrue(LocalNetwork.looksBlocked(noRoute, host: "192.168.1.5"))
        XCTAssertTrue(LocalNetwork.looksBlocked(SSHError.connectFailed("connect timeout"), host: "10.0.0.7"))
        XCTAssertTrue(LocalNetwork.looksBlocked(SSHError.timedOut("connecting"), host: "example-host.local"))
        // not for a public address, and not for other failures
        XCTAssertFalse(LocalNetwork.looksBlocked(noRoute, host: "192.0.2.10"))
        XCTAssertFalse(LocalNetwork.looksBlocked(SSHError.connectFailed("Connection refused (errno: 61)"), host: "192.168.1.5"))
        XCTAssertFalse(LocalNetwork.looksBlocked(SSHError.authenticationFailed, host: "192.168.1.5"))
    }

    func testAnUnreachableMachineIsExplainedInPlainWords() {
        let refused = Unreachable.reason(SSHError.connectFailed("Connection refused (errno: 61)"), host: "192.168.1.5")
        XCTAssertTrue(refused.contains("Remote Login"), refused)
        let route = Unreachable.reason(SSHError.connectFailed("No route to host (errno: 65)"), host: "192.168.1.5")
        XCTAssertTrue(route.contains("local network"), route)
        let routePublic = Unreachable.reason(SSHError.connectFailed("No route to host (errno: 65)"), host: "192.0.2.10")
        XCTAssertFalse(routePublic.contains("local network"), routePublic)
        XCTAssertTrue(Unreachable.reason(SSHError.timedOut("connecting"), host: "x").contains("did not answer"))
        XCTAssertTrue(Unreachable.reason(SSHError.herdrNotFound("x"), host: "x").contains("herdr-core"))
    }

    // MARK: C2

    private let box = String(repeating: "─", count: 40)

    func testTheTurnsTextIsWhatFollowsTheLastMessageLine() {
        let screen = """
        old stuff
        > [voice] first question

        old answer
        > [voice; typed] show me the table
          that wraps onto a second line

        Results

        | a | b |
        |---|---|
        | 1 | 2 |

        ```
        code
        ```
        """
        let t = TurnText.extract(fromScreen: screen)
        XCTAssertEqual(t, "Results\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```\ncode\n```")
    }

    func testTheInputBoxAtTheBottomAndTheSpeakCommandAreLeftOut() {
        let screen = """
        > [voice] go

        ⏺ Bash(~/.local/share/herdr-voice/say "done")
        Built 3 targets
        \(box)
        > type here
        \(box)
        """
        XCTAssertEqual(TurnText.extract(fromScreen: screen), "Built 3 targets")
    }

    func testWithNoMessageLineItIsTheEndOfTheScreenAndNothingGivesNil() {
        XCTAssertEqual(TurnText.extract(fromScreen: "line one\nline two\n"), "line one\nline two")
        XCTAssertNil(TurnText.extract(fromScreen: "> [voice] hi\n\n"))
        XCTAssertNil(TurnText.extract(fromScreen: ""))
        let long = (1...100).map { "row \($0)" }.joined(separator: "\n")
        let t = TurnText.extract(fromScreen: long)!
        XCTAssertEqual(t.split(separator: "\n").count, TurnText.maxLines)
        XCTAssertTrue(t.hasSuffix("row 100"))
    }

    // MARK: what became of a message

    func testWhatBecameOfAMessage() {
        XCTAssertEqual(Delivery.of(status: "idle"), .delivered)
        XCTAssertEqual(Delivery.of(status: nil), .delivered)
        XCTAssertEqual(Delivery.of(status: "working"), .waiting)
        XCTAssertEqual(SentMessage(reply: HearReply(status: "sent"), status: "working", turn: 3).delivery, .waiting)
        XCTAssertTrue(Delivery.failure(SSHError.closed).contains("lost"))
        XCTAssertTrue(Delivery.failure(RPCError(code: -32000, kind: "blocked", message: "blocked")).contains("Answer it first"))
        XCTAssertTrue(Delivery.failure(RPCError(code: -32000, kind: "finished", message: "finished")).contains("ended"))
    }
}
