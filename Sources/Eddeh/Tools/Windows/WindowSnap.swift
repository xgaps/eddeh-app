import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// A place a window can be put on a screen: a column of the screen and a
/// row of it. Halves, thirds and quarters are all pairs of the two, so the
/// arrow keys can change one and keep the other.
struct SnapPlace: Equatable {
    enum Column: String, CaseIterable {
        case full, leftHalf, rightHalf, leftThird, centerThird, rightThird, leftTwoThirds, rightTwoThirds

        /// Where it starts and how wide it is, as shares of the screen.
        var span: (start: CGFloat, length: CGFloat) {
            switch self {
            case .full: return (0, 1)
            case .leftHalf: return (0, 0.5)
            case .rightHalf: return (0.5, 0.5)
            case .leftThird: return (0, 1.0 / 3)
            case .centerThird: return (1.0 / 3, 1.0 / 3)
            case .rightThird: return (2.0 / 3, 1.0 / 3)
            case .leftTwoThirds: return (0, 2.0 / 3)
            case .rightTwoThirds: return (1.0 / 3, 2.0 / 3)
            }
        }
    }

    enum Row: String, CaseIterable {
        case full, top, bottom

        var span: (start: CGFloat, length: CGFloat) {
            switch self {
            case .full: return (0, 1)
            case .top: return (0, 0.5)
            case .bottom: return (0.5, 0.5)
            }
        }
    }

    var column: Column
    var row: Row = .full

    static let maximize = SnapPlace(column: .full)
    static let leftHalf = SnapPlace(column: .leftHalf)
    static let rightHalf = SnapPlace(column: .rightHalf)
    static let topHalf = SnapPlace(column: .full, row: .top)
    static let bottomHalf = SnapPlace(column: .full, row: .bottom)
    static let topLeft = SnapPlace(column: .leftHalf, row: .top)
    static let topRight = SnapPlace(column: .rightHalf, row: .top)
    static let bottomLeft = SnapPlace(column: .leftHalf, row: .bottom)
    static let bottomRight = SnapPlace(column: .rightHalf, row: .bottom)
    static let leftThird = SnapPlace(column: .leftThird)
    static let centerThird = SnapPlace(column: .centerThird)
    static let rightThird = SnapPlace(column: .rightThird)
    static let leftTwoThirds = SnapPlace(column: .leftTwoThirds)
    static let rightTwoThirds = SnapPlace(column: .rightTwoThirds)

    /// Every pair, for telling where a window already is.
    static let all: [SnapPlace] = Column.allCases.flatMap { column in
        Row.allCases.map { SnapPlace(column: column, row: $0) }
    }

    /// The place as shares of the screen, y from the top.
    var unit: CGRect {
        CGRect(x: column.span.start, y: row.span.start, width: column.span.length, height: row.span.length)
    }

