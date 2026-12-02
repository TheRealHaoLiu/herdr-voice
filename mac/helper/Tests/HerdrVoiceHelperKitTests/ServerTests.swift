import Darwin
import Foundation
import HerdrVoiceCore
@testable import HerdrVoiceHelperKit
import XCTest

/// The server the helper runs: its settings, the kit, the runtime, the launch, the words, the retry rule, the pairing link,
/// the menu, "Herdr is not running"; and the process handling against a stand-in for `bin/herdr-voice-server run`. Every
/// folder is under the test cache; every port is a free loopback port; the real server, `hc` and state folder are never used.
final class ServerTests: XCTestCase {

    // MARK: settings

    func testSettingsAreReadByTheServersOwnRules() throws {
        let state = ServerStateFolder(folder: try scratch().appendingPathComponent("state"))
        XCTAssertEqual(ServerSettings.read(state: state, environment: [:]), ServerSettings(port: 8443, mode: .local, address: nil))
        try ServerSettings.save(port: 18500, in: state)
        try ServerSettings.save(mode: .network, in: state)
        XCTAssertEqual(try String(contentsOf: state.folder.appendingPathComponent("port"), encoding: .utf8), "18500\n",
                       "saved the way `herdr-voice-server port` saves it")
        XCTAssertEqual(try String(contentsOf: state.folder.appendingPathComponent("mode"), encoding: .utf8), "network\n")
        XCTAssertEqual(state.port, 18500, "the speech link reads the same file")
        try Data("192.0.2.10\n".utf8).write(to: state.folder.appendingPathComponent("address"))
        XCTAssertEqual(ServerSettings.read(state: state, environment: [:]), ServerSettings(port: 18500, mode: .network, address: "192.0.2.10"))
        // the environment goes first, as in server.ts
        let env = ["HERDR_VOICE_PORT": "18600", "HERDR_VOICE_MODE": "local", "HERDR_VOICE_BIND": "127.0.0.1"]
        XCTAssertEqual(ServerSettings.read(state: state, environment: env), ServerSettings(port: 18600, mode: .local, address: nil))
        XCTAssertEqual(ServerSettings.read(state: state, environment: ["HERDR_VOICE_BIND": "127.0.0.1"]).address, "127.0.0.1")
        XCTAssertEqual(ServerSettings.read(state: state, environment: ["HERDR_VOICE_MODE": ""]).mode, .network, "empty is unset")
        // a port out of range in the file is the default, as the server reads it
        try Data("80\n".utf8).write(to: state.folder.appendingPathComponent("port"))
        XCTAssertEqual(ServerSettings.read(state: state, environment: [:]).port, 8443)
        XCTAssertThrowsError(try ServerSettings.save(port: 80, in: state))
    }

    func testTypedPortsFollowTheServerCommandsRule() {
        XCTAssertEqual(ServerSettings.port(from: "8443"), 8443)
        XCTAssertEqual(ServerSettings.port(from: " 18443 "), 18443)
        XCTAssertEqual(ServerSettings.port(from: "1024"), 1024)
        XCTAssertEqual(ServerSettings.port(from: "65534"), 65534)
        for bad in ["", "1023", "65535", "99999", "123", "844a", "8443.0", "-8443", "１２３４", "100000"] {
            XCTAssertNil(ServerSettings.port(from: bad), bad)
        }
    }

    func testWhereItListensInTheServersWords() {
        XCTAssertEqual(ServerSettings(port: 8443).whereWords, "https://127.0.0.1:8443/ (this Mac only)")
        XCTAssertEqual(ServerSettings(port: 9000, mode: .network, address: "192.0.2.10").whereWords,
                       "https://127.0.0.1:9000/ and https://192.0.2.10:9000/")
        XCTAssertEqual(ServerSettings(port: 9000, mode: .network).whereWords, "https://127.0.0.1:9000/ and on the local network")
        XCTAssertEqual(ServerSettings(port: 9000, mode: .network, address: "127.0.0.1").whereWords, "https://127.0.0.1:9000/ (this Mac only)")
        XCTAssertEqual(ServerSettings(port: 9000).pageAddress, "https://127.0.0.1:9000/")
    }

    func testTheSwitchIsRememberedAndOffOnAFreshInstall() {
        let s = SettingsModelTests.Store()
        XCTAssertFalse(ServerSwitchSetting.isOn(s))
        ServerSwitchSetting.set(true, s)
        XCTAssertTrue(ServerSwitchSetting.isOn(s))
        XCTAssertEqual(s.values["serverOn"] as? Bool, true)
    }

    // MARK: kit, runtime, launch

