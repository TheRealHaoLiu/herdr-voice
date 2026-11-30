// The menu-bar item: what the helper is doing, the speech worker for the server, mute, pin this device, the talk key, quit.
import AppKit
import HerdrVoiceHelperKit

@MainActor
final class MenuBar: NSObject, NSMenuDelegate {
    private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    private let menu = NSMenu()
    let client: VoiceClient
    var speechState: () -> String = { "" }
    /// "Speech for the server: on" and the like.
    var workerState: () -> String = { "" }
    var onTalkKey: (Int) -> Void = { _ in }

    init(client: VoiceClient) {
        self.client = client
        super.init()
        menu.delegate = self
        item.menu = menu
        refresh()
    }

    /// The icon follows what the helper is doing.
    func refresh() {
        let symbol: String
        switch client.phase {
        case .starting, .recording: symbol = "mic.fill"
        case .hearing: symbol = "ellipsis.circle"
        case .idle: symbol = client.muted ? "speaker.slash" : "waveform"
        }
        let image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Herdr Voice")
        image?.isTemplate = true
        item.button?.image = image
        item.button?.toolTip = "Herdr Voice: hold \(TalkKeyChoice.all[TalkKeyChoice.savedIndex].title) to talk to the agent selected in Herdr"
    }

    func menuNeedsUpdate(_ m: NSMenu) {
        m.removeAllItems()
        m.addItem(info("Hold \(TalkKeyChoice.all[TalkKeyChoice.savedIndex].title) to talk"))
        m.addItem(info(speechState()))
        m.addItem(info(workerState()))
        if let n = client.lastNotice { m.addItem(info(n)) }
        m.addItem(.separator())
        let mute = NSMenuItem(title: "Mute", action: #selector(toggleMute), keyEquivalent: "")
        mute.target = self; mute.state = client.muted ? .on : .off
        m.addItem(mute)
        let pin = NSMenuItem(title: "Pin This Mac (it speaks for every thread)", action: #selector(togglePin), keyEquivalent: "")
        pin.target = self; pin.state = client.isPinned ? .on : .off
        m.addItem(pin)
        let keys = NSMenuItem(title: "Talk Key", action: nil, keyEquivalent: "")
        let km = NSMenu()
        for (n, c) in TalkKeyChoice.all.enumerated() {
            let i = NSMenuItem(title: c.title, action: #selector(pickKey(_:)), keyEquivalent: "")
            i.target = self; i.tag = n; i.state = n == TalkKeyChoice.savedIndex ? .on : .off
            km.addItem(i)
        }
        keys.submenu = km
        m.addItem(keys)
        m.addItem(.separator())
        m.addItem(NSMenuItem(title: "Quit Herdr Voice", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    private func info(_ text: String) -> NSMenuItem {
        let i = NSMenuItem(title: text.count > 90 ? String(text.prefix(88)) + "…" : text, action: nil, keyEquivalent: "")
        i.isEnabled = false
        return i
    }

    @objc private func toggleMute() {
        client.setMuted(!client.muted)
        UserDefaults.standard.set(client.muted, forKey: "muted")
        refresh()
    }

    @objc private func togglePin() {
        let on = !client.isPinned
        Task { await client.setPinned(on); refresh() }
    }

    @objc private func pickKey(_ i: NSMenuItem) { onTalkKey(i.tag); refresh() }
}
