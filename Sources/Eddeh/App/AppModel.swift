import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// State the popover shows, and the actions its buttons and the hotkeys run.
@MainActor
final class AppModel: ObservableObject {
    enum Route {
        case home, history, menuBar, clipboard, web, clock, activity, storage, battery, colors, awake, download, password, textActions
        case send
        case convert
        /// Files dragged onto the notch: Send or Convert (DropChooserPanel).
        case drop
        case windows
        case qr
        case permissions
        case about

        /// Where Back and Esc go: Storage and Battery open from Activity.
        var parent: Route {
            switch self {
            case .storage, .battery: return .activity
            default: return .home
            }
        }
    }

    @Published var route: Route = .home
    /// Set by StatusItemController.
    var popoverIsVisible = false
    /// The panel's views exist only while it is open or closing
    /// (PopoverRootView). A closed panel is only ordered out, and its views
    /// went on redrawing for every reading they watch (the Resources rings
    /// every 2 s, the hidden icons every 4 s): about 10% of a core with the
    /// panel closed (measured 2026-12-28). Set by StatusItemController.
    @Published var panelLive = false
    /// The panel is open out of the notch (black, 500 pt, no footer), not
    /// as the popover under the menu bar icon. Set by StatusItemController.
    @Published var inNotch = false
    /// The notch's size on the screen that has one.
    @Published var notchSize = CGSize(width: 185, height: 32)

    /// The spring for panel changes; the window's height follows with a
    /// matching curve (StatusItemController.position).
    static let panelSpring = Animation.spring(response: 0.34, dampingFraction: 0.86)

    /// How the home is laid out. UserDefaults `HomeLayout`: `tiles` (the
    /// default since 2026-12-12: Ahmed's pick of the panel prototype's
    /// board F, HomeTiles), `rows` (the grouped rows from earlier that day,
    /// HomeRows) or `cards` (design B's module cards).
    enum HomeLayout: String {
        case tiles, rows, cards
    }

    @Published var homeLayout = HomeLayout(rawValue: UserDefaults.standard.string(forKey: "HomeLayout") ?? "") ?? .tiles {
        didSet { UserDefaults.standard.set(homeLayout.rawValue, forKey: "HomeLayout") }
    }

    /// The popover under the menu bar icon. With the tiles and the rows it
    /// is as wide as the panel out of the notch: two tiles of three named
    /// buttons, or five columns beside a title, need that much.
    var popoverWidth: CGFloat { homeLayout == .cards ? PopoverPanel.width : PopoverPanel.notchWidth }

    /// Storage or Battery was opened straight from the home's Resources
    /// row, so Back and Esc go home, not to Activity.
    private var healthFromHome = false

    /// The panel came on screen: read what the home shows and nothing
    /// samples by itself. Called by StatusItemController.
    func panelOpened() {
        Task { await brightness.refresh() }
        DiskHealth.shared.refresh()
        BatteryHealth.shared.refresh()
        SoundLevels.shared.setLive(true)
        if route == .send { send.panelOpened() }
    }

    func panelClosed() {
        SoundLevels.shared.setLive(false)
        // A view in a hidden window may not hear that it disappeared.
        send.panelClosed()
        WindowSnapper.shared.resetPick()
        // The drop chooser is only for a drag that is going on.
        if route == .drop { route = .home }
    }

    /// The panel stays open although another window has the focus: the
    /// file chooser Send opens. StatusItemController reads it.
    var holdsPanelOpen = false

    /// Shows a panel, animated when the popover is on screen.
    func go(_ next: Route) {
        guard next != route else { return }
        if next == .storage || next == .battery { healthFromHome = route == .home }
        if popoverIsVisible {
            withAnimation(Self.panelSpring) { route = next }
        } else {
            route = next
        }
    }

    func goHome() { go(.home) }
    func goBack() {
        let health = route == .storage || route == .battery
        go(health && healthFromHome ? .home : route.parent)
    }
    @Published var selectedID: UUID?

