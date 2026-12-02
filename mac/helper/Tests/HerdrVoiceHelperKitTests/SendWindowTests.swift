import Foundation
import HerdrVoiceCore
@testable import HerdrVoiceHelperKit
import XCTest

/// The real host, with the message's `hear` held open at two points a test chooses: before the message is written, and after
/// it is written but before `hear` returns. `entered` and `written` open when the host gets there.
final class HoldingHost: VoiceHostAccess, @unchecked Sendable {
    let inner: VoiceHostAccess
    let entered = Gate(), written = Gate()
    var before: Gate?, after: Gate?
    var fails = false
    init(_ inner: VoiceHostAccess) { self.inner = inner }
    func hear(_ call: HearCall) async throws -> HearReply {
        guard call.arguments.contains("--device") else { return try await inner.hear(call) }
        entered.open()
        if let before { await before.wait() }
        if fails { throw CommandError("the machine could not be reached") }
        let r = try await inner.hear(call)
        written.open()
        if let after { await after.wait() }
        return r
    }
    func record(terminal: String, after: Int) async throws -> [RecordLine] { try await inner.record(terminal: terminal, after: after) }
    func markHeardOnHost(terminal: String, seq: Int) async throws { try await inner.markHeardOnHost(terminal: terminal, seq: seq) }
    func threadIds() async throws -> [String] { try await inner.threadIds() }
}

/// A message to a thread while its older lines wait: from the moment the message is taken until its outcome is known, no
/// line of that thread is queued or read, whatever polls in between. A sent message makes every earlier line heard; a
/// refused or failed one leaves things as they were.
@MainActor
final class SendWindowTests: XCTestCase {
    let t7 = TerminalAddress("t7")!, t9 = TerminalAddress("t9")!

    func agent(_ a: TerminalAddress, _ name: String) -> FocusResult { .agent(FocusedAgent(address: a, name: name, space: "web")) }

    /// t7 is the speaking thread and quiet. t9 has `old` lines waiting. The focus is on t9, and `hear` is held.
    func makeRig(old: Int, speaking: Bool = false) async throws -> (Rig, HoldingHost) {
        let focus = FakeFocus(agent(t9, "other"))
        let rig = try await Rig(focus: focus)
        try rig.bed.status("idle")
        await rig.talk("hello")
        if !speaking {
            focus.result = agent(t7, "demo")
            await rig.talk("hello")
        }
        for i in 1...max(old, 1) where old > 0 { try await rig.bed.say("t9", "Old \(i).") }
        await rig.client.poll()
        await rig.client.settle()
        XCTAssertEqual(rig.client.speakingThread, speaking ? "t9" : "t7")
        XCTAssertEqual(rig.voice.spoken, [])
        XCTAssertEqual(rig.client.unheardCount(t9), old)
        focus.result = agent(t9, "other")
        let h = HoldingHost(rig.hosts.local)
        rig.hosts.front = h
        return (rig, h)
    }

    // MARK: the measured case

