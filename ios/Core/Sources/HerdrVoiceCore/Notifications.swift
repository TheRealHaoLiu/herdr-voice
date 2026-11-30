// When the app raises a notification itself. No server and no push: the app only does this while
// it is awake, so the rules are about what it knows at that moment. Pure, so they are tested without the system.
import Foundation

public enum NotifyKind: String, Sendable, CaseIterable {
    /// An agent asks for permission.
    case permission
    /// An announcement arrived.
    case announcement
}

public struct NotifySwitches: Sendable, Equatable {
    public var permission: Bool
    public var announcement: Bool
    public init(permission: Bool = true, announcement: Bool = true) {
        self.permission = permission; self.announcement = announcement
    }
    public func isOn(_ kind: NotifyKind) -> Bool {
        switch kind { case .permission: return permission; case .announcement: return announcement }
    }
}

public enum NotificationRules {
    /// Whether this event raises a notification now.
    /// - `appInFront`: the app is the active one on screen.
    /// - `threadOnScreen`: the event is in the thread the person is looking at.
    /// - `awake`: the app still holds its background session (it has not let go after the quiet time).
    ///
    /// In the background: any thread, but only while awake. In front: any thread but the one on screen, and not an
    /// announcement, which the app shows as its own banner in front.
    public static func shouldRaise(_ kind: NotifyKind, switches: NotifySwitches, appInFront: Bool, threadOnScreen: Bool, awake: Bool) -> Bool {
        guard switches.isOn(kind) else { return false }
        if appInFront { return !threadOnScreen && kind != .announcement }
        return awake
    }
}

/// Remembers which events were already announced, so one event is never notified twice.
public struct EventLedger: Sendable {
    private var seen: Set<String> = []
    public init() {}
    /// True the first time a key is offered, false after.
    public mutating func first(_ key: String) -> Bool { seen.insert(key).inserted }
    public mutating func forget(prefix: String) { seen = seen.filter { !$0.hasPrefix(prefix) } }
}

/// The words of a notification.
public enum NotificationText {
    public static func body(_ kind: NotifyKind, detail: String) -> String {
        let d = detail.trimmingCharacters(in: .whitespacesAndNewlines)
        var text: String
        switch kind {
        case .permission: text = d.isEmpty ? "Asks for permission." : "Asks: \(d)"
        case .announcement: text = d.isEmpty ? "Has something for you." : d
        }
        if text.count > 160 { text = String(text.prefix(159)) + "…" }
        return text
    }
}
