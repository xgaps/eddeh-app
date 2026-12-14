import AppKit
import SwiftUI

/// A color as extended sRGB components (outside 0...1 for Display P3 colors
/// that sRGB can't show), plus alpha. HEX, RGB and HSL clip to sRGB; P3
/// keeps the full color.
struct ColorValue: Codable, Hashable, Sendable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double = 1

    init(r: Double, g: Double, b: Double, a: Double = 1) {
        self.r = r
        self.g = g
        self.b = b
        self.a = a
    }

    init?(nsColor: NSColor) {
        guard let color = nsColor.usingColorSpace(.extendedSRGB) else { return nil }
        self.init(r: Double(color.redComponent), g: Double(color.greenComponent),
                  b: Double(color.blueComponent), a: Double(color.alphaComponent))
    }

    /// From Display P3 components (0...1).
    init?(p3 r: Double, _ g: Double, _ b: Double, a: Double = 1) {
        let components: [CGFloat] = [r, g, b, a].map { CGFloat(min(max($0, 0), 1)) }
        let color = NSColor(colorSpace: .displayP3, components: components, count: 4)
        self.init(nsColor: color)
    }

    var nsColor: NSColor {
        NSColor(colorSpace: .extendedSRGB, components: [r, g, b, a].map { CGFloat($0) }, count: 4)
    }

    var color: Color { Color(nsColor: nsColor) }

    // MARK: sRGB

    private static func clip(_ value: Double) -> Double { min(max(value, 0), 1) }

    /// 0...255, clipped to sRGB.
    var rgb255: (r: Int, g: Int, b: Int) {
        (Int((Self.clip(r) * 255).rounded()), Int((Self.clip(g) * 255).rounded()), Int((Self.clip(b) * 255).rounded()))
    }

    var isOpaque: Bool { a >= 0.999 }

    /// True when sRGB can't show it (a Display P3 color past sRGB's edge).
    var isOutsideSRGB: Bool {
        [r, g, b].contains { $0 < -0.002 || $0 > 1.002 }
    }

    /// "#3366FF", with two more digits when it isn't opaque.
    var hex: String {
        let c = rgb255
        let base = String(format: "#%02X%02X%02X", c.r, c.g, c.b)
        return isOpaque ? base : base + String(format: "%02X", Int((Self.clip(a) * 255).rounded()))
    }

    /// Hue 0..<360, saturation and lightness 0...1, from the clipped sRGB.
    var hsl: (h: Double, s: Double, l: Double) {
        let red = Self.clip(r), green = Self.clip(g), blue = Self.clip(b)
        let high = max(red, green, blue), low = min(red, green, blue)
        let l = (high + low) / 2
        let d = high - low
        guard d > 0.000_001 else { return (0, 0, l) }
        let s = d / (1 - abs(2 * l - 1))
        var h: Double
        switch high {
        case red: h = 60 * (((green - blue) / d).truncatingRemainder(dividingBy: 6))
        case green: h = 60 * ((blue - red) / d + 2)
        default: h = 60 * ((red - green) / d + 4)
        }
        if h < 0 { h += 360 }
        return (h, min(s, 1), l)
    }

    static func fromHSL(h: Double, s: Double, l: Double, a: Double = 1) -> ColorValue {
        let hue = ((h.truncatingRemainder(dividingBy: 360)) + 360).truncatingRemainder(dividingBy: 360)
        let s = clip(s), l = clip(l)
        let c = (1 - abs(2 * l - 1)) * s
        let x = c * (1 - abs((hue / 60).truncatingRemainder(dividingBy: 2) - 1))
        let m = l - c / 2
        let (r, g, b): (Double, Double, Double)
        switch hue {
        case ..<60: (r, g, b) = (c, x, 0)
        case ..<120: (r, g, b) = (x, c, 0)
        case ..<180: (r, g, b) = (0, c, x)
        case ..<240: (r, g, b) = (0, x, c)
        case ..<300: (r, g, b) = (x, 0, c)
        default: (r, g, b) = (c, 0, x)
        }
        return ColorValue(r: r + m, g: g + m, b: b + m, a: clip(a))
    }

    // MARK: Display P3

    var p3: (r: Double, g: Double, b: Double) {
        guard let color = nsColor.usingColorSpace(.displayP3) else { return (r, g, b) }
        return (Double(color.redComponent), Double(color.greenComponent), Double(color.blueComponent))
    }

    // MARK: Lab, for names

    /// CIE Lab (D65) of the clipped sRGB color.
    var lab: (l: Double, a: Double, b: Double) {
        func linear(_ c: Double) -> Double {
            let c = Self.clip(c)
            return c <= 0.040_45 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        let R = linear(r), G = linear(g), B = linear(b)
        let x = (0.412_456_4 * R + 0.357_576_1 * G + 0.180_437_5 * B) / 0.950_47
        let y = 0.212_672_9 * R + 0.715_152_2 * G + 0.072_175_0 * B
        let z = (0.019_333_9 * R + 0.119_192_0 * G + 0.950_304_1 * B) / 1.088_83
        func f(_ t: Double) -> Double { t > 0.008_856 ? cbrt(t) : 7.787 * t + 16 / 116 }
        let fx = f(x), fy = f(y), fz = f(z)
        return (116 * fy - 16, 500 * (fx - fy), 200 * (fy - fz))
    }

    /// The nearest CSS color name, such as "Royal Blue".
    var name: String { ColorNames.nearest(to: self) }

    /// Identity for lists: the same color picked twice is one entry.
    /// Within sRGB the hex is the identity: a picked #3366FF and a typed
    /// one differ in the third decimal of P3. Wider colors add P3.
    var key: String { isOutsideSRGB ? ColorFormat.p3.string(for: self) + "|" + hex : hex }
}

