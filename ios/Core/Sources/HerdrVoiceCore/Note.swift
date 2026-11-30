import Foundation

/// Who is pinned as the speaking device. `at` is milliseconds; a newer `at` wins everywhere.
/// `device == nil` is an explicit release.
public struct Pin: Sendable, Equatable, Codable {
    public var device: String?
    public var at: Int64
    public init(device: String?, at: Int64) { self.device = device; self.at = at }
}

public struct DeviceInfo: Sendable, Equatable {
    public var name: String
    /// Milliseconds since the epoch, refreshed by the device while it is connected.
    public var seen: Int64
    public init(name: String, seen: Int64) { self.name = name; self.seen = seen }
}

public struct ThreadMarks: Sendable, Equatable {
    /// The last line (record `seq`) read aloud or marked heard, on any device.
    public var heard: Int?
    /// The device the person last spoke to this thread from.
    public var from: String?
    public var fromAt: Int64?
    public init(heard: Int? = nil, from: String? = nil, fromAt: Int64? = nil) {
        self.heard = heard; self.from = from; self.fromAt = fromAt
    }
}

/// The `herdr-voice` note on one machine. Unknown fields, at any
/// level, are kept as they are when the note is changed, so a newer app's additions survive an older one.
public struct VoiceNote: Sendable, Equatable {
    public static let noteName = "herdr-voice"
    public static let version = 1
    public private(set) var raw: [String: JSONValue]

    public init(value: JSONValue? = nil) {
        if let o = value?.object, o["v"]?.int == Int64(Self.version) { raw = o }
        else { raw = ["v": .int(Int64(Self.version))] }
    }
    public var jsonValue: JSONValue { .object(raw) }

    // pin
    public var pin: Pin? {
        get {
            guard let p = raw["pin"]?.object, let at = p["at"]?.int else { return nil }
            return Pin(device: p["device"]?.string, at: at)
        }
        set {
            if let n = newValue { raw["pin"] = .object(["device": n.device.map { .string($0) } ?? .null, "at": .int(n.at)]) }
            else { raw["pin"] = nil }
        }
    }

    // devices
    public var devices: [String: DeviceInfo] {
        var out: [String: DeviceInfo] = [:]
        for (id, v) in raw["devices"]?.object ?? [:] {
            out[id] = DeviceInfo(name: v["name"]?.string ?? "", seen: v["seen"]?.int ?? 0)
        }
        return out
    }
    public mutating func touchDevice(_ id: String, name: String, now: Int64) {
        var d = raw["devices"]?.object ?? [:]
        var entry = d[id]?.object ?? [:]
        entry["name"] = .string(name); entry["seen"] = .int(now)
        d[id] = .object(entry)
        raw["devices"] = .object(d)
    }
    public mutating func forgetDevice(_ id: String) {
        var d = raw["devices"]?.object ?? [:]; d[id] = nil; raw["devices"] = .object(d)
    }

    // threads
    public func marks(_ terminal: String) -> ThreadMarks? {
        guard let t = raw["threads"]?[terminal]?.object else { return nil }
        return ThreadMarks(heard: t["heard"]?.int.map(Int.init), from: t["from"]?.string, fromAt: t["fromAt"]?.int)
    }
    public var threadIds: [String] { Array((raw["threads"]?.object ?? [:]).keys).sorted() }

    private mutating func edit(_ terminal: String, _ body: (inout [String: JSONValue]) -> Void) {
        var all = raw["threads"]?.object ?? [:]
        var t = all[terminal]?.object ?? [:]
        body(&t)
        all[terminal] = .object(t)
        raw["threads"] = .object(all)
    }
    /// Marks lines up to `seq` as heard. Never moves backwards.
    public mutating func markHeard(_ terminal: String, seq: Int) {
        edit(terminal) { t in
            let cur = t["heard"]?.int ?? 0
            if Int64(seq) > cur { t["heard"] = .int(Int64(seq)) }
        }
    }
    /// The person spoke to this thread from `device`.
    public mutating func markFrom(_ terminal: String, device: String, at: Int64) {
        edit(terminal) { t in t["from"] = .string(device); t["fromAt"] = .int(at) }
    }
    /// Forgets a thread's marks (when the thread is deleted).
    public mutating func removeThread(_ terminal: String) {
        var all = raw["threads"]?.object ?? [:]; all[terminal] = nil; raw["threads"] = .object(all)
    }
}

/// Reads and writes the note on one machine. A write only succeeds against the current version, so
/// two devices cannot overwrite each other: the loser re-reads and tries again.
public struct NoteStore: Sendable {
    public let api: HerdrAPI
    /// Test hook: runs after each read inside `update`, before the write.
    var afterRead: (@Sendable (_ attempt: Int) async throws -> Void)?
    public init(api: HerdrAPI) { self.api = api }
    init(api: HerdrAPI, afterRead: @escaping @Sendable (Int) async throws -> Void) { self.api = api; self.afterRead = afterRead }

    public func read() async throws -> (note: VoiceNote, version: UInt64) {
        let d = try await api.docGet(VoiceNote.noteName)
        return (VoiceNote(value: d.value.isNull ? nil : d.value), d.version)
    }

    /// Applies `mutate` to the current note and writes it, re-reading and retrying on a conflict.
    /// Nothing is written when `mutate` changes nothing. Returns the note as written.
    @discardableResult
    public func update(maxAttempts: Int = 30, _ mutate: @Sendable (inout VoiceNote) -> Void) async throws -> VoiceNote {
        var attempt = 0
        while true {
            attempt += 1
            let (note, version) = try await read()
            var next = note
            mutate(&next)
            if next == note { return note }
            try await afterRead?(attempt)
            do {
                try await api.docSet(VoiceNote.noteName, value: next.jsonValue, version: version)
                return next
            } catch let e as RPCError where e.kind == "conflict" {
                if attempt >= maxAttempts { throw e }
                try await Task.sleep(nanoseconds: UInt64.random(in: 5_000_000...UInt64(20_000_000 + 5_000_000 * min(attempt, 12))))
            }
        }
    }
}
