import AppKit
import SwiftUI

/// Menu bar cleanup. One extra status item, a divider, sits left of the Eddeh
/// icon. Icons the person ⌘-drags left of it are hidden by stretching it to
/// 10,000 pt, which pushes them off the screen. No private APIs and no
/// Accessibility permission.
///
/// The Eddeh icon in the menu bar is an arrow: a click on it hides the icons
/// left of the divider or brings them back (`arrowClicked`). The divider
/// itself has no image and no width; it appears as a faint line only while
/// arranging (so the person sees where to drag) and while peeking at hidden
/// icons.
///
/// macOS puts new status items left of the others, so at first nothing sits
/// left of the divider. Turning tidy on then says how to arrange instead of
/// flipping a switch that changes nothing.
@MainActor
final class MenuBarTidy: NSObject, ObservableObject {
    /// Tidy is on: icons left of the divider stay hidden. Saved across launches.
    @Published private(set) var isOn: Bool
    /// Hidden icons show for a moment (⌥-click on the Eddeh icon, or ⌃⌥D).
    @Published private(set) var isPeeking = false
    /// The divider shows as a line so icons can be ⌘-dragged past it.
    @Published private(set) var isArranging = false

    private static let defaultsKey = "MenuBarTidyOn"
    private static let peekSeconds: UInt64 = 10
    private static let arrangeSeconds: UInt64 = 60
    /// Wide enough for the line, about the width of a narrow menu bar item.
    private static let lineLength: CGFloat = 13
    /// Zero width keeps the item, and its saved position, without a gap.
    private static let idleLength: CGFloat = 0
    private static let hiddenLength: CGFloat = 10_000
    static let arrangeHint = "⌘-drag icons left of the line to hide them"
    static let emptyHint = "Nothing to hide yet. Use Arrange first."

    private var divider: NSStatusItem?
    /// The Eddeh icon. Never hide while it sits left of the divider.
    private weak var mainItem: NSStatusItem?
    private var peekTask: Task<Void, Never>?
    private var arrangeTask: Task<Void, Never>?
    /// Briefly expanded at launch to count the icons left of the divider.
    private var checking = false
    /// Held open by click pass-through or a move.
    private(set) var isHeld = false

