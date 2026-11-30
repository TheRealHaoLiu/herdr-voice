import XCTest
@testable import HerdrVoiceCore

/// Against the test bed: what the app hands to the machine's `hear` and what comes back. Slash commands, refusals,
/// stopping, and the phrase for yes in `config`.
extension BedTests {
    private func idle(_ link: MachineLink, _ id: String) async throws {
        try await eventually("agent idle") { try await link.api.terminal(id).status?.state == "idle" }
    }

    func testATypedSlashCommandIsEnteredUntaggedAndASpokenOneIsNot() async throws {
        let (link, vm) = try await ready()
        let (agent, log) = try await startAgent(link, label: "slash")
        _ = try await vm.sendTyped(agent, words: "first message")
        try await eventually("first logged") { self.logLines(log).count >= 1 }
        try await idle(link, agent)

        let cmd = try await vm.sendTyped(agent, words: "/compact keep the plan")
        XCTAssertEqual(cmd.reply, HearReply(status: "command"))
        XCTAssertTrue(cmd.reply.entered)
        try await eventually("the command reached the agent") { self.logLines(log).contains("/compact keep the plan") }
        XCTAssertFalse(logLines(log).contains { $0.contains("[voice") && $0.contains("/compact") }, "no tag on a command")
        let rec = try await vm.readRecord(agent)
        XCTAssertTrue(rec.contains { $0.who == .me && $0.words == "/compact keep the plan" && $0.device == "test-phone" })
        try await idle(link, agent)

        // the message after a command carries the instruction again; a spoken "/..." is never a command
        let spoken = try await vm.sendVoice(agent, words: "/compact")
        XCTAssertEqual(spoken.reply, HearReply(status: "sent", detail: "instruction"))
        try await eventually("spoken one logged") { self.logLines(log).contains { $0.hasPrefix("[voice] /compact  (Standing instruction") } }
        try await idle(link, agent)

        // a typed message that starts with / and is not a command is refused, and nothing reaches the agent
        let before = logLines(log).count
        let bad = try await vm.sendTyped(agent, words: "/not; a command")
        XCTAssertEqual(bad.reply, HearReply(status: "not-sent", detail: "bad-command"))
        XCTAssertNotNil(bad.reply.refusal)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(logLines(log).count, before)
        try await vm.deleteThread(agent)
    }

    func testRefusalsComeBackAsReasonsAndNothingIsSent() async throws {
        let (link, vm) = try await ready()
        let (agent, log) = try await startAgent(link, label: "refuse")
        // only filler sounds: nothing is left once tidied
        let empty = try await vm.sendVoice(agent, words: "um uh")
        XCTAssertEqual(empty.reply, HearReply(status: "not-sent", detail: "empty"))
        XCTAssertEqual(empty.reply.refusal, "Nothing was left to send once the words were tidied.")
        // a command while the agent works
        _ = try await link.api.send(agent, text: "please work slowly")
        try await eventually("working") { try await link.api.terminal(agent).status?.state == "working" }
        let busy = try await vm.sendTyped(agent, words: "/status")
        XCTAssertEqual(busy.reply, HearReply(status: "not-sent", detail: "busy"))
        // stopping it
        let stopped = try await vm.stop(agent)
        XCTAssertEqual(stopped.status, "stopped", "\(stopped)")
        try await eventually("the stop key reached it") { self.logLines(log).contains("KEY:esc") }
        try await idle(link, agent)
        let nothing = try await vm.stop(agent)
        XCTAssertEqual(nothing, HearReply(status: "not-stopped", detail: "not-working"))
        let now = try await vm.sendNow(agent)
        XCTAssertEqual(now, HearReply(status: "not-now", detail: "not-working"))
        XCTAssertFalse(logLines(log).contains { $0.contains("um uh") || $0.contains("/status") }, "\(logLines(log))")
        let rec = try await vm.readRecord(agent)
        XCTAssertFalse(rec.contains { $0.who == .me }, "nothing refused is recorded")
        try await vm.deleteThread(agent)
    }

    func testThePhraseForYesGoesToConfigAndIntoTheInstruction() async throws {
        let (link, vm) = try await ready()
        let dir = try await vm.host.dataDir()
        addTeardownBlock { _ = try? await vm.host.install() }
        try await vm.host.install(retention: Retention(), yes: "Tango Yankee")
        let cfg = try await link.api.fileRead(path: dir + "/config")
        XCTAssertEqual(cfg, "KEEP=50\nDAYS=7\nYES=Tango Yankee\n")
        let (agent, log) = try await startAgent(link, label: "yes")
        _ = try await vm.sendVoice(agent, words: "hello")
        try await eventually("logged") { self.logLines(log).count >= 1 }
        let first = logLines(log)[0]
        XCTAssertTrue(first.contains("The user says \"Tango Yankee\" to approve or say yes"), first)
        XCTAssertFalse(first.contains("Oscar Kilo"))
        // the phrase back to the default: the next message carries the instruction once more, with it
        try await vm.host.install(retention: Retention(), yes: nil)
        let back = try await link.api.fileRead(path: dir + "/config")
        XCTAssertEqual(back, "KEEP=50\nDAYS=7\nYES=Oscar Kilo\n")
        try await idle(link, agent)
        let again = try await vm.sendVoice(agent, words: "and now")
        XCTAssertTrue(again.reply.carriedInstruction)
        try await eventually("second logged") { self.logLines(log).count >= 2 }
        XCTAssertTrue(logLines(log)[1].contains("The user says \"Oscar Kilo\" to approve"), logLines(log)[1])
        try await vm.deleteThread(agent)
    }
}
