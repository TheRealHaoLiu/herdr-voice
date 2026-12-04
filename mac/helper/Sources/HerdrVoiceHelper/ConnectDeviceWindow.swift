// "Connect a Device…": in the network mode with the server running, a one-time pairing link from the server as a QR code
// with its address in words; in the local mode, what has to change, and the web page and the access key for a browser on
// this Mac. What it shows is `ConnectDeviceContent` (Kit); the app asks the server for the code (`ServerPairing`).
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import HerdrVoiceHelperKit

/// The window's content. Also drawn off screen by `--indicator-pictures`.
@MainActor
final class ConnectDeviceView: NSView {
    var onOpenPage: () -> Void = {}
    var onCopyKey: () -> Void = {}
    var onNewCode: () -> Void = {}

    /// The size with the QR code; the window takes the height its content needs.
    static let size = NSSize(width: 380, height: 430)
    /// Called when the content's height changed (the window follows).
    var onHeight: (CGFloat) -> Void = { _ in }
    static let qrSide: CGFloat = 220
    private let heading = NSTextField(labelWithString: "")
    private let qr = NSImageView()
    private let address = NSTextField(labelWithString: "")
    private let text = NSTextField(wrappingLabelWithString: "")
    private let openPage = NSButton(title: PanelMenu.openPageTitle, target: nil, action: nil)
    private let copyKey = NSButton(title: "Copy Access Key", target: nil, action: nil)
    private let newCode = NSButton(title: "New Code", target: nil, action: nil)

    override var isFlipped: Bool { true }

    init() {
        super.init(frame: NSRect(origin: .zero, size: Self.size))
        let w = Self.size.width
        heading.font = .systemFont(ofSize: 13, weight: .semibold)
        heading.frame = NSRect(x: 20, y: 18, width: w - 40, height: 18)
        heading.lineBreakMode = .byTruncatingTail
        qr.imageScaling = .scaleNone
        qr.wantsLayer = true
        qr.layer?.backgroundColor = NSColor.white.cgColor
        qr.layer?.cornerRadius = 6
        qr.frame = NSRect(x: (w - Self.qrSide) / 2, y: 46, width: Self.qrSide, height: Self.qrSide)
        address.font = .monospacedSystemFont(ofSize: 12, weight: .medium)
        address.alignment = .center
        address.isSelectable = true
        address.lineBreakMode = .byTruncatingMiddle
        address.frame = NSRect(x: 20, y: 274, width: w - 40, height: 18)
        text.font = .systemFont(ofSize: 12)
        text.textColor = .secondaryLabelColor
        text.frame = NSRect(x: 20, y: 300, width: w - 40, height: 80)
        for (b, sel) in [(openPage, #selector(openPageClicked)), (copyKey, #selector(copyKeyClicked)), (newCode, #selector(newCodeClicked))] {
            b.target = self; b.action = sel
        }
        for v in [heading, qr, address, text, openPage, copyKey, newCode] as [NSView] { addSubview(v) }
    }
    required init?(coder: NSCoder) { fatalError("not used") }

    func show(_ c: ConnectDeviceContent) {
        let w = Self.size.width
        heading.stringValue = c.heading
        text.stringValue = c.text
        var showQR = false
        var buttons: [NSButton] = []
        switch c {
        case .link(let l):
            qr.image = Self.code(for: l.url)
            address.stringValue = l.address
            showQR = qr.image != nil
            buttons = [newCode]
        case .localMode:
            buttons = [openPage, copyKey]
        case .failed:
            buttons = [newCode]
        case .serverOff, .asking:
            break
        }
        qr.isHidden = !showQR
        address.isHidden = !showQR
        // without the code, the words move up under the heading; everything is as tall as its words need
        let textTop: CGFloat = showQR ? 300 : 46
        let need = c.text.isEmpty ? 0 : ceil(text.cell?.cellSize(forBounds: NSRect(x: 0, y: 0, width: w - 40, height: 1000)).height ?? 48)
        text.frame = NSRect(x: 20, y: textTop, width: w - 40, height: need)
        newCode.title = { if case .failed = c { return "Try Again" } else { return "New Code" } }()
        for b in [openPage, copyKey, newCode] { b.isHidden = !buttons.contains(b) }
        let widths: [NSButton: CGFloat] = [openPage: 156, copyKey: 140, newCode: 120]
        let total = buttons.reduce(CGFloat(0)) { $0 + (widths[$1] ?? 120) } + CGFloat(max(0, buttons.count - 1)) * 8
        var x = (w - total) / 2
        let y = textTop + need + (need > 0 ? 16 : 4)
        for b in buttons {
            b.frame = NSRect(x: x, y: y, width: widths[b] ?? 120, height: 28)
            x += (widths[b] ?? 120) + 8
        }
        let height = (buttons.isEmpty ? y : y + 28) + 20
        if frame.height != height {
            setFrameSize(NSSize(width: w, height: height))
            onHeight(height)
        }
    }

    /// The link as a QR code (CoreImage's generator), black on white with its quiet zone, scaled without smoothing to fit.
    static func code(for link: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(link.utf8)
        f.correctionLevel = "M"
        guard let out = f.outputImage else { return nil }
        let side = qrSide - 16
        let scale = floor(side / out.extent.width)
        guard scale >= 1 else { return nil }
        let big = out.samplingNearest().transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        guard let cg = CIContext(options: [.useSoftwareRenderer: false]).createCGImage(big, from: big.extent) else { return nil }
        return NSImage(cgImage: cg, size: NSSize(width: big.extent.width, height: big.extent.height))
    }

    @objc private func openPageClicked() { onOpenPage() }
    @objc private func copyKeyClicked() { onCopyKey() }
    @objc private func newCodeClicked() { onNewCode() }

    override func draw(_ dirty: NSRect) {
        NSColor.windowBackgroundColor.setFill()
        bounds.fill()
    }
}

/// The window: one instance, brought forward when opened again.
@MainActor
final class ConnectDeviceWindow: NSObject, NSWindowDelegate {
    let view = ConnectDeviceView()
    var onClose: () -> Void = {}
    private let window: NSWindow
    private var previousApp: NSRunningApplication?

