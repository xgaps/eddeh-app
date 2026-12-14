import AppKit

/// Which screen to capture, when the Mac has more than one. The Screen
/// button sits in Eddeh's panel, so the pointer is always on the panel's
/// screen when it is clicked, and "the screen under the pointer" could
/// never be the other one. As with macOS's own "Capture Entire Screen"
/// (⌘⇧5), every screen then waits for a click: the one under the pointer
/// is outlined, the others are dimmed, a click on a screen captures it,
/// and Esc, a right-click or switching apps cancels.
@MainActor
final class ScreenPicker {
    /// Kept while the chooser is up, so it outlives the call that made it.
    private static var current: ScreenPicker?

    private var windows: [OverlayWindow] = []
    private var views: [ScreenPickView] = []
    private var continuation: CheckedContinuation<CGDirectDisplayID?, Never>?
    private var previousApp: NSRunningApplication?
    private var resignObserver: NSObjectProtocol?

    static var isPicking: Bool { current != nil }

    /// The display the person clicked, or nil when cancelled.
    static func pick() async -> CGDirectDisplayID? {
        guard current == nil else { return nil }
        let picker = ScreenPicker()
        current = picker
        return await withCheckedContinuation { continuation in
            picker.continuation = continuation
            picker.show()
        }
    }

    private func show() {
        previousApp = NSWorkspace.shared.frontmostApplication
        let mouse = NSEvent.mouseLocation
        for screen in NSScreen.screens {
            guard let display = screen.displayID else { continue }
            let view = ScreenPickView(frame: NSRect(origin: .zero, size: screen.frame.size),
                                      name: screen.localizedName)
            // A window that appears under a resting pointer hears no
            // "entered", so the first outline is set here.
            view.isHovered = NSMouseInRect(mouse, screen.frame, false)
            view.onPick = { [weak self] in self?.finish(display) }
            view.onCancel = { [weak self] in self?.finish(nil) }
            view.onEnter = { [weak self, weak view] in self?.hover(view) }
            let window = OverlayWindow(screen: screen, view: view)
            views.append(view)
            windows.append(window)
            window.orderFrontRegardless()
        }
        guard !windows.isEmpty else { return finish(nil) }
        // Esc reaches a key window of the active app only.
        NSApp.activate(ignoringOtherApps: true)
        let start = windows.first { NSMouseInRect(mouse, $0.frame, false) } ?? windows.first
        start?.makeKey()
        // Switching apps cancels it.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(nil) }
        }
    }

    /// The pointer came onto this screen: it alone is outlined.
    private func hover(_ view: ScreenPickView?) {
        for other in views { other.isHovered = other === view }
    }

    private func finish(_ display: CGDirectDisplayID?) {
        guard let continuation else { return }
        self.continuation = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        resignObserver = nil
        for window in windows { window.orderOut(nil) }
        windows = []
        views = []
        ScreenPicker.current = nil
        // The app from before comes back in front, so its windows are
        // captured the way they looked.
        if NSApp.isActive, let previousApp, previousApp != NSRunningApplication.current {
            previousApp.activate(options: [])
        }
        continuation.resume(returning: display)
    }
}

/// One screen of the chooser: clear and outlined under the pointer, dimmed
/// otherwise, with a short label in its middle.
private final class ScreenPickView: NSView {
    var onPick: () -> Void = {}
    var onCancel: () -> Void = {}
    var onEnter: () -> Void = {}
    var isHovered = false {
        didSet { if isHovered != oldValue { needsDisplay = true } }
    }

    private let screenName: String
    private var pressed = false

    init(frame: NSRect, name: String) {
        screenName = name
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
            owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseEntered(with event: NSEvent) {
        onEnter()
    }

    override func mouseMoved(with event: NSEvent) {
        if !isHovered { onEnter() }
    }

    override func mouseExited(with event: NSEvent) {
        isHovered = false
    }

    override func mouseDown(with event: NSEvent) {
        pressed = true
    }

    override func mouseUp(with event: NSEvent) {
        // Only a click that began on this screen, not the end of the
        // click that opened the chooser.
        guard pressed else { return }
        pressed = false
        onPick()
    }

    override func rightMouseDown(with event: NSEvent) {
        onCancel()
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onCancel() }  // Esc
    }

    override func cancelOperation(_ sender: Any?) {
        onCancel()
    }

    override func draw(_ dirtyRect: NSRect) {
        // An almost clear fill so the window takes clicks everywhere.
        NSColor.black.withAlphaComponent(0.001).setFill()
        bounds.fill()
        if isHovered {
            let edge = NSBezierPath(rect: bounds.insetBy(dx: 2, dy: 2))
            edge.lineWidth = 4
            NSColor.white.withAlphaComponent(0.9).setStroke()
            edge.stroke()
        } else {
            NSColor.black.withAlphaComponent(0.35).setFill()
            bounds.fill()
        }
        drawLabel()
    }

    private func drawLabel() {
        let strength: CGFloat = isHovered ? 1 : 0.6
        let title = "Click to capture this screen" as NSString
        let detail = "\(screenName) · Esc to cancel" as NSString
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 15, weight: .semibold),
            .foregroundColor: NSColor.white.withAlphaComponent(strength),
        ]
        let detailAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.7 * strength),
        ]
        let titleSize = title.size(withAttributes: titleAttributes)
        let detailSize = detail.size(withAttributes: detailAttributes)
        let width = max(titleSize.width, detailSize.width) + 40
        let height = titleSize.height + detailSize.height + 28
        let box = NSRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                         width: width, height: height).integral
        NSColor.black.withAlphaComponent(isHovered ? 0.78 : 0.55).setFill()
        NSBezierPath(roundedRect: box, xRadius: 14, yRadius: 14).fill()
        // The view's y runs upward: the title sits above the detail.
        title.draw(at: NSPoint(x: box.midX - titleSize.width / 2, y: box.maxY - 12 - titleSize.height),
                   withAttributes: titleAttributes)
        detail.draw(at: NSPoint(x: box.midX - detailSize.width / 2, y: box.minY + 12),
                    withAttributes: detailAttributes)
    }
}
