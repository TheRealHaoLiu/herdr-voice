import Foundation
import HerdrVoiceCore
@testable import HerdrVoiceHelperKit
import XCTest

/// The event log on disk, and the client's lines in it (never what was said or read).
final class EventLogTests: XCTestCase {
    func lines(_ log: EventLog) -> [String] {
        log.flush()
        let t = (try? String(contentsOf: log.file, encoding: .utf8)) ?? ""
        return t.split(separator: "\n").map(String.init)
    }

    func testLinesAreAppendedWithTheTimeAndADateLine() throws {
        let bed = try TestBed()
        let log = EventLog(folder: bed.state)
        log.write("start: test")
        log.write("two\nlines become one")
        let l = lines(log)
        XCTAssertEqual(l.count, 3)
        XCTAssertTrue(l[0].hasPrefix("---- ") && l[0].hasSuffix(" (start) ----"), l[0])
        XCTAssertNotNil(l[1].range(of: #"^\d\d:\d\d:\d\d\.\d\d\d start: test$"#, options: .regularExpression), l[1])
        XCTAssertTrue(l[2].hasSuffix(" two lines become one"))
        let mode = try FileManager.default.attributesOfItem(atPath: log.file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        XCTAssertEqual(log.file.lastPathComponent, "events.log")
    }

    func testANewDayGetsADateLine() throws {
        let bed = try TestBed()
        let now = Locked(Date(timeIntervalSince1970: 1_800_000_000))
        let log = EventLog(folder: bed.state, clock: { now.get() })
        log.write("one")
        now.set(now.get().addingTimeInterval(86_400))
        log.write("two")
        let l = lines(log)
        XCTAssertEqual(l.count, 4)
        XCTAssertTrue(l[2].hasPrefix("---- ") && !l[2].contains("start"), l[2])
        // a second start is marked again
        let again = EventLog(folder: bed.state, clock: { now.get() })
        again.write("three")
        XCTAssertTrue(lines(again).suffix(2).first?.hasSuffix(" (start) ----") ?? false)
    }

    func testALongLogIsCutAtTheStart() throws {
        let bed = try TestBed()
        let file = bed.state.appendingPathComponent(EventLog.fileName)
        try Data((1...4100).map { "line \($0)" }.joined(separator: "\n").appending("\n").utf8).write(to: file)
        let log = EventLog(folder: bed.state)
        log.write("after")
        let l = lines(log)
        XCTAssertEqual(l.count, EventLog.keep + 2)
        XCTAssertEqual(l.first, "line 2101")
        XCTAssertTrue(l.last?.hasSuffix(" after") ?? false)
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        // a short one is left as it is
        let short = EventLog(folder: bed.state)
        short.write("more")
        XCTAssertEqual(lines(short).count, EventLog.keep + 4)
    }

    func testAnUnwritableFolderDropsTheLines() throws {
        let bed = try TestBed()
        let plain = bed.root.appendingPathComponent("plain-file")
        try Data("not a folder".utf8).write(to: plain)
        let log = EventLog(folder: plain.appendingPathComponent("sub"))
        log.write("dropped")
        log.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: log.file.path))
    }

    func testSizeIsOnlyCounts() {
        XCTAssertEqual(EventLog.size("run the tests"), "13 chars, 3 words")
        XCTAssertEqual(EventLog.size(""), "0 chars, 0 words")
    }
}

/// What the client writes to the log.
@MainActor
final class ClientLogTests: XCTestCase {
    final class Lines { var all: [String] = [] }

    func rig(_ focus: FakeFocus = .agent("t7", name: "build")) async throws -> (Rig, Lines) {
        let rig = try await Rig(focus: focus)
        let lines = Lines()
        let file = EventLog(folder: rig.bed.state)   // also on disk in the bed, as the app writes it
        rig.client.log = { lines.all.append($0); file.write($0) }
        try rig.bed.status("idle")
        return (rig, lines)
    }

    func testAPressIsLoggedWithoutItsWords() async throws {
        let (rig, lines) = try await rig()
        await rig.talk("zebra marmalade quickly")
        let all = lines.all.joined(separator: "\n")
        for want in ["talk: key down (phase idle", "talk: microphone started", "talk: focus t7 (build)", "talk: key up, 1.5 s recorded",
                     "talk: live words: 0 passes, 0 showed words", "send: talked over: reading nothing, queued 0, note none",
                     "send: hear sent (sent, instruction) to t7, 23 chars, 3 words, in ", "talk: outcome sent (sent, instruction)",
                     "speaking thread: none -> t7"] {
            XCTAssertTrue(all.contains(want), "missing: \(want)\n\(all)")
        }
        XCTAssertFalse(all.contains("zebra") || all.contains("marmalade"), "the person's words are never logged")
    }

    func testTalkingOverALineLogsCountsOnly() async throws {
        let (rig, lines) = try await rig()
        await rig.talk("hello")
        try await rig.bed.say("t7", "Here is a long answer about the build.")
        try await rig.bed.say("t7", "And a second line.")
        await rig.client.poll()
        rig.voice.heardText = "Here is a long"
        await rig.talk("wait try the other one")
        let all = lines.all.joined(separator: "\n")
        let seq = try XCTUnwrap(rig.bed.record("t7").first { $0.words.hasPrefix("Here is") }?.seq)
        for want in ["read: line starts t7 seq \(seq), first reading, 38 chars, 8 words (poll)", "read: marked heard t7 seq \(seq)",
                     "read: pause t7 seq \(seq) (talk key)",
                     "send: talked over: reading this thread's line seq \(seq), heard words 4 of 8, queued 1, note tail present, unheard 1",
                     "read: queue stopped for t7 (talked over and sent)", "read: stop the voice (talked over and sent), was t7 seq \(seq)"] {
            XCTAssertTrue(all.contains(want), "missing: \(want)\n\(all)")
        }
        XCTAssertFalse(all.contains("answer") || all.contains("second line") || all.contains("other one"))
    }

    func testAnotherDeviceSpeakingIsLoggedOncePerChange() async throws {
        let (rig, lines) = try await rig()
        await rig.talk("hello")
        _ = try await rig.hosts.notes.update { $0.markFrom("t7", device: "phone-1", at: nowMs()); $0.touchDevice("phone-1", name: "phone", now: nowMs()) }
        await rig.client.refreshNotes()
        try await rig.bed.say("t7", "For the phone.")
        await rig.client.poll()
        await rig.client.poll()
        try await rig.bed.say("t7", "Another one.")
        await rig.client.poll()
        let quiet = lines.all.filter { $0.hasPrefix("read: another device speaks for t7") }
        XCTAssertEqual(quiet.count, 1, lines.all.joined(separator: "\n"))
        XCTAssertTrue(quiet.first?.contains("last heard from phone-1") ?? false)
    }

    func testMutePinAndNoticesAreLogged() async throws {
        let (rig, lines) = try await rig(FakeFocus(.herdrNotRunning))
        rig.client.setMuted(true)
        await rig.talk("hello")
        rig.client.setMuted(false)
        await rig.client.setPinned(true)
        let all = lines.all.joined(separator: "\n")
        for want in ["mute: on", "read: queue stopped for every thread (mute)", "talk: focus: Herdr is not running, so nothing was sent.",
                     "notice: Herdr is not running, so nothing was sent. (muted: not read)",
                     "talk: recording dropped (nobody to hear it)", "talk: outcome none", "mute: off",
                     "pin: this device"] {
            XCTAssertTrue(all.contains(want), "missing: \(want)\n\(all)")
        }
    }
}
