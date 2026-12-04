import Foundation

// What the panel's right-click menu and the settings window show, made from the settings and the app's state, so the
// order and the words are tested without AppKit. What each control does goes through the app's own code paths.

/// What a menu item does.
public enum PanelMenuAction: Equatable, Sendable {
    case mute, pin, settings, quit
    /// The server on or off (the same as the settings window's switch).
    case server
    case openPage
    case connectDevice
    /// The first voice hook that needs the person (`HostUpkeep.findings`): show the change, then apply it.
    case fixHook
}

public enum PanelMenuItem: Equatable, Sendable {
    /// A setting with a tick.
    case toggle(String, on: Bool, PanelMenuAction)
    /// A status line (shown disabled).
    case info(String)
    case action(String, PanelMenuAction)
    case separator
}

/// The server's group in the menu: its switch and its short status line.
public struct ServerMenuLine: Equatable, Sendable {
    public var on: Bool
    public var status: String
    public init(on: Bool, status: String) { self.on = on; self.status = status }
}

public enum PanelMenu {
    public static let pinTitle = "Pin This Mac (it speaks for every thread)"
    public static let herdrNotRunning = "Herdr is not running"
    public static let openPageTitle = "Open the Web Page"
    public static let connectTitle = "Connect a Device…"
    public static let fixHookTitle = "Fix the Voice Hook…"

    /// Mute first, then pin, the status lines ("Herdr is not running" first while it stands, then a voice hook that needs
    /// the person, with its Fix item, else the hook's status), the server's own group when
    /// there is one (its switch, its status, the web page, connecting a device), Settings… and Quit.
    public static func items(muted: Bool, pinned: Bool, key: TalkKeyChoice, speechModel: String, serverSpeech: String,
                             notice: String?, herdrNotRunning: Bool = false, server: ServerMenuLine? = nil,
                             hook: String? = nil, hookStatus: String? = nil) -> [PanelMenuItem] {
        var out: [PanelMenuItem] = [.toggle("Mute", on: muted, .mute), .toggle(pinTitle, on: pinned, .pin), .separator]
        if herdrNotRunning { out.append(.info(Self.herdrNotRunning)) }
        if let hook { out += [.info(hook), .action(fixHookTitle, .fixHook)] } else if let hookStatus { out.append(.info(hookStatus)) }
        out += [.info("Hold \(key.shortTitle) to talk"), .info(speechModel), .info(serverSpeech)]
        if let notice { out.append(.info(notice)) }
        out.append(.separator)
        if let server {
            out += [.toggle("Server", on: server.on, .server), .info(server.status), .action(openPageTitle, .openPage),
                    .action(connectTitle, .connectDevice), .separator]
        }
        out += [.action("Settings…", .settings), .separator, .action("Quit Herdr Voice", .quit)]
        return out
    }
}

/// What the settings window shows.
public struct SettingsSnapshot: Equatable, Sendable {
    /// The talk key pop-up: the five presets, then the person's own key when one is stored.
    public var keyChoices: [TalkKeyChoice]
    /// The item of the key in use.
    public var keySelected: Int?
    /// The key in use, in words.
    public var keyInUse: String
    public var muted: Bool
    public var pinned: Bool
    public var speechModel: String
    public var serverSpeech: String
    public var deviceId: String
    public var logPath: String
    public var server: ServerSection
    /// The Audio group's pop-ups.
    public var microphone: AudioDevicePopUp
    public var speaker: AudioDevicePopUp

    /// The talk key's gestures, shown under the key in use.
    public static let doubleTapNote = "Double tap: send now. A message sent while the agent is working waits for its step to "
        + "end; tap the talk key twice quickly to make the agent take it at once."
    public static let voiceNote = "Lines are read in the Mac's system voice. Choose it in System Settings, Accessibility, Read & Speak."
    /// Under the Audio group.
    public static let audioNote = "A choice applies from the next recording and the next line."

    public static func make(store: SettingsStore, muted: Bool, pinned: Bool, speechModel: String, serverSpeech: String,
                            deviceId: String, logPath: String, server: ServerSection = .off,
                            audio: AudioDeviceList = NoAudioDevices()) -> SettingsSnapshot {
        var choices = TalkKeyChoice.presets
        if let mine = TalkKeySetting.custom(store), !choices.contains(mine) { choices.append(mine) }
        let current = TalkKeySetting.current(store)
        return SettingsSnapshot(keyChoices: choices, keySelected: choices.firstIndex(of: current),
                                keyInUse: "In use: \(current.title)", muted: muted, pinned: pinned, speechModel: speechModel,
                                serverSpeech: serverSpeech, deviceId: deviceId, logPath: logPath, server: server,
                                microphone: .make(.microphone, store: store, list: audio),
                                speaker: .make(.speaker, store: store, list: audio))
    }

    /// The key the pop-up's item stands for.
    public func choice(at index: Int) -> TalkKeyChoice? { keyChoices.indices.contains(index) ? keyChoices[index] : nil }

    /// The device pop-up for a role.
    public func popUp(_ role: AudioRole) -> AudioDevicePopUp { role == .microphone ? microphone : speaker }
}
