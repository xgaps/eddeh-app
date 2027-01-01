import AppKit
import Combine
import SwiftUI

/// Owns the menu bar icon and the popover panel under it.
@MainActor
final class StatusItemController: NSObject {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let model: AppModel
    private let panel: PopoverPanel
    private var contentHeight: CGFloat = 320
    private var lastClosed = Date.distantPast
    private var clickMonitor: Any?
    private let eddehBar: EddehBarController
    private var alertObserver: AnyCancellable?
    /// The notch on a MacBook screen: hover hint, click to open, confirmations.
    private let notch: NotchController
    /// Open, or opening; false as soon as closing starts.
    private var isOpen = false
    /// The panel's views were just made (AppModel.panelLive) and their
    /// height isn't known yet: shows the panel once it is. On the first
    /// open after a launch the window was placed at the old 320 pt guess,
    /// the notch's mask grew to that, and the real height then cut the top
    /// off below a gap (Ahmed's picture, 2026-12-28).
    private var showOnceMeasured: (() -> Void)?

    init(model: AppModel, history: CaptureHistory) {
        self.model = model
        let root = PopoverRootView()
            .environmentObject(model)
            .environmentObject(history)
            .environmentObject(model.tidy)
            .environmentObject(model.menuApps)
            .environmentObject(model.brightness)
            .environmentObject(model.clips)
            .environmentObject(model.textActions)
        let hosting = NSHostingView(rootView: root)
        hosting.sizingOptions = []
        panel = PopoverPanel(content: hosting)
        eddehBar = EddehBarController(model: model)
        notch = NotchController()
        super.init()

        if let button = statusItem.button {
            button.image = MenuBarIcon.arrowImage(hiding: model.tidy.isOn)
            button.target = self
            button.action = #selector(iconClicked)
            // A click hides or shows the other icons; a right-click opens Eddeh.
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.setAccessibilityLabel("Eddeh")
        }

        // Esc in a panel goes back (home, or Activity from Storage and
        // Battery); on the home it closes.
        panel.onEscape = { [weak self] in
            guard let self else { return }
            // Inside a folder in Storage, Esc goes up one folder first.
            if self.model.route == .storage, DiskHealth.shared.goUp() { return }
            if self.model.route != .home { self.model.goBack() } else { self.close() }
        }
        model.openPopover = { [weak self] in self?.open() }
        notch.onClick = { [weak self] in self?.toggleFromNotch() }
        // Files dragged onto the notch: the panel opens on Send, so they
        // can be dropped there (or on the notch itself). With Convert on,
        // it opens on the drop chooser: Send or Convert.
        notch.onFileDrag = { [weak self] in self?.openForDrag() }
        notch.onFileDrop = { [weak self] urls in
            self?.model.send.add(urls)
            self?.openSend()
        }
        model.closePopover = { [weak self] in self?.close() }
        model.onContentHeightChange = { [weak self] height in self?.setContentHeight(height) }
        model.toggleEddehBar = { [weak self] in
            self?.close()
            self?.eddehBar.toggle()
        }
        model.closeEddehBar = { [weak self] in self?.eddehBar.close() }
        eddehBar.anchor = { [weak self] in self?.iconFrame }
        eddehBar.openSettings = { [weak self] in
            model.route = .menuBar
            self?.open()
        }

        // The arrow points left while the other icons are hidden and right
        // while they show. A small dot at its corner: coral when a hidden
        // icon changed, else green while a camera is on, else warm yellow
        // while Keep awake is on.
        let hiding = model.tidy.$isOn
            .combineLatest(model.tidy.$isPeeking, model.tidy.$isArranging)
            .map { on, peeking, arranging in on && !peeking && !arranging }
            .removeDuplicates()
        alertObserver = model.menuApps.$changed
            .map { !$0.isEmpty }
            .removeDuplicates()
            .combineLatest(KeepAwake.shared.$session.map { $0 != nil }.removeDuplicates(),
                           CameraWatch.shared.$since.map { $0 != nil }.removeDuplicates(),
                           hiding)
            .sink { [weak self] alert, awake, camera, hiding in
                self?.iconState = IconState(alert: alert, awake: awake, camera: camera, hiding: hiding)
                self?.drawIcon()
            }

        NotificationCenter.default.addObserver(
            self, selector: #selector(panelResignedKey),
            name: NSWindow.didResignKeyNotification, object: panel)
    }

    private struct IconState {
        var alert = false, awake = false, camera = false, hiding = false
    }
    private var iconState = IconState()

