import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// Screenshot markup (2026-12-13): a capture comes up by itself, floating
/// over the screen, with one bar of tools under it (layout A of the
/// prototype; the pick between A, B and C was open when this was written).
/// Draw arrows, boxes, text, highlights and blurs on it, crop it, then
/// Copy (Return), Save… (⌘S) or keep it on screen (MarkupPin). Esc closes
/// and keeps nothing.
///
/// It never opens by itself: a click on the notch's confirmation after a
/// capture, Mark Up on a capture, or the Mark up button (⌃⌥Q) for the
/// newest capture. The capture's own file is never changed: a marked-up
/// picture goes into history as a capture of its own.
@MainActor
final class MarkupEditor {
    private(set) static var current: MarkupEditor?

    /// A capture more than this many times as tall as it is wide (a whole
    /// web page) can't be shown whole at a size one can draw on.
    static let tallest: CGFloat = 4
    static let gap: CGFloat = 12
    /// The frame around the picture (2026-12-13, Ahmed: "add frame around
    /// it to distinguish it from whatever was screen shotted"): a band of
    /// the bar's gray this wide on every side, so a capture of a window
    /// doesn't melt into the windows behind it.
    static let mat: CGFloat = 6

    let session: MarkupSession
    private let window = MarkupWindow()
    private let canvas: MarkupCanvasView
    private let matView = MarkupFrameView()
    /// The background the picture stands on, when it has one.
    private let backdropView = MarkupBackdropView()
    /// The visible part of the screen the editor opened on.
    private var screenFrame = NSRect(x: 0, y: 0, width: 1280, height: 720)
    private let bar: NSHostingView<MarkupBar>
    private weak var model: AppModel?
    private var previousApp: NSRunningApplication?
    private var saving = false

    /// Opens the editor on a capture's file. One at a time: an editor
    /// already open closes, and what was drawn in it is dropped.
    @discardableResult
    static func open(url: URL, kind: CaptureKind, model: AppModel) -> Bool {
        let front = current?.previousApp
        current?.close(returnsFocus: false)
        // The live screen's drawing lies over everything, this editor too.
        LiveDraw.current?.close(returnsFocus: false)
        guard let session = MarkupSession(url: url, kind: kind) else {
            HUD.shared.show("That capture couldn't be opened", symbol: "exclamationmark.triangle.fill", duration: 3)
            return false
        }
        guard session.size.width >= 1, session.size.height <= session.size.width * tallest else {
            HUD.shared.show("That capture is too long to mark up", symbol: "pencil.tip", duration: 3)
            return false
        }
        let editor = MarkupEditor(session: session, model: model)
        current = editor
        editor.show(previousApp: front)
        DebugHooks.note("markup: opened \(session.image.width)x\(session.image.height) px, unit \(session.unit), "
            + "shown \(Int(editor.canvas.frame.width))x\(Int(editor.canvas.frame.height)) pt")
        return true
    }

    private init(session: MarkupSession, model: AppModel) {
        self.session = session
        self.model = model
        canvas = MarkupCanvasView(session: session)
        bar = NSHostingView(rootView: MarkupBar(session: session, actions: MarkupActions()))
        bar.rootView = MarkupBar(session: session, actions: MarkupActions(
            close: { [weak self] in self?.close() },
            pin: { [weak self] in self?.pin() },
            save: { [weak self] in self?.save() },
            copy: { [weak self] in self?.copy() }))
        window.onKey = { [weak self] event in self?.key(event) ?? false }
        canvas.onKey = { [weak self] event in self?.key(event) ?? false }
        session.onLayout = { [weak self] in self?.relayOut() }
    }

    private func show(previousApp front: NSRunningApplication?) {
        // The app to go back to: the one in front now, or the one an
        // editor this one replaces came from.
        let now = NSWorkspace.shared.frontmostApplication
        previousApp = now == NSRunningApplication.current ? front : now
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { NSMouseInRect(mouse, $0.frame, false) } ?? NSScreen.main
        let root = NSView(frame: .zero)
        root.addSubview(matView)
        root.addSubview(backdropView)
        root.addSubview(canvas)
        root.addSubview(bar)
        window.contentView = root
        screenFrame = screen?.visibleFrame ?? screenFrame
        layOut(in: screenFrame)
        // Typing a text needs Eddeh active, as the Clipboard's search does.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
        window.makeFirstResponder(canvas)
        window.invalidateShadow()
    }

