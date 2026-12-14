import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Core Graphics calls this before and after every change to the displays
/// (plugged in, taken away, asleep, rearranged, another resolution).
private func displaysReconfigured(_ display: CGDirectDisplayID, _ flags: CGDisplayChangeSummaryFlags,
                                  _ info: UnsafeMutableRawPointer?) {
    let begins = flags.contains(.beginConfigurationFlag)
    DispatchQueue.main.async {
        MainActor.assumeIsolated { WindowLayouts.shared.displaysChanging(begins: begins) }
    }
}

/// One window in an arrangement: whose it is, and where it was.
struct SavedWindow: Codable, Equatable {
    var bundleID: String
    var app: String
    var title: String
    /// The very window, while its app stays open (window numbers don't
    /// outlive the app).
    var pid: Int32
    var windowID: UInt32
    /// Top-left coordinates over all displays.
    var frame: CGRect
    /// The display it was on, and its frame as shares of that display, so
    /// it lands right when the displays are arranged another way.
    var display: String
    var unit: CGRect
}

/// An arrangement saved by hand, with a name.
struct WindowLayout: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    /// The screens it was saved on (ScreenSpace.setup), and how many.
    var setup: String
    var screens: Int
    var saved: Date
    var windows: [SavedWindow]

    var apps: Int { Set(windows.map(\.bundleID)).count }

    /// "9 windows · 2 screens"
    var detail: String {
        let count = windows.count == 1 ? "1 window" : "\(windows.count) windows"
        return screens > 1 ? "\(count) · \(screens) screens" : count
    }
}

/// Arrangements of windows, in two ways.
///
/// **Layouts** are saved by hand: every window that shows, by app and
/// title, with where it is. Restoring one moves the open windows back and
/// opens the apps that aren't running. ⌃⌥1 to ⌃⌥9 restore the first nine.
///
/// **Per set of screens**, by itself: while it is on, Eddeh notes where
/// the windows are every few seconds, under the set of displays connected
/// then. When a display is plugged in or taken away (or drops off in
/// sleep) macOS piles the windows onto what is left; a few seconds later
/// Eddeh puts each window back where it was the last time this same set
/// of screens was in use. So the desk's arrangement comes back with the
/// monitor, and the laptop's own with the laptop alone.
///
/// Only windows on the Spaces that show are seen and moved: Accessibility
/// doesn't list the others. Full-screen and minimized windows are left.
@MainActor
final class WindowLayouts: ObservableObject {
    static let shared = WindowLayouts()

    /// Set by the app delegate before `start()`.
    var hotkeys: HotkeyCenter?

    @Published private(set) var layouts: [WindowLayout] = []

    @Published var autoOn: Bool {
        didSet {
            defaults.set(autoOn, forKey: Self.autoKey)
            updateTimer()
        }
    }

    private static let autoKey = "WindowsAutoRestore"
    /// How often the windows' places are noted.
    private static let every: TimeInterval = 4
    /// After the displays change, how long macOS and the apps get to
    /// finish moving things themselves before Eddeh does.
    private static let settleDelay: UInt64 = 2_500_000_000

    private let defaults = UserDefaults.standard
    private var started = false
    private var registered: [UInt32] = []

    // Per set of screens.
    private var auto: [String: [SavedWindow]] = [:]
    private var pending: (setup: String, windows: [SavedWindow])?
    private var reconfiguring = false
    private var lastSetup = ""
    /// Another set of screens was seen since the displays began to change,
    /// even if the old set is back by the time they are quiet.
    private var sawOtherSetup = false
    private var timer: Timer?
    private var settling: Task<Void, Never>?
    private var autoWritten = Date.distantPast
    private var autoDirty = false
    private(set) var lastAuto = ""

