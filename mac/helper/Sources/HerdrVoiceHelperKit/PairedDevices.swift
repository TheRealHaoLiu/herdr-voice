// Every paired device has its own key (`server/README.md`, "Pairing"), so one device can be cut off without pairing the others
// again. This file is what the helper decides about that list, without AppKit: reading the server's list of paired devices,
// the words next to each one (when it was last seen), the question before one is removed, and `PairedDevices`, which holds the
// list the settings window shows and does the removing. The window itself is in the app (`SettingsView`); the calls to the
// server are `ServerPairing.devices` and `ServerPairing.remove`.
import Foundation
import HerdrVoiceCore

/// One paired device, as `GET /api/devices` lists it. The key itself is never part of it.
public struct PairedDevice: Equatable, Sendable {
    public var id: String
    public var name: String
    /// Milliseconds since 1970, as the server keeps them; nil when the server gave none.
    public var created: Double?
    public var lastSeen: Double?

    public init(id: String, name: String, created: Double? = nil, lastSeen: Double? = nil) {
        self.id = id; self.name = name; self.created = created; self.lastSeen = lastSeen
    }

    /// The server's answer (`{"devices":[{id,name,created,last_seen}]}`); nil when it is not that. An entry without an id is left out.
    public static func parseList(_ data: Data) -> [PairedDevice]? {
        guard let o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let list = o["devices"] as? [[String: Any]] else { return nil }
        return list.compactMap { e in
            guard let id = e["id"] as? String, !id.isEmpty else { return nil }
            let name = (e["name"] as? String).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.flatMap { $0.isEmpty ? nil : $0 } ?? "A device"
            return PairedDevice(id: id, name: name, created: (e["created"] as? NSNumber)?.doubleValue, lastSeen: (e["last_seen"] as? NSNumber)?.doubleValue)
        }
    }
}

/// The words of the list and of the question before a removal.
public enum PairedDeviceWords {
    public static let header = "Paired devices"
    public static let none = "No device is paired."
    public static let unreadable = "The list of paired devices could not be read."
    public static let remove = "Remove"
    public static let cancel = "Cancel"
    public static func confirmTitle(_ d: PairedDevice) -> String { "Remove \(d.name)?" }
    public static let confirmDetail = "It will have to pair again."

    /// "never" for a device that has not used its key since it was paired, else how long ago, in words.
    public static func lastSeen(_ d: PairedDevice, now: Date = Date()) -> String {
        guard let seen = d.lastSeen, seen > (d.created ?? 0) + 1000 else { return "never" }
        let s = max(0, now.timeIntervalSince1970 - seen / 1000)
        if s < 45 { return "just now" }
        let minutes = Int((s / 60).rounded())
        if minutes < 60 { return "\(max(1, minutes)) min ago" }
        let hours = Int((s / 3600).rounded())
        if hours < 24 { return hours == 1 ? "1 hour ago" : "\(hours) hours ago" }
        let days = Int((s / 86400).rounded())
        return days == 1 ? "1 day ago" : "\(days) days ago"
    }

    /// The line beside the name.
    public static func line(_ d: PairedDevice, now: Date = Date()) -> String { "\(d.name) — last seen \(lastSeen(d, now: now))" }
}

/// The list the settings window shows. `fetch` and `remove` are the calls to the server (`ServerPairing`); `log` takes one
/// plain line (the device's name only, never a key).
public actor PairedDevices {
    public struct Setup: Sendable {
        public var fetch: @Sendable () async throws -> [PairedDevice]
        public var remove: @Sendable (_ id: String) async throws -> Void
        public var log: @Sendable (String) -> Void
        public init(fetch: @escaping @Sendable () async throws -> [PairedDevice], remove: @escaping @Sendable (String) async throws -> Void,
                    log: @escaping @Sendable (String) -> Void) {
            self.fetch = fetch; self.remove = remove; self.log = log
        }
    }

    /// What the window shows: the list, or the reason there is none.
    public enum Shown: Equatable, Sendable {
        case list([PairedDevice])
        case problem(String)
    }

    private let setup: Setup
    private var failing = false
    public init(_ setup: Setup) { self.setup = setup }

    /// One look at the server. A server that does not answer is said in words (once in the log until it answers again).
    public func refresh() async -> Shown {
        do {
            let list = try await setup.fetch(); failing = false
            return .list(list)
        } catch {
            let words = PlainError.sentence(PlainError.message(error))
            if !failing { failing = true; setup.log("server: could not read the paired devices: \(words)") }
            return .problem(words)
        }
    }

    /// Removes one device; the answer is the list afterwards. A device that is already gone is not an error (the list tells).
    public func remove(_ d: PairedDevice) async -> Shown {
        do {
            try await setup.remove(d.id)
            setup.log("server: paired device removed: \(d.name)")
        } catch {
            setup.log("server: paired device \(d.name) not removed (\(PlainError.sentence(PlainError.message(error))))")
        }
        return await refresh()
    }
}
