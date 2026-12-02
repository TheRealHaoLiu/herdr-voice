import Foundation
@testable import HerdrVoiceHelperKit
import XCTest

/// The speech worker for the server, with a fake server, a fake transcriber and a fake voice. The real HTTPS transport is
/// only tried against folders and ports where nothing answers; the run against a real server is in README.md.
final class WorkerTests: XCTestCase {
    // MARK: jobs

    func testASpeechToTextJobIsAnsweredWithTheWords() async throws {
        let server = FakeSpeechServer([.job(SpeechJob(id: "j1", kind: .stt(wav: wav(tone(seconds: 1)))))])
        let ears = CountingTranscriber("check the logs")
        let worker = SpeechWorker(server: server, transcriber: ears, voice: FakeTextToSpeech())
        let pause = await worker.step()
        XCTAssertEqual(pause, 0)
        XCTAssertEqual(server.answers.map(\.id), ["j1"])
        XCTAssertEqual(server.answers.first?.answer, .text("check the logs"))
        XCTAssertEqual(ears.counts, [16000])
        let s = await worker.state
        XCTAssertEqual(s, .on)
    }

    func testAVoiceJobIsAnsweredWithAudioAndTheVoiceNamedIsIgnored() async throws {
        let server = FakeSpeechServer([.job(SpeechJob(id: "j1", kind: .tts(text: "All tests pass.", voice: "bm_george"))),
                                       .job(SpeechJob(id: "j2", kind: .tts(text: "Done.", voice: nil)))])
        let voice = FakeTextToSpeech()
        let lines = Locked<[String]>([])
        let worker = SpeechWorker(server: server, transcriber: CountingTranscriber(""), voice: voice,
                                  onJob: { l in lines.with { $0.append(l) } })
        await worker.step(); await worker.step()
        XCTAssertEqual(server.answers.map(\.id), ["j1", "j2"])
        guard case .audio(let a)? = server.answers.first?.answer else { return XCTFail("no audio: \(server.answers)") }
        XCTAssertEqual(String(decoding: a.prefix(4), as: UTF8.self), "RIFF")
        XCTAssertEqual(voice.asked, ["All tests pass.", "Done."], "the same voice whatever the job names")
        // one log line per job, its size and result, never its words
        XCTAssertEqual(lines.get().count, 2)
        XCTAssertTrue(lines.get()[0].hasPrefix("speech job: tts, 15 chars, "), lines.get()[0])
        XCTAssertTrue(lines.get()[0].contains(", ok, "))
        XCTAssertFalse(lines.get().joined().contains("tests pass"))
    }

    func testFailedJobsAreAnsweredWithTheReasonAndTheLoopGoesOn() async throws {
        let stereo = wav([Float](repeating: 0.1, count: 8000), rate: 44100, channels: 2)
        let server = FakeSpeechServer([
            .job(SpeechJob(id: "bad-clip", kind: .stt(wav: stereo))),
            .job(SpeechJob(id: "not-wav", kind: .stt(wav: Data("hello".utf8)))),
            .job(SpeechJob(id: "voice-fails", kind: .tts(text: "hi", voice: nil))),
            .job(SpeechJob(id: "no-words", kind: .tts(text: "  ", voice: nil))),
            .job(SpeechJob(id: "odd", kind: .unreadable("This Mac does not know the job kind \"x\"."))),
            .job(SpeechJob(id: "ears-fail", kind: .stt(wav: wav(tone(seconds: 1))))),
            .job(SpeechJob(id: "good", kind: .tts(text: "fine", voice: nil))),
        ])
        let voice = FakeTextToSpeech()
        voice.failFor = ["hi"]
        let ears = CountingTranscriber("", fail: true)
        let pauses = Pauses()
        let worker = SpeechWorker(server: server, transcriber: ears, voice: voice, sleep: { await pauses.add($0) })
        let loop = Task { await worker.run() }
        _ = await waitFor { server.answers.count == 7 }
        loop.cancel()
        let byId = Dictionary(server.answers.map { ($0.id, $0.answer) }, uniquingKeysWith: { a, _ in a })
        XCTAssertEqual(byId["bad-clip"], .error("The clip is not 16 kHz mono 16-bit WAV."))
        XCTAssertEqual(byId["not-wav"], .error("The clip is not a WAV file."))
        XCTAssertEqual(byId["voice-fails"], .error("The voice could not read that."))
        XCTAssertEqual(byId["no-words"], .error("There were no words to voice."))
        XCTAssertEqual(byId["odd"], .error("This Mac does not know the job kind \"x\"."))
        XCTAssertEqual(byId["ears-fail"], .error("The speech model is still loading."))
        guard case .audio? = byId["good"] else { return XCTFail("the job after the failures was not voiced") }
        let (answered, failed) = (await worker.answered, await worker.failed)
        XCTAssertGreaterThanOrEqual(answered, 7)
        XCTAssertEqual(failed, 6)
        let st = await worker.state
        XCTAssertEqual(st, .on)
    }