    func testTheKitAndTheRuntime() throws {
        let root = try scratch()
        XCTAssertNil(ServerKit.inBundle(resources: root), "no kit in this bundle")
        XCTAssertNil(ServerKit.inBundle(resources: nil))
        let kit = try makeKit(root, runScript: "#!/bin/bash\nexit 0\n")
        XCTAssertEqual(ServerKit.inBundle(resources: root), kit)
        XCTAssertEqual(kit.runScript.path, root.path + "/server-kit/server/bin/herdr-voice-server")

        var exe: Set<String> = []
        let find = { ServerRuntime.find(kit: kit, home: "/home/x", isExecutable: { exe.contains($0) }) }
        XCTAssertNil(find())
        exe = ["/home/x/.bun/bin/bun"]
        XCTAssertEqual(find(), .machine("/home/x/.bun/bin/bun"))
        exe.insert("/opt/homebrew/bin/bun")
        XCTAssertEqual(find(), .machine("/opt/homebrew/bin/bun"), "the places the helper looks for hc come first")
        exe.insert(kit.bundledBun.path)
        XCTAssertEqual(find(), .bundled(kit.bundledBun.path), "the bundled one first")
        XCTAssertEqual(find()?.path, kit.bundledBun.path)
    }

    func testTheLaunchArgumentsAndEnvironment() {
        let kit = ServerKit(root: URL(fileURLWithPath: "/App/Contents/Resources/server-kit"))
        let state = ServerStateFolder(folder: URL(fileURLWithPath: "/tmp-test/server-state"))
        let helperEnv = ["HOME": "/home/x", "PATH": "/usr/bin", "HC_TERMINAL_ID": "t9", "LANG": "en_US.UTF-8",
                         "HERDR_VOICE_STATE": "/home/x/helper-state", "HERDR_VOICE_DIR": "/data", "HERDR_VOICE_HC": "/stub/bin/hc",
                         "HERDR_VOICE_PORT": "18501"]
        let l = ServerLaunch.make(kit: kit, bun: kit.bundledBun.path, state: state, helperEnvironment: helperEnv, home: "/home/x", port: 18501)
        XCTAssertEqual(l.executable, "/bin/bash")
        XCTAssertEqual(l.arguments, ["-c", ServerLaunch.guardScript, "herdr-voice-guard", "/bin/bash",
                                     "/App/Contents/Resources/server-kit/server/bin/herdr-voice-server", "run"])
        XCTAssertEqual(l.directory, "/App/Contents/Resources/server-kit/server")
        XCTAssertEqual(l.port, 18501)
        XCTAssertEqual(l.environment["HERDR_VOICE_STATE"], "/tmp-test/server-state", "the speech worker's state folder, not the helper's own")
        XCTAssertEqual(l.environment["HERDR_VOICE_DIR"], "/data", "other HERDR_VOICE_* pass through")
        XCTAssertEqual(l.environment["HERDR_VOICE_HC"], "/stub/bin/hc")
        XCTAssertEqual(l.environment["HERDR_VOICE_PORT"], "18501")
        XCTAssertNil(l.environment["HC_TERMINAL_ID"])
        XCTAssertEqual(l.environment["LANG"], "en_US.UTF-8")
        XCTAssertEqual(l.environment["PATH"], "/App/Contents/Resources/server-kit/bin:/stub/bin:/home/x/.local/bin:/opt/homebrew/bin:"
                       + "/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin:/home/x/.bun/bin")
        XCTAssertEqual(Set(l.environment.keys.filter { $0.hasPrefix("HERDR_VOICE_") }),
                       ["HERDR_VOICE_STATE", "HERDR_VOICE_DIR", "HERDR_VOICE_HC", "HERDR_VOICE_PORT"], "no other is set")
        // nothing passed: none set but the state folder; a machine bun's folder first
        let bare = ServerLaunch.make(kit: kit, bun: "/opt/homebrew/bin/bun", state: state, helperEnvironment: [:], home: "/home/x", port: 8443)
        XCTAssertEqual(bare.environment.keys.filter { $0.hasPrefix("HERDR_VOICE_") }, ["HERDR_VOICE_STATE"])
        XCTAssertEqual(bare.environment["HOME"], "/home/x")
        XCTAssertTrue(bare.environment["PATH"]!.hasPrefix("/opt/homebrew/bin:/home/x/.local/bin:/usr/local/bin:"), "no folder twice")
    }

    // MARK: words

