import XCTest
@testable import HerdrVoiceCore

/// no network.
final class LogicTests: XCTestCase {
    // MARK: who speaks
    let now: Int64 = 1_790_000_000_000
    func devices(online: [String] = [], offline: [String] = []) -> [String: DeviceInfo] {
        var d: [String: DeviceInfo] = [:]
        for id in online { d[id] = DeviceInfo(name: id, seen: now - 5_000) }
        for id in offline { d[id] = DeviceInfo(name: id, seen: now - 3_600_000) }
        return d
    }
    func testPinnedDeviceSpeaksForEveryThread() {
        let pin = Pin(device: "phone", at: now)
        let marks = ThreadMarks(from: "mac")
        XCTAssertEqual(SpeakerRule.speakingDevice(pin: pin, marks: marks, devices: devices(online: ["phone", "mac"]), now: now), "phone")
        XCTAssertEqual(SpeakerRule.speakingDevice(pin: pin, marks: nil, devices: devices(online: ["phone"]), now: now), "phone")
    }
    func testFollowsTheDeviceTheThreadWasLastSpokenToFrom() {
        let marks = ThreadMarks(from: "mac")
        XCTAssertEqual(SpeakerRule.speakingDevice(pin: nil, marks: marks, devices: devices(online: ["phone", "mac"]), now: now), "mac")
        // a released pin (device nil) falls back to following
        XCTAssertEqual(SpeakerRule.speakingDevice(pin: Pin(device: nil, at: now), marks: marks, devices: devices(online: ["mac"]), now: now), "mac")
    }
    func testNobodySpeaksWithNeitherPinNorFollower() {
        XCTAssertNil(SpeakerRule.speakingDevice(pin: nil, marks: nil, devices: devices(online: ["phone"]), now: now))
        XCTAssertNil(SpeakerRule.speakingDevice(pin: nil, marks: ThreadMarks(heard: 3), devices: devices(online: ["phone"]), now: now))
    }
    func testNobodySpeaksWhenTheSpeakingDeviceIsOffline() {
        // pinned but offline: the follower does not take over
        let pin = Pin(device: "phone", at: now)
        XCTAssertNil(SpeakerRule.speakingDevice(pin: pin, marks: ThreadMarks(from: "mac"), devices: devices(online: ["mac"], offline: ["phone"]), now: now))
        XCTAssertNil(SpeakerRule.speakingDevice(pin: nil, marks: ThreadMarks(from: "mac"), devices: devices(offline: ["mac"]), now: now))
        // a device that never announced itself is offline too
        XCTAssertNil(SpeakerRule.speakingDevice(pin: nil, marks: ThreadMarks(from: "ghost"), devices: [:], now: now))
        XCTAssertTrue(SpeakerRule.shouldSpeak(me: "mac", pin: nil, marks: ThreadMarks(from: "mac"), devices: devices(online: ["mac"]), now: now))
        XCTAssertFalse(SpeakerRule.shouldSpeak(me: "phone", pin: nil, marks: ThreadMarks(from: "mac"), devices: devices(online: ["mac", "phone"]), now: now))
    }

    // MARK: the pin
    func testNewestPinWinsOnReconcile() {
        let old = Pin(device: "mac", at: 100), new = Pin(device: "phone", at: 200)
        let r = PinRule.reconcile(["a": old, "b": new, "c": nil])
        XCTAssertEqual(r.winner, new)
        XCTAssertEqual(r.toUpdate, ["a", "c"])
        XCTAssertEqual(PinRule.reconcile(["a": new, "b": new]).toUpdate, [])
        XCTAssertNil(PinRule.reconcile(["a": nil, "b": nil]).winner)
        // a newer release (device nil) beats an older pin
        let release = Pin(device: nil, at: 300)
        XCTAssertEqual(PinRule.reconcile(["a": new, "b": release]).winner, release)
        // equal times settle the same way on every device
        let x = Pin(device: "a", at: 5), y = Pin(device: "b", at: 5)
        XCTAssertEqual(PinRule.newest([x, y]), PinRule.newest([y, x]))
    }

