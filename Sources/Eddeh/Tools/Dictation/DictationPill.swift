import AppKit
import SwiftUI

/// The small dark strip near the bottom of the screen while you dictate,
/// where the HUD appears: moving bars for your voice and the words so far.
/// It ignores the mouse and never takes focus from the app you're in.
@MainActor
final class DictationPill {
    nonisolated static let barCount = 14
    private static let size = NSSize(width: 460, height: 56)

    private var panel: NSPanel?

    func show(_ dictation: Dictation) {
        let panel = self.panel ?? makePanel(dictation)
        self.panel = panel
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        // The pill's middle sits where the HUD's does.
        panel.setFrame(NSRect(x: visible.midX - Self.size.width / 2, y: visible.minY + 64 - 10,
                              width: Self.size.width, height: Self.size.height), display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.15
            panel.animator().alphaValue = 0
        }, completionHandler: {
            Task { @MainActor in
                if panel.alphaValue == 0 { panel.orderOut(nil) }
            }
        })
    }

    private func makePanel(_ dictation: Dictation) -> NSPanel {
        let panel = NSPanel(
            contentRect: NSRect(origin: .zero, size: Self.size), styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        // The strip draws its own shadow; the window's would be a box.
        panel.hasShadow = false
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let hosting = NSHostingView(rootView: DictationPillView(dictation: dictation))
        hosting.frame = NSRect(origin: .zero, size: Self.size)
        panel.contentView = hosting
        return panel
    }
}

private struct DictationPillView: View {
    @ObservedObject var dictation: Dictation

    private var caption: String {
        if !dictation.text.isEmpty { return dictation.text }
        return dictation.handsFree ? "Listening · ⌃⌥O to stop" : "Listening…"
    }

    var body: some View {
        HStack(spacing: 10) {
            VoiceBars(levels: dictation.levels, live: dictation.phase == .listening)
            Text(caption)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(Color(white: dictation.text.isEmpty ? 0.62 : 0.96))
                .lineLimit(1)
                .truncationMode(.head)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(
            RoundedRectangle(cornerRadius: 12)
                .fill(Color(white: 0.11).opacity(0.92))
                .shadow(color: .black.opacity(0.25), radius: 6, y: 2))
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Bars for the last loudness samples, newest on the right.
private struct VoiceBars: View {
    let levels: [Float]
    let live: Bool

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(levels.indices, id: \.self) { index in
                Capsule()
                    .fill(Color.white.opacity(live ? 0.92 : 0.4))
                    .frame(width: 2.5, height: 3 + 13 * CGFloat(levels[index]))
            }
        }
        .frame(height: 16)
        .animation(.linear(duration: 0.08), value: levels)
    }
}
