import AppKit

/// The picture with the markup on it, and the pointer's drawing.
/// `MarkupInkView` draws both, the picture first: a highlight darkens what
/// is under it, so it has to be drawn onto the picture, as in the copy. A
/// drag draws with the session's tool; with Text, a click places a field
/// to type in, and a click on a text already there opens it again.
@MainActor
final class MarkupCanvasView: NSView, NSTextFieldDelegate {
    let session: MarkupSession
    /// Keys while the canvas has them (the editor's shortcuts). True when
    /// the key was used.
    var onKey: (NSEvent) -> Bool = { _ in false }
    /// On the live screen the drawing spans every screen and each screen
    /// has a canvas of its own: where this one's screen lies in it, in the
    /// drawing's points from the top left of all the screens together.
    var origin = CGPoint.zero
    /// On the live screen: how much of each mark is left as it fades
    /// away (1 = all of it).
    var shapeAlpha: (MarkupShape) -> CGFloat = { _ in 1 }

    private let inkView = MarkupInkView()

    private var dragStart: CGPoint?
    private var field: NSTextField?
    private var typing: MarkupShape?
    private var typingIsNew = false
    /// When the field being typed in opened, so a double click on the live
    /// screen can tell a field its own first click opened.
    private var typingBegan = Date.distantPast

    init(session: MarkupSession) {
        self.session = session
        super.init(frame: .zero)
        wantsLayer = true
        // Concentric with the frame around it (MarkupFrameView: 12 pt
        // corners, 6 pt wide).
        // On the live screen it is the whole screen: no corners.
        layer?.cornerRadius = session.isLive ? 0 : MarkupFrameView.radius - MarkupEditor.mat
        layer?.masksToBounds = true
        inkView.canvas = self
        addSubview(inkView)
        session.onChange = { [weak self] in self?.refresh() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("MarkupCanvasView is created in code")
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    /// View points per pixel of the picture.
    var zoom: CGFloat {
        if session.isLive { return 1 }
        return session.size.width > 0 ? bounds.width / session.size.width : 1
    }

    var isTyping: Bool { field != nil }

    override func layout() {
        super.layout()
        inkView.frame = bounds
    }

    /// Everything but the field being typed in goes to the canvas.
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let superview else { return nil }
        let local = convert(point, from: superview)
        guard bounds.contains(local) else { return nil }
        if let field, field.frame.contains(local) { return field.hitTest(local) ?? field }
        return self
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: session.tool == .text ? .iBeam : .crosshair)
    }

    func refresh() {
        inkView.needsDisplay = true
        window?.invalidateCursorRects(for: self)
    }

    // MARK: Drawing with the pointer

    /// The pointer in the picture's pixels, kept inside the picture.
    private func point(_ event: NSEvent) -> CGPoint {
        let p = convert(event.locationInWindow, from: nil)
        if session.isLive {
            // Kept inside the drawing, not this screen: a drag carries on
            // onto the next screen.
            return CGPoint(x: min(max(p.x + origin.x, 0), session.size.width),
                           y: min(max(p.y + origin.y, 0), session.size.height))
        }
        let z = max(zoom, 0.0001)
        return CGPoint(x: min(max(p.x, 0), bounds.width) / z, y: min(max(p.y, 0), bounds.height) / z)
    }

    override func mouseDown(with event: NSEvent) {
        // A click beside the field ends the typing, and draws nothing.
        if field != nil {
            endTyping()
            return
        }
        window?.makeFirstResponder(self)
        let p = point(event)
        switch session.tool {
        case .text:
            if let existing = session.text(at: p) {
                beginTyping(existing, isNew: false)
            } else {
                beginTyping(MarkupShape(kind: .text, start: p, end: p, ink: session.ink, weight: session.weight),
                            isNew: true)
            }
        case .crop:
            dragStart = p
            session.draftCrop = CGRect(origin: p, size: .zero)
        case .arrow, .box, .circle, .pen, .highlight, .blur:
            dragStart = p
            var shape = MarkupShape(kind: Self.kind(of: session.tool), start: p, end: p,
                                    ink: session.ink, weight: session.weight)
            if shape.kind == .pen { shape.points = [p] }
            session.draft = shape
        }
        refresh()
    }

