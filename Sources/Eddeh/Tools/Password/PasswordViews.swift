import SwiftUI

/// The Password panel: the password, its strength, a few options and Copy.
/// A new password is made whenever an option changes and each time the
/// panel opens after a copy.
struct PasswordPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var generator = PasswordGenerator.shared

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelHeader("Password") {
                Picker("", selection: $generator.options.mode) {
                    ForEach(PasswordMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }

            PasswordBox(password: generator.password, mode: generator.options.mode) {
                generator.regenerate()
            }

            StrengthLine(bits: generator.bits, strength: generator.strength)

            PanelSeparator()

            Group {
                if generator.options.mode == .characters {
                    CharacterOptions(options: $generator.options)
                } else {
                    WordOptions(options: $generator.options)
                }
            }

            PanelSeparator()

            Button { model.copyPassword() } label: {
                Text("Copy Password")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(.white)
                    .frame(maxWidth: .infinity)
                    .frame(height: 28)
                    .background(Capsule().fill(Color.accentColor))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressDimStyle())
            .keyboardShortcut(.defaultAction)
            .tip("Copy · a new one any time with \(ToolCatalog.password.hotkey?.display ?? "")")

            Text("Clears from the clipboard after a minute\nand is never kept in Clipboard history.")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 4)
        }
        .onAppear { generator.refreshIfUsed() }
    }
}

/// The password in a rounded field, monospaced so look-alikes are easier
/// to tell apart, with a button for a new one.
private struct PasswordBox: View {
    let password: String
    let mode: PasswordMode
    let regenerate: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 4) {
            styled
                .font(.system(size: 14, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(4)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityLabel("Password")
                .accessibilityValue(password)
            IconButton(symbol: "arrow.clockwise", label: "New Password") { regenerate() }
                .keyboardShortcut("r", modifiers: .command)
        }
        .padding(.leading, 12)
        .padding(.trailing, 6)
        .padding(.vertical, 9)
        .frame(minHeight: 44)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Brand.round))
    }

    /// Like Apple's Passwords: digits and symbols in the accent color, so
    /// they stand out from letters. Between words, separators are gray.
    private var styled: Text {
        var text = Text("")
        var run = ""
        var runColor: Color?
        func flush() {
            guard !run.isEmpty else { return }
            text = text + (runColor.map { Text(run).foregroundColor($0) } ?? Text(run))
            run = ""
        }
        for character in password {
            let color: Color? = character.isLetter ? nil
                : (mode == .characters || character.isNumber ? .accentColor : .secondary)
            if color != runColor { flush(); runColor = color }
            run.append(character)
        }
        flush()
        return text
    }
}

/// A short bar in four steps and "Very strong · 125 bits".
private struct StrengthLine: View {
    let bits: Double
    let strength: PasswordStrength

    var body: some View {
        HStack(spacing: 8) {
            HStack(spacing: 3) {
                ForEach(0..<4) { step in
                    Capsule()
                        .fill(step <= strength.rawValue ? color : Brand.sliderTrack)
                        .frame(width: 18, height: 4)
                }
            }
            Text("\(strength.title) · \(Int(bits.rounded(.down))) bits")
                .font(.system(size: 11))
                .foregroundColor(.secondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 4)
        .tip("Bits of entropy: a guesser would need about 2^\(Int(bits.rounded(.down))) tries.")
        .accessibilityElement()
        .accessibilityLabel("Strength: \(strength.title), \(Int(bits.rounded(.down))) bits")
    }

    private var color: Color {
        switch strength {
        case .weak: return .red
        case .fair: return .orange
        case .strong, .veryStrong: return .green
        }
    }
}

/// A label on the left and its control on the right, 26 pt high.
private struct OptionRow<Control: View>: View {
    let title: String
    let control: Control

    init(_ title: String, @ViewBuilder control: () -> Control) {
        self.title = title
        self.control = control()
    }

    var body: some View {
        HStack(spacing: 10) {
            Text(title)
                .font(.system(size: 12.5))
                .lineLimit(1)
            Spacer(minLength: 4)
            control
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 26)
    }
}

/// A number set with a slider, its value shown on the right.
private struct CountSlider: View {
    @Binding var value: Int
    let range: ClosedRange<Int>

    var body: some View {
        HStack(spacing: 8) {
            Slider(value: Binding(get: { Double(value) }, set: { value = Int($0.rounded()) }),
                   // No step: with one, macOS draws a tick per value (57 for Length).
                   in: Double(range.lowerBound)...Double(range.upperBound))
                .controlSize(.small)
                .frame(width: 170)
            Text("\(value)")
                .font(.system(size: 12.5).monospacedDigit())
                .frame(width: 20, alignment: .trailing)
        }
    }
}

private struct SwitchControl: View {
    @Binding var isOn: Bool

    var body: some View {
        Toggle("", isOn: $isOn)
            .toggleStyle(.switch)
            .controlSize(.mini)
            .labelsHidden()
    }
}

private struct CharacterOptions: View {
    @Binding var options: PasswordOptions

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            OptionRow("Length") { CountSlider(value: $options.length, range: PasswordOptions.lengthRange) }
            OptionRow("Characters") {
                HStack(spacing: 4) {
                    SetToggle(title: "ABC", label: "Uppercase letters", isOn: $options.uppercase, options: options)
                    SetToggle(title: "abc", label: "Lowercase letters", isOn: $options.lowercase, options: options)
                    SetToggle(title: "123", label: "Digits", isOn: $options.digits, options: options)
                    SetToggle(title: "#$%", label: "Symbols", isOn: $options.symbols, options: options)
                }
            }
            OptionRow("Avoid look-alikes") { SwitchControl(isOn: $options.avoidLookAlikes) }
                .tip("Leaves out I, l, 1, O, 0 and o")
        }
    }
}

/// A character set on or off. The last one on can't be turned off.
private struct SetToggle: View {
    let title: String
    let label: String
    @Binding var isOn: Bool
    let options: PasswordOptions
    @State private var hovering = false

    var body: some View {
        let locked = isOn && options.enabledSetCount == 1
        Button { if !locked { isOn.toggle() } } label: {
            Text(title)
                .font(.system(size: 11.5, weight: .medium, design: .monospaced))
                .foregroundColor(isOn ? .white : .primary)
                .frame(width: 40, height: 22)
                .background(Capsule().fill(isOn ? Color.accentColor : (hovering ? Brand.roundHover : Brand.round)))
                .contentShape(Capsule())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(label)
        .accessibilityLabel(label)
        .accessibilityValue(isOn ? "On" : "Off")
    }
}

private struct WordOptions: View {
    @Binding var options: PasswordOptions

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            OptionRow("Words") { CountSlider(value: $options.wordCount, range: PasswordOptions.wordRange) }
            OptionRow("Separator") {
                Picker("", selection: $options.separator) {
                    ForEach(PasswordOptions.separators, id: \.self) { separator in
                        Text(separator == " " ? "Space" : separator).tag(separator)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .controlSize(.small)
                .fixedSize()
            }
            OptionRow("Capitalize") { SwitchControl(isOn: $options.capitalize) }
            OptionRow("Add a number") { SwitchControl(isOn: $options.addNumber) }
        }
    }
}