    func testStatusWords() {
        let local = ServerSettings(port: 8443), net = ServerSettings(port: 8443, mode: .network, address: "192.0.2.10")
        XCTAssertEqual(ServerWords.line(.off, local), "Stopped")
        XCTAssertEqual(ServerWords.line(.starting, local), "Starting…")
        XCTAssertEqual(ServerWords.line(.running, local), "Running at https://127.0.0.1:8443/ (this Mac only)")
        XCTAssertEqual(ServerWords.line(.running, net), "Running at https://127.0.0.1:8443/ and https://192.0.2.10:8443/")
        XCTAssertEqual(ServerWords.line(.portInUse(8443), local),
                       "Port 8443 is in use by another server, so this one was not started. Speech for the server works with that one.")
        XCTAssertEqual(ServerWords.line(.needsHerdr, local), ServerWords.needsHerdr)
        XCTAssertEqual(ServerWords.line(.retrying(attempt: 2, of: 3, code: 1, lines: ["a", "b", "c", "d"]), local),
                       "The server stopped by itself (exit 1). Trying again (2 of 3)…\nb\nc\nd", "the last three lines")
        let long = String(repeating: "x", count: 400)
        let shown = ServerWords.line(.gaveUp(code: 7, lines: [long]), local)
        XCTAssertTrue(shown.hasPrefix("The server stopped by itself (exit 7), also after three more tries, and stays off."))
        XCTAssertTrue(shown.hasSuffix("…"))
        XCTAssertLessThan(shown.count, 400)
        XCTAssertEqual(ServerWords.line(.gaveUp(code: 7, lines: []), local).contains("\n"), false)

        XCTAssertEqual(ServerWords.short(.off, local), "Server: stopped")
        XCTAssertEqual(ServerWords.short(.running, local), "Server: running on port 8443 (this Mac only)")
        XCTAssertEqual(ServerWords.short(.running, net), "Server: running on port 8443 (also the local network)")
        XCTAssertEqual(ServerWords.short(.portInUse(9000), local), "Server: port 9000 in use by another server")
        XCTAssertEqual(ServerWords.short(.retrying(attempt: 1, of: 3, code: 1, lines: []), local), "Server: stopped by itself, trying again (1 of 3)")
        XCTAssertEqual(ServerWords.short(.needsHerdr, local), "Server: needs Herdr, which is not running")
        XCTAssertEqual(ServerWords.short(.noRuntime, local), "Server: no bun found")
        for p: ServerPhase in [.off, .starting, .stopping, .running] { XCTAssertFalse(ServerWords.isProblem(p)) }
        for p: ServerPhase in [.portInUse(1), .needsHerdr, .noRuntime, .noKit, .cannotStart("x"), .gaveUp(code: 1, lines: [])] {
            XCTAssertTrue(ServerWords.isProblem(p))
        }
    }

    func testTheSettingsSection() {
        let s = ServerSection.make(on: true, phase: .running, settings: ServerSettings(port: 9000, mode: .network), hasKey: true)
        XCTAssertEqual(s, ServerSection(on: true, status: "Running at https://127.0.0.1:9000/ and on the local network", problem: false,
                                        port: 9000, mode: .network, running: true, hasKey: true))
        let p = ServerSection.make(on: true, phase: .needsHerdr, settings: ServerSettings(), hasKey: false)
        XCTAssertTrue(p.problem); XCTAssertFalse(p.running); XCTAssertFalse(p.hasKey)
        XCTAssertEqual(SettingsSnapshot.make(store: SettingsModelTests.Store(), muted: false, pinned: false, speechModel: "", serverSpeech: "",
                                             deviceId: "", logPath: "").server, .off)
    }

    func testOutputTailKeepsTheLastLinesAndHidesTheKey() {
        let t = OutputTail(keep: 3)
        t.append(Data("one\ntwo\n".utf8))
        t.append(Data("key: Abcdefgh12345678xyz\nfour\n\n  \nfi".utf8))
        XCTAssertEqual(t.last(10, hiding: "Abcdefgh12345678xyz"), ["two", "key: [access key]", "four", "fi"],
                       "blank lines push nothing out; the unfinished line is shown too")
        XCTAssertEqual(t.last(1, hiding: nil), ["fi"])
        XCTAssertTrue(t.contains("four"))
        XCTAssertFalse(t.contains("one"), "only the last lines are kept")
        XCTAssertEqual(OutputTail.hide("short", in: "a short line"), "a short line", "too short to be the key: left alone")
    }

    func testRetryRule() {
        let r = ServerRetryRule()
        XCTAssertEqual(r.maxRetries, 3)
        XCTAssertEqual(r.afterExit(triesSoFar: 0, ranFor: 1).decision, .retry(attempt: 1, after: 3))
        XCTAssertEqual(r.afterExit(triesSoFar: 1, ranFor: 1).decision, .retry(attempt: 2, after: 3))
        XCTAssertEqual(r.afterExit(triesSoFar: 2, ranFor: 1).decision, .retry(attempt: 3, after: 3))
        XCTAssertEqual(r.afterExit(triesSoFar: 3, ranFor: 1).decision, .giveUp)
        XCTAssertEqual(r.afterExit(triesSoFar: 3, ranFor: 60).decision, .retry(attempt: 1, after: 3), "a run of a minute was a good one")
        XCTAssertEqual(r.afterExit(triesSoFar: 1, ranFor: 1).tries, 2)
    }

    // MARK: pairing and the connect window

