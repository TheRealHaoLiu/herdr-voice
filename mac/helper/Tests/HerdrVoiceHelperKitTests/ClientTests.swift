import Foundation
import HerdrVoiceCore
@testable import HerdrVoiceHelperKit
import XCTest

/// The client against the real `host/hear` and `host/say` (installed in a scratch folder, `hc` stubbed), with fakes for the
/// focus, the microphone, the transcription and the voice.
@MainActor
final class ClientTests: XCTestCase {
    func instruction(_ bed: TestBed) throws -> String {
        let raw = try String(contentsOf: bed.data.appendingPathComponent("instruction"), encoding: .utf8)
        let line = String(raw.split(separator: "\n", omittingEmptySubsequences: false).first ?? "")
        // hear writes the say path with $HOME shown as ~ ; the bed's HOME is not the data folder's parent, so it is in full
        return line.replacingOccurrences(of: "{say}", with: bed.data.appendingPathComponent("say").path)
            .replacingOccurrences(of: "{yes}", with: "Oscar Kilo")
    }

    // MARK: a spoken message reaches hear with the right terminal and notes

    func testSpokenMessageReachesHearWithTerminalTagAndInstruction() async throws {
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.status("idle")
        let r = await rig.talk("um, run the the tests")
        XCTAssertEqual(r, .sent(HearReply(status: "sent", detail: "instruction")))
        XCTAssertEqual(rig.bed.callSeq(), "get send")
        let send = try XCTUnwrap(rig.bed.sends().first)
        // tidying is hear's: the sound and the repeat are gone; the tag and the standing instruction are hear's too
        XCTAssertEqual(send, ["--json", "t7", "[voice] run the tests  " + (try instruction(rig.bed))])
        // the person's line is in the record, from this device, and this device is the one the thread last heard from
        let mine = try XCTUnwrap(rig.bed.record("t7").last)
        XCTAssertEqual(mine.who, .me); XCTAssertEqual(mine.device, "mac-test1"); XCTAssertEqual(mine.words, "run the tests")
        XCTAssertEqual(rig.note.marks("t7")?.from, "mac-test1")
        XCTAssertEqual(rig.client.speakingThread, "t7")
        XCTAssertEqual(rig.voice.spoken, [], "a sent message is not answered by the helper's own voice")

        // the second message carries no instruction
        let r2 = await rig.talk("and the slow ones")
        XCTAssertEqual(r2, .sent(HearReply(status: "sent")))
        XCTAssertEqual(rig.bed.sends().last, ["--json", "t7", "[voice] and the slow ones"])
    }

    func testRemoteAddressGivesThatMachinesTerminalId() async throws {
        // a terminal on another machine: its own hear is given its own id (t7), never the machine/t7 address
        let fake = RecordingHost()
        let hosts = OneHost(host: fake)
        let mic = FakeMic(), voice = FakeVoice()
        let c = VoiceClient(deviceId: "mac-test1", hosts: hosts, focus: FakeFocus.agent("box/t7"), microphone: mic,
                            transcriber: FakeTranscriber("check the logs"), voice: voice)
        await c.talkBegan()
        let r = await c.talkEnded()
        XCTAssertEqual(r, .sent(HearReply(status: "sent")))
        XCTAssertEqual(fake.calls.first?.arguments, ["--stdin", "--terminal", "t7", "--device", "mac-test1"])
        XCTAssertEqual(fake.calls.first?.input.map { String(decoding: $0, as: UTF8.self) }, "words\tcheck the logs\n")
        XCTAssertEqual(hosts.machines.first ?? nil, "box")
    }

    // MARK: an agent line written by say is read once and marked heard

