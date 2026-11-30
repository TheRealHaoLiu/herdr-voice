import Foundation
import XCTest
@testable import HerdrVoiceCore

/// The isolated herdr-core and loopback sshd of tools/testbed/. Started on first use (idempotent);
/// stopping is left to tools/testbed/stop.sh or run-tests.sh.
struct TestBedInfo {
    let host: String
    let port: Int
    let user: String
    let clientKey: URL
    let hostKeyPub: String
    let otherHostKeyPub: String
    let home: URL
    var endpoint: SSHEndpoint { SSHEndpoint(host: host, port: port, user: user) }
    var identityStore: FileKeyStore { FileKeyStore(url: clientKey) }
}

enum TestBed {
    static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static var scripts: URL { repoRoot.appendingPathComponent("tools/testbed") }

    static let info: TestBedInfo = {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = [scripts.appendingPathComponent("start.sh").path]
        let out = Pipe(), err = Pipe()
        p.standardOutput = out; p.standardError = err
        p.environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin", "HOME": NSHomeDirectory()]
        try! p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        precondition(p.terminationStatus == 0, "test bed did not start: \(String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))")
        var kv: [String: String] = [:]
        for l in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            if let i = l.firstIndex(of: "=") { kv[String(l[..<i])] = String(l[l.index(after: i)...]) }
        }
        func pub(_ k: String) -> String {
            (try! String(contentsOfFile: kv[k]!, encoding: .utf8)).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return TestBedInfo(host: kv["HOST"]!, port: Int(kv["PORT"]!)!, user: kv["USER"]!,
                           clientKey: URL(fileURLWithPath: kv["CLIENT_KEY"]!),
                           hostKeyPub: pub("HOST_KEY_PUB"), otherHostKeyPub: pub("OTHER_HOST_KEY_PUB"),
                           home: URL(fileURLWithPath: kv["TB_HOME"]!))
    }()

    /// Runs an `hc` command in the isolated environment (the same one the test bed's core uses).
    @discardableResult
    static func hc(_ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", #". "$1/env.sh"; shift; tb_env "$HC_REAL" "$@""#, "sh", scripts.path] + args
        let out = Pipe(); p.standardOutput = out; p.standardError = Pipe()
        p.environment = ["PATH": ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin", "HOME": NSHomeDirectory()]
        try p.run()
        let d = out.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
        return String(decoding: d, as: UTF8.self)
    }
}

class BedTestCase: XCTestCase {
    var bed: TestBedInfo { TestBed.info }
    func identity() throws -> SSHIdentity { try bed.identityStore.loadOrCreate() }
    /// Connects; the link is closed when the test ends (after any teardown blocks registered later).
    func connect() async throws -> MachineLink {
        let link = try await MachineLink.connect(endpoint: bed.endpoint, identity: try identity(), hostKeys: [bed.hostKeyPub])
        addTeardownBlock { await link.close() }
        return link
    }
}

extension VoiceMachine {
    /// A spoken message, as the app sends one.
    @discardableResult
    func sendVoice(_ terminal: String, words: String, interruption: Interruption? = nil, image: String? = nil) async throws -> SentMessage {
        try await deliver(terminal, words: words, typed: false, interruption: interruption, image: image)
    }
    /// A message typed in the app.
    @discardableResult
    func sendTyped(_ terminal: String, words: String, interruption: Interruption? = nil, image: String? = nil) async throws -> SentMessage {
        try await deliver(terminal, words: words, typed: true, interruption: interruption, image: image)
    }
}