    func testThePairingLinkAsTheServerGivesIt() throws {
        let answer = #"{"code":"c0de","expires_in":120,"url":"https://192.0.2.10:8443/#pair=c0de","cert_url":"http://192.0.2.10:8444/ca.crt"}"#
        let l = try XCTUnwrap(PairingLink.parse(Data(answer.utf8)))
        XCTAssertEqual(l.url, "https://192.0.2.10:8443/#pair=c0de", "the link is used as the server gives it")
        XCTAssertEqual(l.address, "https://192.0.2.10:8443/")
        XCTAssertEqual(l.certURL, "http://192.0.2.10:8444/ca.crt")
        XCTAssertEqual(l.lasts, "two minutes")
        XCTAssertEqual(l.words, ["https://192.0.2.10:8443/", "Scan it with the phone or handheld. The code works once, within two minutes.",
                                 "First time on that device? Install the certificate from http://192.0.2.10:8444/ca.crt first."])
        XCTAssertFalse(l.words.joined().contains("c0de"), "the words never show the code")
        XCTAssertEqual(PairingLink(url: "https://a/#pair=x", expiresIn: 90).lasts, "90 seconds")
        for bad in [#"{"url":"http://192.0.2.10:8443/#pair=c"}"#, #"{"url":"https://192.0.2.10:8443/"}"#, #"{"url":"https://a/#pair="}"#,
                    #"{"error":"The network mode is off"}"#, "not json"] {
            XCTAssertNil(PairingLink.parse(Data(bad.utf8)), bad)
        }
    }

    func testWhatTheConnectWindowShows() {
        let l = PairingLink(url: "https://192.0.2.10:8443/#pair=c")
        XCTAssertEqual(ConnectDeviceContent.make(mode: .local, running: true, link: l, failure: nil), .localMode)
        XCTAssertEqual(ConnectDeviceContent.make(mode: .network, running: false, link: nil, failure: nil), .serverOff)
        XCTAssertEqual(ConnectDeviceContent.make(mode: .network, running: true, link: nil, failure: nil), .asking)
        XCTAssertEqual(ConnectDeviceContent.make(mode: .network, running: true, link: l, failure: nil), .link(l))
        XCTAssertEqual(ConnectDeviceContent.make(mode: .network, running: true, link: nil, failure: "no"), .failed("no"))
        XCTAssertTrue(ConnectDeviceContent.localMode.text.contains("This Mac and the local network"))
        XCTAssertTrue(ConnectDeviceContent.link(l).text.contains("works once"))
    }

    // MARK: the menu and the panel

    func testTheMenuHasTheServerGroupAndTheHerdrLine() {
        let items = PanelMenu.items(muted: false, pinned: false, key: TalkKeyChoice.presets[0], speechModel: "Speech model: ready",
                                    serverSpeech: "Speech for the server: on", notice: nil, herdrNotRunning: true,
                                    server: ServerMenuLine(on: true, status: "Server: running on port 8443 (this Mac only)"))
        XCTAssertEqual(items, [
            .toggle("Mute", on: false, .mute), .toggle(PanelMenu.pinTitle, on: false, .pin), .separator,
            .info("Herdr is not running"), .info("Hold Option+Command to talk"), .info("Speech model: ready"),
            .info("Speech for the server: on"), .separator,
            .toggle("Server", on: true, .server), .info("Server: running on port 8443 (this Mac only)"),
            .action("Open the Web Page", .openPage), .action("Connect a Device…", .connectDevice), .separator,
            .action("Settings…", .settings), .separator, .action("Quit Herdr Voice", .quit),
        ])
        let plain = PanelMenu.items(muted: false, pinned: false, key: TalkKeyChoice.presets[0], speechModel: "m", serverSpeech: "s", notice: nil)
        XCTAssertFalse(plain.contains(.info("Herdr is not running")))
        XCTAssertFalse(plain.contains { if case .toggle(_, _, .server) = $0 { return true } else { return false } })
    }

    func testThePanelSaysHerdrIsNotRunning() {
        var i = IndicatorState.Input(key: "Option+Command")
        i.problems = [.herdrNotRunning]
        XCTAssertEqual(IndicatorState.make(i, now: Date()),
                       IndicatorState(symbol: "exclamationmark.triangle", title: "Herdr Voice", detail: "Herdr is not running", tone: .warning))
        i.problems = [.modelLoading, .herdrNotRunning]
        XCTAssertEqual(IndicatorState.make(i, now: Date()).detail, "Speech model loading…\nHerdr is not running")
    }

    // MARK: "Herdr is not running"

    func testTheHerdrRule() {
        XCTAssertEqual(HerdrReach.sign(of: nil), .answered)
        XCTAssertEqual(HerdrReach.sign(of: HCConnect.RPCFailure(kind: "conflict", message: "x")), .answered, "herdr-core answered")
        XCTAssertEqual(HerdrReach.sign(of: HCConnect.Unreachable.notFound), .notInstalled)
        XCTAssertEqual(HerdrReach.sign(of: HCConnect.Unreachable.noAnswer("hello")), .noAnswer)
        XCTAssertNil(HerdrReach.sign(of: CommandError("something else")))
        var r = HerdrReach()
        XCTAssertFalse(r.see(.noAnswer)); XCTAssertFalse(r.notRunning, "one missed answer is not enough")
        XCTAssertTrue(r.see(.noAnswer)); XCTAssertTrue(r.notRunning)
        XCTAssertFalse(r.see(.noAnswer))
        XCTAssertTrue(r.see(.answered)); XCTAssertFalse(r.notRunning, "cleared by itself when a call works")
        XCTAssertTrue(r.see(.notInstalled)); XCTAssertTrue(r.notRunning, "no hc at all: at once")
        XCTAssertTrue(r.see(.answered)); XCTAssertEqual(r.misses, 0)
    }

