import AppKit

/// A picture kept on screen (the pin in the markup bar): it stays where
/// the editor showed it, above other windows and on every Space, without
/// the bar. Drag it to move it. The pointer on it shows a close button;
/// a right-click has Copy, Mark Up, Show in Finder and Close. It never
/// takes the keys, and it is gone when Eddeh quits.
@MainActor
final class MarkupPin: NSObject {
    private static var pins: [MarkupPin] = []

    static var count: Int { pins.count }
    static var frames: [NSRect] { pins.map { $0.window.frame } }

    private let window: NSPanel
    private let image: CGImage
    private let url: URL
    private let kind: CaptureKind
    private weak var model: AppModel?

    /// `frame` is where the picture is on screen now, in screen points.
    static func show(image: CGImage, url: URL, kind: CaptureKind, frame: NSRect, model: AppModel) {
        let pin = MarkupPin(image: image, url: url, kind: kind, frame: frame, model: model)
        pins.append(pin)
        pin.window.orderFrontRegardless()
        pin.window.invalidateShadow()
        DebugHooks.note("markup: kept on screen, \(Int(frame.width))x\(Int(frame.height)) pt, \(pins.count) in all")
    }

    static func closeAll() {
        for pin in pins { pin.window.orderOut(nil) }
        pins = []
    }

    private init(image: CGImage, url: URL, kind: CaptureKind, frame: NSRect, model: AppModel) {
        self.image = image
        self.url = url
        self.kind = kind
        self.model = model
        let shown = NSRect(x: frame.minX.rounded(), y: frame.minY.rounded(),
                           width: max(24, frame.width.rounded()), height: max(24, frame.height.rounded()))
        window = NSPanel(contentRect: shown, styleMask: [.borderless, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        super.init()
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.level = .floating
        window.isFloatingPanel = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let view = MarkupPinView(image: image)
        view.onClose = { [weak self] in self?.close() }
        view.makeMenu = { [weak self] in self?.menu() }
        window.contentView = view
        window.setFrame(shown, display: true)
    }

    private func close() {
        window.orderOut(nil)
        Self.pins.removeAll { $0 === self }
    }

    // MARK: Right-click

    private func menu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(item("Copy", #selector(copyPicture)))
        menu.addItem(item("Mark Up", #selector(markUp)))
        menu.addItem(item("Show in Finder", #selector(reveal)))
        menu.addItem(.separator())
        menu.addItem(item("Close", #selector(closeFromMenu)))
        return menu
    }

    private func item(_ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        return item
    }

    private var fileExists: Bool { FileManager.default.fileExists(atPath: url.path) }

    @objc private func copyPicture() {
        if fileExists {
            Clipboard.copyImage(at: url)
        } else {
            // The capture was deleted from history since: the pixels
            // shown here are all there is.
            guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
            else { return }
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setData(png, forType: .png)
        }
        HUD.shared.show("Copied", imageURL: fileExists ? url : nil)
    }

    @objc private func markUp() {
        guard let model else { return }
        if model.markUp(fileAt: url, kind: kind) { close() }
    }

    @objc private func reveal() {
        guard fileExists else {
            HUD.shared.show("That capture is no longer in history", symbol: "exclamationmark.triangle.fill",
                            duration: 3)
            return
        }
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    @objc private func closeFromMenu() {
        close()
    }
}

/// The pinned picture: drawn to fill its window, with round corners.
private final class MarkupPinView: NSView {
    private let image: CGImage
    var onClose: () -> Void = {}
    var makeMenu: () -> NSMenu? = { nil }

    private let closeButton = MarkupPinCloseButton(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
    private var area: NSTrackingArea?

    init(image: CGImage) {
        self.image = image
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.masksToBounds = true
        closeButton.isHidden = true
        closeButton.onClick = { [weak self] in self?.onClose() }
        addSubview(closeButton)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("MarkupPinView is created in code")
    }

    /// A drag anywhere on the picture moves it.
    override var mouseDownCanMoveWindow: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func layout() {
        super.layout()
        // The view's y runs up: the button is at the top left.
        closeButton.frame = NSRect(x: 6, y: bounds.height - 28, width: 22, height: 22)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: bounds)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        self.area = area
    }

    override func mouseEntered(with event: NSEvent) { closeButton.isHidden = false }
    override func mouseExited(with event: NSEvent) { closeButton.isHidden = true }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }
}

/// A dark round button with a white cross, readable on any picture.
private final class MarkupPinCloseButton: NSView {
    var onClick: () -> Void = {}

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Close"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("Close")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("MarkupPinCloseButton is created in code")
    }

    /// A press here is the button's, not a drag of the picture.
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let circle = bounds.insetBy(dx: 1, dy: 1)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.72).cgColor)
        ctx.fillEllipse(in: circle)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(0.5)
        ctx.strokeEllipse(in: circle.insetBy(dx: 0.25, dy: 0.25))
        let arm: CGFloat = 3.5
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.5)
        ctx.setLineCap(.round)
        ctx.move(to: CGPoint(x: bounds.midX - arm, y: bounds.midY - arm))
        ctx.addLine(to: CGPoint(x: bounds.midX + arm, y: bounds.midY + arm))
        ctx.move(to: CGPoint(x: bounds.midX - arm, y: bounds.midY + arm))
        ctx.addLine(to: CGPoint(x: bounds.midX + arm, y: bounds.midY - arm))
        ctx.strokePath()
    }

    override func mouseDown(with event: NSEvent) {}

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick() }
    }

    override func accessibilityPerformPress() -> Bool {
        onClick()
        return true
    }
}
