@testable import HerdrVoiceHelperKit
import XCTest

/// The Audio group: which microphone and which speaker, kept by UID, and what each pop-up shows. Device names are made up.
final class AudioDevicesTests: XCTestCase {
    typealias Store = SettingsModelTests.Store

    /// A device list as a test sets it.
    final class FakeDevices: AudioDeviceList {
        var list: [AudioDevice]
        var defaults: [AudioRole: AudioDevice] = [:]
        init(_ list: [AudioDevice]) { self.list = list }
        func devices() -> [AudioDevice] { list }
        func defaultDevice(_ role: AudioRole) -> AudioDevice? { defaults[role] }
    }

    static let laptopMic = AudioDevice(uid: "BuiltInMic", name: "Laptop Microphone", hasInput: true, hasOutput: false)
    static let laptopSpeakers = AudioDevice(uid: "BuiltInSpeakers", name: "Laptop Speakers", hasInput: false, hasOutput: true)
    static let deskMic = AudioDevice(uid: "usb-desk-mic-01", name: "Desk Mic", hasInput: true, hasOutput: false)
    static let headset = AudioDevice(uid: "aa-bb-cc:both", name: "Example Headset", hasInput: true, hasOutput: true)
    static let monitor = AudioDevice(uid: "display-17", name: "Example Monitor", hasInput: false, hasOutput: true)

    func rig(_ extra: [AudioDevice] = []) -> FakeDevices {
        let d = FakeDevices([Self.laptopMic, Self.laptopSpeakers, Self.deskMic, Self.headset, Self.monitor] + extra)
        d.defaults = [.microphone: Self.laptopMic, .speaker: Self.laptopSpeakers]
        return d
    }

    func snapshot(_ s: Store, _ d: AudioDeviceList) -> SettingsSnapshot {
        SettingsSnapshot.make(store: s, muted: false, pinned: false, speechModel: "m", serverSpeech: "s", deviceId: "mac-0123456789",
                              logPath: "/state/events.log", audio: d)
    }

    func testNoStoredChoiceIsTheSystemDefault() {
        let v = snapshot(Store(), rig())
        XCTAssertEqual(v.microphone.titles, ["System default (Laptop Microphone)", "Desk Mic", "Example Headset", "Laptop Microphone"])
        XCTAssertEqual(v.microphone.selected, 0)
        XCTAssertEqual(v.microphone.use, .systemDefault)
        XCTAssertNil(v.microphone.use.uid)
        XCTAssertNil(v.microphone.use.words, "nothing chosen: no event-log line")
        XCTAssertEqual(v.speaker.titles, ["System default (Laptop Speakers)", "Example Headset", "Example Monitor", "Laptop Speakers"])
        XCTAssertEqual(v.speaker.selected, 0)
        XCTAssertEqual(v.speaker.use, .systemDefault)
        // no default device at all
        let none = snapshot(Store(), FakeDevices([]))
        XCTAssertEqual(none.microphone.titles, ["System default"])
        XCTAssertEqual(none.speaker.items, [.systemDefault])
    }

    func testAStoredDeviceThatIsConnectedIsSelectedAndUsed() {
        let s = Store(), d = rig()
        AudioDeviceSetting.pick(snapshot(s, d).microphone.item(at: 1)!, .microphone, s)   // Desk Mic
        AudioDeviceSetting.pick(.device(AudioDeviceChoice(uid: Self.monitor.uid, name: Self.monitor.name)), .speaker, s)
        let v = snapshot(s, d)
        XCTAssertEqual(v.microphone.selected, 1)
        XCTAssertEqual(v.microphone.titles[1], "Desk Mic")
        XCTAssertEqual(v.microphone.use, .device(Self.deskMic))
        XCTAssertEqual(v.microphone.use.uid, "usb-desk-mic-01")
        XCTAssertEqual(v.microphone.use.words, "Desk Mic (chosen)")
        XCTAssertEqual(v.speaker.titles[v.speaker.selected], "Example Monitor")
        XCTAssertEqual(AudioDeviceSetting.use(.speaker, s, d), .device(Self.monitor))
        XCTAssertEqual(s.values["microphoneDevice"] as? [String: String], ["uid": "usb-desk-mic-01", "name": "Desk Mic"],
                       "kept by UID and name, never by the numeric id")
    }

