import AppKit
import ApplicationServices
import SwiftUI

/// Drawing on the live screen, as a presenter does (2026-12-13, Ahmed:
/// "the markup tool in screenshots need to moved to tools, and it should
/// write on the screen like the live screen as a presenter"). The Tools
/// tile's Draw button or ⌃⌥Q lays a clear window over every screen ("it
/// works on one screen only", his word on the first version); a drag draws
/// on them with the markup tools that need no picture (pen, arrow, box,
/// circle, text, highlight), and the markup bar floats at the bottom of
/// the screen with the pointer. Nothing is captured or saved: Esc, Done,
/// ⌃⌥Q again, another Space or a change of screens ends it, and what was
/// drawn goes with it. Marks can fade away by themselves after a few
/// seconds (the bar's Fade; his ask the same evening: "disapear after x
/// seconds automatically ... in fade out animation").
///
/// The drawing is the markup editor's own: one `MarkupSession` without a
/// picture (`init(liveSize:)`) as large as all the screens together, in
/// points from their top left, and a canvas per screen that shows its part
/// of it (`MarkupCanvasView.origin`). So one bar, one undo and one Clear
/// cover every screen, and a drag can run from one screen onto the next.
///
/// **Working while it is on** (2026-12-16, Ahmed: "when the screen draw is
/// on i can't scroll, why not ?", then "count the double click as one
/// click ... so we be able to work regularly"). The clear windows take
/// every mouse event, scrolling too, so nothing under them could be
/// scrolled or clicked. Now a scroll and a double click go to the app
/// underneath: the windows let the mouse through for a moment
/// (`ignoresMouseEvents`), the event that came to Eddeh is posted again so
/// the app gets it, and the windows take the mouse back once the scroll
/// stops (0.35 s, or the pointer moves) or the click's button comes up. A
/// double click reaches the app as one click (a triple as a double), and
/// the rest of it (a drag that selects words, the button coming up) goes
/// there by itself. Single clicks and drags still draw. The marks stay
/// where they are on the screen; they don't move with what scrolls. The
/// drawing no longer ends when another app comes to the front: that app
/// then has the keys (Esc and the tools' letters work again after a click
/// on the drawing; ⌃⌥Q and Done always end it). Posting the event needs
/// Accessibility; without it a scroll still passes from its second event
/// on, and a double click draws nothing, as before.
@MainActor
final class LiveDraw {
    private(set) static var current: LiveDraw?
    static var isOpen: Bool { current != nil }

    /// The bar's Fade choices, in seconds; 0 keeps marks until cleared.
    static let fadeChoices = [0, 3, 5, 10]
    /// How long a mark takes to fade out once its time is up.
    static let fadeOut: TimeInterval = 0.8

    static func nextFade(after seconds: Int) -> Int {
        let index = fadeChoices.firstIndex(of: seconds) ?? 0
        return fadeChoices[(index + 1) % fadeChoices.count]
    }

    /// One screen's clear window and its part of the drawing.
    private struct Layer {
        let screen: NSScreen
        let window: MarkupWindow
        let canvas: MarkupCanvasView
    }

    let session: MarkupSession
    /// All the screens together, in AppKit's global points.
    private let space: CGRect
    private let layers: [Layer]
    /// The screen the bar is on: the pointer's when drawing began.
    private let barScreen: NSScreen
    private let barPanel = LiveDrawBarPanel()
    private let bar: NSHostingView<MarkupBar>
    private var previousApp: NSRunningApplication?
    private var watchers: [NSObjectProtocol] = []

    /// What the mouse is passing through to the app underneath, if
    /// anything; see "Working while it is on" above.
    private enum Passing: String { case none, scroll, click }
    private var passing = Passing.none
    private var passTimer: Timer?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    /// Marks the events Eddeh posts again ("EDDR"), so one that comes back
    /// to the clear windows is dropped, never drawn with or sent twice.
    private static let postedMark: Int64 = 0x4544_4452
    /// How long a scroll passes after its last event.
    static let scrollRest: TimeInterval = 0.35

