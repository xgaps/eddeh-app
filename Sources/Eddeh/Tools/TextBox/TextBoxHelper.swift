import AppKit
import Combine
import SwiftUI

/// Eddeh at text boxes (2026-12-23, Ahmed: "when the user focus on an input
/// text ... an Eddeh box that appears", then his picks on the prototype
/// https://claude.ai/artifact/38kaEHKiN6v8f7DyV8PTMx: the small icon, a
/// compact list). When the focus is in a text box in any app, a small Eddeh
/// icon sits at the box's right edge; a click on it opens a short list:
/// type with your voice, then the newest clipboard items sorted to fit the
/// box (emails first in an email box, links first in a website box,
/// pictures and files only where several lines go). A click pastes plain
/// text; "Keep formatting", or ⌥-click, keeps it for that paste. A password
/// box gets only a strong password, pasted and never left on the clipboard.
///
/// Both windows are non-activating panels that never become key, so the
/// app keeps the focus and the ⌘V Eddeh posts lands in its box. Needs
/// Accessibility ("Click and paste for you"), which Eddeh asks for already;
/// without it nothing shows.
@MainActor
final class TextBoxHelper: ObservableObject {
    static let shared = TextBoxHelper()

    @Published var isOn = UserDefaults.standard.object(forKey: "TextBoxHelperOn") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isOn, forKey: "TextBoxHelperOn")
            if isOn { start() } else { stop() }
        }
    }
    /// The box with the focus, while the icon shows.
    @Published private(set) var box: FocusedTextBox?
    /// Where the icon is, global top-left points.
    private var spot: CGRect?
    @Published private(set) var listOpen = false
    /// "Keep formatting" for the next paste.
    @Published var keepFormatting = false
    @Published private(set) var password = ""
    /// The copy button shows a check for a moment after a copy.
    @Published private(set) var passwordCopied = false
    private var copiedReset: Task<Void, Never>?

    var clips: ClipboardHistory?
    /// Opens Eddeh on the Password panel (set by AppModel).
    var openPasswordSettings: () -> Void = {}

    /// How many clipboard items the list shows.
    static let rows = 5
    static let iconSize: CGFloat = 22
    static let listWidth: CGFloat = 300
    private static let tick: TimeInterval = 0.25

    private var timer: Timer?
    private var reading = false
    private var iconPanel: PopoverPanel?
    private var listPanel: PopoverPanel?
    private var monitors: [Any] = []
    private var dictationWatch: AnyCancellable?
    /// Chromium and Electron apps already asked to show their pages to
    /// Accessibility (AXManualAccessibility), by pid.
    private var askedChromium: Set<pid_t> = []
    /// Apps where the icon never shows: terminals and code editors, whose
    /// whole window is a text area, and the person's own picks (right-click
    /// the icon, UserDefaults `TextBoxExcluded`).
    private var excluded: Set<String> {
        Self.neverIn.union(UserDefaults.standard.stringArray(forKey: "TextBoxExcluded") ?? [])
    }
    static let neverIn: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable", "com.mitchellh.ghostty",
        "net.kovidgoyal.kitty", "org.alacritty", "co.zeit.hyper", "com.github.wez.wezterm",
        "com.apple.dt.Xcode", "com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.vscodium",
        "com.todesktop.230313mzl4w4u92", "dev.zed.Zed", "com.sublimetext.4", "com.panic.Nova",
        "com.jetbrains.intellij", "com.jetbrains.pycharm", "com.jetbrains.WebStorm", "com.google.android.studio",
        "com.exafunction.windsurf", "com.barebones.bbedit",
    ]
    /// A text area taller than this is a document or an editor, not a box
    /// to fill in (Pages, Notes' body, a TextEdit window).
    static let tallestBox: CGFloat = 320

    private init() {}

    // MARK: Watching

    func start() {
        guard isOn, timer == nil, ToolCatalog.enabled.contains(where: { $0.id == .textBoxes }) else { return }
        timer = Timer.scheduledTimer(withTimeInterval: Self.tick, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.check() }
        }
        timer?.tolerance = 0.05
        // The icon shows a microphone while Eddeh listens.
        dictationWatch = Dictation.shared.$phase.sink { [weak self] _ in
            Task { @MainActor in self?.refreshIcon() }
        }
        DebugHooks.note("textbox: watching")
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        dictationWatch = nil
        hideAll()
        DebugHooks.note("textbox: off")
    }

    private func check() {
        guard !reading else { return }
        guard AXIsProcessTrusted(), let app = NSWorkspace.shared.frontmostApplication,
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier,
              !excluded.contains(app.bundleIdentifier ?? "") else {
            if box != nil { hideAll() }
            return
        }
        let pid = app.processIdentifier
        askChromium(app)
        reading = true
        let previous = box
        Task { @MainActor in
            let found = await Task.detached { TextBoxReader.read(pid: pid, previous: previous) }.value
            reading = false
            update(found)
        }
    }

    /// Chrome, Slack and other Chromium and Electron apps show their pages
    /// to Accessibility only once asked; without it the focus reads as "a
    /// web page" and no box is found. Asked once per running app and left
    /// on (Chrome builds its tree for it: watch its CPU).
    private func askChromium(_ app: NSRunningApplication) {
        let pid = app.processIdentifier
        guard !askedChromium.contains(pid), SelectionReader.isChromium(app) else { return }
        askedChromium.insert(pid)
        let element = AXUIElementCreateApplication(pid)
        let result = AXUIElementSetAttributeValue(element, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        DebugHooks.note("textbox: asked \(app.localizedName ?? "?") for its pages (\(result.rawValue))")
    }

    private func update(_ found: FocusedTextBox?) {
        guard timer != nil else { return }
        guard let found, found.frame.height <= Self.tallestBox else {
            if box != nil { hideAll() }
            return
        }
        if found.sameBox(as: box) {
            if found.frame != box?.frame {
                box = found
                findSpot(for: found)
                if listOpen { placeList() }
            }
            return
        }
        closeList()
        iconPanel?.orderOut(nil)
        box = found
        spot = nil
        password = ""
        keepFormatting = false
        findSpot(for: found)
        DebugHooks.note("textbox: \(found.kind.rawValue) box, \(found.role)\(found.subrole.isEmpty ? "" : "/" + found.subrole)"
            + " \(Int(found.frame.width))x\(Int(found.frame.height))")
    }

    /// Where the icon goes, asked of the app off the main thread; the icon
    /// shows once it has a place, so it never flashes over the box's own
    /// buttons first.
    private func findSpot(for found: FocusedTextBox) {
        let size = Self.iconSize
        Task { @MainActor in
            let place = await Task.detached { TextBoxReader.spot(for: found, size: size) }.value
            guard let box, found.sameBox(as: box), box.frame == found.frame else { return }
            let first = spot == nil
            spot = place
            if first || iconPanel?.isVisible != true { showIcon() } else { placeIcon() }
            if first {
                DebugHooks.note("textbox: icon at \(Int(place.minX - found.frame.minX)),\(Int(place.minY - found.frame.minY))"
                    + " from the box's top left")
            }
        }
    }

    private func hideAll() {
        closeList()
        iconPanel?.orderOut(nil)
        iconPanel = nil
        box = nil
        spot = nil
    }

    // MARK: The icon

    private func showIcon() {
        if iconPanel == nil {
            let view = TextBoxIcon(helper: self)
            let panel = PopoverPanel(content: NSHostingView(rootView: view), cornerRadius: 6)
            panel.allowsKey = false
            panel.level = .floating
            panel.animationBehavior = .none
            panel.hasShadow = true
            panel.setContentSize(NSSize(width: Self.iconSize, height: Self.iconSize))
            iconPanel = panel
        }
        placeIcon()
        iconPanel?.orderFrontRegardless()
    }

    private func refreshIcon() {
        objectWillChange.send()
    }

    /// At the place `TextBoxReader.spot` found beside the box.
    private func placeIcon() {
        guard let spot, let panel = iconPanel else { return }
        let origin = Self.cocoa(spot).origin
        panel.setFrameOrigin(NSPoint(x: origin.x.rounded(), y: origin.y.rounded()))
    }

    /// A click on the icon: the list, or, while Eddeh listens, stop.
    func iconClicked() {
        if Dictation.shared.phase != .idle {
            Dictation.shared.toggle()
            return
        }
        if listOpen { closeList() } else { openList() }
    }

    // MARK: The list

    func openList() {
        guard box != nil, listPanel == nil else { return }
        if box?.kind == .password, password.isEmpty { newPassword() }
        let hosting = NSHostingView(rootView: TextBoxList(helper: self))
        let panel = PopoverPanel(content: hosting, cornerRadius: 10)
        panel.allowsKey = false
        panel.level = .popUpMenu
        panel.animationBehavior = .none
        panel.onEscape = { [weak self] in self?.closeList() }
        let size = hosting.fittingSize
        panel.setContentSize(NSSize(width: Self.listWidth, height: ceil(size.height)))
        listPanel = panel
        listOpen = true
        placeList()
        panel.orderFrontRegardless()
        watchForClose()
        DebugHooks.note("textbox: list open, \(entries.count) items")
    }

    func closeList() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        listPanel?.orderOut(nil)
        listPanel = nil
        if listOpen { listOpen = false }
    }

    /// Under the box, its right edge with the icon's; above when there's no
    /// room below.
    private func placeList() {
        guard let box, let panel = listPanel else { return }
        let size = panel.frame.size
        let field = Self.cocoa(box.frame)
        let screen = NSScreen.screens.first { $0.frame.intersects(field) } ?? NSScreen.main
        let visible = screen?.visibleFrame ?? field.insetBy(dx: -2000, dy: -2000)
        var y = field.minY - 4 - size.height
        if y < visible.minY + 4 { y = field.maxY + 4 }
        y = min(max(y, visible.minY + 4), visible.maxY - size.height - 4)
        let x = min(max(field.maxX - size.width, visible.minX + 4), visible.maxX - size.width - 4)
        panel.setFrameOrigin(NSPoint(x: x.rounded(), y: y.rounded()))
    }

    /// A click outside Eddeh's two windows, Esc or a scroll closes the list.
    private func watchForClose() {
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .keyDown, .scrollWheel],
                                                           handler: { [weak self] event in
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.type == .keyDown && event.keyCode != 53 { return }
                self.closeList()
            }
        }) {
            monitors.append(monitor)
        }
    }

    // MARK: What the list offers

    struct Entry: Identifiable {
        let item: ClipItem
        var id: UUID { item.id }
        enum Look { case text, email, link, image, files }
        let look: Look
        var formatted: Bool { item.kind == .text && !(item.extras ?? [:]).isEmpty }
    }

    /// The newest clipboard items that fit the box: what matches it first,
    /// then the newest. Pictures and files only where several lines go.
    var entries: [Entry] {
        guard let clips, let box, box.kind != .password else { return [] }
        let wanted: Entry.Look? = box.kind == .email ? .email : box.kind == .link ? .link : nil
        let all = clips.items
            .filter { box.kind == .message || $0.kind == .text }
            .filter { $0.secret == nil }      // passwords and keys stay out of the list
            .sorted { $0.copiedAt > $1.copiedAt }
            .prefix(40)
            .map { Entry(item: $0, look: Self.look(of: $0)) }
        guard let wanted else { return Array(all.prefix(Self.rows)) }
        let first = all.filter { $0.look == wanted }
        let rest = all.filter { $0.look != wanted }
        return Array((first + rest).prefix(Self.rows))
    }

    static func look(of item: ClipItem) -> Entry.Look {
        switch item.kind {
        case .image: return .image
        case .files: return .files
        case .text:
            let text = (item.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if text.count < 200, !text.contains(" "), !text.contains("\n") {
                if text.range(of: #"^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}$"#, options: .regularExpression) != nil { return .email }
                if text.range(of: #"^(https?://|www\.)\S+$"#, options: .regularExpression) != nil { return .link }
                // A bare domain counts only with a common ending, so a file
                // name ("README.md", "main.swift") isn't taken for a link.
                if let match = text.range(of: #"^[A-Za-z0-9-]+(\.[A-Za-z0-9-]+)*\.([A-Za-z]{2,})(/\S*)?$"#,
                                          options: .regularExpression), match.lowerBound == text.startIndex {
                    let host = text.split(separator: "/", maxSplits: 1).first.map(String.init) ?? text
                    let ending = host.split(separator: ".").last.map { $0.lowercased() } ?? ""
                    if Self.domainEndings.contains(ending) { return .link }
                }
            }
            return .text
        }
    }

    static let domainEndings: Set<String> = [
        "com", "org", "net", "io", "app", "dev", "co", "ai", "edu", "gov", "info", "me", "xyz", "tv", "gg",
        "so", "ly", "to", "us", "uk", "ca", "de", "fr", "es", "it", "nl", "se", "no", "ch", "au", "jp", "in",
        "br", "news", "site", "store", "shop", "blog", "page", "link", "biz", "cloud", "tech",
    ]

    var hint: String {
        switch box?.kind {
        case .email: return "Emails first"
        case .link: return "Links first"
        default: return "Newest first"
        }
    }

    var offersVoice: Bool {
        box?.kind != .password && Dictation.shared.isOn && ToolCatalog.enabled.contains { $0.id == .dictation }
    }

    // MARK: Actions

    /// Pastes the item into the box. Plain text unless "Keep formatting" is
    /// on or ⌥ is held.
    func paste(_ entry: Entry) {
        guard let clips else { return }
        let keep = keepFormatting || NSEvent.modifierFlags.contains(.option)
        closeList()
        keepFormatting = false
        clips.write(entry.item, plain: !keep)
        DebugHooks.note("textbox: pasted a \(entry.look) item" + (entry.formatted ? (keep ? ", formatted" : ", as plain text") : ""))
        postPaste()
    }

    func voice() {
        closeList()
        Dictation.shared.toggle()
    }

    func newPassword() {
        password = PasswordMaker.make(PasswordGenerator.shared.options)
        passwordCopied = false
    }

    /// Pastes the password and puts the clipboard back as it was half a
    /// second later, so the password is never left there or in history.
    func usePassword() {
        guard !password.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        let saved = SelectionReader.snapshot(pasteboard)
        clips?.pauseWatching()
        PasswordClipboard.copy(password)
        let used = password
        closeList()
        postPaste()
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            // After a copy the clipboard held this password already: leave
            // it there for its minute (PasswordClipboard clears it).
            let heldIt = pasteboard.string(forType: .string) == used && saved.contains { item in
                item.contains { $0.0 == .string && String(data: $0.1, encoding: .utf8) == used }
            }
            if pasteboard.string(forType: .string) == used, !heldIt { SelectionReader.restore(saved, to: pasteboard) }
            self?.clips?.resumeWatching()
            self?.password = ""
        }
        DebugHooks.note("textbox: pasted a strong password (\(used.count) characters)")
    }

    /// Copies the password (Ahmed: "we should have copy button also"),
    /// marked concealed so no clipboard history keeps it, and cleared from
    /// the clipboard a minute later if nothing was copied since, as the
    /// Password panel's Copy does. The list stays open with the same
    /// password, so it can still be pasted into the box (Ahmed: "it
    /// disapear when i click copy"); the button shows a check for 1.5 s.
    func copyPassword() {
        guard !password.isEmpty else { return }
        PasswordClipboard.copy(password)
        passwordCopied = true
        copiedReset?.cancel()
        copiedReset = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.passwordCopied = false
        }
        let onClipboard = NSPasteboard.general.string(forType: .string) == password
        DebugHooks.note("textbox: copied a strong password, on the clipboard: \(onClipboard)"
            + ", concealed: \(NSPasteboard.general.types?.contains(PasswordClipboard.concealed) == true)")
    }

    func passwordSettings() {
        closeList()
        openPasswordSettings()
    }

    /// ⌘V to the app in front, a moment after the clipboard changed.
    private func postPaste() {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 50_000_000)
            ClipboardHistory.pasteIntoFrontApp()
        }
    }

    func exclude(_ bundleID: String) {
        var list = UserDefaults.standard.stringArray(forKey: "TextBoxExcluded") ?? []
        guard !list.contains(bundleID) else { return }
        list.append(bundleID)
        UserDefaults.standard.set(list, forKey: "TextBoxExcluded")
        hideAll()
    }

    // MARK: Coordinates

    /// Global top-left points (Accessibility) to Cocoa's bottom-left.
    static func cocoa(_ rect: CGRect) -> CGRect {
        let height = NSScreen.screens.first?.frame.height ?? 0
        return CGRect(x: rect.minX, y: height - rect.maxY, width: rect.width, height: rect.height)
    }

    // MARK: Debug hooks

    /// textbox on|off|open|close|pick <n>|keep on|off|voice|password|use|state [path]|look
    func debug(_ arg: String, _ rest: String) {
        switch arg {
        case "on": isOn = true
        case "off": isOn = false
        case "open": openList()
        case "close": closeList()
        case "pick":
            let list = entries
            if let index = Int(rest), list.indices.contains(index) { paste(list[index]) }
        case "keep": keepFormatting = rest == "on"
        case "voice": voice()
        case "password": newPassword()
        case "use": usePassword()
        case "copy": copyPassword()
        case "look":
            guard let app = NSWorkspace.shared.frontmostApplication else { return }
            let pid = app.processIdentifier
            askChromium(app)
            Task { @MainActor in
                let found = await Task.detached { TextBoxReader.read(pid: pid) }.value
                if let found {
                    DebugHooks.note("textbox look: \(app.localizedName ?? "?") \(found.kind.rawValue) \(found.role)/\(found.subrole)"
                        + " frame \(found.frame) hints [\(found.hints)]")
                } else {
                    DebugHooks.note("textbox look: \(app.localizedName ?? "?") no text box with the focus")
                }
            }
        default:
            writeState(to: rest.isEmpty ? (arg == "state" ? "/tmp/eddeh-textbox.json" : arg) : rest)
        }
    }

    private func writeState(to path: String) {
        var info: [String: Any] = [
            "on": isOn, "watching": timer != nil, "trusted": AXIsProcessTrusted(), "listOpen": listOpen,
            "keepFormatting": keepFormatting, "askedChromium": askedChromium.count,
            "front": NSWorkspace.shared.frontmostApplication?.localizedName ?? "",
        ]
        if let box {
            info["box"] = ["kind": box.kind.rawValue, "role": box.role, "subrole": box.subrole,
                           "frame": [box.frame.minX, box.frame.minY, box.frame.width, box.frame.height]]
            // Kinds only: the items' text is his clipboard.
            info["entries"] = entries.map { "\($0.look)" + ($0.formatted ? " formatted" : "") }
            info["hint"] = hint
        }
        if let frame = iconPanel?.frame { info["icon"] = [frame.minX, frame.minY, frame.width, frame.height] }
        if let spot, let box { info["iconFromBox"] = [spot.minX - box.frame.minX, spot.minY - box.frame.minY] }
        if let frame = listPanel?.frame { info["list"] = [frame.minX, frame.minY, frame.width, frame.height] }
        if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}