    func testAMissingDeviceStaysListedAndSelectedAndIsUsedAgainWhenItReturns() {
        let s = Store(), d = rig()
        AudioDeviceSetting.set(AudioDeviceChoice(uid: Self.deskMic.uid, name: Self.deskMic.name), .microphone, s)
        d.list.removeAll { $0.uid == Self.deskMic.uid }   // unplugged
        var v = snapshot(s, d)
        XCTAssertEqual(v.microphone.titles, ["System default (Laptop Microphone)", "Example Headset", "Laptop Microphone",
                                             "Desk Mic (not connected)"])
        XCTAssertEqual(v.microphone.selected, 3)
        XCTAssertEqual(v.microphone.use, .defaultBecauseMissing(AudioDeviceChoice(uid: "usb-desk-mic-01", name: "Desk Mic")))
        XCTAssertNil(v.microphone.use.uid, "the system default is used meanwhile")
        XCTAssertEqual(v.microphone.use.words, "the system default (Desk Mic is chosen but not connected)")
        XCTAssertEqual(v.microphone.item(at: 3), .device(AudioDeviceChoice(uid: "usb-desk-mic-01", name: "Desk Mic")))
        XCTAssertNotNil(AudioDeviceSetting.stored(.microphone, s), "an unplug does not forget the choice")
        // picking the missing item again keeps it
        AudioDeviceSetting.pick(v.microphone.item(at: 3)!, .microphone, s)
        XCTAssertEqual(AudioDeviceSetting.stored(.microphone, s)?.uid, "usb-desk-mic-01")
        // plugged in again, with a new numeric id that the helper never stored: used again
        d.list.append(Self.deskMic)
        v = snapshot(s, d)
        XCTAssertEqual(v.microphone.use, .device(Self.deskMic))
        XCTAssertEqual(v.microphone.titles[v.microphone.selected], "Desk Mic")
        XCTAssertFalse(v.microphone.titles.contains { $0.hasSuffix("(not connected)") })
    }

    func testEachListHasOnlyDevicesThatFitAndSameNamesAreToldApartByUID() {
        let twinA = AudioDevice(uid: "usb-twin-A", name: "USB Audio", hasInput: true, hasOutput: true)
        let twinB = AudioDevice(uid: "usb-twin-B", name: "USB Audio", hasInput: true, hasOutput: true)
        let s = Store(), d = rig([twinB, twinA])
        var v = snapshot(s, d)
        XCTAssertFalse(v.speaker.titles.contains("Desk Mic"), "input only: never a speaker")
        XCTAssertFalse(v.speaker.titles.contains("Laptop Microphone"))
        XCTAssertFalse(v.microphone.titles.contains("Example Monitor"), "output only: never a microphone")
        XCTAssertFalse(v.microphone.titles.contains("Laptop Speakers"))
        XCTAssertTrue(v.microphone.titles.contains("Example Headset") && v.speaker.titles.contains("Example Headset"))
        // both twins are listed, in UID order, and each item stands for its own UID
        let first = v.speaker.titles.firstIndex(of: "USB Audio")!, second = v.speaker.titles.firstIndex(of: "USB Audio (2)")!
        XCTAssertEqual(v.speaker.item(at: first), .device(AudioDeviceChoice(uid: "usb-twin-A", name: "USB Audio")))
        XCTAssertEqual(v.speaker.item(at: second), .device(AudioDeviceChoice(uid: "usb-twin-B", name: "USB Audio")))
        AudioDeviceSetting.pick(v.speaker.item(at: second)!, .speaker, s)
        v = snapshot(s, d)
        XCTAssertEqual(v.speaker.selected, second)
        XCTAssertEqual(v.speaker.use, .device(twinB))
        // a microphone choice is not taken for a speaker, even with the same UID stored under the other role
        AudioDeviceSetting.set(AudioDeviceChoice(uid: Self.deskMic.uid, name: Self.deskMic.name), .speaker, s)
        XCTAssertEqual(AudioDeviceSetting.use(.speaker, s, d),
                       .defaultBecauseMissing(AudioDeviceChoice(uid: "usb-desk-mic-01", name: "Desk Mic")))
    }

    func testTheChoiceIsRememberedByANewRead() {
        let s = Store(), d = rig()
        AudioDeviceSetting.pick(.device(AudioDeviceChoice(uid: Self.headset.uid, name: Self.headset.name)), .microphone, s)
        AudioDeviceSetting.pick(.device(AudioDeviceChoice(uid: Self.headset.uid, name: Self.headset.name)), .speaker, s)
        // the next launch: a new store holding only what was written
        let later = Store()
        later.values = s.values
        let v = snapshot(later, rig())
        XCTAssertEqual(v.microphone.use, .device(Self.headset))
        XCTAssertEqual(v.speaker.use, .device(Self.headset))
        XCTAssertEqual(v.microphone.titles[v.microphone.selected], "Example Headset")
        XCTAssertEqual(v.speaker.titles[v.speaker.selected], "Example Headset")
        // a stored value that is not a choice is the system default
        later.values["speakerDevice"] = "not a choice"
        XCTAssertEqual(snapshot(later, rig()).speaker.use, .systemDefault)
    }

    func testPickingTheSystemDefaultClearsTheChoice() {
        let s = Store(), d = rig()
        AudioDeviceSetting.pick(.device(AudioDeviceChoice(uid: Self.deskMic.uid, name: Self.deskMic.name)), .microphone, s)
        XCTAssertNotNil(s.values["microphoneDevice"])
        AudioDeviceSetting.pick(snapshot(s, d).microphone.item(at: 0)!, .microphone, s)
        XCTAssertNil(s.values["microphoneDevice"])
        XCTAssertEqual(snapshot(s, d).microphone.selected, 0)
        XCTAssertEqual(snapshot(s, d).microphone.use, .systemDefault)
        XCTAssertNil(snapshot(s, d).microphone.item(at: 99))
    }
}