    private static func kind(of tool: MarkupTool) -> MarkupShape.Kind {
        switch tool {
        case .arrow: return .arrow
        case .box: return .box
        case .circle: return .circle
        case .pen: return .pen
        case .highlight: return .highlight
        case .blur: return .blur
        case .text, .crop: return .text
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = dragStart else { return }
        var p = point(event)
        if session.tool == .crop {
            session.draftCrop = CGRect(x: min(start.x, p.x), y: min(start.y, p.y),
                                       width: abs(p.x - start.x), height: abs(p.y - start.y))
        } else if let kind = session.draft?.kind {
            let shift = event.modifierFlags.contains(.shift)
            switch kind {
            case .arrow:
                // Shift keeps an arrow level, upright or at 45 degrees.
                if shift { p = Self.straightened(p, from: start) }
            case .circle:
                // Shift keeps a circle round.
                if shift { p = Self.squared(p, from: start) }
            case .pen:
                if shift {
                    // Shift draws one straight line from where the pen
                    // went down.
                    p = Self.straightened(p, from: start)
                    session.draft?.points = [start, p]
                } else if let last = session.draft?.points.last,
                          hypot(p.x - last.x, p.y - last.y) >= 1 / max(zoom, 0.0001) {
                    // A point for each point of the screen the pointer
                    // crossed, no more.
                    session.draft?.points.append(p)
                } else {
                    p = session.draft?.points.last ?? p
                }
            case .box, .text, .highlight, .blur:
                break
            }
            session.draft?.end = p
        }
        redrawDraft()
    }

    /// The mark being dragged: on the live screen every screen's canvas
    /// draws it (the session's onChange is LiveDraw's), else this one.
    private func redrawDraft() {
        if session.isLive {
            session.onChange()
        } else {
            inkView.needsDisplay = true
        }
    }

    private static func straightened(_ p: CGPoint, from start: CGPoint) -> CGPoint {
        let dx = p.x - start.x, dy = p.y - start.y
        let length = hypot(dx, dy)
        guard length > 0 else { return p }
        let step = CGFloat.pi / 4
        let angle = (atan2(dy, dx) / step).rounded() * step
        return CGPoint(x: start.x + cos(angle) * length, y: start.y + sin(angle) * length)
    }

    /// The corner of the square that fits the drag from `start` to `p`.
    private static func squared(_ p: CGPoint, from start: CGPoint) -> CGPoint {
        let dx = p.x - start.x, dy = p.y - start.y
        let side = max(abs(dx), abs(dy))
        return CGPoint(x: start.x + (dx < 0 ? -side : side), y: start.y + (dy < 0 ? -side : side))
    }

    override func mouseUp(with event: NSEvent) {
        guard dragStart != nil else { return }
        dragStart = nil
        // Under 4 points on screen it was a click, not a drag.
        let least = 4 / max(zoom, 0.0001)
        if let rect = session.draftCrop {
            session.draftCrop = nil
            if rect.width >= least, rect.height >= least { session.setCrop(rect) }
        } else if let shape = session.draft {
            session.draft = nil
            let size = shape.rect.size
            let drawn: Bool
            switch shape.kind {
            case .arrow: drawn = hypot(shape.end.x - shape.start.x, shape.end.y - shape.start.y) >= least
            case .pen: drawn = shape.travel >= least
            case .box, .circle, .text, .highlight, .blur: drawn = size.width >= least && size.height >= least
            }
            if drawn { session.add(shape) }
        }
        refresh()
        if session.isLive { session.onChange() }
    }

    override func keyDown(with event: NSEvent) {
        // A key nothing uses is dropped without the system's beep.
        _ = onKey(event)
    }

    // MARK: Typing a text

    private func beginTyping(_ shape: MarkupShape, isNew: Bool) {
        typing = shape
        typingIsNew = isNew
        typingBegan = Date()
        if !isNew { session.hiddenID = shape.id }
        let field = NSTextField(string: shape.text)
        field.isBordered = false
        field.isBezeled = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = MarkupRenderer.font(shape.weight, unit: session.unit * zoom)
        field.textColor = shape.ink.color
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = self
        field.sizeToFit()
        // The field's text starts 2 pt inside its frame.
        let x = (shape.start.x - origin.x) * zoom - 2
        field.frame = NSRect(x: x, y: (shape.start.y - origin.y) * zoom, width: max(40, bounds.width - x),
                             height: field.frame.height)
        addSubview(field)
        self.field = field
        window?.makeFirstResponder(field)
    }

    /// Ends the typing and keeps what was typed (an empty text is no text).
    func endTyping() {
        guard let field, var shape = typing else { return }
        // Cleared first: taking the field away ends its editing, which
        // comes back here.
        self.field = nil
        typing = nil
        let text = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        field.delegate = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        session.hiddenID = nil
        shape.text = text
        if typingIsNew {
            if !text.isEmpty { session.add(shape) }
        } else if text.isEmpty {
            session.remove(shape.id)
        } else {
            session.replace(shape)
        }
        refresh()
    }

    /// On the live screen a double click goes to the app underneath
    /// (LiveDraw). Whether this one is the text field's instead: a double
    /// click inside a text being typed selects a word. A new, empty field
    /// that this double click's own first click opened is dropped, and so
    /// is typing ended by a double click elsewhere.
    func doubleClickIsTyping(_ event: NSEvent) -> Bool {
        guard let field else { return false }
        let fresh = typingIsNew && field.stringValue.isEmpty
            && Date().timeIntervalSince(typingBegan) < NSEvent.doubleClickInterval + 0.1
        if !fresh, field.frame.contains(convert(event.locationInWindow, from: nil)) { return true }
        endTyping()
        return false
    }

    /// Esc while typing: the text is left as it was.
    private func cancelTyping() {
        guard let field else { return }
        self.field = nil
        typing = nil
        field.delegate = nil
        field.removeFromSuperview()
        window?.makeFirstResponder(self)
        session.hiddenID = nil
        refresh()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        endTyping()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            cancelTyping()
            return true
        }
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            endTyping()
            return true
        }
        return false
    }
}