    func testHCConnectSaysWhenHerdrCannotBeAsked() async throws {
        let bed = try TestBed()
        let missing = HCConnect(argv: [bed.bin.appendingPathComponent("no-such-hc").path, "connect"], searchPath: bed.runner.searchPath)
        do { _ = try await missing.call("doc.get", [:]); XCTFail("should throw") } catch {
            XCTAssertEqual(error as? HCConnect.Unreachable, .notFound)
            XCTAssertEqual(error.localizedDescription, "hc (herdr-core) was not found")
        }
        // an hc whose channel ends at once, as when herdr-core is not running: an error, never a SIGPIPE
        try bed.fakeProgram("gone-hc", "echo 'herdr-core is not running' >&2\nexit 1\n")
        let gone = HCConnect(argv: [bed.bin.appendingPathComponent("gone-hc").path, "connect"], searchPath: bed.runner.searchPath, timeout: 5)
        for _ in 0..<3 {
            do { _ = try await gone.call("doc.get", [:]); XCTFail("should throw") } catch {
                XCTAssertEqual(error as? HCConnect.Unreachable, .noAnswer("hello"))
            }
        }
    }

    @MainActor
    func testTheClientSetsAndClearsHerdrIsNotRunning() async throws {
        let bed = try TestBed()
        let hosts = FlakyHosts(bed)
        let client = VoiceClient(deviceId: "mac-test1", hosts: hosts, focus: FakeFocus.agent("t7"), microphone: FakeMic(),
                                 transcriber: FakeTranscriber(), voice: FakeVoice())
        var lines: [String] = []
        client.log = { lines.append($0) }
        await client.refreshNotes()
        XCTAssertFalse(client.herdrNotRunning)
        hosts.notes.failure = HCConnect.Unreachable.noAnswer("hello")
        await client.refreshNotes()
        XCTAssertFalse(client.herdrNotRunning, "one miss")
        await client.heartbeat()
        XCTAssertTrue(client.herdrNotRunning, "the heartbeat's call counts too")
        XCTAssertEqual(lines.filter { $0.hasPrefix("herdr-core:") }.count, 1)
        hosts.notes.failure = nil
        await client.refreshNotes()
        XCTAssertFalse(client.herdrNotRunning)
        hosts.notes.failure = HCConnect.Unreachable.notFound
        await client.refreshNotes()
        XCTAssertTrue(client.herdrNotRunning)
        hosts.notes.failure = HCConnect.RPCFailure(kind: "machine_unknown", message: "x")
        await client.refreshNotes()
        XCTAssertFalse(client.herdrNotRunning, "an error from herdr-core itself means it runs")
        XCTAssertEqual(lines.filter { $0.hasPrefix("herdr-core:") },
                       ["herdr-core: not reachable (no answer); \"Herdr is not running\" shown", "herdr-core: answers again",
                        "herdr-core: not reachable (hc not found); \"Herdr is not running\" shown", "herdr-core: answers again"])
    }

    // MARK: the process, against a stand-in for `bin/herdr-voice-server run`

    func testStartRunningAndStopWithEverythingItStarted() async throws {
        let rig = try ProcessRig(mode: "serve")
        await rig.supervisor.setWanted(true)
        let up = await waitFor { await rig.supervisor.phase == .running }
        XCTAssertTrue(up, "phases: \(rig.phases)")
        XCTAssertEqual(rig.phases.first, .starting)
        XCTAssertTrue(PortProbe.answers(rig.port))
        let grandchild = try rig.pid("grandchild")
        XCTAssertTrue(alive(grandchild))
        // what the stand-in was given: the launch's environment
        let env = try String(contentsOf: rig.dir.appendingPathComponent("env.1"), encoding: .utf8)
        XCTAssertTrue(env.contains("HERDR_VOICE_STATE=\(rig.state.folder.path)\n"), env)
        XCTAssertTrue(env.contains("HERDR_VOICE_STANDIN=\(rig.dir.path)\n"), "passed through")
        XCTAssertFalse(env.contains("HC_TERMINAL_ID"))

        await rig.supervisor.setWanted(false)
        let phase = await rig.supervisor.phase
        XCTAssertEqual(phase, .off)
        XCTAssertFalse(PortProbe.answers(rig.port), "off waits until the port is free")
        let gone = await waitFor { !alive(grandchild) }
        XCTAssertTrue(gone, "what the server started is stopped too")
        XCTAssertEqual(rig.phases.suffix(2), [.stopping, .off])
        XCTAssertTrue(rig.log.contains("server: started on port \(rig.port)"), "\(rig.log)")
        XCTAssertTrue(rig.log.contains("server: stopped"))
        XCTAssertFalse(rig.log.contains { $0.contains(rig.key) })
    }

