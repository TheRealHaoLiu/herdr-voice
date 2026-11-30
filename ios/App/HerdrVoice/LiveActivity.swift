// The Live Activity for the open thread. The widget extension draws it (HerdrVoiceWidgets/); this file
// starts, updates and ends it from the app, and receives the button presses.
import ActivityKit
import Foundation

@MainActor
final class LiveActivityController {
    private var activity: Activity<ThreadActivityAttributes>?
    private var threadId: String?
    private var pushed: ThreadActivityAttributes.ContentState?
    var log: (String) -> Void = { _ in }

    /// Whether this build carries the widget extension (a build without it sets NO_WIDGET).
    static var available: Bool {
        #if NO_WIDGET
        return false
        #else
        return ActivityAuthorizationInfo().areActivitiesEnabled
        #endif
    }

    /// Makes the activity match `desired`: none when nil, otherwise one for that thread.
    func sync(thread id: String?, name: String, state: ThreadActivityAttributes.ContentState?) {
        guard Self.available else { return }
        guard let id, let state else { if activity != nil { end() }; return }
        if threadId != id { if activity != nil { end() }; start(id, name: name, state: state); return }
        guard state != pushed else { return }
        pushed = state
        let a = activity
        Task { await a?.update(ActivityContent(state: state, staleDate: nil)) }
    }

    private func start(_ id: String, name: String, state: ThreadActivityAttributes.ContentState) {
        do {
            activity = try Activity.request(attributes: ThreadActivityAttributes(threadName: name),
                                            content: ActivityContent(state: state, staleDate: nil), pushType: nil)
            threadId = id; pushed = state
            log("live activity started for \(name)")
        } catch { log("live activity not started: \(error)") }
    }

    func end() {
        let a = activity
        activity = nil; threadId = nil; pushed = nil
        if a != nil { log("live activity ended") }
        Task { await a?.end(nil, dismissalPolicy: .immediate) }
    }

    /// At launch: an activity left over from an earlier run of the app has no app that owns it.
    func endStrays() {
        guard Self.available else { return }
        Task { for old in Activity<ThreadActivityAttributes>.activities { await old.end(nil, dismissalPolicy: .immediate) } }
    }
}
