import AppKit
import ApplicationServices

/// Screens in the coordinates windows are moved in: one plane over all
/// displays with its origin at the top left of the main display and y
/// growing downward. Accessibility and the window server's list use it;
/// AppKit's NSScreen counts from the bottom left.
@MainActor
enum ScreenSpace {
    /// The main display's height, which is what flips one into the other.
    static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? CGDisplayBounds(CGMainDisplayID()).height }

    /// An AppKit rect in top-left coordinates, and back: the same sum.
    static func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    static func flipped(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x, y: primaryHeight - point.y)
    }

    static func frame(of screen: NSScreen) -> CGRect { flipped(screen.frame) }

    /// The screen without its menu bar and Dock.
    static func visible(of screen: NSScreen) -> CGRect { flipped(screen.visibleFrame) }

    /// The screen most of `rect` is on.
    static func screen(holding rect: CGRect) -> NSScreen? {
        var best: NSScreen?
        var bestArea: CGFloat = 0
        for screen in NSScreen.screens {
            let overlap = frame(of: screen).intersection(rect)
            let area = overlap.isNull ? 0 : overlap.width * overlap.height
            if area > bestArea {
                best = screen
                bestArea = area
            }
        }
        return best ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Left to right, then top to bottom: the order "the other screen" goes in.
    static var ordered: [NSScreen] {
        NSScreen.screens.sorted {
            let a = frame(of: $0), b = frame(of: $1)
            return a.minX != b.minX ? a.minX < b.minX : a.minY < b.minY
        }
    }

    // MARK: Displays, as the window server names them

    static var displays: [CGDirectDisplayID] {
        var count: UInt32 = 0
        CGGetActiveDisplayList(0, nil, &count)
        guard count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        CGGetActiveDisplayList(count, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }

    /// The same for one display wherever and whenever it is plugged in.
    static func uuid(of display: CGDirectDisplayID) -> String? {
        guard let uuid = CGDisplayCreateUUIDFromDisplayID(display)?.takeRetainedValue(),
              let text = CFUUIDCreateString(nil, uuid) else { return nil }
        return text as String
    }

    /// Each connected display's bounds by its UUID.
    static var displayBounds: [String: CGRect] {
        var bounds: [String: CGRect] = [:]
        for display in displays {
            if let uuid = uuid(of: display) { bounds[uuid] = CGDisplayBounds(display) }
        }
        return bounds
    }

    /// Names the set of screens connected now: "MacBook alone" and
    /// "MacBook with the Dell" are two setups, each with its own
    /// arrangement of windows. Empty while no display is on.
    static var setup: String {
        displays.compactMap { uuid(of: $0) }.sorted().joined(separator: "+")
    }
}

/// How close two frames have to be to count as the same place.
func near(_ a: CGRect, _ b: CGRect, within tolerance: CGFloat = 2) -> Bool {
    abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
        && abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
}

/// One window of another app, through Accessibility. Every call is a
/// message to that app, so each app gets a short timeout: an app that
/// hangs costs a moment, not seconds.
struct AXWindow {
    let element: AXUIElement
    let pid: pid_t

    /// The window server's number for an Accessibility window. A private
    /// call every window manager uses (Rectangle, AltTab, yabai); looked
    /// up by name so Eddeh still launches if macOS ever drops it, and
    /// then windows are matched by their frames and titles.
    private typealias WindowNumberCall = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let windowNumber: WindowNumberCall? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: WindowNumberCall.self)
    }()

    static func app(_ pid: pid_t) -> AXUIElement {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.4)
        return app
    }

    private static func copy(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let value = copy(element, attribute), CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return (value as! AXUIElement)
    }

    /// The window that has the keyboard in this app.
    static func focused(in pid: pid_t) -> AXWindow? {
        let app = Self.app(pid)
        if let window = element(app, kAXFocusedWindowAttribute) { return AXWindow(element: window, pid: pid) }
        if let window = element(app, kAXMainWindowAttribute) { return AXWindow(element: window, pid: pid) }
        return all(of: pid).first { $0.isOrdinary && !$0.isMinimized }
    }

    /// This app's windows on the Spaces that show, front to back.
    /// Windows on other Spaces aren't listed by Accessibility.
    static func all(of pid: pid_t) -> [AXWindow] {
        guard let value = copy(app(pid), kAXWindowsAttribute), let list = value as? [AXUIElement] else { return [] }
        return list.map { AXWindow(element: $0, pid: pid) }
    }

    /// The window with this number, or else the one at this frame.
    static func find(pid: pid_t, id: CGWindowID, frame: CGRect?) -> AXWindow? {
        let windows = all(of: pid)
        if let window = windows.first(where: { $0.id == id }) { return window }
        guard let frame else { return nil }
        return windows.first { window in window.frame.map { near($0, frame, within: 4) } ?? false }
    }

    // MARK: Reading

    private func value<T>(_ attribute: String, _ type: AXValueType, _ empty: T) -> T? {
        guard let raw = Self.copy(element, attribute), CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        var result = empty
        let read = withUnsafeMutablePointer(to: &result) { AXValueGetValue(raw as! AXValue, type, $0) }
        return read ? result : nil
    }

    var frame: CGRect? {
        guard let origin = value(kAXPositionAttribute, .cgPoint, CGPoint.zero),
              let size = value(kAXSizeAttribute, .cgSize, CGSize.zero) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    var title: String { (Self.copy(element, kAXTitleAttribute) as? String) ?? "" }

    var id: CGWindowID? {
        guard let call = Self.windowNumber else { return nil }
        var number = CGWindowID(0)
        return call(element, &number) == .success && number != 0 ? number : nil
    }

    /// Stands for this window in Eddeh's notes while it is open.
    var key: UInt {
        if let id { return UInt(id) }
        return UInt(CFHash(element)) | (1 << 40)
    }

    private func flag(_ attribute: String) -> Bool {
        (Self.copy(element, attribute) as? Bool) == true
    }

    var isFullScreen: Bool { flag("AXFullScreen") }
    var isMinimized: Bool { flag(kAXMinimizedAttribute) }

    /// A document or app window, not a sheet, a drawer or a floating
    /// palette. A window that names no kind counts.
    var isOrdinary: Bool {
        guard let subrole = Self.copy(element, kAXSubroleAttribute) as? String else { return true }
        return subrole == kAXStandardWindowSubrole || subrole == kAXDialogSubrole
    }

    var canResize: Bool {
        var settable: DarwinBoolean = false
        AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &settable)
        return settable.boolValue
    }

    // MARK: Moving

    /// Brings this window in front of its app's other windows.
    func raise() {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }

    @discardableResult
    func setPosition(_ origin: CGPoint) -> Bool {
        var origin = origin
        guard let value = AXValueCreate(.cgPoint, &origin) else { return false }
        return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value) == .success
    }

    @discardableResult
    func setSize(_ size: CGSize) -> Bool {
        var size = size
        guard let value = AXValueCreate(.cgSize, &size) else { return false }
        return AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value) == .success
    }

    /// Size, place, size again: macOS holds a window's size to the screen
    /// it is on, so a window going to a larger screen takes its full size
    /// only once it is there, and one going to a smaller screen has to
    /// shrink first to land where it was sent.
    @discardableResult
    private func place(_ target: CGRect) -> Bool {
        setSize(target.size)
        let moved = setPosition(target.origin)
        setSize(target.size)
        return moved
    }

    /// How far a size is short of the one asked for, on its worse side.
    private static func shortfall(_ size: CGSize, of asked: CGSize) -> CGFloat {
        max(asked.width - size.width, asked.height - size.height)
    }

    /// The display a point is on, in the coordinates windows are moved in.
    private static func display(at point: CGPoint) -> CGDirectDisplayID? {
        var id = CGDirectDisplayID(0)
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count > 0 else { return nil }
        return id
    }

    @discardableResult
    func setFrame(_ target: CGRect) -> Bool {
        // Apps that have "enhanced user interface" on for assistive tools
        // (Chrome, some Electron apps) animate every Accessibility move
        // and can land short: off for the move, then as it was.
        let app = Self.app(pid)
        let enhanced = (Self.copy(app, "AXEnhancedUserInterface") as? Bool) == true
        if enhanced { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanFalse) }
        defer {
            if enhanced { AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue) }
        }
        let before = frame
        let moved = place(target)
        guard var landed = frame else { return moved }

        // A window sent to another display can land short: for a moment
        // after the move its app still holds its size to the display it
        // came from (seen on his Mac: MacBook to Dell, 748 pt narrow, its
        // right edge where the MacBook's is; the same move again was
        // exact). So the same again after a pause, twice at most, and
        // not at all for a window whose size can't be set.
        if let before, canResize, Self.shortfall(landed.size, of: target.size) > 2,
           Self.display(at: CGPoint(x: before.midX, y: before.midY))
            != Self.display(at: CGPoint(x: target.midX, y: target.midY)) {
            for pause in [useconds_t(60_000), useconds_t(150_000)] {
                usleep(pause)
                place(target)
                guard let now = frame else { break }
                landed = now
                if Self.shortfall(landed.size, of: target.size) <= 2 { break }
            }
        }

        // A window that grows up to a screen's edge can stop a point
        // short of it, where one that is moved there at its size lands
        // exactly (seen on the Dell, the Dock at its right). So for a
        // point or two: grow where there is room, then move.
        let missingWidth = target.width - landed.width
        let missingHeight = target.height - landed.height
        let small: ClosedRange<CGFloat> = 0.5...3
        if (small.contains(missingWidth) && missingHeight <= 3) || (small.contains(missingHeight) && missingWidth <= 3) {
            setPosition(CGPoint(x: target.minX - max(missingWidth, 0), y: target.minY - max(missingHeight, 0)))
            setSize(target.size)
            setPosition(target.origin)
        }
        return moved
    }
}