    func testAnEndByItselfIsShownAndTriedThreeMoreTimes() async throws {
        let rig = try ProcessRig(mode: "fail")
        await rig.supervisor.setWanted(true)
        let done = await waitFor { if case .gaveUp = await rig.supervisor.phase { return true } else { return false } }
        XCTAssertTrue(done, "phases: \(rig.phases)")
        XCTAssertEqual(try String(contentsOf: rig.dir.appendingPathComponent("starts"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), "4", "the first start and three more")
        let lines = ["starting the stand-in", "the key is [access key]", "boom: it cannot go on"]
        XCTAssertEqual(rig.phases.filter { if case .retrying = $0 { return true } else { return false } },
                       [.retrying(attempt: 1, of: 3, code: 3, lines: lines), .retrying(attempt: 2, of: 3, code: 3, lines: lines),
                        .retrying(attempt: 3, of: 3, code: 3, lines: lines)])
        let last = await rig.supervisor.phase
        XCTAssertEqual(last, .gaveUp(code: 3, lines: lines), "it stays off and says why, without the key")
        XCTAssertEqual(rig.log.filter { $0 == "server: exited with code 3" }.count, 4)
        XCTAssertEqual(rig.log.filter { $0.hasPrefix("server: retry ") }, ["server: retry 1 of 3 in 0 s", "server: retry 2 of 3 in 0 s",
                                                                          "server: retry 3 of 3 in 0 s"])
        XCTAssertTrue(rig.log.contains("server: stopped by itself 4 times; stays off"))
        XCTAssertFalse(rig.log.contains { $0.contains(rig.key) }, "no secret in the log")
        XCTAssertFalse(ServerWords.line(last, ServerSettings()).contains(rig.key), "nor in the status")
        // off and on again tries again from the start
        await rig.supervisor.setWanted(false)
        await rig.supervisor.setWanted(true)
        let again = await waitFor { (try? String(contentsOf: rig.dir.appendingPathComponent("starts"), encoding: .utf8))?
            .trimmingCharacters(in: .whitespacesAndNewlines) == "8" }
        XCTAssertTrue(again)
        await rig.supervisor.setWanted(false)
    }

    func testAPortInUseIsLeftToTheServerThere() async throws {
        let rig = try ProcessRig(mode: "serve", portRecheck: 0.1)
        let other = try listen(on: rig.port)
        await rig.supervisor.setWanted(true)
        let phase = await rig.supervisor.phase
        XCTAssertEqual(phase, .portInUse(rig.port))
        try? await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.dir.appendingPathComponent("starts").path), "no second server")
        XCTAssertEqual(rig.log.filter { $0.contains("in use") }, ["server: port \(rig.port) in use by another server; not started"],
                       "said once, though it is looked at again")
        // the other one goes away: this one starts
        close(other)
        let up = await waitFor { await rig.supervisor.phase == .running }
        XCTAssertTrue(up, "phases: \(rig.phases)")
        await rig.supervisor.setWanted(false)
        XCTAssertFalse(PortProbe.answers(rig.port))
    }

    func testANewPortRestartsIt() async throws {
        let rig = try ProcessRig(mode: "serve")
        await rig.supervisor.setWanted(true)
        var up = await waitFor { await rig.supervisor.phase == .running }
        XCTAssertTrue(up)
        let first = rig.port
        let second = try freePort()
        rig.setPort(second)
        await rig.supervisor.restart()
        up = await waitFor { await rig.supervisor.phase == .running }
        XCTAssertTrue(up)
        XCTAssertFalse(PortProbe.answers(first), "the old port is free")
        XCTAssertTrue(PortProbe.answers(second))
        XCTAssertEqual(rig.log.filter { $0.hasPrefix("server: started") }, ["server: started on port \(first)", "server: started on port \(second)"])
        await rig.supervisor.setWanted(false)
        XCTAssertFalse(PortProbe.answers(second))
    }

    func testWhileHerdrIsNotRunningItWaitsForHerdr() async throws {
        let rig = try ProcessRig(mode: "serve")
        await rig.supervisor.setHerdrDown(true)
        await rig.supervisor.setWanted(true)
        var phase = await rig.supervisor.phase
        XCTAssertEqual(phase, .needsHerdr)
        XCTAssertFalse(FileManager.default.fileExists(atPath: rig.dir.appendingPathComponent("starts").path))
        await rig.supervisor.setHerdrDown(false)
        let up = await waitFor { await rig.supervisor.phase == .running }
        XCTAssertTrue(up)
        // a server already running is left alone when Herdr goes away
        await rig.supervisor.setHerdrDown(true)
        phase = await rig.supervisor.phase
        XCTAssertEqual(phase, .running)
        await rig.supervisor.setWanted(false)
    }

    func testNoKitOrNoRuntimeIsSaid() async throws {
        for block in [ServerPhaseBlock.noKit, .noRuntime] {
            let s = ServerSupervisor(.init(launch: { .failure(block) }))
            await s.setWanted(true)
            let phase = await s.phase
            XCTAssertEqual(phase, block.phase)
            await s.setWanted(false)
        }
    }

    /// The helper dies without quitting (a stand-in process holding the helper's end of the pipe is killed with SIGKILL):
    /// the guard stops the server and everything it started.
    func testTheServerStopsWhenItsParentDies() async throws {
        let rig = try ProcessRig(mode: "serve")
        let exited = Locked<Int32?>(nil)
        let child = try ServerChild.spawn(rig.launch(), tail: OutputTail()) { _, code in exited.set(code) }
        let up = await waitFor { PortProbe.answers(rig.port) }
        XCTAssertTrue(up)
        let grandchild = try rig.pid("grandchild")
        // the stand-in parent takes the helper's end of the pipe; this process lets go of its own
        let parent = try spawnHolder(fd: child.deathPipeDescriptor)
        child.releaseDeathPipe()
        try? await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertTrue(alive(child.pid), "while its parent lives, it runs")
        XCTAssertTrue(PortProbe.answers(rig.port))
        kill(parent, SIGKILL)
        var st: Int32 = 0
        waitpid(parent, &st, 0)
        let gone = await waitFor { exited.get() != nil && !alive(grandchild) && !PortProbe.answers(rig.port) }
        XCTAssertTrue(gone, "the server, and what it started, ended with its parent")
        XCTAssertFalse(alive(child.pid))
    }

    func testTheExitCodeOfAWaitStatus() {
        XCTAssertEqual(ServerChild.code(of: 3 << 8), 3)
        XCTAssertEqual(ServerChild.code(of: 0), 0)
        XCTAssertEqual(ServerChild.code(of: SIGKILL), 128 + SIGKILL)
    }

    // MARK: helpers

    func scratch() throws -> URL {
        let root = TestBed.cacheRoot.appendingPathComponent("server-" + UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }
}

