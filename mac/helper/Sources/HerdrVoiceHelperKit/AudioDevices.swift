import Foundation

// Which microphone the helper records from and which speaker it reads lines through. The choice is kept by the device's
// CoreAudio UID (its numeric id changes) with the name it had, so a device that is unplugged stays chosen and is used again
// when it comes back; until then the system default is used. No stored choice is the system default. The app supplies the
// connected devices (CoreAudio); the rules here are tested with a list made up in the tests.

/// A sound device as CoreAudio lists it.
public struct AudioDevice: Equatable, Sendable {
    /// CoreAudio's `kAudioDevicePropertyDeviceUID`: stays the same across plugging in and restarts.
    public var uid: String
    public var name: String
    public var hasInput: Bool
    public var hasOutput: Bool
    public init(uid: String, name: String, hasInput: Bool, hasOutput: Bool) {
        self.uid = uid; self.name = name; self.hasInput = hasInput; self.hasOutput = hasOutput
    }
}

/// What a device is chosen for.
public enum AudioRole: String, CaseIterable, Sendable {
    case microphone, speaker

    /// The pop-up's label.
    public var title: String { self == .microphone ? "Microphone" : "Speaker" }
    /// The settings key the choice is kept under.
    public var storeKey: String { self == .microphone ? "microphoneDevice" : "speakerDevice" }
    /// Microphones need input channels, speakers output channels.
    public func fits(_ d: AudioDevice) -> Bool { self == .microphone ? d.hasInput : d.hasOutput }
}

/// A stored choice: the device's UID and the name it had when it was chosen (shown while it is not connected).
public struct AudioDeviceChoice: Equatable, Sendable {
    public var uid: String
    public var name: String
    public init(uid: String, name: String) { self.uid = uid; self.name = name }
}

/// The devices connected now, from CoreAudio in the app and made up in the tests.
public protocol AudioDeviceList {
    /// Every connected device.
    func devices() -> [AudioDevice]
    /// The system's default device for recording or for sound out; nil when there is none.
    func defaultDevice(_ role: AudioRole) -> AudioDevice?
}

/// No devices at all: what the settings window shows when the app gave no list.
public struct NoAudioDevices: AudioDeviceList {
    public init() {}
    public func devices() -> [AudioDevice] { [] }
    public func defaultDevice(_ role: AudioRole) -> AudioDevice? { nil }
}

/// Which device a recording or a line uses.
public enum AudioDeviceUse: Equatable, Sendable {
    /// Nothing is chosen.
    case systemDefault
    /// The chosen device, connected now.
    case device(AudioDevice)
    /// The chosen device is not connected: the system default until it comes back.
    case defaultBecauseMissing(AudioDeviceChoice)

    /// The device to ask CoreAudio for; nil means the system default.
    public var uid: String? { if case .device(let d) = self { return d.uid } else { return nil } }

    /// For the event log; nil when nothing is chosen (no line is written then).
    public var words: String? {
        switch self {
        case .systemDefault: return nil
        case .device(let d): return "\(d.name) (chosen)"
        case .defaultBecauseMissing(let c): return "the system default (\(c.name) is chosen but not connected)"
        }
    }

    /// The stored choice against the devices connected now. Matched by UID only: two devices may share a name.
    public static func resolve(_ role: AudioRole, stored: AudioDeviceChoice?, devices: [AudioDevice]) -> AudioDeviceUse {
        guard let stored else { return .systemDefault }
        if let d = devices.first(where: { $0.uid == stored.uid && role.fits($0) }) { return .device(d) }
        return .defaultBecauseMissing(stored)
    }
}

/// The choice in the settings, under `AudioRole.storeKey` as `{uid, name}`; absent is the system default.
public enum AudioDeviceSetting {
    public static func stored(_ role: AudioRole, _ store: SettingsStore) -> AudioDeviceChoice? {
        guard let d = store.object(forKey: role.storeKey) as? [String: Any], let uid = d["uid"] as? String, !uid.isEmpty else {
            return nil
        }
        return AudioDeviceChoice(uid: uid, name: d["name"] as? String ?? uid)
    }

    /// Keeps the choice; nil (the system default) removes it.
    public static func set(_ choice: AudioDeviceChoice?, _ role: AudioRole, _ store: SettingsStore) {
        guard let choice else { store.set(nil, forKey: role.storeKey); return }
        store.set(["uid": choice.uid, "name": choice.name], forKey: role.storeKey)
    }

    /// What a recording or a line uses now.
    public static func use(_ role: AudioRole, _ store: SettingsStore, _ list: AudioDeviceList) -> AudioDeviceUse {
        AudioDeviceUse.resolve(role, stored: stored(role, store), devices: list.devices())
    }
}

/// One item of a device pop-up.
public enum AudioDeviceItem: Equatable, Sendable {
    case systemDefault
    case device(AudioDeviceChoice)
}

/// A device pop-up in the settings window: `System default (<name>)`, then every connected device that fits, by name, and a
/// chosen device that is not connected as `<name> (not connected)`. Two devices with the same name are told apart by a number.
public struct AudioDevicePopUp: Equatable, Sendable {
    public var titles: [String]
    public var items: [AudioDeviceItem]
    public var selected: Int
    public var use: AudioDeviceUse

    public static func make(_ role: AudioRole, stored: AudioDeviceChoice?, devices: [AudioDevice],
                            defaultDevice: AudioDevice?) -> AudioDevicePopUp {
        let fitting = devices.filter(role.fits).sorted {
            let c = $0.name.localizedStandardCompare($1.name)
            return c == .orderedSame ? $0.uid < $1.uid : c == .orderedAscending
        }
        var titles = [defaultDevice.map { "System default (\($0.name))" } ?? "System default"]
        var items: [AudioDeviceItem] = [.systemDefault]
        var seen: [String: Int] = [:]
        for d in fitting {
            seen[d.name, default: 0] += 1
            let n = seen[d.name]!
            titles.append(n == 1 ? d.name : "\(d.name) (\(n))")
            items.append(.device(AudioDeviceChoice(uid: d.uid, name: d.name)))
        }
        let use = AudioDeviceUse.resolve(role, stored: stored, devices: fitting)
        var selected = 0
        switch use {
        case .systemDefault: break
        case .device(let d): selected = items.firstIndex(of: .device(AudioDeviceChoice(uid: d.uid, name: d.name))) ?? 0
        case .defaultBecauseMissing(let c):
            titles.append("\(c.name) (not connected)")
            items.append(.device(c))
            selected = items.count - 1
        }
        return AudioDevicePopUp(titles: titles, items: items, selected: selected, use: use)
    }

    public static func make(_ role: AudioRole, store: SettingsStore, list: AudioDeviceList) -> AudioDevicePopUp {
        make(role, stored: AudioDeviceSetting.stored(role, store), devices: list.devices(), defaultDevice: list.defaultDevice(role))
    }

    /// The item behind the pop-up's index; nil when there is none.
    public func item(at index: Int) -> AudioDeviceItem? { items.indices.contains(index) ? items[index] : nil }
}

extension AudioDeviceSetting {
    /// An item picked in the pop-up: the system default clears the choice; a device (connected or not) is kept.
    public static func pick(_ item: AudioDeviceItem, _ role: AudioRole, _ store: SettingsStore) {
        switch item {
        case .systemDefault: set(nil, role, store)
        case .device(let c): set(c, role, store)
        }
    }
}