/// The picture and the markup over it: every shape, the one being
/// dragged, and what a crop cuts away, dimmed. Draws only; the canvas
/// takes the mouse.
private final class MarkupInkView: NSView {
    weak var canvas: MarkupCanvasView?

    /// The picture at the size it is shown, in the screen's pixels: made
    /// once, so a redraw while dragging copies it and scales nothing.
    private var shownPicture: CGImage?
    private var shownPixels = CGSize.zero

    override var isFlipped: Bool { true }
    /// On the live screen it is clear where nothing is drawn.
    override var isOpaque: Bool { !(canvas?.session.isLive ?? false) }

    private func picture(of session: MarkupSession) -> CGImage {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let pixels = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        if let shownPicture, shownPixels == pixels { return shownPicture }
        guard pixels.width >= 1, pixels.height >= 1,
              let made = MarkupRenderer.scaled(session.image, width: Int(pixels.width), height: Int(pixels.height))
        else { return session.image }
        shownPicture = made
        shownPixels = pixels
        return made
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let canvas, let ctx = NSGraphicsContext.current?.cgContext else { return }
        let session = canvas.session
        let zoom = canvas.zoom
        if !session.isLive {
            MarkupRenderer.drawImage(picture(of: session), in: bounds, ctx)
        }
        ctx.saveGState()
        ctx.scaleBy(x: zoom, y: zoom)
        ctx.translateBy(x: -canvas.origin.x, y: -canvas.origin.y)
        for shape in session.shapes where shape.id != session.hiddenID {
            let alpha = canvas.shapeAlpha(shape)
            guard alpha > 0 else { continue }
            if alpha < 1 {
                // The whole mark fades as one, its overlapping parts too.
                ctx.saveGState()
                ctx.setAlpha(alpha)
                ctx.beginTransparencyLayer(auxiliaryInfo: nil)
                MarkupRenderer.draw(shape, in: ctx, session: session)
                ctx.endTransparencyLayer()
                ctx.restoreGState()
            } else {
                MarkupRenderer.draw(shape, in: ctx, session: session)
            }
        }
        if let draft = session.draft {
            MarkupRenderer.draw(draft, in: ctx, session: session)
        }
        ctx.restoreGState()

        guard let crop = session.draftCrop ?? session.crop, crop.width > 0, crop.height > 0 else { return }
        let kept = CGRect(x: crop.minX * zoom, y: crop.minY * zoom, width: crop.width * zoom, height: crop.height * zoom)
        ctx.saveGState()
        ctx.addRect(bounds)
        ctx.addRect(kept)
        ctx.setFillColor(NSColor.black.withAlphaComponent(0.6).cgColor)
        ctx.fillPath(using: .evenOdd)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1)
        ctx.stroke(kept.insetBy(dx: 0.5, dy: 0.5))
        ctx.restoreGState()
    }
}
