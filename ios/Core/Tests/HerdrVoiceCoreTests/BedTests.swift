import XCTest
@testable import HerdrVoiceCore

/// against the isolated herdr-core and the loopback sshd of tools/testbed/.
final class BedTests: BedTestCase {
    static let setup = Locked<Task<Void, Error>?>(nil)

    var fakeAgent: String { TestBed.scripts.appendingPathComponent("fake-agent.sh").path }

    func machine(_ link: MachineLink) -> VoiceMachine { VoiceMachine(link: link, deviceId: "test-phone", deviceName: "Test phone") }

    /// Connects and makes sure the app's files are installed on the test machine.
    func ready() async throws -> (MachineLink, VoiceMachine) {
        let link = try await connect()
        let vm = machine(link)
        try await vm.host.install()
        return (link, vm)
    }

    func eventually(_ what: String, timeout: Double = 15, file: StaticString = #filePath, line: UInt = #line,
                    _ cond: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if try await cond() { return }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        XCTFail("timed out waiting for: \(what)", file: file, line: line)
    }

    /// Starts the fake agent in a terminal of the isolated core, with its own log file.
    func startAgent(_ link: MachineLink, label: String, box: Bool = false, app: String? = nil) async throws -> (id: String, log: URL) {
        let log = bed.home.appendingPathComponent("fa-\(label)-\(UUID().uuidString.prefix(6)).log")
        let r = try await link.api.rpc.call("terminal.run", [
            "argv": [.string(fakeAgent)], "name": .string("fa-\(label)-\(UUID().uuidString.prefix(6).lowercased())"),
            "env": .object(["FAKE_AGENT_LOG": .string(log.path), "HOME": .string(bed.home.path), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "TERM": "xterm-256color"]
                .merging(box ? ["FAKE_BOX": .string("1")] : [:]) { a, _ in a }
                .merging(app.map { ["FAKE_APP": .string($0)] } ?? [:]) { a, _ in a }),
            "no_parent": true,
        ])
        let id = r["address"]!.string!
        addTeardownBlock { [self] in await stopAgent(link, id) }
        try await eventually("agent \(id) reports idle") { try await link.api.terminal(id).status?.state == "idle" }
        return (id, log)
    }
    func stopAgent(_ link: MachineLink, _ id: String) async {
        _ = try? await link.api.kill(id)
        _ = try? await link.api.rpc.call("terminal.rm", ["terminal": .string(id)])
    }
    func logLines(_ log: URL) -> [String] {
        ((try? String(contentsOf: log, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
    }

    // MARK: connecting

    func testPinnedHostKeyAcceptedAndDifferentOneRefused() async throws {
        let id = try identity()
        // the right pin: accepted, and the connection reports the key it saw
        let conn = try await SSHConnection.connect(to: bed.endpoint, identity: id, hostKeys: [bed.hostKeyPub])
        XCTAssertEqual(conn.hostKey?.line.split(separator: " ").prefix(2).joined(separator: " "),
                       bed.hostKeyPub.split(separator: " ").prefix(2).joined(separator: " "))
        await conn.close()
        // a different key pinned: refused, saying what was presented
        do {
            _ = try await SSHConnection.connect(to: bed.endpoint, identity: id, hostKeys: [bed.otherHostKeyPub])
            XCTFail("connected despite a wrong pin")
        } catch SSHError.hostKeyMismatch(let fp, let line) {
            XCTAssertTrue(fp.hasPrefix("SHA256:"))
            XCTAssertEqual(fp, OpenSSHKeyFormat.fingerprint(ofLine: bed.hostKeyPub))
            XCTAssertTrue(line.hasPrefix("ssh-ed25519 "))
        }
        // no pins at all: refused too (nothing is trusted blindly)
        do {
            _ = try await SSHConnection.connect(to: bed.endpoint, identity: id, hostKeys: [])
            XCTFail("connected with no pin")
        } catch SSHError.hostKeyMismatch { }
    }

    func testProbeShowsTheHostKeyWithoutTrustingIt() async throws {
        let info = try await SSHConnection.probeHostKey(of: bed.endpoint)
        XCTAssertEqual(info.fingerprint, OpenSSHKeyFormat.fingerprint(ofLine: bed.hostKeyPub))
        XCTAssertEqual(info.algorithm, "ssh-ed25519")
    }

    func testAnUnknownKeyIsRefusedByTheMachine() async throws {
        let stranger = try MemoryKeyStore().loadOrCreate()
        do {
            _ = try await SSHConnection.connect(to: bed.endpoint, identity: stranger, hostKeys: [bed.hostKeyPub])
            XCTFail("a key the machine does not know was accepted")
        } catch SSHError.authenticationFailed { }
    }

    func testRefusedConnectionIsReported() async throws {
        do {
            _ = try await SSHConnection.connect(to: SSHEndpoint(host: "127.0.0.1", port: 1, user: bed.user), identity: try identity(),
                                                hostKeys: [bed.hostKeyPub], timeout: 3)
            XCTFail("connected to a closed port")
        } catch SSHError.connectFailed { }
    }

    func testMissingHcIsReported() async throws {
        do {
            _ = try await MachineLink.connect(endpoint: bed.endpoint, identity: try identity(), hostKeys: [bed.hostKeyPub],
                                              hcCommand: "exec hc-not-installed-here connect")
            XCTFail("hello succeeded without hc")
        } catch SSHError.herdrNotFound { }
    }

    func testHelloAndTheKeyLooksLikeSshKeygens() async throws {
        let link = try await connect()
        XCTAssertEqual(link.hello.generation, 1)
        XCTAssertTrue(link.hello.methods.contains("events.subscribe"))
        XCTAssertEqual(link.endpoint.user, bed.user)
        // the public key line and fingerprint equal what ssh-keygen printed for the same key
        let id = try identity()
        let pub = try String(contentsOf: URL(fileURLWithPath: bed.clientKey.path + ".pub"), encoding: .utf8)
        XCTAssertEqual(OpenSSHKeyFormat.fingerprint(ofLine: pub), id.fingerprint)
    }

    // MARK: terminals

    func testListsAgentTerminalsOnly() async throws {
        let (link, vm) = try await ready()
        let (agent, _) = try await startAgent(link, label: "list")
        let plain = try await link.api.rpc.call("terminal.run", ["argv": ["/bin/sleep", "300"], "name": .string("plain-\(UUID().uuidString.prefix(6).lowercased())"), "no_parent": true])["address"]!.string!
        addTeardownBlock { [self] in await stopAgent(link, plain) }
        let threads = try await vm.threads()
        let mine = try XCTUnwrap(threads.first { $0.terminal == agent })
        XCTAssertEqual(mine.app, "claude-code")
        XCTAssertEqual(mine.state, "idle")
        XCTAssertEqual(mine.coreId, link.coreId)
        XCTAssertEqual(mine.id, link.coreId + "/" + agent)
        XCTAssertNil(threads.first { $0.terminal == plain }, "a plain program is not a thread")
    }

    // MARK: the note

    func testNoteReadWriteAndStaleWriteRetried() async throws {
        let link = try await connect()
        let api = link.api
        let name = "hv-selftest-\(UUID().uuidString.prefix(6).lowercased())"
        // never written: null at version 0
        let fresh = try await api.docGet(name)
        XCTAssertTrue(fresh.value.isNull); XCTAssertEqual(fresh.version, 0)
        // write, read back
        let v1 = try await api.docSet(name, value: ["a": 1], version: 0)
        XCTAssertEqual(v1, 1)
        let got = try await api.docGet(name)
        XCTAssertEqual(got.value, ["a": 1]); XCTAssertEqual(got.version, 1)
        // a stale write fails with kind conflict
        do { try await api.docSet(name, value: ["a": 2], version: 0); XCTFail("stale write accepted") }
        catch let e as RPCError { XCTAssertEqual(e.kind, "conflict") }

        // the herdr-voice note: another device writes between our read and our write; the update retries and succeeds
        let run = UUID().uuidString.prefix(6).lowercased()
        let (mine, theirs) = ("mine-\(run)", "other-\(run)")
        let attempts = Locked<Int>(0)
        let store = NoteStore(api: api, afterRead: { attempt in
            attempts.with { $0 = attempt }
            if attempt == 1 {   // another device gets in first
                let cur = try await api.docGet(VoiceNote.noteName)
                var n = VoiceNote(value: cur.value.isNull ? nil : cur.value)
                n.touchDevice(theirs, name: "Other", now: 1)
                try await api.docSet(VoiceNote.noteName, value: n.jsonValue, version: cur.version)
            }
        })
        let written = try await store.update { $0.touchDevice(mine, name: "Mine", now: 2) }
        XCTAssertGreaterThanOrEqual(attempts.with { $0 }, 2, "the write was retried after the conflict")
        XCTAssertNotNil(written.devices[mine]); XCTAssertNotNil(written.devices[theirs], "the other device's change survived")
        let (final, _) = try await NoteStore(api: api).read()
        XCTAssertNotNil(final.devices[mine]); XCTAssertNotNil(final.devices[theirs])

        // twelve devices writing at once: no write is lost
        let plain = NoteStore(api: api)
        try await withThrowingTaskGroup(of: Void.self) { g in
            for i in 0..<12 { g.addTask { try await plain.update { $0.touchDevice("burst-\(run)-\(i)", name: "B\(i)", now: Int64(i)) } } }
            try await g.waitForAll()
        }
        let after = try await plain.read().note
        for i in 0..<12 { XCTAssertNotNil(after.devices["burst-\(run)-\(i)"], "burst-\(i) lost") }
    }

    // MARK: events

    func testSubscriptionReceivesNoteChangeAndTerminalStatusChange() async throws {
        let (link, vm) = try await ready()
        let (agent, log) = try await startAgent(link, label: "events")
        let sub = try await link.subscribe()
        XCTAssertTrue(sub.terminals.contains { $0.address == agent })
        let seen = Locked<(doc: Bool, working: Bool, idle: Bool)>((false, false, false))
        let task = Task {
            for await e in sub.events {
                switch e {
                case .doc(let n, _) where n == VoiceNote.noteName: seen.with { $0.doc = true }
                case .status(let t, let s) where t == agent:
                    if s?.state == "working" { seen.with { $0.working = true } }
                    if s?.state == "idle" { seen.with { $0.idle = true } }
                default: break
                }
            }
        }
        defer { task.cancel() }
        try await vm.notes.update { $0.touchDevice("event-device", name: "E", now: nowMs()) }      // over the calls channel
        _ = try await link.api.send(agent, text: "[voice] events please")                          // makes the agent work, then idle
        try await eventually("a note change event") { seen.with { $0.doc } }
        try await eventually("a working status event") { seen.with { $0.working } }
        try await eventually("an idle status event after it") { seen.with { $0.idle } }
        _ = log
    }

    // MARK: installing

    func testInstallsEveryFileWithItsModeAndOnlyWritesWhatDiffers() async throws {
        let link = try await connect()
        let vm = machine(link)
        // start from nothing: the files are removed (it is the test machine's own copy)
        let dir = try await vm.host.dataDir()
        XCTAssertTrue(dir.hasPrefix(bed.home.path), "the test machine's home is the scratch home, not the real account's")
        _ = try await link.api.exec(argv: ["rm", "-rf", dir + "/say", dir + "/hear", dir + "/instruction", dir + "/programs", dir + "/config"])
        let changed = try await vm.host.install(retention: Retention(keep: 12, days: 3))
        XCTAssertTrue(changed)
        let local = URL(fileURLWithPath: dir)
        let repo = TestBed.repoRoot.appendingPathComponent("..").standardized
        func mode(_ path: String) throws -> Int {
            (try FileManager.default.attributesOfItem(atPath: local.appendingPathComponent(path).path)[.posixPermissions] as? Int ?? 0) & 0o777
        }
        // every file, byte for byte its source in the repo, with the mode host/install gives it
        var expected: [(String, String, Int)] = [("say", "host/say", 0o700), ("hear", "host/hear", 0o700), ("instruction", "host/instruction", 0o600),
                                                 ("tour.md", "ios/tour.md", 0o644)]
        let programs = try FileManager.default.contentsOfDirectory(atPath: repo.appendingPathComponent("programs").path).filter { $0 != "README.md" }
        XCTAssertEqual(Set(programs), ["claude-code", "codex", "opencode"])
        for p in programs { expected.append(("programs/" + p, "programs/" + p, 0o600)) }
        for (path, source, m) in expected {
            XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent(path)), try Data(contentsOf: repo.appendingPathComponent(source)), path)
            XCTAssertEqual(try mode(path), m, path)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: local.appendingPathComponent("programs/README.md").path), "not the README")
        XCTAssertEqual(try mode("."), 0o700); XCTAssertEqual(try mode("programs"), 0o700); XCTAssertEqual(try mode("config"), 0o600)
        let cfg = try String(contentsOf: local.appendingPathComponent("config"), encoding: .utf8)
        XCTAssertEqual(cfg, "KEEP=12\nDAYS=3\nYES=Oscar Kilo\n")
        let again = try await vm.host.install(retention: Retention(keep: 12, days: 3))
        XCTAssertFalse(again, "a second install changes nothing")
        // a file that differs is put back, and so is a mode
        try await link.api.fileWrite(path: dir + "/hear", data: Data("#!/bin/sh\nexit 0\n".utf8))
        try await link.api.fileWrite(path: dir + "/programs/codex", data: Data("allow=x\n".utf8))
        _ = try await link.api.exec(argv: ["chmod", "755", dir + "/instruction"])
        let fixed = try await vm.host.install(retention: Retention(keep: 12, days: 3))
        XCTAssertTrue(fixed)
        XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent("hear")), try Data(contentsOf: repo.appendingPathComponent("host/hear")))
        XCTAssertEqual(try Data(contentsOf: local.appendingPathComponent("programs/codex")), try Data(contentsOf: repo.appendingPathComponent("programs/codex")))
        XCTAssertEqual(try mode("instruction"), 0o600); XCTAssertEqual(try mode("hear"), 0o700)
        let changedCfg = try await vm.host.install(retention: Retention(keep: 0, days: 0))
        XCTAssertTrue(changedCfg)
        let back = try await vm.host.readConfig()
        XCTAssertEqual(back, Retention(keep: 0, days: 0))
        // the installed command works: it appends to a record the app can read
        let r = try await link.api.exec(argv: [dir + "/say", "--terminal", "tinstall", "installed ok"])
        XCTAssertTrue(r.ok, r.errorText)
        let lines = try await vm.readRecord("tinstall")
        XCTAssertEqual(lines.map(\.words), ["installed ok"])
        try await vm.host.deleteRecord(terminal: "tinstall")
        _ = try await vm.host.install(retention: Retention())
    }

    // MARK: records

    func testReadsARecordFromAGivenSeq() async throws {
        let (link, vm) = try await ready()
        let dir = try await vm.host.dataDir()
        let tid = "trec\(UUID().uuidString.prefix(5))".lowercased()
        for w in ["one", "two", "three", "four"] {
            let r = try await link.api.exec(argv: [dir + "/say", "--terminal", tid, w]); XCTAssertTrue(r.ok)
        }
        _ = try await link.api.exec(argv: [dir + "/say", "--me", "--terminal", tid, "--device", "phone-9", "mine\tcrooked"])
        let all = try await vm.readRecord(tid)
        XCTAssertEqual(all.map(\.seq), [1, 2, 3, 4, 5])
        XCTAssertEqual(all.map(\.words), ["one", "two", "three", "four", "mine crooked"])
        XCTAssertEqual(all.last?.who, .me); XCTAssertEqual(all.last?.device, "phone-9")
        let after2 = try await vm.readRecord(tid, after: 2)
        XCTAssertEqual(after2.map(\.words), ["three", "four", "mine crooked"])
        let none = try await vm.readRecord(tid, after: 5)
        XCTAssertEqual(none, [])
        let missing = try await vm.readRecord("tnever-written")
        XCTAssertEqual(missing, [])
        do { _ = try await vm.readRecord("../etc"); XCTFail("path in terminal id accepted") } catch VoiceHostError.badTerminalId { }
        let threads = try await vm.host.recordThreads()
        XCTAssertTrue(threads.contains(tid))
        try await vm.deleteThread(tid)
    }

    // MARK: talking to an agent

    func testVoiceMessageReachesTheAgentTidiedAndItsSpokenLineComesBack() async throws {
        let (link, vm) = try await ready()
        let (agent, log) = try await startAgent(link, label: "talk")

        // first voice message: tagged, tidied, and it carries the standing instruction
        let sent1 = try await vm.sendVoice(agent, words: "um so so run the the tests")
        XCTAssertEqual(sent1.reply, HearReply(status: "sent", detail: "instruction"))
        XCTAssertTrue(sent1.reply.carriedInstruction)
        try await eventually("fake agent logs the first message") { self.logLines(log).count >= 1 }
        let first = try XCTUnwrap(logLines(log).first)
        XCTAssertTrue(first.hasPrefix("[voice] so run the tests  (Standing instruction, given once:"), first)
        XCTAssertTrue(first.hasSuffix("and wait for the answer.)"))

        // its spoken line arrives in the record, with the person's own words beside it, as the machine tidied them
        try await eventually("the agent's spoken line and mine in the record") {
            let r = try await vm.readRecord(agent)
            return r.contains { $0.who == .agent && $0.words == "heard: so run the tests" } && r.contains { $0.who == .me && $0.words == "so run the tests" }
        }
        let rec = try await vm.readRecord(agent)
        XCTAssertEqual(rec.first { $0.who == .me }?.device, "test-phone")

        // second message: no instruction
        try await eventually("agent idle again") { try await link.api.terminal(agent).status?.state == "idle" }
        let sent2 = try await vm.sendVoice(agent, words: "second one")
        XCTAssertEqual(sent2.reply, HearReply(status: "sent"))
        try await eventually("fake agent logs the second message") { self.logLines(log).count >= 2 }
        XCTAssertEqual(logLines(log)[1], "[voice] second one")

        // the note remembers who spoke last
        let marks = try await vm.notes.read().note.marks(agent)
        XCTAssertEqual(marks?.from, "test-phone")

        // typed: marked typed, never tidied, no instruction (already given)
        try await eventually("agent idle again") { try await link.api.terminal(agent).status?.state == "idle" }
        _ = try await vm.sendTyped(agent, words: "um keep um this")
        try await eventually("typed message logged") { self.logLines(log).count >= 3 }
        XCTAssertEqual(logLines(log)[2], "[voice; typed] um keep um this")

        // the interruption notes travel in the message, in the contract's order and words
        try await eventually("agent idle again") { try await link.api.terminal(agent).status?.state == "idle" }
        _ = try await vm.sendVoice(agent, words: "wait", interruption: Interruption(heardTail: "and then it said", unheardLines: 2))
        try await eventually("interrupted message logged") { self.logLines(log).count >= 4 }
        XCTAssertEqual(logLines(log)[3], "[voice; interrupted after: \"…and then it said\"; 2 spoken lines not heard] wait")
        try await eventually("agent idle again") { try await link.api.terminal(agent).status?.state == "idle" }
        _ = try await vm.sendTyped(agent, words: "and this", interruption: Interruption(heardTail: "he said \"no\"\nthen", unheardLines: 1))
        try await eventually("typed and interrupted message logged") { self.logLines(log).count >= 5 }
        XCTAssertEqual(logLines(log)[4], "[voice; typed; interrupted after: \"…he said 'no' then\"; 1 spoken line not heard] and this")
        try await vm.deleteThread(agent)
    }

    func testPhotoIsHandedToHerdrCoreAndNamedInTheMessage() async throws {
        let (link, vm) = try await ready()
        let (agent, log) = try await startAgent(link, label: "photo")
        let bytes = Data((0..<2048).map { UInt8($0 % 251) })
        let path = try await vm.attachImage(agent, name: "photo.png", data: bytes)
        XCTAssertTrue(path.hasSuffix("photo.png"))
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: path)), bytes, "the file landed beside the terminal on the machine")
        let sent = try await vm.sendTyped(agent, words: "what is this", image: path)
        XCTAssertTrue(sent.reply.sent, "\(sent.reply)")
        try await eventually("message logged") { self.logLines(log).count >= 1 }
        XCTAssertTrue(logLines(log)[0].hasPrefix("[voice; typed] [image: \(path)] what is this"), logLines(log)[0])
        try await vm.deleteThread(agent)
    }

    func testAttachedFileIsShownAndFetchedInPieces() async throws {
        let (link, vm) = try await ready()
        let (agent, _) = try await startAgent(link, label: "show")
        // 9 MB: more than two 4 MB pieces
        let big = bed.home.appendingPathComponent("show-me.bin")
        var data = Data(count: 9 * 1024 * 1024 + 123)
        data.withUnsafeMutableBytes { p in for i in 0..<p.count { p[i] = UInt8(truncatingIfNeeded: i &* 31 &+ i >> 8) } }
        try data.write(to: big)
        _ = try await link.api.send(agent, text: "please show \(big.path)")
        try await eventually("the record has a line with an attached file") {
            try await vm.readRecord(agent).contains { $0.file != nil }
        }
        let line = try await vm.readRecord(agent).first { $0.file != nil }!
        XCTAssertEqual(line.words, "here is the file")
        let dir = try await vm.host.dataDir()
        XCTAssertTrue(line.file!.hasPrefix(dir + "/files/\(agent)/"))
        let fetched = try await vm.host.fetchFile(path: line.file!)
        XCTAssertEqual(fetched.count, data.count)
        XCTAssertEqual(fetched, data)
        // only files under the app's folder can be fetched
        do { _ = try await vm.host.fetchFile(path: "/etc/hosts"); XCTFail("fetched a file outside the app folder") } catch VoiceHostError.badPath { }
        do { _ = try await vm.host.fetchFile(path: dir + "/files/../config"); XCTFail("walked out of the folder") } catch VoiceHostError.badPath { }
        try? FileManager.default.removeItem(at: big)
        try await vm.deleteThread(agent)
    }

    func testPermissionCardAnswerSendsTheRightKeys() async throws {
        let (link, vm) = try await ready()
        for (allow, expectedKey) in [(true, "1"), (false, "033")] {
            let (agent, log) = try await startAgent(link, label: "perm")
            _ = try await link.api.send(agent, text: "please ask permission")
            try await eventually("agent blocked on a permission") {
                try await vm.threads().first { $0.terminal == agent }?.permission != nil
            }
            let t = try await vm.threads().first { $0.terminal == agent }!
            XCTAssertEqual(t.permission?.what, "Bash: ls")
            XCTAssertEqual(t.permission?.request, "approve Bash: ls")
            XCTAssertEqual(t.permission?.canAnswer, true)
            if allow {
                // an Allow for a request that is not the one on screen presses nothing and returns the current one
                let changed = try await vm.answerPermission(agent, allow: true, shown: "Bash: rm -rf /")
                XCTAssertEqual(changed, HearReply(status: "changed", detail: "Bash: ls"))
                XCTAssertNotNil(changed.refusal)
                try await Task.sleep(nanoseconds: 800_000_000)
                XCTAssertFalse(logLines(log).contains { $0.hasPrefix("KEY:") }, "nothing pressed: \(logLines(log))")
                let still = try await link.api.terminal(agent).status?.state
                XCTAssertEqual(still, "blocked")
            }
            // Allow names the request shown; Deny needs none
            let r = try await vm.answerPermission(agent, allow: allow, shown: allow ? t.permission!.request : nil)
            XCTAssertEqual(r, HearReply(status: "answered", detail: allow ? "allow" : "deny"))
            try await eventually("the agent saw the key") { self.logLines(log).contains("KEY:\(expectedKey)") }
            try await eventually("agent speaks its verdict") {
                try await vm.readRecord(agent).contains { $0.words == (allow ? "allowed" : "denied") }
            }
            // not blocked any more: nothing to answer
            try await eventually("idle") { try await link.api.terminal(agent).status?.state == "idle" }
            let gone = try await vm.answerPermission(agent, allow: true, shown: "Bash: ls")
            XCTAssertEqual(gone, HearReply(status: "not-answered", detail: "not-blocked"))
            XCTAssertEqual(gone.refusal, "That session is not waiting for permission any more.")
            let screen = try await vm.screen(agent)
            XCTAssertFalse(screen.isEmpty)
            try await vm.deleteThread(agent)
        }
    }

    // MARK: deleting and sweeping

    func testDeletingAThreadRemovesRecordFilesAndMarks() async throws {
        let (link, vm) = try await ready()
        let dir = try await vm.host.dataDir()
        let tid = "tdel\(UUID().uuidString.prefix(5))".lowercased()
        let pic = bed.home.appendingPathComponent("del.png"); try Data("PNG".utf8).write(to: pic)
        var r = try await link.api.exec(argv: [dir + "/say", "--show", pic.path, "--terminal", tid, "a picture"]); XCTAssertTrue(r.ok, r.errorText)
        r = try await link.api.exec(argv: [dir + "/say", "--terminal", tid, "words"]); XCTAssertTrue(r.ok)
        try await vm.notes.update { n in n.markHeard(tid, seq: 2); n.markFrom(tid, device: "test-phone", at: 1) }
        try await link.api.fileWrite(path: dir + "/threads/\(tid).primed", data: Data("1-2\n".utf8))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/threads/\(tid).tsv"))
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/files/\(tid)"))
        let before = try await vm.notes.read().note.marks(tid)
        XCTAssertNotNil(before)

        try await vm.deleteThread(tid)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/threads/\(tid).tsv"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/threads/\(tid).seq"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/threads/\(tid).primed"), "the machine's mark of the instruction goes with the record")
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/files/\(tid)"))
        let after = try await vm.notes.read().note.marks(tid)
        XCTAssertNil(after)
        let rows = try await vm.readRecord(tid)
        XCTAssertEqual(rows, [])
        try? FileManager.default.removeItem(at: pic)
    }

    func testSweepRemovesRecordsOfTerminalsThatAreGone() async throws {
        let (link, vm) = try await ready()
        let dir = try await vm.host.dataDir()
        // a real terminal that speaks, then ends and is removed
        let (gone, _) = try await startAgent(link, label: "gone")
        let (kept, _) = try await startAgent(link, label: "kept")
        for t in [gone, kept] { let r = try await link.api.exec(argv: [dir + "/say", "--terminal", t, "line of \(t)"]); XCTAssertTrue(r.ok) }
        // and a record for a terminal id that never existed
        let ghost = "tghost\(UUID().uuidString.prefix(4))".lowercased()
        _ = try await link.api.exec(argv: [dir + "/say", "--terminal", ghost, "ghost line"])
        try await vm.notes.update { n in n.markHeard(gone, seq: 1); n.markHeard(ghost, seq: 1); n.markHeard(kept, seq: 1) }
        await stopAgent(link, gone)

        let removed = try await vm.sweep()
        XCTAssertTrue(removed.contains(gone), "the removed terminal's record is swept")
        XCTAssertTrue(removed.contains(ghost), "a record with no terminal is swept")
        XCTAssertFalse(removed.contains(kept), "a live terminal's record stays")
        let goneRows = try await vm.readRecord(gone), keptRows = try await vm.readRecord(kept)
        XCTAssertEqual(goneRows, [])
        XCTAssertEqual(keptRows.map(\.words), ["line of \(kept)"])
        let note = try await vm.notes.read().note
        XCTAssertNil(note.marks(gone)); XCTAssertNil(note.marks(ghost)); XCTAssertNotNil(note.marks(kept))
        let second = try await vm.sweep()
        XCTAssertFalse(second.contains(gone) || second.contains(ghost), "nothing left to sweep for them")
        try await vm.deleteThread(kept)
    }

    // MARK: connecting does the housekeeping

    func testPrepareInstallsAnnouncesAndSweeps() async throws {
        let link = try await connect()
        let vm = VoiceMachine(link: link, deviceId: "prep-device", deviceName: "Prep phone")
        let dir = try await vm.host.dataDir()
        let ghost = "tprep\(UUID().uuidString.prefix(4))".lowercased()
        _ = try await vm.host.install()
        _ = try await link.api.exec(argv: [dir + "/say", "--terminal", ghost, "orphan"])
        let swept = try await vm.prepare(now: 4242)
        XCTAssertTrue(swept.contains(ghost))
        let note = try await vm.notes.read().note
        XCTAssertEqual(note.devices["prep-device"], DeviceInfo(name: "Prep phone", seen: 4242))
        // the pin is written to this machine and read back
        try await PinSync.set(Pin(device: "prep-device", at: 5000), on: [vm])
        let winner = try await PinSync.reconcile([vm])
        XCTAssertEqual(winner, Pin(device: "prep-device", at: 5000))
        try await vm.setPin(nil)
    }
}
