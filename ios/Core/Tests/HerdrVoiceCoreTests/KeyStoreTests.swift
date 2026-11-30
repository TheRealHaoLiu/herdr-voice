import XCTest
@testable import HerdrVoiceCore

final class KeyStoreTests: XCTestCase {
    func scratch() -> URL {
        URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches/herdr-voice-monorepo-build/keystore/\(UUID().uuidString.prefix(8))/key.pem")
    }

    func testFileKeyIsCreatedOnceReloadedAndPrivate() throws {
        let url = scratch(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = FileKeyStore(url: url, comment: "test phone")
        let a = try store.loadOrCreate()
        XCTAssertTrue(a.publicKeyLine.hasPrefix("ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTY"))
        XCTAssertTrue(a.publicKeyLine.hasSuffix(" test phone"))
        XCTAssertTrue(a.fingerprint.hasPrefix("SHA256:"))
        let perms = (try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int ?? 0) & 0o777
        XCTAssertEqual(perms, 0o600)
        let b = try store.loadOrCreate()
        XCTAssertEqual(a.publicKeyLine, b.publicKeyLine, "same key on reload")
        try store.delete()
        XCTAssertNotEqual(try store.loadOrCreate().publicKeyLine, a.publicKeyLine, "a deleted key is gone for good")
    }

    func testIdentityNeverPrintsItsPrivateHalf() throws {
        let id = try MemoryKeyStore().loadOrCreate()
        for text in [String(describing: id), String(reflecting: id), "\(id)"] {
            XCTAssertFalse(text.contains("PRIVATE"))
            XCTAssertFalse(text.contains("nioKey"))
            XCTAssertTrue(text.contains("SHA256:"))
        }
        let line = id.publicKeyLine
        // the public line parses back as an ECDSA P-256 key
        XCTAssertNoThrow(try NIOSSHPublicKeyCheck.parse(line))
    }

    func testBadFileIsReportedNotOverwritten() throws {
        let url = scratch(); defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try "not a key".write(to: url, atomically: true, encoding: .utf8)
        XCTAssertThrowsError(try FileKeyStore(url: url).loadOrCreate())
        XCTAssertEqual(try String(contentsOf: url, encoding: .utf8), "not a key")
    }

    #if canImport(Security)
    /// The Keychain store needs a keychain the test runner may not have; reports a skip, not a pass, when it cannot run.
    func testKeychainKeyStoreRoundTrip() throws {
        let store = KeychainKeyStore(service: "herdr-voice.test.\(UUID().uuidString)", account: "t", comment: "kc")
        let a: SSHIdentity
        do { a = try store.loadOrCreate() }
        catch KeyStoreError.keychain(let status) { throw XCTSkip("Keychain not usable from this runner (OSStatus \(status)); not exercised here.") }
        defer { try? store.delete() }
        XCTAssertEqual(try store.loadOrCreate().publicKeyLine, a.publicKeyLine)
        try store.delete()
        XCTAssertNotEqual(try store.loadOrCreate().publicKeyLine, a.publicKeyLine)
    }

    func testSecureEnclaveIsNotExercisedOffDevice() throws {
        throw XCTSkip("Secure Enclave keys need a signed app on a device (or simulator-less hardware); compiled, not run, at all.")
    }
    #endif
}

import NIOSSH
enum NIOSSHPublicKeyCheck {
    static func parse(_ line: String) throws { _ = try NIOSSHPublicKey(openSSHPublicKey: line) }
}
