// The calls to a herdr-voice server, as its web page, the handheld client and the Android app make them
// (server/README.md, "Routes"; android/client/.../Server.kt, which this follows call for call).
//
// The server has its own certificate authority. Pairing fetches that authority's certificate once and from then
// on nothing else is trusted for this server: not the device's own list of authorities.
import Foundation
import Network
import Security

public enum VoiceServerError: Error, Equatable, LocalizedError {
    /// No whole answer: no connection, a timeout, or the line dropped mid-reply.
    case unreachable
    case certificate
    /// The key is not the server's (any more): this device was never paired or was removed on the Mac.
    case badKey(String)
    /// The server answered with a refusal, in words for the screen.
    case said(String)

    public static let notPaired = "This device is not paired with this Mac (or was removed). Pair it again."

    public var errorDescription: String? {
        switch self {
        case .unreachable: return "Can't reach the voice server."
        case .certificate: return "The server's certificate was not accepted. Pair again."
        case .badKey(let s), .said(let s): return s
        }
    }
}

// MARK: - What the server says

private extension KeyedDecodingContainer {
    func v<T: Decodable>(_ key: Key, _ fallback: T) -> T { ((try? decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback }
    func o<T: Decodable>(_ key: Key) -> T? { (try? decodeIfPresent(T.self, forKey: key)) ?? nil }
}

public struct ServerSession: Decodable, Equatable, Sendable {
    /// `t7`, or `machine/t7` for an agent on another machine.
    public var address: String
    public var machine: String
    public var name: String?
    public var title: String?
    public var status: String?
    public var app: String?
    public var folder: String
    public var activeMs: Int64
    public var canNow: Bool
    public var parent: String?
    /// How many of its lines wait unheard.
    public var unheard: Int

    /// The name the web page shows.
    public var displayName: String {
        [name, title, folder].compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespaces).isEmpty } ?? address
    }

    enum K: String, CodingKey { case address, machine, name, title, status, app, folder, active_ms, can_now, parent, unheard }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        address = try c.decode(String.self, forKey: .address)
        machine = c.v(.machine, ""); name = c.o(.name); title = c.o(.title); status = c.o(.status); app = c.o(.app)
        folder = c.v(.folder, ""); activeMs = c.v(.active_ms, 0); canNow = c.v(.can_now, false); parent = c.o(.parent)
        unheard = c.v(.unheard, 0)
    }
    public init(address: String, machine: String = "", name: String? = nil, title: String? = nil, status: String? = nil,
                app: String? = nil, folder: String = "", activeMs: Int64 = 0, canNow: Bool = false, parent: String? = nil, unheard: Int = 0) {
        self.address = address; self.machine = machine; self.name = name; self.title = title; self.status = status
        self.app = app; self.folder = folder; self.activeMs = activeMs; self.canNow = canNow; self.parent = parent; self.unheard = unheard
    }
}

public struct ServerPin: Decodable, Equatable, Sendable {
    public var device: String?
    public var mine: Bool
    enum K: String, CodingKey { case device, mine }
    public init(from d: Decoder) throws { let c = try d.container(keyedBy: K.self); device = c.o(.device); mine = c.v(.mine, false) }
    public init(device: String? = nil, mine: Bool = false) { self.device = device; self.mine = mine }
}

public struct SessionList: Decodable, Equatable, Sendable {
    public var sessions: [ServerSession]
    public var device: String
    public var pin: ServerPin
    enum K: String, CodingKey { case sessions, device, pin }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        sessions = c.v(.sessions, []); device = c.v(.device, ""); pin = c.v(.pin, ServerPin())
    }
}

public struct HistoryItem: Decodable, Equatable, Sendable {
    public var seq: Int64
    public var at: Int64
    /// `me`, `agent` or `announce`.
    public var who: String
    public var text: String
    public var file: Bool
    public var device: String?
    public var deviceName: String?
    public var relayed: String?
    enum K: String, CodingKey { case seq, at, who, text, file, device, deviceName, relayed }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        seq = try c.decode(Int64.self, forKey: .seq); at = c.v(.at, 0); who = c.v(.who, "agent"); text = c.v(.text, "")
        file = c.v(.file, false); device = c.o(.device); deviceName = c.o(.deviceName); relayed = c.o(.relayed)
    }
}

