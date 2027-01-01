import SwiftUI

/// What the bar's buttons do besides changing the session.
struct MarkupActions {
    var close: () -> Void = {}
    var pin: () -> Void = {}
    var save: () -> Void = {}
    var copy: () -> Void = {}
    /// The live screen's Clear: everything drawn goes.
    var clear: () -> Void = {}
}

enum MarkupBarLook {
    static let height: CGFloat = 46
    static let button: CGFloat = 30
    /// Control Center's raised gray, as the notch panel's cards.
    static let fill = Color(white: 40.0 / 255)
}

/// The one bar of tools under the picture: close, the eight tools, the
/// background (MarkupBackdrop), six colors, three sizes, undo, keep on screen, save, and Copy. Dark
/// whatever the system's mode, like the panel out of the notch. Its empty
/// places move the window. On the live screen (LiveDraw): the six tools
/// that need no picture, colors, sizes, undo, Clear, Fade and Done.
struct MarkupBar: View {
    @ObservedObject var session: MarkupSession
    let actions: MarkupActions

    var body: some View {
        HStack(spacing: 2) {
            if !session.isLive {
                MarkupBarButton(symbol: "xmark", help: "Close without copying · Esc", action: actions.close)
                divider
            }
            ForEach(session.tools) { tool in
                MarkupBarButton(symbol: tool.symbol, help: "\(tool.title) · \(tool.key.uppercased())",
                                isOn: session.tool == tool) {
                    session.tool = tool
                }
            }
            if !session.isLive {
                divider
                MarkupBackdropButton(session: session)
            }
            divider
            HStack(spacing: 0) {
                ForEach(MarkupInk.allCases) { ink in
                    MarkupInkDot(ink: ink, isOn: session.ink == ink) { session.ink = ink }
                }
            }
            .opacity(session.tool.usesInk ? 1 : 0.35)
            divider
            HStack(spacing: 0) {
                ForEach(MarkupWeight.allCases) { weight in
                    MarkupWeightDot(weight: weight, isOn: session.weight == weight) { session.weight = weight }
                }
            }
            .opacity(session.tool.usesWeight ? 1 : 0.35)
            divider
            MarkupBarButton(symbol: "arrow.uturn.backward", help: "Undo · ⌘Z") { session.undo() }
                .opacity(session.canUndo ? 1 : 0.35)
                .disabled(!session.canUndo)
            if session.isLive {
                MarkupBarButton(symbol: "trash", help: "Clear · E", action: actions.clear)
                    .opacity(session.shapes.isEmpty ? 0.35 : 1)
                    .disabled(session.shapes.isEmpty)
                MarkupFadeButton(seconds: session.fadeAfter) { session.fadeAfter = LiveDraw.nextFade(after: session.fadeAfter) }
            } else {
                MarkupBarButton(symbol: "pin", help: "Keep on screen", action: actions.pin)
                MarkupBarButton(symbol: "square.and.arrow.down", help: "Save… · ⌘S", action: actions.save)
            }
            Button(action: session.isLive ? actions.close : actions.copy) {
                Text(session.isLive ? "Done" : "Copy")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white)
                    .padding(.horizontal, 16)
                    .frame(height: MarkupBarLook.button)
                    .background(Capsule().fill(Color.accentColor))
                    .contentShape(Capsule())
            }
            .buttonStyle(PressDimStyle())
            .tip(session.isLive ? "Stop drawing · Esc" : "Copy and close · Return")
            .padding(.leading, 6)
        }
        .padding(.horizontal, 8)
        .frame(height: MarkupBarLook.height)
        .background(
            ZStack {
                Capsule().fill(MarkupBarLook.fill)
                Capsule().strokeBorder(Color.white.opacity(0.145), lineWidth: 0.5)
                // Over the fill and under the buttons: it takes the
                // presses the buttons don't.
                MarkupDragArea()
            }
        )
        .clipShape(Capsule())
        .fixedSize()
        .environment(\.colorScheme, .dark)
    }

    private var divider: some View {
        Rectangle()
            .fill(Color.white.opacity(0.14))
            .frame(width: 1, height: 20)
            .padding(.horizontal, 5)
    }
}

/// A square button of the bar: a glyph, lighter under the pointer, the
/// accent color when it is the tool in use.
private struct MarkupBarButton: View {
    let symbol: String
    let help: String
    var isOn = false
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14, weight: .medium))
                .foregroundColor(.white.opacity(isOn ? 1 : 0.86))
                .frame(width: MarkupBarLook.button, height: MarkupBarLook.button)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(isOn ? Color.accentColor : Color.white.opacity(hovering ? 0.1 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(help)
        .accessibilityLabel(help)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// The live screen's Fade: a timer and how long a mark stays ("Off",
/// "5s"); a click goes to the next choice. Lit gray while marks fade, as
/// a size in use (the accent color is for the tool in use).
private struct MarkupFadeButton: View {
    let seconds: Int
    let action: () -> Void
    @State private var hovering = false

    private var help: String {
        seconds > 0 ? "Marks fade after \(seconds) seconds · F" : "Marks stay until cleared · F"
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: "timer")
                    .font(.system(size: 13, weight: .medium))
                Text(seconds > 0 ? "\(seconds)s" : "Off")
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .frame(width: 22, alignment: .leading)
            }
            .foregroundColor(.white.opacity(seconds > 0 ? 1 : 0.86))
            .padding(.horizontal, 7)
            .frame(height: MarkupBarLook.button)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.white.opacity(seconds > 0 ? 0.18 : (hovering ? 0.1 : 0))))
            .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(help)
        .accessibilityLabel(help)
    }
}

/// One color: a dot, with a white ring around the one in use.
private struct MarkupInkDot: View {
    let ink: MarkupInk
    let isOn: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Color(nsColor: ink.color))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.28), lineWidth: 0.5))
                .frame(width: 14, height: 14)
                .padding(3)
                .overlay(Circle().strokeBorder(Color.white, lineWidth: 1.5).opacity(isOn ? 1 : 0))
                .frame(width: 24, height: MarkupBarLook.button)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .tip(ink.title)
        .accessibilityLabel(ink.title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// One size: a white dot as big as the line it stands for.
private struct MarkupWeightDot: View {
    let weight: MarkupWeight
    let isOn: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Circle()
                .fill(Color.white.opacity(isOn ? 1 : 0.6))
                .frame(width: weight.line + 3, height: weight.line + 3)
                .frame(width: 24, height: 24)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.white.opacity(isOn ? 0.18 : (hovering ? 0.1 : 0))))
                .frame(width: 26, height: MarkupBarLook.button)
                .contentShape(Rectangle())
        }
        .buttonStyle(PressDimStyle())
        .onHover { hovering = $0 }
        .tip(weight.title)
        .accessibilityLabel(weight.title)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }
}

/// Behind the bar's buttons: a press on the bar itself moves the window.
private struct MarkupDragArea: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView { DragView() }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class DragView: NSView {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseDown(with event: NSEvent) {
            window?.performDrag(with: event)
        }
    }
}