    /// When each mark was drawn, for Fade.
    private var born: [UUID: Date] = [:]
    private var fadeTimer: Timer?
    private var fadeSeen = 0

    /// How far the bar sits above the bottom of the screen's usable part.
    static let barInset: CGFloat = 20

    /// ⌃⌥Q and the Draw button: starts drawing, or ends it.
    static func toggle() {
        if let current {
            current.close()
        } else {
            open()
        }
    }

    /// Starts drawing on every screen, the bar on the pointer's.
    @discardableResult
    static func open() -> Bool {
        guard current == nil else { return true }
        let screens = NSScreen.screens
        guard !screens.isEmpty else { return false }
        let mouse = NSEvent.mouseLocation
        let barScreen = screens.first(where: { NSMouseInRect(mouse, $0.frame, false) }) ?? NSScreen.main ?? screens[0]
        // One thing that takes the keys at a time: an editor open on a
        // capture closes (its marks are dropped, as when another opens).
        MarkupEditor.current?.close(returnsFocus: false)
        let live = LiveDraw(screens: screens, barScreen: barScreen)
        current = live
        live.show()
        DebugHooks.note("draw: on \(screens.count) screen(s), \(Int(live.space.width))x\(Int(live.space.height)) pt, "
            + "bar on \(barScreen.localizedName), tool \(live.session.tool.rawValue), fade \(live.session.fadeAfter)")
        return true
    }

    private init(screens: [NSScreen], barScreen: NSScreen) {
        let space = screens.dropFirst().reduce(screens[0].frame) { $0.union($1.frame) }
        self.space = space
        self.barScreen = barScreen
        let session = MarkupSession(liveSize: space.size)
        self.session = session
        layers = screens.map { screen in
            let canvas = MarkupCanvasView(session: session)
            // The drawing's y runs down from the top of all the screens.
            canvas.origin = CGPoint(x: screen.frame.minX - space.minX, y: space.maxY - screen.frame.maxY)
            return Layer(screen: screen, window: MarkupWindow(), canvas: canvas)
        }
        bar = NSHostingView(rootView: MarkupBar(session: session, actions: MarkupActions()))
        bar.rootView = MarkupBar(session: session, actions: MarkupActions(
            close: { [weak self] in self?.close() },
            clear: { [weak self] in self?.clear() }))
        // Each canvas set itself as the one to redraw; every screen redraws.
        session.onChange = { [weak self] in self?.changed() }
        for layer in layers {
            layer.window.onKey = { [weak self] event in self?.key(event) ?? false }
            layer.canvas.onKey = { [weak self] event in self?.key(event) ?? false }
            layer.canvas.shapeAlpha = { [weak self] shape in self?.alpha(of: shape) ?? 1 }
        }
    }