    // MARK: no server, refused key

    func testWithNoServerTheWorkerWaitsAndTriesAgain() async throws {
        let server = FakeSpeechServer([.fail(.unreachable), .fail(.unreachable), .job(SpeechJob(id: "j1", kind: .tts(text: "back", voice: nil)))])
        let states = StateLog()
        let pauses = Pauses()
        let worker = SpeechWorker(server: server, transcriber: CountingTranscriber(""), voice: FakeTextToSpeech(),
                                  sleep: { await pauses.add($0) }, onState: { states.add($0) })
        let loop = Task { await worker.run() }
        _ = await waitFor { server.answers.count == 1 }
        loop.cancel()
        let p = await pauses.all
        XCTAssertEqual(Array(p.prefix(2)), [12, 12])     // every 12 seconds, quietly
        XCTAssertEqual(server.asks >= 3, true)
        XCTAssertEqual(Array(states.all.prefix(2)), [.noServer, .on])   // one report per change, not per try
        XCTAssertEqual(SpeechWorker.State.noServer.words, "no server")
    }

    func testARefusedKeyIsReportedAndTriedLessOften() async throws {
        let server = FakeSpeechServer([.fail(.keyRefused), .fail(.keyRefused), .empty])
        let states = StateLog()
        let worker = SpeechWorker(server: server, transcriber: CountingTranscriber(""), voice: FakeTextToSpeech(), onState: { states.add($0) })
        let p1 = await worker.step(), p2 = await worker.step()
        XCTAssertEqual([p1, p2], [30, 30])
        let st = await worker.state
        XCTAssertEqual(st, .keyRefused)
        XCTAssertEqual(st.words, "key refused")
        _ = await worker.step(); _ = await worker.step()
        XCTAssertEqual(states.all, [.keyRefused, .on])
        XCTAssertEqual(server.waits, [0, 0, 0, 25])   // no waiting until the server has answered, then the long poll
        XCTAssertEqual(SpeechWorker.State.untrusted.words, "certificate refused")
    }

    func testTheRealTransportSaysWhatIsMissingAndWhenNothingAnswers() async throws {
        let root = try scratch()
        // no folder at all
        var w = SpeechWorker(server: HTTPSpeechServer(state: ServerStateFolder(folder: root.appendingPathComponent("absent"))),
                             transcriber: CountingTranscriber(""), voice: FakeTextToSpeech())
        var pause = await w.step()
        var st = await w.state
        XCTAssertEqual(pause, 12)
        XCTAssertEqual(st, .notSetUp("there is no server state folder"))
        XCTAssertEqual(st.words, "not set up (there is no server state folder)")
        // a key, no certificate
        let state = root.appendingPathComponent("state")
        try FileManager.default.createDirectory(at: state.appendingPathComponent("tls"), withIntermediateDirectories: true)
        try Data("sample-key\n".utf8).write(to: state.appendingPathComponent("psk"))
        w = SpeechWorker(server: HTTPSpeechServer(state: ServerStateFolder(folder: state)), transcriber: CountingTranscriber(""), voice: FakeTextToSpeech())
        _ = await w.step()
        st = await w.state
        XCTAssertEqual(st, .notSetUp("the server state folder has no certificate"))
        // a key and a certificate, and nothing on the port
        let made = try await LocalRunner().run(["/usr/bin/openssl", "req", "-x509", "-newkey", "rsa:2048", "-nodes", "-subj", "/CN=sample",
                                                "-days", "1", "-keyout", root.appendingPathComponent("ca.key").path,
                                                "-out", state.appendingPathComponent("tls/ca.crt").path])
        XCTAssertTrue(made.ok, made.errorText)
        let port = try freeLoopbackPort()
        try Data("\(port)\n".utf8).write(to: state.appendingPathComponent("port"))
        XCTAssertEqual(ServerStateFolder(folder: state).port, port)
        XCTAssertNotNil(try? ServerStateFolder(folder: state).authority())
        pause = await w.step()
        st = await w.state
        XCTAssertEqual(pause, 12)
        XCTAssertEqual(st, .noServer)
    }

