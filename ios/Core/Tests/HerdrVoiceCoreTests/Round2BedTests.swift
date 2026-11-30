import XCTest
@testable import HerdrVoiceCore

/// against the test bed: announcements, lines from another session, KEEP=none,
/// the installer replacing an older speak command, typed messages, the unheard count after trimming.
extension BedTests {
    private func waitIdle(_ link: MachineLink, _ id: String) async throws {
        try await eventually("agent idle again") { try await link.api.terminal(id).status?.state == "idle" }
    }

    func testAnnouncementArrivesWithItsKind() async throws {
        let (link, vm) = try await ready()
        let (agent, _) = try await startAgent(link, label: "announce")
        _ = try await vm.sendVoice(agent, words: "announce the build is finished")
        try await eventually("an announce line in the record") {
            try await vm.readRecord(agent).contains { $0.who == .announce && $0.words == "the build is finished" }
        }
        let line = try await vm.readRecord(agent).first { $0.who == .announce }!
        XCTAssertNil(line.fromTerminal)
        XCTAssertTrue(line.isAgent)
        try await vm.deleteThread(agent)
    }

    /// a line with Chinese in it goes through the speak command on the machine and comes back whole.
    func testAMixedLineWithChineseComesBackCharacterForCharacter() async throws {
        let (link, vm) = try await ready()
        let dir = try await vm.host.dataDir()
        let tid = "tb12-\(UUID().uuidString.prefix(5).lowercased())"
        let mixed = "The boss is called 七杀, you meet him in 第三章。"
        for words in [mixed, "只有中文"] {
            let r = try await link.api.exec(argv: ["env", "HC_TERMINAL_ID=\(tid)", dir + "/say", words])
            XCTAssertTrue(r.ok, r.errorText)
        }
        let lines = try await vm.readRecord(tid)
        XCTAssertEqual(lines.map(\.words), [mixed, "只有中文"])
        XCTAssertEqual(LanguageSplit.stretches(lines[0].words).map(\.text).joined(), mixed)
        try await vm.deleteThread(tid)
    }

    func testALineSpokenIntoAnotherThreadArrivesWithItsFromValue() async throws {
        let (link, vm) = try await ready()
        let (a, _) = try await startAgent(link, label: "relay-a")
        let (b, _) = try await startAgent(link, label: "relay-b")
        _ = try await vm.sendVoice(a, words: "relay \(b) please look at the logs")
        try await eventually("the line in b's record") {
            try await vm.readRecord(b).contains { $0.words == "please look at the logs" }
        }
        let line = try await vm.readRecord(b).first { $0.words == "please look at the logs" }!
        XCTAssertEqual(line.who, .agent)
        XCTAssertEqual(line.fromTerminal, a, "the writer's own terminal id")
        let own = try await vm.readRecord(a)
        XCTAssertFalse(own.contains { $0.words == "please look at the logs" }, "not in the writer's own thread")
        try await vm.deleteThread(a); try await vm.deleteThread(b)
    }

    func testWithKeepNoneAHeardLineIsGoneFromTheMachineAfterTheAppsCall() async throws {
        let (link, vm) = try await ready()
        try await vm.host.install(retention: Retention(keep: Retention.none, days: 7))
        addTeardownBlock { _ = try? await vm.host.install(retention: Retention()) }
        let readCfg = try await vm.host.readConfig()
        XCTAssertEqual(readCfg?.keep, Retention.none)
        let (agent, _) = try await startAgent(link, label: "none")
        _ = try await vm.sendVoice(agent, words: "first")
        try await eventually("agent line and mine") {
            let r = try await vm.readRecord(agent)
            return r.contains { $0.who == .agent } && r.contains { $0.who == .me }
        }
        let before = try await vm.readRecord(agent)
        XCTAssertEqual(before.count, 2, "None keeps every line until it is heard")
        let lastSeq = before.map(\.seq).max()!
        try await vm.markHeard(agent, seq: lastSeq)
        let after = try await vm.readRecord(agent)
        XCTAssertEqual(after, [], "everything up to the heard line is gone from the machine")
        let marks = try await vm.notes.read().note.marks(agent)
        XCTAssertEqual(marks?.heard, lastSeq, "the mark is still in the shared note")
        // seq goes on counting
        try await waitIdle(link, agent)
        _ = try await vm.sendVoice(agent, words: "second")
        try await eventually("new lines") { try await vm.readRecord(agent).contains { $0.words == "heard: second" } }
        let fresh = try await vm.readRecord(agent)
        XCTAssertTrue(fresh.allSatisfy { $0.seq > lastSeq })
        try await vm.deleteThread(agent)
    }