    private func drawIcon() {
        let state = iconState
        let dot: NSColor? = state.alert ? MenuBarIcon.alertDot
            : (state.camera ? MenuBarIcon.cameraLit : (state.awake ? MenuBarIcon.awakeLit : nil))
        statusItem.button?.image = MenuBarIcon.arrowImage(hiding: state.hiding, dot: dot)
        var tip = [state.hiding ? "Show menu bar icons" : "Hide menu bar icons", "Right-click opens Eddeh"]
        if state.camera { tip.append("Camera on") } else if state.awake { tip.append("Keeping your Mac awake") }
        statusItem.button?.toolTip = tip.joined(separator: " · ")
    }

    /// The menu bar arrow. A click hides the other icons or brings them
    /// back; ⌥-click opens the Eddeh bar with copies of the hidden icons; a
    /// right-click (or ⌃-click) opens Eddeh.
    @objc private func iconClicked() {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            togglePopover()
        } else if NSEvent.modifierFlags.contains(.option) {
            model.toggleEddehBar()
        } else {
            if isOpen { close() }
            model.tidy.arrowClicked()
        }
    }

    private func togglePopover() {
        // A click on the icon while open first takes focus from the panel,
        // which closes it; don't reopen on the same click. The action comes
        // when the button is let go, so allow for a slow click.
        if isOpen {
            close()
        } else if Date().timeIntervalSince(lastClosed) > 0.5 {
            open()
        }
    }

    private func openForDrag() {
        guard ToolCatalog.isEnabled(ToolCatalog.convert) else { return openSend() }
        // Already on Send or Convert: that is where the files go.
        if isOpen && (model.route == .send || model.route == .convert) { return }
        if isOpen {
            model.go(.drop)
        } else {
            model.route = .drop
            open(fromNotch: true)
        }
    }

    private func openSend() {
        if isOpen {
            model.go(.send)
        } else {
            model.route = .send
            open(fromNotch: true)
        }
    }

    /// A click on the notch: open the panel out of it, or close it.
    private func toggleFromNotch() {
        if isOpen {
            close()
        } else {
            open(fromNotch: true)
        }
    }

    /// The notch panel opens on the screen with the notch when the menu bar
    /// icon is on that screen (or the notch was clicked); elsewhere, such as
    /// an external display, the popover opens under the icon as before.
    private func opensInNotch(fromNotch: Bool) -> Bool {
        guard let geometry = notch.geometry else { return false }
        if fromNotch { return true }
        if DebugHooks.underIconOnce {
            DebugHooks.underIconOnce = false
            return false
        }
        guard let screen = statusItem.button?.window?.screen ?? NSScreen.main else { return false }
        return screen.displayID == geometry.screenID
    }

    func open(fromNotch: Bool = false) {
        if isOpen {
            panel.makeKey()
            return
        }
        isOpen = true
        eddehBar.close()
        let inNotch = opensInNotch(fromNotch: fromNotch)
        if let geometry = notch.geometry {
            model.notchSize = geometry.rect.size
        }
        model.inNotch = inNotch
        panel.setNotchStyle(inNotch)
        guard model.panelLive else {
            // The views come with SwiftUI's next update, and with them their
            // height (setContentHeight); a wait of a frame or two.
            model.panelLive = true
            showOnceMeasured = { [weak self] in self?.show(inNotch: inNotch) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                guard let self, let show = self.showOnceMeasured else { return }
                self.showOnceMeasured = nil
                DebugHooks.note("panel: no height after 0.25 s, shown at \(Int(self.contentHeight)) pt")
                show()
            }
            return
        }
        show(inNotch: inNotch)
    }

    private func show(inNotch: Bool) {
        guard isOpen else { return }
        // Lay out first: a route chosen while closed (⌃⌥V, a link from the
        // Eddeh bar) only reports its height during layout.
        panel.contentView?.layoutSubtreeIfNeeded()
        position(animated: false)
        panel.alphaValue = 1
        panel.makeKeyAndOrderFront(nil)
        model.popoverIsVisible = true
        // And again once on screen, in case the height arrived meanwhile.
        position(animated: false)
        if inNotch, let geometry = notch.geometry {
            notch.setPanelOpen(true)
            panel.revealFromNotch(geometry.rect)
        } else {
            statusItem.button?.highlight(true)
        }
        model.menuApps.setVisible(true)
        model.panelOpened()
        DebugHooks.note("panel: shown \(Int(panel.frame.width))x\(Int(panel.frame.height)) at "
            + "\(Int(panel.frame.minX)),\(Int(panel.frame.minY)), content \(Int(contentHeight)) pt")
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                // A click on a permission prompt Eddeh asked for, or while
                // Send's file chooser is up.
                guard !Permissions.shared.isAsking, self?.model.holdsPanelOpen != true else { return }
                self?.close()
            }
        }
    }

    func close() {
        guard isOpen else { return }
        isOpen = false
        if showOnceMeasured != nil {
            // Closed before it showed: nothing is on screen yet.
            showOnceMeasured = nil
            model.panelLive = false
            model.route = .home
            return
        }
        TipCenter.shared.hideAll()
        lastClosed = Date()
        model.popoverIsVisible = false
        statusItem.button?.highlight(false)
        model.menuApps.setVisible(false)
        model.panelClosed()
        if let clickMonitor {
            NSEvent.removeMonitor(clickMonitor)
            self.clickMonitor = nil
        }
        if panel.isNotchStyle, let geometry = notch.geometry {
            notch.setPanelOpen(false)
            panel.hideIntoNotch(geometry.rect) { [weak self] in
                guard let self, !self.isOpen else { return }
                self.panel.orderOut(nil)
                self.model.panelLive = false
                // Next open starts on the home view.
                self.model.route = .home
            }
        } else {
            notch.setPanelOpen(false)
            panel.orderOut(nil)
            model.panelLive = false
            // Next open starts on the home view.
            model.route = .home
        }
        model.returnFocus()
    }

    /// The Eddeh icon's frame on screen.
    private var iconFrame: NSRect? {
        guard let button = statusItem.button, let window = button.window else { return nil }
        return window.convertToScreen(button.convert(button.bounds, to: nil))
    }

    @objc private func panelResignedKey() {
        // A permission prompt took focus; the panel stays to show the answer.
        // So it does under Send's file chooser.
        guard !Permissions.shared.isAsking, !model.holdsPanelOpen else { return }
        close()
    }

    private func setContentHeight(_ height: CGFloat) {
        guard height > 0 else { return }
        if let show = showOnceMeasured {
            showOnceMeasured = nil
            contentHeight = height
            // Not inside SwiftUI's update, which reports the height.
            DispatchQueue.main.async { show() }
            return
        }
        guard abs(height - contentHeight) > 0.5 else { return }
        contentHeight = height
        if isOpen { position(animated: true) }
    }

    /// Centers the panel under the icon, keeps it on screen, and keeps its top
    /// edge fixed when the content height changes.
    private func position(animated: Bool = false) {
        let frame: NSRect
        if panel.isNotchStyle, let geometry = notch.geometry {
            // Centered on the notch, flush with the top of the screen.
            let screen = geometry.screenFrame
            let width = PopoverPanel.notchWidth
            let height = min(contentHeight, screen.height - 40)
            var x = (geometry.rect.midX - width / 2).rounded()
            x = max(screen.minX, min(x, screen.maxX - width))
            frame = NSRect(x: x, y: screen.maxY - height, width: width, height: height)
        } else {
            guard let button = statusItem.button, let buttonWindow = button.window else { return }
            let buttonFrame = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
            let screen = buttonWindow.screen ?? NSScreen.main
            let visible = screen?.visibleFrame ?? .zero
            let width = model.popoverWidth
            let height = min(contentHeight, visible.height - 16)
            var x = buttonFrame.midX - width / 2
            x = max(visible.minX + 8, min(x, visible.maxX - width - 8))
            let top = buttonFrame.minY - 5
            frame = NSRect(x: x, y: top - height, width: width, height: height)
        }
        guard animated, abs(panel.frame.height - frame.height) > 1 || abs(panel.frame.width - frame.width) > 1 else {
            panel.setFrame(frame, display: true)
            panel.invalidateShadow()
            return
        }
        // A curve close to AppModel.panelSpring (fast start, soft landing),
        // so the window and the crossfading content move together.
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.34
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            context.allowsImplicitAnimation = true
            panel.animator().setFrame(frame, display: true)
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated { self?.panel.invalidateShadow() }
        }
    }
}

