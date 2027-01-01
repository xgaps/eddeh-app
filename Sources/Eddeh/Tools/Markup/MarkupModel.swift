import AppKit
import ImageIO

/// What a drag on the picture draws.
enum MarkupTool: String, CaseIterable, Identifiable {
    case arrow, box, circle, pen, text, highlight, blur, crop

    var id: String { rawValue }

    var title: String {
        switch self {
        case .arrow: return "Arrow"
        case .box: return "Box"
        case .circle: return "Circle"
        case .pen: return "Pen"
        case .text: return "Text"
        case .highlight: return "Highlight"
        case .blur: return "Blur"
        case .crop: return "Crop"
        }
    }

    var symbol: String {
        switch self {
        case .arrow: return "arrow.up.right"
        case .box: return "rectangle"
        case .circle: return "circle"
        case .pen: return "scribble"
        case .text: return "textformat"
        case .highlight: return "highlighter"
        case .blur: return "drop"
        case .crop: return "crop"
        }
    }

    /// The letter that picks it while the editor has the keys.
    var key: String {
        switch self {
        case .arrow: return "a"
        case .box: return "r"
        case .circle: return "o"
        case .pen: return "p"
        case .text: return "t"
        case .highlight: return "h"
        case .blur: return "b"
        case .crop: return "c"
        }
    }

    /// The tools of drawing on the live screen (LiveDraw): a blur or a
    /// crop needs a picture under it.
    static let live: [MarkupTool] = [.pen, .arrow, .box, .circle, .text, .highlight]

    /// Blur and crop have no color; highlight, blur and crop no thickness.
    var usesInk: Bool { self != .blur && self != .crop }
    var usesWeight: Bool {
        switch self {
        case .arrow, .box, .circle, .pen, .text: return true
        case .highlight, .blur, .crop: return false
        }
    }
}

/// The six colors of the bar (the prototype's).
enum MarkupInk: String, CaseIterable, Identifiable {
    case red, yellow, green, blue, white, black

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var color: NSColor {
        switch self {
        case .red: return NSColor(srgbRed: 1, green: 0x3B / 255, blue: 0x30 / 255, alpha: 1)
        case .yellow: return NSColor(srgbRed: 1, green: 0xCC / 255, blue: 0, alpha: 1)
        case .green: return NSColor(srgbRed: 0x34 / 255, green: 0xC7 / 255, blue: 0x59 / 255, alpha: 1)
        case .blue: return NSColor(srgbRed: 0x0A / 255, green: 0x84 / 255, blue: 1, alpha: 1)
        case .white: return NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 1)
        case .black: return NSColor(srgbRed: 0x1D / 255, green: 0x1D / 255, blue: 0x1F / 255, alpha: 1)
        }
    }
}

/// Three sizes: a line's thickness and a text's size, in points of the
/// screen the capture came from.
enum MarkupWeight: String, CaseIterable, Identifiable {
    case thin, medium, thick

    var id: String { rawValue }
    var title: String { rawValue.capitalized }

    var line: CGFloat {
        switch self {
        case .thin: return 2
        case .medium: return 4
        case .thick: return 7
        }
    }

    var text: CGFloat {
        switch self {
        case .thin: return 15
        case .medium: return 21
        case .thick: return 30
        }
    }
}

/// One thing drawn on the picture. Points are in the picture's pixels,
/// from its top-left corner, y down.
struct MarkupShape: Identifiable, Equatable {
    enum Kind: String {
        case arrow, box, circle, pen, text, highlight, blur
    }

    var id = UUID()
    var kind: Kind
    /// An arrow runs from `start` to `end` (its head). A box, a highlight
    /// and a blur fill the rectangle between them, and a circle is the
    /// ellipse that fits it. A text begins at `start`, its top-left
    /// corner. A pen's line runs through `points`, from `start` to `end`.
    var start: CGPoint
    var end: CGPoint
    var ink: MarkupInk
    var weight: MarkupWeight
    var text = ""
    /// Where the pen went, in order. Empty for every other kind.
    var points: [CGPoint] = []

    /// How far the pen travelled.
    var travel: CGFloat {
        var sum: CGFloat = 0
        for index in points.indices.dropFirst() {
            let here = points[index], before = points[index - 1]
            sum += hypot(here.x - before.x, here.y - before.y)
        }
        return sum
    }

    var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y),
               width: abs(end.x - start.x), height: abs(end.y - start.y))
    }
}

