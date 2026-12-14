import AppKit
import SwiftUI

/// Eddeh's own tooltips (Ahmed, 2026-12-13: "the tooltip on the icons
/// should be larger, use custom one and it should appear within .5s").
/// macOS's tooltips (`.help`) are 11 pt and wait about a second, longer
/// in a panel that isn't key. `.tip(_:)` shows the text at 13 pt in a
/// small card of Control Center's grays, `TipCenter.delay` after the
/// pointer comes onto the view, under it (over it when there is no room
/// below). Moving from one tip to the next while one shows, the next
/// comes at once, as macOS's do. A click or a key hides it until the
/// pointer leaves the view.
///
/// It is its own window, so the notch panel's mask and the edges of the
/// screen don't cut it, and it takes no clicks.
extension View {
    /// Shows `text` as Eddeh's tooltip on hover; nothing when it is empty.
    /// Use it in place of `.help`.
    func tip(_ text: String) -> some View {
        modifier(TipModifier(text: text))
    }
}

private struct TipModifier: ViewModifier {
    let text: String
    @State private var anchor = TipAnchor()

    func body(content: Content) -> some View {
        content
            .background(TipAnchorView(anchor: anchor))
            .onHover { inside in
                if inside {
                    TipCenter.shared.enter(anchor, text: text)
                } else {
                    TipCenter.shared.leave(anchor)
                }
            }
            .onChange(of: text) { TipCenter.shared.update(anchor, text: $0) }
            .onDisappear { TipCenter.shared.leave(anchor) }
            .accessibilityHint(text)
    }
}

/// Where a view with a tip is: the AppKit view behind it, whose frame is
/// the view's.
final class TipAnchor {
    weak var view: NSView?

    /// The view's frame on the screen, if it is in a window that shows.
    var screenFrame: NSRect? {
        guard let view, let window = view.window, window.isVisible else { return nil }
        return window.convertToScreen(view.convert(view.bounds, to: nil))
    }
}

private struct TipAnchorView: NSViewRepresentable {
    let anchor: TipAnchor

    func makeNSView(context: Context) -> NSView {
        let view = TipAnchorNSView()
        anchor.view = view
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        anchor.view = nsView
    }
}

/// Takes no clicks, so the view in front keeps them all.
private final class TipAnchorNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

@MainActor
final class TipCenter {
    static let shared = TipCenter()

    /// From the pointer coming onto a view to its tip.
    static let delay: TimeInterval = 0.4
    /// A tip that went away this recently lets the next one come at once.
    static let warm: TimeInterval = 0.5

    private var current: TipAnchor?
    private var text = ""
    private var showTask: Task<Void, Never>?
    private var watchTask: Task<Void, Never>?
    /// A click or a key hid the tip: it stays away until the pointer
    /// leaves that view.
    private var hushed: TipAnchor?
    private var lastHidden = Date.distantPast
    private var monitor: Any?
    private lazy var window = TipWindow.make()

    private var isShowing: Bool { window.isVisible }

    func enter(_ anchor: TipAnchor, text: String) {
        guard !text.isEmpty else {
            leave(current)
            return
        }
        if current === anchor, isShowing {
            update(anchor, text: text)
            return
        }
        let warm = isShowing || Date().timeIntervalSince(lastHidden) < Self.warm
        hide()
        current = anchor
        self.text = text
        guard hushed !== anchor else { return }
        installMonitor()
        if warm {
            show()
        } else {
            showTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: UInt64(Self.delay * 1_000_000_000))
                guard !Task.isCancelled else { return }
                self?.show()
            }
        }
    }

    func leave(_ anchor: TipAnchor?) {
        guard let anchor else { return }
        if hushed === anchor { hushed = nil }
        guard current === anchor else { return }
        hide()
        current = nil
    }

    func update(_ anchor: TipAnchor, text: String) {
        guard current === anchor else { return }
        self.text = text
        if text.isEmpty {
            hide()
        } else if isShowing {
            show()
        }
    }

    /// Hides the tip now, e.g. as the panel closes.
    func hideAll() {
        hide()
        current = nil
        hushed = nil
    }

    private func show() {
        showTask?.cancel()
        showTask = nil
        guard let anchor = current, !text.isEmpty, let frame = anchor.screenFrame,
              frame.insetBy(dx: -1, dy: -1).contains(NSEvent.mouseLocation),
              let host = anchor.view?.window else {
            hide()
            return
        }
        window.show(text, under: frame, over: host)
        watch()
    }

    private func hide() {
        showTask?.cancel()
        showTask = nil
        watchTask?.cancel()
        watchTask = nil
        if isShowing {
            window.orderOut(nil)
            lastHidden = Date()
        }
    }

    /// While a tip shows: it goes when its view's window does, or when
    /// the pointer is no longer on the view (a hover's end can be missed
    /// when a panel closes under the pointer).
    private func watch() {
        watchTask?.cancel()
        watchTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard let self, !Task.isCancelled else { return }
                guard let frame = self.current?.screenFrame,
                      frame.insetBy(dx: -2, dy: -2).contains(NSEvent.mouseLocation) else {
                    self.hide()
                    self.current = nil
                    return
                }
            }
        }
    }

    private func installMonitor() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown,
                                                              .keyDown, .scrollWheel]) { event in
            MainActor.assumeIsolated {
                let center = TipCenter.shared
                if let anchor = center.current {
                    center.hushed = anchor
                    center.hide()
                }
            }
            return event
        }
    }
}

