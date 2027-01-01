import AppKit
import CoreImage
import ImageIO
import SwiftUI

// Beautify a screenshot (2026-12-28, Ahmed's "all 6" on a list from
// Toolbox for Mac, item 3: "add a background, padding and a shadow in
// markup"). In the markup editor the Background button (G) puts the
// capture on a background: a gradient, the desktop picture blurred, or
// nothing (clear), with padding around it, a shadow under it, rounded
// corners and, if picked, a fixed shape (16:9, 4:3, 1:1). Copy, Save and
// Keep on screen give the picture on its background; the capture's own
// file is never changed, as with any markup.

/// What the picture stands on.
enum MarkupBackdropStyle: String, CaseIterable, Identifiable {
    case desktop, sky, dusk, mint, sand, graphite, light, clear

    var id: String { rawValue }

    var title: String {
        switch self {
        case .desktop: return "Desktop picture"
        case .sky: return "Sky"
        case .dusk: return "Dusk"
        case .mint: return "Mint"
        case .sand: return "Sand"
        case .graphite: return "Graphite"
        case .light: return "Light"
        case .clear: return "Clear"
        }
    }

    /// A gradient's two colors, from the top left to the bottom right.
    /// The desktop picture and clear have none.
    var colors: (NSColor, NSColor)? {
        func rgb(_ hex: Int) -> NSColor {
            NSColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                    blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        }
        switch self {
        case .sky: return (rgb(0x9CCBFA), rgb(0x3A78E8))
        case .dusk: return (rgb(0x7A6AD8), rgb(0x272463))
        case .mint: return (rgb(0xB4EBD5), rgb(0x34A884))
        case .sand: return (rgb(0xF6E8CC), rgb(0xD5AE72))
        case .graphite: return (rgb(0x55555C), rgb(0x1C1C1E))
        case .light: return (rgb(0xF7F7F9), rgb(0xE2E2E7))
        case .desktop, .clear: return nil
        }
    }
}

/// The shape of the whole picture: as the capture and its padding make
/// it, or widened (or heightened) to a fixed one.
enum MarkupBackdropRatio: String, CaseIterable, Identifiable {
    case auto, wide, classic, square

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Auto"
        case .wide: return "16:9"
        case .classic: return "4:3"
        case .square: return "1:1"
        }
    }

    var value: CGFloat? {
        switch self {
        case .auto: return nil
        case .wide: return 16.0 / 9
        case .classic: return 4.0 / 3
        case .square: return 1
        }
    }
}

/// The choices of one background. The last ones are kept (UserDefaults
/// `MarkupBackdrop…`), but an editor always opens without a background:
/// nothing is added that the person didn't pick for this capture.
struct MarkupBackdrop: Equatable {
    var style: MarkupBackdropStyle = .sky
    /// 0 to 1: none to wide (`layout`).
    var padding: CGFloat = 0.5
    /// 0 to 1: none to deep.
    var shadow: CGFloat = 0.5
    var rounded = true
    var ratio: MarkupBackdropRatio = .auto

    /// The choices from last time, or the defaults above.
    static var saved: MarkupBackdrop {
        let defaults = UserDefaults.standard
        var made = MarkupBackdrop()
        if let style = MarkupBackdropStyle(rawValue: defaults.string(forKey: "MarkupBackdropStyle") ?? "") {
            made.style = style
        }
        if defaults.object(forKey: "MarkupBackdropPadding") != nil {
            made.padding = min(1, max(0, CGFloat(defaults.double(forKey: "MarkupBackdropPadding"))))
        }
        if defaults.object(forKey: "MarkupBackdropShadow") != nil {
            made.shadow = min(1, max(0, CGFloat(defaults.double(forKey: "MarkupBackdropShadow"))))
        }
        if defaults.object(forKey: "MarkupBackdropRound") != nil {
            made.rounded = defaults.bool(forKey: "MarkupBackdropRound")
        }
        if let ratio = MarkupBackdropRatio(rawValue: defaults.string(forKey: "MarkupBackdropRatio") ?? "") {
            made.ratio = ratio
        }
        return made
    }

    func save() {
        let defaults = UserDefaults.standard
        defaults.set(style.rawValue, forKey: "MarkupBackdropStyle")
        defaults.set(Double(padding), forKey: "MarkupBackdropPadding")
        defaults.set(Double(shadow), forKey: "MarkupBackdropShadow")
        defaults.set(rounded, forKey: "MarkupBackdropRound")
        defaults.set(ratio.rawValue, forKey: "MarkupBackdropRatio")
    }

    /// The whole picture's size and where the capture sits in it, in the
    /// capture's pixels, y down.
    struct Layout: Equatable {
        var size: CGSize
        var picture: CGRect
    }

