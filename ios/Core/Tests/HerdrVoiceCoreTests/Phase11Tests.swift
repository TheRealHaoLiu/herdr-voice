import XCTest
@testable import HerdrVoiceCore

/// a line older than the person's own latest message is never unheard.
final class Phase11Tests: XCTestCase {
    private func l(_ n: Int, _ who: RecordLine.Who = .agent) -> RecordLine { RecordLine(seq: n, at: 1, who: who, words: "x") }

    /// The case seen on a phone: a record to line 139 (the report says 140; an agent line 140 after the person's
    /// message at 139 is a new line under the rule and is checked below), the person's own lines at 127, 129 ... 139, the agent's
    /// answers between them, and the heard mark at 126.
    private var seen: [RecordLine] {
        (100...139).map { n in l(n, n >= 127 && n % 2 == 1 ? .me : .agent) }
    }

    func testTheCaseFromThePhoneHasNothingUnheardAndNothingToRead() {
        XCTAssertEqual(UnheardCount.count(lines: seen, heard: 126), 0)
        XCTAssertEqual(UnheardCount.unheard(lines: seen, heard: 126), [], "nothing is queued to be read")
        XCTAssertEqual(UnheardCount.floor(lines: seen, heard: 126), 139)
    }

    func testAnAnswerAfterTheLatestMessageOfTheCaseIsTheOnlyUnheardLine() {
        XCTAssertEqual(UnheardCount.unheard(lines: seen + [l(140)], heard: 126).map(\.seq), [140])
    }

    func testAnAgentLineAfterThePersonsLatestMessageIsUnheard() {
        let more = seen + [l(140), l(141), l(142, .announce)]
        XCTAssertEqual(UnheardCount.unheard(lines: more, heard: 126).map(\.seq), [140, 141, 142])
        XCTAssertEqual(UnheardCount.count(lines: more, heard: 126), 3)
        // and what is queued to read follows: the queue floor never goes under the person's message
        XCTAssertEqual(UnheardCount.unheard(lines: more, heard: 141).map(\.seq), [142])
    }

    func testWithNoMessageOfThePersonTheMarkAloneDecides() {
        let ls = (1...6).map { l($0) }
        XCTAssertEqual(UnheardCount.unheard(lines: ls, heard: 4).map(\.seq), [5, 6])
        XCTAssertEqual(UnheardCount.unheard(lines: ls, heard: nil).count, 6)
        XCTAssertEqual(UnheardCount.floor(lines: ls, heard: nil), 0)
    }

    func testAnAnnouncementFollowsTheSameRule() {
        let ls = [l(1, .announce), l(2, .me), l(3, .announce)]
        XCTAssertEqual(UnheardCount.unheard(lines: ls, heard: 0).map(\.seq), [3], "the announcement before the message is not unheard")
        XCTAssertEqual(UnheardCount.unheard(lines: [l(1, .announce)], heard: 0).map(\.seq), [1])
    }

    func testSendingMarksTheLastLineBeforeTheMessageOnceAndNeverBackwards() {
        let ls = [l(5), l(6), l(7, .me)]
        XCTAssertEqual(UnheardCount.markOnSending(lines: ls, messageSeq: 7, heard: 4), 6)
        XCTAssertNil(UnheardCount.markOnSending(lines: ls, messageSeq: 7, heard: 6), "already there: not written again")
        XCTAssertNil(UnheardCount.markOnSending(lines: ls, messageSeq: 7, heard: 9), "never backwards")
        XCTAssertNil(UnheardCount.markOnSending(lines: [l(7, .me)], messageSeq: 7, heard: 0), "nothing before it")
    }
}

/// another machine's terminals are not this machine's sessions.
final class Phase11SessionsTests: XCTestCase {
    private func term(_ address: String, state: String = "idle") -> Terminal {
        Terminal(address: address, name: "n-" + address, state: "live", status: TerminalStatus(state: state, app: "claude-code"))
    }