    // MARK: what the app hands to hear
    func testAMessageCallHasOnlyFixedTokensAsArgumentsAndTheTextsOnStandardInput() {
        let c = HearCall.message(terminal: "t7", device: "phone-1", words: "fix the\ntest", typed: true,
                                 interruption: Interruption(heardTail: "he said \"no\"\nthen", unheardLines: 2), image: "/tmp/x/photo.png")
        XCTAssertEqual(c.arguments, ["--stdin", "--terminal", "t7", "--device", "phone-1", "--typed", "--unheard", "2"])
        XCTAssertEqual(String(decoding: c.input ?? Data(), as: UTF8.self),
                       "words\tfix the test\ninterrupted\the said \"no\" then\nimage\t/tmp/x/photo.png\n")
        // spoken, nothing missed, no picture
        let s = HearCall.message(terminal: "t7", device: "d", words: "go", typed: false, interruption: Interruption())
        XCTAssertEqual(s.arguments, ["--stdin", "--terminal", "t7", "--device", "d"])
        XCTAssertEqual(String(decoding: s.input ?? Data(), as: UTF8.self), "words\tgo\n")
        // a huge count is cut to what hear takes
        XCTAssertEqual(HearCall.message(terminal: "t", device: "d", words: "x", typed: false, interruption: Interruption(unheardLines: 123456)).arguments.last, "9999")
    }
    func testAnswerNowAndStopCalls() {
        let allow = HearCall.answer(terminal: "t7", allow: true, shown: "Bash: ls")
        XCTAssertEqual(allow.arguments, ["--stdin", "--terminal", "t7", "--answer", "allow"])
        XCTAssertEqual(String(decoding: allow.input ?? Data(), as: UTF8.self), "shown\tBash: ls\n")
        let deny = HearCall.answer(terminal: "t7", allow: false, shown: nil)
        XCTAssertEqual(deny.arguments, ["--terminal", "t7", "--answer", "deny"]); XCTAssertNil(deny.input)
        XCTAssertEqual(HearCall.now(terminal: "t7").arguments, ["--terminal", "t7", "--now"])
        XCTAssertEqual(HearCall.stop(terminal: "t7").arguments, ["--terminal", "t7", "--stop"])
    }
    func testHearsReplyIsReadByItsStatusWord() throws {
        let sent = try XCTUnwrap(HearReply(output: "denied-sent instruction\n"))
        XCTAssertEqual(sent, HearReply(status: "denied-sent", detail: "instruction"))
        XCTAssertTrue(sent.sent); XCTAssertTrue(sent.deniedFirst); XCTAssertTrue(sent.carriedInstruction); XCTAssertNil(sent.refusal)
        let changed = try XCTUnwrap(HearReply(output: "changed Bash: rm -rf  /tmp/x\n"))
        XCTAssertEqual(changed.detail, "Bash: rm -rf  /tmp/x"); XCTAssertTrue(changed.changed); XCTAssertNotNil(changed.refusal)
        XCTAssertEqual(HearReply(output: "command"), HearReply(status: "command"))
        XCTAssertTrue(HearReply(status: "command").entered)
        XCTAssertNil(HearReply(output: ""))
        XCTAssertEqual(HearReply(status: "not-sent", detail: "busy").refusal, "The agent is working. A command can only be entered while it is not.")
        XCTAssertEqual(HearReply(status: "denied-not-sent", detail: "blocked-permission").deniedFirst, true)
        for r in ["empty", "bad-command", "busy", "blocked-question", "blocked-auth", "blocked-permission", "blocked", "blocked-other",
                  "no-agent", "no-program", "no-key", "no-slash", "not-blocked", "not-working", "still-working"] {
            let t = HearReply.reason(r)
            XCTAssertFalse(t.contains("(\(r))"), "\(r) has plain words")
            XCTAssertTrue(t.hasSuffix("."), t)
        }
    }
    func testHeardTail() {
        XCTAssertEqual(Interruption.tail(ofHeard: "one two three four five six seven eight nine ten", words: 4), "seven eight nine ten")
        XCTAssertEqual(Interruption.tail(ofHeard: "  short  one "), "short one")
        XCTAssertNil(Interruption.tail(ofHeard: "   "))
    }