    func testAgentLineIsReadOnceAndMarkedHeard() async throws {
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.status("idle")
        await rig.talk("run the tests")
        try await rig.bed.say("t7", "Done, the tests pass.")
        let seq = try XCTUnwrap(rig.bed.record("t7").last?.seq)
        await rig.client.poll()
        await rig.client.settle()
        XCTAssertEqual(rig.voice.spoken, ["Done, the tests pass."])
        XCTAssertEqual(rig.note.marks("t7")?.heard, seq, "a line counts as heard when it starts playing")
        await rig.client.poll()
        rig.voice.finishAll()
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken, ["Done, the tests pass."], "read once")
        XCTAssertEqual(rig.client.unheardCount(TerminalAddress("t7")!), 0)
    }

    func testHeardMarkReachesTheHostsSay() async throws {
        // with KEEP=none the host's say --heard removes what was heard: proof that the mark reached the host
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.config("KEEP=none\n")
        try rig.bed.status("idle")
        await rig.talk("hello")
        try await rig.bed.say("t7", "First answer.")
        await rig.client.poll()
        await rig.client.settle()
        XCTAssertEqual(rig.voice.spoken, ["First answer."])
        XCTAssertFalse(rig.bed.record("t7").contains { $0.words == "First answer." }, "the heard line is gone from the record")
    }

    // MARK: lines for a thread that is not the speaking thread wait as unheard

    func testLinesOfAnotherThreadWaitAsUnheard() async throws {
        let rig = try await Rig(focus: .agent("t7"))
        rig.focus.names["t8"] = "other"
        try rig.bed.status("idle")
        await rig.talk("hello")
        try await rig.bed.say("t8", "seed")   // t8 exists before the helper looks
        await rig.client.discoverThreads()
        await rig.client.poll()
        try await rig.bed.say("t8", "A line for the other thread.")
        await rig.client.poll()
        await rig.client.settle()
        XCTAssertEqual(rig.voice.spoken, [])
        XCTAssertEqual(rig.client.unheardCount(TerminalAddress("t8")!), 2)
        XCTAssertNil(rig.note.marks("t8")?.heard)

        // pinned, this Mac speaks for every thread, but still one voice at a time: the other thread's plain lines wait,
        // its announcement is read next, starting with its name
        await rig.client.setPinned(true)
        XCTAssertTrue(rig.client.isPinned)
        try await rig.bed.say("t8", "--announce", "The build is done.")
        await rig.client.poll()
        await rig.client.settle()
        XCTAssertEqual(rig.voice.spoken, ["other. The build is done."])
        XCTAssertNil(rig.note.marks("t8")?.heard, "an announcement does not mark the earlier unheard lines as heard")
        XCTAssertEqual(rig.client.unheardCount(TerminalAddress("t8")!), 3)
    }

    func testWithoutBeingTheSpeakingDeviceNothingIsRead() async throws {
        // another device spoke to the thread last and nothing is pinned: this Mac stays quiet and the line waits
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.status("idle")
        await rig.talk("hello")
        _ = try await rig.hosts.notes.update { $0.markFrom("t7", device: "phone-1", at: nowMs()); $0.touchDevice("phone-1", name: "phone", now: nowMs()) }
        await rig.client.refreshNotes()
        try await rig.bed.say("t7", "For the phone.")
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken, [])
        XCTAssertEqual(rig.client.unheardCount(TerminalAddress("t7")!), 1)
    }

    // MARK: talking over a reply produces the interrupted note

    func testTalkingOverAReplyCarriesTheInterruptedNote() async throws {
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.status("idle")
        await rig.talk("hello")
        try await rig.bed.say("t7", "Here is a long answer about the build.")
        try await rig.bed.say("t7", "And a second line.")
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken, ["Here is a long answer about the build."])
        rig.voice.heardText = "Here is a long"
        rig.ears.text = "wait, try the other one"
        await rig.client.talkBegan()
        XCTAssertTrue(rig.voice.isPaused, "talking pauses the voice")
        let r = await rig.client.talkEnded()
        await rig.client.settle()
        XCTAssertEqual(r, .sent(HearReply(status: "sent")))
        XCTAssertEqual(rig.bed.sends().last,
                       ["--json", "t7", "[voice; interrupted after: \"…Here is a long\"; 1 spoken line not heard] wait, try the other one"])
        XCTAssertFalse(rig.voice.isBusy, "the rest of the reply is dropped")
        await rig.client.poll()
        XCTAssertEqual(rig.voice.spoken.count, 1, "the dropped line is not read after the message")
    }

    func testAPhantomWhileTalkingOverLetsTheReplyCarryOn() async throws {
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.status("idle")
        await rig.talk("hello")
        try await rig.bed.say("t7", "A reply that goes on.")
        await rig.client.poll()
        let before = rig.bed.calls().count
        rig.ears.text = "Thank you."
        await rig.client.talkBegan()
        XCTAssertTrue(rig.voice.isPaused)
        let r = await rig.client.talkEnded()
        XCTAssertEqual(r, .dropped(.phantom))
        XCTAssertEqual(rig.bed.calls().count, before, "nothing reached the machine")
        XCTAssertEqual(rig.voice.resumes, 1, "the paused reply carries on")
        rig.voice.finish()
        XCTAssertEqual(rig.voice.spoken.last, "Nothing sent. That did not sound like a message.")
    }

    // MARK: the stop phrase stops and sends no text

    func testStopPhraseStopsTheTurnAndSendsNoText() async throws {
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.status("working", call: 1)
        try rig.bed.status("idle")
        let r = await rig.talk("Sierra Tango.")
        XCTAssertEqual(r, .stop(.agentStopped))
        XCTAssertEqual(rig.bed.callSeq(), "get interrupt get")
        XCTAssertEqual(rig.bed.sends().count, 0)
        XCTAssertTrue(rig.bed.record("t7").isEmpty, "no text was recorded")
        XCTAssertEqual(rig.voice.spoken, ["Agent stopped."])
    }

    func testStopPhraseDeniesAWaitingPermissionFirst() async throws {
        let rig = try await Rig(focus: .agent("t7", blocked: true))
        try rig.bed.status("blocked", kind: "permission", msg: "approve Bash: ls", call: 1)
        try rig.bed.status("working", call: 2)
        try rig.bed.status("idle")
        let r = await rig.talk("sierra tango")
        XCTAssertEqual(r, .stop(.agentStopped))
        XCTAssertEqual(rig.bed.callSeq(), "get keys get interrupt get")
        XCTAssertEqual(rig.bed.calls()[1].args, ["--json", "t7", "esc"])
        XCTAssertEqual(rig.bed.sends().count, 0)
    }

    // MARK: a phantom transcript is not sent

    func testPhantomTranscriptIsNotSent() async throws {
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.status("idle")
        let r1 = await rig.talk("Thank you.")
        XCTAssertEqual(r1, .dropped(.phantom))
        let r2 = await rig.talk("uh, yeah")
        XCTAssertEqual(r2, .dropped(.phantom))
        let r3 = await rig.talk("deploy it now", samples: FakeMic.silence(seconds: 1.5))
        XCTAssertEqual(r3, .dropped(.nearSilent))
        XCTAssertEqual(rig.bed.callSeq(), "", "nothing reached the machine")
        XCTAssertEqual(rig.voice.spoken.first, "Nothing sent. That did not sound like a message.")
    }

    func testTooShortAndNothingHeardAreNotSent() async throws {
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.status("idle")
        let r4 = await rig.talk("run it", samples: FakeMic.speech(seconds: 0.2))
        XCTAssertEqual(r4, .tooShort)
        let r5 = await rig.talk("")
        XCTAssertEqual(r5, .nothingHeard)
        XCTAssertEqual(rig.bed.callSeq(), "")
    }

    func testTheYesPhraseGoesAsTheSettingSpellsIt() async throws {
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.status("idle")
        let r6 = await rig.talk("oskar kilo.")
        XCTAssertEqual(r6, .sent(HearReply(status: "sent", detail: "instruction")))
        XCTAssertTrue(rig.bed.sends().first?[2].hasPrefix("[voice] Oscar Kilo  ") ?? false)
    }

    // MARK: no focused agent means nothing is sent

    func testNoFocusedAgentSendsNothingAndSaysSo() async throws {
        let rig = try await Rig(focus: FakeFocus(.notAgent(TerminalAddress("t9")!)))
        rig.ears.text = "run the tests"
        await rig.client.talkBegan()
        XCTAssertFalse(rig.mic.open, "the recording is dropped as soon as the lookup says nobody can hear")
        let r7 = await rig.client.talkEnded()
        XCTAssertEqual(r7, TalkResultNone)
        XCTAssertEqual(rig.bed.callSeq(), "")
        XCTAssertEqual(rig.voice.spoken, ["The terminal selected in Herdr is not an agent, so nothing was sent."])
    }

    func testHerdrNotRunningSendsNothingEvenWhenTheKeyIsQuicker() async throws {
        let focus = FakeFocus(.herdrNotRunning)
        focus.delay = 0.3
        let rig = try await Rig(focus: focus)
        rig.ears.text = "run the tests"
        let begun = Task { await rig.client.talkBegan() }
        try await Task.sleep(nanoseconds: 50_000_000)   // the key goes up before the lookup has answered
        let r = await rig.client.talkEnded()
        await begun.value
        XCTAssertEqual(r, .noAgent(.herdrNotRunning))
        XCTAssertEqual(rig.bed.callSeq(), "")
        XCTAssertEqual(rig.voice.spoken, ["Herdr is not running, so nothing was sent."])
    }

    // MARK: mute

    func testMuteSilencesEverythingAndLinesWait() async throws {
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.status("idle")
        await rig.talk("hello")
        rig.client.setMuted(true)
        try await rig.bed.say("t7", "Said while muted.")
        await rig.client.poll()
        let r8 = await rig.talk("Thank you.")
        XCTAssertEqual(r8, .dropped(.phantom))
        XCTAssertEqual(rig.voice.spoken, [], "neither agent lines nor the helper's own words while muted")
        XCTAssertEqual(rig.client.unheardCount(TerminalAddress("t7")!), 1)
        rig.client.setMuted(false)
        XCTAssertEqual(rig.voice.spoken, ["Said while muted."], "the speaking thread's unheard lines are read when mute ends")
    }

    func testARefusalIsSaid() async throws {
        let rig = try await Rig(focus: .agent("t7"))
        try rig.bed.status("blocked", kind: "question")
        let r = await rig.talk("yes the first one")
        XCTAssertEqual(r, .refused(HearReply(status: "not-sent", detail: "blocked-question")))
        XCTAssertEqual(rig.bed.sends().count, 0)
        XCTAssertEqual(rig.voice.spoken, [HearReply.reason("blocked-question")])
    }
}

