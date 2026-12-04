// A device that scans the pairing code only asks; the person at this Mac answers Allow or Deny, and only Allow lets the
// server hand it the access key (`server/README.md`, "Pairing"). This file is what the helper decides about that, without
// AppKit: reading the server's list of waiting requests, the words of the question, and `PairApprovals`, which looks at the
// list again and again while the server runs, shows each new request once, and takes the question away when the request
// is gone. The window itself is `PairApprovalWindow` (the app).
import Foundation
import HerdrVoiceCore

/// One device waiting for an answer, as `GET /api/pair-requests` lists it.
public struct PairRequest: Equatable, Sendable {
    public var id: String
    public var name: String
    public var ip: String
    public var ageSeconds: Int

    public init(id: String, name: String, ip: String, ageSeconds: Int = 0) {
        self.id = id; self.name = name; self.ip = ip; self.ageSeconds = ageSeconds
    }

    /// The server's answer (`{"requests":[{id,name,ip,age_s}]}`); nil when it is not that. An entry without an id is left out.
    public static func parseList(_ data: Data) -> [PairRequest]? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = o["requests"] as? [[String: Any]] else { return nil }
        return list.compactMap { e in
            guard let id = e["id"] as? String, !id.isEmpty else { return nil }
            let name = (e["name"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } ?? "A device"
            return PairRequest(id: id, name: name, ip: (e["ip"] as? String) ?? "an unknown address", ageSeconds: (e["age_s"] as? Int) ?? 0)
        }
    }
}

/// The question the person is asked.
public enum PairApprovalWords {
    public static let title = "A device wants to pair"
    public static let allow = "Allow"
    public static let deny = "Deny"
    public static func message(_ r: PairRequest) -> String { "\(r.name) at \(r.ip) wants to pair with this Mac." }
    public static let detail = "Allow it only if you just scanned the code on that device. Allowing gives it the access key."
}

/// Looks at the server's waiting requests and keeps the questions in step with them. `fetch` and `answer` are the calls to the
/// server (`ServerPairing`); `show` puts a question on screen and `dismiss` takes it away; `log` takes one plain line (the
/// device's name and address; never the key or a code, which this never sees).
public actor PairApprovals {
    public struct Setup: Sendable {
        public var fetch: @Sendable () async throws -> [PairRequest]
        public var answer: @Sendable (_ request: String, _ allow: Bool) async throws -> Void
        public var show: @Sendable (PairRequest) async -> Void
        public var dismiss: @Sendable (_ request: String) async -> Void
        public var log: @Sendable (String) -> Void
        public var sleep: @Sendable (Double) async -> Void
        public var interval: Double

        public init(fetch: @escaping @Sendable () async throws -> [PairRequest],
                    answer: @escaping @Sendable (String, Bool) async throws -> Void,
                    show: @escaping @Sendable (PairRequest) async -> Void,
                    dismiss: @escaping @Sendable (String) async -> Void,
                    log: @escaping @Sendable (String) -> Void,
                    sleep: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) },
                    interval: Double = 1.5) {
            self.fetch = fetch; self.answer = answer; self.show = show; self.dismiss = dismiss; self.log = log
            self.sleep = sleep; self.interval = interval
        }
    }

    private let setup: Setup
    /// The questions on screen now, by request id.
    private var open: [String: PairRequest] = [:]
    private var loop: Task<Void, Never>?
    private var failing = false

    public init(_ setup: Setup) { self.setup = setup }

    /// The requests whose question is on screen.
    public var asking: [PairRequest] { open.values.sorted { $0.id < $1.id } }

    /// Starts looking every `interval` seconds (the server is running). Does nothing when it already looks.
    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                await self.poll()
                await self.setup.sleep(self.setup.interval)
            }
        }
    }

    /// Stops looking (the server stopped) and takes every question away: nothing can be answered any more.
    public func stop() async {
        loop?.cancel(); loop = nil
        let gone = open; open = [:]
        for id in gone.keys.sorted() { await setup.dismiss(id) }
    }

    /// One look at the list: a request not seen before is shown; a question whose request is no longer listed (it ran out,
    /// or was answered some other way) is taken away. A server that does not answer changes nothing on screen.
    public func poll() async {
        let list: [PairRequest]
        do { list = try await setup.fetch(); failing = false } catch {
            if !failing { failing = true; setup.log("server: could not read the pairing requests: \(PlainError.sentence(PlainError.message(error)))") }
            return
        }
        let ids = Set(list.map(\.id))
        for id in open.keys.sorted() where !ids.contains(id) {
            if let r = open.removeValue(forKey: id) {
                setup.log("server: pairing request gone before an answer: \(r.name) at \(r.ip)")
                await setup.dismiss(id)
            }
        }
        for r in list where open[r.id] == nil {
            open[r.id] = r
            setup.log("server: pairing request shown: \(r.name) at \(r.ip)")
            await setup.show(r)
        }
    }

    /// The person pressed Allow or Deny. The question is gone either way; a request that ran out meanwhile is said so in the log.
    public func respond(to id: String, allow: Bool) async {
        guard let r = open.removeValue(forKey: id) else { return }
        do {
            try await setup.answer(id, allow)
            setup.log("server: pairing request \(allow ? "allowed" : "denied"): \(r.name) at \(r.ip)")
        } catch {
            setup.log("server: pairing request \(allow ? "allow" : "deny") not taken (\(PlainError.sentence(PlainError.message(error)))): \(r.name) at \(r.ip)")
        }
    }
}