/// The window server's own list of windows: no message to any app, so it
/// is cheap enough to read on a timer and while a window is dragged.
enum WindowList {
    struct Entry {
        let id: CGWindowID
        let pid: pid_t
        let bounds: CGRect
        let title: String
    }

    private static func entry(_ info: [String: Any]) -> Entry? {
        guard (info[kCGWindowLayer as String] as? Int) == 0,
              let pid = info[kCGWindowOwnerPID as String] as? pid_t,
              let id = info[kCGWindowNumber as String] as? CGWindowID,
              let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: boundsInfo as CFDictionary),
              (info[kCGWindowAlpha as String] as? Double ?? 1) > 0.01
        else { return nil }
        // The title comes only with Screen Recording allowed.
        return Entry(id: id, pid: pid, bounds: bounds, title: info[kCGWindowName as String] as? String ?? "")
    }

    /// Ordinary windows on the Spaces that show, front to back, without
    /// Eddeh's own.
    static func onScreen() -> [Entry] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        guard let list = CGWindowListCopyWindowInfo(options, kCGNullWindowID) as? [[String: Any]] else { return [] }
        let own = getpid()
        return list.compactMap(entry).filter { $0.pid != own }
    }

    /// The front window under this point (top-left coordinates).
    static func top(at point: CGPoint) -> Entry? {
        onScreen().first { $0.bounds.contains(point) }
    }

    /// Where this window is now.
    static func bounds(of id: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]],
              let info = list.first,
              let boundsInfo = info[kCGWindowBounds as String] as? NSDictionary
        else { return nil }
        return CGRect(dictionaryRepresentation: boundsInfo as CFDictionary)
    }
}
