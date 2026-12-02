// "Custom…" in the Talk Key menu: a small window that records a key of the person's own. Its keys are read by a local
// event monitor and judged by `TalkKeyRecorder` (Kit); every key event in the window is taken by it, so Escape, Tab or a
// Command shortcut do nothing else here. The app stops the talk key while this window is open.
import AppKit
import HerdrVoiceHelperKit

@MainActor
final class TalkKeyRecorderWindow: NSObject, NSWindowDelegate {
    /// The chosen key, to be put to use: nil when it is, else why not (it stays open).
    var onUse: (TalkKeyChoice) -> String? = { _ in nil }
    /// The window closed; true when a key was put to use.
    var onClose: (Bool) -> Void = { _ in }

    private let window: NSWindow
    private let keys = NSTextField(labelWithString: "")
    private let message = NSTextField(wrappingLabelWithString: "")
    private let useButton = NSButton(title: "Use This Key", target: nil, action: nil)
    private var recorder = TalkKeyRecorder()
    private var chosen: TalkKeyChoice?
    private var monitor: Any?
    private var changed = false
    private var previousApp: NSRunningApplication?
    private let current: TalkKeyChoice

    init(current: TalkKeyChoice) {
        self.current = current
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 210), styleMask: [.titled, .closable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Custom Talk Key"
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        build()
    }

    private func build() {
        guard let v = window.contentView else { return }
        let w = v.bounds.width, pad: CGFloat = 20
        let prompt = NSTextField(labelWithString: "Hold the keys you want to use, then let go.")
        prompt.font = .systemFont(ofSize: 13, weight: .medium)
        prompt.frame = NSRect(x: pad, y: 168, width: w - pad * 2, height: 20)
        let now = NSTextField(labelWithString: "In use now: \(current.title)")
        now.font = .systemFont(ofSize: 11); now.textColor = .secondaryLabelColor
        now.lineBreakMode = .byTruncatingTail
        now.frame = NSRect(x: pad, y: 148, width: w - pad * 2, height: 16)
        keys.font = .systemFont(ofSize: 20, weight: .medium)
        keys.alignment = .center
        keys.lineBreakMode = .byTruncatingTail
        keys.stringValue = "…"
        keys.textColor = .tertiaryLabelColor
        keys.frame = NSRect(x: pad, y: 104, width: w - pad * 2, height: 30)
        message.font = .systemFont(ofSize: 12); message.textColor = .secondaryLabelColor
        message.maximumNumberOfLines = 3
        message.stringValue = "For example Control+Option+K, F6, or two modifiers held by themselves. Escape closes this window without a change."
        message.frame = NSRect(x: pad, y: 52, width: w - pad * 2, height: 46)
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(cancelPressed))
        cancel.frame = NSRect(x: w - pad - 130 - 8 - 90, y: 12, width: 90, height: 30)
        useButton.target = self; useButton.action = #selector(usePressed)
        useButton.isEnabled = false
        useButton.frame = NSRect(x: w - pad - 130, y: 12, width: 130, height: 30)
        for s in [prompt, now, keys, message, cancel, useButton] as [NSView] { v.addSubview(s) }
    }

    func open() {
        if !window.isVisible {
            let front = NSWorkspace.shared.frontmostApplication
            previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
            // Called on the main thread; the event is read there and either taken or passed on.
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp, .flagsChanged]) { [weak self] e in
                let kind = e.type, code = Int(e.keyCode), flags = e.modifierFlags
                let repeated = kind == .keyDown && e.isARepeat
                let taken = MainActor.assumeIsolated { self?.take(kind, code: code, flags: flags, repeated: repeated) ?? false }
                return taken ? nil : e
            }
            window.center()
        }
        // The one place the helper becomes the active app: keys go only to the active app's key window.
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// True when the event is the recorder's (it then goes nowhere else).
    private func take(_ kind: NSEvent.EventType, code: Int, flags: NSEvent.ModifierFlags, repeated: Bool) -> Bool {
        guard window.isKeyWindow else { return false }
        let mods = Self.carbon(flags)
        let outcome: TalkKeyRecorder.Outcome
        switch kind {
        case .flagsChanged: outcome = recorder.handle(.modifiers(mods))
        case .keyDown:
            if repeated { return true }
            outcome = recorder.handle(.keyDown(code, mods: mods))
        case .keyUp: outcome = recorder.handle(.keyUp(code, mods: mods))
        default: return false
        }
        show(outcome)
        return true
    }

    private func show(_ o: TalkKeyRecorder.Outcome) {
        switch o {
        case .nothing: break
        case .holding(let words):
            keys.stringValue = words; keys.textColor = .labelColor
            chosen = nil; useButton.isEnabled = false
            message.stringValue = "Let go to choose these."
        case .done(.accepted(let c)):
            keys.stringValue = c.title; keys.textColor = .labelColor
            chosen = c; useButton.isEnabled = true
            message.stringValue = "Use This Key makes it the talk key. Or hold other keys."
        case .done(.refused(let why)):
            keys.textColor = .secondaryLabelColor
            chosen = nil; useButton.isEnabled = false
            message.stringValue = why
        case .escape:
            window.close()
        }
    }

    @objc private func usePressed() {
        guard let c = chosen else { return }
        if let why = onUse(c) {
            message.stringValue = why
            return
        }
        changed = true
        window.close()
    }

    @objc private func cancelPressed() { window.close() }

    func windowWillClose(_ n: Notification) {
        if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        recorder = TalkKeyRecorder()
        onClose(changed)
        previousApp?.activate()   // back to the app the person was in
        previousApp = nil
    }

    static func carbon(_ f: NSEvent.ModifierFlags) -> Int {
        var m = 0
        if f.contains(.control) { m |= TalkKeyChoice.Modifier.control }
        if f.contains(.option) { m |= TalkKeyChoice.Modifier.option }
        if f.contains(.shift) { m |= TalkKeyChoice.Modifier.shift }
        if f.contains(.command) { m |= TalkKeyChoice.Modifier.command }
        return m
    }
}
