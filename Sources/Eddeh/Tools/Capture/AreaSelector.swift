import AppKit

/// Eddeh's own area selection, used by text capture: a crosshair over
/// every screen, drag a rectangle, Esc or a plain click to cancel, like
/// ⌘⇧4. The pixels are then taken inside Eddeh (CaptureService), because
/// /usr/sbin/screencapture launched by Eddeh only sees the wallpaper on
/// Ahmed's Mac even though Eddeh has Screen Recording (2026-12-04).
@MainActor
final class AreaSelector {
    private var windows: [OverlayWindow] = []
    private var continuation: CheckedContinuation<CGRect?, Never>?
    private var previousApp: NSRunningApplication?
    private var resignObserver: NSObjectProtocol?

    /// The selected rectangle in global top-left points (CoreGraphics
    /// display space), or nil when cancelled.
    static func select() async -> CGRect? {
        let selector = AreaSelector()
        return await withCheckedContinuation { continuation in
            selector.continuation = continuation
            selector.show()
        }
    }

    private func show() {
        previousApp = NSWorkspace.shared.frontmostApplication
        for screen in NSScreen.screens {
            let view = SelectionView(frame: NSRect(origin: .zero, size: screen.frame.size))
            view.onFinish = { [weak self] rect in self?.finish(rect) }
            let window = OverlayWindow(screen: screen, view: view)
            windows.append(window)
            window.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
        let mouse = NSEvent.mouseLocation
        let start = windows.first { NSMouseInRect(mouse, $0.frame, false) } ?? windows.first
        start?.makeKey()
        NSCursor.crosshair.set()
        // Switching apps mid-selection cancels it.
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.finish(nil) }
        }
    }

    private func finish(_ rect: NSRect?) {
        guard let continuation else { return }
        self.continuation = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        for window in windows { window.orderOut(nil) }
        windows = []
        NSCursor.arrow.set()
        if NSApp.isActive, let previousApp, previousApp != NSRunningApplication.current {
            previousApp.activate(options: [])
        }
        continuation.resume(returning: rect.map(Self.globalTopLeft))
    }

    /// AppKit's screen space (bottom-left of the main screen) to
    /// CoreGraphics display space (top-left of the main screen).
    static func globalTopLeft(_ rect: NSRect) -> CGRect {
        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: rect.minX, y: mainHeight - rect.maxY, width: rect.width, height: rect.height)
    }
}

/// A clear window over one whole screen, above everything (screen saver
/// level), that takes the mouse and keys. Used by the area selector and the
/// screen ruler.
final class OverlayWindow: NSWindow {
    init(screen: NSScreen, view: NSView) {
        super.init(contentRect: screen.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        setFrame(screen.frame, display: false)
        contentView = view
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        level = .screenSaver
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    }

    override var canBecomeKey: Bool { true }
}

private final class SelectionView: NSView {
    var onFinish: (NSRect?) -> Void = { _ in }
    private var start: NSPoint?
    private var current: NSPoint?

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
    }

    override func mouseDown(with event: NSEvent) {
        start = convert(event.locationInWindow, from: nil)
        current = start
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        var point = convert(event.locationInWindow, from: nil)
        point.x = min(max(point.x, 0), bounds.width)
        point.y = min(max(point.y, 0), bounds.height)
        current = point
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        guard let rect = selection, rect.width >= 4, rect.height >= 4, let window else {
            onFinish(nil)  // a click without a drag cancels, as with ⌘⇧4
            return
        }
        onFinish(window.convertToScreen(convert(rect, to: nil)))
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onFinish(nil) }  // Esc
    }

    override func cancelOperation(_ sender: Any?) {
        onFinish(nil)
    }

    private var selection: NSRect? {
        guard let start, let current else { return nil }
        return NSRect(
            x: min(start.x, current.x), y: min(start.y, current.y),
            width: abs(current.x - start.x), height: abs(current.y - start.y))
    }

    override func draw(_ dirtyRect: NSRect) {
        // An almost clear fill so the window takes clicks everywhere.
        NSColor.black.withAlphaComponent(0.001).setFill()
        bounds.fill()
        guard let rect = selection?.integral, rect.width > 0, rect.height > 0 else { return }
        NSColor.white.withAlphaComponent(0.12).setFill()
        rect.fill()
        let outer = NSBezierPath(rect: rect.insetBy(dx: -0.5, dy: -0.5))
        outer.lineWidth = 1
        NSColor.black.withAlphaComponent(0.6).setStroke()
        outer.stroke()
        let inner = NSBezierPath(rect: rect.insetBy(dx: 0.5, dy: 0.5))
        inner.lineWidth = 1
        NSColor.white.withAlphaComponent(0.9).setStroke()
        inner.stroke()

        // The size in points, beside the pointer, as ⌘⇧4 shows it.
        let label = "\(Int(rect.width)) × \(Int(rect.height))" as NSString
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = label.size(withAttributes: attributes)
        let anchor = current ?? NSPoint(x: rect.maxX, y: rect.minY)
        var box = NSRect(x: anchor.x + 10, y: anchor.y - size.height - 12,
                         width: size.width + 10, height: size.height + 4)
        if box.maxX > bounds.maxX { box.origin.x = anchor.x - box.width - 10 }
        if box.minY < bounds.minY { box.origin.y = anchor.y + 10 }
        NSColor.black.withAlphaComponent(0.65).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        label.draw(at: NSPoint(x: box.minX + 5, y: box.minY + 2), withAttributes: attributes)
    }
}
