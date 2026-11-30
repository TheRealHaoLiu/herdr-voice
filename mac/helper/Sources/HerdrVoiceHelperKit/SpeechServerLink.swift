import Foundation
import Security

/// The server's state folder, as `server/bin/setup` makes it: `psk` (the access key), `port` (absent: 8443) and
/// `tls/ca.crt` (the certificate authority the server's certificate comes from). The files are read each time they are
/// needed, so a new key, port or certificate is picked up without restarting the helper. The key is never logged.
public struct ServerStateFolder: Sendable, Equatable {
    public var folder: URL
    public init(folder: URL) { self.folder = folder }

    /// The `defaults` domain and key that name another folder (`defaults write local.herdr-voice.helper serverState <folder>`).
    /// Not `HERDR_VOICE_STATE`: the helper uses that name for its own device-id folder.
    public static let defaultsDomain = "local.herdr-voice.helper"
    public static let defaultsKey = "serverState"

    /// `~/.local/state/herdr-voice`, the server's own default.
    public static var standard: URL {
        URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent(".local/state/herdr-voice", isDirectory: true)
    }

    /// The folder to use: the command-line one, else the `defaults` one, else the standard one. A path may start with `~/`;
    /// anything else that is not absolute is ignored.
    public static func resolve(argument: String?, setting: String?) -> ServerStateFolder {
        for p in [argument, setting] {
            guard var s = p?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { continue }
            if s.hasPrefix("~/") { s = NSHomeDirectory() + s.dropFirst(1) }
            if s.hasPrefix("/") { return ServerStateFolder(folder: URL(fileURLWithPath: s, isDirectory: true)) }
        }
        return ServerStateFolder(folder: standard)
    }

    /// The `defaults` setting, read without depending on which bundle the program runs from.
    public static func savedSetting() -> String? {
        CFPreferencesCopyAppValue(defaultsKey as CFString, defaultsDomain as CFString) as? String
    }

    private func read(_ name: String) -> String? {
        (try? String(contentsOf: folder.appendingPathComponent(name), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The port the server listens on, by the server's own rule.
    public var port: Int {
        if let n = read("port").flatMap(Int.init), (1024...65534).contains(n) { return n }
        return 8443
    }

    public func key() throws -> String {
        var dir: ObjCBool = false
        guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &dir), dir.boolValue else {
            throw SpeechServerError.notSetUp("there is no server state folder")
        }
        guard let k = read("psk"), !k.isEmpty else { throw SpeechServerError.notSetUp("the server state folder has no access key") }
        return k
    }

    /// The certificate authority, from `tls/ca.crt` (PEM).
    public func authority() throws -> SecCertificate {
        guard let pem = read("tls/ca.crt") else { throw SpeechServerError.notSetUp("the server state folder has no certificate") }
        guard let cert = Self.certificate(pem: pem) else { throw SpeechServerError.notSetUp("the server's certificate could not be read") }
        return cert
    }

    /// The first certificate in a PEM text.
    public static func certificate(pem: String) -> SecCertificate? {
        guard let start = pem.range(of: "-----BEGIN CERTIFICATE-----"),
              let end = pem.range(of: "-----END CERTIFICATE-----", range: start.upperBound..<pem.endIndex) else { return nil }
        let b64 = pem[start.upperBound..<end.lowerBound].components(separatedBy: .whitespacesAndNewlines).joined()
        guard let der = Data(base64Encoded: b64) else { return nil }
        return SecCertificateCreateWithData(nil, der as CFData)
    }
}

/// The server's speech routes over HTTPS on this Mac's loopback address only, trusting exactly the certificate authority in
/// the server's state folder for this connection (nothing else is trusted, and no check is switched off elsewhere).
public final class HTTPSpeechServer: SpeechServer, @unchecked Sendable {
    public let state: ServerStateFolder
    private let session: URLSession
    private let pin: PinnedAuthority

    public init(state: ServerStateFolder) {
        self.state = state
        pin = PinnedAuthority(state: state)
        let config = URLSessionConfiguration.ephemeral
        config.connectionProxyDictionary = [:]   // loopback, never through a proxy
        config.urlCache = nil
        session = URLSession(configuration: config, delegate: pin, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    public func next(wait: Int) async throws -> SpeechJob? {
        let data = try await call("/api/speech/next?wait=\(max(0, min(wait, 30)))", body: nil, timeout: Double(wait) + 20)
        return try SpeechJob.parse(data)
    }

    public func done(id: String, _ answer: SpeechAnswer) async throws {
        _ = try await call("/api/speech/done", body: answer.body(id: id), timeout: 30)
    }

    private func call(_ path: String, body: Data?, timeout: Double) async throws -> Data {
        let key = try state.key()
        _ = try state.authority()   // no certificate, no call
        guard let url = URL(string: "https://127.0.0.1:\(state.port)" + path) else { throw SpeechServerError.unreadable }
        var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        req.setValue(key, forHTTPHeaderField: "x-voice-key")
        if let body { req.httpMethod = "POST"; req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "content-type") }
        let data: Data, response: URLResponse
        do { (data, response) = try await session.data(for: req) } catch {
            throw Self.reason(error, pinRefused: pin.refusedLately())
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw SpeechServerError.keyRefused }
        guard code == 200 else { throw SpeechServerError.answered(code) }
        return data
    }

    static func reason(_ error: Error, pinRefused: Bool) -> SpeechServerError {
        if pinRefused { return .untrusted }
        guard let u = error as? URLError else { return .unreachable }
        switch u.code {
        case .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid, .secureConnectionFailed, .clientCertificateRejected:
            return .untrusted
        default:
            return .unreachable
        }
    }
}

/// Server trust for the one session: the state folder's certificate authority as the only anchor.
final class PinnedAuthority: NSObject, URLSessionDelegate, @unchecked Sendable {
    let state: ServerStateFolder
    private let lastRefusal = Locked<Date?>(nil)
    init(state: ServerStateFolder) { self.state = state }

    /// The certificate was refused in the last few seconds (a refused challenge shows up as a cancelled request).
    func refusedLately() -> Bool { lastRefusal.get().map { Date().timeIntervalSince($0) < 5 } ?? false }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust else {
            completionHandler(.performDefaultHandling, nil); return
        }
        guard challenge.protectionSpace.host == "127.0.0.1",
              let trust = challenge.protectionSpace.serverTrust,
              let anchor = try? state.authority() else {
            lastRefusal.set(Date()); completionHandler(.cancelAuthenticationChallenge, nil); return
        }
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, "127.0.0.1" as CFString))
        SecTrustSetAnchorCertificates(trust, [anchor] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        if SecTrustEvaluateWithError(trust, nil) {
            lastRefusal.set(nil)
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            lastRefusal.set(Date())
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
