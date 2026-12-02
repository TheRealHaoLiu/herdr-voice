import Foundation
import HerdrVoiceCore
@testable import HerdrVoiceHelperKit
import XCTest

/// The parts under the client: the focus lookup, the herdr-core runner, the note over `hc connect`, addresses, the device id.
final class PartsTests: XCTestCase {
    // MARK: which agent hears the person

    static let status = #"{"focused_pane":"p2","agent":"t9","errors":[]}"#
    static let layout = #"""
    {"spaces":[{"name":"here","tabs":[{"terminals":[{"pane":"p1","terminal":"t3"},{"pane":"p2","terminal":"t7"}]}]},
               {"name":"there","machine":"box","tabs":[{"terminals":[{"pane":"p5","terminal":"t7"}]}]}]}
    """#

    func herdrApp(_ bed: TestBed, status: String, layout: String) throws {
        try bed.stubFile("app-status.json", status)
        try bed.stubFile("app-ls.json", layout)
        try bed.fakeProgram("herdr-app", #"""
        case $1 in
          status) cat "$HC_STUB_DIR/app-status.json";;
          ls) cat "$HC_STUB_DIR/app-ls.json";;
          *) exit 2;;
        esac
        """#)
    }

    func testFocusFindsTheAgentInTheFocusedPane() async throws {
        let bed = try TestBed()
        try herdrApp(bed, status: Self.status, layout: Self.layout)
        try bed.status("idle")
        let r = await HerdrAppFocus(runner: bed.runner).focusedAgent()
        XCTAssertEqual(r, .agent(FocusedAgent(address: TerminalAddress("t7")!, name: "demo", space: "here")))
        XCTAssertEqual(bed.calls().map(\.args), [["--json", "t7"]])
    }

    func testFocusOnAnotherMachineUsesItsAddress() async throws {
        let bed = try TestBed()
        try herdrApp(bed, status: #"{"focused_pane":"p5"}"#, layout: Self.layout)
        try bed.status("blocked", kind: "permission", msg: "approve Bash: ls")
        let r = await HerdrAppFocus(runner: bed.runner).focusedAgent()
        XCTAssertEqual(r.agent?.address.description, "box/t7")
        XCTAssertEqual(r.agent?.blockedOnPermission, true)
        XCTAssertEqual(bed.calls().first?.args, ["--json", "box/t7"])
    }

    func testFocusFallsBackToTheAgentFieldOfStatus() async throws {
        let bed = try TestBed()
        try herdrApp(bed, status: Self.status, layout: #"{"spaces":[]}"#)
        try bed.status("working")
        let r = await HerdrAppFocus(runner: bed.runner).focusedAgent()
        XCTAssertEqual(r.agent?.address.description, "t9")
    }

    func testFocusThatIsNotAnAgent() async throws {
        let bed = try TestBed()
        try herdrApp(bed, status: Self.status, layout: Self.layout)
        try bed.stubFile("get.json", #"{"id":"t7","argv":["zsh"],"state":"live","cwd":"/x"}"#)
        let r = await HerdrAppFocus(runner: bed.runner).focusedAgent()
        XCTAssertEqual(r, .notAgent(TerminalAddress("t7")!))
        XCTAssertNotNil(r.problem)
    }

    func testFocusWithoutHerdr() async throws {
        let bed = try TestBed()   // no herdr-app in the bed's PATH
        let r = await HerdrAppFocus(runner: bed.runner).focusedAgent()
        XCTAssertEqual(r, .herdrNotRunning)
        XCTAssertEqual(bed.callSeq(), "", "hc is not asked")
    }

    func testFocusWithNoPaneFocused() async throws {
        let bed = try TestBed()
        try herdrApp(bed, status: #"{"errors":[]}"#, layout: Self.layout)
        let r = await HerdrAppFocus(runner: bed.runner).focusedAgent()
        XCTAssertEqual(r, .noFocus)
    }

    // MARK: other machines through herdr-core

    func testAnotherMachineIsReachedThroughHcExec() async throws {
        let bed = try TestBed()
        try bed.stubFile("exec.json", "/home/someone/.local/share/herdr-voice")
        let host = CommandVoiceHost(runner: HerdrCoreRunner(machine: "box", local: bed.runner))
        let dir = try await host.dataDir()
        XCTAssertEqual(dir, "/home/someone/.local/share/herdr-voice")
        try bed.stubFile("exec.json", "sent")
        let reply = try await host.hear(.message(terminal: "t7", device: "mac-test1", words: "hello", typed: false))
        XCTAssertEqual(reply, HearReply(status: "sent"))
        let calls = bed.calls()
        XCTAssertEqual(calls.map(\.sub), ["exec", "exec"])
        XCTAssertEqual(Array(calls[0].args.prefix(3)), ["--on", "box", "--"])
        XCTAssertEqual(calls[1].args, ["--on", "box", "--", dir + "/hear", "--stdin", "--terminal", "t7", "--device", "mac-test1"])
    }

    func testABadMachineNameIsRefused() async throws {
        let bed = try TestBed()
        do {
            _ = try await HerdrCoreRunner(machine: "--evil", local: bed.runner).run(["true"])
            XCTFail("a machine name that looks like an option must not reach hc")
        } catch {}
        XCTAssertEqual(bed.callSeq(), "")
    }

    // MARK: the note through hc connect

    /// A stand-in for `hc connect`: answers each JSON-RPC line from `<method>.<n>.json` or `<method>.json` in its folder
    /// (the inner part of the reply: `"result":…` or `"error":…`) and logs the requests.
    func fakeConnect(_ bed: TestBed) throws -> HCConnect {
        try bed.fakeProgram("fake-hc", #"""
        [ "$1" = connect ] || exit 2
        D=$HC_STUB_DIR
        while IFS= read -r line; do
          printf '%s\n' "$line" >> "$D/requests"
          id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
          m=$(printf '%s' "$line" | sed -n 's/.*"method":"\([a-z.]*\)".*/\1/p')
          n=$(cat "$D/$m.count" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$D/$m.count"
          if [ -f "$D/$m.$n.json" ]; then body=$(cat "$D/$m.$n.json")
          elif [ -f "$D/$m.json" ]; then body=$(cat "$D/$m.json")
          else body='"result":{}'; fi
          printf '{"jsonrpc":"2.0","method":"event","params":{"type":"heartbeat"}}\n'
          printf '{"jsonrpc":"2.0","id":%s,%s}\n' "$id" "$body"
        done
        """#)
        return HCConnect(argv: [bed.bin.appendingPathComponent("fake-hc").path, "connect"], searchPath: bed.runner.searchPath,
                         overrides: bed.runner.overrides, timeout: 10)
    }

    func testNoteIsReadAndWrittenWithItsVersion() async throws {
        let bed = try TestBed()
        let c = try fakeConnect(bed)
        try bed.stubFile("doc.get.json", #""result":{"value":{"v":1,"pin":{"device":"phone-1","at":5}},"version":7}"#)
        try bed.stubFile("doc.set.json", #""result":{"version":8}"#)
        let notes = HerdrCoreNotes(machine: "box", connect: c)
        let n = try await notes.read()
        XCTAssertEqual(n.pin, Pin(device: "phone-1", at: 5))
        let written = try await notes.update { $0.markHeard("t7", seq: 4) }
        XCTAssertEqual(written.marks("t7")?.heard, 4)
        XCTAssertEqual(written.pin, Pin(device: "phone-1", at: 5), "what was there is kept")
        let req = try String(contentsOf: bed.stub.appendingPathComponent("requests"), encoding: .utf8)
        let lines = req.split(separator: "\n").compactMap { try? JSONDecoder().decode(JSONValue.self, from: Data($0.utf8)) }
        XCTAssertEqual(lines.map { $0["method"]?.string ?? "" }, ["hello", "doc.get", "hello", "doc.get", "hello", "doc.set"])
        let set = lines[5]["params"]
        XCTAssertEqual(set?["version"]?.int, 7)
        XCTAssertEqual(set?["on"]?.string, "box")
        XCTAssertEqual(set?["name"]?.string, "herdr-voice")
        XCTAssertEqual(set?["value"]?["threads"]?["t7"]?["heard"]?.int, 4)
    }

    func testNoteWriteTriesAgainAfterAConflict() async throws {
        let bed = try TestBed()
        let c = try fakeConnect(bed)
        try bed.stubFile("doc.get.json", #""result":{"value":null,"version":3}"#)
        try bed.stubFile("doc.set.1.json", #""error":{"code":1,"message":"version moved","data":{"kind":"conflict"}}"#)
        try bed.stubFile("doc.set.json", #""result":{"version":5}"#)
        let n = try await HerdrCoreNotes(machine: nil, connect: c).update { $0.markFrom("t7", device: "mac-test1", at: 1) }
        XCTAssertEqual(n.marks("t7")?.from, "mac-test1")
        XCTAssertEqual(try String(contentsOf: bed.stub.appendingPathComponent("doc.set.count"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), "2")
    }

    func testOtherErrorsOfTheNoteAreThrown() async throws {
        let bed = try TestBed()
        let c = try fakeConnect(bed)
        try bed.stubFile("doc.get.json", #""error":{"code":1,"message":"no such machine","data":{"kind":"machine_unknown"}}"#)
        do { _ = try await HerdrCoreNotes(machine: "gone", connect: c).read(); XCTFail("should throw") }
        catch let e as HCConnect.RPCFailure { XCTAssertEqual(e.kind, "machine_unknown") }
    }

    // MARK: small parts

    func testAddresses() {
        XCTAssertEqual(TerminalAddress("t7")?.machine, nil)
        XCTAssertEqual(TerminalAddress("box/t7")?.machine, "box")
        XCTAssertEqual(TerminalAddress("box/t7")?.terminal, "t7")
        for bad in ["", "-t7", "box/", "/t7", "a/b/c", "t 7", "..", "box/-x", "tä"] { XCTAssertNil(TerminalAddress(bad), bad) }
    }

    func testDeviceIdIsMadeOnceAndKept() throws {
        let bed = try TestBed()
        let id = try DeviceIdentity.load(folder: bed.state)
        XCTAssertTrue(id.hasPrefix("mac-")); XCTAssertEqual(id.count, 14)
        XCTAssertEqual(try DeviceIdentity.load(folder: bed.state), id)
        try Data("not an id\n".utf8).write(to: bed.state.appendingPathComponent(DeviceIdentity.fileName))
        XCTAssertNotEqual(try DeviceIdentity.load(folder: bed.state), "not an id")
        XCTAssertEqual(DeviceIdentity.stateFolder(environment: ["HERDR_VOICE_STATE": bed.state.path]).path, bed.state.path)
    }

    func testLocalRunnerPassesInputAndDropsTheTerminalId() async throws {
        let bed = try TestBed()
        var withId = bed.runner
        withId.overrides["HC_TERMINAL_ID"] = "t1"
        let r = try await withId.run(["/bin/sh", "-c", #"cat; printf '[%s]' "${HC_TERMINAL_ID:-none}""#], input: Data("in\n".utf8))
        XCTAssertEqual(r.text, "in\n[none]")
        let slow = try await bed.runner.run(["/bin/sleep", "5"], input: nil, timeout: 0.3)
        XCTAssertTrue(slow.timedOut)
    }
}