/// The formats a color copies as.
enum ColorFormat: String, CaseIterable, Identifiable {
    case hex, rgb, hsl, p3

    var id: String { rawValue }

    var label: String {
        switch self {
        case .hex: return "HEX"
        case .rgb: return "RGB"
        case .hsl: return "HSL"
        case .p3: return "P3"
        }
    }

    var menuTitle: String {
        switch self {
        case .hex: return "HEX"
        case .rgb: return "RGB"
        case .hsl: return "HSL"
        case .p3: return "Display P3"
        }
    }

    func string(for color: ColorValue) -> String {
        let alpha = Self.number(color.a, digits: 2)
        switch self {
        case .hex:
            return color.hex
        case .rgb:
            let c = color.rgb255
            return color.isOpaque ? "rgb(\(c.r), \(c.g), \(c.b))" : "rgba(\(c.r), \(c.g), \(c.b), \(alpha))"
        case .hsl:
            let hsl = color.hsl
            let h = Int(hsl.h.rounded()) % 360, s = Int((hsl.s * 100).rounded()), l = Int((hsl.l * 100).rounded())
            return color.isOpaque ? "hsl(\(h), \(s)%, \(l)%)" : "hsla(\(h), \(s)%, \(l)%, \(alpha))"
        case .p3:
            let p = color.p3
            let body = [p.r, p.g, p.b].map { Self.number($0, digits: 3) }.joined(separator: " ")
            return color.isOpaque ? "color(display-p3 \(body))" : "color(display-p3 \(body) / \(alpha))"
        }
    }

    /// 0.25, 1, 0.333: up to `digits` decimals, no trailing zeros.
    static func number(_ value: Double, digits: Int) -> String {
        var text = String(format: "%.\(digits)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        return text == "-0" ? "0" : text
    }
}

// MARK: - Reading CSS colors

extension ColorValue {
    /// Reads what people type or paste: #RGB, #RRGGBB(AA) with or without
    /// #, rgb()/rgba(), hsl()/hsla(), color(display-p3 …) or color(srgb …),
    /// a CSS color name, or three bare numbers ("51, 102, 255").
    init?(css raw: String) {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if text.hasSuffix(";") { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty, text.count < 200 else { return nil }

        if let named = ColorNames.lookup(text) {
            self = named
            return
        }
        if text.hasPrefix("#") {
            guard let value = Self.parseHex(String(text.dropFirst())) else { return nil }
            self = value
            return
        }
        if let open = text.firstIndex(of: "("), text.hasSuffix(")") {
            let function = text[..<open].trimmingCharacters(in: .whitespaces)
            let inside = String(text[text.index(after: open)..<text.index(before: text.endIndex)])
            guard let value = Self.parseFunction(function, Self.tokens(inside)) else { return nil }
            self = value
            return
        }
        if [3, 6, 8].contains(text.count), let value = Self.parseHex(text) {
            self = value
            return
        }
        let bare = Self.tokens(text)
        if bare.count == 3 || bare.count == 4, let value = Self.parseFunction("rgb", bare) {
            self = value
            return
        }
        return nil
    }

    private static func tokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" || $0 == "\t" }).map(String.init)
    }

