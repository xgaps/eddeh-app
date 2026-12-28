import AppKit
import ApplicationServices

/// The last app other than Eddeh that was in front, and how Eddeh hands
/// the front back to an app.
///
/// macOS 14 made activation cooperative: an app asking another to come
/// forward is only a request, and the system may say no unless the app in
/// front yields to it first. Eddeh's panels made Eddeh active and then
/// asked the app from before to come back with `activate(options: [])`
/// alone; when the system said no, Eddeh stayed in front and the ⌘V of a
/// Clipboard paste went to Eddeh itself, so nothing was pasted (Ahmed,
/// 2026-12-28: "it does not do that").
@MainActor
final class FrontApp {
    static let shared = FrontApp()

    /// The app most recently in front that isn't Eddeh.
    private(set) var last: NSRunningApplication?
    private var observer: NSObjectProtocol?

    private init() {
        note(NSWorkspace.shared.frontmostApplication)
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            let pid = app?.processIdentifier
            MainActor.assumeIsolated {
                guard let pid else { return }
                self?.note(NSRunningApplication(processIdentifier: pid))
            }
        }
    }

    /// Starts listening; call once at launch.
    func start() {}

    private func note(_ app: NSRunningApplication?) {
        guard let app, app != NSRunningApplication.current, !app.isTerminated else { return }
        last = app
    }

    /// The app a paste or a returned focus is for: `preferred` if it is
    /// another app that still runs, else the app in front if that isn't
    /// Eddeh, else the last other app that was in front.
    func target(preferring preferred: NSRunningApplication?) -> NSRunningApplication? {
        for app in [preferred, NSWorkspace.shared.frontmostApplication, last] {
            if let app, app != NSRunningApplication.current, !app.isTerminated { return app }
        }
        return nil
    }
}

extension NSRunningApplication {
    /// Brings this app to the front from Eddeh: on macOS 14 and later Eddeh
    /// yields to it first, so the system lets it come forward.
    @MainActor
    @discardableResult
    func comeForward() -> Bool {
        guard self != NSRunningApplication.current, !isTerminated else { return false }
        if #available(macOS 14.0, *) {
            NSApp.yieldActivation(to: self)
            return activate()
        }
        return activate(options: [])
    }

    /// When the request above isn't honored: Accessibility makes the app
    /// frontmost itself, as Web page capture does with a browser. Needs
    /// Accessibility; does nothing without it.
    @MainActor
    func forceForward() {
        guard self != NSRunningApplication.current, !isTerminated, AXIsProcessTrusted() else { return }
        AXUIElementSetAttributeValue(AXUIElementCreateApplication(processIdentifier),
                                     kAXFrontmostAttribute as CFString, kCFBooleanTrue)
    }
}