/// Where a thread's replies are read aloud: on this device, on a named one, and whether a pin decides.
public struct ServerSpeaker: Decodable, Equatable, Sendable {
    public var mine: Bool
    public var name: String?
    public var pinned: Bool
    enum K: String, CodingKey { case mine, name, pinned }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self); mine = c.v(.mine, false); name = c.o(.name); pinned = c.v(.pinned, false)
    }
    public init(mine: Bool = false, name: String? = nil, pinned: Bool = false) { self.mine = mine; self.name = name; self.pinned = pinned }
}

public struct ServerHistory: Decodable, Equatable, Sendable {
    public var items: [HistoryItem]
    public var reading: Int
    public var speaker: ServerSpeaker
    enum K: String, CodingKey { case items, reading, speaker }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self); items = c.v(.items, []); reading = c.v(.reading, 0); speaker = c.v(.speaker, ServerSpeaker())
    }
}

/// One thing on the device's stream: a line of its open thread, an announcement, or the person's words from another device.
public struct ServerStreamItem: Decodable, Equatable, Sendable {
    public var id: Int64
    public var kind: String
    public var address: String
    public var seq: Int64
    public var at: Int64
    public var who: String
    public var from: String
    public var relayed: String?
    public var text: String
    public var file: Bool
    /// This device is to read the line aloud.
    public var play: Bool
    /// What is said when it is read: the words, with the session's name or "From …" in front where the rules ask for it.
    public var say: String
    /// The voice, a WAV file in base64, when the server has a speech worker.
    public var audio: String?
    public var deviceName: String?
    enum K: String, CodingKey { case id, kind, address, seq, at, who, from, relayed, text, file, play, say, audio, deviceName }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        id = try c.decode(Int64.self, forKey: .id); kind = c.v(.kind, ""); address = c.v(.address, ""); seq = c.v(.seq, 0)
        at = c.v(.at, 0); who = c.v(.who, "agent"); from = c.v(.from, ""); relayed = c.o(.relayed); text = c.v(.text, "")
        file = c.v(.file, false); play = c.v(.play, false); say = c.v(.say, ""); audio = c.o(.audio); deviceName = c.o(.deviceName)
    }
    public init(id: Int64, kind: String, address: String, seq: Int64, at: Int64 = 0, who: String = "agent", from: String = "",
                relayed: String? = nil, text: String, file: Bool = false, play: Bool, say: String, audio: String? = nil, deviceName: String? = nil) {
        self.id = id; self.kind = kind; self.address = address; self.seq = seq; self.at = at; self.who = who; self.from = from
        self.relayed = relayed; self.text = text; self.file = file; self.play = play; self.say = say; self.audio = audio; self.deviceName = deviceName
    }
}

public struct ServerStream: Decodable, Equatable, Sendable {
    public var items: [ServerStreamItem]
    public var last: Int64
    public var epoch: Int64
    enum K: String, CodingKey { case items, last, epoch }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self); items = c.v(.items, []); last = c.v(.last, -1); epoch = c.v(.epoch, 0)
    }
}

public struct ServerHeard: Decodable, Equatable, Sendable {
    public var heard: String
    public var dropped: String?
    public var error: String?
    enum K: String, CodingKey { case heard, dropped, error }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self); heard = c.v(.heard, ""); dropped = c.o(.dropped); error = c.o(.error)
    }
    public init(heard: String, dropped: String? = nil, error: String? = nil) { self.heard = heard; self.dropped = dropped; self.error = error }
}

/// A request on screen. `what` is what an Allow names; `shown` is the same request tidied for reading.
public struct ServerAsk: Decodable, Equatable, Sendable {
    public var text: String
    public var what: String
    public var shown: String
    public var can: Bool
    public var permission: Bool
    public var say: String
    enum K: String, CodingKey { case text, what, shown, can, permission, say }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        text = c.v(.text, ""); what = c.v(.what, ""); shown = c.v(.shown, ""); can = c.v(.can, false)
        permission = c.v(.permission, false); say = c.v(.say, "")
    }
}

public struct SayReply: Decodable, Equatable, Sendable {
    public var heard: String
    public var error: String?
    public var dropped: String?
    public var stopAgent: Bool
    public var stopped: Bool
    public var status: String?
    public var note: String?
    public var command: Bool
    public var steered: Bool
    public var ask: ServerAsk?
    enum K: String, CodingKey { case heard, error, dropped, stopAgent, stopped, status, note, command, steered, ask }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        heard = c.v(.heard, ""); error = c.o(.error); dropped = c.o(.dropped); stopAgent = c.v(.stopAgent, false)
        stopped = c.v(.stopped, false); status = c.o(.status); note = c.o(.note); command = c.v(.command, false)
        steered = c.v(.steered, false); ask = c.o(.ask)
    }
}

