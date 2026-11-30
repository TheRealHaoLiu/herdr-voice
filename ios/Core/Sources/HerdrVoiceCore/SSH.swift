import Foundation
import Crypto
import NIOCore
import NIOPosix
import NIOSSH

// MARK: - Errors

public enum SSHError: Error, Equatable, LocalizedError, CustomStringConvertible {
    /// The server's host key is not one of the pinned keys.
    case hostKeyMismatch(presentedFingerprint: String, presentedLine: String)
    /// A probe connection saw this host key (and stopped before authenticating).
    case hostKeyProbed(HostKeyInfo)
    case authenticationFailed
    case connectFailed(String)
    case channelFailed(String)
    case timedOut(String)
    case closed
    /// `hc` was not found on the remote machine.
    case herdrNotFound(String)

    public var errorDescription: String? { description }
    public var description: String {
        switch self {
        case .hostKeyMismatch(let fp, _): return "The machine's host key has changed (it now presents \(fp))."
        case .hostKeyProbed(let i): return "The machine showed its host key, \(i.fingerprint)."
        case .authenticationFailed: return "The machine refused this phone's key."
        case .connectFailed(let m):
            return PlainError.looksLikeTypeAndNumber(m) ? "Could not connect to the machine. It may be off, asleep or on another network." : PlainError.sentence("Could not connect: \(m)")
        case .channelFailed(let m):
            return PlainError.looksLikeTypeAndNumber(m) ? "Could not open a connection to herdr-core on the machine." : PlainError.sentence("Could not open a channel: \(m)")
        case .timedOut(let w): return "Timed out: \(w)."
        case .closed: return "The connection closed."
        case .herdrNotFound(let m): return PlainError.sentence("The program hc of herdr-core was not found on that machine. \(m)")
        }
    }
}

/// A host key as shown to the person and stored as a pin.
public struct HostKeyInfo: Sendable, Equatable, Codable {
    /// `ssh-ed25519 AAAA...`
    public let line: String
    /// `SHA256:...`
    public let fingerprint: String
    public var algorithm: String { String(line.split(separator: " ").first ?? "") }
    public init(line: String) {
        self.line = line
        self.fingerprint = OpenSSHKeyFormat.fingerprint(ofLine: line) ?? ""
    }
}

public enum HostKeyPolicy: Sendable {
    /// Only these keys (OpenSSH public key lines) are accepted.
    case pinned([String])
    /// Look at the key and stop: used to show a fingerprint before the person accepts it.
    case probe
}

public struct SSHEndpoint: Sendable, Equatable, Codable {
    public var host: String
    public var port: Int
    public var user: String
    public init(host: String, port: Int = 22, user: String) { self.host = host; self.port = port; self.user = user }
}

// MARK: - Small helpers

final class Locked<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ v: T) { value = v }
    func with<R>(_ f: (inout T) -> R) -> R { lock.lock(); defer { lock.unlock() }; return f(&value) }
}

/// A one-shot result that can be awaited; the first completion wins and later ones are ignored.
final class OneShot<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<T, Error>?
    private var waiter: CheckedContinuation<T, Error>?
    func resume(_ r: Result<T, Error>) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = r
        let w = waiter; waiter = nil
        lock.unlock()
        w?.resume(with: r)
    }
    func wait() async throws -> T {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<T, Error>) in
            lock.lock()
            if let r = result { lock.unlock(); c.resume(with: r) } else { waiter = c; lock.unlock() }
        }
    }
}

/// Runs `body`, but gives up after `seconds` or as soon as `closed` completes, whichever comes first.
/// (A structured task group cannot be used: it would wait for `body`, which may be stuck on a dead
/// connection and does not notice cancellation.)
func raceFirst<T: Sendable>(timeout seconds: Double, _ what: String, closed: EventLoopFuture<Void>? = nil,
                            box: OneShot<T> = OneShot<T>(),
                            _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    Task { do { box.resume(.success(try await body())) } catch { box.resume(.failure(error)) } }
    Task { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)); box.resume(.failure(SSHError.timedOut(what))) }
    closed?.whenComplete { _ in box.resume(.failure(SSHError.closed)) }
    return try await box.wait()
}