    override init() {
        window = NSWindow(contentRect: NSRect(origin: .zero, size: ConnectDeviceView.size), styleMask: [.titled, .closable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = ConnectDeviceContent.title
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.contentView = view
        window.delegate = self
        view.onHeight = { [weak self] h in
            guard let w = self?.window else { return }
            let top = w.frame.maxY   // the title bar stays where it is
            w.setContentSize(NSSize(width: ConnectDeviceView.size.width, height: h))
            w.setFrameTopLeftPoint(NSPoint(x: w.frame.minX, y: top))
        }
    }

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

/// The question "A device wants to pair": a small window that comes to the front (the one place the helper takes the focus,
/// because someone has to answer) with Allow and Deny. What is asked and how it ends is `PairApprovals` (Kit).
@MainActor
final class PairApprovalWindow: NSObject, NSWindowDelegate {
    let request: PairRequest
    /// Called once with the answer; a window closed some other way (the close button) is a Deny.
    var onAnswer: (Bool) -> Void = { _ in }
    private let window: NSWindow
    private var answered = false
    private var previousApp: NSRunningApplication?

    init(_ r: PairRequest) {
        request = r
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 380, height: 150), styleMask: [.titled, .closable],
                          backing: .buffered, defer: false)
        super.init()
        window.title = PairApprovalWords.title
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        window.delegate = self
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 380, height: 150))
        let message = NSTextField(wrappingLabelWithString: PairApprovalWords.message(r))
        message.font = .systemFont(ofSize: 13, weight: .semibold)
        message.frame = NSRect(x: 20, y: 90, width: 340, height: 40)
        let detail = NSTextField(wrappingLabelWithString: PairApprovalWords.detail)
        detail.font = .systemFont(ofSize: 12)
        detail.textColor = .secondaryLabelColor
        detail.frame = NSRect(x: 20, y: 52, width: 340, height: 34)
        let allow = NSButton(title: PairApprovalWords.allow, target: self, action: #selector(allowClicked))
        // No default button: this window jumps in front of whatever the person is typing, and a stray Return must not pair
        // an unknown device. Allow is a click; Escape is Deny.
        allow.frame = NSRect(x: 270, y: 12, width: 90, height: 28)
        let deny = NSButton(title: PairApprovalWords.deny, target: self, action: #selector(denyClicked))
        deny.keyEquivalent = "\u{1b}"
        deny.frame = NSRect(x: 172, y: 12, width: 90, height: 28)
        for v in [message, detail, allow, deny] as [NSView] { content.addSubview(v) }
        window.contentView = content
    }

    func open() {
        let front = NSWorkspace.shared.frontmostApplication
        previousApp = front?.processIdentifier == ProcessInfo.processInfo.processIdentifier ? nil : front
        window.center()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    /// The request is gone (it ran out): the window closes without an answer.
    func dismiss() {
        answered = true
        window.close()
    }

    @objc private func allowClicked() { finish(true) }
    @objc private func denyClicked() { finish(false) }

    private func finish(_ allow: Bool) {
        guard !answered else { return }
        answered = true
        onAnswer(allow)
        window.close()
    }

    func windowWillClose(_ n: Notification) {
        if !answered { answered = true; onAnswer(false) }   // the close button says no
        previousApp?.activate()
        previousApp = nil
    }
}