    /// The place on a screen, in whole points. Edges are rounded, not
    /// sizes, so two halves or three thirds meet without a gap or overlap.
    func frame(in visible: CGRect) -> CGRect {
        let left = (visible.minX + unit.minX * visible.width).rounded()
        let right = (visible.minX + unit.maxX * visible.width).rounded()
        let top = (visible.minY + unit.minY * visible.height).rounded()
        let bottom = (visible.minY + unit.maxY * visible.height).rounded()
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// The name on the panel's buttons and in tooltips.
    var name: String {
        switch (column, row) {
        case (.full, .full): return "Fill the screen"
        case (.full, .top): return "Top half"
        case (.full, .bottom): return "Bottom half"
        case (.leftHalf, .full): return "Left half"
        case (.rightHalf, .full): return "Right half"
        case (.leftHalf, .top): return "Top left quarter"
        case (.rightHalf, .top): return "Top right quarter"
        case (.leftHalf, .bottom): return "Bottom left quarter"
        case (.rightHalf, .bottom): return "Bottom right quarter"
        case (.leftThird, .full): return "Left third"
        case (.centerThird, .full): return "Center third"
        case (.rightThird, .full): return "Right third"
        case (.leftTwoThirds, .full): return "Left two thirds"
        case (.rightTwoThirds, .full): return "Right two thirds"
        default: return "\(column.rawValue), \(row.rawValue)"
        }
    }

    /// For the debug hooks and the log: "leftHalf", "leftHalf.top".
    var key: String { row == .full ? column.rawValue : "\(column.rawValue).\(row.rawValue)" }

    init(column: Column, row: Row = .full) {
        self.column = column
        self.row = row
    }

    /// From a hook's word: a `key`, or a short name such as "left",
    /// "topleft", "max", "center3".
    init?(word: String) {
        let short: [String: SnapPlace] = [
            "left": .leftHalf, "right": .rightHalf, "top": .topHalf, "bottom": .bottomHalf,
            "max": .maximize, "topleft": .topLeft, "topright": .topRight,
            "bottomleft": .bottomLeft, "bottomright": .bottomRight,
            "left3": .leftThird, "center3": .centerThird, "right3": .rightThird,
            "left23": .leftTwoThirds, "right23": .rightTwoThirds,
        ]
        if let place = short[word.lowercased()] {
            self = place
            return
        }
        let parts = word.split(separator: ".").map(String.init)
        guard let first = parts.first, let column = Column(rawValue: first) else { return nil }
        let row: Row? = parts.count > 1 ? Row(rawValue: parts[1]) : Row.full
        guard let row else { return nil }
        self.init(column: column, row: row)
    }
}

/// Puts the front window on a half, a third or a quarter of its screen:
/// from ⌃⌥ with the arrow keys, from the Windows panel's buttons, and
/// when a window is dragged to a screen's edge (DragSnap). Everything
/// goes through Accessibility; nothing here needs Screen Recording.
@MainActor
final class WindowSnapper: ObservableObject {
    static let shared = WindowSnapper()

    /// Set by the app delegate before `start()`.
    var hotkeys: HotkeyCenter?

    /// ⌃⌥ with the arrow keys and Return. Off, the keys go to whatever
    /// app is in front, as if Eddeh weren't there.
    @Published var keysOn: Bool {
        didSet {
            defaults.set(keysOn, forKey: Self.keysKey)
            updateHotkeys()
        }
    }

    /// Dragging a window to a screen's edge snaps it.
    @Published var dragOn: Bool {
        didSet {
            defaults.set(dragOn, forKey: Self.dragKey)
            drag.setWatching(dragOn && started)
        }
    }

    /// The app in front (not Eddeh), for the panel.
    @Published private(set) var frontName = ""

    /// An app picked in the panel's menu: the panel's buttons move its
    /// window in place of the front one's. Only while the panel is open;
    /// the keys always move the front window.
    @Published private(set) var picked: WindowApp?

    /// An app with a window that can be moved, for the panel's menu.
    struct WindowApp: Identifiable, Equatable {
        let pid: pid_t
        let name: String
        var id: pid_t { pid }

        var icon: NSImage {
            let image = NSRunningApplication(processIdentifier: pid)?.icon
                ?? NSImage(systemSymbolName: "app", accessibilityDescription: nil) ?? NSImage()
            // A menu draws an image at its own size: a copy at 16 pt.
            let small = (image.copy() as? NSImage) ?? image
            small.size = NSSize(width: 16, height: 16)
            return small
        }

        static func == (a: WindowApp, b: WindowApp) -> Bool { a.pid == b.pid }
    }

    /// What the panel's buttons move: the picked app, else the front one.
    var panelApp: WindowApp? {
        if let picked { return picked }
        guard let frontPID else { return nil }
        return WindowApp(pid: frontPID, name: frontName)
    }

    /// Set while one of the panel's buttons runs.
    private var forPanel = false

    private static let keysKey = "WindowSnapKeys"
    private static let dragKey = "WindowSnapDrag"
    private let defaults = UserDefaults.standard
    private let drag = DragSnap()
    private var started = false
    private var registered: [UInt32] = []
    /// The last app in front that wasn't Eddeh: the panel's buttons move
    /// its window even while Eddeh is active (a name being typed).
    private var frontPID: pid_t?

    /// Where Eddeh put a window, and what it was before: for the next
    /// arrow key, and for giving the old size back.
    private struct Memory {
        var place: SnapPlace?
        var snapped: CGRect
        var before: CGRect
    }

