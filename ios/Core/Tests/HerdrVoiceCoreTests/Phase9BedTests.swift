import XCTest
@testable import HerdrVoiceCore

/// against the test bed: starting, ending and reading sessions. The program is the fake agent,
/// reached through the `claude` shim in the test bed's home (tools/testbed/start.sh), which takes its behaviour from
/// `$HOME/.fake-agent-mode`.
extension BedTests {
    private var modeFile: URL { bed.home.appendingPathComponent(".fake-agent-mode") }
    private func setMode(_ text: String) { try! text.write(to: modeFile, atomically: true, encoding: .utf8) }
    private func clearMode() { try? FileManager.default.removeItem(at: modeFile) }
    private func agentLog(_ id: String) -> [String] { logLines(bed.home.appendingPathComponent("fake-agent-\(id).log")) }

    /// Starts a session the way the app does and registers its cleanup.
    private func start(_ vm: VoiceMachine, name: String?, placement: Placement = .none, mode: String = "") async throws -> (VoiceMachine.StartedSession, FoundProgram) {
        setMode(mode)
        addTeardownBlock { [self] in clearMode() }
        let found = try await vm.programs()
        let program = try XCTUnwrap(found.first { $0.program == .claudeCode }, "the shim is on the machine")
        let s = try await vm.startSession(program: program, folder: bed.home.path, name: name, placement: placement)
        addTeardownBlock { try? await vm.endSession(s.terminal) }
        return (s, program)
    }

    // MARK: sessions

    func testTheAppFindsTheProgramsOnAMachine() async throws {
        let (_, vm) = try await ready()
        let found = try await vm.programs()
        XCTAssertTrue(found.contains { $0.program == .claudeCode && $0.path.hasSuffix("/.local/bin/claude") }, "\(found)")
    }

