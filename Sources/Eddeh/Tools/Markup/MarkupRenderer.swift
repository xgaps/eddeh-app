import AppKit
import ImageIO

/// Draws markup. Every function draws into a context whose units are the
/// picture's pixels with y down: the canvas scales its (flipped) view to
/// that, and `flatten` flips a bitmap, so what is seen while drawing and
/// what is copied come from the same code.
@MainActor
enum MarkupRenderer {
    static func draw(_ shape: MarkupShape, in ctx: CGContext, session: MarkupSession) {
        let unit = session.unit
        ctx.saveGState()
        defer { ctx.restoreGState() }
        switch shape.kind {
        case .arrow: arrow(shape, in: ctx, unit: unit)
        case .box: box(shape, in: ctx, unit: unit)
        case .circle: circle(shape, in: ctx, unit: unit)
        case .pen: pen(shape, in: ctx, unit: unit)
        case .highlight: highlight(shape, in: ctx, unit: unit, overScreen: session.isLive)
        case .blur: blur(shape, in: ctx, session: session)
        case .text: text(shape, in: ctx, unit: unit)
        }
    }

    // MARK: Shapes

    /// A line with a round start and a filled head at `end`.
    private static func arrow(_ shape: MarkupShape, in ctx: CGContext, unit: CGFloat) {
        let width = shape.weight.line * unit
        let a = shape.start, b = shape.end
        let length = hypot(b.x - a.x, b.y - a.y)
        guard length > 0.5 else { return }
        let ux = (b.x - a.x) / length, uy = (b.y - a.y) / length
        // The head grows with the line, and never takes more than most of
        // a short arrow.
        let head = min(length * 0.7, width * 3 + 6 * unit)
        let half = head * 0.5
        let base = CGPoint(x: b.x - ux * head, y: b.y - uy * head)
        let color = shape.ink.color.cgColor
        ctx.setStrokeColor(color)
        ctx.setFillColor(color)
        ctx.setLineWidth(min(width, half * 1.2))
        ctx.setLineCap(.round)
        ctx.move(to: a)
        // Ends a little inside the head, so no gap shows at the joint.
        ctx.addLine(to: CGPoint(x: base.x + ux * head * 0.15, y: base.y + uy * head * 0.15))
        ctx.strokePath()
        ctx.move(to: b)
        ctx.addLine(to: CGPoint(x: base.x - uy * half, y: base.y + ux * half))
        ctx.addLine(to: CGPoint(x: base.x + uy * half, y: base.y - ux * half))
        ctx.closePath()
        ctx.fillPath()
    }

    private static func box(_ shape: MarkupShape, in ctx: CGContext, unit: CGFloat) {
        let rect = shape.rect
        guard rect.width > 0.5, rect.height > 0.5 else { return }
        let width = shape.weight.line * unit
        ctx.setStrokeColor(shape.ink.color.cgColor)
        ctx.setLineWidth(width)
        ctx.setLineJoin(.round)
        ctx.addPath(rounded(rect, radius: width))
        ctx.strokePath()
    }

    /// The ellipse that fits the dragged rectangle, as an outline.
    private static func circle(_ shape: MarkupShape, in ctx: CGContext, unit: CGFloat) {
        let rect = shape.rect
        guard rect.width > 0.5, rect.height > 0.5 else { return }
        ctx.setStrokeColor(shape.ink.color.cgColor)
        ctx.setLineWidth(shape.weight.line * unit)
        ctx.addEllipse(in: rect)
        ctx.strokePath()
    }

    /// A line drawn by hand. It bends at each point's midway to the next
    /// with the point itself as the pull, so the pointer's small steps
    /// come out as one curve and not as corners.
    private static func pen(_ shape: MarkupShape, in ctx: CGContext, unit: CGFloat) {
        let points = shape.points
        guard points.count >= 2 else { return }
        ctx.setStrokeColor(shape.ink.color.cgColor)
        ctx.setLineWidth(shape.weight.line * unit)
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        ctx.move(to: points[0])
        if points.count > 2 {
            for index in 1..<(points.count - 1) {
                let here = points[index], next = points[index + 1]
                ctx.addQuadCurve(to: CGPoint(x: (here.x + next.x) / 2, y: (here.y + next.y) / 2), control: here)
            }
        }
        ctx.addLine(to: points[points.count - 1])
        ctx.strokePath()
    }

    /// A marker's stroke: the color darkens what is under it and the text
    /// there stays readable. White can't darken, so it is laid over. On the
    /// live screen there is nothing under it in the drawing to darken: the
    /// window lays its color over the screen, so it is lighter there, or
    /// it would hide the text it marks.
    private static func highlight(_ shape: MarkupShape, in ctx: CGContext, unit: CGFloat, overScreen: Bool) {
        let rect = shape.rect
        guard rect.width > 0.5, rect.height > 0.5 else { return }
        if overScreen {
            ctx.setFillColor(shape.ink.color.withAlphaComponent(shape.ink == .black ? 0.25 : 0.35).cgColor)
        } else if shape.ink == .white {
            ctx.setFillColor(shape.ink.color.withAlphaComponent(0.45).cgColor)
        } else {
            ctx.setBlendMode(.multiply)
            ctx.setFillColor(shape.ink.color.withAlphaComponent(shape.ink == .black ? 0.3 : 0.55).cgColor)
        }
        ctx.addPath(rounded(rect, radius: 2 * unit))
        ctx.fillPath()
    }