    func testNoOldLineStartsWhileTheMessageIsOnItsWay() async throws {
        let (rig, h) = try await makeRig(old: 15)
        h.before = Gate(); h.after = Gate()
        var lines: [String] = []
        rig.client.log = { lines.append($0) }
        let send = Task { await rig.talk("go") }
        await h.entered.wait()
        XCTAssertEqual(rig.client.speakingThread, "t9")
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken, [], "a poll before the message is written reads nothing of the thread")
        h.before?.open()
        await h.written.wait()
        try await rig.bed.say("t9", "After the message.")
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken, [], "nor after it is written, until the outcome is known")
        h.after?.open()
        let r = await send.value
        guard case .sent = r else { return XCTFail("\(r)") }
        XCTAssertEqual(rig.bed.sends().last, ["--json", "t9", "[voice; 15 spoken lines not heard] go"], "the note is as before")
        XCTAssertEqual(rig.voice.spoken, ["After the message."], "only what the agent said after the message is read")
        XCTAssertEqual(rig.client.unheardCount(t9), 0)
        rig.voice.finishAll()
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken, ["After the message."], "no old line comes back")
        XCTAssertTrue(lines.contains { $0.hasPrefix("send: not heard before this message:") && $0.contains("never read 15") })
        let after = try XCTUnwrap(rig.bed.record("t9").first { $0.words == "After the message." }?.seq)
        XCTAssertEqual(lines.filter { $0.hasPrefix("read: line starts t9 seq ") }.count, 1)
        XCTAssertFalse(lines.contains { $0.hasPrefix("read: line starts t9 seq ") && !$0.contains("seq \(after),") },
                       "\(lines.filter { $0.hasPrefix("read: line") })")
    }

    func testTheWaitingCountDropsOnceTheMessageWentIn() async throws {
        let (rig, h) = try await makeRig(old: 4)
        h.after = Gate()
        let send = Task { await rig.talk("go") }
        await h.written.wait()
        h.after?.open()
        _ = await send.value
        XCTAssertEqual(rig.client.unheardCount(t9), 0)
        XCTAssertEqual(rig.note.marks("t9")?.heard, rig.bed.record("t9").filter { $0.who != .me }.last?.seq)
        XCTAssertEqual(rig.voice.spoken, [])
    }

    // MARK: the thread already speaks

    func testOldLinesArrivingByAPollDuringTheSendAreNotRead() async throws {
        let (rig, h) = try await makeRig(old: 0, speaking: true)
        h.before = Gate(); h.after = Gate()
        let send = Task { await rig.talk("go") }
        await h.entered.wait()
        for l in ["Late one.", "Late two.", "Late three."] { try await rig.bed.say("t9", l) }
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken, [], "nothing starts while the message is on its way")
        h.before?.open()
        await h.written.wait()
        try await rig.bed.say("t9", "Reply.")
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken, [])
        h.after?.open()
        _ = await send.value
        XCTAssertEqual(rig.bed.sends().last, ["--json", "t9", "[voice] go"], "lines that came after the record was read are not counted")
        XCTAssertEqual(rig.voice.spoken, ["Reply."], "a line after the message is read, the earlier ones are heard")
        rig.voice.finishAll()
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken, ["Reply."])
        XCTAssertEqual(rig.client.unheardCount(t9), 0)
    }

    // MARK: other threads and announcements

    func testAnotherThreadsAnnouncementIsReadDuringTheSend() async throws {
        let (rig, h) = try await makeRig(old: 2)
        try await rig.bed.say("t7", "A plain line of another thread.")
        h.before = Gate()
        let send = Task { await rig.talk("go") }
        await h.entered.wait()
        try await rig.bed.say("t7", "--announce", "Build done.")
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken.count, 1, "\(rig.voice.spoken)")
        XCTAssertTrue(rig.voice.spoken.first?.contains("Build done.") == true, "\(rig.voice.spoken)")
        h.before?.open()
        _ = await send.value
        XCTAssertFalse(rig.voice.spoken.contains { $0.contains("Old") }, "\(rig.voice.spoken)")
    }

    // MARK: a message that did not go

    func testARefusedMessageLeavesTheWaitingLinesToBeRead() async throws {
        let (rig, h) = try await makeRig(old: 3)
        h.before = Gate()
        let send = Task { await rig.talk("go") }
        await h.entered.wait()
        try rig.bed.status("blocked", kind: "question")
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken, [], "held while the outcome is not known")
        h.before?.open()
        let r = await send.value
        XCTAssertEqual(r, .refused(HearReply(status: "not-sent", detail: "blocked-question")))
        XCTAssertEqual(rig.client.speakingThread, "t9")
        rig.voice.finishAll()
        await rig.client.poll()
        let lines = rig.voice.spoken.filter { $0.hasPrefix("Old ") }
        XCTAssertEqual(lines, ["Old 1.", "Old 2.", "Old 3."], "the waiting lines are read, in order, once each: \(rig.voice.spoken)")
        XCTAssertEqual(rig.client.unheardCount(t9), 0)
        XCTAssertNotNil(rig.client.lastNotice)
    }

    func testAFailedMessageLeavesTheWaitingLinesToBeRead() async throws {
        let (rig, h) = try await makeRig(old: 3)
        h.before = Gate(); h.fails = true
        let send = Task { await rig.talk("go") }
        await h.entered.wait()
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken, [])
        h.before?.open()
        let r = await send.value
        guard case .failed = r else { return XCTFail("\(r)") }
        rig.voice.finishAll()
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken.filter { $0.hasPrefix("Old ") }, ["Old 1.", "Old 2.", "Old 3."], "\(rig.voice.spoken)")
        XCTAssertEqual(rig.client.unheardCount(t9), 0)
        XCTAssertTrue(rig.client.lastNotice?.hasPrefix("Could not send.") == true, rig.client.lastNotice ?? "nil")
    }
}
