// The calls to a herdr-voice server, against a real one: the server of this repository, started beside the test bed
// (android/tools/testbed-server.sh), with the bed's fake agents behind it. The same cases as the Android client's
// ServerBedTests. Nothing here touches the real server or the real account's herdr-core.
import Foundation
import XCTest
@testable import HerdrVoiceCore

enum ServerBed {
    private static func run(_ args: [String]) -> [String: String] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        p.environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin", "HOME": NSHomeDirectory()]
        try! p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        precondition(p.terminationStatus == 0, "\(args.last ?? "") failed: \(String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))")
        var kv: [String: String] = [:]
        for l in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if let i = l.firstIndex(of: "=") { kv[String(l[..<i])] = String(l[l.index(after: i)...]) }
        }
        return kv
    }

    static let facts: [String: String] = {
        _ = TestBed.info
        _ = run([TestBed.scripts.appendingPathComponent("seed.sh").path])
        let script = TestBed.repoRoot.deletingLastPathComponent().appendingPathComponent("android/tools/testbed-server.sh")
        return run([script.path, "start"])
    }()

    static var server: String { "https://127.0.0.1:\(facts["PORT"]!)" }
    static var state: URL { URL(fileURLWithPath: facts["STATE"]!) }
    /// What a paired device holds, read from the test server's own files (a throwaway key in the cache folder).
    static var paired: PairedServer {
        PairedServer(server: server,
                     key: (try! String(contentsOf: state.appendingPathComponent("psk"), encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines),
                     caPem: try! String(contentsOf: state.appendingPathComponent("tls/ca.crt"), encoding: .utf8))
    }

    static func api(_ device: String = "test-\(UInt32.random(in: 0..<1_000_000))") -> VoiceServerAPI {
        try! VoiceServerAPI(paired, deviceId: device, deviceName: "Test \(device)")
    }

    static func object(_ d: Data) -> [String: Any] { ((try? JSONSerialization.jsonObject(with: d)) as? [String: Any]) ?? [:] }

    /// A pairing link, asked for the way the person's computer asks: from the server's machine, with the key.
    static func pairingLink() async throws -> String {
        object(try await api().call("POST", "/api/pair-code", body: Data()))["url"] as! String
    }

    /// Plays the person at the server's computer: waits for the first pairing request and answers it. Returns the name
    /// the device gave, once the answer is given.
    static func answerNextPairing(allow: Bool) -> Task<String, Error> {
        Task {
            let me = api()
            let end = Date().addingTimeInterval(20)
            while Date() < end {
                let list = object(try await me.call("GET", "/api/pair-requests"))["requests"] as? [[String: Any]] ?? []
                if let first = list.first {
                    let body = try JSONSerialization.data(withJSONObject: ["request": first["id"] as! String, "allow": allow])
                    _ = try await me.call("POST", "/api/pair-requests/answer", body: body, contentType: "application/json")
                    return first["name"] as! String
                }
                try await Task.sleep(nanoseconds: 100_000_000)
            }
            throw VoiceServerError.said("no pairing request came")
        }
    }
}

private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var on = false
    func set() { lock.withLock { on = true } }
    var value: Bool { lock.withLock { on } }
}

final class VoiceServerBedTests: XCTestCase {
    func session(_ api: VoiceServerAPI, _ name: String) async throws -> ServerSession {
        let list = try await api.sessions()
        guard let s = list.sessions.first(where: { $0.name == name }) else { throw VoiceServerError.said("no session called \(name)") }
        return s
    }

