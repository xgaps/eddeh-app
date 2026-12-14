import AppKit

/// Moves another app's menu bar icon across the Tidy divider with a ⌘-drag
/// posted as CGEvents. First a drag aimed at the icon's and the divider's
/// windows (MenuBarEvents, Ice's approach), which leaves the other hidden icons
/// off the screen; if that fails, the old way: show everything and drag with
/// the pointer. Needs Accessibility. Ice and Thaw (GPL-3) move icons the same
/// way; this is written from scratch.
@MainActor
enum IconMover {
    /// Returns true if the icon ended up on the wanted side of the divider.
    static func move(_ item: MenuBarApp, leftOfDivider: Bool, tidy: MenuBarTidy) async -> Bool {
        guard ClickThrough.isAllowed else {
            Permissions.shared.need([.accessibility], reason: "Eddeh needs your OK to move menu bar icons.")
            return false
        }
        if let divider = tidy.dividerWindowID {
            _ = await MenuBarEvents.move(
                window: item.windowID, pid: item.pid, nextTo: divider,
                targetPID: ProcessInfo.processInfo.processIdentifier, leftOfTarget: leftOfDivider)
            try? await Task.sleep(nanoseconds: 200_000_000)
            if let now = MenuBarEvents.frame(of: item.windowID), let row = tidy.dividerWindowFrame,
               isLeft(now, of: row) == leftOfDivider {
                return true
            }
            DebugHooks.note("IconMover: targeted move of \(item.id) failed, revealing")
        }
        // Show everything, with the divider as a visible drop target.
        tidy.holdRevealed(true)
        defer { tidy.holdRevealed(false) }
        try? await Task.sleep(nanoseconds: 350_000_000)

        guard let start = ClickThrough.onScreenFrame(of: item.windowID),
              let divider = tidy.dividerWindowFrame
        else { return false }
        if isLeft(start, of: divider) == leftOfDivider { return true }

        // Dropping on the left half of an item puts the dragged one before it,
        // on the right half after it.
        let from = CGPoint(x: start.midX, y: start.midY)
        let to = CGPoint(x: leftOfDivider ? divider.minX + 2 : divider.maxX - 2, y: divider.midY)

        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let mouse = NSEvent.mouseLocation
        let savedCursor = CGPoint(x: mouse.x, y: mainHeight - mouse.y)

        let source = CGEventSource(stateID: .hidSystemState)
        func post(_ type: CGEventType, _ point: CGPoint) {
            let event = CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: point, mouseButton: .left)
            event?.flags = .maskCommand
            event?.post(tap: .cghidEventTap)
        }
        post(.leftMouseDown, from)
        try? await Task.sleep(nanoseconds: 80_000_000)
        let steps = 12
        for step in 1...steps {
            let t = CGFloat(step) / CGFloat(steps)
            post(.leftMouseDragged, CGPoint(x: from.x + (to.x - from.x) * t, y: from.y))
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        post(.leftMouseUp, to)
        try? await Task.sleep(nanoseconds: 50_000_000)
        CGWarpMouseCursorPosition(savedCursor)

        // Let the menu bar settle, then check where it landed.
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard let end = ClickThrough.onScreenFrame(of: item.windowID),
              let newDivider = tidy.dividerWindowFrame
        else { return false }
        return isLeft(end, of: newDivider) == leftOfDivider
    }

    private static func isLeft(_ frame: CGRect, of divider: CGRect) -> Bool {
        frame.maxX <= divider.minX + 1
    }
}