    /// The picture at its own size where the screen has room (a small one
    /// up to twice that, so there is room to draw) in its frame, the bar
    /// centered under it, and the window just around the two, in the
    /// middle of the screen, or around `center` once it is open. With a
    /// background the picture and its background are fitted together.
    private func layOut(in visible: NSRect, center: NSPoint? = nil) {
        let barSize = bar.fittingSize
        let unit = session.unit
        let backdrop = session.backdrop
        let placed = backdrop?.layout(for: session.size, unit: unit)
        let whole = placed?.size ?? session.size
        let points = CGSize(width: whole.width / unit, height: whole.height / unit)
        let mat = Self.mat
        let room = CGSize(width: max(200, visible.width - 80 - 2 * mat),
                          height: max(120, visible.height - 80 - 2 * mat - Self.gap - barSize.height))
        let fit = min(room.width / points.width, room.height / points.height)
        var scale = min(1, fit)
        if fit > 1 {
            scale = max(1, min(2, fit, 420 / points.width, 280 / points.height))
        }
        let shown = CGSize(width: max(1, (points.width * scale).rounded()),
                           height: max(1, (points.height * scale).rounded()))
        let framed = CGSize(width: shown.width + 2 * mat, height: shown.height + 2 * mat)
        let width = max(framed.width, barSize.width)
        let height = framed.height + Self.gap + barSize.height
        let middle = center ?? NSPoint(x: visible.midX, y: visible.midY)
        let x = min(max(middle.x - width / 2, visible.minX), max(visible.minX, visible.maxX - width))
        let y = min(max(middle.y - height / 2, visible.minY), max(visible.minY, visible.maxY - height))
        window.setFrame(NSRect(x: x.rounded(), y: y.rounded(), width: width, height: height), display: false)
        // The root's y runs up: the bar is at the bottom.
        bar.frame = NSRect(x: ((width - barSize.width) / 2).rounded(), y: 0,
                           width: barSize.width, height: barSize.height)
        matView.frame = NSRect(x: ((width - framed.width) / 2).rounded(), y: barSize.height + Self.gap,
                             width: framed.width, height: framed.height)
        let inner = matView.frame.insetBy(dx: mat, dy: mat)
        backdropView.frame = inner
        backdropView.wantsLayer = true
        backdropView.layer?.cornerRadius = MarkupFrameView.radius - mat
        backdropView.layer?.masksToBounds = true
        guard let backdrop, let placed else {
            canvas.frame = inner
            canvas.layer?.cornerRadius = MarkupFrameView.radius - mat
            backdropView.show(nil, layout: nil, unit: unit, image: session.image)
            return
        }
        // View points per pixel of the picture; the layout's y runs down.
        let k = inner.width / whole.width
        let picture = placed.picture
        let left = (picture.minX * k).rounded(), top = (picture.minY * k).rounded()
        let size = CGSize(width: max(1, (picture.width * k).rounded()), height: max(1, (picture.height * k).rounded()))
        canvas.frame = NSRect(x: inner.minX + left, y: inner.maxY - top - size.height,
                              width: size.width, height: size.height)
        canvas.layer?.cornerRadius = backdrop.radius(for: picture.size, unit: unit) * k
        backdropView.show(backdrop, layout: placed, unit: unit, image: session.image)
    }

    /// A background was put on, changed or taken away: the window is laid
    /// out again around where it is.
    private func relayOut() {
        canvas.endTyping()
        let frame = window.frame
        layOut(in: screenFrame, center: NSPoint(x: frame.midX, y: frame.midY))
        canvas.needsLayout = true
        canvas.refresh()
        window.invalidateShadow()
    }

    // MARK: Keys

