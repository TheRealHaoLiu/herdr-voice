import XCTest
@testable import HerdrVoiceCore

/// against the test bed: the app's messages found in the record that the machine's `hear` writes, and the permission
/// request sent back to `hear` exactly as herdr-core gave it.
extension BedTests {
    func testWhatHearRecordsIsFoundByTheOutboxRule() async throws {
        let (link, vm) = try await ready()
        let (agent, _) = try await startAgent(link, label: "outbox")
        let before = try await vm.readRecord(agent).last?.seq ?? 0
        // typed over several lines: recorded with spaces for the line breaks
        let typed = "first line\nsecond line\n\nthird line"
        let r = try await vm.sendTyped(agent, words: typed)
        XCTAssertTrue(r.reply.sent, "\(r.reply)")
        try await eventually("agent idle again") { try await link.api.terminal(agent).status?.state == "idle" }
        // spoken: recorded tidied
        let spoken = "um please please check the logs"
        let s = try await vm.sendVoice(agent, words: spoken)
        XCTAssertTrue(s.reply.sent, "\(s.reply)")
        let lines = try await vm.readRecord(agent, after: before)
        let mine = lines.filter { $0.who == .me }
        XCTAssertEqual(mine.count, 2, "\(lines)")
        XCTAssertNotEqual(mine.first?.words, typed)
        let items = [OutboxMatch.Item(words: typed, spoken: false, seqBefore: before),
                     OutboxMatch.Item(words: spoken, spoken: true, seqBefore: before)]
        XCTAssertEqual(OutboxMatch.assign(items, lines: lines, device: vm.deviceId), mine.map(\.seq))
        // a send whose call failed: each is found in the record, so a retry would not send it again
        XCTAssertEqual(OutboxMatch.arrived(items[0], others: [], lines: lines, device: vm.deviceId), mine.first?.seq)
        XCTAssertEqual(OutboxMatch.arrived(items[1], others: [items[0]], lines: lines, device: vm.deviceId), mine.last?.seq)
        // a message that never went is not found
        let never = OutboxMatch.Item(words: "never sent", spoken: false, seqBefore: before)
        XCTAssertNil(OutboxMatch.arrived(never, others: items, lines: lines, device: vm.deviceId))
        try await vm.deleteThread(agent)
    }

    /// The fake agent asks permission for `request` and the app sees the card.
    private func ask(_ link: MachineLink, _ vm: VoiceMachine, _ agent: String, _ request: String) async throws -> PermissionRequest {
        let b64 = Data(request.utf8).base64EncodedString().replacingOccurrences(of: "=", with: "")
        _ = try await link.api.send(agent, text: "please ask permission b64:\(b64)")
        try await eventually("agent blocked on a permission for \(request.debugDescription)") {
            try await vm.threads().first { $0.terminal == agent }?.permission != nil
        }
        let p = try await vm.threads().first { $0.terminal == agent }?.permission
        return try XCTUnwrap(p)
    }

    private static let longRequest = "approve Bash: " + (1...70).map { "echo step-\($0);" }.joined(separator: " ")

    /// The agent asks for `request`, the app's Allow names the request of its card, and `hear` presses Allow.
    private func allowIsAnswered(_ request: String, label: String) async throws -> PermissionRequest {
        let (link, vm) = try await ready()
        let (agent, log) = try await startAgent(link, label: label)
        // herdr-core takes no control character in a status report, so the agent reports a line break or a tab as a
        // space, which is also how `hear` reads the JSON escapes of one. The card is then made as the app makes it from
        // a status that holds the request with its line breaks and tabs.
        let onScreen = String(String.UnicodeScalarView(request.unicodeScalars.map { $0.value < 0x20 ? " " : $0 }))
        var p = try await ask(link, vm, agent, onScreen)
        if onScreen != request {
            var t = try await link.api.terminal(agent)
            t.status?.msg = request
            p = try XCTUnwrap(PermissionRequest(terminal: t))
            XCTAssertEqual(p.request, request)
        }
        let r = try await vm.answerPermission(agent, allow: true, shown: p.request)
        XCTAssertEqual(r, HearReply(status: "answered", detail: "allow"), "request \(p.request.debugDescription)")
        try await eventually("the agent saw the key") { self.logLines(log).contains("KEY:1") }
        try await vm.deleteThread(agent)
        return p
    }

    func testAllowForAMultiLineRequestIsAnswered() async throws {
        _ = try await allowIsAnswered("approve Bash: echo one\necho two\n\n  echo three\r\n", label: "shown-lines")
    }

    func testAllowForARequestWithQuotesAndATabIsAnswered() async throws {
        _ = try await allowIsAnswered("approve Bash: printf \"%s\\n\" 'it''s'\t\"quoted\" `date` $HOME", label: "shown-quotes")
    }

    func testAllowForANonASCIIRequestIsAnswered() async throws {
        let p = try await allowIsAnswered("approve Edit: café naïve\u{00A0}résumé 日本語\u{2003}über\u{00A0}\u{00A0}end 🚀", label: "shown-text")
        XCTAssertTrue(p.request.contains("\u{00A0}"), "herdr-core gave the no-break space")
    }

    func testAllowForARequestLongerThan400IsAnswered() async throws {
        XCTAssertGreaterThan(Self.longRequest.count, 800)
        let p = try await allowIsAnswered(Self.longRequest, label: "shown-long")
        XCTAssertGreaterThan(p.request.count, 400, "herdr-core gave the long request in full")
    }

    func testARequestThatDiffersOnlyAfterCharacter400IsNotAllowed() async throws {
        let (link, vm) = try await ready()
        let (agent, log) = try await startAgent(link, label: "shown-late")
        let p = try await ask(link, vm, agent, Self.longRequest)
        XCTAssertGreaterThan(p.request.count, 500)
        // what the person saw differs from the request on screen only after character 400
        var seen = Array(p.request)
        seen[480] = seen[480] == "X" ? "Y" : "X"
        let r = try await vm.answerPermission(agent, allow: true, shown: String(seen))
        XCTAssertEqual(r.status, "changed", "\(r)")
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertFalse(logLines(log).contains { $0.hasPrefix("KEY:") }, "nothing pressed: \(logLines(log))")
        let still = try await link.api.terminal(agent).status?.state
        XCTAssertEqual(still, "blocked")
        _ = try await vm.answerPermission(agent, allow: false)
        try await vm.deleteThread(agent)
    }
}