// MARK: - Delegates

final class HostKeyDelegate: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    enum Outcome { case none, accepted(HostKeyInfo), mismatch(HostKeyInfo), probed(HostKeyInfo) }
    private let policy: HostKeyPolicy
    private let pins: [NIOSSHPublicKey]
    let outcome = Locked<Outcome>(.none)
    /// Called with the reason when the key is refused (or probed), so waiting code need not wait for a timeout.
    let onReject = Locked<(@Sendable (Error) -> Void)?>(nil)

    init(policy: HostKeyPolicy) {
        self.policy = policy
        if case .pinned(let lines) = policy {
            self.pins = lines.compactMap { try? NIOSSHPublicKey(openSSHPublicKey: $0) }
        } else { self.pins = [] }
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let info = HostKeyInfo(line: String(openSSHPublicKey: hostKey))
        switch policy {
        case .probe:
            outcome.with { $0 = .probed(info) }
            onReject.with { $0 }?(SSHError.hostKeyProbed(info))
            validationCompletePromise.fail(SSHError.hostKeyProbed(info))
        case .pinned:
            if pins.contains(hostKey) {
                outcome.with { $0 = .accepted(info) }
                validationCompletePromise.succeed(())
            } else {
                outcome.with { $0 = .mismatch(info) }
                onReject.with { $0 }?(SSHError.hostKeyMismatch(presentedFingerprint: info.fingerprint, presentedLine: info.line))
                validationCompletePromise.fail(SSHError.hostKeyMismatch(presentedFingerprint: info.fingerprint, presentedLine: info.line))
            }
        }
    }
}

final class KeyAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    let username: String
    let key: NIOSSHPrivateKey
    let state = Locked<(offered: Bool, rejected: Bool)>((false, false))
    let onReject = Locked<(@Sendable (Error) -> Void)?>(nil)
    init(username: String, key: NIOSSHPrivateKey) { self.username = username; self.key = key }

    func nextAuthenticationType(availableMethods: NIOSSHAvailableUserAuthenticationMethods,
                                nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>) {
        let offerNow = state.with { s -> Bool in
            if !s.offered && availableMethods.contains(.publicKey) { s.offered = true; return true }
            s.rejected = true
            return false
        }
        if offerNow {
            nextChallengePromise.succeed(.init(username: username, serviceName: "", offer: .privateKey(.init(privateKey: key))))
        } else {
            onReject.with { $0 }?(SSHError.authenticationFailed)
            nextChallengePromise.succeed(nil)
        }
    }
}

// MARK: - A command running on the remote machine

/// One `exec` channel: lines of its stdout arrive on `lines`, text sent with `write` goes to its stdin.
public final class RemoteProcess: @unchecked Sendable {
    let channel: Channel
    public let lines: AsyncStream<String>
    private let linesCont: AsyncStream<String>.Continuation
    let stderrBuf = Locked<[UInt8]>([])
    let exit = Locked<UInt32?>(nil)

    init(channel: Channel, lines: AsyncStream<String>, cont: AsyncStream<String>.Continuation) {
        self.channel = channel; self.lines = lines; self.linesCont = cont
    }
    /// What the command wrote to stderr so far (lossy UTF-8).
    public var stderrText: String { String(decoding: stderrBuf.with { $0 }, as: UTF8.self) }
    public var exitStatus: UInt32? { exit.with { $0 } }

    /// Sends text to the command's stdin. The caller adds the newline.
    public func write(_ text: String) async throws {
        var buf = channel.allocator.buffer(capacity: text.utf8.count)
        buf.writeString(text)
        do { try await channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buf))).get() }
        catch { throw SSHError.closed }
    }
    /// Closes stdin (the command sees end of file).
    public func closeInput() async { try? await channel.close(mode: .output).get() }
    public func close() async { linesCont.finish(); try? await channel.close().get() }
}