/// The menu bar icon: an arrow that hides the other menu bar icons. It
/// points left while they are hidden and right while they show (Ahmed,
/// 2026-12-11; until then the icon was the app icon's 2 × 2 keys). It is one
/// rounded key of the Eddeh mark, his pick of three (a round button and a
/// double chevron were the others): solid with the chevron cut out while
/// hiding, outlined with a solid chevron while showing.
enum MenuBarIcon {
    /// The app icon's sky blue (#33a6ff), the lit key of the Eddeh mark.
    static let lit = NSColor(srgbRed: 0x33 / 255.0, green: 0xA6 / 255.0, blue: 1.0, alpha: 1)
    /// Keep awake's dot: Carbon yellow (#f1c21b), like a warm lamp.
    static let awakeLit = NSColor(srgbRed: 0xF1 / 255.0, green: 0xC2 / 255.0, blue: 0x1B / 255.0, alpha: 1)
    /// While a camera is on: the green of the camera light (#30d158).
    static let cameraLit = NSColor(srgbRed: 0x30 / 255.0, green: 0xD1 / 255.0, blue: 0x58 / 255.0, alpha: 1)
    /// A hidden icon changed: coral (#ff8389).
    static let alertDot = NSColor(srgbRed: 1.0, green: 0x83 / 255.0, blue: 0x89 / 255.0, alpha: 1)

