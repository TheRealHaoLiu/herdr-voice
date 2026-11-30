import XCTest
@testable import HerdrVoiceCore

/// the pure rules of sessions. Every screen below is made up, in the shape of the real ones.
final class Phase9Tests: XCTestCase {
    // MARK: reading a question off the screen

    func testTheQuestionWhetherToTrustTheFolder() {
        let screen = """

         Quick safety check: this is a folder you created or one you trust.

         Do you trust the files in this folder?

         ❯ 1. No, exit
           2. Yes, I trust this folder

         Enter to confirm · Esc to cancel
        """
        let q = QuestionReader.read(screen: screen)
        XCTAssertEqual(q?.title, "Do you trust the files in this folder?")
        XCTAssertEqual(q?.choices, ["No, exit", "Yes, I trust this folder"])
        XCTAssertEqual(q?.selected, 0)
        XCTAssertEqual(q?.detail, ["Quick safety check: this is a folder you created or one you trust."])
    }

    func testTheQuestionWhetherToUseTheBrowser() {
        let screen = """
        ╭──────────────────────────────────────────────╮
        │ Do you want to use your browser?             │
        │                                              │
        │ ❯ 1. No, keep browser tools off              │
        │   2. Yes, use my browser                     │
        ╰──────────────────────────────────────────────╯
        """
        let q = QuestionReader.read(screen: screen)
        XCTAssertEqual(q?.title, "Do you want to use your browser?")
        XCTAssertEqual(q?.choices, ["No, keep browser tools off", "Yes, use my browser"])
        XCTAssertEqual(q?.selected, 0)
    }

    func testTheQuestionAboutTheDefaultPermissionModeWithTwoChoices() {
        let screen = """
         Choose the default permission mode
         You can change it later.

         > 1. Ask before each change
           2. Accept edits automatically
        """
        let q = QuestionReader.read(screen: screen)
        XCTAssertEqual(q?.title, "Choose the default permission mode")   // no question mark: the first line of its block
        XCTAssertEqual(q?.detail, ["You can change it later."])
        XCTAssertEqual(q?.choices, ["Ask before each change", "Accept edits automatically"])
        XCTAssertEqual(q?.selected, 0)
    }

    func testAQuestionWithUnnumberedChoicesAndASelectionOnTheSecond() {
        let screen = """
         Allow the agent to read this folder?
         ❯ Yes, continue
           No, quit
        """
        let q = QuestionReader.read(screen: screen)
        XCTAssertEqual(q?.choices, ["Yes, continue", "No, quit"])
        XCTAssertEqual(q?.selected, 0)
        let moved = QuestionReader.read(screen: " Allow the agent to read this folder?\n   Yes, continue\n ❯ No, quit\n")
        XCTAssertNil(moved, "a marker on the second row only is not read as this shape")
        let numbered2 = QuestionReader.read(screen: "Continue?\n  1. Yes\n❯ 2. No\n")
        XCTAssertEqual(numbered2?.selected, 1)
    }

    func testAScreenWithNoQuestionIsNotOne() {
        for screen in ["", "\n  > hello\n\n  Hi there.\n", "  Welcome\n  1. one thing\n  Loading...\n",
                       "Reading files...\n⠋ Starting\n",
                       "Steps:\n1. first\n2. second\n3. third\n",      // a numbered list with no marker is not a choice
                       "Do you want to go?\n❯ 1. Yes\n❯ 2. No\n"] {      // two markers: not a selection
            XCTAssertNil(QuestionReader.read(screen: screen), screen)
        }
    }

    func testAStartScreenIsAQuestionOrTheScreenAsItIs() {
        if case .question(let q)? = StartScreen.read(screen: "Trust this folder?\n❯ 1. Yes\n  2. No\n") { XCTAssertEqual(q.choices, ["Yes", "No"]) }
        else { XCTFail("a question") }
        if case .other(let text)? = StartScreen.read(screen: "\n\n  Loading the model...\n   please wait\n\n") { XCTAssertEqual(text, "  Loading the model...\n   please wait") }
        else { XCTFail("the screen as it is") }
        XCTAssertNil(StartScreen.read(screen: "\n  \n"))
    }

    // MARK: answering it