/// A one-shot result that can be awaited; the first completion wins. (Not an EventLoopPromise: those
/// must be completed or NIO's debug build aborts, and a failed channel open never reaches the handler.)
final class ReplyBox: @unchecked Sendable {
    private let lock = NSLock()
    private var result: Result<Void, Error>?
    private var waiter: CheckedContinuation<Void, Error>?
    func succeed() { complete(.success(())) }
    func fail(_ e: Error) { complete(.failure(e)) }
    private func complete(_ r: Result<Void, Error>) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }
        result = r
        let w = waiter; waiter = nil
        lock.unlock()
        w?.resume(with: r)
    }
    func wait() async throws {
        try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
            lock.lock()
            if let r = result { lock.unlock(); c.resume(with: r) } else { waiter = c; lock.unlock() }
        }
    }
}

final class ExecHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    let command: String
    let onReply: ReplyBox
    let cont: AsyncStream<String>.Continuation
    var process: RemoteProcess?
    private var pending: [UInt8] = []
    private var replied = false

    init(command: String, onReply: ReplyBox, cont: AsyncStream<String>.Continuation) {
        self.command = command; self.onReply = onReply; self.cont = cont
    }

    func channelActive(context: ChannelHandlerContext) {
        context.triggerUserOutboundEvent(SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true), promise: nil)
        context.fireChannelActive()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        switch event {
        case is ChannelSuccessEvent:
            if !replied { replied = true; onReply.succeed() }
        case is ChannelFailureEvent:
            if !replied { replied = true; onReply.fail(SSHError.channelFailed("the machine refused to run the command")) }
        case let e as SSHChannelRequestEvent.ExitStatus:
            process?.exit.with { $0 = UInt32(truncatingIfNeeded: e.exitStatus) }
        default: context.fireUserInboundEventTriggered(event)
        }
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let d = unwrapInboundIn(data)
        guard case .byteBuffer(let buf) = d.data else { return }
        let bytes = Array(buf.readableBytesView)
        switch d.type {
        case .channel:
            pending.append(contentsOf: bytes)
            while let nl = pending.firstIndex(of: 0x0A) {
                var line = Array(pending[..<nl])
                pending.removeSubrange(...nl)
                if line.last == 0x0D { line.removeLast() }
                cont.yield(String(decoding: line, as: UTF8.self))
            }
        case .stdErr:
            process?.stderrBuf.with { if $0.count < 65536 { $0.append(contentsOf: bytes) } }
        default: break
        }
    }

    func channelInactive(context: ChannelHandlerContext) {
        if !pending.isEmpty { cont.yield(String(decoding: pending, as: UTF8.self)); pending = [] }
        cont.finish()
        if !replied { replied = true; onReply.fail(SSHError.closed) }
        context.fireChannelInactive()
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        if !replied { replied = true; onReply.fail(error) }
        cont.finish()
        context.close(promise: nil)
    }
}

// MARK: - The connection

/// One SSH connection to one machine. Opens `exec` channels.
public final class SSHConnection: @unchecked Sendable {
    let channel: Channel
    let sshHandler: NIOSSHHandler
    public let hostKey: HostKeyInfo?

    init(channel: Channel, sshHandler: NIOSSHHandler, hostKey: HostKeyInfo?) {
        self.channel = channel; self.sshHandler = sshHandler; self.hostKey = hostKey
    }

    /// Connects, checks the host key against the pins, and signs in with the key.
    public static func connect(to endpoint: SSHEndpoint, identity: SSHIdentity, hostKeys: [String],
                               timeout: Double = 15) async throws -> SSHConnection {
        try await open(endpoint: endpoint, identity: identity, policy: .pinned(hostKeys), timeout: timeout)!
    }

    /// Connects only far enough to read the machine's host key, which it returns without trusting it.
    public static func probeHostKey(of endpoint: SSHEndpoint, timeout: Double = 15) async throws -> HostKeyInfo {
        let ephemeral = try MemoryKeyStore().loadOrCreate()
        do {
            _ = try await open(endpoint: endpoint, identity: ephemeral, policy: .probe, timeout: timeout)
        } catch SSHError.hostKeyProbed(let info) {
            return info
        }
        throw SSHError.connectFailed("the machine gave no host key")
    }

