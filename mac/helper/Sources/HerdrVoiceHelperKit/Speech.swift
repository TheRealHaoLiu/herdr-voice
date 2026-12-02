import Foundation

/// The microphone, as 16 kHz mono samples. Open only between `start()` and `stop()` / `cancel()`.
@MainActor
public protocol Microphone: AnyObject {
    /// Asks macOS for the microphone the first time; true when it may be used.
    func requestAccess() async -> Bool
    func start() throws
    /// Ends the recording and returns what was heard.
    func stop() -> [Float]
    /// What has been heard so far, while the recording goes on (for the words shown while talking); empty when not recording.
    func samplesSoFar() -> [Float]
    /// Ends the recording and throws it away.
    func cancel()
}

/// Speech to text, on this Mac.
public protocol Transcriber: Sendable {
    /// 16 kHz mono samples in, words out.
    func transcribe(_ samples: [Float]) async throws -> String
}

/// How far the voice got through the line it reads.
public struct VoiceProgress: Sendable, Equatable {
    public var text: String
    /// Up to the last word the voice began.
    public var heardText: String
    public init(text: String, heardText: String) { self.text = text; self.heardText = heardText }
}

/// The voice: one line at a time.
@MainActor
public protocol VoiceOutput: AnyObject {
    /// Called once when a line ends or is stopped.
    var onFinish: (() -> Void)? { get set }
    var isBusy: Bool { get }
    var isPaused: Bool { get }
    /// The line being read and how far it got; nil when nothing is.
    var progress: VoiceProgress? { get }
    func speak(_ text: String)
    func pause()
    func resume()
    func stop()
}

/// The helper's own id among the person's devices (`mac-<random>`), kept in its state folder.
public enum DeviceIdentity {
    public static let fileName = "device-id"

    /// The id stored in `folder`, made and stored the first time. A file that does not hold a usable id is replaced.
    public static func load(folder: URL) throws -> String {
        let file = folder.appendingPathComponent(fileName)
        if let s = try? String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
           s.hasPrefix("mac-"), TerminalAddress.isSafeName(s) { return s }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let id = make()
        try Data((id + "\n").utf8).write(to: file, options: .atomic)
        return id
    }

    public static func make() -> String {
        var g = SystemRandomNumberGenerator()
        let hex = (0..<10).map { _ in String(format: "%x", Int.random(in: 0..<16, using: &g)) }.joined()
        return "mac-" + hex
    }

    /// The helper's state folder: `$HERDR_VOICE_STATE` when set, otherwise its Application Support folder.
    public static func stateFolder(environment: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let s = environment["HERDR_VOICE_STATE"], s.hasPrefix("/") { return URL(fileURLWithPath: s, isDirectory: true) }
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory() + "/Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("HerdrVoiceHelper", isDirectory: true)
    }
}