    private func show() {
        let now = NSWorkspace.shared.frontmostApplication
        previousApp = now == NSRunningApplication.current ? nil : now

        // Every screen whole, menu bar and Dock included, above them all.
        // `ignoresMouseEvents` set to false by hand: a clear window then
        // takes every click, not only where something is drawn.
        for layer in layers {
            let window = layer.window
            window.hasShadow = false
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
            window.animationBehavior = .none
            window.ignoresMouseEvents = false
            window.acceptsMouseMovedEvents = true
            window.setFrame(layer.screen.frame, display: false)
            let root = NSView(frame: NSRect(origin: .zero, size: layer.screen.frame.size))
            layer.canvas.frame = root.bounds
            layer.canvas.autoresizingMask = [.width, .height]
            root.addSubview(layer.canvas)
            window.contentView = root
        }

        // The bar in a panel of its own, one level up, so a drag on its
        // empty places moves the bar and not the drawing.
        let barSize = bar.fittingSize
        let visible = barScreen.visibleFrame
        barPanel.contentView = bar
        barPanel.level = NSWindow.Level(rawValue: NSWindow.Level.screenSaver.rawValue + 1)
        barPanel.setFrame(NSRect(x: (visible.midX - barSize.width / 2).rounded(), y: visible.minY + Self.barInset,
                                 width: barSize.width, height: barSize.height), display: false)

        // Typing a text needs Eddeh active, as in the editor. The pointer's
        // screen takes the keys; a click on another screen's window makes
        // that one key.
        NSApp.activate(ignoringOtherApps: true)
        for layer in layers where layer.screen !== barScreen {
            layer.window.orderFront(nil)
        }
        if let first = layers.first(where: { $0.screen === barScreen }) ?? layers.first {
            first.window.makeKeyAndOrderFront(nil)
            first.window.makeFirstResponder(first.canvas)
        }
        barPanel.orderFront(nil)
        barPanel.invalidateShadow()
        changed()

        watchMouse()

        let center = NotificationCenter.default
        // Another app in front no longer ends it (2026-12-16): scrolls and
        // double clicks reach the apps underneath, so they can be worked
        // in while the marks stay.
        let ends: [(NotificationCenter, Notification.Name)] = [
            (center, NSApplication.didChangeScreenParametersNotification),
            (NSWorkspace.shared.notificationCenter, NSWorkspace.activeSpaceDidChangeNotification),
        ]
        watchers = ends.map { pair in
            pair.0.addObserver(forName: pair.1, object: nil, queue: .main) { [weak self] note in
                let why = note.name.rawValue
                MainActor.assumeIsolated {
                    DebugHooks.note("draw: ended by \(why)")
                    self?.close(returnsFocus: false)
                }
            }
        }
    }

    /// Something drawn, undone, cleared or picked: every screen redraws,
    /// and the marks' clocks are kept.
    private func changed() {
        for layer in layers { layer.canvas.refresh() }
        trackFades()
    }

    // MARK: Scrolls and double clicks to the app underneath

    private func isLayer(_ window: NSWindow?) -> Bool {
        guard let window else { return false }
        return layers.contains { $0.window === window }
    }

