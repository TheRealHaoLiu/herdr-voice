import Foundation
import HerdrVoiceCore
@testable import HerdrVoiceHelperKit
import XCTest

/// A transcriber that answers by a rule the test gives (a live pass gets the clip so far, the final one the whole
/// recording) and counts its calls.
final class ScriptedTranscriber: Transcriber, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [Int] = []
    private var _running = 0
    let answer: @Sendable ([Float]) async throws -> String
    init(_ answer: @escaping @Sendable ([Float]) async throws -> String) { self.answer = answer }
    /// The length of each clip given, in order.
    var calls: [Int] { lock.lock(); defer { lock.unlock() }; return _calls }
    var running: Int { lock.lock(); defer { lock.unlock() }; return _running }
    func transcribe(_ samples: [Float]) async throws -> String {
        lock.lock(); _calls.append(samples.count); _running += 1; lock.unlock()
        defer { lock.lock(); _running -= 1; lock.unlock() }
        return try await answer(samples)
    }
}

struct Failure: Error {}

/// The words shown while talking (display only), and the other state the indicator reads from the client.
@MainActor
final class LiveWordsTests: XCTestCase {
    static let fast: @Sendable (Double) async -> Void = { _ in try? await Task.sleep(nanoseconds: 10_000_000) }
    static let soFar = FakeMic.speech(seconds: 1.0)      // 16000 samples: a live pass
    static let whole = FakeMic.speech(seconds: 1.5)      // 24000 samples: the final transcription

    /// Waits up to two seconds for a condition.
    func until(_ what: String, _ ok: @escaping () -> Bool) async {
        var n = 0
        while !ok() && n < 200 { try? await Task.sleep(nanoseconds: 10_000_000); n += 1 }
        let done = ok()
        XCTAssertTrue(done, "timed out waiting for: \(what)")
    }

    func rig(_ answer: @escaping @Sendable ([Float]) async throws -> String) async throws -> (Rig, ScriptedTranscriber) {
        let t = ScriptedTranscriber(answer)
        let rig = try await Rig(focus: .agent("t7", name: "build"), transcriber: t, liveSleep: Self.fast)
        try rig.bed.status("idle")
        rig.mic.soFar = Self.soFar
        rig.mic.samples = Self.whole
        return (rig, t)
    }

    func testWordsAppearWhileRecordingAndGoOnRelease() async throws {
        let (rig, ears) = try await rig { $0.count == 24000 ? "run the tests" : "run the" }
        var changes = 0
        rig.client.onChange = { changes += 1 }
        await rig.client.talkBegan()
        XCTAssertEqual(rig.client.phase, .recording)
        await until("live words") { rig.client.liveWords == "run the" }
        XCTAssertGreaterThan(changes, 0, "the indicator is told")
        XCTAssertTrue(ears.calls.allSatisfy { $0 == 16000 }, "only the clip so far was transcribed while recording")
        let r = await rig.client.talkEnded()
        await rig.client.settle()
        XCTAssertEqual(r, .sent(HearReply(status: "sent", detail: "instruction")))
        XCTAssertEqual(rig.client.liveWords, "")
        XCTAssertEqual(ears.calls.last, 24000, "what is sent comes from the whole recording")
        XCTAssertTrue(rig.bed.sends().last?[2].hasPrefix("[voice] run the tests") ?? false)
        XCTAssertFalse(rig.bed.record("t7").contains { $0.words == "run the" }, "live words are written nowhere")
    }

    func testCancelClearsTheWords() async throws {
        let (rig, _) = try await rig { _ in "hello there" }
        await rig.client.talkBegan()
        await until("live words") { rig.client.liveWords == "hello there" }
        rig.client.talkCancelled()
        XCTAssertEqual(rig.client.liveWords, "")
        XCTAssertEqual(rig.client.phase, .idle)
        XCTAssertEqual(rig.bed.callSeq(), "", "nothing was sent")
    }

    func testADroppedRecordingClearsTheWordsAndNoPassFollows() async throws {
        let t = ScriptedTranscriber { _ in "words" }
        let focus = FakeFocus(.notAgent(TerminalAddress("t9")!))
        focus.delay = 0.3
        let rig = try await Rig(focus: focus, transcriber: t, liveSleep: Self.fast)
        rig.mic.soFar = Self.soFar
        let begun = Task { await rig.client.talkBegan() }
        await until("live words") { rig.client.liveWords == "words" }
        await begun.value   // the lookup answers: nobody hears the person, so the recording is dropped
        XCTAssertEqual(rig.client.phase, .idle)
        XCTAssertEqual(rig.client.liveWords, "")
        let n = t.calls.count
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(t.calls.count, n)
    }

