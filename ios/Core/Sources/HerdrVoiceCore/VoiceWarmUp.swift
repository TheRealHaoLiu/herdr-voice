import Foundation

/// When the downloaded voice may be loaded again. After a long time in the background the system may unload it, and the first
/// line after that (a session's name at a headset press) would start late. So the voice is warmed at launch, when the app comes
/// back to the front and when the headset path is made ready: never while a line is being spoken or about to be, and at most
/// once a minute.
public struct VoiceWarmUp: Sendable, Equatable {
    /// Seconds between two warm-ups at least.
    public static let interval: Double = 60
    /// When the last warm-up began (any clock that only goes forward, in seconds).
    public private(set) var lastAt: Double?

    public init() {}

    /// Whether to warm the voice now; when it says yes it counts this one. `busy`: a line is being spoken, waits to be
    /// spoken, or the headset flow is about to speak.
    public mutating func shouldWarm(now: Double, busy: Bool) -> Bool {
        guard !busy else { return false }
        if let last = lastAt, now - last < Self.interval, now >= last { return false }
        lastAt = now
        return true
    }
}