    // MARK: program descriptions
    func testTheAppReadsTheShippedDescriptionsForWhatItOffers() {
        XCTAssertTrue(ProgramDescriptions.canAnswer(app: "claude-code"))
        XCTAssertTrue(ProgramDescriptions.canAnswer(app: "codex"))
        XCTAssertTrue(ProgramDescriptions.canAnswer(app: "opencode"))
        XCTAssertFalse(ProgramDescriptions.canAnswer(app: "pi"))
        XCTAssertFalse(ProgramDescriptions.canAnswer(app: nil))
        XCTAssertTrue(ProgramDescriptions.canSendNow(app: "claude-code"))
        XCTAssertFalse(ProgramDescriptions.canSendNow(app: "codex"))
        XCTAssertFalse(ProgramDescriptions.canSendNow(app: "opencode"))
        XCTAssertFalse(ProgramDescriptions.all.keys.contains("README.md"))
    }
    func testPermissionRequestFromTerminal() throws {
        func term(_ s: TerminalStatus?) -> Terminal { Terminal(address: "t7", state: "live", status: s) }
        let r = try XCTUnwrap(PermissionRequest(terminal: term(.init(state: "blocked", app: "claude-code", kind: "permission", msg: "approve  Bash:   ls  -la"))))
        XCTAssertEqual(r.what, "Bash: ls -la")
        XCTAssertEqual(r.request, "approve  Bash:   ls  -la", "exactly as herdr-core gave it")
        XCTAssertTrue(r.canAnswer)
        XCTAssertEqual(r.terminal, "t7")
        let long = String(repeating: "x", count: 600)
        let l = try XCTUnwrap(PermissionRequest(terminal: term(.init(state: "blocked", app: "claude-code", kind: "permission", msg: "approve Bash: " + long))))
        XCTAssertEqual(l.what.count, 400, "cut for showing")
        XCTAssertEqual(l.request, "approve Bash: " + long, "in full for Allow")
        XCTAssertNil(PermissionRequest(terminal: term(.init(state: "blocked", app: "claude-code", kind: "question", msg: "which?"))))
        XCTAssertNil(PermissionRequest(terminal: term(.init(state: "working", app: "claude-code"))))
        XCTAssertNil(PermissionRequest(terminal: term(nil)))
        let unknown = try XCTUnwrap(PermissionRequest(terminal: term(.init(state: "blocked", app: "pi", kind: "permission", msg: "approve Edit"))))
        XCTAssertFalse(unknown.canAnswer)
    }

    // MARK: record lines
    func testParsesARecordLine() throws {
        let l = try XCTUnwrap(RecordLine.parse("41\t1790000000\tagent\t-\t-\thello there"))
        XCTAssertEqual(l, RecordLine(seq: 41, at: 1_790_000_000, who: .agent, device: nil, file: nil, words: "hello there"))
        let m = try XCTUnwrap(RecordLine.parse("42\t1790000001\tme\tphone-1\t/home/u/.local/share/herdr-voice/files/t3/42-pic.png\tlook"))
        XCTAssertEqual(m.who, .me)
        XCTAssertEqual(m.device, "phone-1")
        XCTAssertEqual(m.file, "/home/u/.local/share/herdr-voice/files/t3/42-pic.png")
    }
    func testParsesOddCharacters() throws {
        let odd = "quote ' \" back\\slash $x `y` ü 日本語 🙂 — ‘smart’ <b>&amp;</b> - "
        XCTAssertEqual(RecordLine.parse("1\t5\tagent\t-\t-\t" + odd)?.words, odd)
        XCTAssertEqual(RecordLine.parse("1\t5\tagent\t-\t-\t-")?.words, "-")                // words that are a dash
        XCTAssertEqual(RecordLine.parse("1\t5\tagent\t-\t-\ta\tb\tc")?.words, "a b c")      // stray tabs survive as spaces
        XCTAssertEqual(RecordLine.parse("1\t5\tagent\t-\t-\twin line\r\n")?.words, "win line")
        XCTAssertEqual(RecordLine.parse("1\t5\tagent\t-\t-\t  padded  ")?.words, "  padded  ")
        XCTAssertEqual(RecordLine.parse("1\t5\tme\tdev\t-\t")?.words, "")
    }
    func testRefusesBrokenRecordLines() {
        for bad in ["", "garbage", "x\t5\tagent\t-\t-\tw", "1\tx\tagent\t-\t-\tw", "1\t5\trobot\t-\t-\tw", "1\t5\tagent\t-\tw", "1\t5\tagent"] {
            XCTAssertNil(RecordLine.parse(bad), bad)
        }
        let all = RecordLine.parseAll("1\t5\tagent\t-\t-\ta\nbroken\n2\t6\tme\td\t-\tb\n\n")
        XCTAssertEqual(all.map(\.seq), [1, 2])
    }

