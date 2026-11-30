import Foundation
import Crypto
import NIOSSH
#if canImport(Security)
import Security
#endif

/// Where the app's SSH key lives. The private half never leaves an implementation of this
/// protocol: callers get the public line to show, and a signing handle for the SSH layer.
public protocol SSHKeyStore: Sendable {
    /// Loads the key, creating it first if none exists.
    func loadOrCreate() throws -> SSHIdentity
    /// Deletes the key (removing the app's data deletes it).
    func delete() throws
}

/// A loaded key: the public line and an opaque signing handle. Deliberately has no way
/// to print or export the private half.
public struct SSHIdentity: @unchecked Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    /// `ecdsa-sha2-nistp256 AAAA... comment`, the line for `authorized_keys`.
    public let publicKeyLine: String
    /// `SHA256:...`, as `ssh-keygen -l` shows it.
    public let fingerprint: String
    let nioKey: NIOSSHPrivateKey

    init(nioKey: NIOSSHPrivateKey, publicRaw: P256.Signing.PublicKey, comment: String) {
        self.nioKey = nioKey
        let line = OpenSSHKeyFormat.line(forP256: publicRaw)
        self.publicKeyLine = comment.isEmpty ? line : "\(line) \(comment)"
        self.fingerprint = OpenSSHKeyFormat.fingerprint(ofLine: line) ?? ""
    }
    public var description: String { "SSHIdentity(\(fingerprint))" }
    public var debugDescription: String { description }
}

public enum KeyStoreError: Error, Equatable, LocalizedError, CustomStringConvertible {
    case notFound
    case unreadable(String)
    case secureEnclaveUnavailable
    case keychain(Int32)

    /// A sentence for the person, never a type name and a number (the system reads it through `LocalizedError`).
    public var errorDescription: String? {
        switch self {
        case .notFound: return "This phone's key was not found."
        case .unreadable(let why): return "This phone's key could not be read. \(why)"
        case .secureEnclaveUnavailable: return "This phone cannot keep its key in the secure chip."
        case .keychain: return "The phone's keychain refused to keep or return the key."
        }
    }
    public var description: String { errorDescription ?? "The key could not be used." }
}

/// OpenSSH wire format helpers for ECDSA P-256 public keys and for fingerprints.
public enum OpenSSHKeyFormat {
    static func lengthPrefixed(_ bytes: [UInt8]) -> [UInt8] {
        var n = UInt32(bytes.count).bigEndian
        return withUnsafeBytes(of: &n) { Array($0) } + bytes
    }
    /// `ecdsa-sha2-nistp256 <base64 blob>` for a P-256 public key.
    public static func line(forP256 key: P256.Signing.PublicKey) -> String {
        let blob = lengthPrefixed(Array("ecdsa-sha2-nistp256".utf8))
            + lengthPrefixed(Array("nistp256".utf8))
            + lengthPrefixed(Array(key.x963Representation))
        return "ecdsa-sha2-nistp256 " + Data(blob).base64EncodedString()
    }
    /// The base64 blob of an authorized_keys style line, decoded.
    public static func blob(ofLine line: String) -> Data? {
        let parts = line.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        return Data(base64Encoded: String(parts[1]))
    }
    /// `SHA256:<unpadded base64>` of the key blob, the form `ssh-keygen -l` prints.
    public static func fingerprint(ofLine line: String) -> String? {
        guard let blob = blob(ofLine: line) else { return nil }
        let digest = SHA256.hash(data: blob)
        let b64 = Data(digest).base64EncodedString().replacingOccurrences(of: "=", with: "")
        return "SHA256:" + b64
    }
}

// MARK: - File-backed (tests, and the simulator's fallback is the Keychain store below)

/// Keeps a P-256 key in a PKCS#8 PEM file. For tests and tools only: the app never uses it.
public struct FileKeyStore: SSHKeyStore {
    public let url: URL
    public let comment: String
    public init(url: URL, comment: String = "") { self.url = url; self.comment = comment }

    public func loadOrCreate() throws -> SSHIdentity {
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            do {
                let key = try P256.Signing.PrivateKey(pemRepresentation: text)
                return SSHIdentity(nioKey: NIOSSHPrivateKey(p256Key: key), publicRaw: key.publicKey, comment: comment)
            } catch { throw KeyStoreError.unreadable("not a P-256 PEM key") }
        }
        let key = P256.Signing.PrivateKey()
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try key.pemRepresentation.write(to: url, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        return SSHIdentity(nioKey: NIOSSHPrivateKey(p256Key: key), publicRaw: key.publicKey, comment: comment)
    }
    public func delete() throws { try? FileManager.default.removeItem(at: url) }
}

