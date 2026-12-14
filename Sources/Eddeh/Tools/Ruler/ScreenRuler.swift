import AppKit

/// Screen ruler (⌃⌥R, or Ruler in the Tools card). A clear overlay on every
/// screen, like text capture's crosshair (OverlayWindow). Click a start
/// point, click an end point: the line shows its length in points, with
/// width × height for a slanted line and pixels on Retina screens, and the
/// length is copied. Shift keeps the line horizontal or vertical. A
/// magnifier beside the pointer shows the pixels around the point. The
/// next click starts a new line; Esc or a right-click closes the ruler.
///
/// Points snap to the centers of the screen's pixels, so lengths are whole
/// pixels. A line stays on the screen it started on (screens can have
/// different scales). The magnifier reads a still image of each screen
/// taken as the ruler opens; without Screen Recording it is left out.
@MainActor
final class ScreenRuler {
    private static var current: ScreenRuler?

    private var views: [RulerView] = []
    private var windows: [OverlayWindow] = []
    private var snapshots: [CGDirectDisplayID: CGImage] = [:]
    private var previousApp: NSRunningApplication?
    private var resignObserver: NSObjectProtocol?

    /// In AppKit's global points, snapped to pixel centers.
    private(set) var start: NSPoint?
    private(set) var end: NSPoint?
    private(set) var lineScreen: NSScreen?
    /// The line is finished (and copied); the next click starts a new one.
    private(set) var finished = false
    /// Where the pointer is, unsnapped, for placing the magnifier.
    private(set) var pointer = NSEvent.mouseLocation

    static var isOpen: Bool { current != nil }

    /// Opens the ruler, or closes it if it is open (the hotkey toggles).
    static func toggle() {
        if let current {
            current.close()
        } else {
            let ruler = ScreenRuler()
            current = ruler
            ruler.show()
        }
    }

    /// Debug hook: opens the ruler with a finished line between two points
    /// in global top-left points (CoreGraphics display space).
    static func debugMeasure(from a: CGPoint, to b: CGPoint) {
        if current == nil { toggle() }
        guard let ruler = current else { return }
        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let start = NSPoint(x: a.x, y: mainHeight - a.y)
        let end = NSPoint(x: b.x, y: mainHeight - b.y)
        ruler.pointer = start
        ruler.click()
        ruler.pointer = end
        ruler.update()
        ruler.click()
    }

    static func debugClose() { current?.close() }

