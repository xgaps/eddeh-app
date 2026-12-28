import AppKit
import Combine

/// One icon another app put in the menu bar. Each is a small window owned by
/// that app, so it can be listed and captured by window ID.
struct MenuBarApp: Identifiable, Equatable {
    /// Stable across launches: bundle ID plus the item's index for that app.
    let id: String
    let windowID: CGWindowID
    let pid: pid_t
    let name: String
    /// In CoreGraphics coordinates (y from the top of the main display).
    let frame: CGRect
    /// Control Center and the clock: macOS keeps them at the right edge.
    let isLocked: Bool
    let isSystem: Bool
}

/// Where the person wants an icon: in the menu bar, as a copy in Eddeh, or
/// hidden with no copy.
enum MenuBarPlacement: String, CaseIterable {
    case bar, eddeh, hidden

    var label: String {
        switch self {
        case .bar: return "Bar"
        case .eddeh: return "Eddeh"
        case .hidden: return "Hide"
        }
    }
}

/// The icons Tidy menu bar hides, with live pictures of them and a note of
/// which ones changed.
///
/// The approach follows Ice and Thaw (both GPL-3): list status windows with
/// CGWindowListCopyWindowInfo and capture them by window ID with
/// CGWindowListCreateImageFromArray, which draws windows pushed off the
/// screen, so hidden icons never have to be shown. It needs Screen Recording.
/// No code is copied from them. macOS 26 drops that function; Thaw uses
/// SkyLight's private SLWindowListCreateImageFromArray there.
@MainActor
final class MenuBarApps: ObservableObject {
    /// Hidden icons shown as copies, left to right.
    @Published private(set) var items: [MenuBarApp] = []
    /// Every icon of another app on the divider's row, left to right.
    @Published private(set) var allItems: [MenuBarApp] = []
    /// Icons put in Hidden: left of the divider, with no copy.
    @Published private(set) var hiddenIDs: Set<String>
    /// An icon is being moved across the divider.
    @Published private(set) var movingID: String?
    /// An icon brought out alone for a click. It still counts as hidden.
    private(set) var tempShownID: String?
    @Published private(set) var images: [String: NSImage] = [:]
    /// Icons whose picture changed since they were last looked at.
    @Published private(set) var changed: Set<String> = []
    @Published private(set) var canCapture = CGPreflightScreenCaptureAccess()
    /// Per-icon alert choices the person made; others follow the default.
    @Published private(set) var alertChoice: [String: Bool]

    private let tidy: MenuBarTidy
    private var lastPixels: [String: Data] = [:]
    /// Each icon's last picture, pixel for pixel (`bytes(of:)`).
    private var lastBytes: [String: Data] = [:]
    private var lastWindowID: [String: CGWindowID] = [:]
    /// What a capture depends on besides the icon itself: menu bar height,
    /// pixel scale and light or dark menu bar. Captures taken in different
    /// contexts aren't compared.
    private var lastContext: [String: String] = [:]
    /// Captures still to skip after a context change, while icons redraw.
    private var settling: [String: Int] = [:]
    /// Whether each of the last few captures changed, newest last.
    private var recentChanges: [String: [Bool]] = [:]
    private var timer: Timer?
    private var visibleCount = 0
    /// The placement panel is open, so visible icons are captured too.
    private var panelOpen = false
    private var cancellables: Set<AnyCancellable> = []

    private static let alertsKey = "MenuBarAppAlerts"
    private static let hiddenKey = "MenuBarAppsHidden"
    private static let fastInterval: TimeInterval = 1
    private static let slowInterval: TimeInterval = 4
    private static let historyLength = 10
    /// Changed in this many of the last 10 captures: a timer or a graph.
    private static let busyThreshold = 6

