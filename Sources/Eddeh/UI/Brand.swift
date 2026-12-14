import SwiftUI

/// gaps inc colors (IBM Carbon palette), and the popover's neutral fills.
/// In the popover, color marks state only (system accent when on); coral
/// appears on the Eddeh mark and on change alerts.
enum Brand {
    static let coral = Color(red: 1.0, green: 0x83 / 255, blue: 0x89 / 255)
    static let yellow = Color(red: 0xF1 / 255, green: 0xC2 / 255, blue: 0x1B / 255)
    static let green = Color(red: 0x42 / 255, green: 0xBE / 255, blue: 0x65 / 255)
    static let blue = Color(red: 0x78 / 255, green: 0xA9 / 255, blue: 0xFF / 255)

    static let fill = Color.primary.opacity(0.055)
    static let fillHover = Color.primary.opacity(0.095)

    // Layers as in Control Center, sampled at 2x on Ahmed's Mac (dark mode,
    // 0-255 gray, CC → Eddeh): panel 47 at the top to 55 lower → 49-56;
    // module fill panel +2..6 → +6; module outer line 30 → 27; inner line
    // 88 → 88; gray round button 94 → 98; slider track 95. The Mac is in
    // dark mode, so light mode values are matched by eye.

    /// A module card: barely lighter than the panel; its edges make it read
    /// as raised.
    static let card = adaptive(light: NSColor.white.withAlphaComponent(0.42),
                               dark: NSColor.white.withAlphaComponent(0.012))
    /// The thin dark line around a module.
    static let cardOuterEdge = adaptive(light: NSColor.black.withAlphaComponent(0.1),
                                        dark: NSColor.black.withAlphaComponent(0.5))
    /// The light line just inside it, the top-lit highlight.
    static let cardInnerEdge = adaptive(light: NSColor.white.withAlphaComponent(0.75),
                                        dark: NSColor.white.withAlphaComponent(0.13))
    static let cardEdge = cardOuterEdge
    /// A round button when off: a lighter translucent circle on the card.
    static let round = adaptive(light: NSColor.black.withAlphaComponent(0.07),
                                dark: NSColor.white.withAlphaComponent(0.19))
    static let roundHover = adaptive(light: NSColor.black.withAlphaComponent(0.12),
                                     dark: NSColor.white.withAlphaComponent(0.25))
    /// A light dark tint over the whole panel: Control Center's background
    /// is a few levels darker than the plain popover material.
    static let panelTint = adaptive(light: NSColor.black.withAlphaComponent(0.0),
                                    dark: NSColor.black.withAlphaComponent(0.06))
    /// Darker at the top of the panel, as in Control Center.
    static let panelShade = adaptive(light: NSColor.black.withAlphaComponent(0.015),
                                     dark: NSColor.black.withAlphaComponent(0.06))

    /// A slider's track behind the white fill, as in Control Center.
    static let sliderTrack = adaptive(light: NSColor.black.withAlphaComponent(0.09),
                                      dark: NSColor.white.withAlphaComponent(0.15))

    // The panel out of the notch, under its black strip: Control Center's
    // grays as solid colors (Ahmed, 2026-12-12, with a picture of Control
    // Center: "our ui is totaly black, let's use this colors here").
    // Sampled from his picture (dark mode, 0-255 gray): panel 34-36, cards
    // 39-42 with a dark outer line (18) and a light inner line (71), gray
    // round buttons 75, slider track 77. The panel is always dark there.

    /// The panel's body: gray 35.
    static let notchPanel = Color(white: 35.0 / 255)
    /// A card on it: gray 40.
    static let notchCard = Color.white.opacity(0.023)
    /// The dark line around a card, drawn over its fill: gray 18.
    static let notchCardOuterEdge = Color.black.opacity(0.55)
    /// The light line just inside it: gray 71.
    static let notchCardInnerEdge = Color.white.opacity(0.145)
    /// A round button when off, on a card: gray 75.
    static let notchRound = Color.white.opacity(0.165)
    static let notchRoundHover = Color.white.opacity(0.225)
    /// A slider's track on a card: gray 77.
    static let notchSliderTrack = Color.white.opacity(0.172)

    private static func adaptive(light: NSColor, dark: NSColor) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
        })
    }
}

/// Short relative times for thumbnails: "now", "4m", "2h", "Yesterday", "28 Nov".
enum Ago {
    static func short(_ date: Date, now: Date = Date()) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(Int(seconds / 60))m" }
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return "\(Int(seconds / 3600))h" }
        if calendar.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(.dateTime.day().month(.abbreviated))
    }
}