let TalkResultNone = VoiceClient.TalkResult.none

extension FakeFocus {
    convenience init(agent a: String) { self.init(.agent(FocusedAgent(address: TerminalAddress(a)!))) }
}

/// A host that only records the hear calls it was given and answers `sent`.
final class RecordingHost: VoiceHostAccess, @unchecked Sendable {
    private let lock = NSLock()
    private var _calls: [HearCall] = []
    var calls: [HearCall] { lock.lock(); defer { lock.unlock() }; return _calls }
    func hear(_ call: HearCall) async throws -> HearReply { lock.lock(); _calls.append(call); lock.unlock(); return HearReply(status: "sent") }
    func record(terminal: String, after: Int) async throws -> [RecordLine] { [] }
    func markHeardOnHost(terminal: String, seq: Int) async throws {}
    func threadIds() async throws -> [String] { [] }
}

final class OneHost: HostDirectory, @unchecked Sendable {
    let h: VoiceHostAccess
    let n = MemoryNotes()
    private let lock = NSLock()
    private var _machines: [String?] = []
    var machines: [String?] { lock.lock(); defer { lock.unlock() }; return _machines.filter { $0 != nil } }
    init(host: VoiceHostAccess) { h = host }
    func host(_ machine: String?) -> VoiceHostAccess { lock.lock(); _machines.append(machine); lock.unlock(); return h }
    func notes(_ machine: String?) -> NoteAccess { n }
}