    private func show() {
        previousApp = NSWorkspace.shared.frontmostApplication
        // Take the still images before the overlay is on screen.
        if CGPreflightScreenCaptureAccess() {
            for screen in NSScreen.screens {
                guard let id = screen.displayID,
                      let image = CGWindowListCreateImage(AreaSelector.globalTopLeft(screen.frame),
                                                          .optionOnScreenOnly, kCGNullWindowID, [.bestResolution])
                else { continue }
                snapshots[id] = image
            }
        }
        for screen in NSScreen.screens {
            let view = RulerView(frame: NSRect(origin: .zero, size: screen.frame.size), ruler: self, screen: screen)
            let window = OverlayWindow(screen: screen, view: view)
            views.append(view)
            windows.append(window)
            window.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
        pointer = NSEvent.mouseLocation
        windows.first { NSMouseInRect(pointer, $0.frame, false) }?.makeKey()
        NSCursor.crosshair.set()
        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
        redraw()
    }

    func close() {
        guard Self.current === self else { return }
        Self.current = nil
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
        for window in windows { window.orderOut(nil) }
        windows = []
        views = []
        snapshots = [:]
        NSCursor.arrow.set()
        if NSApp.isActive, let previousApp, previousApp != NSRunningApplication.current {
            previousApp.activate(options: [])
        }
    }

    // MARK: Events (from the views)

    func pointerMoved() {
        pointer = NSEvent.mouseLocation
        // Keys (Esc, Shift) go to the key window: keep it the one in use.
        if let window = windows.first(where: { NSMouseInRect(pointer, $0.frame, false) }), !window.isKeyWindow {
            window.makeKey()
        }
        update()
    }

    func click() {
        guard let screen = Self.screen(at: pointer) else { return }
        if start == nil || finished {
            let point = Self.snap(pointer, to: screen)
            start = point
            end = point
            lineScreen = screen
            finished = false
        } else if let measurement, measurement.pixels > 0 {
            finished = true
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(measurement.copyText, forType: .string)
            DebugHooks.note("ruler: \(measurement.title) \(measurement.detail) copied")
        }
        redraw()
    }

    /// Moves the line's end to the pointer (Shift keeps it straight).
    func update() {
        if let start, let lineScreen, !finished {
            var target = pointer
            if NSEvent.modifierFlags.contains(.shift) {
                if abs(target.x - start.x) >= abs(target.y - start.y) {
                    target.y = start.y
                } else {
                    target.x = start.x
                }
            }
            end = Self.snap(target, to: lineScreen)
        }
        redraw()
    }

    private func redraw() {
        for view in views { view.needsDisplay = true }
    }

    // MARK: Measuring

    var measurement: RulerMeasurement? {
        guard let start, let end, let lineScreen else { return nil }
        let scale = lineScreen.backingScaleFactor
        return RulerMeasurement(dx: ((end.x - start.x) * scale).rounded(),
                                dy: ((end.y - start.y) * scale).rounded(),
                                scale: scale)
    }

    /// The pixel the magnifier centers on: the line's end while drawing a
    /// line (it may differ from the pointer with Shift), else the pointer.
    var focus: NSPoint {
        if let end, !finished { return end }
        guard let screen = Self.screen(at: pointer) else { return pointer }
        return Self.snap(pointer, to: screen)
    }

    func snapshot(for screen: NSScreen) -> CGImage? {
        screen.displayID.flatMap { snapshots[$0] }
    }

    static func screen(at point: NSPoint) -> NSScreen? {
        NSScreen.screens.first { NSMouseInRect(point, $0.frame, false) }
    }

    /// The center of the screen pixel under `point`, clamped to the screen.
    static func snap(_ point: NSPoint, to screen: NSScreen) -> NSPoint {
        let frame = screen.frame
        let scale = screen.backingScaleFactor
        func axis(_ value: CGFloat, _ origin: CGFloat, _ length: CGFloat) -> CGFloat {
            let pixel = min(max(((value - origin) * scale).rounded(.down), 0), length * scale - 1)
            return origin + (pixel + 0.5) / scale
        }
        return NSPoint(x: axis(point.x, frame.minX, frame.width), y: axis(point.y, frame.minY, frame.height))
    }
}

/// A line's length. dx and dy are in screen pixels.
struct RulerMeasurement {
    let dx: CGFloat
    let dy: CGFloat
    let scale: CGFloat

    var pixels: CGFloat { (dx * dx + dy * dy).squareRoot() }
    var points: CGFloat { pixels / scale }

    /// "240 pt"
    var title: String { "\(Self.number(points)) pt" }

    /// "200 × 133 · 480 px": width × height for a slanted line, and pixels
    /// when the screen has more than one pixel per point.
    var detail: String {
        var parts: [String] = []
        if dx != 0 && dy != 0 {
            parts.append("\(Self.number(abs(dx) / scale)) × \(Self.number(abs(dy) / scale))")
        }
        if scale != 1 { parts.append("\(Self.number(pixels)) px") }
        return parts.joined(separator: " · ")
    }

    /// The length in points, as a bare number to paste into a design tool.
    var copyText: String { Self.number(points) }

    /// Whole numbers without a decimal, others with one ("120.5").
    static func number(_ value: CGFloat) -> String {
        let tenths = (value * 10).rounded() / 10
        return tenths == tenths.rounded() ? String(Int(tenths)) : String(format: "%.1f", tenths)
    }
}

private final class RulerView: NSView {
    private unowned let ruler: ScreenRuler
    private let screen: NSScreen

    /// The magnifier shows 15 × 15 pixels, each 8 pt wide.
    private static let span = 15
    private static let cell: CGFloat = 8

