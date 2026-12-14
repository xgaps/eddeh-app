import AppKit
import ApplicationServices

/// A click on a copy brings that one hidden icon back into the menu bar for a
/// minute (Ahmed, 2026-12-13: "when i click on an icon in eddeh, it simply put
/// back to the menu bar for one minute"). The icon alone is moved out next to
/// the Eddeh arrow with an aimed ⌘-drag (MenuBarEvents, Ice's "temporarily
/// show"); the person clicks it themselves; after the minute, and once its menu
/// has closed, it goes back left of the hidden icon that was its right-hand
/// neighbour. The pointer never moves and nothing is clicked for them. Until
/// then Eddeh moved the pointer and clicked the real icon, which often missed.
///
/// One icon at a time: a click on another copy puts the first back. If Eddeh
/// quits during the minute, the icon is put back at the next launch.
///
/// Posting mouse events needs Accessibility. Ice and Thaw (GPL-3) move icons
/// with CGEvents too; this is written from scratch.
@MainActor
enum ClickThrough {
    static var isAllowed: Bool { AXIsProcessTrusted() }

    /// The system prompt the first time, then the Accessibility list in
    /// System Settings (Permissions.request).
    static func requestAccess() {
        Permissions.shared.request(.accessibility)
    }

    /// How long a revealed icon stays in the menu bar.
    static var revealSeconds: UInt64 = 60

    enum RevealResult {
        /// In the menu bar for a minute.
        case shown
        /// It landed behind the notch (the menu bar is full); put back.
        case noRoom
        /// It couldn't be moved.
        case failed
    }

    /// The icon out now: its id, and the id of the hidden icon it goes back
    /// left of (nil: left of the divider).
    private struct Revealed: Codable {
        let id: String
        let neighbourID: String?
    }

    private static var revealed: Revealed?
    private static var timer: Task<Void, Never>?
    /// Kept while an icon is out, so a quit doesn't leave it in the bar.
    private static let pendingKey = "MenuBarRevealedIcon"

    /// The id of the icon out now, for the debug hooks.
    static var revealedID: String? { revealed?.id }

