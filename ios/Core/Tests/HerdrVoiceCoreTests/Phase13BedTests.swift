import XCTest
@testable import HerdrVoiceCore

/// Against the test bed: Send now and stop through `hear`, and the app's own text left in the input box.
extension BedTests {
    private func waitUntilWorking(_ link: MachineLink, _ agent: String) async throws {
        _ = try await link.api.send(agent, text: "please work slowly")
        try await eventually("working") { try await link.api.terminal(agent).status?.state == "working" }
    }
    private func count(_ log: URL, _ needle: String) -> Int { logLines(log).filter { $0.contains(needle) }.count }

    func testSendNowPressesTheProgramsKeyAndTheWaitingMessageIsHandledOnce() async throws {
        let (link, vm) = try await ready()
        let (agent, log) = try await startAgent(link, label: "sendnow", box: true)
        try await waitUntilWorking(link, agent)
        let sent = try await vm.deliver(agent, words: "when you can, run the tests", typed: true)
        XCTAssertEqual(sent.delivery, .waiting)
        try await Task.sleep(nanoseconds: 1_500_000_000)
        XCTAssertEqual(count(log, "run the tests"), 0, "it waits while the agent works: \(logLines(log))")
        XCTAssertTrue(ProgramDescriptions.canSendNow(app: "claude-code"))
        let now = try await vm.sendNow(agent)
        XCTAssertEqual(now, HearReply(status: "now"))
        try await eventually("the send-now key, then the message, once") { self.count(log, "run the tests") == 1 && self.logLines(log).contains("KEY:sendnow") }
        let l = logLines(log)
        XCTAssertFalse(l.contains("KEY:esc"), "Send now is not the stop key: \(l)")
        XCTAssertLessThan(l.firstIndex(of: "KEY:sendnow")!, l.firstIndex { $0.contains("run the tests") }!)
        try await eventually("its answer") { try await vm.readRecord(agent).contains { $0.words.contains("heard: when you can, run the tests") } }
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(count(log, "run the tests"), 1)
        let box = try await vm.inputBox(agent)
        XCTAssertEqual(box, .empty, "nothing is left in the input box")
        try await vm.deleteThread(agent)
    }

    func testSendNowIsRefusedForAProgramWithNoKey() async throws {
        let (link, vm) = try await ready()
        let (agent, _) = try await startAgent(link, label: "nokey", box: true, app: "codex")
        XCTAssertFalse(ProgramDescriptions.canSendNow(app: "codex"))
        let r = try await vm.sendNow(agent)
        XCTAssertEqual(r, HearReply(status: "not-now", detail: "no-key"), "no key, no press")
        XCTAssertNotNil(r.refusal)
        try await vm.deleteThread(agent)
    }

    func testStopHandsTheWaitingMessageBackAndSubmitSendsItOnce() async throws {
        let (link, vm) = try await ready()
        let (agent, log) = try await startAgent(link, label: "unsent", box: true)
        try await waitUntilWorking(link, agent)
        _ = try await vm.deliver(agent, words: "first thought", typed: true)
        let r = try await vm.stop(agent)
        XCTAssertEqual(r.status, "stopped", "\(r)")
        try await eventually("the message is in the input box") { try await vm.inputBox(agent).ownText?.contains("first thought") == true }
        XCTAssertEqual(count(log, "first thought"), 0, "the stop key does not submit it: \(logLines(log))")
        let pressed = try await vm.submitOwnText(agent)
        XCTAssertTrue(pressed)
        try await eventually("handled once") { self.count(log, "first thought") == 1 }
        try await Task.sleep(nanoseconds: 1_000_000_000)
        XCTAssertEqual(count(log, "first thought"), 1)
        let box = try await vm.inputBox(agent)
        XCTAssertEqual(box, .empty)
        let again = try await vm.submitOwnText(agent)
        XCTAssertFalse(again, "nothing of the app's is there, so Enter is not pressed")
        try await vm.deleteThread(agent)
    }

    func testASecondMessageWhileTheFirstSitsThereArrivesAsTwoLines() async throws {
        let (link, vm) = try await ready()
        let (agent, log) = try await startAgent(link, label: "two", box: true)
        try await waitUntilWorking(link, agent)
        _ = try await vm.deliver(agent, words: "first thought", typed: true)
        _ = try await vm.stop(agent)
        try await eventually("the first is in the box") { try await vm.inputBox(agent).ownText?.contains("first thought") == true }
        _ = try await vm.deliver(agent, words: "second thought", typed: true)
        try await eventually("two lines") { self.count(log, "first thought") >= 1 && self.count(log, "second thought") >= 1 }
        let l = logLines(log).filter { $0.contains("thought") }
        XCTAssertEqual(l.count, 2, "\(l)")
        XCTAssertTrue(l[0].hasPrefix("[voice; typed] first thought"), l[0])
        XCTAssertTrue(l[1].hasPrefix("[voice; typed] second thought"), l[1])
        XCTAssertFalse(l.contains { $0.contains("first thought") && $0.contains("second thought") }, "never joined into one line")
        try await vm.deleteThread(agent)
    }

    func testTextThatIsNotTheAppsIsNeverSubmitted() async throws {
        let (link, vm) = try await ready()
        let (agent, log) = try await startAgent(link, label: "foreign", box: true)
        // the person types at the terminal itself: text with no prefix, left in the box
        _ = try await link.api.keys(agent, ["h", "i", "space", "t", "h", "e", "r", "e"])
        try await eventually("typed text in the box") { try await vm.inputBox(agent) == .text("hi there", own: false) }
        let pressed = try await vm.submitOwnText(agent)
        XCTAssertFalse(pressed)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(logLines(log).filter { $0.contains("hi there") }.count, 0)
        // a new message of the app does not submit it either; it is typed after it, the person's text stays theirs
        try await vm.deleteThread(agent)
    }
}