/// One capture being marked up: the picture, what is drawn on it, the
/// crop, and what the next drag draws. The canvas and the bar both show it.
/// A live session (LiveDraw) has no picture: what is drawn lies over the
/// screen itself, in the screen's points.
@MainActor
final class MarkupSession: ObservableObject {
    let image: CGImage
    /// The picture's size in its pixels; a live session's, the screen's in
    /// points.
    let size: CGSize
    /// The picture's pixels per point: 2 for a capture of a Retina screen.
    let unit: CGFloat
    let kind: CaptureKind
    /// The capture's file, when the picture came from one.
    let sourceURL: URL?
    /// Drawing on the live screen: no picture, no blur, no crop.
    let isLive: Bool
    /// Where the tool in use is kept: the editor's and the live screen's
    /// are apart, so a blur picked in one doesn't come up in the other.
    private let toolKey: String

    @Published var tool: MarkupTool {
        didSet {
            UserDefaults.standard.set(tool.rawValue, forKey: toolKey)
            onChange()
        }
    }
    @Published var ink: MarkupInk {
        didSet { UserDefaults.standard.set(ink.rawValue, forKey: "MarkupInk") }
    }
    @Published var weight: MarkupWeight {
        didSet { UserDefaults.standard.set(weight.rawValue, forKey: "MarkupWeight") }
    }

    /// On the live screen: seconds a mark stays before it fades away by
    /// itself (`LiveDraw.fadeChoices`); 0 keeps marks until cleared.
    @Published var fadeAfter: Int {
        didSet {
            UserDefaults.standard.set(fadeAfter, forKey: "LiveDrawFade")
            onChange()
        }
    }

    /// The background the picture stands on (MarkupBackdrop), nil for
    /// none. Every editor opens without one. Not part of undo: None takes
    /// it away.
    @Published var backdrop: MarkupBackdrop? = nil {
        didSet {
            guard backdrop != oldValue else { return }
            backdrop?.save()
            onLayout()
            onChange()
        }
    }
    /// The editor lays its window out again on this (a background changes
    /// the picture's size).
    var onLayout: () -> Void = {}

    @Published private(set) var shapes: [MarkupShape] = []
    /// What is kept of the picture, in its pixels; nil keeps all of it.
    @Published private(set) var crop: CGRect?
    @Published private(set) var canUndo = false
    @Published private(set) var canRedo = false

    /// The shape under the pointer's drag, not yet part of `shapes`.
    var draft: MarkupShape?
    var draftCrop: CGRect?
    /// A text that is being typed again is not drawn meanwhile.
    var hiddenID: UUID?
    /// The canvas redraws on this.
    var onChange: () -> Void = {}

    private struct Snapshot {
        let shapes: [MarkupShape]
        let crop: CGRect?
    }
    private var past: [Snapshot] = []
    private var undone: [Snapshot] = []

    init(image: CGImage, unit: CGFloat, kind: CaptureKind, sourceURL: URL?) {
        self.image = image
        size = CGSize(width: image.width, height: image.height)
        self.unit = max(1, unit)
        self.kind = kind
        self.sourceURL = sourceURL
        isLive = false
        let key = "MarkupTool"
        toolKey = key
        let defaults = UserDefaults.standard
        // Crop is never the tool an editor opens with: the first drag
        // would cut the picture.
        let saved = MarkupTool(rawValue: defaults.string(forKey: key) ?? "") ?? .arrow
        tool = saved == .crop ? .arrow : saved
        ink = MarkupInk(rawValue: defaults.string(forKey: "MarkupInk") ?? "") ?? .red
        weight = MarkupWeight(rawValue: defaults.string(forKey: "MarkupWeight") ?? "") ?? .medium
        fadeAfter = 0
    }

    /// Drawing on the live screen: a screen's size in points, one unit a
    /// point. The pen first, as a presenter reaches for it.
    init(liveSize: CGSize) {
        image = Self.nothing
        size = liveSize
        unit = 1
        kind = .screen
        sourceURL = nil
        isLive = true
        let key = "LiveDrawTool"
        toolKey = key
        let defaults = UserDefaults.standard
        let saved = MarkupTool(rawValue: defaults.string(forKey: key) ?? "") ?? .pen
        tool = MarkupTool.live.contains(saved) ? saved : .pen
        ink = MarkupInk(rawValue: defaults.string(forKey: "MarkupInk") ?? "") ?? .red
        weight = MarkupWeight(rawValue: defaults.string(forKey: "MarkupWeight") ?? "") ?? .medium
        let fade = defaults.integer(forKey: "LiveDrawFade")
        fadeAfter = LiveDraw.fadeChoices.contains(fade) ? fade : 0
    }