    private func watchMouse() {
        // Events on their way to Eddeh's own windows.
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel, .leftMouseDown, .leftMouseUp]) {
            [weak self] event in
            MainActor.assumeIsolated { self?.takes(event) ?? false } ? nil : event
        }
        // Events going to other apps while the mouse passes: they say when
        // to take it back.
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.scrollWheel, .leftMouseUp, .mouseMoved]) {
            [weak self] event in
            let type = event.type
            MainActor.assumeIsolated { self?.elsewhere(type) }
        }
    }

    /// Whether an event on its way to a clear window is taken from it (and
    /// sent on to the app underneath).
    private func takes(_ event: NSEvent) -> Bool {
        guard isLayer(event.window) else { return false }
        // One of Eddeh's own posted events came back: drop it.
        if event.cgEvent?.getIntegerValueField(.eventSourceUserData) == Self.postedMark { return true }
        switch event.type {
        case .scrollWheel:
            // A scroll while a button is down (in the middle of a stroke)
            // stays with the drawing.
            guard NSEvent.pressedMouseButtons == 0 else { return false }
            pass(.scroll)
            post(event)
            return true
        case .leftMouseDown:
            guard event.clickCount >= 2, AXIsProcessTrusted(),
                  let layer = layers.first(where: { $0.window === event.window }),
                  !layer.canvas.doubleClickIsTyping(event) else { return false }
            pass(.click)
            // The app sees the second click as the first: a double click
            // is one click there, a triple a double.
            post(event, clickState: Int64(event.clickCount - 1))
            DebugHooks.note("draw: a click (\(event.clickCount - 1)) passed to the app underneath")
            return true
        case .leftMouseUp:
            // The click's button came up before the windows let it pass.
            guard passing == .click else { return false }
            post(event)
            endPassing()
            return true
        default:
            return false
        }
    }

    private func elsewhere(_ type: NSEvent.EventType) {
        switch (passing, type) {
        case (.scroll, .scrollWheel):
            restartPassTimer()
        case (.scroll, .mouseMoved), (.click, .leftMouseUp):
            endPassing()
        default:
            break
        }
    }

    /// The clear windows let the mouse through until `endPassing`.
    private func pass(_ what: Passing) {
        if passing == .none {
            for layer in layers { layer.window.ignoresMouseEvents = true }
        }
        passing = what
        restartPassTimer()
    }

    private func restartPassTimer() {
        passTimer?.invalidate()
        // A click passes until its button comes up; this is in case that
        // is never seen.
        let wait = passing == .click ? 2.0 : Self.scrollRest
        let timer = Timer(timeInterval: wait, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                if self.passing == .click, NSEvent.pressedMouseButtons != 0 {
                    self.restartPassTimer()  // still held: a drag in the app
                } else {
                    self.endPassing()
                }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        passTimer = timer
    }

    private func endPassing() {
        passTimer?.invalidate()
        passTimer = nil
        guard passing != .none else { return }
        passing = .none
        for layer in layers {
            layer.window.ignoresMouseEvents = false
            layer.window.invalidateCursorRects(for: layer.canvas)
        }
    }

    /// The event again, from the window server's side, now that the clear
    /// windows let it through to whatever is under the pointer.
    private func post(_ event: NSEvent, clickState: Int64? = nil) {
        guard let copy = event.cgEvent?.copy() else { return }
        copy.setIntegerValueField(.eventSourceUserData, value: Self.postedMark)
        if let clickState { copy.setIntegerValueField(.mouseEventClickState, value: clickState) }
        copy.post(tap: .cgSessionEventTap)
    }

    private func stopWatchingMouse() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        localMonitor = nil
        globalMonitor = nil
        endPassing()
    }

    // MARK: Fade

    /// Notes when new marks came, and runs the clock while marks fade.
    private func trackFades() {
        let now = Date()
        let ids = Set(session.shapes.map(\.id))
        born = born.filter { ids.contains($0.key) }
        // Turning Fade on (or changing it) starts every mark's time anew,
        // so nothing drawn before vanishes at once.
        let restart = session.fadeAfter != fadeSeen
        fadeSeen = session.fadeAfter
        for id in ids where restart || born[id] == nil { born[id] = now }
        let wanted = session.fadeAfter > 0 && !ids.isEmpty
        if wanted, fadeTimer == nil {
            // 30 times a second: enough for a smooth fade, idle otherwise.
            let timer = Timer(timeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.fadeTick() }
            }
            RunLoop.main.add(timer, forMode: .common)
            fadeTimer = timer
        } else if !wanted {
            fadeTimer?.invalidate()
            fadeTimer = nil
        }
    }

    /// How much of a mark is left: 1 until its time is up, then down to 0
    /// over `fadeOut`. The mark being typed again never fades.
    private func alpha(of shape: MarkupShape) -> CGFloat {
        guard session.fadeAfter > 0, let born = born[shape.id] else { return 1 }
        let gone = Date().timeIntervalSince(born) - TimeInterval(session.fadeAfter)
        guard gone > 0 else { return 1 }
        let left = max(0, 1 - gone / Self.fadeOut)
        // Eased: quick at first, soft at the end.
        return CGFloat(left * left)
    }

    private func fadeTick() {
        guard session.fadeAfter > 0 else { return }
        let now = Date()
        let after = TimeInterval(session.fadeAfter)
        var fading = false
        var over = Set<UUID>()
        // A text being typed again stays, and its time starts anew.
        if let typed = session.hiddenID, born[typed] != nil { born[typed] = now }
        for shape in session.shapes where shape.id != session.hiddenID {
            guard let born = born[shape.id] else { continue }
            let age = now.timeIntervalSince(born)
            if age >= after + Self.fadeOut {
                over.insert(shape.id)
            } else if age > after {
                fading = true
            }
        }
        if !over.isEmpty {
            session.expire(over)  // changed() follows by onChange
            DebugHooks.note("draw: \(over.count) faded, \(session.shapes.count) left")
        } else if fading {
            for layer in layers { layer.canvas.refresh() }
        }
    }

    // MARK: Keys

    /// Esc ends it, E clears, F changes Fade, Delete and ⌘Z undo, ⇧⌘Z
    /// redoes, and the tools' letters pick them. While a text is typed,
    /// keys are the field's (Eddeh has no Edit menu, so ⌘V, ⌘C, ⌘X and ⌘A
    /// are passed on).
    private func key(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown else { return false }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let letter = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if NSApp.keyWindow?.firstResponder is NSText {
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
        case 53:  // Esc
            close()
            return true
        case 51, 117:  // Delete: the last thing drawn goes
            session.undo()
            return true
        default:
            break
        }
        switch letter {
        case "e":
            clear()
            return true
        case "f":
            session.fadeAfter = Self.nextFade(after: session.fadeAfter)
            return true
        default:
            break
        }
        if let tool = session.tools.first(where: { $0.key == letter }) {
            session.tool = tool
            return true
        }
        return false
    }

    // MARK: Ending

    func clear() {
        for layer in layers { layer.canvas.endTyping() }
        session.clear()
    }

    /// Ends drawing; what was drawn goes. The app that was in front comes
    /// back.
    func close(returnsFocus: Bool = true) {
        guard Self.current === self else { return }
        Self.current = nil
        for watcher in watchers {
            NotificationCenter.default.removeObserver(watcher)
            NSWorkspace.shared.notificationCenter.removeObserver(watcher)
        }
        watchers = []
        stopWatchingMouse()
        fadeTimer?.invalidate()
        fadeTimer = nil
        session.onChange = {}
        barPanel.orderOut(nil)
        for layer in layers { layer.window.orderOut(nil) }
        DebugHooks.note("draw: off, \(session.shapes.count) drawn")
        if returnsFocus, NSApp.isActive, let previousApp, !previousApp.isTerminated {
            previousApp.activate(options: [])
        }
    }

    // MARK: For the debug hooks

    func refresh() { changed() }

    /// What is drawn on each screen, on clear, in `NSScreen.screens`
    /// order, and the bar: Eddeh's own views, nothing else of the screen.
    func pictures() -> (marks: [Data?], bar: Data?) {
        func png(_ view: NSView) -> Data? {
            guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return nil }
            view.cacheDisplay(in: view.bounds, to: rep)
            return rep.representation(using: .png, properties: [:])
        }
        return (layers.map { png($0.canvas) }, png(bar))
    }

    var state: [String: Any] {
        func numbers(_ rect: CGRect) -> [Int] {
            [Int(rect.minX), Int(rect.minY), Int(rect.width), Int(rect.height)]
        }
        return [
            "open": true,
            "space": [Int(space.width), Int(space.height)],
            "screens": layers.map { layer -> [String: Any] in
                ["name": layer.screen.localizedName, "window": numbers(layer.window.frame),
                 "origin": [Int(layer.canvas.origin.x), Int(layer.canvas.origin.y)],
                 "level": layer.window.level.rawValue, "visible": layer.window.isVisible,
                 "key": layer.window.isKeyWindow, "typing": layer.canvas.isTyping]
            },
            "barScreen": barScreen.localizedName,
            "bar": numbers(barPanel.frame),
            "tool": session.tool.rawValue,
            "tools": session.tools.map(\.rawValue),
            "color": session.ink.rawValue,
            "size": session.weight.rawValue,
            "fade": session.fadeAfter,
            "fading": fadeTimer != nil,
            "passing": passing.rawValue,
            "canUndo": session.canUndo,
            "canRedo": session.canRedo,
            "shapes": session.shapes.map {
                ["kind": $0.kind.rawValue, "from": [Int($0.start.x), Int($0.start.y)],
                 "to": [Int($0.end.x), Int($0.end.y)], "color": $0.ink.rawValue, "size": $0.weight.rawValue,
                 "text": $0.text, "points": $0.points.count,
                 "alpha": (alpha(of: $0) * 100).rounded() / 100] as [String: Any]
            },
        ]
    }
}

/// The live screen's bar: over the drawing, never the key window (the
/// drawing keeps the keys), its shadow around the capsule.
final class LiveDrawBarPanel: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 400, height: MarkupBarLook.height),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isFloatingPanel = true
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = true
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("LiveDrawBarPanel is created in code")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
