// "Herdr Voice Settings", opened by Settings… in the panel's menu: the talk key, mute and pin, the microphone and the
// speaker (Audio), the server this helper runs,
// putting the panel back in its corner, and the status. Every control acts at once through the app's own code paths (the
// same ones the menu uses), and the window is refreshed whenever the app's state changes, so the menu, the panel and the
// window agree. What it shows is `SettingsSnapshot` (Kit). The phrase settings stay `defaults` settings.
import AppKit
import HerdrVoiceHelperKit

/// The window's content, built from a snapshot. Also drawn off screen by `--indicator-pictures`.
@MainActor
final class SettingsView: NSView {
    var onPickKey: (Int) -> Void = { _ in }
    var onRecordKey: () -> Void = {}
    var onMute: (Bool) -> Void = { _ in }
    var onPin: (Bool) -> Void = { _ in }
    var onMoveHome: () -> Void = {}
    var onShowLog: () -> Void = {}
    var onServer: (Bool) -> Void = { _ in }
    /// A port typed in the field (checked by the app).
    var onPort: (String) -> Void = { _ in }
    var onMode: (ServerMode) -> Void = { _ in }
    var onOpenPage: () -> Void = {}
    var onCopyKey: () -> Void = {}
    var onConnect: () -> Void = {}
    /// Remove was pressed for a paired device (the app asks first).
    var onRemoveDevice: (PairedDevice) -> Void = { _ in }
    /// A microphone or a speaker picked in the Audio group.
    var onPickDevice: (AudioRole, AudioDeviceItem) -> Void = { _, _ in }

    /// The size with the longest server status (five lines); a shorter status moves what is below it up.
    static let size = NSSize(width: 500, height: 918 + devicesHeight)
    /// The Paired devices list's height (its header and a scrolling list of rows): everything from the Indicator group down sits this much lower.
    static let devicesHeight: CGFloat = 136
    /// The Audio group's height: everything from the Server group down sits this much lower.
    static let audioHeight: CGFloat = 120
    static let statusMaxHeight: CGFloat = 76
    /// Called when the content's height changed (the window follows).
    var onHeight: (CGFloat) -> Void = { _ in }
    /// The views below the server status, with their place when the status is at its tallest.
    private var below: [(NSView, CGFloat)] = []
    private var belowFrom = 0
    private let keyPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let keyInUse = NSTextField(labelWithString: "")
    private let mute = NSButton(checkboxWithTitle: "Mute", target: nil, action: nil)
    private let pin = NSButton(checkboxWithTitle: PanelMenu.pinTitle, target: nil, action: nil)
    private let microphonePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let speakerPopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    /// What the device pop-ups show now, so a pick stands for the device that was on screen.
    private var shownDevices: [AudioRole: AudioDevicePopUp] = [:]
    private let serverSwitch = NSSwitch()
    private let serverStatus = NSTextField(wrappingLabelWithString: "")
    private let portField = NSTextField(string: "")
    private let portNote = NSTextField(labelWithString: ServerSettings.portNote)
    private let modePopUp = NSPopUpButton(frame: .zero, pullsDown: false)
    private let openPage = NSButton(title: PanelMenu.openPageTitle, target: nil, action: nil)
    private let copyKey = NSButton(title: "Copy Access Key", target: nil, action: nil)
    private let connect = NSButton(title: PanelMenu.connectTitle, target: nil, action: nil)
    private let model = NSTextField(labelWithString: "")
    private let server = NSTextField(labelWithString: "")
    private let device = NSTextField(labelWithString: "")
    private let logPath = NSTextField(labelWithString: "")
    private var portRefused = false
    private let deviceRows = DeviceRows(frame: .zero)
    private let deviceScroll = NSScrollView()

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        build()
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    private func header(_ text: String, y: CGFloat) {
        let h = NSTextField(labelWithString: text)
        h.font = .systemFont(ofSize: 13, weight: .semibold)
        h.frame = NSRect(x: 20, y: y, width: Self.size.width - 40, height: 18)
        addSubview(h)
    }

    private func line(_ field: NSTextField, y: CGFloat, secondary: Bool = true) {
        field.font = .systemFont(ofSize: 12)
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        field.lineBreakMode = .byTruncatingMiddle
        field.frame = NSRect(x: 20, y: y, width: Self.size.width - 40, height: 16)
        addSubview(field)
    }

    private func note(_ text: String, y: CGFloat, height: CGFloat) {
        let n = NSTextField(wrappingLabelWithString: text)
        n.font = .systemFont(ofSize: 12); n.textColor = .secondaryLabelColor
        n.frame = NSRect(x: 20, y: y, width: Self.size.width - 40, height: height)
        addSubview(n)
    }

