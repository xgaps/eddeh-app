import SwiftUI

/// One module on the popover home: a lighter rounded card (12 pt corners).
/// It stretches to the height of its row, so columns line up.
struct ModuleCard<Content: View>: View {
    var padding: CGFloat = 10
    var alignment: Alignment = .topLeading
    let content: Content

    init(padding: CGFloat = 10, alignment: Alignment = .topLeading, @ViewBuilder content: () -> Content) {
        self.padding = padding
        self.alignment = alignment
        self.content = content()
    }

    var body: some View {
        content
            .padding(padding)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .background(CardBackground())
    }
}

/// A module's fill with Control Center's double edge: a thin dark line
/// outside and a light line just inside it (one pixel each at 2x).
struct CardBackground: View {
    var cornerRadius: CGFloat = 12
    @Environment(\.inNotch) private var inNotch

    var body: some View {
        // On the notch panel's solid gray the same raised card, in the
        // levels sampled from Control Center (Brand.notchPanel).
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(inNotch ? Brand.notchCard : Brand.card)
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .strokeBorder(inNotch ? Brand.notchCardOuterEdge : Brand.cardOuterEdge, lineWidth: 0.5))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius - 0.5, style: .continuous)
                    .strokeBorder(inNotch ? Brand.notchCardInnerEdge : Brand.cardInnerEdge, lineWidth: 0.5)
                    .padding(0.5))
    }
}

private struct InNotchKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// True inside the black panel that opens out of the notch.
    var inNotch: Bool {
        get { self[InNotchKey.self] }
        set { self[InNotchKey.self] = newValue }
    }
}

/// A module's title and the small gray line under it.
struct ModuleTitle: View {
    let title: String
    var detail: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            // Control Center's module titles: 12 pt medium (measured at 2x).
            Text(title)
                .font(.system(size: 12, weight: .medium))
                .lineLimit(1)
            if let detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
        }
    }
}

/// A round button's circle with a monochrome symbol: gray when off, the
/// system accent when on. 26 pt as in Control Center's Wi-Fi module.
struct RoundIcon: View {
    let symbol: String
    var isOn = false
    var hovering = false
    var size: CGFloat = 26
    @Environment(\.inNotch) private var inNotch

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.47, weight: .semibold))
            .foregroundColor(isOn ? .white : .primary)
            .frame(width: size, height: size)
            .background(Circle().fill(isOn ? Color.accentColor : off))
    }

    private var off: Color {
        if inNotch { return hovering ? Brand.notchRoundHover : Brand.notchRound }
        return hovering ? Brand.roundHover : Brand.round
    }
}

/// Dims a button's label while it's pressed.
struct PressDimStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// A round button with its short name under it, as in the Capture card.
struct RoundToolButton: View {
    let tool: ToolDescriptor
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            VStack(spacing: 5) {
                RoundIcon(symbol: tool.symbol, hovering: hovering, size: 30)
                Text(tool.short)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundColor(.primary.opacity(0.85))
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(tool.helpText)
        .accessibilityLabel(tool.name)
    }
}

/// A switch module for the right column: round button, title, state.
struct SwitchCard: View {
    let tool: ToolDescriptor
    let isOn: Bool
    let detail: String
    /// Opens the tool's panel from the title, as in Control Center's Focus.
    var open: (() -> Void)? = nil
    let toggle: () -> Void
    @State private var hovering = false
    @State private var hoveringTitle = false

    var body: some View {
        ModuleCard(padding: 10, alignment: .leading) {
            HStack(spacing: 9) {
                Button(action: toggle) {
                    RoundIcon(symbol: tool.symbol, isOn: isOn, hovering: hovering)
                        .contentShape(Circle())
                }
                .buttonStyle(PressDimStyle())
                .onHover { hovering = $0 }
                .tip(tool.helpText)
                .accessibilityLabel(tool.short)
                .accessibilityValue(isOn ? "On" : "Off")
                if let open {
                    Button(action: open) {
                        ModuleTitle(title: tool.short, detail: detail)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(PressDimStyle())
                    .onHover { hoveringTitle = $0 }
                    .accessibilityLabel("\(tool.short) options")
                } else {
                    ModuleTitle(title: tool.short, detail: detail)
                        .accessibilityHidden(true)
                }
            }
        }
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color.primary.opacity(hoveringTitle ? 0.03 : 0)).allowsHitTesting(false))
    }
}