/// A kit in a scratch folder with a stand-in run script, the files the kit check looks for, and nothing else.
func makeKit(_ resources: URL, runScript: String) throws -> ServerKit {
    let kit = ServerKit(root: resources.appendingPathComponent(ServerKit.folderName, isDirectory: true))
    let fm = FileManager.default
    for d in ["server/bin", "host", "programs"] {
        try fm.createDirectory(at: kit.root.appendingPathComponent(d), withIntermediateDirectories: true)
    }
    for f in ["server/bin/setup", "server/server.ts", "server/core.ts", "server/rules.ts", "server/speech.ts", "server/index.html",
              "host/hear", "host/say", "host/instruction"] {
        try Data().write(to: kit.root.appendingPathComponent(f))
    }
    try Data(runScript.utf8).write(to: kit.runScript)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: kit.runScript.path)
    return kit
}

/// A supervisor around a stand-in for `bin/herdr-voice-server run`, in a scratch kit, on a free port. The stand-in counts its
/// starts, writes down its environment, and then serves (listens on the port, prints the ready line, starts a grandchild)
/// or fails (prints three lines, one with the key, and ends with 3).
final class ProcessRig: @unchecked Sendable {
    let dir: URL
    let state: ServerStateFolder
    let kit: ServerKit
    let key = "StandInKey0123456789abcdef"
    private let portBox: Locked<Int>
    private let phaseLog = Locked<[ServerPhase]>([])
    private let lines = Locked<[String]>([])
    var supervisor: ServerSupervisor!

    var port: Int { portBox.get() }
    var phases: [ServerPhase] { phaseLog.get() }
    var log: [String] { lines.get() }
    func setPort(_ p: Int) { portBox.set(p) }