    // MARK: the note
    func testNoteKeepsUnknownFieldsAndNeverMovesHeardBack() throws {
        let start: JSONValue = ["v": 1, "extra": ["keep": true],
                                "threads": ["t1": ["heard": 9, "future": "x", "primed": "3"]],
                                "devices": ["d": ["name": "Phone", "seen": 5, "os": "ios"]]]
        var n = VoiceNote(value: start)
        n.markHeard("t1", seq: 4)
        XCTAssertEqual(n.marks("t1")?.heard, 9)
        n.markHeard("t1", seq: 12)
        n.markFrom("t1", device: "d", at: 7)
        n.touchDevice("d", name: "Phone", now: 99)
        XCTAssertEqual(n.marks("t1"), ThreadMarks(heard: 12, from: "d", fromAt: 7))
        XCTAssertEqual(n.raw["threads"]?["t1"]?["primed"], "3", "a field the app no longer uses is left as it is")
        XCTAssertEqual(n.raw["extra"], ["keep": true])
        XCTAssertEqual(n.raw["threads"]?["t1"]?["future"], "x")
        XCTAssertEqual(n.raw["devices"]?["d"]?["os"], "ios")
        XCTAssertEqual(n.devices["d"], DeviceInfo(name: "Phone", seen: 99))
        n.removeThread("t1")
        XCTAssertNil(n.marks("t1"))
        n.pin = Pin(device: "d", at: 3)
        XCTAssertEqual(n.pin, Pin(device: "d", at: 3))
        n.pin = Pin(device: nil, at: 4)
        XCTAssertEqual(n.pin, Pin(device: nil, at: 4))
        XCTAssertEqual(VoiceNote(value: ["v": 2]).raw["v"], 1, "an unknown version starts fresh")
        XCTAssertEqual(VoiceNote(value: nil).pin, nil)
    }

    // MARK: keys and fingerprints
    func testKeyFingerprintMatchesSshKeygen() throws {
        // a throwaway public key and the fingerprint `ssh-keygen -l` printed for it
        let line = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHZUWKJpaRkdauXNLapRdJ+9HXssTMTxqbiR2U/RPsSQ"
        XCTAssertEqual(OpenSSHKeyFormat.fingerprint(ofLine: line), "SHA256:xvi7hCLo39CvbcI53NkoL058pIjdSUrb3GD94yiUAFw")
        XCTAssertEqual(HostKeyInfo(line: line).algorithm, "ssh-ed25519")
        XCTAssertNil(OpenSSHKeyFormat.fingerprint(ofLine: "nonsense"))
    }
    func testRetentionConfigText() {
        XCTAssertEqual(Retention().configText, "KEEP=50\nDAYS=7\n")
        XCTAssertEqual(Retention(keep: 0, days: 0).configText, "KEEP=0\nDAYS=0\n")
        XCTAssertEqual(Retention(keep: -3, days: 2).keep, Retention.none)
    }
    func testTerminalIdsAreSafe() {
        for ok in ["t7", "t1b", "a.b-c_d"] { XCTAssertTrue(isSafeTerminalId(ok)) }
        for bad in ["", ".", "..", "a/b", "../x", "t 7", "t;rm", "t\n7", "日本", String(repeating: "a", count: 65)] { XCTAssertFalse(isSafeTerminalId(bad), bad) }
        XCTAssertEqual(shellQuote("it's"), "'it'\\''s'")
    }
    func testDisplayNameFallbacks() {
        XCTAssertEqual(Terminal(address: "t1", name: "review", state: "live").displayName, "review")
        XCTAssertEqual(Terminal(address: "t1", state: "live", cwd: "/home/u/proj").displayName, "proj")
        XCTAssertEqual(Terminal(address: "t1", state: "live", title: "Fix the build").displayName, "Fix the build")
        XCTAssertEqual(Terminal(address: "t1", state: "live", title: "claude").displayName, "t1")
    }
}
