// Compiled into BOTH the app and the widget extension.
//
// The Live Activity's data (`ThreadActivityAttributes`) and the buttons on it (the App Intents). A button
// in a Live Activity runs its intent in the APP's process, not the extension's: the intents below only
// forward an `ActivityAction` to `ActivityBridge.handler`, which the app sets at launch. In the extension
// nothing ever sets it, because the extension never runs `perform()`.
import ActivityKit
import AppIntents
import Foundation

struct ThreadActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// working, idle, done, blocked, error
        var state: String
        /// What the agent is asking permission for, tidied and cut for reading (`ActivityCard.requestText`); nil when no
        /// request waits. The card shows it wherever it shows Allow and Deny.
        var permission: String?
        /// Where Allow and Deny are offered (`ActivityCard.offersAnswer`): only beside the request text.
        var answersOnLockScreen = false
        var answersInIsland = false
        /// An answer is on its way: Allow and Deny are shown but cannot be pressed.
        var answering = false
        /// The voice is reading a line right now.
        var speaking: Bool
        /// The app let go of its background session after the quiet time; lines wait as unheard.
        var paused: Bool
        /// The one more button: "hush" while the app reads or has lines to read, "stop" while the agent works with
        /// nothing being read, "" for none.
        var extra: String = ""
        /// Opens the app on this thread (a tap on the card).
        var openURL: String = ""
    }
    var threadName: String
}

enum ActivityAction: String, Sendable { case hush, stop, allow, deny }

enum ActivityBridge {
    /// Set by the app. Runs on the main actor, inside the app's process.
    @MainActor static var handler: ((ActivityAction) -> Void)?

    @MainActor static func run(_ action: ActivityAction) { handler?(action) }
}

struct HushIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Hush"
    static var description = IntentDescription("Mutes the app. Lines that arrive meanwhile stay unheard.")
    func perform() async throws -> some IntentResult { await ActivityBridge.run(.hush); return .result() }
}

struct StopAgentIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop"
    static var description = IntentDescription("Stops the agent's current turn.")
    func perform() async throws -> some IntentResult { await ActivityBridge.run(.stop); return .result() }
}

struct AllowIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Allow"
    static var description = IntentDescription("Answers the agent's permission question with yes.")
    func perform() async throws -> some IntentResult { await ActivityBridge.run(.allow); return .result() }
}

struct DenyIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Deny"
    static var description = IntentDescription("Answers the agent's permission question with no.")
    func perform() async throws -> some IntentResult { await ActivityBridge.run(.deny); return .result() }
}