    let history: CaptureHistory
    let capture: CaptureService
    let tidy: MenuBarTidy
    let menuApps: MenuBarApps
    let brightness: DisplayBrightness
    let clips: ClipboardHistory
    let web: WebCaptureController
    let download = DownloadController()
    let send = SendController()
    let textActions: TextActions

    /// Set by StatusItemController.
    var openPopover: () -> Void = {}
    var closePopover: () -> Void = {}
    var toggleEddehBar: () -> Void = {}
    var closeEddehBar: () -> Void = {}
    var onContentHeightChange: (CGFloat) -> Void = { _ in }

    init(history: CaptureHistory, capture: CaptureService, tidy: MenuBarTidy, menuApps: MenuBarApps,
         brightness: DisplayBrightness, clips: ClipboardHistory) {
        self.brightness = brightness
        self.clips = clips
        self.web = WebCaptureController(history: history)
        self.textActions = TextActions(clips: clips)
        self.history = history
        self.capture = capture
        self.tidy = tidy
        self.menuApps = menuApps
        FrontApp.shared.start()
        web.onSaved = { [weak self] shot in self?.selectedID = shot.id }
        // macOS asks whether Eddeh may control the browser: the panel
        // stays open under the prompt and takes the focus back after.
        web.holdPanel = { [weak self] holding in
            guard let self else { return }
            self.holdsPanelOpen = holding
            if !holding && self.popoverIsVisible { self.openPopover() }
        }
        web.closePanel = { [weak self] in self?.closePopover() }
        ScreenRecorder.shared.onFinish = { [weak self] finish in self?.recordingFinished(finish) }
        web.needs = { [weak self] permissions, reason in self?.needs(permissions, reason: reason) }
        // Start sampling now, so the Activity card has a history to draw.
        _ = SystemActivity.shared
        // One battery health sample a day, for the Battery panel's trend.
        BatteryHealth.shared.startLogging()
        // Schedules run from launch.
        _ = KeepAwake.shared
        // A light check of the internet once an hour.
        _ = SpeedSample.shared
        // Dictation keeps what it typed in Clipboard history.
        Dictation.shared.clips = clips
        // The small icon at text boxes in other apps.
        TextBoxHelper.shared.clips = clips
        TextBoxHelper.shared.openPasswordSettings = { [weak self] in
            guard let self else { return }
            self.closeEddehBar()
            if self.popoverIsVisible { self.go(.password) } else { self.route = .password }
            self.openPopover()
        }
        TextBoxHelper.shared.start()
        // A permission prompt over the panel took its focus: give it back.
        Permissions.shared.onAnswered = { [weak self] in
            guard let self, self.popoverIsVisible else { return }
            self.openPopover()
        }
        Permissions.shared.onResumeSetup = { [weak self] in
            guard let self else { return }
            Permissions.shared.clearFlags()
            Permissions.shared.setupMode = true
            if self.popoverIsVisible { self.go(.permissions) } else { self.route = .permissions }
            self.openPopover()
        }
        Permissions.shared.onNeed = { [weak self] permissions, reason in
            self?.needs(permissions, reason: reason)
        }
        // Another device wants to send files: show its request.
        send.onIncoming = { [weak self] in self?.showSend() }
        send.isPanelVisible = { [weak self] in self?.popoverIsVisible == true && self?.route == .send }
        FileConvert.shared.isPanelVisible = { [weak self] in self?.popoverIsVisible == true && self?.route == .convert }
        FileConvert.shared.showPanel = { [weak self] in self?.showConvert() }
    }

    // MARK: Convert

    /// Opens the panel on Convert, or turns to it.
    func showConvert() {
        closeEddehBar()
        if popoverIsVisible { go(.convert) } else { route = .convert }
        openPopover()
    }

    /// A capture in the Convert panel; a recording made into a GIF at once.
    func convert(_ shot: Shot, gif: Bool = false) {
        let convert = FileConvert.shared
        guard convert.running == nil else { return showConvert() }
        convert.add([history.url(for: shot)])
        showConvert()
        if gif && shot.isVideo {
            // Only this recording, not what was in the list before.
            let url = history.url(for: shot).standardizedFileURL.path
            for file in convert.files where file.url.standardizedFileURL.path != url { convert.remove(file) }
            convert.run(.gif(.medium))
        }
    }