/// A small round icon button, for the footer and panel headers.
struct IconButton: View {
    let symbol: String
    let label: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11.5, weight: .medium))
                .foregroundColor(hovering ? .primary : .secondary)
                .frame(width: 24, height: 24)
                .background(Circle().fill(hovering ? Brand.round : Color.clear))
                .contentShape(Circle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(label)
        .accessibilityLabel(label)
    }
}

/// The title row of a detail panel, like Control Center's: a bold title
/// with a small chevron before it (the title is the way back; Esc too),
/// and an optional control on the right such as a switch.
struct PanelHeader<Trailing: View>: View {
    @EnvironmentObject private var model: AppModel
    let title: String
    let trailing: Trailing
    @State private var hovering = false

    init(_ title: String, @ViewBuilder trailing: () -> Trailing) {
        self.title = title
        self.trailing = trailing()
    }

    var body: some View {
        HStack(spacing: 6) {
            Button { model.goBack() } label: {
                HStack(spacing: 5) {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(hovering ? .primary : .secondary)
                    Text(title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(.primary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(PressDimStyle())
            .onHover { hovering = $0 }
            .keyboardShortcut("[", modifiers: .command)
            .tip("Back · Esc")
            .accessibilityLabel("Back from \(title)")
            Spacer(minLength: 4)
            trailing
        }
        .padding(.horizontal, 4)
        .frame(minHeight: 26)
    }
}

extension PanelHeader where Trailing == EmptyView {
    init(_ title: String) {
        self.init(title) { EmptyView() }
    }
}

/// A gray section title in a detail panel ("Known Networks" style).
struct SectionLabel: View {
    let title: String
    init(_ title: String) { self.title = title }

    var body: some View {
        Text(title)
            .font(.system(size: 12, weight: .semibold))
            .foregroundColor(.secondary)
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A full-width thin line between sections of a detail panel.
struct PanelSeparator: View {
    var body: some View {
        Rectangle()
            .fill(Color.primary.opacity(0.12))
            .frame(height: 0.5)
            .padding(.horizontal, 4)
    }
}

/// The last row of a detail panel, like "Wi-Fi Settings…": plain text that
/// highlights on hover.
struct PanelActionRow: View {
    let title: String
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, action: @escaping () -> Void) {
        self.title = title
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13))
                .foregroundColor(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 6)
                .frame(height: 26)
                .background(RoundedRectangle(cornerRadius: 6, style: .continuous).fill(hovering ? Brand.round : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
    }
}

struct Chip: View {
    let title: String
    let symbol: String
    var role: ButtonRole?
    let action: () -> Void
    @State private var hovering = false

    init(_ title: String, symbol: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.title = title
        self.symbol = symbol
        self.role = role
        self.action = action
    }

    var body: some View {
        Button(role: role, action: action) {
            HStack(spacing: 4) {
                Image(systemName: symbol).font(.system(size: 10.5, weight: .medium))
                Text(title)
            }
            .font(.system(size: 11.5, weight: .medium))
            .foregroundColor(role == .destructive && hovering ? .red : .primary)
            .padding(.horizontal, 8)
            .frame(height: 24)
            .background(RoundedRectangle(cornerRadius: 6).fill(hovering ? Brand.fillHover : Brand.fill))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
    }
}

struct ThumbnailView: View {
    let url: URL
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Brand.fill
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
                    .scaledToFill()
            }
        }
        .task(id: url) {
            image = Thumbnails.shared.cached(url)
            if image == nil { image = await Thumbnails.shared.load(url) }
        }
    }
}

struct AgoBadge: View {
    let date: Date

    var body: some View {
        TimelineView(.periodic(from: Date(), by: 30)) { context in
            Text(Ago.short(date, now: context.date))
                .font(.system(size: 9.5, weight: .medium))
                .foregroundColor(.white)
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.black.opacity(0.55)))
        }
    }
}