    private final class Menu: @unchecked Sendable {
        var sel: Int; let choices: [String]; var pressed: [[String]] = []; var stuck = false
        init(_ c: [String], sel: Int = 0) { choices = c; self.sel = sel }
        func screen() -> String {
            "Do you trust this folder?\n" + choices.enumerated().map { ($0.offset == sel ? "❯ " : "  ") + "\($0.offset + 1). \($0.element)" }.joined(separator: "\n") + "\n"
        }
        func keys(_ k: [String]) {
            pressed.append(k)
            for key in k where !stuck { if key == "down" { sel = min(choices.count - 1, sel + 1) } else if key == "up" { sel = max(0, sel - 1) } }
        }
    }

    func testTappingAChoiceMovesTheSelectionChecksAndOnlyThenPressesEnter() async {
        let m = Menu(["No, exit", "Yes, I trust this folder"])
        let shown = QuestionReader.read(screen: m.screen())!
        let out = await QuestionAnswer.run(choose: 1, of: shown, keys: { m.keys($0) }, read: { m.screen() }, settle: {})
        XCTAssertEqual(out, .confirmed)
        XCTAssertEqual(m.pressed, [["down"], ["enter"]])
        // the first choice is already selected: only Enter
        let m2 = Menu(["a", "b"])
        _ = await QuestionAnswer.run(choose: 0, of: QuestionReader.read(screen: m2.screen())!, keys: { m2.keys($0) }, read: { m2.screen() }, settle: {})
        XCTAssertEqual(m2.pressed, [["enter"]])
        // going up
        let m3 = Menu(["a", "b", "c"], sel: 2)
        let out3 = await QuestionAnswer.run(choose: 0, of: QuestionReader.read(screen: m3.screen())!, keys: { m3.keys($0) }, read: { m3.screen() }, settle: {})
        XCTAssertEqual(out3, .confirmed)
        XCTAssertEqual(m3.pressed, [["up", "up"], ["enter"]])
    }

    func testIfTheSelectionDoesNotMoveNothingIsConfirmed() async {
        let m = Menu(["No, exit", "Yes, I trust this folder"]); m.stuck = true
        let shown = QuestionReader.read(screen: m.screen())!
        let out = await QuestionAnswer.run(choose: 1, of: shown, keys: { m.keys($0) }, read: { m.screen() }, settle: {})
        guard case .failed(let why) = out else { return XCTFail("\(out)") }
        XCTAssertTrue(why.contains("Nothing was confirmed"), why)
        XCTAssertFalse(m.pressed.contains(["enter"]), "Enter must not be pressed: \(m.pressed)")
    }

    func testIfTheQuestionChangedNothingIsPressed() async {
        let m = Menu(["No, exit", "Yes, I trust this folder"])
        let shown = QuestionReader.read(screen: m.screen())!
        let out = await QuestionAnswer.run(choose: 1, of: shown, keys: { m.keys($0) }, read: { "Something else\n" }, settle: {})
        guard case .failed(let why) = out else { return XCTFail("\(out)") }
        XCTAssertTrue(why.contains("Nothing was confirmed"), why)
        XCTAssertTrue(m.pressed.isEmpty)
        let gone = await QuestionAnswer.run(choose: 5, of: shown, keys: { m.keys($0) }, read: { m.screen() }, settle: {})
        guard case .failed = gone else { return XCTFail("\(gone)") }
    }

    // MARK: names, folders, placement, programs

    func testASessionNameIsMadeToFitHerdrCoresRule() {
        XCTAssertEqual(SessionName.make("Fix the Login Bug"), "fix-the-login-bug")
        XCTAssertEqual(SessionName.make("  api_v2.docs  "), "api_v2.docs")
        XCTAssertEqual(SessionName.make("héllo wörld!"), "hllo-wrld")
        XCTAssertNil(SessionName.make("   "))
        XCTAssertNil(SessionName.make("!!!"))
        XCTAssertEqual(SessionName.make(String(repeating: "a", count: 50))?.count, 32)
    }

    func testAFolderIsMadeAbsoluteFromTheMachinesHome() {
        XCTAssertEqual(FolderPath.resolve("~", home: "/home/user"), "/home/user")
        XCTAssertEqual(FolderPath.resolve("~/work/app/", home: "/home/user"), "/home/user/work/app")
        XCTAssertEqual(FolderPath.resolve("work", home: "/home/user"), "/home/user/work")
        XCTAssertEqual(FolderPath.resolve("/srv/app", home: "/home/user"), "/srv/app")
        XCTAssertNil(FolderPath.resolve("  ", home: "/home/user"))
    }