    /// The padding grows with the capture, so a full screen and a small
    /// button both get a margin that looks like one: at the middle of the
    /// slider 6% of the longer side plus 24 pt.
    func layout(for content: CGSize, unit: CGFloat) -> Layout {
        let pad = (padding * (0.12 * max(content.width, content.height) + 48 * unit)).rounded()
        var size = CGSize(width: content.width + 2 * pad, height: content.height + 2 * pad)
        if let ratio = ratio.value, size.height > 0 {
            if size.width / size.height < ratio {
                size.width = (size.height * ratio).rounded()
            } else {
                size.height = (size.width / ratio).rounded()
            }
        }
        let picture = CGRect(x: ((size.width - content.width) / 2).rounded(),
                             y: ((size.height - content.height) / 2).rounded(),
                             width: content.width, height: content.height)
        return Layout(size: size, picture: picture)
    }

    /// The capture's corners, in its pixels: a Mac window's 10 pt.
    func radius(for picture: CGSize, unit: CGFloat) -> CGFloat {
        guard rounded else { return 0 }
        return max(0, min(10 * unit, picture.width / 2, picture.height / 2))
    }

    /// The shadow under the capture, in its pixels: how soft, how far
    /// down, how dark. None at 0.
    func shadowLook(unit: CGFloat) -> (blur: CGFloat, drop: CGFloat, alpha: CGFloat)? {
        guard shadow > 0.01 else { return nil }
        return ((6 + 40 * shadow) * unit, (2 + 12 * shadow) * unit, 0.18 + 0.32 * shadow)
    }
}

/// Draws a background. Like `MarkupRenderer`, into contexts whose y runs
/// down; the editor's view and the copy use the same code.
@MainActor
enum MarkupBackdropRenderer {
    /// The capture (cut to `area`, its marks on it) on the background:
    /// what Copy, Save and Keep on screen give.
    static func flatten(_ session: MarkupSession, area: CGRect, backdrop: MarkupBackdrop) -> CGImage? {
        let unit = session.unit
        let layout = backdrop.layout(for: area.size, unit: unit)
        guard layout.size.width >= 1, layout.size.height >= 1,
              let ctx = MarkupRenderer.bitmap(width: Int(layout.size.width), height: Int(layout.size.height),
                                              like: session.image)
        else { return nil }
        ctx.translateBy(x: 0, y: layout.size.height)
        ctx.scaleBy(x: 1, y: -1)
        fill(backdrop.style, in: CGRect(origin: .zero, size: layout.size), ctx)
        let place = layout.picture
        let radius = backdrop.radius(for: place.size, unit: unit)
        ctx.saveGState()
        if let look = backdrop.shadowLook(unit: unit) {
            // Offsets are the bitmap's own, whose y runs up: a negative one
            // is down on the picture.
            ctx.setShadow(offset: CGSize(width: 0, height: -look.drop), blur: look.blur,
                          color: NSColor(white: 0, alpha: look.alpha).cgColor)
        }
        // The shadow falls from the capture itself, its rounded corners
        // and see-through parts (a window's own shadow) too.
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        ctx.addPath(CGPath(roundedRect: place, cornerWidth: radius, cornerHeight: radius, transform: nil))
        ctx.clip()
        ctx.translateBy(x: place.minX - area.minX, y: place.minY - area.minY)
        MarkupRenderer.drawMarked(session, in: ctx)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
        return ctx.makeImage()
    }

    /// The background and the shadow, without the capture, at `scale`
    /// pixels of this image per pixel of the capture: the editor shows the
    /// capture's own canvas over it.
    static func underlay(_ backdrop: MarkupBackdrop, layout: MarkupBackdrop.Layout, unit: CGFloat,
                         scale: CGFloat, like image: CGImage) -> CGImage? {
        let width = Int((layout.size.width * scale).rounded()), height = Int((layout.size.height * scale).rounded())
        guard width >= 1, height >= 1,
              let ctx = MarkupRenderer.bitmap(width: width, height: height, like: image) else { return nil }
        ctx.translateBy(x: 0, y: CGFloat(height))
        ctx.scaleBy(x: 1, y: -1)
        ctx.scaleBy(x: scale, y: scale)
        fill(backdrop.style, in: CGRect(origin: .zero, size: layout.size), ctx)
        if let look = backdrop.shadowLook(unit: unit) {
            let place = layout.picture
            let radius = backdrop.radius(for: place.size, unit: unit)
            // Shadows ignore the scale: they are in this image's pixels.
            ctx.setShadow(offset: CGSize(width: 0, height: -look.drop * scale), blur: look.blur * scale,
                          color: NSColor(white: 0, alpha: look.alpha).cgColor)
            ctx.setFillColor(NSColor(white: 0.5, alpha: 1).cgColor)
            ctx.addPath(CGPath(roundedRect: place, cornerWidth: radius, cornerHeight: radius, transform: nil))
            ctx.fillPath()
        }
        return ctx.makeImage()
    }