    /// The editor's shortcuts. While a text is being typed, keys are the
    /// field's; Eddeh has no Edit menu, so ⌘V, ⌘C, ⌘X and ⌘A are passed
    /// to it here.
    private func key(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let letter = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if window.firstResponder is NSText {
            guard flags == .command else { return false }
            switch letter {
            case "v": return NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: nil)
            case "c": return NSApp.sendAction(#selector(NSText.copy(_:)), to: nil, from: nil)
            case "x": return NSApp.sendAction(#selector(NSText.cut(_:)), to: nil, from: nil)
            case "a": return NSApp.sendAction(#selector(NSText.selectAll(_:)), to: nil, from: nil)
            default: return false
            }
        }
        if flags == .command {
            switch letter {
            case "z": session.undo()
            case "c": copy()
            case "s": save()
            case "w": close()
            default: return false
            }
            return true
        }
        if flags == [.command, .shift], letter == "z" {
            session.redo()
            return true
        }
        guard flags.isEmpty else { return false }
        switch event.keyCode {
        case 36, 76:  // Return, Enter
            copy()
            return true
        case 53:  // Esc
            close()
            return true
        case 51, 117:  // Delete: the last thing drawn goes
            session.undo()
            return true
        default:
            break
        }
        if letter == "g" {
            // The background on (as last time) or off.
            session.backdrop = session.backdrop == nil ? .saved : nil
            return true
        }
        if let tool = MarkupTool.allCases.first(where: { $0.key == letter }) {
            session.tool = tool
            return true
        }
        return false
    }

    // MARK: Results

    /// The picture as it is now, as a file and as pixels. With nothing
    /// drawn that is the capture itself; else a new capture in history.
    private func finished() -> (url: URL, image: CGImage)? {
        canvas.endTyping()
        if !session.isChanged, let source = session.sourceURL {
            return (source, session.image)
        }
        guard let model, let image = MarkupRenderer.flatten(session) else { return nil }
        let url = model.history.makeFileURL()
        guard MarkupRenderer.writePNG(image, to: url, unit: session.unit),
              let shot = model.history.add(fileURL: url, kind: session.kind) else { return nil }
        model.selectedID = shot.id
        DebugHooks.note("markup: \(session.shapes.count) shapes, crop \(session.crop != nil), "
            + "made \(image.width)x\(image.height) px")
        return (url, image)
    }

    private func failed() {
        HUD.shared.show("The picture couldn't be made", symbol: "exclamationmark.triangle.fill", duration: 3)
    }

    /// Copy (Return): the picture goes on the clipboard and the editor closes.
    func copy() {
        guard let made = finished() else { return failed() }
        Clipboard.copyImage(at: made.url)
        close()
        HUD.shared.show("Copied", imageURL: made.url)
    }

    /// Save… (⌘S): the system's save panel, then the editor closes.
    func save() {
        guard !saving else { return }
        canvas.endTyping()
        saving = true
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        let base = session.sourceURL?.deletingPathExtension().lastPathComponent ?? "Capture"
        panel.nameFieldStringValue = session.isChanged ? "\(base) marked up.png" : "\(base).png"
        // Above the editor, which floats over other windows.
        panel.level = NSWindow.Level(rawValue: window.level.rawValue + 1)
        panel.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.saving = false
                guard MarkupEditor.current === self else { return }
                guard response == .OK, let destination = panel.url else {
                    self.window.makeKeyAndOrderFront(nil)
                    return
                }
                guard let made = self.finished() else { return self.failed() }
                do {
                    let files = FileManager.default
                    if destination.standardizedFileURL != made.url.standardizedFileURL {
                        if files.fileExists(atPath: destination.path) { try files.removeItem(at: destination) }
                        try files.copyItem(at: made.url, to: destination)
                    }
                } catch {
                    DebugHooks.note("markup: save failed: \(error.localizedDescription)")
                    HUD.shared.show("The picture couldn't be saved there", symbol: "exclamationmark.triangle.fill",
                                    duration: 3)
                    self.window.makeKeyAndOrderFront(nil)
                    return
                }
                self.close()
                HUD.shared.show("Saved", symbol: "square.and.arrow.down", imageURL: made.url)
            }
        }
    }

    /// Keep on screen: the picture stays where it is, above other
    /// windows, and the bar goes.
    func pin() {
        guard let made = finished(), let model else { return failed() }
        let kept = session.crop ?? session.bounds
        let zoom = canvas.zoom
        let onScreen: NSRect
        if session.backdrop != nil {
            // The picture with its background (around the crop, if any),
            // at the editor's zoom, centered where the background was.
            let around = window.convertToScreen(backdropView.convert(backdropView.bounds, to: nil))
            let size = CGSize(width: CGFloat(made.image.width) * zoom, height: CGFloat(made.image.height) * zoom)
            onScreen = NSRect(x: around.midX - size.width / 2, y: around.midY - size.height / 2,
                              width: size.width, height: size.height)
        } else {
            let inCanvas = NSRect(x: kept.minX * zoom, y: kept.minY * zoom,
                                  width: kept.width * zoom, height: kept.height * zoom)
            onScreen = window.convertToScreen(canvas.convert(inCanvas, to: nil))
        }
        let kind = session.kind
        close()
        MarkupPin.show(image: made.image, url: made.url, kind: kind, frame: onScreen, model: model)
    }