    /// Results handed to Send.
    func sendConverted(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        send.add(urls)
        go(.send)
    }

    /// The system's file chooser, for Convert. The panel stays open under it.
    func chooseFilesToConvert() {
        guard !holdsPanelOpen else { return }
        activateForTyping()
        holdsPanelOpen = true
        let chooser = NSOpenPanel()
        chooser.canChooseFiles = true
        chooser.canChooseDirectories = true
        chooser.allowsMultipleSelection = true
        chooser.allowedContentTypes = [.image, .movie]
        chooser.prompt = "Add"
        chooser.message = "Choose pictures or videos"
        chooser.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        chooser.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.holdsPanelOpen = false
                if response == .OK { FileConvert.shared.add(chooser.urls) }
                if self.popoverIsVisible { self.openPopover() }
            }
        }
    }

    // MARK: Send

    /// Opens the panel on Send, or turns to it.
    func showSend() {
        closeEddehBar()
        if popoverIsVisible { go(.send) } else { route = .send }
        openPopover()
    }

    /// The system's file chooser, for Send. The panel stays open under it.
    func chooseFilesToSend() {
        guard !holdsPanelOpen else { return }
        activateForTyping()
        holdsPanelOpen = true
        let chooser = NSOpenPanel()
        chooser.canChooseFiles = true
        chooser.canChooseDirectories = true
        chooser.allowsMultipleSelection = true
        chooser.prompt = "Add"
        chooser.message = "Choose files or folders to send"
        // Above Eddeh's own panel, which floats over everything else.
        chooser.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        chooser.begin { [weak self] response in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.holdsPanelOpen = false
                if response == .OK { self.send.add(chooser.urls) }
                if self.popoverIsVisible { self.openPopover() }
            }
        }
    }

    // MARK: Permissions

    /// The hand at the top of the panel: Permissions, or back home.
    func togglePermissions() {
        Permissions.shared.clearFlags()
        Permissions.shared.setupMode = false
        go(route == .permissions ? .home : .permissions)
    }

    /// True if everything is allowed. Otherwise the panel opens on
    /// Permissions with those rows marked and `reason` on top, so the
    /// person sees why before any system prompt.
    @discardableResult
    func needs(_ permissions: [Permission], reason: String) -> Bool {
        let perms = Permissions.shared
        perms.refresh()
        guard !permissions.allSatisfy({ perms.isAllowed($0) }) else { return true }
        perms.flag(permissions, reason: reason)
        closeEddehBar()
        if popoverIsVisible { go(.permissions) } else { route = .permissions }
        openPopover()
        return false
    }

    /// The first launch, or back from a relaunch for Screen Recording.
    func openPermissionsAtLaunchIfNeeded() {
        guard Permissions.shared.shouldOpenAtLaunch() else { return }
        route = .permissions
        openPopover()
    }

    var selectedShot: Shot? {
        history.shots.first { $0.id == selectedID } ?? history.shots.first
    }

    func perform(_ id: ToolID) {
        switch id {
        case .captureArea: startCapture(.area)
        case .captureWindow: startCapture(.window)
        case .captureScreen:
            // The button: with two screens, ask which one (the pointer is
            // on the panel's screen). ⌃⌥F takes the pointer's screen, see
            // performHotkey.
            startCapture(.screen, choosesScreen: true)
        case .captureText: startTextCapture()
        case .recordArea: toggleRecording()
        case .markup: startLiveDraw()
        case .shareLink: startShareCapture()
        case .captureHistory:
            route = .history
            openPopover()
        case .menuBarTidy:
            toggleEddehBar()
        case .externalBrightness:
            route = .home
            openPopover()
        case .captureWeb:
            route = .web
            openPopover()
        case .clipboardHistory:
            route = .clipboard
            openPopover()
        case .cleanLink:
            cleanClipboardLink()
        case .worldClock:
            route = .clock
            openPopover()
        case .systemActivity:
            route = .activity
            openPopover()
        case .colorPicker:
            pickColor()
        case .speedTest:
            SpeedTest.shared.run(announce: !popoverIsVisible)
        case .keepAwake:
            let awake = KeepAwake.shared
            awake.toggle()
            HUD.shared.show(awake.isOn ? "Keeping your Mac awake" : "Your Mac can sleep again",
                            symbol: awake.isOn ? "cup.and.saucer.fill" : "cup.and.saucer")
        case .download:
            route = .download
            openPopover()
        case .sendFiles:
            showSend()
        case .convert:
            showConvert()
        case .windows:
            route = .windows
            openPopover()
        case .passwordGenerator:
            route = .password
            openPopover()
        case .screenRuler:
            startRuler()
        case .textActions:
            closePopover()
            textActions.showForCurrentSelection()
        case .dictation:
            // Not from the hotkey (that one is held, see EddehApp): a tap
            // that listens until the next one.
            closePopover()
            Dictation.shared.toggle()
        case .qr:
            showQR()
        case .keyboardLock:
            startKeyboardLock()
        case .textBoxes:
            let helper = TextBoxHelper.shared
            helper.isOn.toggle()
            HUD.shared.show(helper.isOn ? "Eddeh shows at text boxes" : "Eddeh no longer shows at text boxes",
                            symbol: "text.cursor")
        }
    }

    /// A button in the popover's Tools card: panel tools open their panel.
    /// The color picker's hotkey picks at once; its button opens Colors.
    func openTool(_ id: ToolID) {
        if id == .colorPicker { go(.colors) } else { perform(id) }
    }

    // MARK: Color picker

    /// Shows the system's color loupe; a click copies the color in the
    /// chosen format and adds it to the recent colors. From the Colors
    /// panel, the popover opens again on that color.
    func pickColor(reopen: Bool = false) {
        guard !ScreenColorPicker.isPicking else { return }
        closePopover()
        Task { @MainActor in
            // Let the popover fade out so it isn't sampled.
            try? await Task.sleep(nanoseconds: 180_000_000)
            let picked = await ScreenColorPicker.pick()
            let colors = ColorLibrary.shared
            if let picked {
                colors.add(picked)
                colors.selection = picked
                colors.input = ""
                let text = colors.copy(picked, as: colors.copyFormat)
                DebugHooks.note("color: picked \(picked.hex) p3 \(ColorFormat.p3.string(for: picked)) \(picked.name)")
                HUD.shared.show("Copied \(text) · \(picked.name)", swatch: picked.nsColor)
            } else {
                DebugHooks.note("color: cancelled")
            }
            if reopen {
                route = .colors
                openPopover()
            }
        }
    }

    /// A hotkey. The same as the tool's button, except ⌃⌥G, which copies
    /// a new password without opening anything, and ⌃⌥F, which captures
    /// the screen the pointer is on at once (the button asks which screen
    /// when there are two).
    func performHotkey(_ id: ToolID) {
        switch id {
        case .passwordGenerator: copyNewPassword()
        case .captureScreen: startCapture(.screen)
        case .qr: scanQR()
        default: perform(id)
        }
    }

    // MARK: Password

    func copyNewPassword() {
        PasswordGenerator.shared.regenerate()
        PasswordGenerator.shared.copy()
        HUD.shared.show("New password copied", symbol: "key.fill")
    }

    /// The panel's Copy button: copy the password shown and close.
    func copyPassword() {
        PasswordGenerator.shared.copy()
        closePopover()
        HUD.shared.show("Password copied", symbol: "key.fill")
    }

    // MARK: Menu bar apps

    /// Shows the hidden icons in the menu bar for a moment.
    func showHiddenIcons() {
        closePopover()
        closeEddehBar()
        tidy.showHidden()
    }

    /// A click on a copy: the real icon comes back into the menu bar, next
    /// to the Eddeh arrow, for a minute (ClickThrough.reveal). No
    /// confirmation: in the notch its words would cover the icon.
    /// Without Accessibility, Permissions opens on that row.
    func openMenuBarApp(_ item: MenuBarApp) {
        menuApps.markSeen(item)
        guard ClickThrough.isAllowed else {
            needs([.accessibility], reason: "Eddeh needs your OK to show hidden icons in the menu bar.")
            return
        }
        closePopover()
        closeEddehBar()
        Task { @MainActor in
            switch await ClickThrough.reveal(item, tidy: tidy, apps: menuApps) {
            case .shown:
                break
            case .noRoom:
                HUD.shared.show("No room in the menu bar for \(item.name)", symbol: "menubar.rectangle", duration: 3)
            case .failed:
                // All hidden icons for a moment, as "Show all" does.
                tidy.showHidden()
                HUD.shared.show("Click \(item.name) in the menu bar", symbol: "cursorarrow.click", duration: 2.5)
            }
        }
    }

    func startCapture(_ kind: CaptureKind, choosesScreen: Bool = false, display: CGDirectDisplayID? = nil) {
        closePopover()
        Task { @MainActor in
            // Let the popover fade out so it isn't in the shot.
            try? await Task.sleep(nanoseconds: 180_000_000)
            switch await capture.capture(kind, choosesScreen: choosesScreen, display: display) {
            case .saved(let shot):
                selectedID = shot.id
                route = .home
                // The confirmation is the way into markup: a click on it
                // while it shows opens the capture to draw on.
                HUD.shared.show("Copied · click to mark up", imageURL: history.url(for: shot),
                                duration: 3, onClick: { [weak self] in self?.markUp(shot) })
            case .cancelled:
                break
            case .needsPermission:
                needs([.screenRecording], reason: "Eddeh needs your OK to take screenshots.")
            case .failed(let message):
                HUD.shared.show(message, symbol: "exclamationmark.triangle.fill", duration: 3)
            }
        }
    }

    // MARK: Screen recording

    /// The Record button and ⌃⌥⇧A: pick an area and record it, or stop
    /// the recording that runs. `rect` (debug hooks) skips the picking.
    func toggleRecording(rect: String? = nil) {
        let recorder = ScreenRecorder.shared
        if recorder.isRecording {
            recorder.stop()
            return
        }
        guard !recorder.isStopping else { return }
        closePopover()
        guard CGPreflightScreenCaptureAccess() else {
            needs([.screenRecording], reason: "Eddeh needs your OK to record the screen.")
            return
        }
        Task { @MainActor in
            // Let the popover fade out so it isn't in the first frames.
            try? await Task.sleep(nanoseconds: 180_000_000)
            let area: CGRect
            if let rect {
                let numbers = rect.split(separator: ",").compactMap { Double($0) }
                guard numbers.count == 4 else {
                    DebugHooks.note("record: bad region \(rect)")
                    return
                }
                area = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
            } else {
                guard let selected = await AreaSelector.select() else { return }
                area = selected
                // Let the selection windows leave the screen first.
                try? await Task.sleep(nanoseconds: 120_000_000)
            }
            let url = history.makeFileURL(prefix: "Recording", ext: "mp4")
            switch await recorder.start(area: area, to: url) {
            case .started:
                break
            case .needsPermission:
                needs([.screenRecording], reason: "Eddeh needs your OK to record the screen.")
            case .failed(let message):
                HUD.shared.show(message, symbol: "exclamationmark.triangle.fill", duration: 3)
            }
        }
    }

    /// A recording ended: keep it in history, copy its file, and say so.
    /// A click on the confirmation plays it.
    private func recordingFinished(_ finish: ScreenRecorder.Finish) {
        switch finish {
        case .saved(let url, let width, let height, let duration):
            let shot = history.addRecording(fileURL: url, width: width, height: height, duration: duration)
            selectedID = shot.id
            route = .home
            Clipboard.copyFile(at: url)
            HUD.shared.show("Copied · click to play", imageURL: url, duration: 3,
                            onClick: { [weak self] in self?.open(shot) })
        case .empty:
            HUD.shared.show("Nothing was recorded", symbol: "record.circle", duration: 2.5)
        case .failed(let message):
            HUD.shared.show(message, symbol: "exclamationmark.triangle.fill", duration: 3)
        }
    }

    /// Opens the screen ruler over every screen (⌃⌥R closes it again).
    /// Clean keys: the keyboard locked for a minute, the screens dark with
    /// Unlock (KeyboardLock). The tap needs Accessibility.
    func startKeyboardLock(seconds: TimeInterval = KeyboardLock.standard) {
        let lock = KeyboardLock.shared
        guard !lock.isLocked else { return }
        guard needs([.accessibility], reason: "Eddeh needs your OK to hold back key presses while you clean the keyboard.")
        else { return }
        closePopover()
        Task { @MainActor in
            // Let the popover fade out first.
            try? await Task.sleep(nanoseconds: 180_000_000)
            if !lock.lock(for: seconds) {
                HUD.shared.show("Couldn't lock the keyboard", symbol: "exclamationmark.triangle")
            }
        }
    }

    func startRuler() {
        guard !ScreenRuler.isOpen else { return ScreenRuler.toggle() }
        closePopover()
        Task { @MainActor in
            // Let the popover fade out so it isn't in the magnifier's image.
            try? await Task.sleep(nanoseconds: 180_000_000)
            ScreenRuler.toggle()
        }
    }

    /// Select an area, recognize its text on the Mac and copy it, keeping
    /// headings, lists and tables (TextLayout).
    func startTextCapture(rect: String? = nil) {
        closePopover()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 180_000_000)
            switch await capture.selectArea(rect: rect) {
            case .image(let image):
                let lines = await TextRecognizer.lines(in: image)
                DebugHooks.note("text: \(image.width)x\(image.height) px, \(lines.count) lines")
                if UserDefaults.standard.bool(forKey: "EddehDebugHooks") {
                    // The last selection, to see why text wasn't found.
                    let url = FileManager.default.homeDirectoryForCurrentUser
                        .appendingPathComponent("Library/Logs/Eddeh-text-last.png")
                    let rep = NSBitmapImageRep(cgImage: image)
                    try? rep.representation(using: .png, properties: [:])?.write(to: url)
                }
                copyRecognizedText(lines)
            case .cancelled:
                break
            case .needsPermission:
                needs([.screenRecording], reason: "Eddeh needs your OK to take screenshots.")
            case .failed(let message):
                HUD.shared.show(message, symbol: "exclamationmark.triangle.fill", duration: 3)
            }
        }
    }

    // MARK: Share link

    /// Select an area with Eddeh's crosshair, keep it in history, upload it
    /// and copy its link.
    func startShareCapture(rect: String? = nil) {
        closePopover()
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 180_000_000)
            switch await capture.selectArea(rect: rect) {
            case .image(let image):
                guard let shot = capture.save(image) else {
                    HUD.shared.show("The capture couldn't be saved", symbol: "exclamationmark.triangle.fill", duration: 3)
                    return
                }
                selectedID = shot.id
                route = .home
                await share(shot)
            case .cancelled:
                break
            case .needsPermission:
                needs([.screenRecording], reason: "Eddeh needs your OK to take screenshots.")
            case .failed(let message):
                HUD.shared.show(message, symbol: "exclamationmark.triangle.fill", duration: 3)
            }
        }
    }

    private var uploading: Set<UUID> = []

    /// Copies the shot's link, uploading it first unless it already has
    /// one that hasn't expired.
    func share(_ shot: Shot) async {
        closePopover()
        if let link = history.shots.first(where: { $0.id == shot.id })?.liveLink {
            copyLink(link)
            return
        }
        guard ShareService.isSetUp else {
            HUD.shared.show(ShareService.Failure.notSetUp.message, symbol: "link", duration: 3)
            return
        }
        guard !uploading.contains(shot.id) else { return }
        uploading.insert(shot.id)
        defer { uploading.remove(shot.id) }
        HUD.shared.show("Uploading…", symbol: "icloud.and.arrow.up", imageURL: history.url(for: shot), duration: 60)
        switch await ShareService.upload(fileURL: history.url(for: shot)) {
        case .success(let link):
            history.setLink(link, for: shot.id)
            DebugHooks.note("share: \(link.url)")
            copyLink(link)
        case .failure(let failure):
            DebugHooks.note("share failed: \(failure.message)")
            HUD.shared.show(failure.message, symbol: "exclamationmark.triangle.fill", duration: 3.5)
        }
    }

    func shareShot(_ shot: Shot) {
        Task { @MainActor in await share(shot) }
    }

    private func copyLink(_ link: ShareLink) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(link.url, forType: .string)
        let days = max(1, Int((link.expires.timeIntervalSinceNow / 86_400).rounded(.up)))
        HUD.shared.show("Link copied · expires in \(days) \(days == 1 ? "day" : "days")", symbol: "link", duration: 2.2)
    }

    func copyRecognizedText(_ lines: [OCRLine]) {
        let layout = TextLayout(lines: lines)
        guard !layout.isEmpty else {
            HUD.shared.show("No text found", symbol: "text.viewfinder", duration: 2)
            return
        }
        Clipboard.copyText(layout)
        let count = lines.count
        HUD.shared.show(count == 1 ? "Copied 1 line of text" : "Copied \(count) lines of text",
                        symbol: "text.viewfinder")
    }

    // MARK: Clipboard

    /// The app that was in front before a panel that takes typing made
    /// Eddeh active. macOS gives typed text only to the active app, so the
    /// Clipboard search can't stay non-activating like the rest.
    private var previousApp: NSRunningApplication?

    func activateForTyping() {
        guard !NSApp.isActive else {
            // Eddeh was in front already (another tool made it so): the
            // app to give the front back to is the last one before it.
            if previousApp == nil { previousApp = FrontApp.shared.last }
            return
        }
        previousApp = FrontApp.shared.target(preferring: NSWorkspace.shared.frontmostApplication)
        NSApp.activate(ignoringOtherApps: true)
        openPopover()  // keeps the panel key
    }

    /// When the popover closes while Eddeh is still active (Esc, a paste),
    /// the app from before comes back to the front. A click into another
    /// app has already made that app active, so nothing happens then.
    func returnFocus() {
        defer { previousApp = nil }
        guard NSApp.isActive, NSWorkspace.shared.frontmostApplication == NSRunningApplication.current,
              let app = previousApp, !app.isTerminated else { return }
        app.comeForward()
    }

    /// Waits up to 1 s until no window of Eddeh's is key, so keys go to
    /// the app in front; false if one still is.
    static func waitForNoKeyWindow() async -> Bool {
        for _ in 0..<50 {
            if !NSApp.windows.contains(where: { $0.isKeyWindow && $0.isVisible }) { return true }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return false
    }

    /// Waits up to about 0.7 s for `app` to be in front; false if it isn't.
    private func waitForFront(_ app: NSRunningApplication) async -> Bool {
        for step in 0..<35 {
            if NSWorkspace.shared.frontmostApplication == app { return true }
            // Not in front after a quarter second: the system didn't honor
            // the request, so Accessibility makes it frontmost.
            if step == 12 {
                DebugHooks.note("clip paste: \(app.bundleIdentifier ?? "?") not in front yet, forcing it")
                app.forceForward()
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return NSWorkspace.shared.frontmostApplication == app
    }

    /// Puts the item back on the clipboard and pastes it into the app the
    /// person was in before the panel (the panel never takes that app's
    /// place, but the Clipboard panel makes Eddeh active for its search).
    /// Without Accessibility it only copies. ⌘V is never posted while
    /// Eddeh itself is in front: it would paste nowhere.
    func pasteClip(_ item: ClipItem, plain: Bool) {
        clips.write(item, plain: plain)
        let target = FrontApp.shared.target(preferring: previousApp)
        closePopover()
        guard AXIsProcessTrusted() else {
            DebugHooks.note("clip paste: no Accessibility, copied only")
            HUD.shared.show("Copied", symbol: "doc.on.doc.fill")
            return
        }
        guard let target else {
            DebugHooks.note("clip paste: no app to paste into, copied only")
            HUD.shared.show("Copied", symbol: "doc.on.doc.fill")
            return
        }
        Task { @MainActor in
            if NSWorkspace.shared.frontmostApplication != target { target.comeForward() }
            let started = Date()
            guard await waitForFront(target) else {
                DebugHooks.note("clip paste: \(target.bundleIdentifier ?? "?") didn't come to the front, "
                    + "\(NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? "?") is; copied only")
                HUD.shared.show("Copied · press ⌘V to paste", symbol: "doc.on.doc.fill", duration: 2.2)
                return
            }
            // The panel is a non-activating panel: it stays the key window,
            // and takes the keys, while it shrinks into the notch (0.32 s),
            // even with the other app in front. A ⌘V then went to Eddeh,
            // which had nothing to paste into and beeped (Ahmed,
            // 2026-12-28: "it make ping sound"; Eddeh's own alert sound in
            // the system log at the moment of the paste).
            let keyGone = await Self.waitForNoKeyWindow()
            try? await Task.sleep(nanoseconds: 60_000_000)
            ClipboardHistory.pasteIntoFrontApp()
            DebugHooks.note("clip paste: into \(target.bundleIdentifier ?? "?") after "
                + "\(Int(Date().timeIntervalSince(started) * 1000)) ms"
                + (keyGone ? "" : ", an Eddeh window still key"))
        }
    }

    func copyClip(_ item: ClipItem) {
        clips.write(item)
        closePopover()
        HUD.shared.show("Copied", symbol: "doc.on.doc.fill")
    }

    // MARK: Shot actions

    func select(_ shot: Shot) { selectedID = shot.id }

    func copy(_ shot: Shot) {
        if shot.isVideo {
            Clipboard.copyFile(at: history.url(for: shot))
        } else {
            Clipboard.copyImage(at: history.url(for: shot))
        }
        HUD.shared.show("Copied to clipboard", symbol: "doc.on.doc.fill")
    }

    func reveal(_ shot: Shot) {
        closePopover()
        NSWorkspace.shared.activateFileViewerSelecting([history.url(for: shot)])
    }

    func open(_ shot: Shot) {
        closePopover()
        NSWorkspace.shared.open(history.url(for: shot))
    }

    // MARK: Markup

    /// Opens a capture to draw on (Tools/Markup). The capture's own file is
    /// never changed: what is drawn becomes a new capture in history.
    func markUp(_ shot: Shot) {
        guard !shot.isVideo else { return }  // a recording has nothing to draw on
        markUp(fileAt: history.url(for: shot), kind: shot.kind)
    }

    @discardableResult
    func markUp(fileAt url: URL, kind: CaptureKind) -> Bool {
        closePopover()
        closeEddehBar()
        return MarkupEditor.open(url: url, kind: kind, model: self)
    }

    /// ⌃⌥Q and the Tools tile's Draw button: drawing on the live screen
    /// starts, or ends.
    func startLiveDraw() {
        guard !LiveDraw.isOpen else { return LiveDraw.toggle() }
        closePopover()
        closeEddehBar()
        Task { @MainActor in
            // Let the popover fade out first: the drawing goes over the
            // screen as it is.
            try? await Task.sleep(nanoseconds: 180_000_000)
            LiveDraw.toggle()
        }
    }

    /// The newest capture in the editor (the `markup last` debug hook; the
    /// Screenshot tile's Mark up button and ⌃⌥Q until 2026-12-13).
    func markUpLast() {
        guard let shot = history.shots.first(where: { !$0.isVideo }) else {
            HUD.shared.show("Nothing captured yet", symbol: "pencil.tip")
            return
        }
        markUp(shot)
    }

    func delete(_ shot: Shot) {
        history.delete(shot)
        if selectedID == shot.id { selectedID = nil }
    }

    func openCapturesFolder() {
        closePopover()
        NSWorkspace.shared.open(history.folder)
    }
}
