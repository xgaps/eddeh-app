import AppKit
import SwiftUI

/// The Colors panel: the current color in every format (click a row to
/// copy it), a field to convert a typed or pasted color, favorites and
/// the last nine picks. The eyedropper in the header picks from the screen.
struct ColorsPanel: View {
    @EnvironmentObject private var model: AppModel
    @ObservedObject private var colors = ColorLibrary.shared
    @State private var editing = false
    @FocusState private var fieldFocused: Bool
    @State private var keyMonitor: Any?
    @State private var pickHovering = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            PanelHeader("Colors") {
                Button { model.pickColor(reopen: true) } label: {
                    RoundIcon(symbol: "eyedropper", hovering: pickHovering)
                        .contentShape(Circle())
                }
                .buttonStyle(PressDimStyle())
                .onHover { pickHovering = $0 }
                .tip("Pick a color on screen · ⌃⌥C")
                .accessibilityLabel("Pick a color on screen")
            }

            field

            PanelSeparator()

            if let color = colors.current {
                ColorDetail(color: color)
            } else {
                Text(colors.input.isEmpty ? "Pick a color on screen, or type one above." : "That isn't a color Eddeh can read.")
                    .font(.system(size: 11.5))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 60)
            }

            if !colors.favorites.isEmpty {
                PanelSeparator()
                SectionLabel("Favorites")
                SwatchGrid(entries: colors.favorites, isRecent: false)
            }

            if !colors.recent.isEmpty {
                PanelSeparator()
                SectionLabel("Recent")
                SwatchGrid(entries: colors.recent, isRecent: true)
            }

            PanelSeparator()
            HStack {
                Text("Picks Copy As")
                    .font(.system(size: 13))
                Spacer()
                Picker("Picks Copy As", selection: $colors.copyFormat) {
                    ForEach(ColorFormat.allCases) { Text($0.menuTitle).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .fixedSize()
            }
            .padding(.leading, 6)
            .padding(.trailing, 2)
            .frame(height: 26)
        }
        .onAppear {
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                MainActor.assumeIsolated { handle(event) } ? nil : event
            }
        }
        .onDisappear {
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = nil
            editing = false
            colors.input = ""
        }
    }

    /// Typing needs Eddeh active (macOS gives keys only to the active app),
    /// so the field is a button until it's clicked, like Spotlight's.
    @ViewBuilder
    private var field: some View {
        HStack(spacing: 6) {
            Image(systemName: "paintpalette")
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(.secondary)
            if editing || !colors.input.isEmpty {
                TextField("Hex, rgb(), hsl() or a name", text: $colors.input)
                    .textFieldStyle(.plain)
                    .font(.system(size: 12.5))
                    .focused($fieldFocused)
                    .onSubmit(copyTyped)
            } else {
                Text("Hex, rgb(), hsl() or a name")
                    .font(.system(size: 12.5))
                    .foregroundColor(.secondary.opacity(0.8))
                Spacer(minLength: 0)
            }
        }
        .padding(.horizontal, 10)
        .frame(height: 28)
        .background(Capsule().fill(Brand.round))
        .contentShape(Capsule())
        .onTapGesture(perform: startEditing)
        .tip("Type or paste a color to convert it")
    }

    private func startEditing() {
        guard !editing else { return }
        model.activateForTyping()
        editing = true
        // Focus after Eddeh is active, so text input goes to the field.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            fieldFocused = true
            NSTextInputContext.current?.activate()
        }
    }

    /// Return copies the typed color in the picks' format.
    private func copyTyped() {
        guard let color = colors.typed else { return }
        let text = colors.copy(color, as: colors.copyFormat)
        HUD.shared.show("Copied \(text)", swatch: color.nsColor)
    }

    /// Esc clears the field, then leaves it; Esc again goes home.
    private func handle(_ event: NSEvent) -> Bool {
        guard Int(event.keyCode) == 53, editing else { return false }
        if colors.input.isEmpty {
            editing = false
            fieldFocused = false
        } else {
            colors.input = ""
        }
        return true
    }
}