    init(frame: NSRect, ruler: ScreenRuler, screen: NSScreen) {
        self.ruler = ruler
        self.screen = screen
        super.init(frame: frame)
        addTrackingArea(NSTrackingArea(
            rect: .zero, options: [.mouseMoved, .activeAlways, .inVisibleRect, .cursorUpdate],
            owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    override func mouseMoved(with event: NSEvent) {
        NSCursor.crosshair.set()
        ruler.pointerMoved()
    }

    override func mouseDragged(with event: NSEvent) { ruler.pointerMoved() }

    override func mouseDown(with event: NSEvent) {
        ruler.pointerMoved()
        ruler.click()
    }

    override func rightMouseDown(with event: NSEvent) { ruler.close() }

    override func flagsChanged(with event: NSEvent) { ruler.update() }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { ruler.close() }  // Esc
    }

    override func cancelOperation(_ sender: Any?) { ruler.close() }

    /// Global AppKit points to this view's coordinates.
    private func local(_ point: NSPoint) -> NSPoint {
        NSPoint(x: point.x - screen.frame.minX, y: point.y - screen.frame.minY)
    }

    override func draw(_ dirtyRect: NSRect) {
        // An almost clear fill so the window takes clicks everywhere.
        NSColor.black.withAlphaComponent(0.001).setFill()
        bounds.fill()
        if ruler.lineScreen?.displayID == screen.displayID, let start = ruler.start, let end = ruler.end {
            drawLine(from: local(start), to: local(end))
        }
        if ScreenRuler.screen(at: ruler.pointer)?.displayID == screen.displayID {
            drawMagnifier()
        }
    }

    // MARK: Line and label

    private func drawLine(from a: NSPoint, to b: NSPoint) {
        let length = hypot(b.x - a.x, b.y - a.y)
        let path = NSBezierPath()
        path.move(to: a)
        path.line(to: b)
        if length > 0 {
            // Short ticks across each end.
            let normal = NSPoint(x: -(b.y - a.y) / length * 5, y: (b.x - a.x) / length * 5)
            for end in [a, b] {
                path.move(to: NSPoint(x: end.x - normal.x, y: end.y - normal.y))
                path.line(to: NSPoint(x: end.x + normal.x, y: end.y + normal.y))
            }
        } else {
            path.move(to: NSPoint(x: a.x - 5, y: a.y))
            path.line(to: NSPoint(x: a.x + 5, y: a.y))
            path.move(to: NSPoint(x: a.x, y: a.y - 5))
            path.line(to: NSPoint(x: a.x, y: a.y + 5))
        }
        path.lineCapStyle = .round
        path.lineWidth = 3
        NSColor.black.withAlphaComponent(0.55).setStroke()
        path.stroke()
        path.lineWidth = 1
        NSColor.white.setStroke()
        path.stroke()

        guard let measurement = ruler.measurement, measurement.pixels > 0 else { return }
        drawLabel(measurement, from: a, to: b, length: length)
    }

    private func drawLabel(_ measurement: RulerMeasurement, from a: NSPoint, to b: NSPoint, length: CGFloat) {
        let title = measurement.title as NSString
        var detailText = measurement.detail
        if ruler.finished { detailText += detailText.isEmpty ? "Copied" : " · Copied" }
        let detail = detailText as NSString
        let titleAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .semibold),
            .foregroundColor: NSColor.white,
        ]
        let detailAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .regular),
            .foregroundColor: NSColor.white.withAlphaComponent(0.7),
        ]
        let titleSize = title.size(withAttributes: titleAttributes)
        let detailSize = detail.length > 0 ? detail.size(withAttributes: detailAttributes) : .zero
        let size = NSSize(width: max(titleSize.width, detailSize.width) + 14,
                          height: titleSize.height + detailSize.height + 6)

