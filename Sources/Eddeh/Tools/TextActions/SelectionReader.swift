import AppKit
import ApplicationServices
import Carbon.HIToolbox

/// Text selected in another app, and where it is on screen.
struct TextSelection {
    let text: String
    /// The selection's bounds in global top-left points, when the app gives
    /// them through Accessibility. Nil for text read with ⌘C.
    let rect: CGRect?
    let app: NSRunningApplication
}

/// Reads the selection in the app in front: Accessibility first
/// (`kAXSelectedTextAttribute`, `kAXBoundsForRangeParameterizedAttribute`),
/// and for Chromium and Electron apps (Chrome, Slack, VS Code...), which
/// don't expose their text to Accessibility unless asked, a ⌘C that puts
/// the clipboard back afterwards and is kept out of clipboard history.
@MainActor
enum SelectionReader {
    enum AXResult: Sendable {
        case text(String, CGRect?)
        /// The app answered: nothing selected, or not a text element.
        case empty
        /// A password field: never read.
        case secure
        /// The app didn't answer (no focused element).
        case unknown
    }

    /// Accessibility only. Every call is bounded by a 0.25 s timeout, so a
    /// hung app can't hang Eddeh.
    nonisolated static func readAX(pid: pid_t) -> AXResult {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        guard let focused: AXUIElement = copy(app, kAXFocusedUIElementAttribute) else { return .unknown }
        AXUIElementSetMessagingTimeout(focused, 0.25)
        let role: String? = copy(focused, kAXRoleAttribute)
        let subrole: String? = copy(focused, kAXSubroleAttribute)
        if role == "AXSecureTextField" || subrole == kAXSecureTextFieldSubrole { return .secure }
        guard let text: String = copy(focused, kAXSelectedTextAttribute),
              !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return .empty }
        return .text(text, bounds(of: focused))
    }

    /// The selection's bounds, or nil when the app gives none or an empty one.
    nonisolated private static func bounds(of element: AXUIElement) -> CGRect? {
        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeValue
        else { return nil }
        var boundsValue: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(
            element, kAXBoundsForRangeParameterizedAttribute as CFString, rangeValue, &boundsValue) == .success,
              let boundsValue, CFGetTypeID(boundsValue) == AXValueGetTypeID()
        else { return nil }
        var rect = CGRect.zero
        // swiftlint:disable:next force_cast
        guard AXValueGetValue(boundsValue as! AXValue, .cgRect, &rect), rect.width > 0 || rect.height > 0 else { return nil }
        return rect
    }

    nonisolated private static func copy<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        if T.self == AXUIElement.self {
            guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        }
        return value as? T
    }

    // MARK: Chromium and Electron

    private static var chromiumCache: [String: Bool] = [:]

    /// Apps built on Chromium (browsers) or Electron (Slack, VS Code,
    /// Discord, Notion...), found by the framework in their bundle.
    static func isChromium(_ app: NSRunningApplication) -> Bool {
        guard let url = app.bundleURL else { return false }
        let key = app.bundleIdentifier ?? url.path
        if let known = chromiumCache[key] { return known }
        let frameworks = url.appendingPathComponent("Contents/Frameworks")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: frameworks.path)) ?? []
        let marks = ["Electron", "Chromium", "Chrome", "Edge", "Brave", "Vivaldi", "Opera", "ArcCore"]
        let found = names.contains { name in marks.contains { name.contains($0) } }
        chromiumCache[key] = found
        return found
    }

    // MARK: ⌘C

    /// Copies the selection with ⌘C, reads it, and puts the clipboard back
    /// as it was. Clipboard history doesn't record either change.
    static func readByCopying(clips: ClipboardHistory) async -> String? {
        let pasteboard = NSPasteboard.general
        let saved = snapshot(pasteboard)
        let before = pasteboard.changeCount
        clips.pauseWatching()
        defer { clips.resumeWatching() }
        postCommand(kVK_ANSI_C)
        for _ in 0..<20 where pasteboard.changeCount == before {
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
        guard pasteboard.changeCount != before else { return nil }
        let text = pasteboard.string(forType: .string)
        restore(saved, to: pasteboard)
        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return text
    }

    static func snapshot(_ pasteboard: NSPasteboard) -> [[(NSPasteboard.PasteboardType, Data)]] {
        (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in item.data(forType: type).map { (type, $0) } }
        }
    }

    static func restore(_ saved: [[(NSPasteboard.PasteboardType, Data)]], to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        let items = saved.map { pairs -> NSPasteboardItem in
            let item = NSPasteboardItem()
            for (type, data) in pairs { item.setData(data, forType: type) }
            return item
        }
        if !items.isEmpty { pasteboard.writeObjects(items) }
    }

    /// ⌘ plus a key, to the app in front (ClipboardHistory.postCommand).
    static func postCommand(_ keyCode: Int) {
        ClipboardHistory.postCommand(keyCode)
    }
}
