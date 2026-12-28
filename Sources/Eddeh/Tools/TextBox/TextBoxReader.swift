import AppKit
import ApplicationServices

/// What kind of text box has the focus, as far as Eddeh can tell. The
/// clipboard list is sorted by it (emails first in an email box, links first
/// in a website box) and a password box gets only a strong password.
enum TextBoxKind: String, Sendable {
    /// A one-line box that says nothing more about itself.
    case text
    case email
    case link
    /// A box of several lines (a message, a note): the only kind a picture
    /// or a file is offered in.
    case message
    case password
}

/// The text box with the focus in the app in front.
struct FocusedTextBox: @unchecked Sendable {
    /// The element itself, to tell a new box from the same one moved.
    let element: AXUIElement
    let pid: pid_t
    let kind: TextBoxKind
    /// Global top-left points, as Accessibility gives them.
    let frame: CGRect
    let role: String
    let subrole: String
    /// What the box says about itself (placeholder, title, description,
    /// identifier), lowercased: how an email or a website box is told.
    let hints: String

    func sameBox(as other: FocusedTextBox?) -> Bool {
        guard let other, other.pid == pid else { return false }
        return CFEqual(element, other.element)
    }
}

/// Reads the focused element through Accessibility. Every call is bounded
/// by a 0.2 s timeout, so a hung app can't hang Eddeh. Off the main thread.
enum TextBoxReader {
    nonisolated static let textRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField", "AXSearchField"]

    /// What the box with the focus is, or nil when the focus isn't in a text
    /// box (or the app doesn't say: Chromium apps say nothing until they are
    /// asked, see TextBoxHelper.askChromium).
    ///
    /// `previous` is the box read last time: when the focus is still in it,
    /// only its frame is asked again (two questions to the app in place of
    /// about ten, four times a second; 2026-12-28).
    nonisolated static func read(pid: pid_t, previous: FocusedTextBox? = nil) -> FocusedTextBox? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        guard let focused: AXUIElement = element(app, kAXFocusedUIElementAttribute) else { return nil }
        AXUIElementSetMessagingTimeout(focused, 0.2)
        if let previous, previous.pid == pid, CFEqual(previous.element, focused) {
            guard let frame = frame(of: focused), frame.width >= 60, frame.height >= 14 else { return nil }
            return FocusedTextBox(element: previous.element, pid: pid,
                                  kind: kind(role: previous.role, subrole: previous.subrole, hints: previous.hints, frame: frame),
                                  frame: frame, role: previous.role, subrole: previous.subrole, hints: previous.hints)
        }
        let role: String = value(focused, kAXRoleAttribute) ?? ""
        let subrole: String = value(focused, kAXSubroleAttribute) ?? ""
        guard textRoles.contains(role) || subrole == "AXSecureTextField" else { return nil }
        // A box that can't be typed in (a label drawn as a text field).
        if let editable: Bool = value(focused, "AXEditable"), !editable, role != "AXSecureTextField" { return nil }
        guard let frame = frame(of: focused), frame.width >= 60, frame.height >= 14 else { return nil }

