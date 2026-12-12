// The floating indicator: a small panel that is always visible, also over another app's full-screen space, and shows what
// the helper is doing. It is the helper's whole face: there is no menu-bar item and no Dock icon. It never takes the
// keyboard focus and never makes the helper the active app. A drag moves it, a right click (or a Control-click) opens its
// menu, a click on the count of unheard lines moves the reading to the focused agent (or skips the line of it being read),
// and any other plain click does nothing. What it shows is `IndicatorState` (Kit); this file only draws it and keeps its place.
import AppKit
import HerdrVoiceHelperKit

/// Draws one `IndicatorState`: a symbol and a line of words, and up to three more lines below. Everything is drawn in
/// `draw(_:)`, so the same view can be drawn off screen for `--indicator-pictures`.
@MainActor
final class IndicatorView: NSView {
    static let maxWidth: CGFloat = 300
    static let padX: CGFloat = 12, padY: CGFloat = 9, gap: CGFloat = 8, symbolBox: CGFloat = 18, lineGap: CGFloat = 2
    static let radius: CGFloat = 10
    static let titleFont = NSFont.systemFont(ofSize: 13, weight: .semibold)
    /// The space before the session name, and the dot after it: lighter, so the session name reads first.
    static let spaceFont = NSFont.systemFont(ofSize: 13, weight: .regular)
    static let separator = " · "
    static let detailFont = NSFont.systemFont(ofSize: 12)
    static let detailLines = 3
    static var textWidth: CGFloat { maxWidth - padX * 2 - symbolBox - gap }
    /// A space cut shorter than this is left out: the session name gets the room.
    static let shortestSpace: CGFloat = 44
    /// The count button: its digits, its height, the room around the digits, and the gap before it.
    static let countFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
    static let countHeight: CGFloat = 17, countPadX: CGFloat = 6, countGap: CGFloat = 7
    /// A click this close to the count button counts as on it.
    static let countSlop: CGFloat = 4

    var state = IndicatorState(symbol: "waveform", title: IndicatorState.fallbackTitle, tone: .quiet) {
        didSet { if state != oldValue { measure(); needsDisplay = true } }
    }
    /// Called when a drag of the panel has ended.
    var onDragged: () -> Void = {}
    /// A right click or a Control-click: the menu, at the click.
    var onMenu: (NSEvent, NSView) -> Void = { _, _ in }
    /// A plain click on the count button.
    var onCount: () -> Void = {}
    /// The size the state needs.
    private(set) var size = NSSize(width: 120, height: 36)

    private var shownDetail: String?
    private var titleSize = NSSize.zero, detailSize = NSSize.zero
    /// The title line's parts as measured: the space as shown (maybe cut, maybe left out) with the dot after it, the
    /// session name's width, and the count button's frame (in this flipped view).
    private var shownSpace: String?
    private var spaceWidth: CGFloat = 0, sessionWidth: CGFloat = 0
    private(set) var countRect: NSRect?

    /// The count as its button shows it.
    static func countText(_ n: Int) -> String { n > 99 ? "99+" : String(n) }

    override init(frame: NSRect) { super.init(frame: frame); measure() }
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    // MARK: measuring