public struct AnswerReply: Decodable, Equatable, Sendable {
    public var answered: Bool
    public var changed: Bool
    public var error: String?
    public var status: String?
    public var ask: ServerAsk?
    enum K: String, CodingKey { case answered, changed, error, status, ask }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        answered = c.v(.answered, false); changed = c.v(.changed, false); error = c.o(.error); status = c.o(.status); ask = c.o(.ask)
    }
}

public struct NowReply: Decodable, Equatable, Sendable {
    public var sent: Bool
    public var error: String?
    enum K: String, CodingKey { case sent, error }
    public init(from d: Decoder) throws { let c = try d.container(keyedBy: K.self); sent = c.v(.sent, false); error = c.o(.error) }
}

public struct StopReply: Decodable, Equatable, Sendable {
    public var stopped: Bool
    public var status: String?
    public var error: String?
    enum K: String, CodingKey { case stopped, status, error }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self); stopped = c.v(.stopped, false); status = c.o(.status); error = c.o(.error)
    }
}

public struct ScreenReply: Decodable, Equatable, Sendable {
    public var status: String
    public var screen: String
    public var blocked: Bool
    public var ask: ServerAsk?
    enum K: String, CodingKey { case status, screen, blocked, ask }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: K.self)
        status = c.v(.status, ""); screen = c.v(.screen, ""); blocked = c.v(.blocked, false); ask = c.o(.ask)
    }
}

/// What pairing leaves on the device: where the server is, its access key, and its certificate authority.
public struct PairedServer: Codable, Equatable, Sendable {
    public var server: String
    public var key: String
    public var caPem: String
    public init(server: String, key: String, caPem: String) { self.server = server; self.key = key; self.caPem = caPem }
}

// MARK: - The connection

enum ServerTLS {
    /// The certificate in a PEM text, or nil.
    static func certificate(_ pem: String) -> SecCertificate? {
        let body = pem.components(separatedBy: "\n")
            .filter { !$0.hasPrefix("-----") }
            .joined()
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let der = Data(base64Encoded: body, options: .ignoreUnknownCharacters), !der.isEmpty else { return nil }
        return SecCertificateCreateWithData(nil, der as CFData)
    }

    /// Whether the server's chain leads to this authority (and to nothing else) and names the host it was reached at.
    static func trusts(_ trust: SecTrust, authority: SecCertificate, host: String) -> Bool {
        SecTrustSetPolicies(trust, SecPolicyCreateSSL(true, host as CFString))
        SecTrustSetAnchorCertificates(trust, [authority] as CFArray)
        SecTrustSetAnchorCertificatesOnly(trust, true)
        return SecTrustEvaluateWithError(trust, nil)
    }
}