    private func build() {
        let w = Self.size.width
        header("Talk key", y: 20)
        keyPopUp.frame = NSRect(x: 20, y: 44, width: 300, height: 26)
        keyPopUp.target = self; keyPopUp.action = #selector(pickKey)
        addSubview(keyPopUp)
        let record = NSButton(title: "Record a key…", target: self, action: #selector(recordKey))
        record.frame = NSRect(x: w - 20 - 132, y: 43, width: 132, height: 28)
        addSubview(record)
        line(keyInUse, y: 78)
        note(SettingsSnapshot.doubleTapNote, y: 98, height: 32)

        header("Speaking", y: 146)
        mute.frame = NSRect(x: 20, y: 170, width: w - 40, height: 20)
        mute.target = self; mute.action = #selector(muteChanged)
        pin.frame = NSRect(x: 20, y: 194, width: w - 40, height: 20)
        pin.target = self; pin.action = #selector(pinChanged)
        addSubview(mute); addSubview(pin)
        note(SettingsSnapshot.voiceNote, y: 220, height: 32)

        // which microphone and which speaker
        header("Audio", y: 266)
        for (role, popUp, y) in [(AudioRole.microphone, microphonePopUp, CGFloat(290)), (.speaker, speakerPopUp, 322)] {
            let label = NSTextField(labelWithString: role.title)
            label.font = .systemFont(ofSize: 13)
            label.frame = NSRect(x: 20, y: y + 5, width: 80, height: 18)
            addSubview(label)
            popUp.frame = NSRect(x: 100, y: y, width: w - 120, height: 26)
            popUp.target = self
            popUp.action = role == .microphone ? #selector(microphonePicked) : #selector(speakerPicked)
            addSubview(popUp)
        }
        note(SettingsSnapshot.audioNote, y: 356, height: 16)
        let movedFrom = subviews.count

        // the server this helper runs
        header("Server", y: 266)
        serverSwitch.frame = NSRect(x: 20, y: 290, width: 42, height: 24)
        serverSwitch.controlSize = .regular
        serverSwitch.target = self; serverSwitch.action = #selector(serverChanged)
        addSubview(serverSwitch)
        let switchLabel = NSTextField(labelWithString: "Run the voice server on this Mac")
        switchLabel.font = .systemFont(ofSize: 13)
        switchLabel.frame = NSRect(x: 70, y: 293, width: w - 90, height: 18)
        addSubview(switchLabel)
        serverStatus.font = .systemFont(ofSize: 12)
        serverStatus.maximumNumberOfLines = 5
        serverStatus.lineBreakMode = .byWordWrapping
        serverStatus.cell?.truncatesLastVisibleLine = true
        serverStatus.frame = NSRect(x: 20, y: 320, width: w - 40, height: 76)
        addSubview(serverStatus)
        belowFrom = subviews.count

        let portLabel = NSTextField(labelWithString: "Port")
        portLabel.font = .systemFont(ofSize: 13)
        portLabel.frame = NSRect(x: 20, y: 409, width: 80, height: 18)
        addSubview(portLabel)
        portField.frame = NSRect(x: 104, y: 406, width: 72, height: 22)
        portField.font = .monospacedDigitSystemFont(ofSize: 13, weight: .regular)
        portField.target = self; portField.action = #selector(portEntered)
        (portField.cell as? NSTextFieldCell)?.sendsActionOnEndEditing = true
        addSubview(portField)
        portNote.font = .systemFont(ofSize: 12)
        portNote.lineBreakMode = .byTruncatingTail
        portNote.frame = NSRect(x: 20, y: 434, width: w - 40, height: 16)
        addSubview(portNote)

        let modeLabel = NSTextField(labelWithString: "Listens on")
        modeLabel.font = .systemFont(ofSize: 13)
        modeLabel.frame = NSRect(x: 20, y: 465, width: 80, height: 18)
        addSubview(modeLabel)
        modePopUp.frame = NSRect(x: 100, y: 460, width: 260, height: 26)
        modePopUp.addItems(withTitles: ServerMode.allCases.map(\.title))
        modePopUp.target = self; modePopUp.action = #selector(modePicked)
        addSubview(modePopUp)
        note(ServerSettings.modeNote, y: 492, height: 32)

        let buttons: [(NSButton, Selector, CGFloat)] = [(openPage, #selector(openPageClicked), 156),
                                                        (copyKey, #selector(copyKeyClicked), 140),
                                                        (connect, #selector(connectClicked), 160)]
        var x: CGFloat = 14
        for (b, sel, width) in buttons {
            b.target = self; b.action = sel
            b.frame = NSRect(x: x, y: 530, width: width, height: 28)
            addSubview(b)
            x += width + 2
        }

        header(PairedDeviceWords.header, y: 574)
        deviceScroll.frame = NSRect(x: 20, y: 596, width: w - 40, height: Self.devicesHeight - 64)
        deviceScroll.hasVerticalScroller = true
        deviceScroll.drawsBackground = false
        deviceScroll.borderType = .bezelBorder
        deviceScroll.documentView = deviceRows
        deviceRows.onRemove = { [unowned self] d in self.onRemoveDevice(d) }
        deviceRows.width = deviceScroll.contentSize.width
        addSubview(deviceScroll)

        let d = Self.devicesHeight
        header("Indicator", y: 578 + d)
        let home = NSButton(title: "Move back to the corner", target: self, action: #selector(moveHome))
        home.frame = NSRect(x: 14, y: 600 + d, width: 200, height: 28)
        addSubview(home)

        header("Status", y: 644 + d)
        line(model, y: 668 + d)
        line(server, y: 688 + d)
        line(device, y: 708 + d)
        line(logPath, y: 728 + d)
        logPath.isSelectable = true
        let finder = NSButton(title: "Show in Finder", target: self, action: #selector(showLog))
        finder.frame = NSRect(x: 14, y: 750 + d, width: 140, height: 28)
        addSubview(finder)
        for v in subviews[movedFrom...] { v.frame.origin.y += Self.audioHeight }   // under the Audio group
        below = subviews[belowFrom...].map { ($0, $0.frame.minY) }
    }

    /// The status takes the height its words need (up to five lines); what is below it follows.
    private func layOutBelowStatus() {
        let width = Self.size.width - 40
        let need = serverStatus.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: width, height: 1000)).height ?? Self.statusMaxHeight
        let h = min(Self.statusMaxHeight, max(16, ceil(need)))
        serverStatus.frame.size.height = h
        let shift = h - Self.statusMaxHeight
        for (v, y) in below { v.frame.origin.y = y + shift }
        let height = Self.size.height + shift
        if frame.height != height {
            setFrameSize(NSSize(width: Self.size.width, height: height))
            onHeight(height)
        }
    }

    func show(_ s: SettingsSnapshot) {
        let titles = s.keyChoices.map(\.title)
        if keyPopUp.itemTitles != titles {
            keyPopUp.removeAllItems()
            keyPopUp.addItems(withTitles: titles)
        }
        if let i = s.keySelected { keyPopUp.selectItem(at: i) } else { keyPopUp.select(nil) }
        keyInUse.stringValue = s.keyInUse
        mute.state = s.muted ? .on : .off
        pin.state = s.pinned ? .on : .off
        show(s.microphone, in: microphonePopUp, for: .microphone)
        show(s.speaker, in: speakerPopUp, for: .speaker)

        let sv = s.server
        serverSwitch.state = sv.on ? .on : .off
        serverStatus.stringValue = sv.status
        serverStatus.textColor = sv.problem ? .systemOrange : (sv.running ? .labelColor : .secondaryLabelColor)
        if portField.currentEditor() == nil { portField.stringValue = String(sv.port) }
        if !portRefused { portNote.stringValue = ServerSettings.portNote; portNote.textColor = .secondaryLabelColor }
        modePopUp.selectItem(at: ServerMode.allCases.firstIndex(of: sv.mode) ?? 0)
        openPage.isEnabled = sv.running
        copyKey.isEnabled = sv.hasKey
        layOutBelowStatus()

        model.stringValue = s.speechModel
        server.stringValue = s.serverSpeech
        device.stringValue = "This device: \(s.deviceId)"
        logPath.stringValue = "Event log: \(s.logPath)"
    }

    /// The Paired devices list: a row per device (name, last seen, Remove), or the words that say why there is none.
    func showDevices(_ shown: PairedDevices.Shown, now: Date = Date()) {
        deviceRows.show(shown, now: now)
    }

    /// The items are added one by one, so two devices with the same title would both stay (the model numbers them anyway).
    private func show(_ p: AudioDevicePopUp, in popUp: NSPopUpButton, for role: AudioRole) {
        shownDevices[role] = p
        if popUp.itemTitles != p.titles {
            popUp.removeAllItems()
            for t in p.titles { popUp.menu?.addItem(NSMenuItem(title: t, action: nil, keyEquivalent: "")) }
        }
        popUp.selectItem(at: p.selected)
    }

    /// A port that was not taken: said beside the field until a good one is entered.
    func refusePort(_ shown: Int) {
        portRefused = true
        portNote.stringValue = ServerSettings.portRefused
        portNote.textColor = .systemRed
        portField.stringValue = String(shown)
    }

    @objc private func pickKey() { onPickKey(keyPopUp.indexOfSelectedItem) }
    @objc private func recordKey() { onRecordKey() }
    @objc private func muteChanged() { onMute(mute.state == .on) }
    @objc private func pinChanged() { onPin(pin.state == .on) }
    @objc private func moveHome() { onMoveHome() }
    @objc private func microphonePicked() { picked(.microphone, microphonePopUp) }
    @objc private func speakerPicked() { picked(.speaker, speakerPopUp) }
    private func picked(_ role: AudioRole, _ popUp: NSPopUpButton) {
        guard let p = shownDevices[role], let item = p.item(at: popUp.indexOfSelectedItem) else { return }
        if popUp.indexOfSelectedItem != p.selected { onPickDevice(role, item) }
    }
    @objc private func showLog() { onShowLog() }
    @objc private func serverChanged() { onServer(serverSwitch.state == .on) }
    @objc private func portEntered() { portRefused = false; onPort(portField.stringValue) }
    @objc private func modePicked() {
        let all = ServerMode.allCases
        if all.indices.contains(modePopUp.indexOfSelectedItem) { onMode(all[modePopUp.indexOfSelectedItem]) }
    }
    @objc private func openPageClicked() { onOpenPage() }
    @objc private func copyKeyClicked() { onCopyKey() }
    @objc private func connectClicked() { onConnect() }

    /// The window background under the controls (drawn, so an off-screen picture has it).
    override func draw(_ dirty: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

/// The rows of the Paired devices list, top to bottom (flipped, so the first device is at the top).
@MainActor
final class DeviceRows: NSView {
    var onRemove: (PairedDevice) -> Void = { _ in }
    var width: CGFloat = 440
    private var devices: [PairedDevice] = []
    private static let rowHeight: CGFloat = 26
    override var isFlipped: Bool { true }

    func show(_ shown: PairedDevices.Shown, now: Date) {
        for v in subviews { v.removeFromSuperview() }
        devices = []
        func word(_ text: String, _ y: CGFloat) {
            let t = NSTextField(labelWithString: text)
            t.font = .systemFont(ofSize: 12); t.textColor = .secondaryLabelColor
            t.frame = NSRect(x: 6, y: y, width: width - 12, height: 16)
            addSubview(t)
        }
        switch shown {
        case .problem(let words): word(words, 4)
        case .list(let list):
            devices = list
            if list.isEmpty { word(PairedDeviceWords.none, 4) }
            for (i, d) in list.enumerated() {
                let y = CGFloat(i) * Self.rowHeight
                let label = NSTextField(labelWithString: PairedDeviceWords.line(d, now: now))
                label.font = .systemFont(ofSize: 12)
                label.lineBreakMode = .byTruncatingTail
                label.frame = NSRect(x: 6, y: y + 5, width: width - 100, height: 16)
                let b = NSButton(title: PairedDeviceWords.remove, target: self, action: #selector(removeClicked(_:)))
                b.controlSize = .small; b.font = .systemFont(ofSize: 11)
                b.tag = i
                b.frame = NSRect(x: width - 82, y: y + 1, width: 74, height: 22)
                addSubview(label); addSubview(b)
            }
        }
        setFrameSize(NSSize(width: width, height: max(CGFloat(devices.count) * Self.rowHeight, 26)))
    }

    @objc private func removeClicked(_ b: NSButton) {
        if devices.indices.contains(b.tag) { onRemove(devices[b.tag]) }
    }
}

/// The window itself: one instance; Settings… again brings it forward.
@MainActor
final class SettingsWindow: NSObject, NSWindowDelegate {
    let view = SettingsView()
    var onClose: () -> Void = {}
    private let window: NSWindow
    private var previousApp: NSRunningApplication?

    override init() {
        window = NSWindow(contentRect: NSRect(origin: .zero, size: SettingsView.size), styleMask: [.titled, .closable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = "Herdr Voice Settings"
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.contentView = view
        window.delegate = self
        view.onHeight = { [weak self] h in
            guard let w = self?.window else { return }
            let top = w.frame.maxY   // the title bar stays where it is
            w.setContentSize(NSSize(width: SettingsView.size.width, height: h))
            w.setFrameTopLeftPoint(NSPoint(x: w.frame.minX, y: top))
        }
    }

    var isOpen: Bool { window.isVisible }

    func open() {
        if !window.isVisible {
            let front = NSWorkspace.shared.frontmostApplication
            previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
            window.center()
        }
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ n: Notification) {
        onClose()
        previousApp?.activate()   // back to the app the person was in
        previousApp = nil
    }
}