/// The tip's own window: borderless, see-through around its card, above
/// the window it belongs to, never key, ignoring the mouse.
private final class TipWindow: NSPanel {
    private let card = TipCardView()

    /// The window, set up: see-through, above others, ignoring the mouse.
    static func make() -> TipWindow {
        let window = TipWindow(contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
                               styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = true
        window.ignoresMouseEvents = true
        window.hidesOnDeactivate = false
        window.isReleasedWhenClosed = false
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        window.contentView = window.card
        return window
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    func show(_ text: String, under anchor: NSRect, over host: NSWindow) {
        appearance = host.effectiveAppearance
        card.appearance = host.effectiveAppearance
        level = NSWindow.Level(rawValue: host.level.rawValue + 1)
        let size = card.set(text)

        let gap: CGFloat = 6
        let screen = host.screen ?? NSScreen.screens.first(where: { $0.frame.intersects(anchor) }) ?? NSScreen.main
        let room = screen?.visibleFrame ?? anchor.insetBy(dx: -2000, dy: -2000)
        // The menu bar's strip counts too: the notch panel starts there.
        let bounds = screen?.frame ?? room
        var origin = NSPoint(x: (anchor.midX - size.width / 2).rounded(), y: anchor.minY - gap - size.height)
        if origin.y < room.minY {
            origin.y = anchor.maxY + gap
        }
        origin.y = min(origin.y, bounds.maxY - size.height)
        origin.x = min(max(origin.x, room.minX + 4), room.maxX - 4 - size.width)

        setFrame(NSRect(origin: origin, size: size), display: true)
        card.needsDisplay = true
        if !isVisible {
            alphaValue = 0
            orderFrontRegardless()
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.1
                animator().alphaValue = 1
            }
        } else {
            orderFrontRegardless()
        }
        invalidateShadow()
    }
}

/// The card: Control Center's raised gray with its thin inner line in
/// dark, near white with a faint edge in light; the text 13 pt.
private final class TipCardView: NSView {
    static let fontSize: CGFloat = 13
    static let maxTextWidth: CGFloat = 280
    static let padding = NSSize(width: 9, height: 5)
    static let corner: CGFloat = 7

    private let label: NSTextField = {
        let label = NSTextField(wrappingLabelWithString: "")
        label.font = .systemFont(ofSize: TipCardView.fontSize)
        label.textColor = .labelColor
        label.isSelectable = false
        label.drawsBackground = false
        label.isBezeled = false
        label.preferredMaxLayoutWidth = TipCardView.maxTextWidth
        label.cell?.lineBreakMode = .byWordWrapping
        return label
    }()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        addSubview(label)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    /// Lays the text out and gives the card's size.
    func set(_ text: String) -> NSSize {
        label.stringValue = text
        let fit = label.fittingSize
        let textSize = NSSize(width: ceil(min(fit.width, Self.maxTextWidth)), height: ceil(fit.height))
        label.frame = NSRect(x: Self.padding.width, y: Self.padding.height,
                             width: textSize.width, height: textSize.height)
        return NSSize(width: textSize.width + Self.padding.width * 2, height: textSize.height + Self.padding.height * 2)
    }

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    override func draw(_ dirtyRect: NSRect) {
        let outer = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                                 xRadius: Self.corner, yRadius: Self.corner)
        if isDark {
            NSColor(white: 0.2, alpha: 1).setFill()
            outer.fill()
            NSColor(white: 0, alpha: 0.5).setStroke()
            outer.lineWidth = 1
            outer.stroke()
            let inner = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1),
                                     xRadius: Self.corner - 1, yRadius: Self.corner - 1)
            NSColor(white: 1, alpha: 0.13).setStroke()
            inner.lineWidth = 0.5
            inner.stroke()
        } else {
            NSColor(white: 0.98, alpha: 1).setFill()
            outer.fill()
            NSColor(white: 0, alpha: 0.14).setStroke()
            outer.lineWidth = 1
            outer.stroke()
        }
    }
}
