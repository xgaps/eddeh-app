import AppKit
import ApplicationServices
import CoreServices

/// A browser whose open page Eddeh can capture. Safari and the Chromium
/// browsers run a script in their page through Apple Events (the exact
/// way); the others are scrolled with posted scroll events and their
/// screenfuls lined up by picture (the way that needs no setting).
enum BrowserApp: String, CaseIterable, Identifiable {
    case safari = "com.apple.Safari"
    case safariPreview = "com.apple.SafariTechnologyPreview"
    case chrome = "com.google.Chrome"
    case edge = "com.microsoft.edgemac"
    case brave = "com.brave.Browser"
    case chromium = "org.chromium.Chromium"
    case firefox = "org.mozilla.firefox"
    case firefoxDeveloper = "org.mozilla.firefoxdeveloperedition"
    case firefoxNightly = "org.mozilla.nightly"
    case arc = "company.thebrowser.Browser"
    case vivaldi = "com.vivaldi.Vivaldi"

    var id: String { rawValue }

    /// How Eddeh runs a script in its page, if it can.
    enum Scripting { case safari, chromium, none }

    var scripting: Scripting {
        switch self {
        case .safari, .safariPreview: return .safari
        case .chrome, .edge, .brave, .chromium: return .chromium
        case .firefox, .firefoxDeveloper, .firefoxNightly, .arc, .vivaldi: return .none
        }
    }

    var name: String {
        switch self {
        case .safari: return "Safari"
        case .safariPreview: return "Safari Technology Preview"
        case .chrome: return "Chrome"
        case .edge: return "Edge"
        case .brave: return "Brave"
        case .chromium: return "Chromium"
        case .firefox: return "Firefox"
        case .firefoxDeveloper: return "Firefox Developer Edition"
        case .firefoxNightly: return "Firefox Nightly"
        case .arc: return "Arc"
        case .vivaldi: return "Vivaldi"
        }
    }

    /// Where the setting that lets Eddeh run its script lives.
    var javaScriptSetting: String {
        switch scripting {
        case .safari:
            return "In Safari, turn on Develop › Allow JavaScript from Apple Events. "
                + "No Develop menu? Safari › Settings › Advanced › Show features for web developers."
        case .chromium:
            return "In \(name), turn on View › Developer › Allow JavaScript from Apple Events."
        case .none:
            return ""
        }
    }

    /// What browsers add to a window's title.
    var titleSuffixes: [String] {
        switch self {
        case .chrome: return [" - Google Chrome"]
        case .edge: return [" - Microsoft\u{200B} Edge", " - Microsoft Edge"]
        case .brave: return [" - Brave"]
        case .chromium: return [" - Chromium"]
        case .firefox, .firefoxDeveloper, .firefoxNightly:
            return [" — Mozilla Firefox", " - Mozilla Firefox", " — Firefox Developer Edition",
                    " — Firefox Nightly"]
        case .vivaldi: return [" - Vivaldi"]
        case .safari, .safariPreview, .arc: return []
        }
    }

    var running: [NSRunningApplication] {
        NSRunningApplication.runningApplications(withBundleIdentifier: rawValue).filter { !$0.isTerminated }
    }

    var icon: NSImage? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: rawValue) else { return nil }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}

/// One open browser window: its page is what gets captured. Read from
/// the window server's list, which asks no app anything; its title (the
/// page's) comes with Screen Recording.
struct BrowserWindow: Identifiable, Equatable {
    let id: CGWindowID
    let browser: BrowserApp
    let pid: pid_t
    let title: String
    /// Top-left global points.
    let bounds: CGRect

    /// The browsers' windows on the Spaces that show, front to back.
    @MainActor
    static func list() -> [BrowserWindow] {
        var browsers: [pid_t: BrowserApp] = [:]
        for browser in BrowserApp.allCases {
            for app in browser.running { browsers[app.processIdentifier] = browser }
        }
        guard !browsers.isEmpty else { return [] }
        return WindowList.onScreen().compactMap { entry in
            guard let browser = browsers[entry.pid], entry.bounds.width >= 320, entry.bounds.height >= 240
            else { return nil }
            var title = entry.title
            for suffix in browser.titleSuffixes where title.hasSuffix(suffix) {
                title = String(title.dropLast(suffix.count))
            }
            // Chrome keeps windows with no title for its own use.
            if title.isEmpty && browser.scripting == .chromium { return nil }
            return BrowserWindow(id: entry.id, browser: browser, pid: entry.pid,
                                 title: title.isEmpty ? browser.name : title, bounds: entry.bounds)
        }
    }
}

