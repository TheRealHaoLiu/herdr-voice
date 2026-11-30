import Foundation

/// An error answered by herdr-core: `error.data.kind` (`conflict`, `not_found`, `blocked`, ...) and its message.
public struct RPCError: Error, Equatable, LocalizedError, CustomStringConvertible {
    public let code: Int
    public let kind: String
    public let message: String
    public var errorDescription: String? { description }
    /// A sentence: what herdr-core said, with no machine word for the kind in front.
    public var description: String {
        let m = message.trimmingCharacters(in: .whitespacesAndNewlines)
        if m.isEmpty { return "herdr-core could not do that." }
        return "herdr-core said: " + (".!?".contains(m.last!) ? m : m + ".")
    }
}

public struct RPCNotification: Sendable {
    public let method: String
    public let params: JSONValue
}

/// JSON-RPC 2.0 over one `hc connect` channel: one message per line.
/// Calls may overlap; replies are matched by id. A channel that has called
/// `events.subscribe` is taken over by the subscription, so it only carries notifications:
/// use a second channel for calls.
public actor JSONRPCClient {
    private let process: RemoteProcess
    private var nextId = 1
    private var pending: [Int: CheckedContinuation<JSONValue, Error>] = [:]
    private var closed = false
    public nonisolated let notifications: AsyncStream<RPCNotification>
    private let notifyCont: AsyncStream<RPCNotification>.Continuation
    private var reader: Task<Void, Never>?

    public init(process: RemoteProcess) {
        self.process = process
        let (s, c) = AsyncStream<RPCNotification>.makeStream(bufferingPolicy: .unbounded)
        self.notifications = s; self.notifyCont = c
    }

    /// Starts reading replies. Call once, right after init.
    public func start() {
        guard reader == nil else { return }
        let lines = process.lines
        reader = Task { [weak self] in
            for await line in lines { await self?.handle(line) }
            await self?.finish()
        }
    }

    private func handle(_ line: String) {
        guard let data = line.data(using: .utf8),
              let msg = try? JSONDecoder().decode(JSONValue.self, from: data), let obj = msg.object else { return }
        if let idv = obj["id"], let id = idv.int, let cont = pending.removeValue(forKey: Int(id)) {
            if let err = obj["error"], let e = err.object {
                let kind = e["data"]?["kind"]?.string ?? "error"
                cont.resume(throwing: RPCError(code: Int(e["code"]?.int ?? 0), kind: kind, message: e["message"]?.string ?? kind))
            } else {
                cont.resume(returning: obj["result"] ?? .null)
            }
        } else if let m = obj["method"]?.string {
            notifyCont.yield(RPCNotification(method: m, params: obj["params"] ?? .null))
        }
    }

    private func finish() {
        closed = true
        notifyCont.finish()
        let all = pending; pending = [:]
        for (_, c) in all { c.resume(throwing: SSHError.closed) }
    }

    /// Calls a method and returns its `result`.
    public func call(_ method: String, _ params: [String: JSONValue] = [:], timeout: Double = 30) async throws -> JSONValue {
        guard !closed else { throw SSHError.closed }
        let id = nextId; nextId += 1
        let req = JSONValue.object(["jsonrpc": "2.0", "id": .int(Int64(id)), "method": .string(method), "params": .object(params)])
        let text = String(decoding: try JSONEncoder().encode(req), as: UTF8.self) + "\n"
        let timer = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000)) } catch { return }
            await self?.expire(id, method)
        }
        defer { timer.cancel() }
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<JSONValue, Error>) in
            pending[id] = cont
            Task { [process] in
                do { try await process.write(text) }
                catch { self.fail(id, error) }
            }
        }
    }

    private func expire(_ id: Int, _ method: String) {
        if let c = pending.removeValue(forKey: id) { c.resume(throwing: SSHError.timedOut("\(method) took too long")) }
    }
    private func fail(_ id: Int, _ error: Error) {
        if let c = pending.removeValue(forKey: id) { c.resume(throwing: error) }
    }

    public func close() async {
        reader?.cancel()
        await process.close()
        finish()
    }
    public var stderrText: String { process.stderrText }
    public var exitStatus: UInt32? { process.exitStatus }
}
