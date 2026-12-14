import AppKit
import SwiftUI

/// A confirmation after an action. On the screen with a notch it shows at
/// the notch (NotchController). On a screen without one, a black tab drops
/// from the top center of the screen, with the action's icon and the words,
/// and slides back up. The small dark toast near the bottom of the screen,
/// which every screen without a notch had until 2026-12-12, is kept behind
/// UserDefaults "HUDStyle" = "toast".
@MainActor
final class HUD {
    static let shared = HUD()

    private var panel: NSPanel?
    private var hideTask: Task<Void, Never>?

    static let styleKey = "HUDStyle"
    /// Whether screens without a notch get the tab (the default) or the toast.
    var usesTab: Bool { UserDefaults.standard.string(forKey: Self.styleKey) != "toast" }

    let tab = HUDTabModel()
    private var tabPanel: NSPanel?
    private var tabTask: Task<Void, Never>?
    var tabFrame: NSRect? { tabPanel.flatMap { $0.isVisible ? $0.frame : nil } }

    /// What a click on the showing tab runs, if it can be clicked.
    private var tabAction: (() -> Void)?
    var tabIsClickable: Bool { tabAction != nil && tabPanel?.isVisible == true }

    /// With `onClick`, the confirmation can be clicked while it shows (the
    /// notch, or the tab): "Copied · click to mark up". The toast can't.
    func show(_ message: String, symbol: String = "checkmark", imageURL: URL? = nil, swatch: NSColor? = nil,
              duration: TimeInterval = 1.8, onClick: (() -> Void)? = nil) {
        // On a screen with a notch, the confirmation shows in the notch.
        let mouse = NSEvent.mouseLocation
        let mouseScreen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        if let notch = NotchController.shared, notch.flashes(on: mouseScreen) {
            notch.flash(message, symbol: symbol, imageURL: imageURL, swatch: swatch, duration: duration, onClick: onClick)
            return
        }
        if usesTab, let mouseScreen {
            showTab(NotchFlash(message: message, symbol: symbol, imageURL: imageURL, swatch: swatch),
                    on: mouseScreen, duration: duration, onClick: onClick)
            return
        }
        let hosting = NSHostingView(rootView: HUDView(message: message, symbol: symbol, imageURL: imageURL, swatch: swatch))
        let size = hosting.fittingSize
        let panel = self.panel ?? makePanel()
        self.panel = panel
        panel.contentView = hosting

        let screen = mouseScreen
        let visible = screen?.visibleFrame ?? .zero
        panel.setFrame(
            NSRect(x: visible.midX - size.width / 2, y: visible.minY + 64, width: size.width, height: size.height),
            display: true)
        panel.alphaValue = 1
        panel.orderFrontRegardless()

        hideTask?.cancel()
        hideTask = Task { @MainActor [weak panel] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled, let panel else { return }
            NSAnimationContext.runAnimationGroup({ context in
                context.duration = 0.25
                panel.animator().alphaValue = 0
            }, completionHandler: {
                Task { @MainActor in
                    if panel.alphaValue == 0 { panel.orderOut(nil) }
                }
            })
        }
    }

    /// The tab at the top center of `screen`. A new one while it shows takes
    /// its place without leaving: the icon swaps, the words change.
    func showTab(_ flash: NotchFlash, on screen: NSScreen, duration: TimeInterval, onClick: (() -> Void)? = nil) {
        let size = NSHostingView(rootView: HUDTabBody(flash: flash)).fittingSize
        let panel = tabPanel ?? makeTabPanel()
        tabPanel = panel
        let width = size.width.rounded(.up)
        let target = NSRect(x: (screen.frame.midX - width / 2).rounded(), y: screen.frame.maxY - HUDTabLook.height,
                            width: width, height: HUDTabLook.height)
        // On another screen than the last one, it drops in again.
        if panel.isVisible, abs(panel.frame.midX - target.midX) > 2 || panel.frame.maxY != target.maxY {
            tab.shown = false
        }
        tab.flash = flash
        tabAction = onClick
        // Only a tab with something to click takes the mouse.
        panel.ignoresMouseEvents = onClick == nil
        panel.setFrame(target, display: true)
        panel.orderFrontRegardless()

        tabTask?.cancel()
        tabTask = Task { @MainActor [weak self] in
            guard let self else { return }
            if !self.tab.shown {
                // One frame with the tab above the edge, so it has somewhere to drop from.
                try? await Task.sleep(nanoseconds: 30_000_000)
                guard !Task.isCancelled else { return }
                self.tab.shown = true
            }
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            // A tab that can be clicked stays while the pointer is on it.
            while self.tabAction != nil, self.pointerIsOnTab {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
            }
            self.tabAction = nil
            self.tabPanel?.ignoresMouseEvents = true
            self.tab.shown = false
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self.tabPanel?.orderOut(nil)
        }
    }