    func testASlowPassDoesNotChangeWhatIsSentAndDoesNotHoldUpTheRelease() async throws {
        let (rig, ears) = try await rig { clip in
            if clip.count == 24000 { return "the right words" }
            try? await Task.sleep(nanoseconds: 400_000_000)
            return "wrong words"
        }
        await rig.client.talkBegan()
        await until("a live pass running") { ears.running == 1 }
        let started = Date()
        let r = await rig.client.talkEnded()
        XCTAssertLessThan(Date().timeIntervalSince(started), 2, "the release waits at most for the pass already running")
        XCTAssertEqual(r, .sent(HearReply(status: "sent", detail: "instruction")))
        XCTAssertTrue(rig.bed.sends().last?[2].hasPrefix("[voice] the right words") ?? false)
        XCTAssertEqual(rig.client.liveWords, "", "the slow pass's words are thrown away")
        XCTAssertEqual(ears.calls, [16000, 24000], "one pass, then the final transcription, never two at once")
    }

    func testNoPassRunsAfterRelease() async throws {
        let (rig, ears) = try await rig { $0.count == 24000 ? "final" : "so far" }
        await rig.client.talkBegan()
        await until("a live pass") { !ears.calls.isEmpty }
        _ = await rig.client.talkEnded()
        let passes = ears.calls.count, reads = rig.mic.soFarReads
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(ears.calls.count, passes, "no pass after release")
        XCTAssertEqual(rig.mic.soFarReads, reads, "the samples are not read after release")
        XCTAssertEqual(ears.calls.last, 24000)
    }

    func testShortClipsAndFailedPassesShowNothing() async throws {
        let (rig, ears) = try await rig { _ in throw Failure() }
        rig.mic.soFar = FakeMic.speech(seconds: 0.3)
        await rig.client.talkBegan()
        try await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(ears.calls, [], "a clip under half a second is not transcribed")
        rig.mic.soFar = Self.soFar
        await until("a failed pass") { !ears.calls.isEmpty }
        try await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(rig.client.liveWords, "")
        XCTAssertNil(rig.client.lastNotice, "a failed pass is not reported")
        rig.client.talkCancelled()
    }

    func testThePacingIsThePhones() {
        XCTAssertEqual(LiveWordsPace.pause(afterSeconds: 0), 0.7)
        XCTAssertEqual(LiveWordsPace.pause(afterSeconds: 2), 0.7)
        XCTAssertEqual(LiveWordsPace.pause(afterSeconds: 10), 2, accuracy: 1e-9)
        XCTAssertEqual(LiveWordsPace.shortest, 8000)
    }

    // MARK: the rest of what the indicator reads

    func testTheAgentTalkedToIsKnownOnceTheLookupAnswers() async throws {
        let focus = FakeFocus.agent("t7", name: "build")
        focus.delay = 0.2
        let rig = try await Rig(focus: focus)
        try rig.bed.status("idle")
        rig.ears.text = "hello"
        let begun = Task { await rig.client.talkBegan() }
        await until("recording") { rig.client.phase == .recording }
        XCTAssertNil(rig.client.talkingTo, "not before the lookup has answered")
        await begun.value
        XCTAssertEqual(rig.client.talkingTo?.session, "build")
        _ = await rig.client.talkEnded()
        XCTAssertNil(rig.client.talkingTo, "idle again")
        XCTAssertEqual(rig.client.threadName("t7"), "build")
    }

    func testTheAgentTalkedToIsKnownWhenTheKeyIsQuickerThanTheLookup() async throws {
        let focus = FakeFocus.agent("t7", name: "notes")
        focus.delay = 0.3
        let rig = try await Rig(focus: focus)
        try rig.bed.status("idle")
        rig.ears.text = "hello"
        var seen: [String?] = []
        rig.client.onChange = { if rig.client.phase == .hearing { seen.append(rig.client.talkingTo?.session) } }
        let begun = Task { await rig.client.talkBegan() }
        try await Task.sleep(nanoseconds: 50_000_000)
        _ = await rig.client.talkEnded()
        await begun.value
        XCTAssertTrue(seen.contains("notes"), "shown while hearing")
    }

    func testTheLineBeingReadIsKnown() async throws {
        let rig = try await Rig(focus: .agent("t7", name: "build"))
        try rig.bed.status("idle")
        await rig.talk("hello")
        XCTAssertNil(rig.client.readingThread)
        try await rig.bed.say("t7", "The build is green.")
        var told = 0
        rig.client.onChange = { told += 1 }
        await rig.client.poll()
        XCTAssertEqual(rig.client.readingThread, "t7")
        XCTAssertGreaterThan(told, 0)
        rig.voice.finishAll()
        XCTAssertNil(rig.client.readingThread)
    }

    func testANoticeKeepsItsTime() async throws {
        let rig = try await Rig(focus: FakeFocus(.herdrNotRunning))
        let before = Date()
        await rig.talk("hello")
        XCTAssertEqual(rig.client.lastNotice, "Herdr is not running, so nothing was sent.")
        let at = try XCTUnwrap(rig.client.lastNoticeAt)
        XCTAssertGreaterThanOrEqual(at, before)
        await rig.talk("hello")
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(rig.client.lastNoticeAt), at, "the same words again are a new notice")
    }
}