enum BrowserCaptureError: LocalizedError {
    case windowGone
    case noScreenRecording
    case noAccessibility
    case notInFront(String)
    case interrupted(String)
    case wontScroll(String)
    case lostTrack
    case snapshotFailed
    case javaScriptOff(BrowserApp)
    case notAllowed(BrowserApp)
    case script(String)

    var errorDescription: String? {
        switch self {
        case .windowGone: return "That browser window isn't open anymore"
        case .noScreenRecording: return "Eddeh needs your OK to take screenshots"
        case .noAccessibility: return "Eddeh needs your OK to scroll the page for you"
        case .notInFront(let name): return "\(name) didn't come to the front"
        case .interrupted(let name): return "Stopped: \(name) went behind another app"
        case .wontScroll(let name): return "\(name) didn't scroll for Eddeh"
        case .lostTrack: return "Eddeh couldn't line up the page as it scrolled"
        case .snapshotFailed: return "The window couldn't be captured"
        case .javaScriptOff(let browser): return browser.javaScriptSetting
        case .notAllowed(let browser): return "Eddeh isn't allowed to control \(browser.name)"
        case .script(let message): return message
        }
    }
}

/// Apple Events to Safari and the Chromium browsers: their windows, and a
/// script run in a window's page. Every call names the browser by bundle
/// id and is made only while it runs, so nothing gets launched.
@MainActor
enum BrowserScripting {
    /// Whether macOS lets Eddeh send this browser Apple Events: noErr,
    /// -1743 (turned down), -1744 (not asked yet), -600 (not running).
    /// With `ask` it shows macOS's prompt and waits for the answer, so it
    /// is never called on the main thread.
    nonisolated static func permission(_ browser: BrowserApp, ask: Bool) -> OSStatus {
        let target = NSAppleEventDescriptor(bundleIdentifier: browser.rawValue)
        guard let desc = target.aeDesc else { return -600 }
        return AEDeterminePermissionToAutomateTarget(desc, AEEventClass(typeWildCard), AEEventID(typeWildCard), ask)
    }

    static func run(_ source: String, browser: BrowserApp) throws -> NSAppleEventDescriptor {
        guard let script = NSAppleScript(source: source) else { throw BrowserCaptureError.script("Bad script") }
        var error: NSDictionary?
        let result = script.executeAndReturnError(&error)
        if let error {
            let number = (error[NSAppleScript.errorNumber] as? Int) ?? 0
            let message = (error[NSAppleScript.errorMessage] as? String) ?? "Error \(number)"
            DebugHooks.note("browser script: \(browser.name) error \(number): \(message)")
            if number == -1743 { throw BrowserCaptureError.notAllowed(browser) }
            if message.contains("Allow JavaScript from Apple Events") || message.contains("turned off") {
                throw BrowserCaptureError.javaScriptOff(browser)
            }
            throw BrowserCaptureError.script(message)
        }
        return result
    }

    /// The browser's own id for the window at these bounds.
    static func windowID(_ browser: BrowserApp, matching bounds: CGRect) throws -> Int? {
        let source = """
            tell application id "\(browser.rawValue)"
              set out to ""
              repeat with w in windows
                try
                  set b to bounds of w
                  set out to out & (id of w) & ";" & (item 1 of b) & ";" & (item 2 of b) & ";" & (item 3 of b) & ";" & (item 4 of b) & linefeed
                end try
              end repeat
              return out
            end tell
            """
        let text = try run(source, browser: browser).stringValue ?? ""
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: ";").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
            guard parts.count == 5 else { continue }
            let frame = CGRect(x: parts[1], y: parts[2], width: parts[3] - parts[1], height: parts[4] - parts[2])
            if near(frame, bounds, within: 4) { return Int(parts[0]) }
        }
        return nil
    }

    /// Runs `js` (an expression) in the window's front tab and returns
    /// what it gives back, as text.
    static func javaScript(_ js: String, browser: BrowserApp, window: Int) throws -> String {
        let escaped = js.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let call: String
        switch browser.scripting {
        case .safari: call = "do JavaScript \"\(escaped)\" in current tab of window id \(window)"
        case .chromium: call = "execute active tab of window id \(window) javascript \"\(escaped)\""
        case .none: throw BrowserCaptureError.javaScriptOff(browser)
        }
        let source = """
            tell application id "\(browser.rawValue)"
              with timeout of 15 seconds
                return \(call)
              end timeout
            end tell
            """
        return try run(source, browser: browser).stringValue ?? ""
    }
}
