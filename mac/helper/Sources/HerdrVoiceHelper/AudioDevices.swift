// The Mac's sound devices from CoreAudio, for the Audio group of the settings window, the microphone and the voice. A device
// is found by its UID each time it is needed: the numeric `AudioDeviceID` changes when it is plugged in again.
import CoreAudio
import Foundation
import HerdrVoiceHelperKit

@MainActor
final class CoreAudioDevices: AudioDeviceList {
    private nonisolated static let system = AudioObjectID(kAudioObjectSystemObject)
    /// What is listened to while the settings window is open: devices coming and going, and the two defaults.
    private nonisolated static let watched = [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultInputDevice,
                                  kAudioHardwarePropertyDefaultOutputDevice]
    private var listener: AudioObjectPropertyListenerBlock?

    nonisolated func devices() -> [AudioDevice] { Self.ids().compactMap(Self.device) }

    nonisolated func defaultDevice(_ role: AudioRole) -> AudioDevice? {
        let sel = role == .microphone ? kAudioHardwarePropertyDefaultInputDevice : kAudioHardwarePropertyDefaultOutputDevice
        guard let id: AudioDeviceID = Self.value(Self.system, sel), id != kAudioObjectUnknown else { return nil }
        return Self.device(id)
    }

    /// The current numeric id of a connected device with this UID that fits the role; nil when it is not connected.
    nonisolated func id(uid: String, for role: AudioRole) -> AudioDeviceID? {
        Self.ids().first { id in
            guard let d = Self.device(id), d.uid == uid, role.fits(d) else { return false }
            let alive: UInt32? = Self.value(id, kAudioDevicePropertyDeviceIsAlive)
            return alive != 0
        }
    }

    /// Calls `onChange` on the main thread when a device comes or goes or a default changes, until `stopWatching`.
    func watch(_ onChange: @escaping @MainActor () -> Void) {
        stopWatching()
        let block: AudioObjectPropertyListenerBlock = { _, _ in MainActor.assumeIsolated { onChange() } }
        for sel in Self.watched {
            var a = Self.address(sel)
            AudioObjectAddPropertyListenerBlock(Self.system, &a, .main, block)
        }
        listener = block
    }

    func stopWatching() {
        guard let block = listener else { return }
        for sel in Self.watched {
            var a = Self.address(sel)
            AudioObjectRemovePropertyListenerBlock(Self.system, &a, .main, block)
        }
        listener = nil
    }

    // MARK: CoreAudio reads

    private nonisolated static func address(_ sel: AudioObjectPropertySelector,
                                            _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    private nonisolated static func value<T>(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> T? where T: FixedWidthInteger {
        var a = address(sel)
        var v: T = 0
        var size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    private nonisolated static func string(_ id: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = address(sel)
        var v: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, &v) == noErr, let v else { return nil }
        return v.takeRetainedValue() as String
    }

    private nonisolated static func ids() -> [AudioDeviceID] {
        var a = address(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var out = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &out) == noErr else { return [] }
        return Array(out.prefix(Int(size) / MemoryLayout<AudioDeviceID>.size))
    }

    /// The number of channels the device has in one direction.
    private nonisolated static func channels(_ id: AudioDeviceID, _ scope: AudioObjectPropertyScope) -> Int {
        var a = address(kAudioDevicePropertyStreamConfiguration, scope)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &a, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &a, 0, nil, &size, raw) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private nonisolated static func device(_ id: AudioDeviceID) -> AudioDevice? {
        guard let uid = string(id, kAudioDevicePropertyDeviceUID), !uid.isEmpty else { return nil }
        return AudioDevice(uid: uid, name: string(id, kAudioObjectPropertyName) ?? uid,
                           hasInput: channels(id, kAudioObjectPropertyScopeInput) > 0,
                           hasOutput: channels(id, kAudioObjectPropertyScopeOutput) > 0)
    }
}