    static func fill(_ style: MarkupBackdropStyle, in rect: CGRect, _ ctx: CGContext) {
        if let colors = style.colors {
            let (top, bottom) = colors
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let gradient = CGGradient(colorsSpace: space, colors: [top.cgColor, bottom.cgColor] as CFArray,
                                            locations: [0, 1])
            else { return }
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: rect.minY),
                                   end: CGPoint(x: rect.maxX, y: rect.maxY),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            ctx.restoreGState()
        } else if style == .desktop {
            guard let picture = desktopPicture() else {
                // No desktop picture could be read: Graphite in its place.
                return fill(.graphite, in: rect, ctx)
            }
            // Fills the whole background, cut where it overflows.
            let ratio = CGFloat(picture.width) / CGFloat(max(1, picture.height))
            var drawn = rect
            if rect.width / max(1, rect.height) > ratio {
                drawn.size.height = rect.width / ratio
                drawn.origin.y = rect.midY - drawn.height / 2
            } else {
                drawn.size.width = rect.height * ratio
                drawn.origin.x = rect.midX - drawn.width / 2
            }
            ctx.saveGState()
            ctx.clip(to: rect)
            ctx.interpolationQuality = .high
            MarkupRenderer.drawImage(picture, in: drawn, ctx)
            ctx.restoreGState()
        }
        // Clear: nothing, the PNG is see-through around the capture.
    }

    // MARK: The desktop picture

    private static var desktopCache: (url: URL, image: CGImage)?

    /// The desktop picture of the screen with the pointer, small and
    /// blurred (a background, not a second picture to read). Read once
    /// per picture. Nil when macOS gives no file that can be read (some
    /// moving wallpapers).
    static func desktopPicture() -> CGImage? {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main,
              let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        if let desktopCache, desktopCache.url == url { return desktopCache.image }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceThumbnailMaxPixelSize: 720,
                                        kCGImageSourceCreateThumbnailWithTransform: true]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            DebugHooks.note("markup: no desktop picture from \(url.lastPathComponent)")
            return nil
        }
        let input = CIImage(cgImage: small)
        let blurred = input.clampedToExtent().applyingGaussianBlur(sigma: 18).cropped(to: input.extent)
        let image = CIContext().createCGImage(blurred, from: input.extent) ?? small
        desktopCache = (url, image)
        return image
    }
}

/// The background in the editor, behind the capture's canvas: drawn by
/// `MarkupBackdropRenderer.underlay` at the screen's pixels, so it looks
/// as the copy will. Clear shows a faint checkerboard, as image apps do
/// for see-through parts. Draws only: the frame around it moves the
/// window.
final class MarkupBackdropView: NSView {
    private var backdrop: MarkupBackdrop?
    private var placed: MarkupBackdrop.Layout?
    private var unit: CGFloat = 1
    private var source: CGImage?
    private var made: CGImage?
    private var madeKey: String?

    override var isFlipped: Bool { true }

    func show(_ backdrop: MarkupBackdrop?, layout: MarkupBackdrop.Layout?, unit: CGFloat, image: CGImage) {
        self.backdrop = backdrop
        placed = layout
        self.unit = unit
        source = image
        isHidden = backdrop == nil
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let backdrop, let layout = placed, let source, let ctx = NSGraphicsContext.current?.cgContext,
              layout.size.width > 0 else { return }
        if backdrop.style == .clear {
            NSColor(white: 0.22, alpha: 1).setFill()
            bounds.fill()
            NSColor(white: 0.28, alpha: 1).setFill()
            let cell: CGFloat = 8
            var y: CGFloat = 0
            var row = 0
            while y < bounds.height {
                var x: CGFloat = row % 2 == 0 ? 0 : cell
                while x < bounds.width {
                    NSRect(x: x, y: y, width: cell, height: cell).fill()
                    x += 2 * cell
                }
                y += cell
                row += 1
            }
        }
        let scale = (window?.backingScaleFactor ?? 2) * bounds.width / layout.size.width
        let key = "\(backdrop) \(layout) \(Int(bounds.width))x\(Int(bounds.height)) \(scale)"
        if madeKey != key {
            made = MarkupBackdropRenderer.underlay(backdrop, layout: layout, unit: unit, scale: scale, like: source)
            madeKey = key
        }
        guard let made else { return }
        ctx.saveGState()
        ctx.translateBy(x: 0, y: bounds.height)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(made, in: bounds)
        ctx.restoreGState()
    }
}