    func testATerminalListWithBothKindsKeepsOnlyThisMachinesSessions() throws {
        // as herdr-core sends it: its own terminals and, under machine/terminal, those of a machine it is connected to
        let json = #"{"terminals":[{"address":"t1","state":"live","status":{"state":"idle","app":"claude-code"}},{"address":"example-peer/t4","state":"live","status":{"state":"working","app":"claude-code"}},{"address":"t2","state":"live","status":{"state":"blocked","app":"claude-code"}},{"address":"example-peer/t9","state":"live","reported":false,"argv":["claude"]}]}"#
        let list = try JSONDecoder().decode([String: [Terminal]].self, from: Data(json.utf8))["terminals"]!
        XCTAssertEqual(list.count, 4)
        let sessions = VoiceMachine.sessions(coreId: "core", from: list)
        XCTAssertEqual(sessions.map(\.terminal), ["t1", "t2"])
        XCTAssertFalse(sessions.contains { $0.terminal.contains("/") })
        XCTAssertTrue(list.filter { $0.address.contains("/") }.allSatisfy { !$0.isAgent && !$0.isStarting })
    }

    func testTheCountsAndEveryViewStartFromThatList() {
        let list = [term("t1"), term("peer/t2"), term("peer/t3", state: "working")]
        XCTAssertEqual(VoiceMachine.sessions(coreId: "c", from: list).count, 1)
        XCTAssertEqual(VoiceMachine.sessions(coreId: "c", from: [term("peer/t2")]), [], "a machine with only foreign terminals has no sessions")
    }
}

/// every error the person can be shown is a sentence, read through the system's own `LocalizedError`.
final class Phase11ErrorsTests: XCTestCase {
    private var every: [Error] {
        let info = HostKeyInfo(line: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIA==")
        let ssh: [SSHError] = [
            .hostKeyMismatch(presentedFingerprint: "SHA256:abc", presentedLine: "ssh-ed25519 AAAA"), .hostKeyProbed(info),
            .authenticationFailed, .connectFailed("No route to host"), .connectFailed("NIOCore.IOError(errnoCode: 61, reason: \"connect\")"),
            .channelFailed("closed"), .channelFailed("NIOCore.ChannelError error 1."), .timedOut("the machine did not answer"), .closed, .herdrNotFound("Looked on the path."),
        ]
        let keys: [KeyStoreError] = [.notFound, .unreadable("The file is empty."), .secureEnclaveUnavailable, .keychain(-25300), .keychain(0)]
        let host: [VoiceHostError] = [.badTerminalId("../x"), .badPath("/etc"), .remote("no space left"), .missingResource]
        let sessions: [VoiceMachine.SessionError] = [.noSuchFolder("/nowhere"), .programNotFound("claude")]
        let rpc = [RPCError(code: -32000, kind: "not_found", message: "no such terminal"), RPCError(code: 1, kind: "conflict", message: "")]
        var all: [Error] = ssh + keys + host + sessions + rpc
        all.append(NSError(domain: "HerdrVoiceCore.SomethingElse", code: 3))   // an error with no words of its own
        return all
    }

    func testEveryErrorHasASentenceFromTheSystemInterfaceAndNoTypeName() {
        let typeNames = ["SSHError", "KeyStoreError", "VoiceHostError", "VoiceError", "SessionError", "RPCError", "HerdrVoiceCore", "NIOCore", "NIOSSH", "Optional("]
        for e in every {
            let system = e.localizedDescription          // what the system's own interface returns
            let shown = PlainError.message(e)            // what the screens show
            for m in [system, shown] where !(e is NSError && String(describing: type(of: e)) == "NSError" && m == system) {
                XCTAssertFalse(m.isEmpty, "\(e)")
                XCTAssertTrue(".!?)".contains(m.last!), "not a sentence: \(m)")
                for n in typeNames { XCTAssertFalse(m.contains(n), "\(n) in: \(m)") }
                XCTAssertNil(m.range(of: #"error \d+"#, options: .regularExpression), "a number as an error: \(m)")
                XCTAssertFalse(m.contains("The operation couldn"), m)
            }
        }
    }

    func testAnErrorWithNoWordsOfItsOwnIsPutInPlainWords() {
        struct Plain: Error {}
        let shown = PlainError.message(Plain())
        XCTAssertFalse(PlainError.looksLikeTypeAndNumber(shown))
        XCTAssertFalse(shown.contains("Plain"))
    }
}
