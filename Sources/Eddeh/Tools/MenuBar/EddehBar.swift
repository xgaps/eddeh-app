import AppKit
import SwiftUI

/// The Eddeh bar: a small strip under the menu bar with copies of the hidden
/// icons. It uses the popover's panel, so it never takes focus from the app
/// in front.
@MainActor
final class EddehBarController {
    private let model: AppModel
    private let panel: PopoverPanel
    private let hosting: NSHostingView<AnyView>
    private var clickMonitor: Any?
    private var lastClosed = Date.distantPast
    /// Where to hang the bar: the Eddeh icon's frame on screen.
    var anchor: () -> NSRect? = { nil }
    /// Opens the popover (the gear).
    var openSettings: () -> Void = {}

    var isVisible: Bool { panel.isVisible }

    init(model: AppModel) {
        self.model = model
        hosting = NSHostingView(rootView: AnyView(EmptyView()))
        // Keep the default sizing options: with none, fittingSize is zero and
        // the bar opened at 0 × 0, invisible but holding keyboard focus.
        panel = PopoverPanel(content: hosting, cornerRadius: 10)
        panel.onEscape = { [weak self] in self?.close() }
        hosting.rootView = AnyView(
            EddehBarView(
                open: { [weak self] item in self?.close(); model.openMenuBarApp(item) },
                showAll: { model.showHiddenIcons() },
                edit: { [weak self] in self?.close(); self?.openSettings() }
            )
            .environmentObject(model.menuApps)
            .environmentObject(model.tidy))
        NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: panel, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
    }

    func toggle() {
        if panel.isVisible {
            close()
        } else if Date().timeIntervalSince(lastClosed) > 0.25 {
            open()
        }
    }

    func open() {
        model.menuApps.setVisible(true)
        position()
        panel.makeKeyAndOrderFront(nil)
        // The content can change width as pictures arrive.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.position() }
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
    }

    func close() {
        guard panel.isVisible else { return }
        lastClosed = Date()
        panel.orderOut(nil)
        model.menuApps.setVisible(false)
        // Rings were on show while the bar was open, so they've been seen.
        model.menuApps.markAllSeen()
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
    }

    /// Right-aligned under the Eddeh icon, kept on screen.
    private func position() {
        guard let icon = anchor() else { return }
        let size = hosting.fittingSize
        let screen = NSScreen.screens.first { $0.frame.contains(NSPoint(x: icon.midX, y: icon.midY)) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? .zero
        var x = icon.maxX - size.width
        x = max(visible.minX + 8, min(x, visible.maxX - size.width - 8))
        let top = icon.minY - 5
        panel.setFrame(NSRect(x: x, y: top - size.height, width: size.width, height: size.height), display: true)
        panel.invalidateShadow()
    }
}
