// The system-wide talk key. Two kinds: modifiers held by themselves (Option+Command by default), read from the keyboard
// state a few times a second, which needs no permission; and an ordinary key combination, registered as a Carbon hot key,
// which reports both press and release.
import AppKit
import Carbon.HIToolbox

struct TalkKeyChoice {
    var title: String
    /// -1: the modifiers held by themselves, no other key.
    var key: Int
    /// Carbon modifier flags.
    var mods: Int

    static let all: [TalkKeyChoice] = [
        TalkKeyChoice(title: "Option+Command, held by themselves", key: -1, mods: optionKey | cmdKey),
        TalkKeyChoice(title: "Control+Command, held by themselves", key: -1, mods: controlKey | cmdKey),
        TalkKeyChoice(title: "Control+Option+Command+Space", key: kVK_Space, mods: controlKey | optionKey | cmdKey),
        TalkKeyChoice(title: "Control+Option+Space", key: kVK_Space, mods: controlKey | optionKey),
        TalkKeyChoice(title: "F5", key: kVK_F5, mods: 0),
    ]

    static let defaultsKey = "talkKey"
    static var savedIndex: Int {
        get { let i = UserDefaults.standard.integer(forKey: defaultsKey); return all.indices.contains(i) ? i : 0 }
        set { UserDefaults.standard.set(newValue, forKey: defaultsKey) }
    }
}

@MainActor
final class TalkKey {
    var onPress: () -> Void = {}
    var onRelease: () -> Void = {}
    /// Another key was pressed while the modifiers were held: an ordinary shortcut, not talking.
    var onCancel: () -> Void = {}

    private var timer: Timer?
    private var since: Date?
    private var active = false
    private var spoiled = false
    private var hotKey: EventHotKeyRef?
    private var handlerInstalled = false

    /// Starts listening for `choice`, replacing what was listened for before. False when the combination is taken.
    @discardableResult
    func listen(_ choice: TalkKeyChoice) -> Bool {
        stop()
        if choice.key == -1 { watchModifiers(choice.mods); return true }
        installHandler()
        return RegisterEventHotKey(UInt32(choice.key), UInt32(choice.mods), EventHotKeyID(signature: OSType(0x4856_4D48), id: 1),
                                   GetApplicationEventTarget(), 0, &hotKey) == noErr
    }

    func stop() {
        timer?.invalidate(); timer = nil; since = nil; spoiled = false
        if active { active = false; onCancel() }
        if let k = hotKey { UnregisterEventHotKey(k); hotKey = nil }
    }

    // Recording starts only after the modifiers have been held by themselves for a moment, and is abandoned when any other
    // key is pressed, so ordinary shortcuts that begin with the same modifiers do not start it.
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
                    if self.active { self.active = false; self.onRelease() }
                    self.since = nil; self.spoiled = false
                    return
                }
                let since = self.since ?? Date()
                self.since = since
                let heldFor = Date().timeIntervalSince(since)
                if CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < heldFor {
                    self.spoiled = true
                    if self.active { self.active = false; self.onCancel() }
                }
                if !self.spoiled && !self.active && heldFor >= 0.35 { self.active = true; self.onPress() }
            }
        }
    }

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
            DispatchQueue.main.async { MainActor.assumeIsolated { if pressed { key.onPress() } else { key.onRelease() } } }
            return noErr
        }, 2, &types, me, nil)
    }
}
