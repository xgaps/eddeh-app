import SwiftUI

/// The Display card: one brightness row per screen, external ones first.
/// To show only the screen under the pointer, filter `brightness.screens`
/// here; the row doesn't change.
struct DisplayModule: View {
    @EnvironmentObject private var brightness: DisplayBrightness

    var body: some View {
        ModuleCard {
            VStack(alignment: .leading, spacing: 10) {
                if brightness.screens.isEmpty {
                    ModuleTitle(title: "Display", detail: "Reading brightness…")
                }
                ForEach(brightness.screens) { BrightnessRow(screen: $0) }
            }
        }
        .contextMenu {
            Toggle("Brightness keys control the screen under the pointer", isOn: Binding(
                get: { brightness.keysOn }, set: { brightness.setKeysOn($0) }))
        }
        .tip(ToolCatalog.brightness.helpText)
        .task { await brightness.refresh() }
    }
}

/// The home's Brightness row: one slider per screen side by side, the
/// screen's name small above it (Ahmed, 2026-12-12: "brigtness get it's
/// row"). External screens first, as in the Display card; a right-click
/// has the brightness keys setting.
struct BrightnessHomeRow: View {
    @EnvironmentObject private var brightness: DisplayBrightness

    var body: some View {
        HomeRow("Brightness") {
            if brightness.screens.isEmpty {
                Text("Reading brightness…")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            } else {
                LazyVGrid(columns: brightness.screens.count == 1 ? [GridItem(.flexible())] : HomeRowLook.halves,
                          spacing: 8) {
                    ForEach(brightness.screens) { screen in
                        LabeledSlider(name: screen.name,
                                      hint: screen.canControl ? nil
                                          : (screen.isBuiltIn ? "Not available" : "Turn on DDC/CI on the display"),
                                      value: screen.value ?? 0, enabled: screen.canControl && screen.value != nil,
                                      symbol: "sun.max.fill", label: "\(screen.name) brightness") {
                            brightness.set($0, for: screen.id)
                        }
                    }
                }
            }
        }
        .contextMenu {
            Toggle("Brightness keys control the screen under the pointer", isOn: Binding(
                get: { brightness.keysOn }, set: { brightness.setKeysOn($0) }))
        }
        .tip(ToolCatalog.brightness.helpText)
        .task { await brightness.refresh() }
    }
}

/// A screen's name and its slider, like Control Center's Display module.
struct BrightnessRow: View {
    @EnvironmentObject private var brightness: DisplayBrightness
    let screen: ScreenBrightness

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            VStack(alignment: .leading, spacing: 1) {
                Text(screen.name)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                if !screen.canControl {
                    Text(screen.isBuiltIn ? "Not available" : "Turn on DDC/CI on the display")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
            }
            CapsuleSlider(value: screen.value ?? 0, enabled: screen.canControl && screen.value != nil) {
                brightness.set($0, for: screen.id)
            }
            .accessibilityLabel("\(screen.name) brightness")
        }
    }
}

/// Control Center's slider: a translucent track, a white fill from the left
/// ending in a round white knob as tall as the track, and a sun inside.
struct CapsuleSlider: View {
    let value: Double
    let enabled: Bool
    /// The glyph inside the track, on the left. nil for none (the Sound
    /// row's sliders have a mute button before them instead).
    var symbol: String? = "sun.max.fill"
    /// Still usable, drawn at half strength: the volume while muted.
    var dimmed = false
    let onChange: (Double) -> Void
    static let height: CGFloat = 22
    @Environment(\.inNotch) private var inNotch

    var body: some View {
        GeometryReader { proxy in
            let width = proxy.size.width
            let height = proxy.size.height
            // The knob's center travels from half a knob in to half a knob
            // from the end, so the fill always shows the whole knob.
            let fill = height + (width - height) * value
            ZStack(alignment: .leading) {
                Capsule().fill(inNotch ? Brand.notchSliderTrack : Brand.sliderTrack)
                if enabled {
                    Capsule()
                        .fill(Color.white)
                        .frame(width: fill)
                    Circle()
                        .fill(Color.white)
                        .frame(width: height, height: height)
                        .shadow(color: .black.opacity(0.28), radius: 2, x: 0, y: 0.5)
                        .offset(x: fill - height)
                }
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(enabled ? Color.black.opacity(0.5) : .secondary)
                        .frame(width: height + 4)
                }
            }
            .contentShape(Capsule())
            .gesture(DragGesture(minimumDistance: 0).onChanged { drag in
                guard enabled, width > height else { return }
                onChange(min(max((drag.location.x - height / 2) / (width - height), 0), 1))
            })
        }
        .frame(height: Self.height)
        .opacity(enabled && !dimmed ? 1 : 0.5)
        .accessibilityElement()
        .accessibilityValue("\(Int((value * 100).rounded())) percent")
        .accessibilityAdjustableAction { direction in
            guard enabled else { return }
            switch direction {
            case .increment: onChange(min(value + 0.0625, 1))
            case .decrement: onChange(max(value - 0.0625, 0))
            @unknown default: break
            }
        }
    }
}
