import AppKit

/// A borderless, non-activating panel that looks like a system menu bar
/// popover (Control Center style, no arrow). It can take key focus without
/// pulling the app in front, so the app you were using stays active.
final class PopoverPanel: NSPanel {
    /// Under the menu bar icon with the module cards (`HomeLayout` =
    /// `cards`). With the tiles and the rows the popover is `notchWidth`
    /// wide too (AppModel.popoverWidth).
    static let width: CGFloat = 364
    /// The panel that grows out of the notch is wider (Ahmed, 2026-12-05).
    static let notchWidth: CGFloat = 500
    static let cornerRadius: CGFloat = 16

    private let effect: NSVisualEffectView
    private let content: NSView
    private var backdrop: NotchBackdrop?
    /// Black, flush with the top of the screen, growing out of the notch.
    private(set) var isNotchStyle = false
    private var morphGeneration = 0

    var onEscape: (() -> Void)?
    /// Off for the text actions bar: a click on it must leave the other
    /// app's window key, so the ⌘C it posts lands there.
    var allowsKey = true

    init(content: NSView, cornerRadius: CGFloat = PopoverPanel.cornerRadius) {
        effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: Self.width, height: 300))
        self.content = content
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 300),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false)
        isFloatingPanel = true
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isMovable = false
        isReleasedWhenClosed = false
        animationBehavior = .utilityWindow
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]

        effect.material = .popover
        effect.blendingMode = .behindWindow
        effect.state = .active
        effect.maskImage = Self.roundedMask(radius: cornerRadius)
        effect.autoresizingMask = [.width, .height]

        content.frame = effect.bounds
        content.autoresizingMask = [.width, .height]
        effect.addSubview(content)
        contentView = effect
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("PopoverPanel is created in code")
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) {
        onEscape?()
    }

    /// The notch style sits in the menu bar; don't let AppKit push it down.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        isNotchStyle ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    /// Switches between the menu bar popover (vibrancy, rounded, shadow) and
    /// the black panel that grows out of the notch.
    func setNotchStyle(_ notch: Bool) {
        guard notch != isNotchStyle else { return }
        isNotchStyle = notch
        content.removeFromSuperview()
        let host: NSView
        if notch {
            let backdrop = self.backdrop ?? NotchBackdrop(frame: NSRect(origin: .zero, size: frame.size))
            self.backdrop = backdrop
            host = backdrop
            appearance = NSAppearance(named: .darkAqua)
            hasShadow = false
        } else {
            host = effect
            appearance = nil
            hasShadow = true
            content.alphaValue = 1
        }
        host.frame = NSRect(origin: .zero, size: frame.size)
        host.autoresizingMask = [.width, .height]
        content.frame = host.bounds
        content.autoresizingMask = [.width, .height]
        host.addSubview(content)
        contentView = host
    }

    /// `notch` in screen coordinates, as a rect in the window.
    private func local(_ notch: NSRect) -> NSRect {
        NSRect(x: notch.minX - frame.minX, y: notch.minY - frame.minY, width: notch.width, height: notch.height)
    }

    /// Grows the black backdrop out of the notch, then fades the content in.
    /// Called while the panel is still closing, it grows back from where
    /// the closing had got to.
    func revealFromNotch(_ notch: NSRect) {
        guard isNotchStyle, let backdrop else { return }
        morphGeneration += 1
        let generation = morphGeneration
        backdrop.layoutSubtreeIfNeeded()
        // Hidden until its fade. After a close, or in the middle of one,
        // this is already 0 and changes nothing on screen.
        content.alphaValue = 0
        backdrop.morph(from: local(notch), startRadius: 10, to: backdrop.bounds, endRadius: NotchBackdrop.radius,
                       duration: 0.42) {}
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 100_000_000)
            guard let self, self.morphGeneration == generation else { return }
            self.fadeContent(to: 1, duration: 0.24)
        }
    }

    /// Fades the content out and shrinks the backdrop into the notch. Called
    /// while the panel is still opening, both start from what is on screen.
    /// A reveal that starts before this is over takes it over, and
    /// completion is not called.
    func hideIntoNotch(_ notch: NSRect, completion: @escaping () -> Void) {
        guard isNotchStyle, let backdrop else {
            completion()
            return
        }
        morphGeneration += 1
        let generation = morphGeneration
        fadeContent(to: 0, duration: 0.12)
        backdrop.morph(from: backdrop.bounds, startRadius: NotchBackdrop.radius, to: local(notch), endRadius: 10,
                       duration: 0.32) { [weak self] in
            guard let self, self.morphGeneration == generation else { return }
            completion()
        }
    }

    /// Fades the content from the opacity it has on screen. A fade cut
    /// short is somewhere between its ends, while `alphaValue` already says
    /// where it was heading; a fade out starting from there showed the
    /// half-faded content at full for a moment (a second click on the notch
    /// while the panel was still opening).
    private func fadeContent(to alpha: CGFloat, duration: TimeInterval) {
        if let layer = content.layer, let shown = layer.presentation()?.opacity,
           abs(CGFloat(shown) - content.alphaValue) > 0.01 {
            DebugHooks.note("notch: content fade taken over at \(Int(shown * 100))% on its way to \(Int(content.alphaValue * 100))%, now to \(Int(alpha * 100))%")
            layer.removeAnimation(forKey: "opacity")
            content.alphaValue = CGFloat(shown)
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            self.content.animator().alphaValue = alpha
        }
    }

    /// A stretchable rounded-rect mask. Unlike a layer corner radius, this also
    /// shapes the blur and the window shadow.
    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}