    private var memory: [UInt: Memory] = [:]

    private init() {
        keysOn = defaults.object(forKey: Self.keysKey) as? Bool ?? true
        // macOS 15 snaps a window dragged to an edge by itself; two
        // outlines at once would be one too many, so there it starts off.
        let systemSnaps = ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 15, minorVersion: 0, patchVersion: 0))
        dragOn = defaults.object(forKey: Self.dragKey) as? Bool ?? !systemSnaps
    }

    /// Registers the keys and starts watching drags. Once, at launch.
    func start() {
        guard !started else { return }
        started = true
        updateHotkeys()
        drag.setWatching(dragOn)
        noteFront()
        NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.noteFront() }
        }
    }

    /// Remembers the app in front, unless it is Eddeh itself.
    func noteFront() {
        guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return }
        frontPID = app.processIdentifier
        frontName = app.localizedName ?? ""
    }

    // MARK: The panel's app

    /// Apps with a window on the Spaces that show (ordinary apps with a
    /// Dock icon, not Eddeh), by name. Read from the window server's list:
    /// no app is asked.
    func windowApps() -> [WindowApp] {
        var seen = Set<pid_t>()
        var apps: [WindowApp] = []
        for entry in WindowList.onScreen() where entry.bounds.width >= 60 && entry.bounds.height >= 40 {
            guard seen.insert(entry.pid).inserted,
                  let app = NSRunningApplication(processIdentifier: entry.pid),
                  app.activationPolicy == .regular, !app.isTerminated
            else { continue }
            apps.append(WindowApp(pid: entry.pid, name: app.localizedName ?? app.bundleIdentifier ?? "App"))
        }
        return apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// The panel's menu: an app, or nil for the front one again.
    func pick(_ app: WindowApp?) {
        picked = (app?.pid == frontPID) ? nil : app
        DebugHooks.note("windows: the panel moves \(panelApp?.name ?? "nothing")")
    }

    /// The panel opened or closed: its buttons go back to the front app.
    /// Also drops a pick whose app has quit.
    func resetPick(onlyIfGone: Bool = false) {
        guard let picked else { return }
        if onlyIfGone, let app = NSRunningApplication(processIdentifier: picked.pid), !app.isTerminated { return }
        self.picked = nil
    }

    /// One of the panel's buttons: it moves the picked app's window.
    func fromPanel(_ action: () -> Void) {
        forPanel = true
        defer { forPanel = false }
        action()
    }

    // MARK: Keys

    private func updateHotkeys() {
        guard let hotkeys, started else { return }
        registered.forEach { hotkeys.unregister($0) }
        registered = []
        guard keysOn else { return }
        let base = Hotkey.modifiers
        let withCommand = base | UInt32(cmdKey)
        let keys: [(Int, UInt32, String, @MainActor (WindowSnapper) -> Void)] = [
            (kVK_LeftArrow, base, "⌃⌥←", { $0.move(.left) }),
            (kVK_RightArrow, base, "⌃⌥→", { $0.move(.right) }),
            (kVK_UpArrow, base, "⌃⌥↑", { $0.move(.up) }),
            (kVK_DownArrow, base, "⌃⌥↓", { $0.move(.down) }),
            (kVK_Return, base, "⌃⌥↩", { $0.toggleMaximize() }),
            (kVK_LeftArrow, withCommand, "⌃⌥⌘←", { $0.moveToOtherScreen(forward: false) }),
            (kVK_RightArrow, withCommand, "⌃⌥⌘→", { $0.moveToOtherScreen(forward: true) }),
            (kVK_DownArrow, withCommand, "⌃⌥⌘↓", { $0.stack() }),
        ]
        for (key, modifiers, display, action) in keys {
            let id = hotkeys.register(keyCode: UInt32(key), modifiers: modifiers) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    action(self)
                }
            }
            if let id {
                registered.append(id)
            } else {
                DebugHooks.note("windows: \(display) is taken by another app")
            }
        }
    }

    // MARK: The window to move

    private func allowed() -> Bool {
        if AXIsProcessTrusted() { return true }
        Permissions.shared.need([.accessibility], reason: "Eddeh needs your OK to move windows for you.")
        return false
    }

    /// The front app's window with the keyboard. From a key Eddeh is never
    /// in front; from the panel it can be, and then it is the app before.
    private func frontWindow() -> AXWindow? {
        if let debugPID { return AXWindow.focused(in: debugPID) }
        if forPanel, let picked {
            if let app = NSRunningApplication(processIdentifier: picked.pid), !app.isTerminated {
                return AXWindow.focused(in: picked.pid)
            }
            self.picked = nil
        }
        noteFront()
        guard let frontPID else { return nil }
        return AXWindow.focused(in: frontPID)
    }

    /// The window and where it is, or a beep: no window, or one in full
    /// screen, which macOS doesn't let anyone move.
    private func target(_ given: AXWindow? = nil) -> (window: AXWindow, frame: CGRect)? {
        guard allowed() else { return nil }
        guard let window = given ?? frontWindow(), let frame = window.frame, !window.isFullScreen else {
            DebugHooks.note("windows: no window to move")
            NSSound.beep()
            return nil
        }
        return (window, frame)
    }

    /// Where the window is now, if that is one of the places: what Eddeh
    /// last did with it while it hasn't moved since, else by its frame.
    private func place(of window: AXWindow, at frame: CGRect) -> SnapPlace? {
        if let known = memory[window.key], near(known.snapped, frame) { return known.place }
        guard let screen = ScreenSpace.screen(holding: frame) else { return nil }
        let visible = ScreenSpace.visible(of: screen)
        return SnapPlace.all.first { near($0.frame(in: visible), frame, within: 8) }
    }

    // MARK: Moving

    /// Moves the window and notes it. A window that can't be as small as
    /// asked (or can't be sized at all) keeps its own size and is pushed
    /// back onto the screen, so a right half never hangs off the edge.
    private func put(_ window: AXWindow, at target: CGRect, place: SnapPlace?, from frame: CGRect, visible: CGRect) {
        let key = window.key
        let before = memory[key].flatMap { near($0.snapped, frame) ? $0.before : nil } ?? frame
        window.setFrame(target)
        var landed = window.frame ?? target
        var origin = landed.origin
        if landed.maxX > visible.maxX + 1 { origin.x = max(visible.minX, visible.maxX - landed.width) }
        if landed.maxY > visible.maxY + 1 { origin.y = max(visible.minY, visible.maxY - landed.height) }
        if origin != landed.origin {
            window.setPosition(origin)
            landed = window.frame ?? CGRect(origin: origin, size: landed.size)
        }
        if memory.count > 300 { memory.removeAll() }
        memory[key] = Memory(place: place, snapped: landed, before: before)
        DebugHooks.note("windows: \(place?.key ?? "moved") asked \(Self.text(target)) landed \(Self.text(landed))")
    }

    static func text(_ rect: CGRect) -> String {
        "\(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height))"
    }

    /// Puts a window on a place: the front one on its own screen, unless
    /// a window or a screen is given (a drag ends on the pointer's screen).
    /// `from` is the frame to go back to, when the window has moved since
    /// (a drag: where it was picked up).
    @discardableResult
    func snap(_ place: SnapPlace, window given: AXWindow? = nil, on screen: NSScreen? = nil, from: CGRect? = nil) -> Bool {
        guard let (window, frame) = target(given) else { return false }
        guard let screen = screen ?? ScreenSpace.screen(holding: frame) else { return false }
        let visible = ScreenSpace.visible(of: screen)
        put(window, at: place.frame(in: visible), place: place, from: from ?? frame, visible: visible)
        return true
    }

    enum Direction: String {
        case left, right, up, down
    }

    /// An arrow key. Left and right choose the column: a half first, then
    /// two thirds, then a third, and round again; the thirds also step
    /// through the middle one. Up and down choose the row and keep the
    /// column, so left then up is the top left quarter. Up on a free
    /// window fills the screen; down on a bottom half gives the window
    /// back the size it had.
    func move(_ direction: Direction) {
        guard let (window, frame) = target(), let screen = ScreenSpace.screen(holding: frame) else { return }
        let current = place(of: window, at: frame)
        let next: SnapPlace
        switch direction {
        case .left:
            let column: SnapPlace.Column
            switch current?.column {
            case .leftHalf?: column = .leftTwoThirds
            case .leftTwoThirds?: column = .leftThird
            case .centerThird?: column = .leftThird
            case .rightThird?: column = .centerThird
            default: column = .leftHalf
            }
            next = SnapPlace(column: column, row: current?.row ?? .full)
        case .right:
            let column: SnapPlace.Column
            switch current?.column {
            case .rightHalf?: column = .rightTwoThirds
            case .rightTwoThirds?: column = .rightThird
            case .centerThird?: column = .rightThird
            case .leftThird?: column = .centerThird
            default: column = .rightHalf
            }
            next = SnapPlace(column: column, row: current?.row ?? .full)
        case .up:
            guard let current else {
                next = .maximize
                break
            }
            switch current.row {
            case .top: next = .maximize
            case .bottom: next = SnapPlace(column: current.column, row: .full)
            case .full: next = SnapPlace(column: current.column, row: .top)
            }
        case .down:
            guard let current else {
                next = .bottomHalf
                break
            }
            switch current.row {
            case .top: next = SnapPlace(column: current.column, row: .full)
            case .full: next = SnapPlace(column: current.column, row: .bottom)
            case .bottom:
                // Down again: the size from before Eddeh moved it.
                if !restore(window, at: frame) {
                    let visible = ScreenSpace.visible(of: screen)
                    put(window, at: SnapPlace(column: current.column, row: .full).frame(in: visible),
                        place: SnapPlace(column: current.column, row: .full), from: frame, visible: visible)
                }
                return
            }
        }
        let visible = ScreenSpace.visible(of: screen)
        put(window, at: next.frame(in: visible), place: next, from: frame, visible: visible)
    }

    /// ⌃⌥↩: fills the screen; on a window that already does, back to the
    /// size from before.
    func toggleMaximize() {
        guard let (window, frame) = target() else { return }
        if place(of: window, at: frame) == .maximize, restore(window, at: frame) { return }
        snap(.maximize, window: window)
    }

    /// Gives a window Eddeh moved its old frame back. False when Eddeh
    /// doesn't know one, or the window has been moved by hand since.
    @discardableResult
    private func restore(_ window: AXWindow, at frame: CGRect) -> Bool {
        let key = window.key
        guard let known = memory[key], near(known.snapped, frame), !near(known.before, frame) else { return false }
        window.setFrame(known.before)
        memory[key] = nil
        DebugHooks.note("windows: restored \(Self.text(known.before))")
        return true
    }

    /// How much of the screen a centered window takes, across and down
    /// (Ahmed, 2026-12-13: "put the window in the center of the screen
    /// with 70% width/hight of the screen").
    static let centerShare: CGFloat = 0.7

    /// The middle of its screen, 70% of the screen's width and height
    /// (without the menu bar and Dock). A window that can't be that size
    /// keeps what the app allows and is pushed back onto the screen.
    func center() {
        guard let (window, frame) = target(), let screen = ScreenSpace.screen(holding: frame) else { return }
        let visible = ScreenSpace.visible(of: screen)
        let size = CGSize(width: (visible.width * Self.centerShare).rounded(),
                          height: (visible.height * Self.centerShare).rounded())
        let origin = CGPoint(x: (visible.midX - size.width / 2).rounded(), y: (visible.midY - size.height / 2).rounded())
        put(window, at: CGRect(origin: origin, size: size), place: nil, from: frame, visible: visible)
    }

    /// The next screen (or the one before): the same place there when the
    /// window is on a half, third or quarter, else the same spot by share.
    func moveToOtherScreen(forward: Bool) {
        guard let (window, frame) = target(), let screen = ScreenSpace.screen(holding: frame) else { return }
        let screens = ScreenSpace.ordered
        guard screens.count > 1, let index = screens.firstIndex(of: screen) else {
            NSSound.beep()
            return
        }
        let other = screens[(index + (forward ? 1 : screens.count - 1)) % screens.count]
        let from = ScreenSpace.visible(of: screen)
        let to = ScreenSpace.visible(of: other)
        if let place = place(of: window, at: frame) {
            put(window, at: place.frame(in: to), place: place, from: frame, visible: to)
            return
        }
        // A free window keeps its size if it fits, and its spot by share
        // of the room that is left around it.
        let size = CGSize(width: min(frame.width, to.width), height: min(frame.height, to.height))
        let roomX = max(from.width - frame.width, 1), roomY = max(from.height - frame.height, 1)
        let shareX = min(max((frame.minX - from.minX) / roomX, 0), 1)
        let shareY = min(max((frame.minY - from.minY) / roomY, 0), 1)
        let origin = CGPoint(x: (to.minX + shareX * (to.width - size.width)).rounded(),
                             y: (to.minY + shareY * (to.height - size.height)).rounded())
        put(window, at: CGRect(origin: origin, size: size), place: nil, from: frame, visible: to)
    }

    // MARK: Stacking an app's windows

    /// Ahmed, 2026-12-20: "for orgnizing windows, add option to get the
    /// same app windows in stack". Every window of the app (on the Spaces
    /// that show, not minimized, not in full screen) goes onto the front
    /// window's screen at one size, one over the other, each a title bar
    /// lower and to the right of the one behind it, so every title shows
    /// and a click on one brings it forward. The front window ends on top.
    /// Stacking again, while they haven't moved, puts them back.
    static let stackStep = CGSize(width: 30, height: 28)

    /// Where each window of the last stack was before, and where the
    /// stack put it: for putting them back.
    private var stackBefore: [UInt: CGRect] = [:]
    private var stackPlaced: [UInt: CGRect] = [:]

    func stack() {
        guard let (front, frontFrame) = target(), let screen = ScreenSpace.screen(holding: frontFrame) else { return }
        let frontKey = front.key
        // Front to back, as Accessibility lists them; the front one last,
        // so the order to lay them out in is back to front.
        var windows: [(window: AXWindow, frame: CGRect)] = AXWindow.all(of: front.pid).compactMap { window in
            guard window.key != frontKey, window.isOrdinary, !window.isMinimized, !window.isFullScreen,
                  let frame = window.frame, frame.width >= 100, frame.height >= 60 else { return nil }
            return (window: window, frame: frame)
        }
        windows.reverse()
        windows.append((window: front, frame: frontFrame))

        // Stacked already and nothing moved since: back to where they were.
        let keys = Set(windows.map { $0.window.key })
        if !stackPlaced.isEmpty, keys == Set(stackPlaced.keys),
           windows.allSatisfy({ entry in
               stackPlaced[entry.window.key].map { placed in near(placed, entry.frame) } ?? false
           }) {
            for (window, _) in windows {
                if let before = stackBefore[window.key] { window.setFrame(before) }
            }
            front.raise()
            DebugHooks.note("windows: unstacked \(windows.count) windows")
            stackBefore = [:]
            stackPlaced = [:]
            return
        }

        guard windows.count > 1 else {
            DebugHooks.note("windows: only one window to stack")
            NSSound.beep()
            return
        }

        let visible = ScreenSpace.visible(of: screen)
        let steps = CGFloat(windows.count - 1)
        // The steps shrink when there are many windows, so the stack never
        // takes more than half the screen's width or height in steps.
        let step = CGSize(width: min(Self.stackStep.width, (visible.width * 0.5 / steps).rounded(.down)),
                          height: min(Self.stackStep.height, (visible.height * 0.5 / steps).rounded(.down)))
        // All at the front window's size, as large as fits with the steps.
        let size = CGSize(width: min(frontFrame.width, visible.width - step.width * steps),
                          height: min(frontFrame.height, visible.height - step.height * steps))
        let box = CGSize(width: size.width + step.width * steps, height: size.height + step.height * steps)
        let origin = CGPoint(x: (visible.midX - box.width / 2).rounded(), y: (visible.midY - box.height / 2).rounded())

        var before: [UInt: CGRect] = [:]
        var placed: [UInt: CGRect] = [:]
        for (index, entry) in windows.enumerated() {
            let target = CGRect(x: origin.x + step.width * CGFloat(index), y: origin.y + step.height * CGFloat(index),
                                width: size.width, height: size.height)
            put(entry.window, at: target, place: nil, from: entry.frame, visible: visible)
            entry.window.raise()
            before[entry.window.key] = entry.frame
            placed[entry.window.key] = entry.window.frame ?? target
        }
        stackBefore = before
        stackPlaced = placed
        DebugHooks.note("windows: stacked \(windows.count) windows at \(Int(size.width))x\(Int(size.height)), step \(Int(step.width)),\(Int(step.height))")
    }

    /// How many windows the panel's app has that a stack would take.
    func stackableCount() -> Int {
        guard let pid = panelApp?.pid else { return 0 }
        return WindowList.onScreen().filter { $0.pid == pid && $0.bounds.width >= 100 && $0.bounds.height >= 60 }.count
    }

    // MARK: For a drag

    /// A window Eddeh snapped is being dragged away: it gets the size it
    /// had before, as it would on Windows or macOS 15. Only the size: the
    /// drag itself keeps moving it.
    func loosen(pid: pid_t, id: CGWindowID, frame: CGRect) {
        guard let known = memory[UInt(id)], known.place != nil,
              abs(known.snapped.width - frame.width) <= 2, abs(known.snapped.height - frame.height) <= 2,
              known.before.size != frame.size,
              let window = AXWindow.find(pid: pid, id: id, frame: nil)
        else { return }
        window.setSize(known.before.size)
        memory[UInt(id)] = nil
        DebugHooks.note("windows: dragged off its place, back to \(Int(known.before.width))x\(Int(known.before.height))")
    }

    // MARK: For the debug hooks

    /// A test moves this app's window, not whatever is in front (which is
    /// what the person at the Mac is working in).
    private var debugPID: pid_t?

    /// `windows app <bundle id>|front`.
    func debugTarget(bundleID: String?) {
        debugPID = bundleID.flatMap { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.processIdentifier }
        DebugHooks.note("windows: the hooks move \(debugPID.map { "pid \($0)" } ?? "the front window")")
    }

    /// `windows frame <x,y,w,h>`: the window put anywhere, as if by hand.
    func debugSetFrame(_ frame: CGRect) {
        guard let (window, _) = target() else { return }
        window.setFrame(frame)
        DebugHooks.note("windows: frame asked \(Self.text(frame)) landed \(window.frame.map(Self.text) ?? "?")")
    }

    var debugState: [String: Any] {
        var info: [String: Any] = [
            "keysOn": keysOn, "dragOn": dragOn, "keysRegistered": registered.count,
            "accessibility": AXIsProcessTrusted(), "frontApp": frontName, "remembered": memory.count,
            "hooksMoveFront": debugPID == nil, "panelApp": panelApp?.name ?? "", "panelPicked": picked != nil,
            "screens": ScreenSpace.ordered.map { screen in
                ["name": screen.localizedName, "frame": Self.text(ScreenSpace.frame(of: screen)),
                 "visible": Self.text(ScreenSpace.visible(of: screen))]
            },
        ]
        if AXIsProcessTrusted(), let pid = debugPID ?? frontPID, let window = AXWindow.focused(in: pid), let frame = window.frame {
            info["frontWindow"] = [
                "frame": Self.text(frame), "place": place(of: window, at: frame)?.key ?? "",
                "id": Int(window.id ?? 0), "fullScreen": window.isFullScreen, "canResize": window.canResize,
            ] as [String: Any]
        }
        return info
    }

    /// `windows zone <x,y>`: the place a window dropped at this point
    /// (global, top-left) would take, with its preview shown for a moment.
    func debugZone(at point: CGPoint) -> String {
        let appKit = ScreenSpace.flipped(point)
        guard let (place, screen) = DragSnap.zone(at: appKit) else {
            drag.preview.hide()
            return "none"
        }
        drag.preview.show(place.frame(in: ScreenSpace.visible(of: screen)), under: nil)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            self.drag.preview.hide()
        }
        return "\(place.key) on \(screen.localizedName)"
    }
}