/// Answers the server's TLS challenge for one call, and remembers whether the certificate was refused.
private final class TrustDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    let authority: SecCertificate
    private let lock = NSLock()
    private var _refused = false
    var refused: Bool { lock.lock(); defer { lock.unlock() }; return _refused }

    init(authority: SecCertificate) { self.authority = authority }

    func urlSession(_ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if ServerTLS.trusts(trust, authority: authority, host: challenge.protectionSpace.host) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            lock.lock(); _refused = true; lock.unlock()
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

/// One HTTPS call to a server, trusting only its authority. Returns the body; a refusal becomes a `VoiceServerError`
/// with the server's words.
final class ServerCaller: @unchecked Sendable {
    let authority: SecCertificate
    private let session: URLSession
    private let lock = NSLock()
    private var tasks: [Int: Task<(Data, URLResponse), Error>] = [:]
    private var next = 0
    private var stopped = false

    init(caPem: String) throws {
        guard let a = ServerTLS.certificate(caPem) else { throw VoiceServerError.certificate }
        authority = a
        let config = URLSessionConfiguration.ephemeral
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.waitsForConnectivity = false
        config.timeoutIntervalForResource = 300
        session = URLSession(configuration: config)
    }

    deinit { session.invalidateAndCancel() }

    func call(_ method: String, _ url: String, headers: [String: String] = [:], body: Data? = nil, timeout: TimeInterval) async throws -> Data {
        guard let u = URL(string: url) else { throw VoiceServerError.unreachable }
        var r = URLRequest(url: u, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        r.httpMethod = method
        for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
        if let body { r.httpBody = body }
        let trust = TrustDelegate(authority: authority)
        let session = self.session
        let task = Task { try await session.data(for: r, delegate: trust) }
        let id: Int? = {
            lock.lock(); defer { lock.unlock() }
            if stopped { return nil }
            next += 1; tasks[next] = task; return next
        }()
        guard let id else { task.cancel(); throw VoiceServerError.unreachable }
        defer { lock.withLock { tasks[id] = nil } }
        let data: Data, response: URLResponse
        do {
            // A caller that is cancelled ends its call at once.
            (data, response) = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        } catch {
            if trust.refused { throw VoiceServerError.certificate }
            if let e = error as? URLError, Self.certificateErrors.contains(e.code) { throw VoiceServerError.certificate }
            throw VoiceServerError.unreachable
        }
        guard let http = response as? HTTPURLResponse else { throw VoiceServerError.unreachable }
        if (200...299).contains(http.statusCode) { return data }
        let error = (try? JSONSerialization.jsonObject(with: data) as? [String: Any])?["error"] as? String
        switch http.statusCode {
        case 401: throw VoiceServerError.badKey(error ?? VoiceServerError.notPaired)
        case 403 where error == nil: throw VoiceServerError.said("The server refused this device's address.")
        default: throw VoiceServerError.said(error ?? "The server said \(http.statusCode).")
        }
    }

    /// Ends every call in progress, and makes no more.
    func stop() {
        lock.lock(); stopped = true; let all = tasks.values; tasks = [:]; lock.unlock()
        for t in all { t.cancel() }
    }

    static let certificateErrors: Set<URLError.Code> = [
        .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateHasUnknownRoot,
        .serverCertificateNotYetValid, .secureConnectionFailed,
    ]
}

// MARK: - Pairing

public enum ServerPairing {
    /// Whether the text is a pairing link (`https://<address>:<port>/#pair=<code>`), and its parts.
    public static func parse(_ text: String) -> (host: String, port: Int, code: String)? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^https://([A-Za-z0-9.-]+):(\d{1,5})/?#pair=([A-Za-z0-9_-]{8,128})$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)), m.numberOfRanges == 4,
              let h = Range(m.range(at: 1), in: t), let p = Range(m.range(at: 2), in: t), let c = Range(m.range(at: 3), in: t),
              let port = Int(t[p]), (1...65534).contains(port) else { return nil }
        return (String(t[h]), port, String(t[c]))
    }

    public static func isLink(_ text: String) -> Bool { parse(text) != nil }

    /// Trades the one-time code in a pairing link for this device's key. The server's certificate authority is fetched
    /// from its plain door on the next port and trusted for this server from then on.
    ///
    /// The code only asks: the server answers 202 with a request, the person answers Allow or Deny on the computer the
    /// server runs on, and only Allow brings the key. `onWaiting` is called once, when the waiting starts. A refusal
    /// and an expiry come as `.said` with the server's words. `waitSeconds` is how long this gives up on a server that
    /// never answers (the server's own limit is two minutes).
    public static func pair(_ link: String, deviceName: String = "iPhone", waitSeconds: Int = 150,
                            onWaiting: @escaping @Sendable () -> Void = {}) async throws -> PairedServer {
        guard let (host, port, code) = parse(link) else { throw VoiceServerError.said("That is not a herdr-voice pairing link.") }
        let pem = try await fetchAuthority(host: host, port: port + 1)
        let server = "https://\(host):\(port)"
        let caller = try ServerCaller(caPem: pem)
        let json = ["content-type": "application/json"]
        let body = try JSONSerialization.data(withJSONObject: ["code": code, "name": deviceName])
        let said: Data
        do {
            said = try await caller.call("POST", "\(server)/api/pair", headers: json, body: body, timeout: 15)
        } catch VoiceServerError.said(let s) {
            throw VoiceServerError.said(s.contains("address") ? s : "That code has expired or was used. Show a new one.")
        }
        let answer = (try? JSONSerialization.jsonObject(with: said)) as? [String: Any]
        var key = answer?["key"] as? String
        if (key ?? "").isEmpty, let request = answer?["request"] as? String, !request.isEmpty {
            onWaiting()
            key = try await awaitApproval(caller, server: server, request: request, waitSeconds: waitSeconds)
        }
        guard let key, !key.isEmpty else { throw VoiceServerError.said("The server did not hand over a key.") }
        return PairedServer(server: server, key: key, caPem: pem)
    }

    /// Long polls `/api/pair/wait` until the key comes; a refusal or an expiry arrives as `.said`.
    static func awaitApproval(_ caller: ServerCaller, server: String, request: String, waitSeconds: Int) async throws -> String {
        let body = try JSONSerialization.data(withJSONObject: ["request": request])
        let end = Date().addingTimeInterval(TimeInterval(waitSeconds))
        while Date() < end {
            try Task.checkCancellation()
            let said = try await caller.call("POST", "\(server)/api/pair/wait", headers: ["content-type": "application/json"], body: body, timeout: 40)
            guard let answer = (try? JSONSerialization.jsonObject(with: said)) as? [String: Any] else {
                throw VoiceServerError.said("The server did not hand over a key.")
            }
            if let key = answer["key"] as? String, !key.isEmpty { return key }
        }
        throw VoiceServerError.said("Nobody answered on the Mac. Scan a new code.")
    }

    /// The public certificate of the server's own authority, over plain HTTP: it is public, and it is what makes every
    /// later call checkable. Read over a bare TCP connection, so the app needs no leave for plain HTTP in general.
    static func fetchAuthority(host: String, port: Int) async throws -> String {
        let answer = try await plainGet(host: host, port: port, path: "/ca.crt", timeout: 10)
        if answer.hasPrefix("HTTP/1.1 403") { throw VoiceServerError.said("The server refused this device's address.") }
        guard answer.hasPrefix("HTTP/1.1 200"),
              let r = answer.range(of: #"-----BEGIN CERTIFICATE-----[A-Za-z0-9+/=\s]+-----END CERTIFICATE-----"#, options: .regularExpression)
        else { throw VoiceServerError.said("Could not fetch the server's certificate.") }
        return String(answer[r]) + "\n"
    }

    private static func plainGet(host: String, port: Int, path: String, timeout: TimeInterval) async throws -> String {
        guard let p = NWEndpoint.Port(rawValue: UInt16(port)) else { throw VoiceServerError.unreachable }
        let c = NWConnection(host: NWEndpoint.Host(host), port: p, using: .tcp)
        let q = DispatchQueue(label: "herdr-voice.ca")
        let once = Once<Result<String, Error>>()
        return try await withCheckedThrowingContinuation { (k: CheckedContinuation<String, Error>) in
            func finish(_ r: Result<String, Error>) {
                guard once.take() else { return }
                c.cancel()
                k.resume(with: r)
            }
            var got = Data()
            func read() {
                c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { data, _, done, error in
                    if let data { got.append(data) }
                    if done || got.count >= 64 * 1024 { finish(.success(String(decoding: got, as: UTF8.self))); return }
                    if error != nil { finish(got.isEmpty ? .failure(VoiceServerError.unreachable) : .success(String(decoding: got, as: UTF8.self))); return }
                    read()
                }
            }
            c.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    let ask = "GET \(path) HTTP/1.1\r\nHost: \(host):\(port)\r\nConnection: close\r\nAccept: */*\r\n\r\n"
                    c.send(content: Data(ask.utf8), completion: .contentProcessed { e in
                        if e != nil { finish(.failure(VoiceServerError.unreachable)) } else { read() }
                    })
                case .failed, .cancelled: finish(.failure(VoiceServerError.unreachable))
                case .waiting: finish(.failure(VoiceServerError.unreachable))
                default: break
                }
            }
            c.start(queue: q)
            q.asyncAfter(deadline: .now() + timeout) { finish(.failure(VoiceServerError.unreachable)) }
        }
    }
}