    func testAFolderIsCheckedToExist() async throws {
        let (_, vm) = try await ready()
        let home = try await vm.host.home()
        let tilde = try await vm.checkFolder("~")
        let typed = try await vm.checkFolder("~/.local/bin")
        let missing = try await vm.checkFolder("~/no/such/folder")
        let aFile = try await vm.checkFolder("~/.local/bin/claude")
        XCTAssertEqual(tilde.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path }, URL(fileURLWithPath: home).resolvingSymlinksInPath().path)
        XCTAssertTrue(typed?.hasSuffix("/.local/bin") == true)
        XCTAssertNil(missing); XCTAssertNil(aFile, "a file is not a folder")
        do { _ = try await vm.startSession(program: FoundProgram(program: .claudeCode, path: "/bin/sh"), folder: "~/no/such/folder", name: nil); XCTFail("started in a missing folder") }
        catch VoiceMachine.SessionError.noSuchFolder { }
    }

    func testASessionStartsItsFirstMessageCarriesTheInstructionAndItOutlivesTheConnection() async throws {
        let (link, vm) = try await ready()
        let (s, _) = try await start(vm, name: "Phase Nine Session")
        XCTAssertEqual(s.name, "phase-nine-session")
        try await eventually("it reports idle") { try await vm.threads().first { $0.terminal == s.terminal }?.state == "idle" }
        let th = try await vm.threads().first { $0.terminal == s.terminal }
        XCTAssertEqual(th?.name, "phase-nine-session"); XCTAssertEqual(th?.app, "claude-code")
        // the terminal belongs to nobody, so it does not end with a parent
        let t = try await link.api.terminal(s.terminal)
        XCTAssertNil(t.labels?["herdr.space"])
        _ = try await vm.deliver(s.terminal, words: "hello from the new session", typed: true)
        _ = try await vm.deliver(s.terminal, words: "and a second message", typed: true)
        try await eventually("both messages handled") { self.agentLog(s.terminal).filter { $0.hasPrefix("[voice; typed]") }.count == 2 }
        let lines = agentLog(s.terminal).filter { $0.hasPrefix("[voice; typed]") }
        XCTAssertTrue(lines[0].contains("hello from the new session"))
        XCTAssertTrue(lines[0].contains("Standing instruction"), "the first message carries the instruction")
        XCTAssertFalse(lines[1].contains("Standing instruction"), "the second does not")
        // the app disconnects: the terminal is still there, and a new connection finds it working
        await link.close()
        let link2 = try await MachineLink.connect(endpoint: bed.endpoint, identity: try identity(), hostKeys: [bed.hostKeyPub])
        addTeardownBlock { [self] in try? await machine(link2).endSession(s.terminal); await link2.close() }
        try await eventually("still live and idle on the new connection") {
            let again = try await link2.api.terminal(s.terminal)
            return again.state == "live" && again.status?.state == "idle"
        }
        let again = try await link2.api.terminal(s.terminal)
        XCTAssertEqual(again.name, "phase-nine-session")
    }

    func testTheSameNameTwiceGetsASuffixAndAnUnusableNameStartsUnnamed() async throws {
        let (_, vm) = try await ready()
        let (a, program) = try await start(vm, name: "twin-test")
        let b = try await vm.startSession(program: program, folder: bed.home.path, name: "Twin Test")
        addTeardownBlock { try? await vm.endSession(b.terminal) }
        XCTAssertEqual(a.name, "twin-test"); XCTAssertEqual(b.name, "twin-test-2")
        let c = try await vm.startSession(program: program, folder: bed.home.path, name: "!!!")
        addTeardownBlock { try? await vm.endSession(c.terminal) }
        XCTAssertNil(c.name)
    }

    func testAPlacementPutsHerdrsLabelsOnTheTerminalAndNothingElse() async throws {
        let (link, vm) = try await ready()
        let (s, _) = try await start(vm, name: nil, placement: .newTab(spaceId: "s2"))
        let t = try await link.api.terminal(s.terminal)
        XCTAssertEqual(t.labels?["herdr.space"], "s2")
        XCTAssertTrue(t.labels?["herdr.tab"]?.hasPrefix("hv") == true, "\(String(describing: t.labels))")
        XCTAssertEqual(t.keep, true)
        let (n, _) = try await start(vm, name: nil, placement: .newSpace)
        let u = try await link.api.terminal(n.terminal)
        XCTAssertNotNil(u.labels?["herdr.space"]); XCTAssertNotEqual(u.labels?["herdr.space"], u.labels?["herdr.tab"])
        // the app wrote no note of Herdr's
        let note = try await link.api.docGet("herdr-app")
        XCTAssertFalse("\(note.value)".contains(t.labels?["herdr.tab"] ?? "never"), "Herdr's own note is not written by the app")
    }

    func testTheTourScriptIsInstalledBesideSay() async throws {
        let (link, vm) = try await ready()
        let path = try await vm.host.tourPath()
        let text = try await link.api.fileRead(path: path)
        XCTAssertEqual(text, String(decoding: try VoiceHost.tourScript(), as: UTF8.self))
        XCTAssertTrue(path.hasSuffix("/.local/share/herdr-voice/tour.md"))
    }

    // MARK: sessions

    func testEndingASessionRemovesTheTerminalItsRecordFilesAndMarks() async throws {
        let (link, vm) = try await ready()
        let (s, _) = try await start(vm, name: "to-be-ended")
        try await eventually("idle") { try await vm.threads().first { $0.terminal == s.terminal }?.state == "idle" }
        _ = try await vm.deliver(s.terminal, words: "say something", typed: true)
        try await eventually("a record") { try await vm.readRecord(s.terminal).contains { $0.words.hasPrefix("heard:") } }
        // an attached file, as `say --show` leaves one
        let say = try await vm.host.sayPath()
        let pic = bed.home.appendingPathComponent("ending-pic.png"); try Data([1, 2, 3]).write(to: pic)
        _ = try await link.api.exec(argv: ["env", "HC_TERMINAL_ID=\(s.terminal)", say, "--show", pic.path, "a picture"])
        try await vm.markHeard(s.terminal, seq: 1)
        let dir = try await vm.host.dataDir()
        let before = try await link.api.exec(argv: ["sh", "-c", #"ls "$1/files/$2" 2>/dev/null | wc -l"#, "sh", dir, s.terminal])
        XCTAssertGreaterThan(Int(before.text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0, 0)
        let noteBefore = try await vm.notes.read().note
        XCTAssertNotNil(noteBefore.marks(s.terminal))

        try await vm.endSession(s.terminal)

        let all = try await link.api.terminals(all: true)
        XCTAssertFalse(all.contains { $0.address == s.terminal }, "gone from terminal.list with all")
        let rec = try await vm.readRecord(s.terminal)
        XCTAssertTrue(rec.isEmpty)
        let after = try await link.api.exec(argv: ["sh", "-c", #"ls "$1/threads/$2".* "$1/files/$2" 2>&1 | grep -c -v 'No such file'"#, "sh", dir, s.terminal])
        XCTAssertEqual(after.text.trimmingCharacters(in: .whitespacesAndNewlines), "0", "record, counter and files are gone")
        let noteAfter = try await vm.notes.read().note
        XCTAssertNil(noteAfter.marks(s.terminal), "its marks are gone")
    }

    // MARK: sessions

    func testASessionThatAsksAQuestionIsStartingUntilItIsAnswered() async throws {
        let (link, vm) = try await ready()
        let (s, _) = try await start(vm, name: "asks-first", mode: "ask=trust\n")
        try await eventually("it is listed as starting") { try await vm.threads().first { $0.terminal == s.terminal }?.state == "starting" }
        let th = try await vm.threads().first { $0.terminal == s.terminal }
        XCTAssertEqual(th?.starting, true); XCTAssertEqual(th?.app, "claude-code")
        // the terminal's own list says it has reported nothing
        let t = try await link.api.terminal(s.terminal)
        XCTAssertNil(t.status); XCTAssertEqual(t.reported, false)
        try await eventually("the question is drawn") { try await vm.startScreen(s.terminal) != nil }
        guard case .question(let q)? = try await vm.startScreen(s.terminal) else { return XCTFail("a question on the screen") }
        XCTAssertEqual(q.title, "Do you trust the files in this folder?")
        XCTAssertEqual(q.choices, ["No, exit", "Yes, I trust this folder"])
        XCTAssertEqual(q.selected, 0)
        // the second choice: arrow keys, a check, then Enter
        let out = await vm.answerQuestion(s.terminal, choose: 1, of: q)
        XCTAssertEqual(out, .confirmed)
        try await eventually("the agent reports and the thread is an ordinary one") { try await vm.threads().first { $0.terminal == s.terminal }?.state == "idle" }
        XCTAssertEqual(agentLog(s.terminal).filter { $0.hasPrefix("ASK:") }, ["ASK:trust:2"])
    }

    func testAScreenThatIsNotAQuestionIsShownAsItIs() async throws {
        let (_, vm) = try await ready()
        let (s, _) = try await start(vm, name: nil, mode: "ask=splash\n")
        try await eventually("starting") { try await vm.threads().first { $0.terminal == s.terminal }?.state == "starting" }
        try await eventually("the text is drawn") { try await vm.startScreen(s.terminal) != nil }
        guard case .other(let text)? = try await vm.startScreen(s.terminal) else { return XCTFail("the screen as it is") }
        XCTAssertTrue(text.contains("press Enter there when it has been read"), text)
    }
}
