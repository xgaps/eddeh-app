import AppKit

@main
enum EddehMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) {
            app.run()
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var history: CaptureHistory!
    private var model: AppModel!
    private var statusController: StatusItemController!
    private let hotkeys = HotkeyCenter()

    func applicationDidFinishLaunching(_ notification: Notification) {
        history = CaptureHistory()
        let tidy = MenuBarTidy()
        model = AppModel(
            history: history, capture: CaptureService(history: history),
            tidy: tidy, menuApps: MenuBarApps(tidy: tidy), brightness: DisplayBrightness(), clips: ClipboardHistory())
        statusController = StatusItemController(model: model, history: history)
        // After the Eddeh icon, so the divider lands to its left.
        tidy.install(mainItem: statusController.statusItem)
        // An icon shown for a minute when Eddeh quit goes back to the hidden ones.
        ClickThrough.putBackAfterLaunch(tidy: tidy, apps: model.menuApps)
        DebugHooks.install(model: model)
        registerHotkeys()
        // Once the status item is placed, so the panel knows where to open.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 800_000_000)
            self?.model.openPermissionsAtLaunchIfNeeded()
        }
    }

    /// A recording running when Eddeh quits is finished first, so the
    /// movie file is whole and kept in history.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard ScreenRecorder.shared.isRecording else { return .terminateNow }
        ScreenRecorder.shared.stop {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        // A copied password doesn't outlive Eddeh on the clipboard.
        PasswordClipboard.clearIfStillOurs()
    }

    private func registerHotkeys() {
        Dictation.shared.hotkeys = hotkeys
        if ToolCatalog.enabled.contains(where: { $0.id == .dictation }) { Dictation.shared.watchFnKey() }
        if ToolCatalog.enabled.contains(where: { $0.id == .windows }) {
            // ⌃⌥ with the arrows, Return and the digits: not letters from
            // the catalog, so they register their own.
            WindowSnapper.shared.hotkeys = hotkeys
            WindowSnapper.shared.start()
            WindowLayouts.shared.hotkeys = hotkeys
            WindowLayouts.shared.start()
        }
        for tool in ToolCatalog.enabled {
            guard let hotkey = tool.hotkey else { continue }
            let id = tool.id
            let registered: UInt32?
            if id == .dictation {
                // Held while you speak: the press starts, the release ends.
                // Carbon calls these on the main thread; no Task hop, so
                // the press and release can't swap places.
                registered = hotkeys.register(keyCode: hotkey.keyCode, modifiers: hotkey.modifierFlags, release: {
                    MainActor.assumeIsolated { Dictation.shared.hotkeyUp() }
                }, handler: {
                    MainActor.assumeIsolated { Dictation.shared.hotkeyDown() }
                })
            } else {
                registered = hotkeys.register(keyCode: hotkey.keyCode, modifiers: hotkey.modifierFlags) { [weak model] in
                    Task { @MainActor in model?.performHotkey(id) }
                }
            }
            if registered == nil {
                NSLog("Eddeh: could not register hotkey %@ for %@", hotkey.display, tool.name)
            }
        }
    }
}
