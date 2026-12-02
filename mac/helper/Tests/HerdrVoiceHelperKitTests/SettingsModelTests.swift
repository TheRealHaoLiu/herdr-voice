@testable import HerdrVoiceHelperKit
import XCTest

/// What the panel's menu and the settings window show.
final class SettingsModelTests: XCTestCase {
    final class Store: SettingsStore {
        var values: [String: Any] = [:]
        func object(forKey key: String) -> Any? { values[key] }
        func set(_ value: Any?, forKey key: String) { values[key] = value }
    }

    func testTheMenuHasMuteFirst() {
        let items = PanelMenu.items(muted: true, pinned: false, key: TalkKeyChoice.presets[0], speechModel: "Speech model: ready",
                                    serverSpeech: "Speech for the server: on", notice: "Nothing was sent.")
        XCTAssertEqual(items, [
            .toggle("Mute", on: true, .mute), .toggle(PanelMenu.pinTitle, on: false, .pin), .separator,
            .info("Hold Option+Command to talk"), .info("Speech model: ready"), .info("Speech for the server: on"),
            .info("Nothing was sent."), .separator, .action("Settings…", .settings), .separator, .action("Quit Herdr Voice", .quit),
        ])
        let quiet = PanelMenu.items(muted: false, pinned: true, key: TalkKeyChoice.presets[4], speechModel: "m", serverSpeech: "s", notice: nil)
        XCTAssertEqual(quiet[0], .toggle("Mute", on: false, .mute))
        XCTAssertEqual(quiet[1], .toggle(PanelMenu.pinTitle, on: true, .pin))
        XCTAssertEqual(quiet[3], .info("Hold F5 to talk"))
        XCTAssertFalse(quiet.contains { if case .info(let t) = $0 { return t.isEmpty } else { return false } })
        XCTAssertFalse(quiet.contains { if case .toggle(let t, _, _) = $0 { return t.contains("Indicator") } else { return false } })
    }

    func snapshot(_ s: Store) -> SettingsSnapshot {
        SettingsSnapshot.make(store: s, muted: false, pinned: true, speechModel: "Speech model: ready", serverSpeech: "Speech for the server: on",
                              deviceId: "mac-0123456789", logPath: "/state/events.log")
    }

    func testTheKeyPopUpHasThePresetsThenTheOwnKey() {
        let s = Store()
        var v = snapshot(s)
        XCTAssertEqual(v.keyChoices, TalkKeyChoice.presets)
        XCTAssertEqual(v.keySelected, 0)
        XCTAssertEqual(v.keyInUse, "In use: Option+Command, held by themselves")
        let mine = TalkKeyChoice(key: 0x28, mods: TalkKeyChoice.Modifier.control | TalkKeyChoice.Modifier.option)
        TalkKeySetting.useCustom(mine, s)
        v = snapshot(s)
        XCTAssertEqual(v.keyChoices.count, 6)
        XCTAssertEqual(v.keySelected, 5)
        XCTAssertEqual(v.keyInUse, "In use: Control+Option+K")
        // picking an item goes through the same setting the recorder uses
        TalkKeySetting.useCustom(v.choice(at: 3)!, s)
        v = snapshot(s)
        XCTAssertEqual(v.keySelected, 3)
        XCTAssertEqual(v.keyChoices.count, 6, "the own key stays in the list")
        XCTAssertNil(v.choice(at: 9))
        XCTAssertTrue(v.pinned); XCTAssertFalse(v.muted)
        XCTAssertEqual(v.logPath, "/state/events.log")
    }
}
