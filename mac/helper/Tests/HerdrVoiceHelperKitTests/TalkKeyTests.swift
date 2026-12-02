import Carbon.HIToolbox
@testable import HerdrVoiceHelperKit
import XCTest

/// The talk key choice: its names, what the recorder accepts, and how it is kept in the settings.
final class TalkKeyTests: XCTestCase {
    typealias C = TalkKeyChoice
    let ctrl = C.Modifier.control, opt = C.Modifier.option, cmd = C.Modifier.command, shift = C.Modifier.shift

    func testTheNumbersAreCarbons() {
        XCTAssertEqual(C.Modifier.command, cmdKey)
        XCTAssertEqual(C.Modifier.shift, shiftKey)
        XCTAssertEqual(C.Modifier.option, optionKey)
        XCTAssertEqual(C.Modifier.control, controlKey)
        let carbon: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F", kVK_ANSI_G: "G",
            kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L", kVK_ANSI_M: "M", kVK_ANSI_N: "N",
            kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R", kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U",
            kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X", kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
            kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6",
            kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9", kVK_ANSI_Keypad0: "Keypad 0", kVK_ANSI_Keypad9: "Keypad 9",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
            kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
            kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20",
            kVK_LeftArrow: "Left Arrow", kVK_RightArrow: "Right Arrow", kVK_UpArrow: "Up Arrow", kVK_DownArrow: "Down Arrow",
            kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Escape: "Escape", kVK_Delete: "Delete",
            kVK_ForwardDelete: "Forward Delete", kVK_Home: "Home", kVK_End: "End", kVK_PageUp: "Page Up", kVK_PageDown: "Page Down",
            kVK_ANSI_KeypadEnter: "Keypad Enter",
        ]
        for (code, name) in carbon { XCTAssertEqual(C.keyName(code), name, "key code \(code)") }
        for code in [kVK_Command, kVK_Shift, kVK_Option, kVK_Control, kVK_RightCommand, kVK_RightShift, kVK_RightOption,
                     kVK_RightControl, kVK_CapsLock, kVK_Function] {
            XCTAssertTrue(C.Code.modifierKeys.contains(code), "modifier key \(code)")
        }
        XCTAssertEqual(C.Code.escape, kVK_Escape)
    }

    func testOtherKeysAreNamedByTheirCode() {
        XCTAssertEqual(C.keyName(kVK_ANSI_Comma), "key \(kVK_ANSI_Comma)")
        XCTAssertEqual(C.keyName(123), "Left Arrow")
        XCTAssertEqual(C.keyName(200), "key 200")
    }

    func testThePresetsKeepTheirTitlesAndOrder() {
        XCTAssertEqual(C.presets.map(\.title), ["Option+Command, held by themselves", "Control+Command, held by themselves",
                                                "Control+Option+Command+Space", "Control+Option+Space", "F5"])
        XCTAssertEqual(C.presets[0].shortTitle, "Option+Command")
        XCTAssertEqual(C(key: kVK_ANSI_K, mods: ctrl | opt | shift | cmd).title, "Control+Option+Shift+Command+K")
        XCTAssertTrue(C.presets.allSatisfy(\.isValid))
    }

    // MARK: what is accepted

    func testAKeyWithControlOptionOrCommandIsAccepted() {
        XCTAssertEqual(C.judge(key: kVK_ANSI_K, mods: ctrl | opt), .accepted(C(key: kVK_ANSI_K, mods: ctrl | opt)))
        XCTAssertEqual(C.judge(key: kVK_ANSI_K, mods: cmd | shift), .accepted(C(key: kVK_ANSI_K, mods: cmd | shift)))
        XCTAssertEqual(C.judge(key: kVK_F6, mods: opt), .accepted(C(key: kVK_F6, mods: opt)))
        XCTAssertEqual(C.judge(key: kVK_F13, mods: 0), .accepted(C(key: kVK_F13, mods: 0)), "a function key by itself")
        XCTAssertEqual(C.judge(key: nil, mods: ctrl | opt), .accepted(C(key: -1, mods: ctrl | opt)))
        XCTAssertEqual(C.judge(key: nil, mods: shift | cmd), .accepted(C(key: -1, mods: shift | cmd)))
    }

    func testPlainKeysSingleModifiersAndEscapeAreRefused() {
        for (key, mods) in [(kVK_ANSI_K, 0), (kVK_ANSI_K, shift), (kVK_Space, 0), (kVK_F5, shift), (kVK_Escape, cmd)] {
            guard case .refused(let why) = C.judge(key: key, mods: mods) else { return XCTFail("\(key) \(mods) accepted") }
            XCTAssertFalse(why.isEmpty)
        }
        for m in [ctrl, opt, cmd, shift] {
            guard case .refused = C.judge(key: nil, mods: m) else { return XCTFail("one modifier accepted") }
        }
        XCTAssertEqual(C.judge(key: kVK_ANSI_K, mods: 0),
                       .refused("K by itself would get in the way of typing. Hold Control, Option or Command with it."))
        XCTAssertFalse(C(key: kVK_ANSI_K, mods: 0).isValid)
    }

    // MARK: the recorder

    func feed(_ events: [TalkKeyRecorder.Event]) -> [TalkKeyRecorder.Outcome] {
        var r = TalkKeyRecorder()
        return events.map { r.handle($0) }
    }

    func testAComboIsRecordedWhenEverythingIsLetGo() {
        let out = feed([.modifiers(ctrl), .modifiers(ctrl | opt), .keyDown(kVK_ANSI_K, mods: ctrl | opt),
                        .keyUp(kVK_ANSI_K, mods: ctrl | opt), .modifiers(opt), .modifiers(0)])
        XCTAssertEqual(out[0], .holding("Control"))
        XCTAssertEqual(out[2], .holding("Control+Option+K"))
        XCTAssertEqual(out[4], .holding("Control+Option+K"), "letting go of one modifier does not change the combination")
        XCTAssertEqual(out.last, .done(.accepted(C(key: kVK_ANSI_K, mods: ctrl | opt))))
    }

    func testAKeyWhoseReleaseIsNotReportedUnderCommandStillEnds() {
        let out = feed([.modifiers(cmd), .keyDown(kVK_ANSI_J, mods: cmd | opt), .modifiers(0)])
        XCTAssertEqual(out.last, .done(.accepted(C(key: kVK_ANSI_J, mods: cmd | opt))))
    }

    func testModifiersByThemselvesAreRecordedAtTheirMost() {
        let out = feed([.modifiers(opt), .modifiers(opt | cmd), .modifiers(cmd), .modifiers(0)])
        XCTAssertEqual(out.last, .done(.accepted(C(key: -1, mods: opt | cmd))))
        XCTAssertEqual(feed([.modifiers(cmd), .modifiers(0)]).last.map { if case .done(.refused) = $0 { return true } else { return false } }, true)
    }

    func testAPlainKeyIsRefusedWhenItGoesUpAndEscapeCloses() {
        let out = feed([.keyDown(kVK_ANSI_K, mods: 0), .keyUp(kVK_ANSI_K, mods: 0)])
        XCTAssertEqual(out[0], .holding("K"))
        guard case .done(.refused) = out[1] else { return XCTFail("plain key accepted") }
        XCTAssertEqual(feed([.modifiers(ctrl), .keyDown(kVK_Escape, mods: ctrl)]).last, .escape)
        XCTAssertEqual(feed([.keyDown(kVK_F5, mods: 0), .keyUp(kVK_F5, mods: 0)]).last, .done(.accepted(C(key: kVK_F5, mods: 0))))
    }

    func testTwoKeysAreRefusedAndKeyRepeatIsOneKey() {
        let two = feed([.modifiers(ctrl), .keyDown(kVK_ANSI_A, mods: ctrl), .keyDown(kVK_ANSI_B, mods: ctrl), .modifiers(0)])
        guard case .done(.refused) = two.last else { return XCTFail("two keys accepted") }
        let rep = feed([.modifiers(ctrl), .keyDown(kVK_ANSI_A, mods: ctrl), .keyDown(kVK_ANSI_A, mods: ctrl), .modifiers(0)])
        XCTAssertEqual(rep.last, .done(.accepted(C(key: kVK_ANSI_A, mods: ctrl))))
        XCTAssertEqual(feed([.keyUp(kVK_ANSI_A, mods: 0)]), [.nothing], "a key held from before the window opened")
    }

    // MARK: the settings

    final class Store: SettingsStore {
        var values: [String: Any] = [:]
        func object(forKey key: String) -> Any? { values[key] }
        func set(_ value: Any?, forKey key: String) { values[key] = value }
    }

    func testTheOldIndexMeansWhatItMeant() {
        let s = Store()
        XCTAssertEqual(TalkKeySetting.current(s), C.presets[0], "nothing stored: the first")
        for i in C.presets.indices {
            s.values["talkKey"] = i
            XCTAssertEqual(TalkKeySetting.current(s), C.presets[i])
            XCTAssertEqual(TalkKeySetting.presetIndex(s), i)
        }
        s.values["talkKey"] = 9
        XCTAssertEqual(TalkKeySetting.current(s), C.presets[0])
        s.values["talkKey"] = -1   // the custom key, but none stored
        XCTAssertEqual(TalkKeySetting.current(s), C.presets[0])
        XCTAssertEqual(TalkKeySetting.presetIndex(s), 0)
    }

    func testTheCustomKeyIsKeptBesideTheIndex() {
        let s = Store()
        let mine = C(key: kVK_ANSI_K, mods: ctrl | opt)
        TalkKeySetting.useCustom(mine, s)
        XCTAssertEqual(s.values["talkKey"] as? Int, -1)
        XCTAssertEqual(TalkKeySetting.current(s), mine)
        XCTAssertNil(TalkKeySetting.presetIndex(s))
        TalkKeySetting.usePreset(3, s)
        XCTAssertEqual(TalkKeySetting.current(s), C.presets[3])
        XCTAssertEqual(TalkKeySetting.custom(s), mine, "kept for the menu while a preset is in use")
        TalkKeySetting.useCustom(C.presets[2], s)
        XCTAssertEqual(s.values["talkKey"] as? Int, 2, "a preset recorded by hand is stored as that preset")
        s.values["customTalkKey"] = ["key": kVK_ANSI_K, "mods": 0]
        s.values["talkKey"] = -1
        XCTAssertEqual(TalkKeySetting.current(s), C.presets[0], "a stored key the recorder would refuse is not used")
    }
}
