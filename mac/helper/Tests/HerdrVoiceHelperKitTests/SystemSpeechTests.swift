import Foundation
@testable import HerdrVoiceHelperKit
import XCTest

/// An AIFF file as `say -o` writes one: big-endian 16-bit (or `sowt`, little-endian, in AIFF-C).
func aiff(_ frames: [[Int16]], rate: Double = 22050, aifc: String? = nil) -> Data {
    var d = Data()
    func text(_ s: String) { d.append(contentsOf: Array(s.utf8)) }
    func u32(_ v: Int) { withUnsafeBytes(of: UInt32(v).bigEndian) { d.append(contentsOf: $0) } }
    func u16(_ v: Int) { withUnsafeBytes(of: UInt16(v).bigEndian) { d.append(contentsOf: $0) } }
    let channels = frames.first?.count ?? 1
    var body = Data()
    for f in frames { for s in f { withUnsafeBytes(of: aifc == "sowt" ? s.littleEndian : s.bigEndian) { body.append(contentsOf: $0) } } }
    var comm = Data()
    func c16(_ v: Int) { withUnsafeBytes(of: UInt16(v).bigEndian) { comm.append(contentsOf: $0) } }
    func c32(_ v: Int) { withUnsafeBytes(of: UInt32(v).bigEndian) { comm.append(contentsOf: $0) } }
    c16(channels); c32(frames.count); c16(16)
    // the rate as an 80-bit extended number
    let e = Int(log2(rate)), mantissa = UInt64(rate / pow(2, Double(e - 63)))
    c16(16383 + e); withUnsafeBytes(of: mantissa.bigEndian) { comm.append(contentsOf: $0) }
    if let aifc { comm.append(contentsOf: Array(aifc.utf8)); comm.append(contentsOf: [0, 0]) }
    let total = 4 + 8 + comm.count + 8 + 8 + body.count
    text("FORM"); u32(total); text(aifc == nil ? "AIFF" : "AIFC")
    text("COMM"); u32(comm.count); d.append(comm)
    text("SSND"); u32(8 + body.count); u32(0); u32(0); d.append(body)
    return d
}

/// The fields of a WAV the helper writes.
struct WavHeader {
    var format = 0, channels = 0, rate = 0, bits = 0, dataBytes = 0
    init?(_ d: Data) {
        let b = [UInt8](d)
        guard b.count >= 44, String(decoding: b[0..<4], as: UTF8.self) == "RIFF", String(decoding: b[8..<12], as: UTF8.self) == "WAVE"
        else { return nil }
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        format = u16(20); channels = u16(22); rate = u32(24); bits = u16(34); dataBytes = u32(40)
    }
}

/// A `say` that writes a canned file to the path after `-o`, or fails the way a test asks; it notes how many run at once.
final class FakeSay: CommandRunner, @unchecked Sendable {
    enum Way { case writes(Data), status(Int32), slow, nothing }
    let way: Way
    let delay: Double
    private let state = Locked((running: 0, most: 0, calls: [[String]](), inputs: [String]()))
    init(_ way: Way, delay: Double = 0) { self.way = way; self.delay = delay }
    var most: Int { state.get().most }
    var calls: [[String]] { state.get().calls }
    var inputs: [String] { state.get().inputs }

    func run(_ argv: [String], input: Data?, timeout: Double) async throws -> CommandResult {
        state.with { s in
            s.running += 1; s.most = max(s.most, s.running); s.calls.append(argv)
            s.inputs.append(String(decoding: input ?? Data(), as: UTF8.self))
        }
        defer { state.with { $0.running -= 1 } }
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1e9)) }
        guard let i = argv.firstIndex(of: "-o"), i + 1 < argv.count else { return CommandResult(code: 2) }
        switch way {
        case .writes(let data): try data.write(to: URL(fileURLWithPath: argv[i + 1])); return CommandResult(code: 0)
        case .status(let c): return CommandResult(code: c)
        case .slow: return CommandResult(code: nil, timedOut: true)
        case .nothing: return CommandResult(code: 0)
        }
    }
}

final class SystemSpeechTests: XCTestCase {
    func testAnAiffBecomesASixteenBitMonoWavAtItsOwnRate() throws {
        let w = try AIFF.wav(aiff([[0], [1000], [-1000], [32767]], rate: 22050))
        let h = try XCTUnwrap(WavHeader(w))
        XCTAssertEqual([h.format, h.channels, h.rate, h.bits, h.dataBytes], [1, 1, 22050, 16, 8])
        XCTAssertEqual(try SpeechClip.samples(SpeechClip.wav([0, 16384], rate: 16000)).last ?? 0, 0.5, accuracy: 0.001)
        let back = [UInt8](w)[44...]
        XCTAssertEqual(Array(back), [0, 0, 0xE8, 0x03, 0x18, 0xFC, 0xFF, 0x7F], "little-endian samples")
        // two channels are mixed down; AIFF-C, both byte orders
        let stereo = try XCTUnwrap(WavHeader(try AIFF.wav(aiff([[100, 300], [0, 0]], rate: 44100))))
        XCTAssertEqual([stereo.channels, stereo.rate, stereo.dataBytes], [1, 44100, 4])
        XCTAssertEqual([UInt8](try AIFF.wav(aiff([[100, 300]])))[44...].first, 200)
        XCTAssertEqual(try WavHeader(AIFF.wav(aiff([[5]], rate: 24000, aifc: "sowt")))?.rate, 24000)
        XCTAssertEqual([UInt8](try AIFF.wav(aiff([[5]], aifc: "sowt")))[44...].first, 5)
        XCTAssertEqual([UInt8](try AIFF.wav(aiff([[5]], aifc: "NONE")))[44...].first, 5)
        XCTAssertEqual([UInt8](try AIFF.wav(aiff([[5]], aifc: "twos")))[44...].first, 5, "what say writes")
    }

