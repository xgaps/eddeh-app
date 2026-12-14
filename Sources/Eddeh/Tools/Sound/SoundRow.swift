import SwiftUI

/// The home's Sound row: the volume and the microphone level side by
/// side, each with its device's name small above (Ahmed, 2026-12-12:
/// "sound/mic also gets a row") and a mute button before its slider ("add
/// mute before speaker and mic"). A device with no level of its own (a
/// display's speakers) shows its name over a slider that is off.
struct SoundRow: View {
    @ObservedObject private var sound = SoundLevels.shared

    var body: some View {
        let sides = [sound.output, sound.input].filter(\.exists)
        if !sides.isEmpty {
            HomeRow("Sound") {
                LazyVGrid(columns: sides.count == 1 ? [GridItem(.flexible())] : HomeRowLook.halves, spacing: 8) {
                    if sound.output.exists {
                        SoundSide(level: sound.output, fallback: "Speakers", symbol: "speaker.wave.2.fill",
                                  mutedSymbol: "speaker.slash.fill", label: "Volume", mute: "Mute", unmute: "Unmute",
                                  missing: "This device has no volume of its own",
                                  onMute: { sound.toggleMute(input: false) }, onChange: { sound.setVolume($0) })
                    }
                    if sound.input.exists {
                        SoundSide(level: sound.input, fallback: "Microphone", symbol: "mic.fill",
                                  mutedSymbol: "mic.slash.fill", label: "Microphone level",
                                  mute: "Mute the microphone", unmute: "Unmute the microphone",
                                  missing: "This microphone has no level of its own",
                                  onMute: { sound.toggleMute(input: true) }, onChange: { sound.setMicrophone($0) })
                    }
                }
            }
        }
    }
}

/// One side of the Sound row: the device's name in small gray, then a
/// round mute button as tall as the slider's track and the slider. The
/// glyph that was inside the slider is the button's now. Muted, the button
/// is the accent color with a slashed glyph and the slider is drawn at
/// half strength; dragging it up unmutes, as the volume keys do.
private struct SoundSide: View {
    let level: SoundLevel
    let fallback: String
    let symbol: String
    let mutedSymbol: String
    let label: String
    let mute: String
    let unmute: String
    let missing: String
    let onMute: () -> Void
    let onChange: (Double) -> Void
    @State private var hovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(level.name.isEmpty ? fallback : level.name)
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
            HStack(spacing: 6) {
                Button(action: onMute) {
                    RoundIcon(symbol: level.muteOn ? mutedSymbol : symbol, isOn: level.muteOn, hovering: hovering,
                              size: CapsuleSlider.height)
                        .contentShape(Circle())
                }
                .buttonStyle(PressDimStyle())
                .onHover { hovering = $0 }
                .disabled(!level.mutable)
                .opacity(level.mutable ? 1 : 0.5)
                .tip(level.muteOn ? unmute : mute)
                .accessibilityLabel(level.muteOn ? unmute : mute)
                CapsuleSlider(value: level.value ?? 0, enabled: level.value != nil, symbol: nil,
                              dimmed: level.muteOn, onChange: onChange)
                    .accessibilityLabel(label)
                    .tip(level.value == nil ? missing : label)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