    // MARK: one model for the talk key and the jobs

    func testTheTalkKeyGoesBeforeAWaitingJob() async throws {
        let model = HeldModel()
        let shared = SharedTranscriber(model)
        let first = Task { try await shared.forJobs.transcribe([Float](repeating: 0, count: 1)) }   // a job, running
        _ = await waitFor { await model.holding }
        let job = Task { try await shared.forJobs.transcribe([Float](repeating: 0, count: 2)) }     // another job, waiting
        _ = await waitFor { await shared.waiting.jobs == 1 }
        let person = Task { try await shared.forPerson.transcribe([Float](repeating: 0, count: 3)) } // the talk key
        _ = await waitFor { await shared.waiting.person == 1 }
        let ran = await model.order
        XCTAssertEqual(ran, [1])               // nothing runs beside the job that holds the model
        await model.release()
        _ = try await (first.value, job.value, person.value)
        let order = await model.order
        XCTAssertEqual(order, [1, 3, 2])       // the person's words before the waiting job
        let left = await shared.waiting
        XCTAssertEqual(left.person + left.jobs, 0)
    }

    // MARK: the pieces

    func testJobsAreReadFromTheServersAnswer() throws {
        XCTAssertNil(try SpeechJob.parse(Data(#"{"job":null}"#.utf8)))
        let clip = Data([1, 2, 3])
        XCTAssertEqual(try SpeechJob.parse(Data(#"{"job":{"id":"a","kind":"stt","wav":"\#(clip.base64EncodedString())"}}"#.utf8)),
                       SpeechJob(id: "a", kind: .stt(wav: clip)))
        XCTAssertEqual(try SpeechJob.parse(Data(#"{"job":{"id":"b","kind":"tts","text":"hi","voice":"am_echo"}}"#.utf8)),
                       SpeechJob(id: "b", kind: .tts(text: "hi", voice: "am_echo")))
        XCTAssertEqual(try SpeechJob.parse(Data(#"{"job":{"id":"c","kind":"stt"}}"#.utf8)),
                       SpeechJob(id: "c", kind: .unreadable("The job had no clip in it.")))
        XCTAssertEqual(try SpeechJob.parse(Data(#"{"job":{"id":"d","kind":"music"}}"#.utf8)),
                       SpeechJob(id: "d", kind: .unreadable("This Mac does not know the job kind \"music\".")))
        XCTAssertThrowsError(try SpeechJob.parse(Data(#"{"job":{"kind":"tts"}}"#.utf8)))
        XCTAssertThrowsError(try SpeechJob.parse(Data("<html>".utf8)))
    }

    func testAnswersAreTheBodiesTheServerReads() throws {
        func obj(_ a: SpeechAnswer) throws -> [String: String] {
            try JSONSerialization.jsonObject(with: a.body(id: "x")) as! [String: String]
        }
        XCTAssertEqual(try obj(.text("hello")), ["id": "x", "text": "hello"])
        XCTAssertEqual(try obj(.audio(Data("RIFF".utf8))), ["id": "x", "audio": "UklGRg=="])
        XCTAssertEqual(try obj(.error("No voice is on this Mac.")), ["id": "x", "error": "No voice is on this Mac."])
    }

    func testAFailedJobIsLoggedWithItsReason() {
        let line = SpeechWorker.logLine(SpeechJob(id: "a", kind: .stt(wav: wav(tone(seconds: 2)))), .error("The clip is not a WAV file."),
                                        seconds: 0.3)
        XCTAssertEqual(line, "speech job: stt, 2.0 s of sound, 0.3 s, failed: The clip is not a WAV file.")
    }

    func testClipsAreReadAsSixteenKilohertzMono() throws {
        let s: [Float] = [0, 0.5, -0.5, 0.25]
        let back = try SpeechClip.samples(wav(s))
        XCTAssertEqual(back.count, 4)
        for (a, b) in zip(back, s) { XCTAssertEqual(a, b, accuracy: 0.001) }
        XCTAssertThrowsError(try SpeechClip.samples(wav(s, rate: 24000)))
    }

    func testTheStateFolderIsTheArgumentThenTheSettingThenTheServersDefault() {
        XCTAssertEqual(ServerStateFolder.resolve(argument: "/tmp/a", setting: "/tmp/b").folder.path, "/tmp/a")
        XCTAssertEqual(ServerStateFolder.resolve(argument: nil, setting: "/tmp/b").folder.path, "/tmp/b")
        XCTAssertEqual(ServerStateFolder.resolve(argument: nil, setting: "~/x").folder.path, NSHomeDirectory() + "/x")
        XCTAssertEqual(ServerStateFolder.resolve(argument: "relative", setting: nil).folder, ServerStateFolder.standard)
        XCTAssertTrue(ServerStateFolder.standard.path.hasSuffix("/.local/state/herdr-voice"))
        XCTAssertEqual(ServerStateFolder(folder: URL(fileURLWithPath: "/nonexistent-folder")).port, 8443)
    }

    func testTheCommandLine() {
        XCTAssertEqual(HelperCommandLine.parse([]), .app)
        XCTAssertEqual(HelperCommandLine.parse(["-NSDocumentRevisionsDebugMode", "YES"]), .app)
        XCTAssertEqual(HelperCommandLine.parse(["--speech-worker"]), .speechWorker(serverState: nil))
        XCTAssertEqual(HelperCommandLine.parse(["--speech-worker", "--server-state", "/s"]), .speechWorker(serverState: "/s"))
        XCTAssertEqual(HelperCommandLine.parse(["--server-state", "/s", "--speech-worker"]), .speechWorker(serverState: "/s"))
        guard case .wrong = HelperCommandLine.parse(["--speech-worker", "--server-state"]) else { return XCTFail() }
        guard case .wrong = HelperCommandLine.parse(["--speech-worker", "--talk"]) else { return XCTFail() }
    }

    func testTheIndicatorPicturesCommandLine() {
        XCTAssertEqual(HelperCommandLine.parse(["--indicator-pictures", "/p"]), .indicatorPictures(folder: "/p"))
        XCTAssertEqual(HelperCommandLine.parse(["--indicator-pictures", "pictures"]), .indicatorPictures(folder: "pictures"))
        for wrong in [["--indicator-pictures"], ["--indicator-pictures", "--speech-worker"], ["--indicator-pictures", ""],
                      ["--indicator-pictures", "/p", "--speech-worker"], ["--speech-worker", "--indicator-pictures", "/p"],
                      ["--indicator-pictures", "/p", "extra"], ["-NSDocumentRevisionsDebugMode", "YES", "--indicator-pictures", "/p"]] {
            guard case .wrong(let why) = HelperCommandLine.parse(wrong) else { return XCTFail("\(wrong) was taken") }
            XCTAssertTrue(why.hasSuffix(HelperCommandLine.usage), why)
        }
    }

    // MARK: helpers

    func scratch() throws -> URL {
        let root = TestBed.cacheRoot.appendingPathComponent("worker-" + UUID().uuidString.lowercased(), isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    /// A loopback port nothing listens on: bound once by the system's choice, then closed.
    func freeLoopbackPort() throws -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var a = sockaddr_in()
        a.sin_family = sa_family_t(AF_INET); a.sin_port = 0; a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) { p in
            p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, len) == 0 && getsockname(fd, $0, &len) == 0 }
        }
        guard ok else { throw CommandError("no free port") }
        return Int(UInt16(bigEndian: a.sin_port))
    }
}

/// A 16-bit PCM WAV of `samples`.
func wav(_ samples: [Float], rate: Int = 16000, channels: Int = 1) -> Data {
    var d = Data()
    func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
    func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
    d.append(Data("RIFF".utf8)); u32(36 + samples.count * 2); d.append(Data("WAVEfmt ".utf8))
    u32(16); u16(1); u16(channels); u32(rate); u32(rate * channels * 2); u16(channels * 2); u16(16)
    d.append(Data("data".utf8)); u32(samples.count * 2)
    for s in samples { u16(Int(UInt16(bitPattern: Int16(max(-32768, min(32767, (s * 32767).rounded())))))) }
    return d
}

/// Waits (up to 5 s) until `ok` holds.
@discardableResult
func waitFor(_ ok: @escaping () async -> Bool) async -> Bool {
    for _ in 0..<500 {
        if await ok() { return true }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return false
}

/// A server that hands out what the test lines up, then no job (after a short wait), and remembers the answers.
final class FakeSpeechServer: SpeechServer, @unchecked Sendable {
    enum Reply { case job(SpeechJob), empty, fail(SpeechServerError) }
    private let replies: Locked<[Reply]>
    private let _answers = Locked<[(id: String, answer: SpeechAnswer)]>([])
    private let _asks = Locked(0)
    private let _waits = Locked<[Int]>([])
    init(_ r: [Reply]) { replies = Locked(r) }
    /// The `wait` of every ask.
    var waits: [Int] { _waits.get() }

    var answers: [(id: String, answer: SpeechAnswer)] { _answers.get() }
    var asks: Int { _asks.get() }

    func next(wait: Int) async throws -> SpeechJob? {
        _asks.with { $0 += 1 }
        _waits.with { $0.append(wait) }
        let r: Reply? = replies.with { $0.isEmpty ? nil : $0.removeFirst() }
        switch r {
        case .job(let j): return j
        case .fail(let e): throw e
        case .empty, nil: try? await Task.sleep(nanoseconds: 20_000_000); return nil
        }
    }
    func done(id: String, _ answer: SpeechAnswer) async throws {
        _answers.with { $0.append((id, answer)) }
    }
}

/// Words to "sound": a WAV-shaped file. `failFor` holds texts it cannot read.
final class FakeTextToSpeech: TextToSpeech, @unchecked Sendable {
    private let _asked = Locked<[String]>([])
    var failFor: Set<String> = []
    var asked: [String] { _asked.get() }
    func wav(_ text: String) async throws -> Data {
        _asked.with { $0.append(text) }
        if failFor.contains(text) { throw CommandError("The voice could not read that") }
        return HerdrVoiceHelperKitTests.wav([Float](repeating: 0.1, count: 2400), rate: 24000)
    }
}

/// A transcriber that remembers how many samples it was given.
final class CountingTranscriber: Transcriber, @unchecked Sendable {
    private let _counts = Locked<[Int]>([])
    let text: String, fail: Bool
    init(_ t: String, fail: Bool = false) { text = t; self.fail = fail }
    var counts: [Int] { _counts.get() }
    func transcribe(_ samples: [Float]) async throws -> String {
        _counts.with { $0.append(samples.count) }
        if fail { throw CommandError("The speech model is still loading") }
        return text
    }
}

/// A model whose first call holds on until the test lets it go; it records the order calls ran in (by sample count).
actor HeldModel: Transcriber {
    private(set) var order: [Int] = []
    private var hold: CheckedContinuation<Void, Never>?
    private var held = false
    var holding: Bool { hold != nil }
    func transcribe(_ samples: [Float]) async throws -> String {
        order.append(samples.count)
        if !held { held = true; await withCheckedContinuation { hold = $0 } }
        return "\(samples.count)"
    }
    func release() { hold?.resume(); hold = nil }
}

actor Pauses {
    private(set) var all: [Double] = []
    func add(_ s: Double) { all.append(s); }
}

final class StateLog: @unchecked Sendable {
    private let _all = Locked<[SpeechWorker.State]>([])
    func add(_ s: SpeechWorker.State) { _all.with { $0.append(s) } }
    var all: [SpeechWorker.State] { _all.get() }
}

/// A tone at speech level, 16 kHz.
func tone(seconds: Double) -> [Float] {
    (0..<Int(seconds * 16000)).map { 0.1 * sinf(Float($0) * 2 * .pi * 200 / 16000) }
}