    override init() {
        isOn = UserDefaults.standard.bool(forKey: Self.defaultsKey)
        super.init()
        // An earlier version had an arrow item. Forget its saved position so
        // macOS doesn't keep a gap for it.
        for key in ["NSStatusItem Preferred Position EddehTidyArrow", "NSStatusItem Visible EddehTidyArrow"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }

    /// Call after the Eddeh icon exists, so the divider lands to its left.
    func install(mainItem: NSStatusItem) {
        self.mainItem = mainItem
        let divider = NSStatusBar.system.statusItem(withLength: Self.idleLength)
        divider.autosaveName = "EddehTidyDivider"
        if let button = divider.button {
            button.imagePosition = .imageOnly
            button.setAccessibilityLabel("Eddeh menu bar divider")
            button.toolTip = Self.arrangeHint
        }
        self.divider = divider
        // Start expanded, so the check below can see what sits left of the
        // divider once the menu bar has laid the items out.
        checking = true
        apply()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 400_000_000)
            self?.finishCheck(showHint: false)
        }
    }

    // MARK: Actions

    /// The popover switch: tidy on or off.
    func toggle() {
        if !isOn, let count = iconsLeftOfDivider(), count == 0 {
            HUD.shared.show(Self.emptyHint, symbol: "hand.draw", duration: 3.5)
            return
        }
        setOn(!isOn)
        HUD.shared.show(
            isOn ? "Menu bar tidied. Click the arrow to bring them back." : "All menu bar icons are back",
            symbol: isOn ? "menubar.rectangle" : "eye")
    }

    /// A click on the menu bar arrow: hide the icons left of the divider, or
    /// bring them back. No HUD: the arrow turning around is the answer.
    func arrowClicked() {
        if isOn && isPeeking {
            // Shown for a moment by "Show all": hide them again.
            endPeek()
        } else if isOn {
            setOn(false)
        } else if let count = iconsLeftOfDivider(), count == 0 {
            // Nothing sits left of the divider yet: show where to drag.
            if isArranging {
                HUD.shared.show(Self.arrangeHint, symbol: "hand.draw", duration: 4)
            } else {
                toggleArrange()
            }
        } else {
            setOn(true)
        }
    }

    /// Peek when tidy is on, else turn it on.
    func peekOrTurnOn() {
        if !isOn {
            toggle()
        } else if isPeeking {
            endPeek()
        } else {
            startPeek()
        }
    }

    /// The Arrange button: show the divider as a line for a minute.
    func toggleArrange() {
        if isArranging {
            endArrange()
            return
        }
        if isOn { setOn(false) }
        isArranging = true
        apply()
        HUD.shared.show(Self.arrangeHint, symbol: "hand.draw", duration: 4)
        arrangeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.arrangeSeconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.endArrange()
        }
    }

    func setOn(_ on: Bool) {
        isOn = on
        UserDefaults.standard.set(on, forKey: Self.defaultsKey)
        if on { endArrange() }
        endPeek()
    }

    /// "Show all" in the Eddeh bar: show hidden icons for a moment.
    func showHidden() {
        if isOn && !isPeeking { startPeek() }
    }

    /// Click pass-through and moving icons: keep hidden icons showing, with
    /// the line as a drop target, until released. Works with tidy off too.
    func holdRevealed(_ hold: Bool) {
        isHeld = hold
        apply()
    }

    /// The divider's window, a drop target for moving one icon.
    var dividerWindowID: CGWindowID? {
        guard let number = divider?.button?.window?.windowNumber, number > 0 else { return nil }
        return CGWindowID(number)
    }

    /// The divider's window in CoreGraphics coordinates (y from the top of the
    /// main display), to compare with CGWindowListCopyWindowInfo bounds.
    /// "dark" or "light": how the menu bar draws icons on the Eddeh mark's
    /// display.
    var menuBarAppearance: String {
        let appearance = mainItem?.button?.effectiveAppearance
        return appearance?.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? "dark" : "light"
    }

    var dividerWindowFrame: CGRect? {
        guard let frame = divider?.button?.window?.frame else { return nil }
        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        return CGRect(x: frame.minX, y: mainHeight - frame.maxY, width: frame.width, height: frame.height)
    }

    private func startPeek() {
        isPeeking = true
        apply()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard let self, self.isPeeking else { return }
            self.finishCheck(showHint: true)
        }
        peekTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: Self.peekSeconds * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.endPeek()
        }
    }

    private func endPeek() {
        peekTask?.cancel()
        peekTask = nil
        isPeeking = false
        apply()
    }

    private func endArrange() {
        arrangeTask?.cancel()
        arrangeTask = nil
        isArranging = false
        apply()
    }

    /// Tidy that hides nothing looks broken, so turn it off and say why.
    private func finishCheck(showHint: Bool) {
        checking = false
        if isOn, let count = iconsLeftOfDivider(), count == 0 {
            NSLog("Eddeh: nothing left of the tidy divider, turning tidy off")
            setOn(false)
            if showHint { HUD.shared.show(Self.emptyHint, symbol: "hand.draw", duration: 3.5) }
        } else {
            apply()
        }
    }

    // MARK: Divider

    private var collapsed: Bool { isOn && !isPeeking && !checking && !isArranging && !isHeld }

    private func apply() {
        guard let divider else { return }
        let showsLine = isArranging || isHeld || (isOn && isPeeking)
        if collapsed && orderIsSafe {
            divider.length = Self.hiddenLength
            divider.button?.image = nil
        } else if showsLine {
            divider.length = Self.lineLength
            divider.button?.image = Self.lineImage()
        } else {
            divider.length = Self.idleLength
            divider.button?.image = nil
        }
    }

    private func frame(_ item: NSStatusItem?) -> NSRect? {
        guard let frame = item?.button?.window?.frame, frame.width > 0 else { return nil }
        return frame
    }

    /// Stretching the divider pushes everything left of it away, so it must
    /// sit left of the Eddeh icon. Unknown frames count as safe, since that
    /// is how the items are created.
    private var orderIsSafe: Bool {
        guard let d = divider?.button?.window?.frame, let m = frame(mainItem) else { return true }
        return d.minX < m.minX
    }

    /// How many menu bar icons of other apps sit left of the divider on its
    /// display. Window bounds don't need Screen Recording. Nil if unknown.
    private func iconsLeftOfDivider() -> Int? {
        guard let window = divider?.button?.window, let screen = window.screen else { return nil }
        let d = window.frame
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]]
        else { return nil }
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        let pid = Int(ProcessInfo.processInfo.processIdentifier)
        // CoreGraphics measures y from the top of the main display; x matches AppKit.
        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let barTop = mainHeight - screen.frame.maxY
        return list.filter { info in
            guard (info[kCGWindowLayer as String] as? Int) == statusLevel,
                  (info[kCGWindowOwnerPID as String] as? Int) != pid,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict)
            else { return false }
            return bounds.maxX <= d.minX + 1 && bounds.minX >= screen.frame.minX
                && abs(bounds.minY - barTop) < 4 && bounds.width < 200
        }.count
    }

    /// A faint vertical line, like a native menu separator.
    private static func lineImage() -> NSImage {
        let image = NSImage(size: NSSize(width: 5, height: 16), flipped: false) { rect in
            NSColor.black.withAlphaComponent(0.4).setFill()
            NSBezierPath(roundedRect: NSRect(x: rect.midX - 0.5, y: 3, width: 1, height: 10), xRadius: 0.5, yRadius: 0.5).fill()
            return true
        }
        image.isTemplate = true
        return image
    }
}

/// The "Tidy menu bar" switch card on the popover home. Right-click for
/// Arrange and the Menu bar panel.
struct TidyModule: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var tidy: MenuBarTidy
    @EnvironmentObject private var apps: MenuBarApps

    private var detail: String {
        if tidy.isArranging { return "Arranging" }
        if tidy.isPeeking { return "Showing all" }
        guard tidy.isOn else { return "Off" }
        return apps.items.isEmpty ? "On" : "\(apps.items.count) hidden"
    }

    var body: some View {
        SwitchCard(tool: ToolCatalog.tidy, isOn: tidy.isOn, detail: detail) { tidy.toggle() }
            .contextMenu {
                Button(tidy.isArranging ? "Done arranging" : "Arrange…") { tidy.toggleArrange() }
                Button("Edit menu bar…") { model.go(.menuBar) }
            }
    }
}