    /// Brings the icon into the menu bar next to the Eddeh arrow for a minute.
    static func reveal(_ copy: MenuBarApp, tidy: MenuBarTidy, apps: MenuBarApps) async -> RevealResult {
        if let current = revealed {
            // The same icon again: a fresh minute.
            if current.id == copy.id {
                startTimer(tidy: tidy, apps: apps)
                DebugHooks.note("reveal: \(copy.id) again, a fresh minute")
                return .shown
            }
            await putBack(tidy: tidy, apps: apps)
        }
        // Each display's menu bar has its own windows: list them again for the
        // menu bar the divider is on now.
        apps.refresh()
        guard tidy.isOn, let divider = tidy.dividerWindowID, let row = tidy.dividerWindowFrame,
              let item = apps.allItems.first(where: { $0.id == copy.id })
        else {
            DebugHooks.note("reveal: \(copy.id) preconditions failed")
            return .failed
        }
        // Its right-hand neighbour among the hidden icons, to go back next to.
        let hidden = apps.allItems.filter { $0.frame.maxX <= row.minX + 1 }.sorted { $0.frame.minX < $1.frame.minX }
        guard let index = hidden.firstIndex(where: { $0.windowID == item.windowID }) else {
            DebugHooks.note("reveal: \(item.id) not among hidden")
            return .failed
        }
        let neighbour = index + 1 < hidden.count ? hidden[index + 1] : nil
        let entry = Revealed(id: item.id, neighbourID: neighbour?.id)
        // Counted as hidden while it is out: its copy stays, no change alerts.
        apps.beginTempShow(item)
        revealed = entry
        save(entry)

        let moved = await MenuBarEvents.move(
            window: item.windowID, pid: item.pid, nextTo: divider,
            targetPID: ProcessInfo.processInfo.processIdentifier, leftOfTarget: false)
        // It lands right of the divider, sometimes as a new window.
        var shown: (CGWindowID, CGRect)?
        for _ in 0..<10 where shown == nil {
            if let row = tidy.dividerWindowFrame { shown = MenuBarEvents.shownWindow(pid: item.pid, rightOf: row) }
            if shown == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        guard moved, let (_, frame) = shown else {
            DebugHooks.note("reveal: \(item.id) moved=\(moved), not on screen")
            // It may have moved somewhere we can't see: send it back anyway.
            await putBack(tidy: tidy, apps: apps)
            return .failed
        }
        if isBehindNotch(frame) {
            DebugHooks.note("reveal: \(item.id) landed behind the notch at \(frame), putting it back")
            await putBack(tidy: tidy, apps: apps)
            return .noRoom
        }
        DebugHooks.note("reveal: \(item.id) out at \(frame) for \(revealSeconds) s")
        startTimer(tidy: tidy, apps: apps)
        return .shown
    }

    /// Puts the icon out now back among the hidden icons at once (another
    /// icon's reveal, the `click back` hook).
    static func putBackNow(tidy: MenuBarTidy, apps: MenuBarApps) async {
        await putBack(tidy: tidy, apps: apps)
    }

    /// Forgets the icon out now without moving it: the person placed it
    /// themselves in the Menu Bar panel.
    static func forget(apps: MenuBarApps) {
        timer?.cancel()
        timer = nil
        revealed = nil
        save(nil)
        apps.endTempShow()
    }

    /// At launch: an icon left out by a quit during its minute goes back left
    /// of its old neighbour (or of the divider).
    static func putBackAfterLaunch(tidy: MenuBarTidy, apps: MenuBarApps) {
        guard let data = UserDefaults.standard.data(forKey: pendingKey),
              let entry = try? JSONDecoder().decode(Revealed.self, from: data)
        else { return }
        Task { @MainActor in
            // Let the menu bar lay out its icons and the divider take its place.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            guard revealed == nil else { return }
            revealed = entry
            DebugHooks.note("reveal: \(entry.id) was out when Eddeh quit, putting it back")
            await putBack(tidy: tidy, apps: apps)
        }
    }

    private static func startTimer(tidy: MenuBarTidy, apps: MenuBarApps) {
        timer?.cancel()
        timer = Task { @MainActor in
            try? await Task.sleep(nanoseconds: revealSeconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            // Its menu may be open: wait for it to close.
            if let id = revealed?.id, let item = apps.allItems.first(where: { $0.id == id }) {
                await waitForMenuToClose(pid: item.pid)
            }
            guard !Task.isCancelled else { return }
            // Not cancelled from inside: a cancelled task's sleeps return at
            // once, and the move needs its waits.
            timer = nil
            await putBack(tidy: tidy, apps: apps)
        }
    }

    /// Moves the icon out now back left of its old neighbour, if it is still
    /// right of the divider, and forgets it.
    private static func putBack(tidy: MenuBarTidy, apps: MenuBarApps) async {
        guard let entry = revealed else { return }
        timer?.cancel()
        timer = nil
        apps.refresh()
        defer {
            revealed = nil
            save(nil)
            apps.endTempShow()
        }
        guard let divider = tidy.dividerWindowID, let row = tidy.dividerWindowFrame,
              let item = apps.allItems.first(where: { $0.id == entry.id })
        else {
            DebugHooks.note("reveal: \(entry.id) not found to put back")
            return
        }
        // Already back on the hidden side (moved by hand, or never left).
        guard item.frame.minX >= row.maxX - 1 else { return }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let neighbour = entry.neighbourID.flatMap { id in
            apps.allItems.first { $0.id == id && $0.frame.maxX <= row.minX + 1 }
        }
        let back = await MenuBarEvents.move(
            window: item.windowID, pid: item.pid,
            nextTo: neighbour?.windowID ?? divider, targetPID: neighbour?.pid ?? ownPID, leftOfTarget: true)
        DebugHooks.note("reveal: \(entry.id) back=\(back)")
    }

    private static func save(_ entry: Revealed?) {
        if let entry, let data = try? JSONEncoder().encode(entry) {
            UserDefaults.standard.set(data, forKey: pendingKey)
        } else {
            UserDefaults.standard.removeObject(forKey: pendingKey)
        }
    }

    /// The icon sits mostly behind a camera notch, where the screen has no
    /// pixels: macOS puts icons there when the menu bar is full.
    private static func isBehindNotch(_ frame: CGRect) -> Bool {
        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        return NSScreen.screens.contains { screen in
            guard let notch = NotchGeometry.of(screen) else { return false }
            let cg = CGRect(x: notch.rect.minX, y: mainHeight - notch.rect.maxY,
                            width: notch.rect.width, height: notch.rect.height)
            return frame.intersection(cg).width > frame.width / 2
        }
    }

    /// Waits while the app shows a menu or popover above the menu bar, and
    /// while a mouse button is down. Gives up after 1.5 s if no menu appears,
    /// and after 2 minutes in any case.
    private static func waitForMenuToClose(pid: pid_t) async {
        var sawMenu = false
        let start = Date()
        while Date().timeIntervalSince(start) < 120 {
            try? await Task.sleep(nanoseconds: 200_000_000)
            let open = hasMenuWindow(pid: pid) || NSEvent.pressedMouseButtons != 0
            if open { sawMenu = true }
            if sawMenu && !open { return }
            if !sawMenu && Date().timeIntervalSince(start) > 1.5 { return }
        }
    }

    /// The app has an on-screen window above the status bar level: its menu.
    private static func hasMenuWindow(pid: pid_t) -> Bool {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return false }
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        return list.contains { info in
            (info[kCGWindowOwnerPID as String] as? pid_t) == pid
                && (info[kCGWindowLayer as String] as? Int ?? 0) > statusLevel
        }
    }

    /// The icon's window, if it is on a screen now (CoreGraphics coordinates).
    static func onScreenFrame(of windowID: CGWindowID) -> CGRect? {
        guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], windowID) as? [[String: Any]],
              let info = list.first,
              let dict = info[kCGWindowBounds as String] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: dict)
        else { return nil }
        let onScreen = NSScreen.screens.contains { screen in
            let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
            let cg = CGRect(x: screen.frame.minX, y: mainHeight - screen.frame.maxY,
                            width: screen.frame.width, height: screen.frame.height)
            return cg.contains(CGPoint(x: bounds.midX, y: bounds.midY))
        }
        return onScreen ? bounds : nil
    }
}
