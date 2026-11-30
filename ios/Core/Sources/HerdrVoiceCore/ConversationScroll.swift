import Foundation

// Where a thread's conversation is scrolled to, as a pure rule. The view reports what happens (it opened, it moved and who moved
// it, it came to rest, a line arrived, the person sent something or started a recording, the jump button was tapped) and is told
// whether to scroll to the newest line, and whether to show the jump button and its dot.
//
// "At the bottom" is within `nearEnd` points of the end. While the view follows the end, content that grows (a written text that
// arrives under a bubble, a picture that loads, records read after the thread opened) keeps it at the end. Once the person has
// scrolled up, nothing that arrives pulls it down; only the person's own actions bring it back: sending a message, starting a
// recording, or the jump button.

public struct ConversationFollow: Sendable, Equatable {
    /// Within this many points of the end counts as at the bottom.
    public static let nearEnd = 44.0

    /// The view keeps to the newest line.
    public private(set) var following = true
    /// The last known distance from the end, in points.
    public private(set) var distance = 0.0
    /// Lines of the agent arrived while the person was scrolled up.
    public private(set) var missed = false

    public init() {}

    /// Who moved the conversation.
    public enum Motion: String, Sendable, Equatable {
        /// The person's finger, or the fling it left behind.
        case person
        /// A scroll the app asked for, still on its way.
        case animating
        /// Neither: the content or the view changed size under a resting scroll.
        case still
    }

    public enum Event: Sendable, Equatable {
        /// The thread was opened.
        case opened
        /// The conversation's geometry changed: now `distance` points from the end.
        case moved(distance: Double, by: Motion)
        /// A scroll came to rest.
        case settled
        /// A new line of the agent (or an announcement) arrived.
        case newAgentLine
        /// The person sent a message (typed, a photo, a pasted image, a voice message).
        case ownSend
        /// The person started a recording.
        case recordingStarted
        /// The jump button was tapped.
        case jumpTapped
    }

    /// What the view does.
    public enum Scroll: Sendable, Equatable {
        case none
        case toEnd(animated: Bool)
    }

    public mutating func handle(_ event: Event) -> Scroll {
        switch event {
        case .opened:
            follow(); return .toEnd(animated: false)
        case .ownSend, .recordingStarted, .jumpTapped:
            follow(); return .toEnd(animated: true)
        case .newAgentLine:
            // following: the growth of the content keeps the view at the end (`moved` with `still`)
            if !following { missed = true }
            return .none
        case .moved(let d, let by):
            distance = d
            if d <= Self.nearEnd { follow(); return .none }
            switch by {
            case .person: following = false; return .none
            case .animating: return .none   // the scroll the app asked for is on its way; it is looked at again when it rests
            case .still: return following ? .toEnd(animated: false) : .none
            }
        case .settled:
            if distance <= Self.nearEnd { follow(); return .none }
            return following ? .toEnd(animated: false) : .none
        }
    }

    private mutating func follow() { following = true; missed = false }

    /// The jump button shows while the person is scrolled up (and there is somewhere to jump to).
    public var showsButton: Bool { !following && distance > Self.nearEnd }
    /// The button's dot: agent lines arrived meanwhile.
    public var showsDot: Bool { showsButton && missed }

    /// The distance from the end of a vertical scroll view, from its geometry: the largest offset it can take (offsets start at
    /// `-insetTop`) minus the offset it has. Never negative (a bounce past the end is at the end).
    public static func distanceFromEnd(contentHeight: Double, viewportHeight: Double, offsetY: Double,
                                       insetTop: Double = 0, insetBottom: Double = 0) -> Double {
        let maxOffset = max(-insetTop, contentHeight + insetBottom - viewportHeight)
        return max(0, maxOffset - offsetY)
    }
}
