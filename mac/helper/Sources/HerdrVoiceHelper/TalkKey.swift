// The system-wide talk key. Two kinds: modifiers held by themselves (Option+Command by default), read from the keyboard
// state a few times a second, which needs no permission; and an ordinary key combination, registered as a Carbon hot key,
// which reports both press and release. Which key it is, and its stored form, is `TalkKeyChoice` / `TalkKeySetting` (Kit).
// Both kinds also feed their presses and releases to a `DoubleTapRecognizer` (Kit): a double tap is "send now".
import AppKit
import Carbon.HIToolbox
import HerdrVoiceHelperKit

@MainActor
final class TalkKey {
    var onPress: () -> Void = {}
    /// The key went up after `onPress`. `firstTap`: the press was a tap of a key combination, which may be the first of a
    /// double tap (never for the modifiers, whose taps start no recording).
    var onRelease: (_ firstTap: Bool) -> Void = { _ in }
    /// Another key was pressed while the modifiers were held: an ordinary shortcut, not talking.
    var onCancel: () -> Void = {}
    /// A double tap. `endsPress`: a key combination, whose second press went to `onPress` like any press; this takes the
    /// place of its `onRelease`.
    var onDoubleTap: (_ endsPress: Bool) -> Void = { _ in }

    private var timer: Timer?
    private var since: Date?
    private var active = false
    private var spoiled = false
    private var hotKey: EventHotKeyRef?
    private var handlerInstalled = false
    private var taps = DoubleTapRecognizer()
    /// When the modifiers last went up (for another key pressed between two taps).
    private var lastUp: Date?
    /// Key combination: when a first tap was let go, the first key-down seen after it, and the watch that looks for one
    /// until the second press or the end of the window.
    private var lastEdge: Date?
    private var otherKeyAt: Date?
    private var watch: Timer?

    /// Starts listening for `choice`, replacing what was listened for before. False when the combination is taken.
    @discardableResult
    func listen(_ choice: TalkKeyChoice) -> Bool {
        stop()
        if choice.heldByThemselves { watchModifiers(choice.mods); return true }
        installHandler()
        return RegisterEventHotKey(UInt32(choice.key), UInt32(choice.mods), EventHotKeyID(signature: OSType(0x4856_4D48), id: 1),
                                   GetApplicationEventTarget(), 0, &hotKey) == noErr
    }

    func stop() {
        timer?.invalidate(); timer = nil; since = nil; spoiled = false
        watch?.invalidate(); watch = nil
        taps = DoubleTapRecognizer(); lastUp = nil; lastEdge = nil; otherKeyAt = nil
        if active { active = false; onCancel() }
        if let k = hotKey { UnregisterEventHotKey(k); hotKey = nil }
    }

    private static func now() -> Double { ProcessInfo.processInfo.systemUptime }

    /// Seconds since any key went down, anywhere.
    private static func sinceKeyDown() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown)
    }

    // Recording starts only after the modifiers have been held by themselves for a moment, and is abandoned when any other
    // key is pressed, so ordinary shortcuts that begin with the same modifiers do not start it. A shorter press is a tap.
    private func watchModifiers(_ carbon: Int) {
        var want: CGEventFlags = []
        if carbon & cmdKey != 0 { want.insert(.maskCommand) }
        if carbon & optionKey != 0 { want.insert(.maskAlternate) }
        if carbon & controlKey != 0 { want.insert(.maskControl) }
        if carbon & shiftKey != 0 { want.insert(.maskShift) }
        let every: CGEventFlags = [.maskCommand, .maskAlternate, .maskControl, .maskShift]
        timer = Timer.scheduledTimer(withTimeInterval: 0.04, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let held = CGEventSource.flagsState(.combinedSessionState).intersection(every) == want
                guard held else {
                    if self.since != nil {   // the modifiers went up
                        if self.taps.keyUp(at: Self.now()) == .doubleTap { self.onDoubleTap(false) }
                        self.lastUp = Date()
                    }
                    if self.active { self.active = false; self.onRelease(false) }
                    self.since = nil; self.spoiled = false
                    return
                }
                if self.since == nil {   // the modifiers went down
                    // modifiers make no key-down events, so a key-down since they last went up is another key
                    if let up = self.lastUp, Self.sinceKeyDown() < Date().timeIntervalSince(up) { _ = self.taps.otherKey() }
                    _ = self.taps.keyDown(at: Self.now())
                }
                let since = self.since ?? Date()
                self.since = since
                let heldFor = Date().timeIntervalSince(since)
                if Self.sinceKeyDown() < heldFor {
                    if !self.spoiled { _ = self.taps.otherKey() }
                    self.spoiled = true
                    if self.active { self.active = false; self.onCancel() }
                }
                if !self.spoiled && !self.active && heldFor >= TalkKeyTiming.holdSeconds { self.active = true; self.onPress() }
            }
        }
    }

    // MARK: key combination

    private func hotKeyPressed() {
        // another key went down since the first tap was let go: no double tap. The hot key's own press is a key-down too,
        // seen a moment before its event arrives here, so a key-down within 50 ms of this press is taken to be the hot key.
        if let k = otherKeyAt, k < Date().addingTimeInterval(-0.05) { _ = taps.otherKey() }
        stopWatch()
        _ = taps.keyDown(at: Self.now())
        onPress()
    }

    private func hotKeyReleased() {
        switch taps.keyUp(at: Self.now()) {
        case .doubleTap: onDoubleTap(true)
        default: onRelease(taps.awaitingSecondTap)
        }
        if taps.awaitingSecondTap { lastEdge = Date(); otherKeyAt = nil; startWatch() }
    }

    /// While a first tap waits for its second, looks for key-downs after its release (CGEventSource keeps only the newest,
    /// so the first one seen is kept).
    private func startWatch() {
        guard watch == nil else { return }
        watch = Timer.scheduledTimer(withTimeInterval: 0.02, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                let keyDownAt = Date().addingTimeInterval(-Self.sinceKeyDown())
                if self.otherKeyAt == nil, let edge = self.lastEdge, keyDownAt > edge { self.otherKeyAt = keyDownAt }
                _ = self.taps.tick(at: Self.now())
                if self.taps.isIdle { self.stopWatch() }
            }
        }
    }

    private func stopWatch() { watch?.invalidate(); watch = nil; otherKeyAt = nil; lastEdge = nil }

    private func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var types = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                     EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
        let me = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, user in
            guard let event, let user else { return noErr }
            let pressed = GetEventKind(event) == UInt32(kEventHotKeyPressed)
            let key = Unmanaged<TalkKey>.fromOpaque(user).takeUnretainedValue()
            DispatchQueue.main.async {
                MainActor.assumeIsolated { if pressed { key.hotKeyPressed() } else { key.hotKeyReleased() } }
            }
            return noErr
        }, 2, &types, me, nil)
    }
}