    static let size = NSSize(width: 20, height: 16)

    /// The arrow: left while the other icons are hidden, right while they
    /// show. With a dot, a small colored dot sits at the top right.
    static func arrowImage(hiding: Bool, dot: NSColor? = nil) -> NSImage {
        let image = NSImage(size: size, flipped: false) { _ in
            // labelColor resolves per appearance, so it is dark on a light menu
            // bar and light on a dark one.
            let ink = NSColor.labelColor
            // Cuts a shape out of what is drawn so far.
            func cut(_ draw: () -> Void) {
                NSGraphicsContext.current?.compositingOperation = .clear
                draw()
                NSGraphicsContext.current?.compositingOperation = .sourceOver
            }
            if hiding {
                ink.setFill()
                NSBezierPath(roundedRect: NSRect(x: 2, y: 0.5, width: 16, height: 15), xRadius: 4.2, yRadius: 4.2).fill()
                cut { chevron(centerX: 9.6, left: true).stroke() }
            } else {
                // The outline's outer edge is the solid key's edge.
                ink.setStroke()
                let key = NSBezierPath(roundedRect: NSRect(x: 2.65, y: 1.15, width: 14.7, height: 13.7),
                                       xRadius: 3.6, yRadius: 3.6)
                key.lineWidth = 1.3
                key.stroke()
                chevron(centerX: 10.4, left: false).stroke()
            }
            if let dot {
                // Clear a ring first so the dot reads on top of the arrow.
                let spot = NSRect(x: 15, y: 11.5, width: 4.5, height: 4.5)
                cut { NSBezierPath(ovalIn: spot.insetBy(dx: -0.75, dy: -0.75)).fill() }
                dot.setFill()
                NSBezierPath(ovalIn: spot).fill()
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    /// A chevron with round ends and a round tip, centered on the icon's
    /// height.
    private static func chevron(centerX: CGFloat, left: Bool) -> NSBezierPath {
        let width: CGFloat = 3.8, height: CGFloat = 7.6
        let back = centerX + (left ? width : -width) / 2
        let tip = centerX + (left ? -width : width) / 2
        let middle = size.height / 2
        let path = NSBezierPath()
        path.move(to: NSPoint(x: back, y: middle + height / 2))
        path.line(to: NSPoint(x: tip, y: middle))
        path.line(to: NSPoint(x: back, y: middle - height / 2))
        path.lineWidth = 1.9
        path.lineCapStyle = .round
        path.lineJoinStyle = .round
        return path
    }

    /// For the debug hook `arrow png`: both states, plain and with each dot,
    /// on a dark and a light strip, at 4x. Draws no part of the screen.
    static func sheet() -> Data? {
        let scale: CGFloat = 4, cell = NSSize(width: 36, height: 24)
        // Hiding, showing, each with the coral dot, then green and yellow.
        let dots: [NSColor?] = [nil, nil, alertDot, alertDot, cameraLit, awakeLit]
        let points = NSSize(width: cell.width * CGFloat(dots.count), height: cell.height * 2)
        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(points.width * scale), pixelsHigh: Int(points.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = points
        guard let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        for (row, name) in [NSAppearance.Name.darkAqua, .aqua].enumerated() {
            let y = points.height - cell.height * CGFloat(row + 1)
            (row == 0 ? NSColor(white: 0.2, alpha: 1) : NSColor(white: 0.92, alpha: 1)).setFill()
            NSRect(x: 0, y: y, width: points.width, height: cell.height).fill()
            for (column, dot) in dots.enumerated() {
                // Each icon alone first: its cut-outs must not cut the strip.
                let alone = NSImage(size: size)
                alone.lockFocus()
                NSAppearance(named: name)?.performAsCurrentDrawingAppearance {
                    arrowImage(hiding: column % 2 == 0, dot: dot).draw(in: NSRect(origin: .zero, size: size))
                }
                alone.unlockFocus()
                alone.draw(in: NSRect(x: CGFloat(column) * cell.width + (cell.width - size.width) / 2,
                                      y: y + (cell.height - size.height) / 2,
                                      width: size.width, height: size.height))
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep.representation(using: .png, properties: [:])
    }
}