/// Lets one of several racing callers through.
private final class Once<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    func take() -> Bool { lock.lock(); defer { lock.unlock() }; if done { return false }; done = true; return true }
}

// MARK: - A paired device's calls

/// `deviceId` is how the server tells devices apart; `deviceName` is shown to people.
public final class VoiceServerAPI: @unchecked Sendable {
    public let server: String
    public let deviceId: String
    public let deviceName: String
    private let key: String
    private let caller: ServerCaller
    private let lock = NSLock()
    private var left = false

    public init(_ paired: PairedServer, deviceId: String, deviceName: String) throws {
        var s = paired.server
        while s.hasSuffix("/") { s.removeLast() }
        server = s
        key = paired.key
        self.deviceId = deviceId
        self.deviceName = deviceName
        caller = try ServerCaller(caPem: paired.caPem)
    }

    func call(_ method: String, _ path: String, body: Data? = nil, contentType: String? = nil, timeout: TimeInterval = 40) async throws -> Data {
        if lock.withLock({ left }) { throw VoiceServerError.unreachable }
        var headers = [
            "x-voice-key": key,
            "x-voice-client": deviceId,
            // A header takes plain letters only; the server tidies the rest.
            "x-voice-name": String(deviceName.unicodeScalars.filter { (32...126).contains($0.value) }.map(Character.init)),
        ]
        if let contentType { headers["content-type"] = contentType }
        return try await caller.call(method, server + path, headers: headers, body: body, timeout: timeout)
    }