    func testFilesThatAreNotUsableSayWhy() {
        XCTAssertThrowsError(try AIFF.wav(Data("RIFF....WAVE".utf8))) { XCTAssertEqual(($0 as? SpeechFileError)?.why, "The system voice's file is not AIFF.") }
        XCTAssertThrowsError(try AIFF.wav(aiff([]))) { XCTAssertEqual(($0 as? SpeechFileError)?.why, "The system voice made no sound.") }
        XCTAssertThrowsError(try AIFF.wav(aiff([[1]], aifc: "ima4")))
    }

    func testAVoiceJobGoesToSayWithTheWordsOnItsInputAndTheFileIsGone() async throws {
        let bed = try TestBed()
        let say = FakeSay(.writes(aiff([[1], [2], [3]])))
        let speech = SystemSpeech(runner: say, folder: bed.root)
        let w = try await speech.wav("-v Zarvox all done")
        XCTAssertEqual(WavHeader(w)?.dataBytes, 6)
        let argv = try XCTUnwrap(say.calls.first)
        XCTAssertEqual(argv.count, 3)
        XCTAssertEqual(Array(argv.prefix(2)), ["/usr/bin/say", "-o"])
        XCTAssertTrue(argv[2].hasPrefix(bed.root.path + "/herdr-voice-speech-") && argv[2].hasSuffix(".aiff"))
        XCTAssertEqual(say.inputs, ["-v Zarvox all done"], "the words go on standard input, never as arguments")
        XCTAssertFalse(FileManager.default.fileExists(atPath: argv[2]), "the sound file is deleted")
    }

    func testFailuresAreAnsweredInWords() async throws {
        let bed = try TestBed()
        let cases: [(FakeSay.Way, String)] = [
            (.status(1), "The system voice failed (status 1)."),
            (.slow, "The system voice took longer than 25 seconds."),
            (.nothing, "The system voice wrote nothing."),
            (.writes(Data("junk".utf8)), "The system voice's file is not AIFF."),
        ]
        for (way, why) in cases {
            do {
                _ = try await SystemSpeech(runner: FakeSay(way), folder: bed.root).wav("hello")
                XCTFail("\(way) gave sound")
            } catch { XCTAssertEqual(error.localizedDescription, why) }
        }
        // and through the worker, as the server sees it
        let server = FakeSpeechServer([.job(SpeechJob(id: "j", kind: .tts(text: "hello", voice: "am_echo")))])
        let worker = SpeechWorker(server: server, transcriber: CountingTranscriber(""), voice: SystemSpeech(runner: FakeSay(.status(1)), folder: bed.root))
        await worker.step()
        XCTAssertEqual(server.answers.first?.answer, .error("The system voice failed (status 1)."))
    }

    func testOneJobAtATime() async throws {
        let bed = try TestBed()
        let say = FakeSay(.writes(aiff([[1]])), delay: 0.1)
        let speech = SystemSpeech(runner: say, folder: bed.root)
        async let a = speech.wav("one")
        async let b = speech.wav("two")
        async let c = speech.wav("three")
        _ = try await (a, b, c)
        XCTAssertEqual(say.calls.count, 3)
        XCTAssertEqual(say.most, 1, "never two at once")
    }

    /// The real `say`, writing to a file only (nothing is played): the WAV that comes back is the one the clients get.
    func testTheRealSystemVoiceWritesAWavSilently() async throws {
        guard FileManager.default.isExecutableFile(atPath: "/usr/bin/say") else { throw XCTSkip("no /usr/bin/say") }
        let bed = try TestBed()
        let w = try await SystemSpeech(folder: bed.root).wav("The build is done.")
        let h = try XCTUnwrap(WavHeader(w))
        XCTAssertEqual([h.format, h.channels, h.bits], [1, 1, 16])
        XCTAssertGreaterThan(h.rate, 0)
        XCTAssertGreaterThan(h.dataBytes, 0)
        XCTAssertEqual(h.dataBytes + 44, w.count)
        print("system voice WAV: \(h.rate) Hz, \(h.channels) channel, \(h.bits)-bit, \(h.dataBytes) bytes of sound")
        let left = (try? FileManager.default.contentsOfDirectory(atPath: bed.root.path)) ?? []
        XCTAssertFalse(left.contains { $0.hasPrefix("herdr-voice-speech-") }, "no sound file is left behind")
    }
}
