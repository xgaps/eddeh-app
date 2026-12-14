import AppKit
import ApplicationServices
import Carbon.HIToolbox
import SwiftUI

/// Copy and Translate on text selected in any app, PopClip style. A drag
/// across text, a double or triple click, or a Shift-click in another app
/// reads the selection (SelectionReader) and shows a small bar above it.
/// ⌃⌥X shows the bar for the current selection on demand, even when the
/// automatic bar is off.
///
/// Needs Accessibility (which Eddeh already has for clicking menu bar
/// icons). Never in password fields, while secure input is on, in password
/// managers, in Eddeh itself or in apps on the exclude list.
@MainActor
final class TextActions: ObservableObject {
    static let onKey = "TextActionsOn"
    static let targetKey = "TextActionsTarget"
    static let excludedKey = "TextActionsExcluded"

    @Published var isOn: Bool {
        didSet {
            UserDefaults.standard.set(isOn, forKey: Self.onKey)
            isOn ? startWatching() : stopWatching()
        }
    }

    /// "" follows the Mac's language.
    @Published var targetID: String {
        didSet { UserDefaults.standard.set(targetID, forKey: Self.targetKey) }
    }

    /// Bundle IDs where the bar never shows.
    @Published private(set) var excluded: [String] {
        didSet { UserDefaults.standard.set(excluded, forKey: Self.excludedKey) }
    }

    var target: String { targetID.isEmpty ? Translator.systemLanguage : targetID }

    private let clips: ClipboardHistory
    private let bar: SelectionBarController
    private var watchers: [Any] = []

    // The gesture in progress.
    private var downPoint: NSPoint = .zero
    private var dragged = false
    private var skipGesture = false
    private var downWindow: (number: Int, bounds: CGRect)?
    /// Bumped on every mouse down, so a slower read for an older gesture
    /// never shows a bar.
    private var generation = 0

    init(clips: ClipboardHistory) {
        let defaults = UserDefaults.standard
        isOn = defaults.object(forKey: Self.onKey) as? Bool ?? true
        targetID = defaults.string(forKey: Self.targetKey) ?? ""
        excluded = defaults.stringArray(forKey: Self.excludedKey) ?? []
        self.clips = clips
        bar = SelectionBarController()
        bar.actions = self
        if isOn { startWatching() }
    }

    // MARK: Settings

    func exclude(_ bundleID: String) {
        guard !excluded.contains(bundleID) else { return }
        excluded.append(bundleID)
        bar.hide()
    }

    func include(_ bundleID: String) {
        excluded.removeAll { $0 == bundleID }
    }

    private func isAllowed(_ app: NSRunningApplication) -> Bool {
        guard app.processIdentifier != getpid(), let id = app.bundleIdentifier else { return false }
        return !excluded.contains(id) && !ClipboardHistory.skippedApps.contains(id)
            && id != "com.apple.loginwindow" && id != "com.apple.ScreenSaver.Engine"
    }

    // MARK: Watching

