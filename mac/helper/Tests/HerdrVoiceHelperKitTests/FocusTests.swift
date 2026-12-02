import Foundation
import HerdrVoiceCore
@testable import HerdrVoiceHelperKit
import XCTest

/// How an agent is named (space, then session), and the focus followed while idle. All names here are invented.
final class FocusNameTests: XCTestCase {
    let t7 = TerminalAddress("t7")!

    func json(_ s: String) -> JSONValue { HerdrAppFocus.json(s)! }

    // MARK: the session name: name, else title, else folder

    func testTheSessionNameRule() {
        let named = json(#"{"name":" release prep ","title":"Some title","cwd":"/work/shop"}"#)
        XCTAssertEqual(HerdrAppFocus.sessionName(named, address: t7, app: "claude-code"), "release prep", "a name wins, trimmed")
        let titled = json(#"{"name":null,"title":"  Fix the login redirect  ","cwd":"/work/shop"}"#)
        XCTAssertEqual(HerdrAppFocus.sessionName(titled, address: t7, app: "claude-code"), "Fix the login redirect",
                       "no name: the title, trimmed")
        let blank = json(#"{"name":"  ","title":"   ","cwd":"/work/shop"}"#)
        XCTAssertEqual(HerdrAppFocus.sessionName(blank, address: t7, app: "claude-code"), "shop", "nothing else: the folder")
        let none = json(#"{"id":"t7"}"#)
        XCTAssertNil(HerdrAppFocus.sessionName(none, address: t7, app: "claude-code"))
    }

    func testATitleThatSaysNothingFallsToTheFolder() {
        for title in ["t7", "claude-code", "Claude-Code", "~/work/shop", "/work/shop", "✳ /work/shop", "someone@box: ~"] {
            let t = json(#"{"title":"\#(title)","cwd":"/work/shop"}"#)
            XCTAssertEqual(HerdrAppFocus.sessionName(t, address: t7, app: "claude-code"), "shop", title)
        }
    }

    func testWhatAnAgentPutsBeforeItsTitleIsTakenOff() {
        XCTAssertEqual(HerdrAppFocus.clean("✳ Fix the login redirect"), "Fix the login redirect")
        XCTAssertEqual(HerdrAppFocus.clean("⠋ - Thinking"), "Thinking")
        XCTAssertEqual(HerdrAppFocus.clean("[ ! ] Review the queue"), "Review the queue")
        XCTAssertEqual(HerdrAppFocus.clean("✋ Waiting for you"), "Waiting for you")
        XCTAssertEqual(HerdrAppFocus.clean("[web] login"), "[web] login", "an opening bracket stays")
        XCTAssertEqual(HerdrAppFocus.clean("“quoted” title"), "“quoted” title", "an opening quote stays")
        XCTAssertEqual(HerdrAppFocus.clean("🔴 login"), "🔴 login", "an emoji shown as a picture stays")
        XCTAssertEqual(HerdrAppFocus.clean("2 tests left"), "2 tests left")
    }

    func testAnAgentFromHcGetHasTheSessionName() {
        let t = json(#"{"id":"t7","title":"✳ Tidy the parser","cwd":"/work/shop","status":{"state":"idle","app":"claude-code"}}"#)
        XCTAssertEqual(HerdrAppFocus.agent(t7, from: t)?.name, "Tidy the parser")
    }

    // MARK: the space, and a named tab, from herdr-app ls

    static let layout = #"""
    {"spaces":[
      {"name":"web","tabs":[
        {"name":"1","terminals":[{"pane":"p1","terminal":"t3","app":"claude-code"}]},
        {"name":"release","terminals":[{"pane":"p2","terminal":"t7","app":"claude-code"},{"pane":"p3","terminal":"t8","app":null}]},
        {"name":"pair","terminals":[{"pane":"p4","terminal":"t4","app":"claude-code"},{"pane":"p5","terminal":"t5","app":"codex"}]},
        {"name":"Claude Code","terminals":[{"pane":"p6","terminal":"t6","app":"claude-code"}]}]},
      {"name":"","machine":"box","tabs":[{"name":"2","terminals":[{"pane":"p9","terminal":"t7","app":"codex"}]}]}]}
    """#

    func testTheSpaceAndANamedTab() {
        let l = json(Self.layout)
        XCTAssertEqual(HerdrAppFocus.place(ofPane: "p1", layout: l),
                       .init(address: TerminalAddress("t3")!, space: "web", tab: nil), "a tab called by its number is not named")
        XCTAssertEqual(HerdrAppFocus.place(ofPane: "p2", layout: l)?.tab, "release", "a named tab with one agent (and a shell)")
        XCTAssertNil(HerdrAppFocus.place(ofPane: "p4", layout: l)?.tab, "two agents in the tab: each goes by its own name")
        XCTAssertNil(HerdrAppFocus.place(ofPane: "p6", layout: l)?.tab, "a tab named after the program says nothing")
        let remote = HerdrAppFocus.place(ofPane: "p9", layout: l)
        XCTAssertEqual(remote?.address.description, "box/t7")
        XCTAssertNil(remote?.space, "a space with no name")
        XCTAssertNil(HerdrAppFocus.place(ofPane: "p0", layout: l))
        XCTAssertEqual(HerdrAppFocus.terminal(inPane: "p2", layout: l), t7)
    }
}

/// The focus followed against a stand-in `herdr-app` and the `hc` stub: what is asked, and when.
@MainActor
final class FocusFollowTests: XCTestCase {
    /// A stand-in `herdr-app` that answers `status` and `ls` from files and writes each call down.
    func herdrApp(_ bed: TestBed, pane: String) throws {
        try setPane(bed, pane)
        try bed.stubFile("app-ls.json", FocusNameTests.layout)
        try bed.fakeProgram("herdr-app", #"""
        echo "$1" >> "$HC_STUB_DIR/app-calls"
        case $1 in
          status) cat "$HC_STUB_DIR/app-status.json";;
          ls) cat "$HC_STUB_DIR/app-ls.json";;
          *) exit 2;;
        esac
        """#)
    }

    func setPane(_ bed: TestBed, _ pane: String) throws {
        try bed.stubFile("app-status.json", #"{"focused_pane":"\#(pane)","errors":[]}"#)
    }

    func appCalls(_ bed: TestBed) -> [String] {
        ((try? String(contentsOf: bed.stub.appendingPathComponent("app-calls"), encoding: .utf8)) ?? "")
            .split(separator: "\n").map(String.init)
    }

    func client(_ bed: TestBed) -> (VoiceClient, Locked<[String]>) {
        let c = VoiceClient(deviceId: "mac-test1", hosts: BedHosts(bed), focus: HerdrAppFocus(runner: bed.runner),
                            microphone: FakeMic(), transcriber: FakeTranscriber(), voice: FakeVoice())
        let lines = Locked<[String]>([])
        c.log = { l in lines.with { $0.append(l) } }
        return (c, lines)
    }

    func testOnlyStatusIsAskedUntilTheFocusMoves() async throws {
        let bed = try TestBed()
        try await bed.install()
        try herdrApp(bed, pane: "p2")
        try bed.stubFile("get.json", #"{"id":"t7","title":"Fix the login redirect","cwd":"/work/shop","status":{"state":"idle","app":"claude-code"}}"#)
        let (c, lines) = client(bed)
        await c.followFocus()
        XCTAssertEqual(appCalls(bed), ["status", "ls"])
        XCTAssertEqual(bed.calls().filter { $0.sub == "get" }.map(\.args), [["--json", "t7"]])
        XCTAssertEqual(c.focusedAgent?.label, AgentLabel(space: "web", session: "release"))
        XCTAssertEqual(c.focusedAgent?.name, "Fix the login redirect", "the session name, for announcements")
        await c.followFocus()
        await c.followFocus()
        XCTAssertEqual(appCalls(bed), ["status", "ls", "status", "status"], "the same pane: status only")
        XCTAssertEqual(bed.calls().filter { $0.sub == "get" }.count, 1)
        // the focus moves to a tab called by its number: the session name from hc get
        try setPane(bed, "p1")
        await c.followFocus()
        XCTAssertEqual(appCalls(bed).suffix(2), ["status", "ls"])
        XCTAssertEqual(c.focusedAgent?.label, AgentLabel(space: "web", session: "Fix the login redirect"))
        XCTAssertEqual(lines.get().filter { $0.hasPrefix("focus:") },
                       ["focus: t7 (web · release)", "focus: t3 (web · Fix the login redirect)"], "one line per change, never per look")
    }

    func testTheNameIsLookedAtAgainNowAndThen() async throws {
        let bed = try TestBed()
        try await bed.install()
        try herdrApp(bed, pane: "p1")
        try bed.stubFile("get.json", #"{"id":"t3","title":"First title","cwd":"/work/shop","status":{"state":"idle","app":"claude-code"}}"#)
        let (c, _) = client(bed)
        c.focusRefresh = 0   // every look is due
        await c.followFocus()
        try bed.stubFile("get.json", #"{"id":"t3","title":"Second title","cwd":"/work/shop","status":{"state":"idle","app":"claude-code"}}"#)
        await c.followFocus()
        XCTAssertEqual(c.focusedAgent?.label.session, "Second title")
        XCTAssertEqual(c.threadName("t3"), "Second title", "announcements say the new name")
    }

    func testNoAgentNoPaneAndNoHerdr() async throws {
        let bed = try TestBed()
        try await bed.install()
        let (c, lines) = client(bed)
        await c.followFocus()   // no herdr-app in the bed
        XCTAssertEqual(c.focusNow, .herdrNotRunning)
        XCTAssertNil(c.focusedAgent)
        try herdrApp(bed, pane: "p3")
        try bed.stubFile("get.json", #"{"id":"t8","argv":["zsh"],"state":"live","cwd":"/x"}"#)
        await c.followFocus()
        XCTAssertEqual(c.focusNow, .notAgent(TerminalAddress("t8")!))
        try bed.stubFile("app-status.json", #"{"errors":[]}"#)
        await c.followFocus()
        XCTAssertEqual(c.focusNow, .noFocus)
        XCTAssertEqual(lines.get().filter { $0.hasPrefix("focus:") },
                       ["focus: none (Herdr is not running)", "focus: t8, not an agent", "focus: none (no pane)"])
        let i = IndicatorState.Input(client: c, problems: [], key: "Option+Command")
        XCTAssertNil(i.focus)
        XCTAssertEqual(IndicatorState.make(i, now: Date()).title, "Herdr Voice")
    }
}