    /// This device stops listening. The server is told, so that it hands this device nothing more: a line handed over
    /// counts as heard. Every call still waiting is ended, and this object makes no more calls. A server from before it
    /// knew the call says "not found", which changes nothing here. Takes three seconds at most. Returns whether the
    /// server took it.
    @discardableResult
    public func leave() async -> Bool {
        if lock.withLock({ left }) { return false }
        let told = (try? await call("POST", "/api/leave", body: Data(), timeout: 3)) != nil
        lock.withLock { left = true }
        caller.stop()
        return told
    }

    /// Ends every call still waiting and makes no more, without telling the server (another object with the same
    /// device takes over).
    public func close() {
        lock.withLock { left = true }
        caller.stop()
    }

    private func parse<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data.isEmpty ? Data("{}".utf8) : data) }
        catch { throw VoiceServerError.said("The server's answer could not be read.") }
    }

    private func t(_ address: String) -> String {
        "t=" + (address.addingPercentEncoding(withAllowedCharacters: .alphanumerics.union(CharacterSet(charactersIn: "-._~"))) ?? address)
    }

    private func json(_ object: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8) }

    /// The agents on the server's machine and on the machines connected to it, most recently active first; and the pin.
    public func sessions() async throws -> SessionList { try parse(await call("GET", "/api/sessions", timeout: 20)) }

    /// Opens a thread: its record, both sides. Lines this device is to read now come on the stream instead.
    public func history(_ address: String, limit: Int = 60) async throws -> ServerHistory {
        try parse(await call("GET", "/api/history?\(t(address))&limit=\(limit)", timeout: 20))
    }

    /// The device's stream. `after` is the last item seen, -1 to start from now. Waits up to `waitSeconds` for something
    /// new. `announcements` tells the server whether this device takes announcements; `audio` whether it wants the
    /// server's voice with the lines it is to read; `muted` that it reads nothing for now (its lines stay unheard).
    public func stream(after: Int64, waitSeconds: Int = 25, announcements: Bool? = nil, audio: Bool = true, muted: Bool? = nil) async throws -> ServerStream {
        var more = ""
        if let announcements { more += "&announce=\(announcements ? 1 : 0)" }
        if !audio { more += "&audio=0" }
        if let muted { more += "&muted=\(muted ? 1 : 0)" }
        return try parse(await call("GET", "/api/announcements?after=\(after)&wait=\(waitSeconds)\(more)", timeout: TimeInterval(waitSeconds + 40)))
    }

    /// Speech to text on the server, with the phantom guard: a clip (16 kHz mono WAV) becomes the words as heard.
    public func hear(_ wav: Data, address: String? = nil) async throws -> ServerHeard {
        try parse(await call("POST", "/api/hear" + (address.map { "?\(t($0))" } ?? ""), body: wav, contentType: "audio/wav", timeout: 45))
    }

    /// The person's words to a session. `spoken`: they were dictated, so the server tidies and judges them as speech.
    public func say(_ address: String, text: String, spoken: Bool, interrupted: String? = nil) async throws -> SayReply {
        var body: [String: Any] = ["text": text]
        if let interrupted { body["interrupted"] = interrupted }
        return try parse(await call("POST", "/api/say?\(t(address))\(spoken ? "&spoken=1" : "")", body: json(body), contentType: "application/json", timeout: 200))
    }

    /// Answers a permission request. `what` is the request as it was shown (`ServerAsk.what`).
    public func answer(_ address: String, allow: Bool, what: String) async throws -> AnswerReply {
        try parse(await call("POST", "/api/answer?\(t(address))&choice=\(allow ? "allow" : "deny")", body: json(["what": what]),
                             contentType: "application/json", timeout: 60))
    }

    public func stop(_ address: String) async throws -> StopReply {
        try parse(await call("POST", "/api/stop?\(t(address))", body: Data(), timeout: 30))
    }

    /// A message that waits for a working agent's turn to end is taken by it at once.
    public func now(_ address: String) async throws -> NowReply {
        try parse(await call("POST", "/api/now?\(t(address))", body: Data(), timeout: 30))
    }

    /// This device pins the reading to itself on every host, or lets the pin go.
    public func pin(_ on: Bool) async throws -> ServerPin {
        struct R: Decodable { var pin: ServerPin? }
        let r: R = try parse(await call("POST", "/api/pin", body: json(["on": on]), contentType: "application/json", timeout: 30))
        return r.pin ?? ServerPin()
    }

    /// The session's state and, when it is blocked, what it asks.
    public func screen(_ address: String) async throws -> ScreenReply {
        try parse(await call("GET", "/api/screen?\(t(address))", timeout: 30))
    }
}

