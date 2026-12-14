import AppKit
import ApplicationServices

/// Snapping by dragging: take a window by its title bar to a screen's
/// edge and a soft outline shows where it will go; let go and it goes
/// there. The left and right edges make halves (quarters near the
/// corners), the top edge fills the screen (quarters near its corners),
/// the bottom edge makes thirds.
///
/// Eddeh only watches the mouse (a global monitor, as Text actions has)
/// and the window server's list, which says where the window under the
/// pointer is without a message to its app. Accessibility is used once,
/// at the drop, to place the window.
@MainActor
final class DragSnap {
    let preview = SnapPreview()

    private var monitor: Any?

    // One drag, from mouse down to mouse up.
    private var down: NSPoint?
    private var tracked: WindowList.Entry?
    private var checks = 0
    private var lastCheck = Date.distantPast
    private var moving = false
    private var gaveUp = false
    private var zone: (place: SnapPlace, screen: NSScreen)?

    /// The pointer counts as at an edge this close to it.
    static let edge: CGFloat = 5
    /// Along an edge, this close to a corner means the quarter.
    static let corner: CGFloat = 120

    func setWatching(_ on: Bool) {
        if !on {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
            reset()
            return
        }
        guard monitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        monitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] event in
            let type = event.type
            let point = NSEvent.mouseLocation
            // Eddeh's own posted drags (moving menu bar icons) don't count.
            let own = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid())
            MainActor.assumeIsolated {
                self?.handle(type, at: point, own: own)
            }
        }
    }

    private func reset() {
        down = nil
        tracked = nil
        checks = 0
        moving = false
        gaveUp = false
        zone = nil
        preview.hide()
    }

    private func handle(_ type: NSEvent.EventType, at point: NSPoint, own: Bool) {
        guard !own else { return }
        switch type {
        case .leftMouseDown:
            reset()
            // Without Accessibility nothing could be placed: don't watch.
            if AXIsProcessTrusted() { down = point }
        case .leftMouseDragged:
            guard let down, !gaveUp else { return }
            if moving {
                update(at: point)
            } else if hypot(point.x - down.x, point.y - down.y) >= 5 {
                lookForMovingWindow(at: point)
            }
        case .leftMouseUp:
            let drop = moving ? zone : nil
            let window = tracked
            reset()
            guard let drop, let window else { return }
            // After the app's own drag has ended.
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 30_000_000)
                DragSnap.drop(window, on: drop.place, screen: drop.screen)
            }
        default:
            break
        }
    }

    /// Is this drag moving a window? The window under the pointer when the
    /// drag begins is watched for a few moments: the same size at another
    /// place means it is being moved; another size means it is being
    /// resized; no change means something inside it is dragged (a file,
    /// a selection, a slider), and Eddeh stops looking until the next drag.
    private func lookForMovingWindow(at point: NSPoint) {
        let now = Date()
        guard now.timeIntervalSince(lastCheck) >= 0.04 else { return }
        lastCheck = now
        guard let tracked else {
            guard let window = WindowList.top(at: ScreenSpace.flipped(point)),
                  NSRunningApplication(processIdentifier: window.pid)?.activationPolicy == .regular
            else {
                gaveUp = true
                return
            }
            self.tracked = window
            return
        }
        guard let bounds = WindowList.bounds(of: tracked.id) else {
            gaveUp = true
            return
        }
        if abs(bounds.width - tracked.bounds.width) > 1 || abs(bounds.height - tracked.bounds.height) > 1 {
            gaveUp = true
        } else if abs(bounds.minX - tracked.bounds.minX) > 2 || abs(bounds.minY - tracked.bounds.minY) > 2 {
            moving = true
            WindowSnapper.shared.loosen(pid: tracked.pid, id: tracked.id, frame: tracked.bounds)
            update(at: point)
        } else {
            checks += 1
            if checks >= 8 { gaveUp = true }
        }
    }

    private func update(at point: NSPoint) {
        let next = Self.zone(at: point)
        if next?.0 == zone?.place, next?.1 == zone?.screen { return }
        if let next {
            zone = (next.0, next.1)
            preview.show(next.0.frame(in: ScreenSpace.visible(of: next.1)), under: tracked?.id)
        } else {
            zone = nil
            preview.hide()
        }
    }

    private static func drop(_ entry: WindowList.Entry, on place: SnapPlace, screen: NSScreen) {
        let now = WindowList.bounds(of: entry.id)
        guard let window = AXWindow.find(pid: entry.pid, id: entry.id, frame: now) else {
            DebugHooks.note("windows: the dragged window wasn't found")
            return
        }
        // What to go back to: where and how large it was when picked up.
        WindowSnapper.shared.snap(place, window: window, on: screen, from: entry.bounds)
    }

    // MARK: Where a drop would go

    /// The place for a pointer at this point (AppKit coordinates), or nil
    /// away from the edges. An edge counts only where the pointer can't go
    /// further: where another screen begins, dragging on has to stay a way
    /// to carry the window over.
    static func zone(at point: NSPoint) -> (SnapPlace, NSScreen)? {
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(point, $0.frame, false) }) else { return nil }
        let frame = screen.frame
        /// No screen there: the pointer can't go on.
        func isFree(_ x: CGFloat, _ y: CGFloat) -> Bool {
            let spot = NSPoint(x: x, y: y)
            return !NSScreen.screens.contains { NSMouseInRect(spot, $0.frame, false) }
        }
        let atLeft = point.x - frame.minX <= edge && isFree(frame.minX - 3, point.y)
        let atRight = frame.maxX - point.x <= edge + 1 && isFree(frame.maxX + 3, point.y)
        let atTop = frame.maxY - point.y <= edge + 1 && isFree(point.x, frame.maxY + 3)
        let atBottom = point.y - frame.minY <= edge && isFree(point.x, frame.minY - 3)
        let high = frame.maxY - point.y <= corner
        let low = point.y - frame.minY <= corner
        var place: SnapPlace?
        if atLeft {
            place = high ? SnapPlace.topLeft : (low ? SnapPlace.bottomLeft : SnapPlace.leftHalf)
        } else if atRight {
            place = high ? SnapPlace.topRight : (low ? SnapPlace.bottomRight : SnapPlace.rightHalf)
        } else if atTop {
            if point.x - frame.minX <= corner {
                place = SnapPlace.topLeft
            } else if frame.maxX - point.x <= corner {
                place = SnapPlace.topRight
            } else {
                place = SnapPlace.maximize
            }
        } else if atBottom {
            let share = (point.x - frame.minX) / frame.width
            place = share < 1.0 / 3 ? SnapPlace.leftThird : (share < 2.0 / 3 ? SnapPlace.centerThird : SnapPlace.rightThird)
        }
        guard let place else { return nil }
        return (place, screen)
    }
}

