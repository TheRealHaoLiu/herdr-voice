import XCTest
@testable import HerdrVoiceCore

/// against the test bed: a message while a card waits goes through `hear`, which answers Deny first.
extension BedTests {
    func testAMessageWhileACardWaitsAnswersDenyAndNeverAllow() async throws {
        let (link, vm) = try await ready()
        for (words, spoken) in [("no, not that one", false), ("Oscar Kilo", true)] {
            let (agent, log) = try await startAgent(link, label: "card")
            _ = try await link.api.send(agent, text: "please ask permission")
            try await eventually("agent blocked on a permission") { try await vm.threads().first { $0.terminal == agent }?.permission != nil }
            let sent = try await vm.deliver(agent, words: words, typed: !spoken)
            XCTAssertEqual(sent.reply.status, "denied-sent", "\(sent.reply)")
            XCTAssertTrue(sent.reply.deniedFirst)
            try await eventually("the deny key, then the message") {
                let l = self.logLines(log)
                return l.contains("KEY:033") && l.contains { $0.hasPrefix(spoken ? "[voice] \(words)" : "[voice; typed] \(words)") }
            }
            let l = logLines(log)
            XCTAssertFalse(l.contains("KEY:1"), "nothing said or typed answers Allow: \(l)")
            let key = l.firstIndex(of: "KEY:033")!, msg = l.firstIndex { $0.contains(words) }!
            XCTAssertLessThan(key, msg, "Deny first, then the message")
            try await eventually("the agent says it was denied") { try await vm.readRecord(agent).contains { $0.words == "denied" } }
            try await vm.deleteThread(agent)
        }
    }

    func testAMessageWithNoCardJustSends() async throws {
        let (link, vm) = try await ready()
        let (agent, log) = try await startAgent(link, label: "nocard")
        let sent = try await vm.deliver(agent, words: "plain", typed: true)
        XCTAssertEqual(sent.status, "idle")
        XCTAssertFalse(sent.reply.deniedFirst)
        try await eventually("logged") { self.logLines(log).contains { $0.hasPrefix("[voice; typed] plain") } }
        XCTAssertFalse(logLines(log).contains { $0.hasPrefix("KEY:") })
        try await vm.deleteThread(agent)
    }
}