    private var pointerIsOnTab: Bool {
        guard let panel = tabPanel, panel.isVisible else { return false }
        return NSMouseInRect(NSEvent.mouseLocation, panel.frame, false)
    }

    /// A click on the tab: it leaves at once and its action runs.
    func tabClicked() {
        guard let action = tabAction else { return }
        tabAction = nil
        tabTask?.cancel()
        tabPanel?.ignoresMouseEvents = true
        tab.shown = false
        tabTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            self?.tabPanel?.orderOut(nil)
        }
        action()
    }

    private func makeTabPanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        // Over the menu bar, like the notch's own window.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        let hosting = NSHostingView(rootView: HUDTab(model: tab))
        hosting.sizingOptions = []
        hosting.autoresizingMask = [.width, .height]
        // The window ignores the mouse unless the tab can be clicked; then
        // the whole tab is the button.
        let clicks = HUDTabClickView(frame: NSRect(x: 0, y: 0, width: 100, height: HUDTabLook.height))
        clicks.onClick = { [weak self] in self?.tabClicked() }
        hosting.frame = clicks.bounds
        clicks.addSubview(hosting)
        panel.contentView = clicks
        return panel
    }

    private func makePanel() -> NSPanel {
        let panel = NSPanel(
            contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .statusBar
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        return panel
    }
}

/// The tab's window content: takes the click on a tab that can be clicked.
private final class HUDTabClickView: NSView {
    var onClick: () -> Void = {}

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseDown(with event: NSEvent) { onClick() }
}

private struct HUDView: View {
    let message: String
    let symbol: String
    let imageURL: URL?
    var swatch: NSColor?

    var body: some View {
        HStack(spacing: 10) {
            if let swatch {
                Circle()
                    .fill(Color(nsColor: swatch))
                    .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
                    .frame(width: 16, height: 16)
            } else if let imageURL {
                Color.clear
                    .frame(width: 52, height: 32)
                    .overlay(ThumbnailView(url: imageURL))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Image(systemName: symbol)
                    .font(.system(size: 14, weight: .semibold))
            }
            Text(message)
                .font(.system(size: 12.5, weight: .medium))
                .fixedSize()
        }
        .foregroundColor(Color(white: 0.96))
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color(white: 0.11).opacity(0.92)))
    }
}

enum HUDTabLook {
    /// Taller than a 24 pt menu bar, so the tab hangs a little below it.
    static let height: CGFloat = 30
    static let radius: CGFloat = 15
    static let circle: CGFloat = 24
}

@MainActor
final class HUDTabModel: ObservableObject {
    @Published var flash: NotchFlash?
    /// Down, in view. Up, it sits just above the screen's top edge.
    @Published var shown = false
}

/// The tab's window content: the tab, sliding in from above the top edge.
private struct HUDTab: View {
    @ObservedObject var model: HUDTabModel

    var body: some View {
        Group {
            if let flash = model.flash { HUDTabBody(flash: flash) }
        }
        .offset(y: model.shown ? 0 : -(HUDTabLook.height + 1))
        .animation(.spring(response: 0.36, dampingFraction: 0.86), value: model.shown)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .clipped()
    }
}

/// Black, flush with the top of the screen, round at the bottom: the
/// action's icon where the notch has its circle, then the words.
struct HUDTabBody: View {
    let flash: NotchFlash

    var body: some View {
        HStack(spacing: 7) {
            ZStack {
                icon
                    .id(flash.iconKey)
                    .transition(.scale(scale: 0.3).combined(with: .opacity))
            }
            .frame(width: HUDTabLook.circle, height: HUDTabLook.circle)
            .animation(.spring(response: 0.34, dampingFraction: 0.66), value: flash.iconKey)
            if flash.swatch == nil, let url = flash.imageURL {
                Color.clear
                    .frame(width: 34, height: 22)
                    .overlay(ThumbnailView(url: url))
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            }
            Text(flash.message)
                .font(.system(size: 12, weight: .medium))
                .fixedSize()
        }
        .foregroundColor(.white)
        .padding(.leading, 5)
        .padding(.trailing, 14)
        .frame(height: HUDTabLook.height)
        .background(NotchShape(radius: HUDTabLook.radius).fill(Color.black))
    }

    @ViewBuilder
    private var icon: some View {
        if let swatch = flash.swatch {
            Circle()
                .fill(Color(nsColor: swatch))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
                .frame(width: 13, height: 13)
        } else {
            Image(systemName: flash.symbol)
                .resizable()
                .scaledToFit()
                .font(.system(size: 13, weight: .bold))
                .frame(width: 14, height: 12.5)
        }
    }
}