    func eventually(_ what: String, seconds: Double = 20, _ check: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if try await check() { return }
            try await Task.sleep(nanoseconds: 200_000_000)
        }
        XCTFail("never happened: \(what)")
    }

    /// Reads the device's stream until an item passes, and returns it. Without the server's voice unless asked.
    func awaitItem(_ api: VoiceServerAPI, from: Int64, audio: Bool = false, seconds: Double = 25,
                   _ want: (ServerStreamItem) -> Bool) async throws -> ServerStreamItem {
        var after = from
        var seen: [String] = []
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            let r = try await api.stream(after: after, waitSeconds: 3, audio: audio)
            if let hit = r.items.first(where: want) { return hit }
            seen += r.items.map { "\($0.kind) \($0.address) \($0.text)" }
            after = r.last
        }
        throw VoiceServerError.said("the stream never carried it; it carried: \(seen)")
    }

    func expectError(_ body: () async throws -> Void) async -> VoiceServerError? {
        do { try await body(); return nil } catch let e as VoiceServerError { return e } catch { return nil }
    }

    func testAPairingLinkIsTradedForTheKeyOnce() async throws {
        let link = try await ServerBed.pairingLink()
        XCTAssertTrue(ServerPairing.isLink(link), link)
        let person = ServerBed.answerNextPairing(allow: true)
        let waited = Flag()
        let got = try await ServerPairing.pair(link) { waited.set() }
        XCTAssertTrue(waited.value, "the screen is told it waits")
        let name = try await person.value
        XCTAssertEqual(name, "iPhone")
        XCTAssertEqual(got.server, ServerBed.server)
        XCTAssertFalse(got.key.isEmpty)
        XCTAssertNotEqual(got.key, ServerBed.paired.key, "the device gets a key of its own, not the shared one")
        XCTAssertEqual(got.caPem.trimmingCharacters(in: .whitespacesAndNewlines),
                       ServerBed.paired.caPem.trimmingCharacters(in: .whitespacesAndNewlines))
        // What pairing gave is enough to call the server.
        let list = try await VoiceServerAPI(got, deviceId: "paired-device", deviceName: "Paired").sessions()
        XCTAssertFalse(list.sessions.isEmpty)
        let again = await expectError { _ = try await ServerPairing.pair(link) }
        XCTAssertEqual(again, .said("That code has expired or was used. Show a new one."))
        let notALink = await expectError { _ = try await ServerPairing.pair("https://example.invalid/") }
        XCTAssertEqual(notALink, .said("That is not a herdr-voice pairing link."))
    }

    func testAPairingTheMacRefusesIsToldInWords() async throws {
        let person = ServerBed.answerNextPairing(allow: false)
        let link = try await ServerBed.pairingLink()
        let e = await expectError { _ = try await ServerPairing.pair(link, deviceName: "Handheld") }
        XCTAssertEqual(e, .said("The pairing was refused on the Mac."))
        let name = try await person.value
        XCTAssertEqual(name, "Handheld")
    }

    func testAPairingRequestThatIsGoneIsToldAsExpired() async throws {
        let e = await expectError {
            _ = try await ServerBed.api().call("POST", "/api/pair/wait", body: Data(#"{"request":"no-such-request"}"#.utf8), contentType: "application/json")
        }
        XCTAssertEqual(e, .said("That pairing request has expired. Scan a new code."))
    }

    func testAWrongKeyAndAnotherAuthorityAreToldApart() async throws {
        let p = ServerBed.paired
        let bad = await expectError {
            _ = try await VoiceServerAPI(PairedServer(server: p.server, key: "not-the-key", caPem: p.caPem), deviceId: "x", deviceName: "X").sessions()
        }
        XCTAssertEqual(bad, .badKey(VoiceServerError.notPaired))
        let other = await expectError {
            _ = try await VoiceServerAPI(PairedServer(server: p.server, key: p.key, caPem: otherAuthority), deviceId: "x", deviceName: "X").sessions()
        }
        XCTAssertEqual(other, .certificate)
        let gone = await expectError {
            _ = try await VoiceServerAPI(PairedServer(server: "https://127.0.0.1:9", key: p.key, caPem: p.caPem), deviceId: "x", deviceName: "X").sessions()
        }
        XCTAssertEqual(gone, .unreachable)
    }

    func testSessionsAreListedAndAThreadsRecordIsRead() async throws {
        let api = ServerBed.api()
        let list = try await api.sessions()
        let names = Set(list.sessions.compactMap(\.name))
        XCTAssertTrue(names.isSuperset(of: ["api-refactor", "docs-review", "release-notes"]), "\(names)")
        XCTAssertEqual(list.device, api.deviceId)
        let s = try await session(api, "docs-review")
        XCTAssertEqual(s.displayName, "docs-review")
        XCTAssertEqual(s.app, "claude-code")
        let h = try await api.history(s.address)
        XCTAssertTrue(h.items.contains { $0.who == "agent" && $0.text.hasPrefix("I read all twelve pages.") }, "\(h.items)")
        let e = await expectError { _ = try await api.history("nosuchmachine/t1") }
        if case .said = e {} else { XCTFail("expected a refusal in words, got \(String(describing: e))") }
    }

    func testATypedMessageIsAnsweredOnTheStreamAndReadHere() async throws {
        let api = ServerBed.api()
        let s = try await session(api, "api-refactor")
        _ = try await api.history(s.address)
        let from = try await api.stream(after: -1, waitSeconds: 0, audio: false).last
        let words = "typed by the test \(Int.random(in: 0..<100_000))"
        let sent = try await api.say(s.address, text: words, spoken: false)
        XCTAssertNil(sent.error)
        XCTAssertEqual(sent.heard, words)
        let item = try await awaitItem(api, from: from) { $0.address == s.address && $0.who == "agent" && $0.text.contains(words) }
        XCTAssertEqual(item.kind, "progress")
        XCTAssertTrue(item.play, "this device talked to the thread last, so it reads the reply")
        XCTAssertTrue(item.say.contains(words))
        XCTAssertNil(item.audio, "no voice was asked for")
        let h = try await api.history(s.address)
        let mine = h.items.last { $0.who == "me" }
        XCTAssertEqual(mine?.text, words)
        XCTAssertEqual(mine?.device, api.deviceId)
        XCTAssertTrue(h.speaker.mine)
    }

    func testLeavingTellsTheServerAndEndsACallThatWaits() async throws {
        let api = ServerBed.api()
        let at = try await api.stream(after: -1, waitSeconds: 0).last
        let began = Date()
        let waiting = Task { () -> TimeInterval in
            _ = try? await api.stream(after: at, waitSeconds: 25)
            return Date().timeIntervalSince(began)
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let told = await api.leave()
        XCTAssertTrue(told, "the server knows the call")
        let waited = await waiting.value
        XCTAssertLessThan(waited, 5, "the waiting call ended after \(waited) s")
        let after = await expectError { _ = try await api.sessions() }
        XCTAssertEqual(after, .unreachable)
        let second = await api.leave()
        XCTAssertFalse(second, "a second leaving does nothing")
    }

    func testAPermissionRequestIsShownAndAnswered() async throws {
        let api = ServerBed.api()
        let s = try await session(api, "release-notes")
        _ = try await api.history(s.address)
        let from = try await api.stream(after: -1, waitSeconds: 0, audio: false).last
        let sent = try await api.say(s.address, text: "ask permission", spoken: false)
        XCTAssertNil(sent.error)
        var screen = try await api.screen(s.address)
        try await eventually("the agent asks") { screen = try await api.screen(s.address); return screen.blocked }
        let ask = try XCTUnwrap(screen.ask)
        XCTAssertTrue(ask.permission && ask.can, "\(ask)")
        XCTAssertTrue(ask.shown.contains("Bash: ls"), ask.shown)
        let status = try await session(api, "release-notes").status
        XCTAssertEqual(status, "blocked")
        // An Allow that names another request presses nothing.
        let wrong = try await api.answer(s.address, allow: true, what: "approve Bash: rm -rf /")
        XCTAssertTrue(!wrong.answered && wrong.changed, "\(wrong)")
        let right = try await api.answer(s.address, allow: true, what: ask.what)
        XCTAssertTrue(right.answered, "\(right)")
        _ = try await awaitItem(api, from: from) { $0.address == s.address && $0.text == "allowed" }
    }

    func testStoppingAnIdleAgentSaysSoAndThePinIsSetAndReleased() async throws {
        let api = ServerBed.api()
        let s = try await session(api, "docs-review")
        let stop = try await api.stop(s.address)
        XCTAssertTrue(!stop.stopped && !(stop.error ?? "").isEmpty, "\(stop)")
        let on = try await api.pin(true)
        XCTAssertTrue(on.mine)
        let listed = try await api.sessions().pin
        XCTAssertTrue(listed.mine)
        let off = try await api.pin(false)
        XCTAssertFalse(off.mine)
        let after = try await api.sessions().pin
        XCTAssertNil(after.device)
    }

    func testSpeechIsDoneByTheServersWorker() async throws {
        let api = ServerBed.api()
        let s = try await session(api, "docs-review")
        _ = try await api.history(s.address)
        // A stand-in for the speech worker on the server's machine: it hears the same words in every clip and answers a
        // request for a voice with a short tone.
        let tone = ServerWav.encode((0..<2205).map { Float(0.3 * sin(Double($0) * 0.2)) }, rate: 22050)
        let worker = Task {
            let w = ServerBed.api("speech-worker")
            while !Task.isCancelled {
                guard let d = try? await w.call("GET", "/api/speech/next?wait=1"),
                      let job = ServerBed.object(d)["job"] as? [String: Any], let id = job["id"] as? String else { continue }
                var done: [String: Any] = ["id": id]
                if (job["kind"] as? String) == "stt" { done["text"] = "testing one two three" } else { done["audio"] = tone.base64EncodedString() }
                _ = try? await w.call("POST", "/api/speech/done", body: try JSONSerialization.data(withJSONObject: done), contentType: "application/json")
            }
        }
        defer { worker.cancel() }
        let talk = ServerWav.encode((0..<16000).map { Float(0.4 * sin(Double($0) * 0.05)) })
        // The server knows of the worker from its first request for work, a moment after it starts.
        var heard = try await api.hear(talk, address: s.address)
        try await eventually("the worker is known to the server", seconds: 10) {
            if heard.error == nil { return true }
            heard = try await api.hear(talk, address: s.address)
            return false
        }
        XCTAssertEqual(heard, ServerHeard(heard: "testing one two three"))
        let quiet = try await api.hear(ServerWav.encode([Float](repeating: 0, count: 16000)), address: s.address)
        XCTAssertEqual(quiet.dropped, "nearSilent")
        XCTAssertFalse((quiet.error ?? "").isEmpty)
        // The words as heard are sent as spoken, and the reply comes with the server's voice.
        let from = try await api.stream(after: -1, waitSeconds: 0).last
        let sent = try await api.say(s.address, text: "testing one two three", spoken: true)
        XCTAssertNil(sent.error)
        let item = try await awaitItem(api, from: from, audio: true) {
            $0.address == s.address && $0.who == "agent" && $0.text.contains("testing one two three")
        }
        XCTAssertTrue(item.play)
        let voice = try XCTUnwrap(ServerWav.decode(try XCTUnwrap(Data(base64Encoded: try XCTUnwrap(item.audio)))))
        XCTAssertEqual(voice.rate, 22050)
        XCTAssertEqual(voice.samples.count, 2205)
    }
}

/// Logic only, no server.
final class VoiceServerLogicTests: XCTestCase {
    func testAClipSurvivesBeingWrittenAndRead() throws {
        let samples = (0..<100).map { Float($0) / 200 - 0.25 }
        let back = try XCTUnwrap(ServerWav.decode(ServerWav.encode(samples, rate: 16000)))
        XCTAssertEqual(back.rate, 16000)
        XCTAssertEqual(back.channels, 1)
        XCTAssertEqual(back.samples.count, 100)
        XCTAssertTrue(zip(samples, back.samples).allSatisfy { abs($0 - $1) < 0.001 })
        XCTAssertNil(ServerWav.decode(Data("not a wav file at all, only some text that is long enough".utf8)))
    }

    func testAPairingLinkIsRecognised() {
        let p = ServerPairing.parse("  https://192.168.240.11:18443/#pair=abcDEF12_-  ")
        XCTAssertEqual(p?.host, "192.168.240.11")
        XCTAssertEqual(p?.port, 18443)
        XCTAssertEqual(p?.code, "abcDEF12_-")
        XCTAssertTrue(ServerPairing.isLink("https://mac.local:18443#pair=abcdefgh"))
        XCTAssertFalse(ServerPairing.isLink("http://192.168.240.11:18443/#pair=abcdefgh"))
        XCTAssertFalse(ServerPairing.isLink("https://192.168.240.11:18443/#pair=short"))
        XCTAssertFalse(ServerPairing.isLink("https://192.168.240.11:65535/#pair=abcdefgh"))
        XCTAssertFalse(ServerPairing.isLink("https://192.168.240.11/#pair=abcdefgh"))
    }

    func testFieldsTheServerLeavesOutTakeTheirDefaults() throws {
        let s = try JSONDecoder().decode(ServerSession.self, from: Data(#"{"address":"t3","folder":"","name":" ","title":"Fixing"}"#.utf8))
        XCTAssertEqual(s.displayName, "Fixing")
        XCTAssertEqual(s.unheard, 0)
        let i = try JSONDecoder().decode(ServerStreamItem.self, from: Data(#"{"id":4,"text":"hi","play":true,"extra":1}"#.utf8))
        XCTAssertEqual(i.who, "agent")
        XCTAssertTrue(i.play)
        XCTAssertNil(i.audio)
    }
}

/// A certificate made for the Android tests and for nothing else (its key was thrown away): an authority the server's
/// certificate is not from.
private let otherAuthority = """
-----BEGIN CERTIFICATE-----
MIICujCCAaICCQDo31uNYCIp3TANBgkqhkiG9w0BAQsFADAfMR0wGwYDVQQDDBRz
b21lIG90aGVyIGF1dGhvcml0eTAeFw0yNjEyMDIyMzUyNDZaFw0zNjExMjkyMzUy
NDZaMB8xHTAbBgNVBAMMFHNvbWUgb3RoZXIgYXV0aG9yaXR5MIIBIjANBgkqhkiG
9w0BAQEFAAOCAQ8AMIIBCgKCAQEA8Zf+q0z+EPFnldAuWEIqV4/aoHgkvoGPj5FG
BDUuCRhNus1Jx4mlQQ3492j6PbD7Uasc4BMOmqZtXRwj7gjl3HjDF+EmQchWzU+5
IgEwjpYv+2H3jug1n6gw0ZJjdgQJ43r/MrtNuPU1TQN2v8uVzFZ/q29CS7iSHMPD
m2bkxiJWkbIcejtNB6qrliAfDwU5jFWRcSHQqKW73N6im2YEN6q+V141lhbi+rAF
DvEyAF5CDa0XWuIEiGRtJDxlRZyvBO3tM9kjuWdd7DiNkbgHNNxZnFV+q+h5xf3p
OCsxz+NbiAdXpjM2kqdyJ8NzTiJZkLQ/LjqU4gFWeiM5+xMJQQIDAQABMA0GCSqG
SIb3DQEBCwUAA4IBAQBZrUounMWT8MExfl/Oq5vss0xOtp0uai4CzK5g8R1JLtsm
iGH5o2QvofpT22rP/kDsLIzaAom4yUZM499bxuzb9Al4mu4DWKeNAObz95kpi+lN
nFEV7N0S9fZgMFYyHqptxPMyMCjF8qtKcHmf2a3zGC+s/0cuvRqvjJ8vR2QJpkg8
Oib9ZwfFSXG8uZmDQNWIKsxNaYSgja38X0knGkC7lGjMvhEBvunX/JGTCZ50nrTF
bw14hir7K9We10xK1auE7xGz4klfRNgtBi96xszHt9Y2RPNwR3fYdbTOIC/+bAyX
i7ezCbKoE39JrajrZXCoxTZJjMZh/BZtIdUDQIBP
-----END CERTIFICATE-----
"""