    private static func open(endpoint: SSHEndpoint, identity: SSHIdentity, policy: HostKeyPolicy,
                             timeout: Double) async throws -> SSHConnection? {
        let hostDelegate = HostKeyDelegate(policy: policy)
        let authDelegate = KeyAuthDelegate(username: endpoint.user, key: identity.nioKey)
        let config = SSHClientConfiguration(userAuthDelegate: authDelegate, serverAuthDelegate: hostDelegate)
        let group = MultiThreadedEventLoopGroup.singleton
        let bootstrap = ClientBootstrap(group: group)
            .connectTimeout(.seconds(Int64(timeout)))
            .channelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
            .channelInitializer { ch in
                ch.eventLoop.makeCompletedFuture {
                    try ch.pipeline.syncOperations.addHandler(
                        NIOSSHHandler(role: .client(config), allocator: ch.allocator, inboundChildChannelInitializer: nil))
                }
            }
        func mapped(_ error: Error) -> Error {
            switch hostDelegate.outcome.with({ $0 }) {
            case .mismatch(let i): return SSHError.hostKeyMismatch(presentedFingerprint: i.fingerprint, presentedLine: i.line)
            case .probed(let i): return SSHError.hostKeyProbed(i)
            default: break
            }
            if authDelegate.state.with({ $0.rejected }) { return SSHError.authenticationFailed }
            if let e = error as? SSHError { return e }
            return SSHError.connectFailed(String(describing: error))
        }
        let ch: Channel
        do { ch = try await bootstrap.connect(host: endpoint.host, port: endpoint.port).get() }
        catch { throw mapped(error) }
        do {
            let handler = try await ch.pipeline.handler(type: NIOSSHHandler.self).get()
            // Opening a session channel waits for key exchange and sign-in; any failure along the way shows up here.
            let box = OneShot<RemoteProcess>()
            hostDelegate.onReject.with { $0 = { box.resume(.failure($0)) } }
            authDelegate.onReject.with { $0 = { box.resume(.failure($0)) } }
            switch hostDelegate.outcome.with({ $0 }) {   // refused before the hooks were in place
            case .mismatch, .probed: box.resume(.failure(mapped(SSHError.closed)))
            default: if authDelegate.state.with({ $0.rejected }) { box.resume(.failure(SSHError.authenticationFailed)) }
            }
            let probe = try await raceFirst(timeout: timeout, "signing in", closed: ch.closeFuture, box: box) { [ch] in
                try await SSHConnection.openSession(on: ch, handler: handler, command: "true").0
            }
            await probe.close()
            var accepted: HostKeyInfo?
            if case .accepted(let i) = hostDelegate.outcome.with({ $0 }) { accepted = i }
            return SSHConnection(channel: ch, sshHandler: handler, hostKey: accepted)
        } catch {
            let e = mapped(error)
            try? await ch.close().get()
            throw e
        }
    }

    static func openSession(on channel: Channel, handler: NIOSSHHandler, command: String) async throws -> (RemoteProcess, Void) {
        let (stream, cont) = AsyncStream<String>.makeStream(bufferingPolicy: .unbounded)
        let replied = ReplyBox()
        let execHandler = ExecHandler(command: command, onReply: replied, cont: cont)
        let created = channel.eventLoop.makePromise(of: Channel.self)
        channel.eventLoop.execute {
            handler.createChannel(created) { child, type in
                guard type == .session else { return child.eventLoop.makeFailedFuture(SSHError.channelFailed("unexpected channel type")) }
                return child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true)
                    .flatMap { child.pipeline.addHandler(execHandler) }
            }
        }
        let child = try await created.futureResult.get()
        let proc = RemoteProcess(channel: child, lines: stream, cont: cont)
        execHandler.process = proc
        try await replied.wait()
        return (proc, ())
    }

    /// Runs a command and returns it still running; its stdout arrives as lines.
    public func exec(_ command: String) async throws -> RemoteProcess {
        try await Self.openSession(on: channel, handler: sshHandler, command: command).0
    }

    public func close() async { try? await channel.close().get() }
    public var isActive: Bool { channel.isActive }
}
