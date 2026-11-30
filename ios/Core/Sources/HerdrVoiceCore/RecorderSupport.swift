import Foundation
import HerdrVoiceGuard

/// Runs audio-engine calls so that an Objective-C exception they raise cannot end the app. Swift cannot catch such an
/// exception; the one tiny Objective-C function in `HerdrVoiceGuard` does, and this turns it into a Swift error.
public struct EngineException: Error, LocalizedError, Sendable {
    public let text: String
    public var errorDescription: String? { "The audio engine refused: \(text)" }
}

public enum ExceptionGuard {
    /// Runs `body`; throws `EngineException` when it raised an Objective-C exception.
    public static func run(_ body: () throws -> Void) throws {
        var swiftError: Error?
        let raised = HVCatchException {
            do { try body() } catch { swiftError = error }
        }
        if let raised { throw EngineException(text: raised) }
        if let swiftError { throw swiftError }
    }
}