    /// One clear pixel: a live session's picture, never drawn.
    private static let nothing: CGImage = {
        let ctx = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpaceCreateDeviceRGB(),
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        return ctx.makeImage()!
    }()

    /// The tools the bar offers.
    var tools: [MarkupTool] { isLive ? MarkupTool.live : MarkupTool.allCases }

    /// Opens a capture's file. `unit` comes from the file's resolution
    /// (screencapture writes 144 for a Retina screen); a web page is
    /// always taken at 2x; else the main screen's scale.
    convenience init?(url: URL, kind: CaptureKind) {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        var unit = NSScreen.main?.backingScaleFactor ?? 2
        if kind == .web {
            unit = 2
        } else if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let dpi = (props[kCGImagePropertyDPIWidth] as? NSNumber)?.doubleValue, dpi >= 72 {
            unit = CGFloat((dpi / 72).rounded())
        }
        self.init(image: image, unit: unit, kind: kind, sourceURL: url)
    }

    var bounds: CGRect { CGRect(origin: .zero, size: size) }
    /// Something was drawn, cut or put on a background: the result is no
    /// longer the capture.
    var isChanged: Bool { !shapes.isEmpty || crop != nil || backdrop != nil }

    /// The picture with its detail taken out, for the blur: made once,
    /// when a blur is first drawn.
    private(set) lazy var soft: CGImage? = MarkupRenderer.soften(image, unit: unit)

    // MARK: Changes (each one can be undone)

    func add(_ shape: MarkupShape) {
        remember()
        shapes.append(shape)
        changed()
    }

    /// A text typed again.
    func replace(_ shape: MarkupShape) {
        guard let index = shapes.firstIndex(where: { $0.id == shape.id }), shapes[index] != shape else { return }
        remember()
        shapes[index] = shape
        changed()
    }

    func remove(_ id: UUID) {
        guard shapes.contains(where: { $0.id == id }) else { return }
        remember()
        shapes.removeAll { $0.id == id }
        changed()
    }

    func setCrop(_ rect: CGRect?) {
        var next = rect.map { $0.intersection(bounds).integral }
        // A crop that keeps nothing, or everything, is no crop.
        if let kept = next, kept.isNull || kept.width < 1 || kept.height < 1 || kept == bounds { next = nil }
        guard next != crop else { return }
        remember()
        crop = next
        changed()
    }

    /// Everything drawn goes, at once (the live screen's Clear); it can be
    /// undone.
    func clear() {
        guard !shapes.isEmpty || crop != nil else { return }
        remember()
        shapes = []
        crop = nil
        changed()
    }

    /// Marks that faded away on the live screen: gone for good, from the
    /// undo history too, so ⌘Z never brings a faded mark back.
    func expire(_ ids: Set<UUID>) {
        guard !ids.isEmpty, shapes.contains(where: { ids.contains($0.id) }) else { return }
        // Each step without the faded marks; a step that then equals the
        // one before it changed only faded marks, and goes.
        func without(_ list: [Snapshot]) -> [Snapshot] {
            var kept: [Snapshot] = []
            for step in list {
                let next = Snapshot(shapes: step.shapes.filter { !ids.contains($0.id) }, crop: step.crop)
                if let last = kept.last, last.shapes == next.shapes, last.crop == next.crop { continue }
                kept.append(next)
            }
            return kept
        }
        shapes.removeAll { ids.contains($0.id) }
        past = without(past)
        undone = without(undone)
        while let last = past.last, last.shapes == shapes, last.crop == crop { past.removeLast() }
        changed()
    }

    func undo() {
        guard let last = past.popLast() else { return }
        undone.append(Snapshot(shapes: shapes, crop: crop))
        shapes = last.shapes
        crop = last.crop
        changed()
    }

    func redo() {
        guard let next = undone.popLast() else { return }
        past.append(Snapshot(shapes: shapes, crop: crop))
        shapes = next.shapes
        crop = next.crop
        changed()
    }

    private func remember() {
        past.append(Snapshot(shapes: shapes, crop: crop))
        undone = []
    }

    private func changed() {
        canUndo = !past.isEmpty
        canRedo = !undone.isEmpty
        onChange()
    }

    /// The topmost text under a point of the picture.
    func text(at point: CGPoint) -> MarkupShape? {
        shapes.last { shape in
            guard shape.kind == .text else { return false }
            let size = MarkupRenderer.textSize(shape, unit: unit)
            return CGRect(origin: shape.start, size: size).insetBy(dx: -4 * unit, dy: -4 * unit).contains(point)
        }
    }
}