    func testWithANumericKeepTheHeardCallRemovesNothing() async throws {
        let (link, vm) = try await ready()
        try await vm.host.install(retention: Retention(keep: 50, days: 7))
        let (agent, _) = try await startAgent(link, label: "numeric")
        _ = try await vm.sendVoice(agent, words: "stay")
        try await eventually("lines") { try await vm.readRecord(agent).count >= 2 }
        let before = try await vm.readRecord(agent)
        try await vm.markHeard(agent, seq: before.map(\.seq).max()!)
        let unchanged = try await vm.readRecord(agent)
        XCTAssertEqual(unchanged, before)
        try await vm.deleteThread(agent)
    }

    func testTheInstallerReplacesAnOlderSayAndKeepsOldRecordsReadable() async throws {
        let (link, vm) = try await ready()
        let dir = try await vm.host.dataDir()
        let shipped = String(decoding: try VoiceHost.sayScript(), as: UTF8.self)
        let old = "#!/bin/sh\n# the first version of say\nexit 0\n"
        try await link.api.fileWrite(path: dir + "/say", data: Data(old.utf8))
        // a record the first version wrote
        let tid = "tv1-\(UUID().uuidString.prefix(5).lowercased())"
        let rec = "\(dir)/threads/\(tid).tsv"
        let now = Int(Date().timeIntervalSince1970)
        let v1 = "1\t\(now - 60)\tagent\t-\t-\tfirst version line\n2\t\(now - 50)\tme\tphone-1\t-\tmy words\n"
        let wr = try await link.api.exec(argv: ["sh", "-c", #"printf '%b' "$1" > "$2""#, "sh", v1.replacingOccurrences(of: "\t", with: "\\t").replacingOccurrences(of: "\n", with: "\\n"), rec])
        XCTAssertTrue(wr.ok)
        let changed = try await vm.host.install()
        XCTAssertTrue(changed, "the older say was replaced")
        let nowSay = try await link.api.fileRead(path: dir + "/say")
        XCTAssertEqual(nowSay, shipped)
        let lines = try await vm.readRecord(tid)
        XCTAssertEqual(lines.map(\.who), [.agent, .me])
        // the new say appends to it
        let w = try await link.api.exec(argv: ["env", "HC_TERMINAL_ID=\(tid)", dir + "/say", "--announce", "new kind"])
        XCTAssertTrue(w.ok, w.errorText)
        let seqs = try await vm.readRecord(tid).map(\.seq)
        XCTAssertEqual(seqs, [1, 2, 3])
        let again = try await vm.host.install()
        XCTAssertFalse(again, "nothing to write the second time")
        try await vm.deleteThread(tid)
    }

    func testATypedMessageReachesTheAgentMarkedTypedWithTheInstructionOnlyTheFirstTime() async throws {
        let (link, vm) = try await ready()
        let (agent, log) = try await startAgent(link, label: "typed")
        let first = try await vm.sendTyped(agent, words: "typed one")
        XCTAssertEqual(first.reply, HearReply(status: "sent", detail: "instruction"))
        try await eventually("first logged") { self.logLines(log).count >= 1 }
        XCTAssertTrue(logLines(log)[0].hasPrefix("[voice; typed] typed one  (Standing instruction, given once:"), logLines(log)[0])
        try await eventually("its answer in the record") { try await vm.readRecord(agent).contains { $0.words == "heard: typed one" } }
        try await waitIdle(link, agent)
        let second = try await vm.sendTyped(agent, words: "typed two")
        XCTAssertEqual(second.reply, HearReply(status: "sent"))
        try await eventually("second logged") { self.logLines(log).count >= 2 }
        XCTAssertEqual(logLines(log)[1], "[voice; typed] typed two")
        // typed words are recorded as the person's own, like spoken ones
        let rec2 = try await vm.readRecord(agent)
        XCTAssertTrue(rec2.contains { $0.who == .me && $0.words == "typed two" })
        // and a spoken message after a typed one does not get the instruction again
        try await waitIdle(link, agent)
        let spoken = try await vm.sendVoice(agent, words: "now spoken")
        XCTAssertEqual(spoken.reply, HearReply(status: "sent"))
        try await eventually("third logged") { self.logLines(log).count >= 3 }
        XCTAssertEqual(logLines(log)[2], "[voice] now spoken")
        try await vm.deleteThread(agent)
    }

    /// B11: "After the record was trimmed, a reconnect showed one line as unheard."
    func testAfterTheRecordIsTrimmedAReconnectShowsNoUnheardLine() async throws {
        let (link, vm) = try await ready()
        try await vm.host.install(retention: Retention(keep: 3, days: 0))
        addTeardownBlock { _ = try? await vm.host.install(retention: Retention()) }
        let dir = try await vm.host.dataDir()
        let tid = "tb11-\(UUID().uuidString.prefix(5).lowercased())"
        for i in 1...6 {
            let r = try await link.api.exec(argv: ["env", "HC_TERMINAL_ID=\(tid)", dir + "/say", "agent line \(i)"])
            XCTAssertTrue(r.ok, r.errorText)
        }
        let trimmed = try await vm.readRecord(tid)
        XCTAssertEqual(trimmed.map(\.seq), [4, 5, 6], "the machine trimmed the record to the newest three")
        // the person heard everything up to the last line, then the app was closed
        try await vm.markHeard(tid, seq: 6)
        // a reconnect: a new device object, fresh reads of the note and the record
        let again = machine(link)
        let note = try await again.notes.read().note
        let lines = try await again.readRecord(tid)
        XCTAssertEqual(UnheardCount.count(lines: lines, heard: note.marks(tid)?.heard), 0)
        // one more line arrives and trims the front once more: exactly that one is unheard
        _ = try await link.api.exec(argv: ["env", "HC_TERMINAL_ID=\(tid)", dir + "/say", "agent line 7"])
        let lines2 = try await again.readRecord(tid)
        XCTAssertEqual(lines2.map(\.seq), [5, 6, 7])
        XCTAssertEqual(UnheardCount.count(lines: lines2, heard: note.marks(tid)?.heard), 1)
        try await vm.deleteThread(tid)
    }

    /// sending a message marks the last line before it heard, in the machine's note, once.
    func testSendingAMessageMarksTheLineBeforeItHeardOnTheMachine() async throws {
        let (link, vm) = try await ready()
        let dir = try await vm.host.dataDir()
        let (agent, _) = try await startAgent(link, label: "marksend")
        for i in 1...3 {
            let r = try await link.api.exec(argv: ["env", "HC_TERMINAL_ID=\(agent)", dir + "/say", "unheard line \(i)"])
            XCTAssertTrue(r.ok, r.errorText)
        }
        let before = try await vm.notes.read().note.marks(agent)?.heard ?? 0
        XCTAssertEqual(before, 0)
        _ = try await vm.sendVoice(agent, words: "hello there")
        let lines = try await vm.readRecord(agent)
        let mine = lines.first { $0.who == .me }!
        let marks = try await vm.notes.read().note.marks(agent)
        XCTAssertEqual(marks?.heard, lines.last { $0.seq < mine.seq }!.seq, "the last line before the message")
        XCTAssertGreaterThanOrEqual(marks?.heard ?? 0, 3)
        XCTAssertEqual(UnheardCount.unheard(lines: lines.filter { $0.seq <= mine.seq }, heard: marks?.heard), [])
        // a second message moves the mark on to the line before it, and only once more
        try await waitIdle(link, agent)
        _ = try await vm.sendVoice(agent, words: "and again")
        let lines2 = try await vm.readRecord(agent)
        let mine2 = lines2.last { $0.who == .me }!
        let heard2 = try await vm.notes.read().note.marks(agent)?.heard
        XCTAssertEqual(heard2, lines2.last { $0.seq < mine2.seq }!.seq)
        try await vm.deleteThread(agent)
    }

    /// with messages kept set to None the lines before the message are removed from the machine.
    func testWithKeepNoneTheLinesBeforeASentMessageAreRemoved() async throws {
        let (link, vm) = try await ready()
        try await vm.host.install(retention: Retention(keep: Retention.none, days: 7))
        addTeardownBlock { _ = try? await vm.host.install(retention: Retention()) }
        let dir = try await vm.host.dataDir()
        let (agent, _) = try await startAgent(link, label: "nonesend")
        for i in 1...3 {
            let r = try await link.api.exec(argv: ["env", "HC_TERMINAL_ID=\(agent)", dir + "/say", "old line \(i)"])
            XCTAssertTrue(r.ok, r.errorText)
        }
        _ = try await vm.sendVoice(agent, words: "moving on")
        let lines = try await vm.readRecord(agent)
        XCTAssertFalse(lines.contains { $0.words.hasPrefix("old line") }, "removed from the machine: \(lines.map(\.words))")
        XCTAssertTrue(lines.contains { $0.who == .me && $0.words == "moving on" }, "the message itself stays until the next one")
        try await vm.deleteThread(agent)
    }
}
