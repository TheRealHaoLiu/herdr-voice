// The floating panel's right-click menu: Mute, Pin This Mac, the status lines, the server's group, Settings… and Quit. It is the helper's only
// menu (there is no menu-bar item). What it holds is `PanelMenu.items` (Kit); this file only makes the AppKit menu.
import AppKit
import HerdrVoiceHelperKit

@MainActor
final class RightClickMenu: NSObject {
    /// The items as they are now (read each time the menu opens).
    var items: () -> [PanelMenuItem] = { [] }
    var onAction: (PanelMenuAction) -> Void = { _ in }

    private static let actions: [PanelMenuAction] = [.mute, .pin, .settings, .quit, .server, .openPage, .connectDevice, .fixHook]

    /// Opens the menu at the click. A context menu of a non-activating panel: the helper does not become the active app.
    func open(with event: NSEvent, for view: NSView) {
        NSMenu.popUpContextMenu(build(), with: event, for: view)
    }

    func build() -> NSMenu {
        let m = NSMenu()
        m.autoenablesItems = false
        for item in items() {
            switch item {
            case .separator: m.addItem(.separator())
            case .info(let text):
                let i = NSMenuItem(title: text.count > 90 ? String(text.prefix(88)) + "…" : text, action: nil, keyEquivalent: "")
                i.isEnabled = false
                m.addItem(i)
            case .toggle(let title, let on, let action):
                let i = entry(title, action)
                i.state = on ? .on : .off
                m.addItem(i)
            case .action(let title, let action):
                m.addItem(entry(title, action))
            }
        }
        return m
    }

    private func entry(_ title: String, _ action: PanelMenuAction) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: #selector(picked(_:)), keyEquivalent: "")
        i.target = self
        i.tag = Self.actions.firstIndex(of: action) ?? -1
        return i
    }

    @objc private func picked(_ i: NSMenuItem) {
        guard Self.actions.indices.contains(i.tag) else { return }
        onAction(Self.actions[i.tag])
    }
}