    private static func paragraph(_ mode: NSLineBreakMode) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle(); p.lineBreakMode = mode; return p
    }

    private static func attributed(_ s: String, _ font: NSFont, _ color: NSColor, _ mode: NSLineBreakMode) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: color, .paragraphStyle: paragraph(mode)])
    }

    private static func box(_ s: NSAttributedString, width: CGFloat) -> NSSize {
        let r = s.boundingRect(with: NSSize(width: width, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading])
        return NSSize(width: ceil(r.width), height: ceil(r.height))
    }

    /// The height of the most detail lines shown.
    private static let detailMaxHeight: CGFloat = {
        box(attributed(Array(repeating: "Xg", count: detailLines).joined(separator: "\n"), detailFont, .labelColor, .byWordWrapping),
            width: 1000).height
    }()

    private static func fits(_ s: String) -> Bool {
        box(attributed(s, detailFont, .labelColor, .byWordWrapping), width: textWidth).height <= detailMaxHeight + 0.5
    }

    /// Words being said that do not fit: the fewest words dropped from the front so the end fits ("…the end of it").
    static func tail(_ text: String) -> String {
        if fits(text) { return text }
        let words = text.split(separator: " ", omittingEmptySubsequences: true)
        var lo = 1, hi = max(1, words.count - 1)
        while lo < hi {
            let mid = (lo + hi) / 2
            if fits("…" + words[mid...].joined(separator: " ")) { hi = mid } else { lo = mid + 1 }
        }
        return "…" + words[lo...].joined(separator: " ")
    }

    private static func width(_ s: String, _ font: NSFont) -> CGFloat {
        box(attributed(s, font, .labelColor, .byClipping), width: 10_000).width
    }

    /// The space cut at its end to fit `room` with "…" ("infrastr…"); nil when not even a few letters fit.
    static func cut(_ space: String, toFit room: CGFloat) -> String? {
        if width(space, spaceFont) <= room { return space }
        let chars = Array(space)
        var lo = 0, hi = chars.count
        while lo < hi {
            let mid = (lo + hi + 1) / 2
            let s = String(chars[..<mid]).trimmingCharacters(in: .whitespaces) + "…"
            if width(s, spaceFont) <= room { lo = mid } else { hi = mid - 1 }
        }
        guard lo >= 2 else { return nil }
        return String(chars[..<lo]).trimmingCharacters(in: .whitespaces) + "…"
    }

    private func measure() {
        let oneLine = Self.box(Self.attributed("Xg", Self.titleFont, .labelColor, .byClipping), width: 1000).height
        // the title line: [space · ]session[ count]. The count and the session name are kept; the space is cut first.
        var countW: CGFloat = 0
        if let n = state.count {
            countW = max(Self.countHeight, Self.width(Self.countText(n), Self.countFont) + Self.countPadX * 2)
        }
        let room = Self.textWidth - (countW > 0 ? countW + Self.countGap : 0)
        sessionWidth = min(Self.width(state.title, Self.titleFont), room)
        shownSpace = nil; spaceWidth = 0
        if let space = state.space {
            let sep = Self.width(Self.separator, Self.spaceFont)
            let left = room - sessionWidth - sep
            if left >= min(Self.shortestSpace, Self.width(space, Self.spaceFont)), let s = Self.cut(space, toFit: left) {
                shownSpace = s
                spaceWidth = Self.width(s, Self.spaceFont) + sep
            }
        }
        let lineW = spaceWidth + sessionWidth + (countW > 0 ? Self.countGap + countW : 0)
        titleSize = NSSize(width: ceil(lineW), height: oneLine)
        if countW > 0 {
            let x = Self.padX + Self.symbolBox + Self.gap + spaceWidth + sessionWidth + Self.countGap
            countRect = NSRect(x: x, y: Self.padY + (oneLine - Self.countHeight) / 2, width: countW, height: Self.countHeight)
        } else {
            countRect = nil
        }
        if let d = state.detail, !d.isEmpty {
            let text = state.detailKind == .liveWords ? Self.tail(d) : d
            shownDetail = text
            let s = Self.box(Self.attributed(text, Self.detailFont, .labelColor, .byWordWrapping), width: Self.textWidth)
            detailSize = NSSize(width: min(s.width, Self.textWidth), height: min(s.height, Self.detailMaxHeight))
        } else {
            shownDetail = nil; detailSize = .zero
        }
        let textW = max(titleSize.width, detailSize.width)
        let h = Self.padY * 2 + titleSize.height + (shownDetail == nil ? 0 : Self.lineGap + detailSize.height)
        size = NSSize(width: ceil(Self.padX * 2 + Self.symbolBox + Self.gap + textW), height: ceil(h))
    }

    // MARK: drawing

    override func draw(_ dirty: NSRect) {
        effectiveAppearance.performAsCurrentDrawingAppearance { self.drawState() }
    }

    /// A dynamic colour as it is in this appearance, so the symbol's palette and the text agree.
    private func solid(_ c: NSColor) -> NSColor { c.usingColorSpace(.sRGB) ?? c }

    private func drawState() {
        let quiet = state.tone == .quiet
        let shape = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5), xRadius: Self.radius, yRadius: Self.radius)
        solid(NSColor.windowBackgroundColor.withAlphaComponent(quiet ? 0.86 : 0.97)).setFill()
        shape.fill()
        if state.tone == .recording {
            solid(NSColor.systemRed.withAlphaComponent(0.10)).setFill()
            shape.fill()
            solid(.systemRed).setStroke(); shape.lineWidth = 1.5
        } else {
            solid(.separatorColor).setStroke(); shape.lineWidth = 1
        }
        shape.stroke()

        let symbolColor: NSColor
        switch state.tone {
        case .quiet: symbolColor = .secondaryLabelColor
        case .active: symbolColor = .labelColor
        case .recording: symbolColor = .systemRed
        case .warning: symbolColor = .systemOrange
        }
        let config = NSImage.SymbolConfiguration(pointSize: 13, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [solid(symbolColor)]))
        if let image = NSImage(systemSymbolName: state.symbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
            let s = image.size
            let r = NSRect(x: Self.padX + (Self.symbolBox - s.width) / 2, y: Self.padY + (titleSize.height - s.height) / 2,
                           width: s.width, height: s.height)
            image.draw(in: r, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }

        let x = Self.padX + Self.symbolBox + Self.gap
        if let space = shownSpace {
            let s = Self.attributed(space + Self.separator, Self.spaceFont, solid(.secondaryLabelColor), .byClipping)
            s.draw(with: NSRect(x: x, y: Self.padY, width: spaceWidth + 1, height: titleSize.height), options: [.usesLineFragmentOrigin])
        }
        let title = Self.attributed(state.title, Self.titleFont, solid(quiet ? .secondaryLabelColor : .labelColor), .byTruncatingTail)
        title.draw(with: NSRect(x: x + spaceWidth, y: Self.padY, width: sessionWidth, height: titleSize.height),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
        if let n = state.count, let r = countRect {
            let pill = NSBezierPath(roundedRect: r, xRadius: r.height / 2, yRadius: r.height / 2)
            solid(.controlAccentColor).setFill()
            pill.fill()
            let digits = Self.attributed(Self.countText(n), Self.countFont, .white, .byClipping)
            let d = Self.box(digits, width: 1000)
            digits.draw(with: NSRect(x: r.midX - d.width / 2, y: r.midY - d.height / 2, width: d.width + 1, height: d.height),
                        options: [.usesLineFragmentOrigin])
        }
        if let d = shownDetail {
            let color: NSColor = state.detailKind == .liveWords ? .labelColor : .secondaryLabelColor
            let detail = Self.attributed(d, Self.detailFont, solid(color), .byWordWrapping)
            detail.draw(with: NSRect(x: x, y: Self.padY + titleSize.height + Self.lineGap, width: Self.textWidth, height: detailSize.height),
                        options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
        }
    }

    // MARK: dragging, the count button, and the menu (any other plain click does nothing)

    private var downAt: NSPoint?
    private var startOrigin: NSPoint?
    private var moved = false
    /// The mouse went down on the count button.
    private var downOnCount = false
    /// How far the mouse must move before a press becomes a drag (so a click with a shaky hand stays a click).
    static let dragStart: CGFloat = 3

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func rightMouseDown(with e: NSEvent) { onMenu(e, self) }

    private func onCountButton(_ e: NSEvent) -> Bool {
        guard state.count != nil, let r = countRect else { return false }
        return r.insetBy(dx: -Self.countSlop, dy: -Self.countSlop).contains(convert(e.locationInWindow, from: nil))
    }

    override func mouseDown(with e: NSEvent) {
        if e.modifierFlags.contains(.control) { onMenu(e, self); return }
        downAt = NSEvent.mouseLocation; startOrigin = window?.frame.origin; moved = false
        downOnCount = onCountButton(e)
    }

    override func mouseDragged(with e: NSEvent) {
        guard let d = downAt, let o = startOrigin, let w = window else { return }
        let p = NSEvent.mouseLocation
        if !moved, hypot(p.x - d.x, p.y - d.y) < Self.dragStart { return }
        w.setFrameOrigin(NSPoint(x: o.x + p.x - d.x, y: o.y + p.y - d.y))
        moved = true
    }

    override func mouseUp(with e: NSEvent) {
        if moved { onDragged() } else if downOnCount, onCountButton(e) { onCount() }
        downAt = nil; startOrigin = nil; moved = false; downOnCount = false
    }
}

/// A panel that never becomes the key or main window.
final class IndicatorPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The panel and its place on the screens (remembered in the app's settings). It is always shown: it is the only way in.
@MainActor
final class Indicator {
    static let frameKey = "indicatorFrame"

    private let panel: IndicatorPanel
    private let view = IndicatorView(frame: .zero)
    private var placed = false
    private let defaults = UserDefaults.standard

    /// A right click or a Control-click on the panel.
    var onMenu: (NSEvent, NSView) -> Void {
        get { view.onMenu }
        set { view.onMenu = newValue }
    }

    /// A click on the count of the focused agent's unheard lines (the one being read included). The panel stays non-activating: the click neither makes
    /// the helper the active app nor takes the keyboard focus.
    var onCount: () -> Void {
        get { view.onCount }
        set { view.onCount = newValue }
    }

    init() {
        panel = IndicatorPanel(contentRect: NSRect(x: 0, y: 0, width: 120, height: 36),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false   // moved by the view's own drag, so a click never does anything else
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.contentView = view
        view.onDragged = { [unowned self] in self.dragEnded() }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.placeAgain() }
        }
    }

    /// Back to the standard place; the saved one is forgotten.
    func moveToCorner() {
        defaults.removeObject(forKey: Self.frameKey)
        placeAgain()
    }

    func show(_ state: IndicatorState) {
        view.state = state
        let size = view.size
        // with no screen there is nowhere to put it; it is placed again when a screen comes back
        guard !NSScreen.screens.isEmpty else { placed = false; return }
        let frame: NSRect
        if !placed {
            frame = IndicatorPlacement.restore(size: size, saved: savedFrame(), screens: screens(), main: mainScreen())
            placed = true
        } else {
            let screen = IndicatorPlacement.screen(for: panel.frame, among: screens()) ?? mainScreen()
            frame = IndicatorPlacement.resized(panel.frame, to: size, on: screen)
        }
        if frame != panel.frame { panel.setFrame(frame, display: true) }
        view.frame = NSRect(origin: .zero, size: size)
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    private func dragEnded() {
        let screen = IndicatorPlacement.screen(for: panel.frame, among: screens()) ?? mainScreen()
        let kept = IndicatorPlacement.kept(panel.frame, on: screen)
        if kept != panel.frame { panel.setFrame(kept, display: true) }
        defaults.set([kept.minX, kept.minY, kept.width, kept.height].map(Double.init), forKey: Self.frameKey)
    }

    /// A screen came or went: the saved place again, or back onto a screen.
    private func placeAgain() {
        placed = false
        show(view.state)
    }

    private func savedFrame() -> CGRect? {
        guard let a = defaults.array(forKey: Self.frameKey) as? [Double], a.count == 4, a[2] > 0, a[3] > 0 else { return nil }
        return CGRect(x: a[0], y: a[1], width: a[2], height: a[3])
    }

    private func screens() -> [CGRect] { NSScreen.screens.map(\.visibleFrame) }

    /// The screen with the menu bar.
    private func mainScreen() -> CGRect { NSScreen.screens.first?.visibleFrame ?? CGRect(x: 0, y: 0, width: 1280, height: 800) }
}

/// `HerdrVoiceHelper --indicator-pictures <folder>`: the indicator drawn off screen in each of its states, light and dark,
/// one PNG each, the settings window's content with example values (and its Server section off, running and with a
/// problem), and the "Connect a Device" window in both modes with an invented link. No window, no talk key, no microphone, no voice,
/// no hosts, no speech worker, no model, and the real settings are not read.
@MainActor
enum IndicatorPictures {
    static func cases(now: Date) -> [(String, IndicatorState)] {
        let key = TalkKeyChoice.presets[0].shortTitle
        func make(_ edit: (inout IndicatorState.Input) -> Void) -> IndicatorState {
            var i = IndicatorState.Input(key: key); edit(&i); return IndicatorState.make(i, now: now)
        }
        let long = "okay so first run the whole test suite again and when it is done look at the two tests that failed "
            + "yesterday in the parser, then tell me whether the fix we talked about this morning still makes sense or "
            + "whether we should go back to the old way of reading the file line by line"
        // invented spaces and sessions
        let agent = AgentLabel(space: "web", session: "fix the login redirect")
        let longOne = AgentLabel(space: "infrastructure-migration", session: "review the connection pool retries and timeouts")
        let longSpace = AgentLabel(space: "customer-portal-redesign", session: "tests")
        let noSpace = AgentLabel(session: "notes")
        return [
            ("idle", make { _ in }),
            ("idle-no-agent", make { $0.focus = nil }),
            ("idle-focused", make { $0.focus = agent }),
            ("idle-focused-no-space", make { $0.focus = noSpace }),
            ("idle-long-title", make { $0.focus = longOne }),
            ("idle-long-space", make { $0.focus = longSpace }),
            ("count-1", make { $0.focus = agent; $0.unheard = 1 }),
            ("count-12", make { $0.focus = agent; $0.unheard = 12 }),
            ("count-12-long-title", make { $0.focus = longOne; $0.unheard = 12 }),
            ("count-120", make { $0.focus = noSpace; $0.unheard = 120 }),
            ("muted", make { $0.muted = true; $0.focus = agent }),
            ("muted-no-agent", make { $0.muted = true }),
            ("recording-lookup", make { $0.phase = .recording }),
            ("recording", make { $0.phase = .recording; $0.talkingTo = agent }),
            ("recording-words-short", make { $0.phase = .recording; $0.talkingTo = agent; $0.liveWords = "run the tests again" }),
            ("recording-words-long", make { $0.phase = .recording; $0.talkingTo = longOne; $0.liveWords = long }),
            ("hearing", make { $0.phase = .hearing; $0.talkingTo = agent }),
            ("reading", make { $0.focus = agent; $0.reading = .focusedAgent }),
            ("reading-with-count", make { $0.focus = agent; $0.reading = .focusedAgent; $0.unheard = 3 }),
            ("reading-another-agent", make { $0.focus = agent; $0.reading = .anotherAgent; $0.unheard = 2 }),
            ("notice", make { $0.focus = agent; $0.notice = "Nothing sent. That did not sound like a message."; $0.noticeAt = now }),
            ("notice-pinned", make { $0.focus = agent; $0.unheard = 2; $0.notice = "Pinned to Phone. Nothing moved."; $0.noticeAt = now }),
            ("notice-long", make {
                $0.notice = "Microphone access is off for the helper. Turn it on in System Settings, Privacy and Security, Microphone."
                $0.noticeAt = now
            }),
            ("problem-model-loading", make { $0.problems = [.modelLoading] }),
            ("problem-model-failed", make { $0.problems = [.modelFailed] }),
            ("problem-key-taken", make { $0.problems = [.keyTaken]; $0.focus = agent; $0.unheard = 4 }),
            ("problem-herdr-not-running", make { $0.problems = [.herdrNotRunning] }),
        ]
    }

    /// A plain backdrop under the panel, as a window behind it would be.
    final class Backdrop: NSView {
        var fill: NSColor = .white
        override func draw(_ dirty: NSRect) { fill.setFill(); bounds.fill() }
    }

    /// Settings in memory, for the example values of the settings picture (the real settings are never read here).
    final class ExampleStore: SettingsStore {
        var values: [String: Any] = [:]
        func object(forKey key: String) -> Any? { values[key] }
        func set(_ value: Any?, forKey key: String) { values[key] = value }
    }

    /// Invented sound devices for the Audio group (the Mac's own devices are never listed here).
    struct ExampleDevices: AudioDeviceList {
        static let mic = AudioDevice(uid: "example-builtin-mic", name: "Built-in Microphone", hasInput: true, hasOutput: false)
        static let speakers = AudioDevice(uid: "example-builtin-out", name: "Built-in Speakers", hasInput: false, hasOutput: true)
        static let headset = AudioDevice(uid: "example-headset", name: "Example Headset", hasInput: true, hasOutput: true)
        static let desk = AudioDevice(uid: "example-desk-mic", name: "Desk Microphone", hasInput: true, hasOutput: false)
        func devices() -> [AudioDevice] { [Self.mic, Self.speakers, Self.headset] }
        func defaultDevice(_ role: AudioRole) -> AudioDevice? { role == .microphone ? Self.mic : Self.speakers }
    }

    /// `missingMicrophone`: a chosen microphone that is not connected.
    static func settingsExample(server: ServerSection = .off, missingMicrophone: Bool = false) -> SettingsSnapshot {
        let store = ExampleStore()
        TalkKeySetting.useCustom(TalkKeyChoice(key: 0x28, mods: TalkKeyChoice.Modifier.control | TalkKeyChoice.Modifier.option), store)
        let h = ExampleDevices.headset
        AudioDeviceSetting.set(AudioDeviceChoice(uid: h.uid, name: h.name), .speaker, store)
        if missingMicrophone {
            let d = ExampleDevices.desk
            AudioDeviceSetting.set(AudioDeviceChoice(uid: d.uid, name: d.name), .microphone, store)
        }
        return SettingsSnapshot.make(store: store, muted: false, pinned: true, speechModel: "Speech model: ready",
                                     serverSpeech: "Speech for the server: on", deviceId: "mac-0a1b2c3d4e",
                                     logPath: "~/Library/Application Support/HerdrVoiceHelper/events.log", server: server,
                                     audio: ExampleDevices())
    }

    /// The Server section in three states: off, running (the network mode, an invented documentation address), and a
    /// problem (stopped by itself and retried, with the lines it printed).
    static func serverExamples() -> [(String, ServerSection)] {
        let local = ServerSettings(port: 8443, mode: .local)
        let network = ServerSettings(port: 8443, mode: .network, address: "192.0.2.10")
        let lines = ["hc (herdr-core): found", "bun: found", "error: listen EADDRNOTAVAIL: address not available 192.0.2.10:8443"]
        return [
            ("off", .make(on: false, phase: .off, settings: local, hasKey: true)),
            ("running", .make(on: true, phase: .running, settings: network, hasKey: true)),
            ("problem", .make(on: true, phase: .gaveUp(code: 1, lines: lines), settings: network, hasKey: true)),
        ]
    }

    /// The "Connect a Device" window in both modes, with an invented link.
    static func connectExamples() -> [(String, ConnectDeviceContent)] {
        let link = PairingLink(url: "https://192.0.2.10:8443/#pair=EXAMPLE-not-a-real-code-0123456789",
                               certURL: "http://192.0.2.10:8444/ca.crt", expiresIn: 120)
        return [("local", .make(mode: .local, running: true, link: nil, failure: nil)),
                ("network", .make(mode: .network, running: true, link: link, failure: nil))]
    }

    static func run(folder: String) -> Int32 {
        let dir = URL(fileURLWithPath: folder, isDirectory: true)
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch {
            FileHandle.standardError.write(Data("cannot make \(folder): \(error.localizedDescription)\n".utf8)); return 1
        }
        let looks: [(String, NSAppearance.Name, NSColor)] = [
            ("light", .aqua, NSColor(srgbRed: 0.90, green: 0.90, blue: 0.91, alpha: 1)),
            ("dark", .darkAqua, NSColor(srgbRed: 0.12, green: 0.12, blue: 0.13, alpha: 1)),
        ]
        for (name, state) in cases(now: Date()) {
            for (look, appearanceName, backdrop) in looks {
                guard let appearance = NSAppearance(named: appearanceName) else { continue }
                let view = IndicatorView(frame: .zero)
                view.state = state
                let margin: CGFloat = 16
                let canvas = Backdrop(frame: NSRect(x: 0, y: 0, width: view.size.width + margin * 2, height: view.size.height + margin * 2))
                canvas.fill = backdrop
                canvas.appearance = appearance
                view.frame = NSRect(x: margin, y: margin, width: view.size.width, height: view.size.height)
                canvas.addSubview(view)
                guard write(canvas, appearance, to: dir, file: "indicator-\(name)-\(look).png") else { return 1 }
            }
        }
        for (look, appearanceName, _) in looks {
            guard let appearance = NSAppearance(named: appearanceName) else { continue }
            let view = SettingsView()
            view.appearance = appearance
            view.show(settingsExample())
            view.showDevices(.list([PairedDevice(id: "a", name: "Android phone", created: 0, lastSeen: Date().timeIntervalSince1970 * 1000 - 300_000),
                                    PairedDevice(id: "b", name: "Handheld", created: 0, lastSeen: nil)]))
            guard write(view, appearance, to: dir, file: "settings-\(look).png") else { return 1 }
            let missing = SettingsView()
            missing.appearance = appearance
            missing.show(settingsExample(missingMicrophone: true))
            guard write(missing, appearance, to: dir, file: "settings-audio-missing-\(look).png") else { return 1 }
            for (name, section) in serverExamples() {
                let v = SettingsView()
                v.appearance = appearance
                v.show(settingsExample(server: section))
                guard write(v, appearance, to: dir, file: "settings-server-\(name)-\(look).png") else { return 1 }
            }
            for (name, content) in connectExamples() {
                let v = ConnectDeviceView()
                v.appearance = appearance
                v.show(content)
                guard write(v, appearance, to: dir, file: "connect-\(name)-\(look).png") else { return 1 }
            }
        }
        return 0
    }

    /// Draws a view at twice its size into a PNG and prints the file's name. False when it could not be written.
    private static func write(_ view: NSView, _ appearance: NSAppearance, to dir: URL, file: String) -> Bool {
        let scale: CGFloat = 2
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width * scale),
                                         pixelsHigh: Int(view.bounds.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                         hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                         bitsPerPixel: 0) else { return true }
        rep.size = view.bounds.size
        appearance.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: rep) }
        guard let png = rep.representation(using: .png, properties: [:]) else { return true }
        do { try png.write(to: dir.appendingPathComponent(file)) } catch {
            FileHandle.standardError.write(Data("cannot write \(file): \(error.localizedDescription)\n".utf8)); return false
        }
        print(file)
        return true
    }
}
