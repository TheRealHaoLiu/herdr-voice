import Foundation

/// A talk key: modifiers held by themselves, or an ordinary key combination (registered as a hot key by the app). Key codes
/// and modifier bits are Carbon's (HIToolbox `kVK_…`, `cmdKey` and the like); the numbers are written here so this file needs
/// no Carbon, and the tests check them against Carbon's own.
public struct TalkKeyChoice: Equatable, Hashable, Sendable {
    /// `key` for the modifiers held by themselves, no other key.
    public static let modifiersOnly = -1
    public var key: Int
    /// Carbon modifier flags.
    public var mods: Int

    public init(key: Int, mods: Int) { self.key = key; self.mods = mods }

    public enum Modifier {
        public static let command = 0x100, shift = 0x200, option = 0x800, control = 0x1000
        /// In the order the Mac writes them (⌃⌥⇧⌘).
        public static let all: [(bit: Int, name: String)] = [(control, "Control"), (option, "Option"), (shift, "Shift"), (command, "Command")]
        /// Shift is not among them: it goes with typing.
        public static let counted = control | option | command
    }

    public var heldByThemselves: Bool { key == Self.modifiersOnly }

    /// The five choices the menu has always had; `talkKey` in the settings is an index into this list.
    public static let presets: [TalkKeyChoice] = [
        TalkKeyChoice(key: modifiersOnly, mods: Modifier.option | Modifier.command),
        TalkKeyChoice(key: modifiersOnly, mods: Modifier.control | Modifier.command),
        TalkKeyChoice(key: Code.space, mods: Modifier.control | Modifier.option | Modifier.command),
        TalkKeyChoice(key: Code.space, mods: Modifier.control | Modifier.option),
        TalkKeyChoice(key: Code.f5, mods: 0),
    ]

    /// "Control+Option+K", "F5", "Option+Command".
    public var shortTitle: String {
        var parts = Modifier.all.filter { mods & $0.bit != 0 }.map(\.name)
        if !heldByThemselves { parts.append(Self.keyName(key)) }
        return parts.joined(separator: "+")
    }

    /// As the menu shows it: "Option+Command, held by themselves", "Control+Option+Command+Space".
    public var title: String { heldByThemselves ? shortTitle + ", held by themselves" : shortTitle }

    // MARK: key names

    public enum Code {
        public static let space = 0x31, returnKey = 0x24, tab = 0x30, escape = 0x35, delete = 0x33, forwardDelete = 0x75
        public static let f5 = 0x60
        public static let left = 0x7B, right = 0x7C, down = 0x7D, up = 0x7E
        public static let home = 0x73, end = 0x77, pageUp = 0x74, pageDown = 0x79, keypadEnter = 0x4C
        /// The keys that are modifiers themselves (both sides), Caps Lock and Fn: never the key of a combination.
        public static let modifierKeys: Set<Int> = [0x36, 0x37, 0x38, 0x39, 0x3A, 0x3B, 0x3C, 0x3D, 0x3E, 0x3F]
        /// F1 to F20.
        public static let functionKeys: [Int] = [0x7A, 0x78, 0x63, 0x76, 0x60, 0x61, 0x62, 0x64, 0x65, 0x6D,
                                                 0x67, 0x6F, 0x69, 0x6B, 0x71, 0x6A, 0x40, 0x4F, 0x50, 0x5A]
    }