/// The color shown large, its name, a favorite star and one row per format.
private struct ColorDetail: View {
    @ObservedObject private var colors = ColorLibrary.shared
    let color: ColorValue

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 10) {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(color.color)
                    .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.15), lineWidth: 0.5))
                    .frame(width: 40, height: 40)
                VStack(alignment: .leading, spacing: 2) {
                    Text(color.name)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    if color.isOutsideSRGB {
                        Text("Wider than sRGB")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 4)
                let favorite = colors.isFavorite(color)
                IconButton(symbol: favorite ? "star.fill" : "star",
                           label: favorite ? "Remove from Favorites" : "Add to Favorites") {
                    colors.toggleFavorite(color)
                }
            }
            .padding(.horizontal, 4)
            .tip(color.isOutsideSRGB ? "HEX, RGB and HSL show the nearest sRGB color; P3 is exact." : "")

            VStack(spacing: 0) {
                ForEach(ColorFormat.allCases) { format in
                    FormatRow(format: format, color: color)
                }
            }
        }
    }
}

/// "HEX  #3366FF": click to copy; a checkmark shows for a moment.
private struct FormatRow: View {
    @ObservedObject private var colors = ColorLibrary.shared
    let format: ColorFormat
    let color: ColorValue
    @State private var hovering = false
    @State private var copied = false

    var body: some View {
        let text = format.string(for: color)
        Button {
            colors.copy(color, as: format)
            copied = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { copied = false }
        } label: {
            HStack(spacing: 8) {
                Text(format.label)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.secondary)
                    .frame(width: 30, alignment: .leading)
                Text(text)
                    .font(.system(size: 12.5).monospacedDigit())
                    .foregroundColor(.primary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Spacer(minLength: 4)
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: 10.5, weight: .medium))
                    .foregroundColor(.secondary)
                    .opacity(copied || hovering ? 1 : 0)
            }
            .padding(.horizontal, 6)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Brand.round : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip("Copy \(text)")
        .accessibilityLabel("Copy \(format.menuTitle) \(text)")
    }
}

/// Up to nine swatches in a row. Click shows the color; right-click copies
/// it in any format, stars it or removes it.
private struct SwatchGrid: View {
    @ObservedObject private var colors = ColorLibrary.shared
    let entries: [ColorLibrary.Entry]
    let isRecent: Bool

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 2), count: 9), alignment: .leading, spacing: 6) {
            ForEach(entries) { entry in
                Swatch(entry: entry, isRecent: isRecent)
            }
        }
        .padding(.horizontal, 2)
    }
}

private struct Swatch: View {
    @ObservedObject private var colors = ColorLibrary.shared
    let entry: ColorLibrary.Entry
    let isRecent: Bool
    @State private var hovering = false

    var body: some View {
        let color = entry.color
        let selected = colors.input.isEmpty && colors.current?.key == color.key
        Button {
            colors.input = ""
            colors.selection = color
        } label: {
            Circle()
                .fill(color.color)
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.18), lineWidth: 0.5))
                .frame(width: 24, height: 24)
                .padding(3)
                .overlay(Circle().strokeBorder(
                    selected ? Color.accentColor : (hovering ? Color.primary.opacity(0.25) : .clear), lineWidth: 2))
                .contentShape(Circle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip("\(color.name) · \(color.hex)")
        .contextMenu {
            ForEach(ColorFormat.allCases) { format in
                Button("Copy \(format.string(for: color))") { colors.copy(color, as: format) }
            }
            Divider()
            Button(colors.isFavorite(color) ? "Remove from Favorites" : "Add to Favorites") {
                colors.toggleFavorite(color)
            }
            if isRecent {
                Button("Remove from Recent") { colors.removeRecent(entry) }
                Button("Clear Recent Colors") { colors.clearRecent() }
            }
        }
        .accessibilityLabel("\(color.name), \(color.hex)")
    }
}