        var hints: [String] = []
        for attribute in ["AXPlaceholderValue", kAXTitleAttribute, kAXDescriptionAttribute,
                          kAXIdentifierAttribute, "AXDOMIdentifier", kAXHelpAttribute] {
            if let text: String = value(focused, attribute), !text.isEmpty { hints.append(text) }
        }
        // A label beside the box ("Email") is often its title element.
        if let label: AXUIElement = element(focused, kAXTitleUIElementAttribute),
           let text: String = value(label, kAXValueAttribute) ?? value(label, kAXTitleAttribute) {
            hints.append(text)
        }
        let said = hints.joined(separator: " · ").lowercased()
        return FocusedTextBox(element: focused, pid: pid, kind: kind(role: role, subrole: subrole, hints: said, frame: frame),
                              frame: frame, role: role, subrole: subrole, hints: said)
    }

    nonisolated static func kind(role: String, subrole: String, hints: String, frame: CGRect) -> TextBoxKind {
        if role == "AXSecureTextField" || subrole == "AXSecureTextField" { return .password }
        if role == "AXTextArea" || frame.height >= 44 { return .message }
        if ["email", "e-mail", "e‑mail"].contains(where: hints.contains) { return .email }
        let linkWords = ["url", "website", "web site", "homepage", "link", "address and search", "smart search",
                         "search or enter", "search or type"]
        if linkWords.contains(where: hints.contains) { return .link }
        return .text
    }

    // MARK: Where the icon goes

    /// A free place for the icon beside the box, in global top-left points.
    /// Chat boxes keep their own buttons at their right end (send, a
    /// microphone: Ahmed, 2026-12-23, "the icon covers existing one from the
    /// app"), so the icon goes outside the box: to its right, else above or
    /// below its right end, else to its left; each place must be inside the
    /// box's window and have nothing there that can be clicked or read
    /// (asked of the app with Accessibility). When none is free it goes
    /// inside the box's right end, as before.
    nonisolated static func spot(for box: FocusedTextBox, size: CGFloat) -> CGRect {
        let frame = box.frame
        let y = frame.height <= 60 ? frame.midY - size / 2 : frame.minY + 5
        let gap: CGFloat = 4
        let places = [
            CGRect(x: frame.maxX + gap, y: y, width: size, height: size),
            CGRect(x: frame.maxX - size, y: frame.minY - size - gap, width: size, height: size),
            CGRect(x: frame.maxX - size, y: frame.maxY + gap, width: size, height: size),
            CGRect(x: frame.minX - size - gap, y: y, width: size, height: size),
        ]
        let app = AXUIElementCreateApplication(box.pid)
        AXUIElementSetMessagingTimeout(app, 0.2)
        let window: CGRect? = element(box.element, kAXWindowAttribute).flatMap { self.frame(of: $0) }
        for place in places {
            if let window, !window.insetBy(dx: 2, dy: 2).contains(place) { continue }
            let points = [CGPoint(x: place.midX, y: place.midY), CGPoint(x: place.minX + 3, y: place.midY),
                          CGPoint(x: place.maxX - 3, y: place.midY)]
            if points.allSatisfy({ isEmpty(app, at: $0, box: box.element) }) { return place }
        }
        let inset: CGFloat = box.kind == .password ? 30 : 5
        return CGRect(x: frame.maxX - inset - size, y: y, width: size, height: size)
    }

    /// Roles that only hold other things: an icon over them covers nothing.
    nonisolated private static let holders: Set<String> = [
        "AXGroup", "AXWebArea", "AXScrollArea", "AXWindow", "AXSplitGroup", "AXLayoutArea", "AXUnknown", "AXSheet", ""]

    nonisolated private static func isEmpty(_ app: AXUIElement, at point: CGPoint, box: AXUIElement) -> Bool {
        var raw: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &raw) == .success,
              let hit = raw else { return true }
        AXUIElementSetMessagingTimeout(hit, 0.2)
        // The box itself or a part of it (its own buttons).
        var current: AXUIElement? = hit
        for _ in 0..<6 {
            guard let element = current else { break }
            if CFEqual(element, box) { return false }
            current = self.element(element, kAXParentAttribute)
        }
        let role: String = value(hit, kAXRoleAttribute) ?? ""
        guard holders.contains(role) else { return false }
        // A clickable group (a web app's button drawn as a box).
        var actions: CFArray?
        if AXUIElementCopyActionNames(hit, &actions) == .success, let names = actions as? [String],
           names.contains(kAXPressAction as String) { return false }
        return true
    }

    // MARK: Accessibility

    nonisolated static func frame(of element: AXUIElement) -> CGRect? {
        guard let positionValue: AXValue = value(element, kAXPositionAttribute),
              let sizeValue: AXValue = value(element, kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &point), AXValueGetValue(sizeValue, .cgSize, &size) else { return nil }
        return CGRect(origin: point, size: size)
    }

    nonisolated private static func element(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success,
              let raw, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement) // swiftlint:disable:this force_cast
    }

    nonisolated private static func value<T>(_ element: AXUIElement, _ attribute: String) -> T? {
        var raw: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &raw) == .success, let raw else { return nil }
        if T.self == AXValue.self {
            guard CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        }
        return raw as? T
    }
}