    /// Letters and digits by the key's place on the keyboard (its code), not by what the layout types there.
    static let printed: [Int: String] = {
        var m: [Int: String] = [:]
        let letters: [(Int, String)] = [(0x00, "A"), (0x0B, "B"), (0x08, "C"), (0x02, "D"), (0x0E, "E"), (0x03, "F"), (0x05, "G"),
                                        (0x04, "H"), (0x22, "I"), (0x26, "J"), (0x28, "K"), (0x25, "L"), (0x2E, "M"), (0x2D, "N"),
                                        (0x1F, "O"), (0x23, "P"), (0x0C, "Q"), (0x0F, "R"), (0x01, "S"), (0x11, "T"), (0x20, "U"),
                                        (0x09, "V"), (0x0D, "W"), (0x07, "X"), (0x10, "Y"), (0x06, "Z")]
        let digits: [(Int, String)] = [(0x1D, "0"), (0x12, "1"), (0x13, "2"), (0x14, "3"), (0x15, "4"), (0x17, "5"), (0x16, "6"),
                                       (0x1A, "7"), (0x1C, "8"), (0x19, "9")]
        let keypad: [(Int, String)] = [(0x52, "0"), (0x53, "1"), (0x54, "2"), (0x55, "3"), (0x56, "4"), (0x57, "5"), (0x58, "6"),
                                       (0x59, "7"), (0x5B, "8"), (0x5C, "9")]
        for (c, n) in letters + digits { m[c] = n }
        for (c, n) in keypad { m[c] = "Keypad " + n }
        for (i, c) in Code.functionKeys.enumerated() { m[c] = "F\(i + 1)" }
        let named: [(Int, String)] = [(Code.space, "Space"), (Code.returnKey, "Return"), (Code.tab, "Tab"), (Code.escape, "Escape"),
                                      (Code.delete, "Delete"), (Code.forwardDelete, "Forward Delete"), (Code.left, "Left Arrow"),
                                      (Code.right, "Right Arrow"), (Code.down, "Down Arrow"), (Code.up, "Up Arrow"),
                                      (Code.home, "Home"), (Code.end, "End"), (Code.pageUp, "Page Up"), (Code.pageDown, "Page Down"),
                                      (Code.keypadEnter, "Keypad Enter")]
        for (c, n) in named { m[c] = n }
        return m
    }()

    /// The key's name. Keys whose meaning moves with the layout (punctuation and the like) are named by their code.
    public static func keyName(_ code: Int) -> String { printed[code] ?? "key \(code)" }

    public static func isFunctionKey(_ code: Int) -> Bool { Code.functionKeys.contains(code) }

    // MARK: what the recorder accepts

    /// Whether a key (nil: none, only modifiers) held with `mods` can be the talk key, and why not.
    public static func judge(key: Int?, mods rawMods: Int) -> TalkKeyJudgement {
        let mods = rawMods & (Modifier.counted | Modifier.shift)
        let counted = mods & Modifier.counted
        guard let key, !Code.modifierKeys.contains(key) else {
            let n = Modifier.all.filter { mods & $0.bit != 0 }.count
            if n >= 2 { return .accepted(TalkKeyChoice(key: modifiersOnly, mods: mods)) }
            if n == 1 {
                return .refused("One modifier by itself is pressed all the time while typing. Hold two or more, or add a key.")
            }
            return .refused("Hold the keys you want to use, then let go.")
        }
        let name = keyName(key)
        if key == Code.escape { return .refused("Escape cannot be the talk key.") }
        if counted != 0 { return .accepted(TalkKeyChoice(key: key, mods: mods)) }
        if isFunctionKey(key) {
            if mods == 0 { return .accepted(TalkKeyChoice(key: key, mods: 0)) }
            return .refused("Shift does not count by itself. Use \(name) alone, or hold Control, Option or Command with it.")
        }
        let held = mods == 0 ? name : "Shift+" + name
        return .refused("\(held) by itself would get in the way of typing. Hold Control, Option or Command with it.")
    }

    /// True when this is a choice the recorder would accept (a stored one may have been edited by hand).
    public var isValid: Bool { Self.judge(key: heldByThemselves ? nil : key, mods: mods) == .accepted(self) }
}

public enum TalkKeyJudgement: Equatable, Sendable {
    case accepted(TalkKeyChoice)
    case refused(String)
}

/// The recorder's reading of the keys: what is held now, and the choice once everything has been let go. Fed with the
/// window's key events (modifiers as Carbon flags).
public struct TalkKeyRecorder: Sendable {
    public enum Event: Sendable {
        /// The modifiers changed; these are held now.
        case modifiers(Int)
        case keyDown(Int, mods: Int)
        case keyUp(Int, mods: Int)
    }

    public enum Outcome: Equatable, Sendable {
        case nothing
        /// Keys are held; the words name them.
        case holding(String)
        /// Everything was let go.
        case done(TalkKeyJudgement)
        /// Escape: the window closes without a change.
        case escape
    }

    private var mods = 0
    private var peakMods = 0
    private var down: Set<Int> = []
    private var pressed: [Int] = []
    private var modsAtKey = 0

    public init() {}