// MARK: - Clips

/// 16-bit PCM WAV, as the server takes a clip and gives a voice.
public enum ServerWav {
    public struct Clip: Equatable, Sendable {
        public var rate: Int
        public var channels: Int
        public var samples: [Float]
    }

    public static func encode(_ samples: [Float], rate: Int = 16000) -> Data {
        var d = Data(capacity: 44 + samples.count * 2)
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) } }
        d.append(contentsOf: Array("RIFF".utf8)); u32(UInt32(36 + samples.count * 2)); d.append(contentsOf: Array("WAVEfmt ".utf8))
        u32(16); u16(1); u16(1); u32(UInt32(rate)); u32(UInt32(rate * 2)); u16(2); u16(16)
        d.append(contentsOf: Array("data".utf8)); u32(UInt32(samples.count * 2))
        for s in samples {
            let v = Int16(clamping: Int((s * 32767).rounded()))
            withUnsafeBytes(of: v.littleEndian) { d.append(contentsOf: $0) }
        }
        return d
    }

    /// Nil when the bytes are not a 16-bit PCM WAV.
    public static func decode(_ data: Data) -> Clip? {
        let b = [UInt8](data)
        guard b.count >= 44, String(decoding: b[0..<4], as: UTF8.self) == "RIFF", String(decoding: b[8..<12], as: UTF8.self) == "WAVE" else { return nil }
        func u16(_ i: Int) -> Int { Int(b[i]) | Int(b[i + 1]) << 8 }
        func u32(_ i: Int) -> Int { u16(i) | u16(i + 2) << 16 }
        var i = 12, rate = 0, channels = 0, bits = 0, format = 0
        while i + 8 <= b.count {
            let id = String(decoding: b[i..<i + 4], as: UTF8.self)
            let n = u32(i + 4)
            if id == "fmt ", n >= 16, i + 24 <= b.count { format = u16(i + 8); channels = u16(i + 10); rate = u32(i + 12); bits = u16(i + 22) }
            if id == "data" {
                guard format == 1, bits == 16, channels > 0, rate > 0 else { return nil }
                let count = min(n, b.count - i - 8) / 2
                var out = [Float](repeating: 0, count: count)
                for k in 0..<count { out[k] = Float(Int16(bitPattern: UInt16(u16(i + 8 + k * 2)))) / 32768 }
                return Clip(rate: rate, channels: channels, samples: out)
            }
            i += 8 + n + (n & 1)
        }
        return nil
    }
}

#if canImport(Security)
/// What pairing left on this device, in the Keychain (this device only, readable after the first unlock, never
/// synchronised): the server's address, this device's own key and the server's certificate authority.
public struct PairedServerStore: Sendable {
    let blob: KeychainBlob
    public init(service: String = "herdr-voice.server", account: String = "paired") {
        blob = KeychainBlob(service: service, account: account)
    }
    public func load() -> PairedServer? {
        guard let d = (try? blob.read()) ?? nil else { return nil }
        return try? JSONDecoder().decode(PairedServer.self, from: d)
    }
    public func save(_ p: PairedServer) throws {
        try blob.delete()
        try blob.write(JSONEncoder().encode(p))
    }
    public func forget() { try? blob.delete() }
}
#endif
