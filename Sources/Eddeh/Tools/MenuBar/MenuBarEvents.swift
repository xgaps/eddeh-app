import AppKit

/// Mouse events aimed at one menu bar icon's window, so an icon can be moved
/// or clicked wherever it is, even pushed off the screen, without showing the
/// other hidden icons.
///
/// The approach is Ice's (github.com/jordanbaird/Ice, MenuBarItemManager,
/// GPL-3): each event names the target process and window in its
/// eventTargetUnixProcessID, mouseEventWindowUnderMousePointer,
/// mouseEventWindowUnderMousePointerThatCanHandleThisEvent and window ID
/// (0x33) fields, and a move is a ⌘ mouse down on the icon followed by a
/// mouse up on the icon it should land next to. Written from scratch; no code
/// is copied. Needs Accessibility.
@MainActor
enum MenuBarEvents {
    private static let windowIDField = CGEventField(rawValue: 0x33)!

    /// The window's bounds, on screen or off (CoreGraphics coordinates).
    static func frame(of windowID: CGWindowID) -> CGRect? {
        // .optionIncludingWindow alone finds nothing for an off-screen window.
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]],
              let info = list.first(where: { ($0[kCGWindowNumber as String] as? CGWindowID) == windowID }),
              let dict = info[kCGWindowBounds as String] as? NSDictionary
        else { return nil }
        return CGRect(dictionaryRepresentation: dict)
    }

    static func isOnScreen(_ frame: CGRect) -> Bool {
        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        return NSScreen.screens.contains { screen in
            let cg = CGRect(x: screen.frame.minX, y: mainHeight - screen.frame.maxY,
                            width: screen.frame.width, height: screen.frame.height)
            return cg.contains(CGPoint(x: frame.midX, y: frame.midY))
        }
    }

    /// The app's status window on screen right of the divider: where a moved
    /// icon lands, possibly under a new window ID.
    static func shownWindow(pid: pid_t, rightOf divider: CGRect) -> (CGWindowID, CGRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == statusLevel,
                  (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict),
                  abs(bounds.minY - divider.minY) < 4, bounds.minX >= divider.maxX - 1, isOnScreen(bounds)
            else { continue }
            return (number, bounds)
        }
        return nil
    }

    /// Where the person's pointer is, in CoreGraphics coordinates.
    private static var pointer: CGPoint {
        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let mouse = NSEvent.mouseLocation
        return CGPoint(x: mouse.x, y: mainHeight - mouse.y)
    }

    private static func event(
        _ type: CGEventType, at point: CGPoint, window: CGWindowID, pid: pid_t,
        command: Bool = false, click: Bool = false
    ) -> CGEvent? {
        let source = CGEventSource(stateID: .hidSystemState)
        guard let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
        else { return nil }
        event.flags = command ? .maskCommand : []
        event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(pid))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window))
        event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window))
        event.setIntegerValueField(windowIDField, value: Int64(window))
        if click { event.setIntegerValueField(.mouseEventClickState, value: 1) }
        return event
    }

    /// Lets our events through while the person's own input is suppressed.
    private static func permitEvents() {
        guard let source = CGEventSource(stateID: .combinedSessionState) else { return }
        let all: CGEventFilterMask = [.permitLocalMouseEvents, .permitLocalKeyboardEvents, .permitSystemDefinedEvents]
        source.setLocalEventsFilterDuringSuppressionState(all, state: .eventSuppressionStateRemoteMouseDrag)
        source.setLocalEventsFilterDuringSuppressionState(all, state: .eventSuppressionStateSuppressionInterval)
        source.localEventsSuppressionInterval = 0
    }

    /// Posts to the session, then straight to the owning app, as Ice does.
    private static func post(_ event: CGEvent, pid: pid_t) {
        event.post(tap: .cgSessionEventTap)
        event.postToPid(pid)
    }

    /// Moves the icon so it lands just left (or right) of another status
    /// window. Returns true once the icon's frame changed. The pointer ends
    /// where it started.
    static func move(
        window: CGWindowID, pid: pid_t, nextTo target: CGWindowID, targetPID: pid_t, leftOfTarget: Bool
    ) async -> Bool {
        guard let start = frame(of: window), let targetFrame = frame(of: target) else { return false }
        let saved = pointer
        defer { CGWarpMouseCursorPosition(saved) }
        permitEvents()
        let end = CGPoint(x: leftOfTarget ? targetFrame.minX : targetFrame.maxX, y: targetFrame.midY)
        // The down point doesn't matter: the window fields aim the event.
        let far = CGPoint(x: 20_000, y: 20_000)
        for _ in 0..<3 {
            guard let down = event(.leftMouseDown, at: far, window: window, pid: pid, command: true),
                  let up = event(.leftMouseUp, at: end, window: target, pid: pid)
            else { return false }
            post(down, pid: pid)
            try? await Task.sleep(nanoseconds: 50_000_000)
            post(up, pid: pid)
            // Wait up to 1 s for the icon to move.
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                // macOS may give the moved icon a new window.
                guard let now = frame(of: window) else { return true }
                if now != start { return true }
            }
        }
        return false
    }

    /// A left click on the icon, aimed at its window.
    static func click(window: CGWindowID, pid: pid_t) async -> Bool {
        guard let frame = frame(of: window) else { return false }
        let point = CGPoint(x: frame.midX, y: frame.midY)
        let saved = pointer
        defer { CGWarpMouseCursorPosition(saved) }
        permitEvents()
        guard let down = event(.leftMouseDown, at: point, window: window, pid: pid, click: true),
              let up = event(.leftMouseUp, at: point, window: window, pid: pid, click: true)
        else { return false }
        down.post(tap: .cgSessionEventTap)
        try? await Task.sleep(nanoseconds: 50_000_000)
        up.post(tap: .cgSessionEventTap)
        try? await Task.sleep(nanoseconds: 50_000_000)
        return true
    }
}