    public mutating func handle(_ e: Event) -> Outcome {
        switch e {
        case .modifiers(let m):
            mods = m & (TalkKeyChoice.Modifier.counted | TalkKeyChoice.Modifier.shift)
            if bits(mods) > bits(peakMods) { peakMods = mods }
        case .keyDown(let code, let m):
            if code == TalkKeyChoice.Code.escape { reset(); return .escape }
            guard !TalkKeyChoice.Code.modifierKeys.contains(code) else { return .nothing }
            mods = m & (TalkKeyChoice.Modifier.counted | TalkKeyChoice.Modifier.shift)
            if bits(mods) > bits(peakMods) { peakMods = mods }
            if down.insert(code).inserted, !pressed.contains(code) {
                pressed.append(code)
                if pressed.count == 1 { modsAtKey = mods }
            }
        case .keyUp(let code, let m):
            down.remove(code)
            mods = m & (TalkKeyChoice.Modifier.counted | TalkKeyChoice.Modifier.shift)
        }
        guard !pressed.isEmpty || peakMods != 0 else { return .nothing }
        // Done when every modifier is up and no key is down. macOS does not always report a key going up while Command is
        // held, so a key pressed with modifiers counts as let go once the modifiers are.
        let finished = mods == 0 && (down.isEmpty || modsAtKey != 0)
        guard finished else { return .holding(heldWords()) }
        let outcome: Outcome
        if pressed.count > 1 {
            outcome = .done(.refused("Use one key with the modifiers, not \(pressed.count)."))
        } else {
            outcome = .done(TalkKeyChoice.judge(key: pressed.first, mods: pressed.isEmpty ? peakMods : modsAtKey))
        }
        reset()
        return outcome
    }

    private func heldWords() -> String {
        let m = pressed.isEmpty ? mods : modsAtKey
        var parts = TalkKeyChoice.Modifier.all.filter { m & $0.bit != 0 }.map(\.name)
        parts += pressed.map(TalkKeyChoice.keyName)
        return parts.joined(separator: "+")
    }

    private mutating func reset() { mods = 0; peakMods = 0; down = []; pressed = []; modsAtKey = 0 }
    private func bits(_ m: Int) -> Int { TalkKeyChoice.Modifier.all.filter { m & $0.bit != 0 }.count }
}

/// Where a setting is kept: `UserDefaults` in the app, a dictionary in the tests.
public protocol SettingsStore: AnyObject {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
}

extension UserDefaults: SettingsStore {}

/// The talk key in the settings. `talkKey` keeps its old meaning (an index into the presets; anything else is the first);
/// `-1` there means the person's own key, kept in `customTalkKey` as `{key, mods}`.
public enum TalkKeySetting {
    public static let indexKey = "talkKey"
    public static let customKey = "customTalkKey"
    public static let customIndex = -1

    /// The key in use.
    public static func current(_ store: SettingsStore) -> TalkKeyChoice {
        let i = store.object(forKey: indexKey) as? Int ?? 0
        if i == customIndex, let c = custom(store) { return c }
        return TalkKeyChoice.presets.indices.contains(i) ? TalkKeyChoice.presets[i] : TalkKeyChoice.presets[0]
    }

    /// The preset in use; nil when the person's own key is.
    public static func presetIndex(_ store: SettingsStore) -> Int? {
        let i = store.object(forKey: indexKey) as? Int ?? 0
        if i == customIndex, custom(store) != nil { return nil }
        return TalkKeyChoice.presets.indices.contains(i) ? i : 0
    }

    /// The person's own key as last recorded, in use or not; nil when there is none or it is not one the recorder accepts.
    public static func custom(_ store: SettingsStore) -> TalkKeyChoice? {
        guard let d = store.object(forKey: customKey) as? [String: Any], let k = d["key"] as? Int, let m = d["mods"] as? Int else {
            return nil
        }
        let c = TalkKeyChoice(key: k, mods: m)
        return c.isValid ? c : nil
    }

    public static func usePreset(_ index: Int, _ store: SettingsStore) {
        store.set(TalkKeyChoice.presets.indices.contains(index) ? index : 0, forKey: indexKey)
    }

    /// Keeps the person's own key and uses it. A key that is one of the presets is stored as that preset.
    public static func useCustom(_ choice: TalkKeyChoice, _ store: SettingsStore) {
        if let i = TalkKeyChoice.presets.firstIndex(of: choice) { usePreset(i, store); return }
        store.set(["key": choice.key, "mods": choice.mods], forKey: customKey)
        store.set(customIndex, forKey: indexKey)
    }
}