// MARK: The bar's button and its choices

/// The bar's Background button: lit gray while the capture has a
/// background (the accent color is for the tool in use). A click puts
/// the last background on, if there is none, and shows the choices.
struct MarkupBackdropButton: View {
    @ObservedObject var session: MarkupSession
    @State private var showing = false
    @State private var hovering = false

    var body: some View {
        let isOn = session.backdrop != nil
        Button {
            if session.backdrop == nil { session.backdrop = .saved }
            showing.toggle()
        } label: {
            Image(systemName: "photo.artframe")
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white.opacity(isOn ? 1 : 0.86))
                .frame(width: MarkupBarLook.button, height: MarkupBarLook.button)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(isOn ? 0.18 : (hovering ? 0.1 : 0))))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip("Background · G")
        .accessibilityLabel("Background")
        .accessibilityAddTraits(isOn ? .isSelected : [])
        .popover(isPresented: $showing, arrowEdge: .top) {
            MarkupBackdropChoices(session: session)
        }
    }
}

/// The background's choices: None and the styles, padding, shadow, round
/// corners and the shape.
struct MarkupBackdropChoices: View {
    @ObservedObject var session: MarkupSession

    var body: some View {
        let isOn = session.backdrop != nil
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 3) {
                swatch(nil)
                ForEach(MarkupBackdropStyle.allCases) { swatch($0) }
            }
            Group {
                slider("Padding", \.padding)
                slider("Shadow", \.shadow)
                HStack {
                    Text("Corners").frame(width: 58, alignment: .leading)
                    Toggle("Round", isOn: binding(\.rounded))
                        .toggleStyle(.checkbox)
                    Spacer(minLength: 0)
                }
                HStack {
                    Text("Shape").frame(width: 58, alignment: .leading)
                    Picker("Shape", selection: binding(\.ratio)) {
                        ForEach(MarkupBackdropRatio.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                }
            }
            .opacity(isOn ? 1 : 0.4)
            .disabled(!isOn)
        }
        .font(.system(size: 12))
        .padding(14)
        .frame(width: 310)
        .environment(\.colorScheme, .dark)
    }

    private func slider(_ title: String, _ key: WritableKeyPath<MarkupBackdrop, CGFloat>) -> some View {
        HStack {
            Text(title).frame(width: 58, alignment: .leading)
            Slider(value: binding(key), in: 0...1)
                .controlSize(.small)
        }
    }

    private func binding<Value>(_ key: WritableKeyPath<MarkupBackdrop, Value>) -> Binding<Value> {
        Binding(get: { (session.backdrop ?? .saved)[keyPath: key] },
                set: { value in
                    var next = session.backdrop ?? .saved
                    next[keyPath: key] = value
                    session.backdrop = next
                })
    }

    /// One style as a dot (nil is None), a white ring around the one in use.
    private func swatch(_ style: MarkupBackdropStyle?) -> some View {
        let isOn = session.backdrop?.style == style || (style == nil && session.backdrop == nil)
        return Button {
            if let style {
                var next = session.backdrop ?? .saved
                next.style = style
                session.backdrop = next
            } else {
                session.backdrop = nil
            }
        } label: {
            dot(style)
                .frame(width: 22, height: 22)
                .padding(2)
                .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5).opacity(isOn ? 1 : 0))
                .frame(width: 28, height: 28)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .tip(style?.title ?? "None")
        .accessibilityLabel(style?.title ?? "No background")
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    @ViewBuilder
    private func dot(_ style: MarkupBackdropStyle?) -> some View {
        switch style {
        case nil:
            Circle().fill(Color.white.opacity(0.08))
                .overlay(Image(systemName: "nosign").font(.system(size: 11, weight: .medium))
                    .foregroundColor(.white.opacity(0.7)))
        case .clear?:
            Circle().strokeBorder(Color.white.opacity(0.6), style: StrokeStyle(lineWidth: 1.2, dash: [2.5, 2]))
        case .desktop?:
            if let picture = MarkupBackdropRenderer.desktopPicture() {
                Image(decorative: picture, scale: 1).resizable().aspectRatio(contentMode: .fill)
                    .clipShape(Circle())
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.5))
            } else {
                Circle().fill(Color(white: 0.25))
                    .overlay(Image(systemName: "photo").font(.system(size: 10)).foregroundColor(.white.opacity(0.7)))
            }
        case let style?:
            let (top, bottom) = style.colors ?? (NSColor.gray, NSColor.gray)
            Circle()
                .fill(LinearGradient(colors: [Color(nsColor: top), Color(nsColor: bottom)],
                                     startPoint: .topLeading, endPoint: .bottomTrailing))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.5))
        }
    }
}