    private static func parseHex(_ digits: String) -> ColorValue? {
        guard [3, 4, 6, 8].contains(digits.count), digits.allSatisfy(\.isHexDigit) else { return nil }
        let full = digits.count <= 4 ? digits.map { "\($0)\($0)" }.joined() : digits
        guard let value = UInt64(full, radix: 16) else { return nil }
        let hasAlpha = full.count == 8
        let shift: UInt64 = hasAlpha ? 8 : 0
        let r = Double((value >> (16 + shift)) & 0xFF) / 255
        let g = Double((value >> (8 + shift)) & 0xFF) / 255
        let b = Double((value >> shift) & 0xFF) / 255
        let a = hasAlpha ? Double(value & 0xFF) / 255 : 1
        return ColorValue(r: r, g: g, b: b, a: a)
    }

    private static func parseFunction(_ function: String, _ args: [String]) -> ColorValue? {
        switch function {
        case "rgb", "rgba":
            guard args.count == 3 || args.count == 4 else { return nil }
            let channels = args.prefix(3).compactMap(channel)
            guard channels.count == 3 else { return nil }
            let a = args.count == 4 ? (alpha(args[3]) ?? 1) : 1
            return ColorValue(r: channels[0], g: channels[1], b: channels[2], a: a)
        case "hsl", "hsla":
            guard args.count == 3 || args.count == 4, let h = hue(args[0]),
                  let s = percent(args[1]), let l = percent(args[2]) else { return nil }
            let a = args.count == 4 ? (alpha(args[3]) ?? 1) : 1
            return fromHSL(h: h, s: s, l: l, a: a)
        case "color":
            guard args.count == 4 || args.count == 5 else { return nil }
            let values = args[1...3].compactMap(unit)
            guard values.count == 3 else { return nil }
            let a = args.count == 5 ? (alpha(args[4]) ?? 1) : 1
            switch args[0] {
            case "display-p3": return ColorValue(p3: values[0], values[1], values[2], a: a)
            case "srgb": return ColorValue(r: values[0], g: values[1], b: values[2], a: a)
            default: return nil
            }
        default:
            return nil
        }
    }

    /// "51" (of 255) or "20%".
    private static func channel(_ token: String) -> Double? {
        if token.hasSuffix("%") { return Double(token.dropLast()).map { min(max($0 / 100, 0), 1) } }
        return Double(token).map { min(max($0 / 255, 0), 1) }
    }

    /// "0.5" or "50%".
    private static func alpha(_ token: String) -> Double? {
        if token.hasSuffix("%") { return Double(token.dropLast()).map { min(max($0 / 100, 0), 1) } }
        return Double(token).map { min(max($0, 0), 1) }
    }

    /// "0.5" or "50%", for color() components.
    private static func unit(_ token: String) -> Double? {
        if token.hasSuffix("%") { return Double(token.dropLast()).map { $0 / 100 } }
        return Double(token)
    }

    /// "40%" or "40" (CSS wants %, but people leave it out).
    private static func percent(_ token: String) -> Double? {
        let number = token.hasSuffix("%") ? String(token.dropLast()) : token
        return Double(number).map { min(max($0 / 100, 0), 1) }
    }

    /// "225", "225deg", "0.5turn", "1.2rad".
    private static func hue(_ token: String) -> Double? {
        if token.hasSuffix("deg") { return Double(token.dropLast(3)) }
        if token.hasSuffix("turn") { return Double(token.dropLast(4)).map { $0 * 360 } }
        if token.hasSuffix("rad") { return Double(token.dropLast(3)).map { $0 * 180 / .pi } }
        return Double(token)
    }
}