    /// The softened picture, shown only inside the rectangle.
    private static func blur(_ shape: MarkupShape, in ctx: CGContext, session: MarkupSession) {
        let rect = shape.rect.intersection(session.bounds)
        guard rect.width > 0.5, rect.height > 0.5 else { return }
        guard let soft = session.soft else {
            // No softened picture could be made: cover it, never show it.
            ctx.setFillColor(NSColor(white: 0.5, alpha: 1).cgColor)
            ctx.fill(rect)
            return
        }
        ctx.clip(to: rect)
        ctx.interpolationQuality = .high
        drawImage(soft, in: session.bounds, ctx)
    }

    private static func text(_ shape: MarkupShape, in ctx: CGContext, unit: CGFloat) {
        guard !shape.text.isEmpty else { return }
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        (shape.text as NSString).draw(at: shape.start, withAttributes: textAttributes(shape, unit: unit))
        NSGraphicsContext.current = previous
    }

    static func font(_ weight: MarkupWeight, unit: CGFloat) -> NSFont {
        NSFont.systemFont(ofSize: weight.text * unit, weight: .semibold)
    }

    private static func textAttributes(_ shape: MarkupShape, unit: CGFloat) -> [NSAttributedString.Key: Any] {
        [.font: font(shape.weight, unit: unit), .foregroundColor: shape.ink.color]
    }

    static func textSize(_ shape: MarkupShape, unit: CGFloat) -> CGSize {
        (shape.text as NSString).size(withAttributes: textAttributes(shape, unit: unit))
    }

    /// A rounded rectangle whose radius never passes half a side (Core
    /// Graphics stops the app on one that does).
    private static func rounded(_ rect: CGRect, radius: CGFloat) -> CGPath {
        let r = max(0, min(radius, rect.width / 2, rect.height / 2))
        return CGPath(roundedRect: rect, cornerWidth: r, cornerHeight: r, transform: nil)
    }

    /// An image the right way up in a context whose y runs down.
    static func drawImage(_ image: CGImage, in rect: CGRect, _ ctx: CGContext) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(image, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    // MARK: Pictures

    static func bitmap(width: Int, height: Int, like image: CGImage) -> CGContext? {
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        // The capture's own color space (the screen's), when a bitmap can
        // be made in it; sRGB else.
        if let space = image.colorSpace, space.model == .rgb,
           let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                               space: space, bitmapInfo: info) {
            return ctx
        }
        guard let srgb = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                         space: srgb, bitmapInfo: info)
    }

    /// The picture shrunk until one of its pixels covers a 12 pt square of
    /// the capture. Drawn back at full size it is a blur, and what was
    /// there can't be read back out of it: the detail is gone, not hidden.
    static func soften(_ image: CGImage, unit: CGFloat) -> CGImage? {
        let cell = 12 * max(1, unit)
        let width = max(1, Int((CGFloat(image.width) / cell).rounded(.up)))
        let height = max(1, Int((CGFloat(image.height) / cell).rounded(.up)))
        guard let ctx = bitmap(width: width, height: height, like: image) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    /// The picture at another size, for showing it: the canvas draws this
    /// one pixel for pixel.
    static func scaled(_ image: CGImage, width: Int, height: Int) -> CGImage? {
        guard width >= 1, height >= 1, let ctx = bitmap(width: width, height: height, like: image) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }

    /// The picture with everything drawn on it, cut to the crop, and on
    /// its background if it has one (MarkupBackdrop): what Copy, Save and
    /// the pin give.
    static func flatten(_ session: MarkupSession) -> CGImage? {
        let full = session.bounds
        let area = (session.crop ?? full).intersection(full).integral
        guard area.width >= 1, area.height >= 1 else { return nil }
        if let backdrop = session.backdrop {
            return MarkupBackdropRenderer.flatten(session, area: area, backdrop: backdrop)
        }
        guard let ctx = bitmap(width: Int(area.width), height: Int(area.height), like: session.image)
        else { return nil }
        // y down, with the crop's corner at the origin.
        ctx.translateBy(x: 0, y: area.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.translateBy(x: -area.minX, y: -area.minY)
        drawMarked(session, in: ctx)
        return ctx.makeImage()
    }

    /// The whole picture and every shape on it, its top left at the
    /// context's origin (y down).
    static func drawMarked(_ session: MarkupSession, in ctx: CGContext) {
        drawImage(session.image, in: session.bounds, ctx)
        for shape in session.shapes {
            draw(shape, in: ctx, session: session)
        }
    }

    /// A PNG that says how many pixels make a point, as macOS's own
    /// screenshots do, so it opens at the capture's size.
    @discardableResult
    static func writePNG(_ image: CGImage, to url: URL, unit: CGFloat) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { return false }
        let dpi = 72 * unit
        let properties: [CFString: Any] = [kCGImagePropertyDPIWidth: dpi, kCGImagePropertyDPIHeight: dpi]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        return CGImageDestinationFinalize(destination)
    }
}