    private static var defaultFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Eddeh/Windows", isDirectory: true)
    }

    private(set) var folder = WindowLayouts.defaultFolder

    private init() {
        autoOn = defaults.object(forKey: Self.autoKey) as? Bool ?? true
    }

    /// Reads what was saved, registers the layouts' keys and starts
    /// watching the displays. Once, at launch.
    func start() {
        guard !started else { return }
        started = true
        load()
        lastSetup = ScreenSpace.setup
        updateHotkeys()
        updateTimer()
        CGDisplayRegisterReconfigurationCallback(displaysReconfigured, nil)
        NotificationCenter.default.addObserver(
            forName: NSApplication.willTerminateNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.writeAuto(force: true) }
        }
    }

    // MARK: Store

    /// For tests and pictures: keep everything in another folder (nil is
    /// the real one). What was noted per set of screens starts empty.
    func useFolder(_ url: URL?) {
        writeAuto(force: true)
        folder = url ?? Self.defaultFolder
        auto = [:]
        pending = nil
        load()
        updateHotkeys()
    }

    private var layoutsURL: URL { folder.appendingPathComponent("layouts.json") }
    private var autoURL: URL { folder.appendingPathComponent("screens.json") }

    private func load() {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        layouts = (try? Data(contentsOf: layoutsURL)).flatMap { try? decoder.decode([WindowLayout].self, from: $0) } ?? []
        auto = (try? Data(contentsOf: autoURL)).flatMap { try? decoder.decode([String: [SavedWindow]].self, from: $0) } ?? [:]
    }

    private func write<T: Encodable>(_ value: T, to url: URL) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(value) else { return }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    private func writeAuto(force: Bool = false) {
        guard autoDirty, force || Date().timeIntervalSince(autoWritten) >= 60 else { return }
        autoDirty = false
        autoWritten = Date()
        write(auto, to: autoURL)
    }

    // MARK: What is on screen

    /// The windows that show now, front to back: apps with a Dock icon
    /// only, and nothing too small to be a real window. From the window
    /// server's list, so no app is asked anything; `askTitles` also reads
    /// each window's title through Accessibility, for when Eddeh has no
    /// Screen Recording (the list has no titles then).
    static func capture(askTitles: Bool) -> [SavedWindow] {
        let bounds = ScreenSpace.displayBounds
        var apps: [pid_t: NSRunningApplication?] = [:]
        var titles: [pid_t: [CGWindowID: String]] = [:]
        var windows: [SavedWindow] = []
        for entry in WindowList.onScreen() where entry.bounds.width >= 120 && entry.bounds.height >= 80 {
            if apps[entry.pid] == nil { apps[entry.pid] = .some(NSRunningApplication(processIdentifier: entry.pid)) }
            guard let app = apps[entry.pid] ?? nil, app.activationPolicy == .regular,
                  let bundleID = app.bundleIdentifier else { continue }
            var title = entry.title
            if title.isEmpty, askTitles, AXIsProcessTrusted() {
                if titles[entry.pid] == nil {
                    var found: [CGWindowID: String] = [:]
                    for window in AXWindow.all(of: entry.pid) {
                        if let id = window.id { found[id] = window.title }
                    }
                    titles[entry.pid] = found
                }
                title = titles[entry.pid]?[entry.id] ?? ""
            }
            // The display most of it is on.
            var display = ""
            var displayBounds = CGRect.zero
            var most: CGFloat = 0
            for (uuid, rect) in bounds {
                let overlap = rect.intersection(entry.bounds)
                let area = overlap.isNull ? 0 : overlap.width * overlap.height
                if area > most {
                    most = area
                    display = uuid
                    displayBounds = rect
                }
            }
            guard most > 0, displayBounds.width > 0, displayBounds.height > 0 else { continue }
            let unit = CGRect(x: (entry.bounds.minX - displayBounds.minX) / displayBounds.width,
                              y: (entry.bounds.minY - displayBounds.minY) / displayBounds.height,
                              width: entry.bounds.width / displayBounds.width,
                              height: entry.bounds.height / displayBounds.height)
            windows.append(SavedWindow(bundleID: bundleID, app: app.localizedName ?? bundleID, title: title,
                                       pid: entry.pid, windowID: entry.id, frame: entry.bounds,
                                       display: display, unit: unit))
        }
        return windows
    }

    /// Where a saved window goes now: the same share of its display, where
    /// that display is today. A display that isn't connected: the same
    /// share of the main one.
    static func target(for saved: SavedWindow, displays: [String: CGRect]) -> CGRect {
        let bounds = displays[saved.display] ?? CGDisplayBounds(CGMainDisplayID())
        let left = (bounds.minX + saved.unit.minX * bounds.width).rounded()
        let top = (bounds.minY + saved.unit.minY * bounds.height).rounded()
        return CGRect(x: left, y: top, width: (saved.unit.width * bounds.width).rounded(),
                      height: (saved.unit.height * bounds.height).rounded())
    }

    // MARK: Putting windows back

    /// Moves the open windows to where `saved` has them. A saved window
    /// finds its window by number (the very same one), else by title;
    /// `loose` also pairs what is left in order, front to back, which is
    /// right for a layout and wrong for the automatic way (a window opened
    /// since would take a closed one's place).
    @discardableResult
    func apply(_ saved: [SavedWindow], loose: Bool) -> (moved: Int, matched: Int) {
        guard AXIsProcessTrusted() else { return (0, 0) }
        let displays = ScreenSpace.displayBounds
        var moved = 0, matched = 0
        for (bundleID, wanted) in Dictionary(grouping: saved, by: \.bundleID) {
            var open: [(window: AXWindow, id: CGWindowID?, title: String)] = []
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
                for window in AXWindow.all(of: app.processIdentifier)
                where window.isOrdinary && !window.isMinimized && !window.isFullScreen {
                    open.append((window, window.id, window.title))
                }
            }
            guard !open.isEmpty else { continue }
            var pairs: [(SavedWindow, AXWindow)] = []
            var left: [SavedWindow] = []
            for want in wanted {
                if let index = open.firstIndex(where: { $0.id != nil && $0.id == want.windowID && $0.window.pid == want.pid }) {
                    pairs.append((want, open.remove(at: index).window))
                } else {
                    left.append(want)
                }
            }
            var unnamed: [SavedWindow] = []
            for want in left {
                if !want.title.isEmpty, let index = open.firstIndex(where: { $0.title == want.title }) {
                    pairs.append((want, open.remove(at: index).window))
                } else {
                    unnamed.append(want)
                }
            }
            if loose {
                for want in unnamed where !open.isEmpty {
                    pairs.append((want, open.removeFirst().window))
                }
            }
            for (want, window) in pairs {
                matched += 1
                let target = Self.target(for: want, displays: displays)
                if let frame = window.frame, near(frame, target) { continue }
                window.setFrame(target)
                moved += 1
            }
        }
        return (moved, matched)
    }

    // MARK: Layouts

    private func allowed() -> Bool {
        if AXIsProcessTrusted() { return true }
        Permissions.shared.need([.accessibility], reason: "Eddeh needs your OK to move windows for you.")
        return false
    }

    private func nextName() -> String {
        var number = layouts.count + 1
        while layouts.contains(where: { $0.name == "Layout \(number)" }) { number += 1 }
        return "Layout \(number)"
    }

    private func snapshot(named name: String) -> WindowLayout {
        WindowLayout(name: name, setup: ScreenSpace.setup, screens: ScreenSpace.displays.count, saved: Date(),
                     windows: Self.capture(askTitles: true))
    }

    private func layoutsChanged() {
        write(layouts, to: layoutsURL)
        updateHotkeys()
    }

    /// Saves the windows as they are now as a new layout. From the panel
    /// nothing is announced: the new row is the answer, and a confirmation
    /// would sit on top of the open panel.
    @discardableResult
    func saveCurrent(named name: String? = nil, announce: Bool = true) -> WindowLayout? {
        let layout = snapshot(named: name ?? nextName())
        guard !layout.windows.isEmpty else {
            if announce {
                HUD.shared.show("No windows to save", symbol: "macwindow", duration: 2)
            } else {
                NSSound.beep()
            }
            return nil
        }
        layouts.append(layout)
        layoutsChanged()
        DebugHooks.note("windows: saved \(layout.name), \(layout.windows.count) windows of \(layout.apps) apps")
        if announce { HUD.shared.show("\(layout.name) saved · \(layout.detail)", symbol: "rectangle.3.group") }
        return layout
    }

    /// The layout takes the windows as they are now, and keeps its name
    /// and its key.
    func update(_ layout: WindowLayout, announce: Bool = true) {
        guard let index = layouts.firstIndex(where: { $0.id == layout.id }) else { return }
        var fresh = snapshot(named: layout.name)
        guard !fresh.windows.isEmpty else {
            NSSound.beep()
            return
        }
        fresh.id = layout.id
        layouts[index] = fresh
        layoutsChanged()
        DebugHooks.note("windows: updated \(fresh.name), \(fresh.windows.count) windows of \(fresh.apps) apps")
        if announce { HUD.shared.show("\(fresh.name) updated · \(fresh.detail)", symbol: "rectangle.3.group") }
    }

    func rename(_ layout: WindowLayout, to name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = layouts.firstIndex(where: { $0.id == layout.id }) else { return }
        layouts[index].name = name
        layoutsChanged()
    }

    func delete(_ layout: WindowLayout) {
        layouts.removeAll { $0.id == layout.id }
        layoutsChanged()
    }

    /// Puts the open windows where the layout has them, and opens the
    /// layout's apps that aren't running: their windows are placed as
    /// they come up, for a quarter of a minute.
    func restore(_ layout: WindowLayout) {
        guard allowed() else { return }
        let first = apply(layout.windows, loose: true)
        let missing = Set(layout.windows.map(\.bundleID)).filter {
            NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }
        var opened = 0
        for bundleID in missing {
            guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { continue }
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = false
            NSWorkspace.shared.openApplication(at: url, configuration: configuration, completionHandler: nil)
            opened += 1
        }
        DebugHooks.note("windows: restored \(layout.name): \(first.matched) of \(layout.windows.count) found, \(first.moved) moved, \(opened) apps opened")
        HUD.shared.show("\(layout.name) restored", symbol: "rectangle.3.group")
        guard opened > 0 else { return }
        let late = layout.windows.filter { missing.contains($0.bundleID) }
        Task { @MainActor in
            for _ in 0..<20 {
                try? await Task.sleep(nanoseconds: 750_000_000)
                self.apply(late, loose: true)
            }
        }
    }

    // MARK: Keys

    private static let digits = [kVK_ANSI_1, kVK_ANSI_2, kVK_ANSI_3, kVK_ANSI_4, kVK_ANSI_5,
                                 kVK_ANSI_6, kVK_ANSI_7, kVK_ANSI_8, kVK_ANSI_9]

    /// "⌃⌥3" for the third layout; none from the tenth on.
    static func keyName(at index: Int) -> String? {
        index < digits.count ? "⌃⌥\(index + 1)" : nil
    }

    /// ⌃⌥1 to ⌃⌥9, one per layout there is: a digit without a layout
    /// stays free for other apps.
    private func updateHotkeys() {
        guard let hotkeys, started else { return }
        registered.forEach { hotkeys.unregister($0) }
        registered = []
        for (index, layout) in layouts.prefix(Self.digits.count).enumerated() {
            let id = layout.id
            let key = hotkeys.register(keyCode: UInt32(Self.digits[index]), modifiers: Hotkey.modifiers) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, let layout = self.layouts.first(where: { $0.id == id }) else { return }
                    self.restore(layout)
                }
            }
            if let key { registered.append(key) }
        }
    }

    // MARK: Per set of screens

    private func updateTimer() {
        timer?.invalidate()
        timer = nil
        pending = nil
        guard autoOn, started else { return }
        let timer = Timer(timeInterval: Self.every, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.note() }
        }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    /// Notes where the windows are, under the screens connected now. What
    /// was noted counts only once the next look finds the same screens
    /// still there: a look taken while a display is going away may already
    /// show the windows where macOS threw them.
    private func note() {
        guard !reconfiguring else { return }
        let setup = ScreenSpace.setup
        guard !setup.isEmpty else { return }
        if let pending, pending.setup == setup, !pending.windows.isEmpty, auto[setup] != pending.windows {
            auto[setup] = pending.windows
            autoDirty = true
        }
        pending = (setup, Self.capture(askTitles: false))
        writeAuto()
    }

    /// A display is about to change (`begins`) or has changed. The last
    /// look may be half way: dropped. Displays come and go in bursts (a
    /// dock, waking from sleep), so Eddeh waits until they are quiet.
    fileprivate func displaysChanging(begins: Bool) {
        if begins {
            reconfiguring = true
            pending = nil
        } else if ScreenSpace.setup != lastSetup {
            sawOtherSetup = true
        }
        settling?.cancel()
        settling = Task { @MainActor in
            try? await Task.sleep(nanoseconds: Self.settleDelay)
            guard !Task.isCancelled else { return }
            await self.displaysSettled()
        }
    }

    private func displaysSettled() async {
        reconfiguring = false
        pending = nil
        let setup = ScreenSpace.setup
        // A screen that went and came straight back counts too: macOS has
        // moved the windows meanwhile and doesn't always bring them back.
        let changed = setup != lastSetup || sawOtherSetup
        sawOtherSetup = false
        guard !setup.isEmpty, changed else { return }
        lastSetup = setup
        let count = ScreenSpace.displays.count
        guard autoOn, let saved = auto[setup], !saved.isEmpty else {
            lastAuto = "screens changed to \(count), nothing noted for them yet"
            DebugHooks.note("windows: \(lastAuto)")
            return
        }
        let first = apply(saved, loose: false)
        // Apps and macOS may still be shuffling: once more.
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        guard ScreenSpace.setup == setup else { return }
        let second = apply(saved, loose: false)
        let moved = first.moved + second.moved
        lastAuto = "screens changed to \(count): \(first.matched) of \(saved.count) windows found, \(first.moved) moved, then \(second.moved)"
        DebugHooks.note("windows: \(lastAuto)")
        if moved > 0 {
            HUD.shared.show("Windows back in place", symbol: "macwindow.on.rectangle")
        }
    }

    // MARK: For the debug hooks

    /// `windows note`: as two looks in a row with the same screens, so
    /// what shows now is what this set of screens goes back to.
    func debugNoteNow() {
        let setup = ScreenSpace.setup
        guard !setup.isEmpty else { return }
        auto[setup] = Self.capture(askTitles: false)
        autoDirty = true
        pending = nil
        DebugHooks.note("windows: noted \(auto[setup]?.count ?? 0) windows for \(ScreenSpace.displays.count) screens")
    }

    /// `windows back`: what a change to this set of screens would do.
    func debugPutBack() {
        guard let saved = auto[ScreenSpace.setup] else {
            DebugHooks.note("windows: nothing noted for these screens")
            return
        }
        let result = apply(saved, loose: false)
        DebugHooks.note("windows: put back, \(result.matched) of \(saved.count) found, \(result.moved) moved")
    }

    /// Counts only: no app names or titles.
    var debugState: [String: Any] {
        [
            "autoOn": autoOn, "screens": ScreenSpace.displays.count, "setupsNoted": auto.count,
            "notedForThese": auto[ScreenSpace.setup]?.count ?? 0, "pending": pending?.windows.count ?? 0,
            "reconfiguring": reconfiguring, "lastAuto": lastAuto, "keysRegistered": registered.count,
            "folder": folder.path,
            "layouts": layouts.map { ["name": $0.name, "windows": $0.windows.count, "apps": $0.apps, "screens": $0.screens] as [String: Any] },
        ]
    }
}