    func testAPlacementIsOnlyLabelsOfHerdrsOwnKind() {
        var n = 0
        let fresh = { n += 1; return "new\(n)" }
        XCTAssertEqual(Placement.none.labels(fresh: fresh), [:])
        XCTAssertEqual(Placement.newSpace.labels(fresh: fresh), ["herdr.space": "new1", "herdr.tab": "new2"])
        XCTAssertEqual(Placement.newTab(spaceId: "s7").labels(fresh: fresh), ["herdr.space": "s7", "herdr.tab": "new3"])
        XCTAssertNotEqual(Placement.freshId(), Placement.freshId())
    }

    func testAgentProgramsAreRecognisedByTheirCommand() {
        XCTAssertEqual(AgentProgram.detect(argv: ["/home/user/.local/bin/claude"], foreground: [], name: nil), .claudeCode)
        XCTAssertEqual(AgentProgram.detect(argv: ["/bin/zsh"], foreground: ["codex", "--x"], name: nil), .codex)
        XCTAssertEqual(AgentProgram.detect(argv: ["/bin/zsh"], foreground: ["/bin/zsh"], name: "opencode"), .opencode)
        XCTAssertNil(AgentProgram.detect(argv: ["/bin/zsh"], foreground: ["/bin/zsh"], name: "zsh"))
        XCTAssertEqual(AgentProgram(reported: "claude-code"), .claudeCode)
        XCTAssertNil(AgentProgram(reported: "something"))
    }

    func testAStartingTerminalHasAnAgentProgramAndNoReport() throws {
        func terminal(_ json: String) throws -> Terminal {
            let d = try JSONDecoder().decode(JSONValue.self, from: Data(json.utf8))
            return try d.decode(Terminal.self)
        }
        let starting = try terminal(#"{"address":"t3","state":"live","argv":["/x/claude"],"reported":false,"labels":{}}"#)
        XCTAssertTrue(starting.isStarting)
        let thread = AgentThread(coreId: "c", terminal: starting)
        XCTAssertEqual(thread.state, "starting"); XCTAssertTrue(thread.starting); XCTAssertEqual(thread.app, "claude-code")
        let reported = try terminal(#"{"address":"t3","state":"live","argv":["/x/claude"],"reported":true,"status":{"state":"idle","app":"claude-code"}}"#)
        XCTAssertFalse(reported.isStarting); XCTAssertTrue(reported.isAgent)
        let shell = try terminal(#"{"address":"t4","state":"live","argv":["/bin/zsh"],"reported":false}"#)
        XCTAssertFalse(shell.isStarting)
        let finished = try terminal(#"{"address":"t5","state":"finished","argv":["/x/claude"],"reported":false}"#)
        XCTAssertFalse(finished.isStarting)
    }

    // MARK: no choice starts a program with its permission checks off

    func testNoSourceFileStartsAProgramWithItsPermissionChecksOff() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let forbidden = ["dangerously", "--yolo", "skip-permissions", "full-auto", "bypass-approvals", "bypassPermissions",
                         "permission-mode", "--approval-mode", "--sandbox"]
        var checked = 0
        for dir in ["Core/Sources", "App/HerdrVoice", "App/Shared", "App/HerdrVoiceWidgets", "../host/say"] {
            let base = root.appendingPathComponent(dir)
            let files: [URL]
            if dir == "../host/say" { files = [base.standardized] }
            else { files = (FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil)?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" } }
            for f in files {
                let text = try String(contentsOf: f, encoding: .utf8)
                checked += 1
                for w in forbidden { XCTAssertFalse(text.contains(w), "\(f.lastPathComponent) mentions \(w)") }
            }
        }
        XCTAssertGreaterThan(checked, 20)
        // and the one place that starts a program passes it no arguments but its own path
        let machine = try String(contentsOf: root.appendingPathComponent("Core/Sources/HerdrVoiceCore/VoiceMachine.swift"), encoding: .utf8)
        XCTAssertTrue(machine.contains("api.run(argv: [program.path]"))
    }
}