    /// Closes the editor. What was drawn and not copied, saved or kept on
    /// screen is gone.
    func close(returnsFocus: Bool = true) {
        guard Self.current === self else { return }
        Self.current = nil
        session.onChange = {}
        session.onLayout = {}
        window.orderOut(nil)
        if returnsFocus, NSApp.isActive, let previousApp, !previousApp.isTerminated,
           previousApp != NSRunningApplication.current {
            previousApp.comeForward()
        }
    }

    // MARK: For the debug hooks

    /// The editor's own views drawn by Eddeh: the picture, the markup and
    /// the bar, and nothing else of the screen.
    func picture() -> Data? {
        guard let view = window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.representation(using: .png, properties: [:])
    }

    /// The picture as Copy would give it, without history or the clipboard.
    func flattened() -> CGImage? {
        canvas.endTyping()
        return MarkupRenderer.flatten(session)
    }

    func refresh() { canvas.refresh() }

    var state: [String: Any] {
        let frame = window.frame
        let shown = window.convertToScreen(canvas.convert(canvas.bounds, to: nil))
        func numbers(_ rect: CGRect) -> [Int] {
            [Int(rect.minX), Int(rect.minY), Int(rect.width), Int(rect.height)]
        }
        return [
            "open": true,
            "pixels": [session.image.width, session.image.height],
            "unit": Double(session.unit),
            "zoom": Double(canvas.zoom),
            "window": numbers(frame),
            "picture": numbers(shown),
            "frame": numbers(window.convertToScreen(matView.convert(matView.bounds, to: nil))),
            "bar": numbers(bar.frame),
            "tool": session.tool.rawValue,
            "color": session.ink.rawValue,
            "size": session.weight.rawValue,
            "typing": canvas.isTyping,
            "canUndo": session.canUndo,
            "canRedo": session.canRedo,
            "crop": session.crop.map(numbers) ?? [],
            "backdrop": session.backdrop.map {
                ["style": $0.style.rawValue, "padding": Double($0.padding), "shadow": Double($0.shadow),
                 "rounded": $0.rounded, "ratio": $0.ratio.rawValue,
                 "shown": numbers(window.convertToScreen(backdropView.convert(backdropView.bounds, to: nil)))]
                    as [String: Any]
            } ?? [:],
            "key": window.isKeyWindow,
            "shapes": session.shapes.map {
                ["kind": $0.kind.rawValue, "from": [Int($0.start.x), Int($0.start.y)],
                 "to": [Int($0.end.x), Int($0.end.y)], "color": $0.ink.rawValue, "size": $0.weight.rawValue,
                 "text": $0.text, "points": $0.points.count] as [String: Any]
            },
        ]
    }
}

/// The frame around the picture in the editor: the bar's gray with its
/// light hairline, the corners rounded to match the picture's inside it,
/// so the picture, its frame and the bar read as one thing over whatever
/// is behind them. The window's shadow follows it. It is only a view: the
/// copied, saved or pinned picture never has it. A press on it moves the
/// window, as on the bar's empty places.
final class MarkupFrameView: NSView {
    static let radius: CGFloat = 12

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        let shape = NSBezierPath(roundedRect: bounds, xRadius: Self.radius, yRadius: Self.radius)
        NSColor(white: 40.0 / 255, alpha: 1).setFill()
        shape.fill()
        // The bar's rim: white 14.5% half a point wide, just inside.
        let rim = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25),
                               xRadius: Self.radius - 0.25, yRadius: Self.radius - 0.25)
        rim.lineWidth = 0.5
        NSColor(white: 1, alpha: 0.145).setStroke()
        rim.stroke()
    }

    override func mouseDown(with event: NSEvent) {
        window?.performDrag(with: event)
    }
}

/// The editor's window: no frame of its own, clear where nothing is
/// drawn (the shadow follows the picture's frame and the bar), above other
/// windows, and able to take the keys.
final class MarkupWindow: NSPanel {
    var onKey: (NSEvent) -> Bool = { _ in false }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 480, height: 360), styleMask: [.borderless],
                   backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        animationBehavior = .utilityWindow
        collectionBehavior = [.fullScreenAuxiliary, .moveToActiveSpace]
        appearance = NSAppearance(named: .darkAqua)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("MarkupWindow is created in code")
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    /// ⌘ keys come by here before the view with the keys gets them.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if onKey(event) { return true }
        return super.performKeyEquivalent(with: event)
    }

    /// A key no view took (the canvas takes its own): the editor's
    /// shortcuts, and no beep for the rest.
    override func keyDown(with event: NSEvent) {
        _ = onKey(event)
    }
}