/// The outline of where a dragged window will go: a frosted rounded
/// rectangle just under the dragged window, so the window itself stays
/// clear. It ignores the mouse and never takes focus.
@MainActor
final class SnapPreview {
    private var panel: NSPanel?
    private var hiding: Task<Void, Never>?

    private func makePanel() -> NSPanel {
        let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.isReleasedWhenClosed = false
        panel.hidesOnDeactivate = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenAuxiliary]
        let glass = NSVisualEffectView()
        glass.material = .hudWindow
        glass.blendingMode = .behindWindow
        glass.state = .active
        glass.wantsLayer = true
        glass.layer?.cornerRadius = 12
        glass.layer?.cornerCurve = .continuous
        glass.layer?.masksToBounds = true
        glass.layer?.borderWidth = 1.5
        glass.layer?.borderColor = NSColor.white.withAlphaComponent(0.45).cgColor
        panel.contentView = glass
        return panel
    }

    /// `rect` in top-left coordinates. `under` is the dragged window's
    /// number: the outline goes right below it.
    func show(_ rect: CGRect, under window: CGWindowID?) {
        hiding?.cancel()
        let panel = self.panel ?? makePanel()
        self.panel = panel
        let frame = ScreenSpace.flipped(rect).insetBy(dx: 6, dy: 6)
        if panel.isVisible {
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
                panel.animator().alphaValue = 1
            }
        } else {
            // It grows a little into place.
            panel.setFrame(frame.insetBy(dx: frame.width * 0.03, dy: frame.height * 0.03), display: true)
            panel.alphaValue = 0
            if let window {
                panel.order(.below, relativeTo: Int(window))
            } else {
                panel.orderFrontRegardless()
            }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.14
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                panel.animator().setFrame(frame, display: true)
                panel.animator().alphaValue = 1
            }
        }
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.1
            panel.animator().alphaValue = 0
        }
        hiding?.cancel()
        hiding = Task { @MainActor [weak panel] in
            try? await Task.sleep(nanoseconds: 120_000_000)
            guard !Task.isCancelled else { return }
            panel?.orderOut(nil)
        }
    }

    var isShowing: Bool { panel?.isVisible == true && (panel?.alphaValue ?? 0) > 0 }
}