    static let standIn = #"""
    #!/bin/bash
    d="$HERDR_VOICE_STANDIN"
    n=$(cat "$d/starts" 2>/dev/null || echo 0); n=$((n + 1)); echo "$n" > "$d/starts"
    env | grep -E '^(HERDR_VOICE_|PATH=|HC_TERMINAL_ID=)' | sort > "$d/env.$n"
    case "$(cat "$d/mode")" in
      serve)
        sleep 300 & echo $! > "$d/grandchild"
        exec /usr/bin/python3 -c '
    import socket, sys
    s = socket.socket(); s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    s.bind(("127.0.0.1", int(sys.argv[1]))); s.listen(16)
    print("herdr-voice ready: stand-in", flush=True)
    while True:
        c, _ = s.accept(); c.close()
    ' "$HERDR_VOICE_PORT" ;;
      *)
        echo "starting the stand-in"; echo "the key is $(cat "$HERDR_VOICE_STATE/psk")"; echo "boom: it cannot go on"; exit 3 ;;
    esac
    """#

    init(mode: String, portRecheck: Double = 10) throws {
        dir = TestBed.cacheRoot.appendingPathComponent("proc-" + UUID().uuidString.lowercased(), isDirectory: true)
        let fm = FileManager.default
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        state = ServerStateFolder(folder: dir.appendingPathComponent("state"))
        try fm.createDirectory(at: state.folder, withIntermediateDirectories: true)
        try Data((key + "\n").utf8).write(to: state.folder.appendingPathComponent("psk"))
        try Data(mode.utf8).write(to: dir.appendingPathComponent("mode"))
        kit = try makeKit(dir.appendingPathComponent("Resources"), runScript: Self.standIn)
        portBox = Locked(try freePort())
        let phaseLog = self.phaseLog, lines = self.lines, key = self.key
        supervisor = ServerSupervisor(.init(
            launch: { [unowned self] in .success(self.launch()) },
            secret: { key },
            retry: ServerRetryRule(maxRetries: 3, delay: 0.05, steadyAfter: 60),
            startTimeout: 10, stopTimeout: 5, portRecheck: portRecheck,
            log: { l in lines.with { $0.append(l) } },
            onPhase: { p in phaseLog.with { $0.append(p) } }))
    }

    /// The launch as the helper makes it, with the stand-in's folder and the port in the helper's environment.
    func launch() -> ServerLaunch {
        let env = ["HOME": dir.path, "HC_TERMINAL_ID": "t99", "HERDR_VOICE_STANDIN": dir.path, "HERDR_VOICE_PORT": String(port),
                   "LANG": "en_US.UTF-8"]
        return ServerLaunch.make(kit: kit, bun: "/usr/bin/true", state: state, helperEnvironment: env, home: dir.path, port: port)
    }

    func pid(_ name: String) throws -> pid_t {
        for _ in 0..<100 {
            if let t = try? String(contentsOf: dir.appendingPathComponent(name), encoding: .utf8),
               let p = pid_t(t.trimmingCharacters(in: .whitespacesAndNewlines)) { return p }
            usleep(20_000)
        }
        throw CommandError("no \(name) pid")
    }
}

func alive(_ pid: pid_t) -> Bool { kill(pid, 0) == 0 }

/// A free loopback port with the next one free too (never 8443).
func freePort() throws -> Int {
    for _ in 0..<50 {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET); a.sin_port = 0; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0 }
        }
        close(fd)
        let port = Int(UInt16(bigEndian: a.sin_port))
        if port > 1024, port < 65000, port != 8443, !PortProbe.answers(port), !PortProbe.answers(port + 1) { return port }
    }
    throw CommandError("no free port")
}

/// A listening loopback socket (another server on the port); close it to free the port.
func listen(on port: Int) throws -> Int32 {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    var on: Int32 = 1
    setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &on, socklen_t(MemoryLayout<Int32>.size))
    var a = sockaddr_in()
    a.sin_family = sa_family_t(AF_INET); a.sin_port = in_port_t(UInt16(port).bigEndian); a.sin_addr.s_addr = inet_addr("127.0.0.1")
    let ok = withUnsafePointer(to: &a) { p in
        p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0 }
    }
    guard ok, Darwin.listen(fd, 8) == 0 else { close(fd); throw CommandError("cannot listen on \(port)") }
    return fd
}

/// `/bin/sleep 300` holding a copy of `fd` (as its descriptor 3): a stand-in for the helper's process.
func spawnHolder(fd: Int32) throws -> pid_t {
    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    posix_spawn_file_actions_adddup2(&actions, fd, 3)
    var attr: posix_spawnattr_t?
    posix_spawnattr_init(&attr)
    defer { posix_spawnattr_destroy(&attr) }
    posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))
    var args: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("300"), nil]
    defer { for a in args { free(a) } }
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, "/bin/sleep", &actions, &attr, &args, nil)
    guard rc == 0 else { throw CommandError("no holder: \(rc)") }
    return pid
}

/// This Mac's note, which can be made to fail.
final class FlakyNotes: NoteAccess, @unchecked Sendable {
    private let box = Locked<Error?>(nil)
    private let note = Locked(VoiceNote())
    var failure: Error? { get { box.get() } set { box.set(newValue) } }
    func read() async throws -> VoiceNote {
        if let e = box.get() { throw e }
        return note.get()
    }
    func update(_ mutate: @escaping @Sendable (inout VoiceNote) -> Void) async throws -> VoiceNote {
        if let e = box.get() { throw e }
        return note.with { n in mutate(&n); return n }
    }
}

final class FlakyHosts: HostDirectory, @unchecked Sendable {
    let local: CommandVoiceHost
    let notes = FlakyNotes()
    init(_ bed: TestBed) { local = CommandVoiceHost(runner: bed.runner, dataDir: bed.data.path) }
    func host(_ machine: String?) -> VoiceHostAccess { local }
    func notes(_ machine: String?) -> NoteAccess { notes }
}