        // Beside the middle of the line, on the side its normal points to
        // (up for a flat line, right for an upright one).
        var normal = NSPoint(x: -(b.y - a.y) / length, y: (b.x - a.x) / length)
        if normal.y < 0 || (normal.y == 0 && normal.x < 0) { normal = NSPoint(x: -normal.x, y: -normal.y) }
        let reach = abs(normal.x) * size.width / 2 + abs(normal.y) * size.height / 2 + 8
        let middle = NSPoint(x: (a.x + b.x) / 2 + normal.x * reach, y: (a.y + b.y) / 2 + normal.y * reach)
        var box = NSRect(x: middle.x - size.width / 2, y: middle.y - size.height / 2,
                         width: size.width, height: size.height)
        box.origin.x = min(max(box.minX, 6), bounds.maxX - box.width - 6)
        box.origin.y = min(max(box.minY, 6), bounds.maxY - box.height - 6)

        NSColor.black.withAlphaComponent(0.72).setFill()
        NSBezierPath(roundedRect: box, xRadius: 6, yRadius: 6).fill()
        title.draw(at: NSPoint(x: box.midX - titleSize.width / 2, y: box.maxY - 3 - titleSize.height),
                   withAttributes: titleAttributes)
        if detail.length > 0 {
            detail.draw(at: NSPoint(x: box.midX - detailSize.width / 2, y: box.minY + 3),
                        withAttributes: detailAttributes)
        }
    }

    // MARK: Magnifier

    private func drawMagnifier() {
        guard let image = ruler.snapshot(for: screen), let context = NSGraphicsContext.current?.cgContext
        else { return }
        let side = CGFloat(Self.span) * Self.cell
        let pointer = local(ruler.pointer)
        var box = NSRect(x: pointer.x + 18, y: pointer.y - 18 - side, width: side, height: side)
        if box.maxX > bounds.maxX - 4 { box.origin.x = pointer.x - 18 - side }
        if box.minY < bounds.minY + 4 { box.origin.y = pointer.y + 18 }

        // The focus pixel in the image (top-left origin). The image may not
        // be exactly frame × backingScaleFactor, so scale by its own size.
        let focus = local(ruler.focus)
        let scaleX = CGFloat(image.width) / bounds.width
        let scaleY = CGFloat(image.height) / bounds.height
        let column = (focus.x * scaleX).rounded(.down)
        let row = CGFloat(image.height) - 1 - (focus.y * scaleY).rounded(.down)
        let half = CGFloat(Self.span / 2)
        let wanted = CGRect(x: column - half, y: row - half, width: CGFloat(Self.span), height: CGFloat(Self.span))
        let available = wanted.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))

        let clip = NSBezierPath(roundedRect: box, xRadius: 10, yRadius: 10)
        NSGraphicsContext.saveGraphicsState()
        clip.addClip()
        NSColor.black.setFill()
        box.fill()
        if !available.isEmpty, let crop = image.cropping(to: available) {
            context.interpolationQuality = .none
            let destination = CGRect(
                x: box.minX + (available.minX - wanted.minX) * Self.cell,
                y: box.maxY - (available.minY - wanted.minY + available.height) * Self.cell,
                width: available.width * Self.cell, height: available.height * Self.cell)
            context.draw(crop, in: destination)
        }
        // The pixel being measured.
        let center = NSRect(x: box.minX + half * Self.cell, y: box.minY + half * Self.cell,
                            width: Self.cell, height: Self.cell)
        NSColor.black.withAlphaComponent(0.7).setStroke()
        let outer = NSBezierPath(rect: center.insetBy(dx: -1, dy: -1))
        outer.lineWidth = 1
        outer.stroke()
        NSColor.white.setStroke()
        let inner = NSBezierPath(rect: center)
        inner.lineWidth = 1
        inner.stroke()
        NSGraphicsContext.restoreGraphicsState()

        NSColor.white.withAlphaComponent(0.35).setStroke()
        let rim = NSBezierPath(roundedRect: box.insetBy(dx: 0.5, dy: 0.5), xRadius: 10, yRadius: 10)
        rim.lineWidth = 1
        rim.stroke()
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID? {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber).map { CGDirectDisplayID($0.uint32Value) }
    }
}