    init(tidy: MenuBarTidy) {
        self.tidy = tidy
        alertChoice = UserDefaults.standard.dictionary(forKey: Self.alertsKey) as? [String: Bool] ?? [:]
        hiddenIDs = Set(UserDefaults.standard.stringArray(forKey: Self.hiddenKey) ?? [])
        tidy.objectWillChange
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                // Let the divider settle before listing.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { self?.refresh() }
            }
            .store(in: &cancellables)
        schedule()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [weak self] in self?.refresh() }
    }

    var hasAlert: Bool { !changed.isEmpty }

    // MARK: Visibility

    /// The Eddeh bar or the popover is showing copies: refresh every second.
    func setVisible(_ visible: Bool) {
        visibleCount = max(0, visibleCount + (visible ? 1 : -1))
        schedule()
        if visible { refresh() }
    }

    func setPanelOpen(_ open: Bool) {
        panelOpen = open
        setVisible(open)
    }

    private func schedule() {
        timer?.invalidate()
        let interval = visibleCount > 0 ? Self.fastInterval : Self.slowInterval
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    // MARK: Alerts

    func alertsOn(_ item: MenuBarApp) -> Bool {
        alertChoice[item.id] ?? !isBusy(item)
    }

    /// Changes all the time (a timer, a CPU graph), so alerts are off by default.
    func isBusy(_ item: MenuBarApp) -> Bool {
        (recentChanges[item.id] ?? []).filter { $0 }.count >= Self.busyThreshold
    }

    func setAlerts(_ on: Bool, for item: MenuBarApp) {
        alertChoice[item.id] = on
        UserDefaults.standard.set(alertChoice, forKey: Self.alertsKey)
        if !on { changed.remove(item.id) }
    }

    func markSeen(_ item: MenuBarApp) { changed.remove(item.id) }
    func markAllSeen() { changed.removeAll() }

    /// Allow was clicked. macOS only applies Screen Recording after a relaunch,
    /// so the card offers Reopen instead of Allow from then on.
    @Published private(set) var askedForScreenRecording = false

    func requestScreenRecording() {
        askedForScreenRecording = true
        Permissions.shared.request(.screenRecording, resume: false)
        canCapture = CGPreflightScreenCaptureAccess()
    }

    /// Opens a fresh copy of Eddeh and quits this one.
    static func relaunch() {
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: config) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    // MARK: Listing and capture

    func refresh() {
        let divider = tidy.dividerWindowFrame
        let all = Self.statusItems(onRowOf: divider)
        if all != allItems { allItems = all }
        let left = all.filter { isLeftOfDivider($0, divider) }
        let found = tidy.isOn ? left.filter { !hiddenIDs.contains($0.id) } : []
        if found != items { items = found }
        // A @Published value tells every view watching it on each assignment,
        // even of the same value: assign only what changed (2026-12-28).
        let can = CGPreflightScreenCaptureAccess()
        if can != canCapture { canCapture = can }
        guard canCapture else { return }
        let toCapture = panelOpen ? all : found
        let ids = Set(toCapture.map(\.id))
        for (item, cg) in Self.images(of: toCapture) { record(cg, for: item) }
        // Forget icons that left.
        if images.keys.contains(where: { !ids.contains($0) }) {
            images = images.filter { ids.contains($0.key) }
            lastBytes = lastBytes.filter { ids.contains($0.key) }
        }
        let stillHere = changed.intersection(Set(found.map(\.id)))
        if stillHere != changed { changed = stillHere }
    }

    // MARK: Placement

    func placement(of item: MenuBarApp) -> MenuBarPlacement {
        guard isLeftOfDivider(item, tidy.dividerWindowFrame) else { return .bar }
        return hiddenIDs.contains(item.id) ? .hidden : .eddeh
    }

    func beginTempShow(_ item: MenuBarApp) { tempShownID = item.id }
    func endTempShow() {
        tempShownID = nil
        refresh()
    }

    private func isLeftOfDivider(_ item: MenuBarApp, _ divider: CGRect?) -> Bool {
        if item.id == tempShownID { return true }
        guard let divider else { return false }
        return item.frame.maxX <= divider.minX + 1
    }

    /// Moves the icon across the divider if needed (⌘-drag, Accessibility),
    /// then records whether it gets a copy.
    func setPlacement(_ placement: MenuBarPlacement, for item: MenuBarApp) async {
        guard !item.isLocked, movingID == nil else { return }
        // Out for a minute and now placed by hand: the minute no longer applies.
        if item.id == tempShownID { ClickThrough.forget(apps: self) }
        let wantsLeft = placement != .bar
        if wantsLeft != isLeftOfDivider(item, tidy.dividerWindowFrame) {
            movingID = item.id
            let moved = await IconMover.move(item, leftOfDivider: wantsLeft, tidy: tidy)
            movingID = nil
            guard moved else {
                HUD.shared.show("Couldn't move \(item.name). Try Arrange.", symbol: "exclamationmark.triangle.fill", duration: 3)
                refresh()
                return
            }
        }
        if placement == .hidden { hiddenIDs.insert(item.id) } else { hiddenIDs.remove(item.id) }
        UserDefaults.standard.set(Array(hiddenIDs), forKey: Self.hiddenKey)
        // Something now sits left of the divider: hide it.
        if wantsLeft && !tidy.isOn { tidy.setOn(true) }
        refresh()
    }

    /// Pictures of the icons' windows, wherever they are, without showing them.
    ///
    /// Like Ice (github.com/jordanbaird/Ice, MenuBarItemImageCache), this asks
    /// CGWindowListCreateImageFromArray for one composite of all the windows
    /// and crops it. Unlike CGWindowListCreateImage with .optionIncludingWindow,
    /// which returned nil for icons pushed off the screen on macOS 14.6, it
    /// draws windows outside every display. ScreenCaptureKit can't do that.
    /// If the composite comes back the wrong size, each window is asked alone.
    static func images(of items: [MenuBarApp]) -> [(MenuBarApp, CGImage)] {
        guard !items.isEmpty else { return [] }
        let union = items.reduce(CGRect.null) { $0.union($1.frame) }
        if let composite = windowImage(items.map(\.windowID)), union.width > 0 {
            let scale = CGFloat(composite.width) / union.width
            if scale >= 1, abs(CGFloat(composite.height) - union.height * scale) < 2 {
                return items.compactMap { item in
                    let crop = CGRect(
                        x: ((item.frame.minX - union.minX) * scale).rounded(),
                        y: ((item.frame.minY - union.minY) * scale).rounded(),
                        width: (item.frame.width * scale).rounded(),
                        height: (item.frame.height * scale).rounded())
                    return composite.cropping(to: crop).map { (item, $0) }
                }
            }
        }
        return items.compactMap { item in windowImage([item.windowID]).map { (item, $0) } }
    }

    /// Deprecated in macOS 14 and gone in macOS 26 (Thaw uses SkyLight's private
    /// twin there), but it builds without warnings for a macOS 13 target.
    private static func windowImage(_ ids: [CGWindowID]) -> CGImage? {
        let pointers = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        let array = pointers.withUnsafeBufferPointer { buffer in
            CFArrayCreate(kCFAllocatorDefault,
                          UnsafeMutablePointer(mutating: buffer.baseAddress), ids.count, nil)
        }
        guard let array else { return nil }
        return CGImage(windowListFromArrayScreenBounds: .null, windowArray: array,
                       imageOption: [.boundsIgnoreFraming, .bestResolution])
    }

    private func record(_ cg: CGImage, for item: MenuBarApp) {
        let pixels = Self.shape(of: cg)
        let previous = lastPixels[item.id]
        lastPixels[item.id] = pixels
        // A new picture only when the icon looks different, so views showing
        // the copies redraw only then.
        let bytes = Self.bytes(of: cg)
        if bytes == nil || bytes != lastBytes[item.id] || images[item.id] == nil {
            lastBytes[item.id] = bytes
            images[item.id] = NSImage(cgImage: cg, size: item.frame.size)
        }

        let sameWindow = lastWindowID[item.id] == item.windowID
        lastWindowID[item.id] = item.windowID
        // The menu bar moved to a display with another height or scale, or
        // turned light or dark: every icon redraws, so start over from here.
        let scale = item.frame.width > 0 ? Double(cg.width) / Double(item.frame.width) : 0
        let context = "\(Int(item.frame.height.rounded()))@\(String(format: "%.1f", scale))/\(tidy.menuBarAppearance)"
        if let old = lastContext[item.id], old != context {
            settling[item.id] = 2
            DebugHooks.note("changes: \(item.id) context \(old) -> \(context), baseline reset")
        }
        lastContext[item.id] = context
        if let left = settling[item.id], left > 0 {
            settling[item.id] = left - 1
            return
        }
        // A moved icon gets a new window, and an icon under a drag or click
        // is highlighted: neither is a change worth a dot.
        guard let previous, let pixels, sameWindow, !tidy.isHeld, item.id != tempShownID else { return }
        let didChange = Self.differ(previous, pixels)
        var history = recentChanges[item.id] ?? []
        history.append(didChange)
        recentChanges[item.id] = Array(history.suffix(Self.historyLength))
        // Only nudge for changes nobody is looking at.
        if didChange, visibleCount == 0, alertsOn(item) {
            if !changed.contains(item.id) {
                DebugHooks.note("changes: \(item.id) flagged, \(Self.describe(previous, pixels)), \(context), window \(item.windowID)")
            }
            changed.insert(item.id)
        }
    }

    /// Every pixel of the icon as drawn (RGBA), to tell whether its picture
    /// changed at all. A cropped image shares its parent's data, so it is
    /// drawn into its own small bitmap.
    private static func bytes(of image: CGImage) -> Data? {
        let width = image.width, height = image.height
        guard width > 0, height > 0, width * height <= 1 << 20,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let base = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return Data(bytes: base, count: width * height * 4)
    }

    /// The icon's shape: which pixels are drawn, from the alpha channel only.
    /// Exact pixels changed between captures of an unchanged icon (the menu
    /// bar dims and tints icons), which put false rings on every copy.
    private static func shape(of image: CGImage) -> Data? {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue)
        else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        guard let data = context.data else { return nil }
        let alpha = data.bindMemory(to: UInt8.self, capacity: width * height)
        var mask = [UInt8](repeating: 0, count: width * height)
        for i in 0..<(width * height) { mask[i] = alpha[i] > 64 ? 1 : 0 }
        // Keep the size, so a wider icon (longer text) counts as a change.
        withUnsafeBytes(of: UInt32(width)) { mask.append(contentsOf: $0) }
        withUnsafeBytes(of: UInt32(height)) { mask.append(contentsOf: $0) }
        return Data(mask)
    }

    /// For the debug log: sizes and how many pixels flipped.
    private static func describe(_ a: Data, _ b: Data) -> String {
        func size(_ d: Data) -> String {
            let tail = [UInt8](d.suffix(8))
            let w = tail[0..<4].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            let h = tail[4..<8].enumerated().reduce(0) { $0 | Int($1.element) << (8 * $1.offset) }
            return "\(w)x\(h)"
        }
        guard a.count == b.count, a.suffix(8) == b.suffix(8) else { return "size \(size(a)) -> \(size(b))" }
        let flipped = zip(a, b).reduce(0) { $0 + ($1.0 != $1.1 ? 1 : 0) }
        return "\(flipped) of \(a.count - 8) pixels flipped at \(size(b))"
    }

    /// Changed if the size differs or more than 1% of the pixels flipped.
    private static func differ(_ a: Data, _ b: Data) -> Bool {
        guard a.count == b.count, a.suffix(8) == b.suffix(8) else { return true }
        let flipped = zip(a, b).reduce(0) { $0 + ($1.0 != $1.1 ? 1 : 0) }
        return Double(flipped) > Double(a.count - 8) * 0.01
    }

    /// The names System Settings › Control Center uses for macOS's own menu
    /// bar items, instead of process names like "TextInputMenuAgent". nil
    /// for anything else, which then shows the app's name.
    static func systemName(bundleID: String, title: String) -> String? {
        switch bundleID {
        case "com.apple.controlcenter":
            let names = [
                "BentoBox": "Control Center", "Clock": "Clock", "Battery": "Battery",
                "WiFi": "Wi-Fi", "Bluetooth": "Bluetooth", "AirDrop": "AirDrop",
                "FocusModes": "Focus", "StageManager": "Stage Manager",
                "ScreenMirroring": "Screen Mirroring", "Display": "Display", "Sound": "Sound",
                "NowPlaying": "Now Playing", "KeyboardBrightness": "Keyboard Brightness",
                "AccessibilityShortcuts": "Accessibility Shortcuts", "Hearing": "Hearing",
                "UserSwitcher": "Fast User Switching", "AudioVideoModule": "Audio and Video",
                "MusicRecognition": "Music Recognition", "VPN": "VPN",
            ]
            return names[title] ?? "Control Center"
        case "com.apple.TextInputMenuAgent": return "Input Sources"
        case "com.apple.Spotlight": return "Spotlight"
        case "com.apple.Siri": return "Siri"
        case "com.apple.weather.menu": return "Weather"
        case "com.apple.menuextra.TimeMachine", "com.apple.TimeMachine": return "Time Machine"
        default: return nil
        }
    }

    /// Status windows of other apps on the divider's row, left to right.
    /// Window bounds need no permission. Includes windows pushed off screen.
    static func statusItems(onRowOf divider: CGRect?) -> [MenuBarApp] {
        guard let divider else { return [] }
        guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]
        else { return [] }
        let statusLevel = Int(CGWindowLevelForKey(.statusWindow))
        let ownPID = ProcessInfo.processInfo.processIdentifier
        var found: [(CGRect, CGWindowID, pid_t)] = []
        for info in list {
            guard (info[kCGWindowLayer as String] as? Int) == statusLevel,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t, pid != ownPID,
                  let number = info[kCGWindowNumber as String] as? CGWindowID,
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict),
                  bounds.width > 4, bounds.width < 400,
                  abs(bounds.minY - divider.minY) < 4
            else { continue }
            found.append((bounds, number, pid))
        }
        found.sort { $0.0.minX < $1.0.minX }
        // Window titles say which Control Center item is which ("Battery",
        // "BentoBox"). Readable with Screen Recording; empty without.
        let titles = (CGWindowListCopyWindowInfo(.optionAll, kCGNullWindowID) as? [[String: Any]] ?? [])
            .reduce(into: [CGWindowID: String]()) { map, info in
                if let id = info[kCGWindowNumber as String] as? CGWindowID, let title = info[kCGWindowName as String] as? String {
                    map[id] = title
                }
            }
        var perApp: [pid_t: Int] = [:]
        return found.map { bounds, number, pid in
            let app = NSRunningApplication(processIdentifier: pid)
            let index = perApp[pid, default: 0]
            perApp[pid] = index + 1
            let bundleID = app?.bundleIdentifier ?? ""
            let key = (app?.bundleIdentifier ?? app?.localizedName ?? "pid\(pid)") + "#\(index)"
            return MenuBarApp(
                id: key, windowID: number, pid: pid,
                name: Self.systemName(bundleID: bundleID, title: titles[number] ?? "")
                    ?? app?.localizedName ?? "App", frame: bounds,
                isLocked: bundleID == "com.apple.controlcenter",
                isSystem: bundleID.hasPrefix("com.apple."))
        }
    }
}