    private func startWatching() {
        guard watchers.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            let type = event.type
            let point = NSEvent.mouseLocation
            let clicks = event.clickCount
            let flags = event.modifierFlags
            // Eddeh's own posted events (moving menu bar icons) aren't gestures.
            let own = event.cgEvent?.getIntegerValueField(.eventSourceUnixProcessID) == Int64(getpid())
            MainActor.assumeIsolated {
                self?.handle(type, at: point, clicks: clicks, flags: flags, own: own)
            }
        }) {
            watchers.append(monitor)
        }
    }

    private func stopWatching() {
        watchers.forEach(NSEvent.removeMonitor)
        watchers = []
        bar.hide()
    }

    private func handle(_ type: NSEvent.EventType, at point: NSPoint, clicks: Int, flags: NSEvent.ModifierFlags, own: Bool) {
        switch type {
        case .leftMouseDown:
            generation += 1
            downPoint = point
            dragged = false
            // ⌘-drags move things, ⌃-click is a right click.
            skipGesture = own || !flags.isDisjoint(with: [.command, .control])
            downWindow = skipGesture ? nil : Self.window(at: point)
            if downWindow == nil { skipGesture = true }
        case .leftMouseDragged:
            if hypot(point.x - downPoint.x, point.y - downPoint.y) >= 6 { dragged = true }
        case .leftMouseUp:
            guard !skipGesture, !own else { return }
            let selecting = dragged || clicks >= 2 || (clicks == 1 && flags.contains(.shift))
            guard selecting else { return }
            // A window that moved or resized was dragged by its edge or title.
            if let before = downWindow, let after = Self.bounds(ofWindow: before.number), after != before.bounds { return }
            // Wait for the app to update its selection; after a double
            // click, give a triple click the chance to come first.
            let delay: UInt64 = clicks >= 2 ? 280_000_000 : 150_000_000
            showBar(after: delay, near: point, force: false)
        default:
            break
        }
    }

    /// ⌃⌥X: the bar for whatever is selected now, ⌘C allowed in any app.
    func showForCurrentSelection() {
        showBar(after: 0, near: NSEvent.mouseLocation, force: true)
    }

    private func showBar(after delay: UInt64, near point: NSPoint, force: Bool) {
        generation += 1
        let gen = generation
        Task { @MainActor in
            if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
            guard gen == self.generation else { return }
            guard ClickThrough.isAllowed else {
                if force {
                    Permissions.shared.need([.accessibility], reason: "Eddeh needs your OK to read the text you select.")
                }
                return
            }
            guard !IsSecureEventInputEnabled(),
                  let app = NSWorkspace.shared.frontmostApplication, self.isAllowed(app),
                  let selection = await self.read(app, force: force),
                  gen == self.generation, NSWorkspace.shared.frontmostApplication == app
            else {
                if force { HUD.shared.show("Select some text first", symbol: "character.cursor.ibeam", duration: 1.5) }
                return
            }
            DebugHooks.note("selection: \(app.bundleIdentifier ?? "?") \(selection.text.count) chars, rect \(selection.rect.map { "\($0)" } ?? "none")")
            self.bar.show(selection, near: point)
        }
    }

    /// Accessibility first; ⌘C for Chromium and Electron apps, for apps
    /// that don't answer, and for ⌃⌥X.
    func read(_ app: NSRunningApplication, force: Bool) async -> TextSelection? {
        let pid = app.processIdentifier
        let result = await Task.detached { SelectionReader.readAX(pid: pid) }.value
        switch result {
        case .secure:
            return nil
        case .text(let text, let rect):
            return TextSelection(text: text, rect: rect, app: app)
        case .empty:
            guard force || SelectionReader.isChromium(app) else { return nil }
        case .unknown:
            break
        }
        guard let text = await SelectionReader.readByCopying(clips: clips) else { return nil }
        return TextSelection(text: text, rect: nil, app: app)
    }

    // MARK: Windows under the pointer

    /// The topmost normal window under a point (Cocoa coordinates), or nil
    /// over the desktop, the menu bar or the Dock.
    private static func window(at point: NSPoint) -> (number: Int, bounds: CGRect)? {
        let top = topLeft(point)
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] ?? []
        for info in list {
            // A drag on Eddeh's own windows (the bar, the translation,
            // Apple's Translate popover) is not a selection in the app
            // window below them.
            if (info[kCGWindowOwnerPID as String] as? pid_t) == getpid(),
               let dict = info[kCGWindowBounds as String] as? NSDictionary,
               let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
               bounds.contains(top) {
                return nil
            }
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  let number = info[kCGWindowNumber as String] as? Int,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict as CFDictionary),
                  bounds.contains(top)
            else { continue }
            return (number, bounds)
        }
        return nil
    }

    private static func bounds(ofWindow number: Int) -> CGRect? {
        let list = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(number)) as? [[String: Any]] ?? []
        guard let dict = list.first?[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: dict as CFDictionary)
    }

    static func topLeft(_ point: NSPoint) -> CGPoint {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGPoint(x: point.x, y: height - point.y)
    }

    /// A global top-left rect in Cocoa coordinates.
    static func cocoa(_ rect: CGRect) -> NSRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return NSRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    /// A Cocoa rect as global top-left x, y, w, h (for the `shot` hook).
    static func topLeftRect(_ rect: NSRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: Actions

    /// Copy: ⌘C in the app, which keeps formatting and goes into clipboard
    /// history like any copy. If the app doesn't copy, the plain text.
    func copy(_ selection: TextSelection) {
        let pasteboard = NSPasteboard.general
        let before = pasteboard.changeCount
        SelectionReader.postCommand(kVK_ANSI_C)
        Task { @MainActor in
            for _ in 0..<20 where pasteboard.changeCount == before {
                try? await Task.sleep(nanoseconds: 15_000_000)
            }
            if pasteboard.changeCount == before {
                pasteboard.clearContents()
                pasteboard.setString(selection.text, forType: .string)
            }
        }
    }

    func copyTranslation(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        bar.hide()
        HUD.shared.show("Copied translation", duration: 1.2)
    }

    // MARK: Debug

    /// For the `select` debug hook: read now, with or without ⌘C.
    func debugRead(force: Bool) async -> TextSelection? {
        guard let app = NSWorkspace.shared.frontmostApplication else { return nil }
        return await read(app, force: force)
    }

    func debugShow(_ text: String, at point: NSPoint) {
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        bar.show(TextSelection(text: text, rect: nil, app: app), near: point)
    }

    func debugTranslate() { bar.translate() }

    var debugBarFrame: NSRect? { bar.visibleFrame }
}
