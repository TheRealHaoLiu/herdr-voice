import Foundation

// The rules around the microphone chosen in the settings window (the app's `AudioCapture` records from it through an
// `AVCaptureSession`): the device work runs off the main thread with a time limit, so a device that stalls can never hang
// the app, and every way it ends is one line in the event log. Tested without a device.

/// What came of work given a time limit.
public enum BoundedOutcome<T> {
    case finished(T)
    /// The limit passed first. The work goes on by itself; what it returns later is handed to `late`.
    case timedOut
}

public enum BoundedWork {
    /// Runs `work` on `queue` and waits for it at most `seconds`. When the wait is given up and the work finishes later, its
    /// result goes to `late` (on `queue`), so whatever it opened can be closed. The caller never waits longer than `seconds`.
    public static func run<T>(seconds: Double, on queue: DispatchQueue, _ work: @escaping () -> T,
                              late: @escaping (T) -> Void) -> BoundedOutcome<T> {
        let box = BoundedBox<T>()
        let done = DispatchSemaphore(value: 0)
        queue.async {
            let r = work()
            box.lock.lock()
            if box.gaveUp { box.lock.unlock(); late(r); return }
            box.result = r
            box.lock.unlock()
            done.signal()
        }
        _ = done.wait(timeout: .now() + seconds)
        box.lock.lock()
        defer { box.lock.unlock() }
        if let r = box.result { return .finished(r) }
        box.gaveUp = true
        return .timedOut
    }
}

/// What the work and the waiter share.
private final class BoundedBox<T>: @unchecked Sendable {
    let lock = NSLock()
    var result: T?
    var gaveUp = false
}

/// The time limit and the event-log lines of a chosen microphone. The lines name the device as the settings keep it.
public enum ChosenMicrophoneWords {
    /// How long a recording waits for the chosen microphone to start before it records from the system default.
    public static let startLimit = 3.0

    public static func started(_ name: String, rate: Double, channels: Int, ms: Int) -> String {
        "microphone: recording from \(name) (chosen), \(Int(rate)) Hz, \(channels) ch, started in \(ms) ms"
    }

    public static func fallback(_ name: String, _ why: String) -> String {
        "microphone: could not record from \(name) (chosen): \(why); recording from the system default"
    }

    public static func timedOut(_ name: String) -> String {
        fallback(name, "it did not start within \(Int(startLimit)) s")
    }

    /// A start given up on earlier has still not returned: the device is not tried again until it has.
    public static func stillStuck(_ name: String) -> String {
        fallback(name, "an earlier start from it has not returned yet")
    }

    /// At the end of a recording from the chosen device: how much came and how loud it was, so a silent device shows in the
    /// log, and silence can be told from speech the model found no words in.
    public static func stopped(_ name: String, samples: [Float], rate: Double = 16000) -> String {
        "microphone: \(name) (chosen) stopped, " + kept(samples, rate: rate)
    }

    /// The same line at the end of a recording from the system default (`name`: the default input's name when it started).
    public static func defaultStopped(_ name: String?, samples: [Float], rate: Double = 16000) -> String {
        "microphone: " + (name.map { "\($0) (system default)" } ?? "the system default") + " stopped, " + kept(samples, rate: rate)
    }

    private static func kept(_ samples: [Float], rate: Double) -> String {
        let s = String(format: "%.2f", Double(samples.count) / rate)
        return "\(samples.count) samples kept (\(s) s), \(Loudness(samples).words)" + (samples.isEmpty ? "; no sound came from it" : "")
    }
}
