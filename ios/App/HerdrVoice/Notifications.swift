// the app raises its own notifications while it is awake in the background (no server, no push).
// `NotificationRules` (Core) decides whether an event raises one; this file finds the events and talks to the system.
import Foundation
import HerdrVoiceCore
import UserNotifications

/// The system side: asking permission, posting, and what a tap does.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    private(set) var onOpen: (String) -> Void = { _ in }
    private let center = UNUserNotificationCenter.current()

    func install(onOpen: @escaping (String) -> Void) {
        self.onOpen = onOpen
        center.delegate = self
    }

    func status() async -> UNAuthorizationStatus { await center.notificationSettings().authorizationStatus }

    /// The system's own question. Only after the app has explained why.
    func request() async -> Bool { (try? await center.requestAuthorization(options: [.alert])) ?? false }

    func post(key: String, title: String, body: String, thread: String) async {
        let c = UNMutableNotificationContent()
        c.title = title; c.body = body
        c.userInfo = ["thread": thread]
        c.threadIdentifier = thread
        // the identifier is the event: the same event can never show twice
        try? await center.add(UNNotificationRequest(identifier: key, content: c, trigger: nil))
    }

    // The completion-handler forms, not the async ones: with the async form the system's completion handler was called on the
    // cooperative pool after the method returned, and UIKit asserts that it is called on the main thread (a tap on a notification
    // crashed the app). Both handlers go through `onMain`.

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        Self.onMain({}) { completionHandler([.banner, .list]) }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.content.userInfo["thread"] as? String   // read here: the response stays on this thread
        Self.onMain({ if let id { Notifier.shared.onOpen(id) } }, then: completionHandler)
    }

    /// Runs `work` and then `completion` on the main thread, whichever thread calls it: at once when that is the main thread,
    /// else on the main queue. For a tap, `work` opens the thread, so the system hears that the tap was handled only after
    /// the thread is open. It needs no notification (none can be made outside the system), so a debug step can call it from a
    /// background queue.
    nonisolated static func onMain(_ work: @escaping @MainActor () -> Void, then completion: @escaping () -> Void) {
        if Thread.isMainThread {
            MainActor.assumeIsolated { work() }
            completion()
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { work() }
                completion()
            }
        }
    }
}

extension AppModel {
    var notifySwitches: NotifySwitches { NotifySwitches(permission: notifyPermission, announcement: notifyAnnouncement) }
    var anyNotifySwitchOn: Bool { notifyPermission || notifyAnnouncement }

    func refreshNotificationStatus() async {
        notificationStatus = await Notifier.shared.status()
    }

    /// "Permission to notify is asked with a line of explanation the first time it matters": the first time a thread is
    /// opened (the app is about to be used with the screen off) the app says what it would notify about, and only then does
    /// the system ask. Not now is remembered; Settings can ask again.
    func explainNotificationsIfNeeded() {
        guard !Store.notifyExplained, anyNotifySwitchOn else { return }
        Task {
            await refreshNotificationStatus()
            guard notificationStatus == .notDetermined, !Store.notifyExplained else { return }
            askNotifications = true
            hvLog("notifications: explaining before the system asks")
        }
    }

    func allowNotifications() {
        Store.notifyExplained = true
        askNotifications = false
        Task {
            let ok = await Notifier.shared.request()
            await refreshNotificationStatus()
            hvLog("notifications: the system answered \(ok ? "allowed" : "not allowed")")
        }
    }

    func declineNotifications() {
        Store.notifyExplained = true
        askNotifications = false
        hvLog("notifications: not now")
    }

    // MARK: finding the events

    /// Looks at every thread for the two events. Called after any change of the model (debounced), so it only
    /// compares what it saw last time with what is there now. What is already there when a thread is first seen is not news.
    func notifyScan() {
        for (_, threads) in threadsByMachine {
            for t in threads {
                let id = t.id
                guard records[id] != nil else { continue }   // its record has not been read yet: nothing to compare
                let announcements = lines(id).filter { $0.who == .announce }
                let perm = t.permission?.what
                if !notifyBase.contains(id) {
                    notifyBase.insert(id)
                    announceNotified[id] = announcements.last?.seq ?? 0
                    permActive[id] = perm
                    continue
                }
                // an announcement
                let now = Int64(Date().timeIntervalSince1970)
                for l in announcements where l.seq > (announceNotified[id] ?? 0) {
                    announceNotified[id] = l.seq
                    guard now - l.at <= 120 else { continue }
                    raise(.announcement, key: "ann|\(id)|\(l.seq)", thread: id, name: t.name, detail: l.words)
                }
                // a permission request (one per request: it ends when the card is answered)
                if let perm {
                    if permActive[id] == nil {
                        permActive[id] = perm
                        raise(.permission, key: "perm|\(id)|\(Int(Date().timeIntervalSince1970 * 1000))", thread: id, name: t.name, detail: perm)
                    }
                } else { permActive[id] = nil }
            }
        }
    }

    private func raise(_ kind: NotifyKind, key: String, thread id: String, name: String, detail: String) {
        let front = !inBackground
        guard NotificationRules.shouldRaise(kind, switches: notifySwitches, appInFront: front,
                                            threadOnScreen: front && openThread == id, awake: keepAlive.engaged) else {
            hvLog("notify: \(kind.rawValue) in \(name) not raised (front \(front), on screen \(front && openThread == id), awake \(keepAlive.engaged))")
            return
        }
        guard ledger.first(key) else { hvLog("notify: \(kind.rawValue) in \(name) was already notified"); return }
        guard notificationStatus == .authorized || notificationStatus == .provisional else {
            hvLog("notify: \(kind.rawValue) in \(name) not raised: notifications are not allowed (\(notificationStatus.rawValue))")
            return
        }
        let body = NotificationText.body(kind, detail: detail)
        hvLog("notify: raised \(kind.rawValue) for \(name)")
        Task { await Notifier.shared.post(key: key, title: name, body: body, thread: id) }
    }
}
