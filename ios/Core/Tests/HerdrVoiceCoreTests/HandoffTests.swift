import XCTest
@testable import HerdrVoiceCore

/// the shell steps that hand the phone's key to another machine, against a scratch home folder.
final class HandoffTests: BedTestCase {
    let key = "ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAIbmlzdHAyNTYAAABBBHandoffTestKeyOnlyNotARealOne+/= iphone"
    let other = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAnotherKeyAlreadyThere0123456789ABCDEFGHIJKLM user@elsewhere"

    func scratchHome() throws -> URL {
        let u = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches/herdr-voice-monorepo-build/handoff/\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }
    @discardableResult
    func run(_ shell: String, script: String, arg: String, home: URL) throws -> (out: String, err: String, status: Int32) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: shell)
        p.arguments = ["-c", script, "sh", arg]
        p.environment = ["HOME": home.path, "PATH": "/usr/bin:/bin:/usr/sbin:/sbin"]
        let o = Pipe(), e = Pipe(); p.standardOutput = o; p.standardError = e
        try p.run()
        let od = o.fileHandleForReading.readDataToEndOfFile(), ed = e.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return (String(decoding: od, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                String(decoding: ed, as: UTF8.self), p.terminationStatus)
    }
    func mode(_ u: URL) -> Int { ((try? FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions]) as? Int ?? -1) & 0o777 }
    func lines(_ u: URL) -> [String] { ((try? String(contentsOf: u, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init) }

    var shells: [String] { ["/bin/sh", "/bin/dash"].filter { FileManager.default.isExecutableFile(atPath: $0) } }

    func testCreatesSshFolderAndFileWithTheRightModesAndIsIdempotent() throws {
        for shell in shells {
            let home = try scratchHome(); defer { try? FileManager.default.removeItem(at: home) }
            let ssh = home.appendingPathComponent(".ssh"), file = ssh.appendingPathComponent("authorized_keys")
            let r1 = try run(shell, script: KeyHandoff.addKeyScript, arg: key, home: home)
            XCTAssertEqual(r1.out, "added", "\(shell): \(r1.err)")
            XCTAssertEqual(mode(ssh), 0o700, shell)
            XCTAssertEqual(mode(file), 0o600, shell)
            XCTAssertEqual(lines(file), [key], shell)
            // twice: still one line, and nothing to back up
            let r2 = try run(shell, script: KeyHandoff.addKeyScript, arg: key, home: home)
            XCTAssertEqual(r2.out, "present", shell)
            XCTAssertEqual(lines(file), [key], "\(shell): idempotent")
            let r3 = try run(shell, script: KeyHandoff.addKeyScript, arg: key, home: home)
            XCTAssertEqual(r3.out, "present", shell)
            XCTAssertEqual(lines(file).count, 1)
            XCTAssertFalse(FileManager.default.fileExists(atPath: file.path + ".herdr-voice-backup"), "\(shell): no backup when nothing was there to keep")
            XCTAssertEqual(mode(ssh), 0o700); XCTAssertEqual(mode(file), 0o600)
        }
    }

    func testKeepsABackupOfTheEarlierFileAndLeavesItsOtherKeys() throws {
        for shell in shells {
            let home = try scratchHome(); defer { try? FileManager.default.removeItem(at: home) }
            let ssh = home.appendingPathComponent(".ssh"), file = ssh.appendingPathComponent("authorized_keys")
            try FileManager.default.createDirectory(at: ssh, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            // an existing file with no newline at its end, and an odd mode that must be left alone
            let original = "# my keys\n" + other   // no trailing newline
            try original.write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o640], ofItemAtPath: file.path)
            let r = try run(shell, script: KeyHandoff.addKeyScript, arg: key, home: home)
            XCTAssertEqual(r.out, "added", "\(shell): \(r.err)")
            XCTAssertEqual(lines(file), ["# my keys", other, key], shell)
            let backup = URL(fileURLWithPath: file.path + ".herdr-voice-backup")
            XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), original, "\(shell): the backup is the file as it was")
            XCTAssertEqual(mode(backup), 0o600)
            XCTAssertEqual(mode(file), 0o640, "\(shell): an existing file's mode is left as it was")
            // again: no change, the backup still holds the earlier state
            XCTAssertEqual(try run(shell, script: KeyHandoff.addKeyScript, arg: key, home: home).out, "present")
            XCTAssertEqual(lines(file).count, 3)
            XCTAssertEqual(try String(contentsOf: backup, encoding: .utf8), original)
            // a different key line sharing a comment does not count as present
            let sibling = key.replacingOccurrences(of: "NotARealOne", with: "NotARealTwo")
            XCTAssertEqual(try run(shell, script: KeyHandoff.addKeyScript, arg: sibling, home: home).out, "added")
            XCTAssertEqual(lines(file).count, 4)
        }
    }

    func testRefusesBadKeyLinesWithoutTouchingAnything() throws {
        let home = try scratchHome(); defer { try? FileManager.default.removeItem(at: home) }
        for bad in ["", "ssh-rsa AAAAB3Nza user", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp256 AAAA$(touch pwned)",
                    "ecdsa-sha2-nistp256 AAAA\nssh-ed25519 BBBB", "ecdsa-sha2-nistp256 AAAA;rm", "garbage"] {
            let r = try run("/bin/sh", script: KeyHandoff.addKeyScript, arg: bad, home: home)
            XCTAssertEqual(r.status, 1, "accepted: \(bad)")
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent(".ssh").path), "nothing was created")
        XCTAssertFalse(FileManager.default.fileExists(atPath: home.appendingPathComponent("pwned").path))
    }

    func testRemovesALostPhonesKeyAndKeepsTheRest() throws {
        let home = try scratchHome(); defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".ssh/authorized_keys")
        XCTAssertEqual(try run("/bin/sh", script: KeyHandoff.removeKeyScript, arg: key, home: home).out, "absent")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try (other + "\n").write(to: file, atomically: true, encoding: .utf8)     // another kind of key already there
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        XCTAssertEqual(try run("/bin/sh", script: KeyHandoff.addKeyScript, arg: key, home: home).out, "added")
        XCTAssertEqual(lines(file).count, 2)
        XCTAssertEqual(try run("/bin/sh", script: KeyHandoff.removeKeyScript, arg: key, home: home).out, "removed")
        XCTAssertEqual(lines(file), [other])
        XCTAssertEqual(try run("/bin/sh", script: KeyHandoff.removeKeyScript, arg: key, home: home).out, "absent")
        XCTAssertEqual(mode(file), 0o600)
    }

    func testDiscoveryReportsAccountHostAddressesAndHostKeys() throws {
        let home = try scratchHome(); defer { try? FileManager.default.removeItem(at: home) }
        let r = try run("/bin/sh", script: KeyHandoff.discoverScript, arg: "", home: home)
        XCTAssertEqual(r.status, 0)
        let d = KeyHandoff.parseDiscovery(r.out)
        XCTAssertEqual(d.account, NSUserName())
        XCTAssertFalse(d.host.isEmpty)
        XCTAssertFalse(d.addresses.contains { $0.hasPrefix("127.") })
        for k in d.hostKeys { XCTAssertTrue(k.fingerprint.hasPrefix("SHA256:")) }
        // parsing
        let parsed = KeyHandoff.parseDiscovery("account=user\nhost=example-host\naddr=192.0.2.10\naddr=192.0.2.11\nhostkey=ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHZUWKJpaRkdauXNLapRdJ+9HXssTMTxqbiR2U/RPsSQ\nnoise\n")
        XCTAssertEqual(parsed.account, "user"); XCTAssertEqual(parsed.host, "example-host")
        XCTAssertEqual(parsed.addresses, ["192.0.2.10", "192.0.2.11"])
        XCTAssertEqual(parsed.hostKeys.first?.fingerprint, "SHA256:xvi7hCLo39CvbcI53NkoL058pIjdSUrb3GD94yiUAFw")
    }

    /// The same steps, sent through herdr-core's own `machine.exec` (argv, no shell) as the app will send them.
    func testStepsRunThroughHerdrCoresExec() async throws {
        let link = try await connect()
        let home = try scratchHome(); defer { try? FileManager.default.removeItem(at: home) }
        let argv = ["sh", "-c", KeyHandoff.addKeyScript, "sh", key]
        let first = try await link.api.rpc.call("machine.exec", ["argv": .array(argv.map { .string($0) }), "env": ["HOME": .string(home.path)]])
        XCTAssertEqual(first["code"]?.int, 0)
        let second = try await link.api.rpc.call("machine.exec", ["argv": .array(argv.map { .string($0) }), "env": ["HOME": .string(home.path)]])
        XCTAssertEqual(String(decoding: Data(base64Encoded: second["stdout"]?.string ?? "") ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines), "present")
        XCTAssertEqual(lines(home.appendingPathComponent(".ssh/authorized_keys")), [key])
        XCTAssertEqual(mode(home.appendingPathComponent(".ssh")), 0o700)
    }
}