/// A key that exists only in memory. For tests.
public final class MemoryKeyStore: SSHKeyStore, @unchecked Sendable {
    private let key = P256.Signing.PrivateKey()
    public init() {}
    public func loadOrCreate() throws -> SSHIdentity {
        SSHIdentity(nioKey: NIOSSHPrivateKey(p256Key: key), publicRaw: key.publicKey, comment: "memory")
    }
    public func delete() throws {}
}

#if canImport(Security)
// MARK: - Keychain and Secure Enclave

/// Stores a secret blob in the Keychain, this device only, readable after the first unlock
/// since a restart (so the app can reconnect with the phone locked), never synchronised.
struct KeychainBlob {
    let service: String
    let account: String

    private var baseQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account,
         kSecAttrSynchronizable as String: false]
    }
    func read() throws -> Data? {
        var q = baseQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: CFTypeRef?
        let st = SecItemCopyMatching(q as CFDictionary, &out)
        if st == errSecItemNotFound { return nil }
        guard st == errSecSuccess, let d = out as? Data else { throw KeyStoreError.keychain(st) }
        return d
    }
    func write(_ data: Data) throws {
        var q = baseQuery
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let st = SecItemAdd(q as CFDictionary, nil)
        guard st == errSecSuccess else { throw KeyStoreError.keychain(st) }
    }
    func delete() throws {
        let st = SecItemDelete(baseQuery as CFDictionary)
        guard st == errSecSuccess || st == errSecItemNotFound else { throw KeyStoreError.keychain(st) }
    }
}

/// A software P-256 key in the Keychain. Used where there is no Secure Enclave (the simulator).
public struct KeychainKeyStore: SSHKeyStore {
    let blob: KeychainBlob
    public let comment: String
    public init(service: String = "herdr-voice.ssh-key", account: String = "software-p256", comment: String = "") {
        self.blob = KeychainBlob(service: service, account: account); self.comment = comment
    }
    public func loadOrCreate() throws -> SSHIdentity {
        if let raw = try blob.read() {
            let key = try P256.Signing.PrivateKey(rawRepresentation: raw)
            return SSHIdentity(nioKey: NIOSSHPrivateKey(p256Key: key), publicRaw: key.publicKey, comment: comment)
        }
        let key = P256.Signing.PrivateKey()
        try blob.write(key.rawRepresentation)
        return SSHIdentity(nioKey: NIOSSHPrivateKey(p256Key: key), publicRaw: key.publicKey, comment: comment)
    }
    public func delete() throws { try blob.delete() }
}

/// A Secure Enclave P-256 key. The Keychain holds only the enclave's wrapped blob, which is
/// useless off this device; the private half cannot be exported.
public struct SecureEnclaveKeyStore: SSHKeyStore {
    let blob: KeychainBlob
    public let comment: String
    public init(service: String = "herdr-voice.ssh-key", account: String = "secure-enclave-p256", comment: String = "") {
        self.blob = KeychainBlob(service: service, account: account); self.comment = comment
    }
    public static var isAvailable: Bool { SecureEnclave.isAvailable }

    public func loadOrCreate() throws -> SSHIdentity {
        guard SecureEnclave.isAvailable else { throw KeyStoreError.secureEnclaveUnavailable }
        if let wrapped = try blob.read() {
            let key = try SecureEnclave.P256.Signing.PrivateKey(dataRepresentation: wrapped)
            return SSHIdentity(nioKey: NIOSSHPrivateKey(secureEnclaveP256Key: key), publicRaw: key.publicKey, comment: comment)
        }
        let key = try SecureEnclave.P256.Signing.PrivateKey(accessControl: SecAccessControlCreateWithFlags(
            nil, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly, .privateKeyUsage, nil)!)
        try blob.write(key.dataRepresentation)
        return SSHIdentity(nioKey: NIOSSHPrivateKey(secureEnclaveP256Key: key), publicRaw: key.publicKey, comment: comment)
    }
    public func delete() throws { try blob.delete() }
}

/// What the app should use: the Secure Enclave when there is one, else the Keychain.
public func defaultKeyStore(comment: String = "") -> SSHKeyStore {
    SecureEnclave.isAvailable ? SecureEnclaveKeyStore(comment: comment) : KeychainKeyStore(comment: comment)
}
#endif
