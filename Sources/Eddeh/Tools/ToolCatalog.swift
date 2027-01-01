import Carbon.HIToolbox
import SwiftUI

/// Every tool in Eddeh is described here. New tools (OCR, color picker,
/// clipboard history and so on) get an id, a descriptor and a case in
/// AppModel.perform, and the popover and hotkeys pick them up.
enum ToolID: String, CaseIterable {
    case captureArea
    case captureWindow
    case captureScreen
    case captureHistory
    case captureWeb
    case captureText
    case recordArea
    case shareLink
    case menuBarTidy
    case externalBrightness
    case clipboardHistory
    case cleanLink
    case passwordGenerator
    case worldClock
    case systemActivity
    case colorPicker
    case speedTest
    case keepAwake
    case download
    case screenRuler
    case textActions
    case dictation
    case sendFiles
    case convert
    case windows
    case markup
    case textBoxes
    case keyboardLock
    case qr
}

/// The four color groups from the prototype.
enum ToolGroup {
    case capture, text, measure, system

    var color: Color {
        switch self {
        case .capture: return Brand.coral
        case .text: return Brand.yellow
        case .measure: return Brand.blue
        case .system: return Brand.green
        }
    }
}

/// Hotkeys are all ⌃⌥ plus a letter, as in the prototype. Recording an
/// area adds ⇧ to the area screenshot's A (⌃⌥⇧A), since every letter
/// is another tool's.
struct Hotkey {
    let keyCode: UInt32
    let key: String
    var shift = false

    static let modifiers = UInt32(controlKey | optionKey)
    /// What RegisterEventHotKey takes for this one.
    var modifierFlags: UInt32 { shift ? Self.modifiers | UInt32(shiftKey) : Self.modifiers }
    var display: String { "⌃⌥" + (shift ? "⇧" : "") + key }
}

/// The modules on the popover home (design B, "Control Center"). A tool
/// lists the modules it brings; the home shows each module once if any
/// enabled tool brings it. Adding a module is a case here, a view in
/// `HomeView.module(_:)` and the case on a tool below.
enum HomeModule: Equatable {
    /// A round button with a label in the Capture card (left column).
    case captureButton
    /// A switch card in the right column: round button, title and state.
    case switchCard
    /// Full-width cards, in this order.
    case recentCaptures
    case hiddenIcons
    /// Half-width glance cards side by side, above Display.
    case clock
    case activity
    case speed
    case display
    /// A round button in the full-width Tools card; it opens a panel.
    case toolButton
}

struct ToolDescriptor: Identifiable {
    let id: ToolID
    let name: String
    let short: String
    let group: ToolGroup
    let symbol: String
    let hotkey: Hotkey?
    var modules: [HomeModule] = []

    /// "Capture area · ⌃⌥A", for tooltips. Hotkeys aren't drawn on tiles.
    var helpText: String { hotkey.map { "\(name) · \($0.display)" } ?? name }
}

enum ToolCatalog {
    static let area = ToolDescriptor(
        id: .captureArea, name: "Capture area", short: "Area", group: .capture,
        symbol: "rectangle.dashed", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_A), key: "A"),
        modules: [.captureButton, .recentCaptures])
    static let window = ToolDescriptor(
        id: .captureWindow, name: "Capture window", short: "Window", group: .capture,
        symbol: "macwindow", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_W), key: "W"),
        modules: [.captureButton, .recentCaptures])
    static let screen = ToolDescriptor(
        id: .captureScreen, name: "Capture full screen", short: "Screen", group: .capture,
        symbol: "display", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_F), key: "F"),
        modules: [.captureButton, .recentCaptures])
    static let web = ToolDescriptor(
        id: .captureWeb, name: "Capture whole web page", short: "Web page", group: .capture,
        symbol: "safari", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_U), key: "U"),
        modules: [.captureButton, .recentCaptures])
    static let text = ToolDescriptor(
        id: .captureText, name: "Copy text from screen", short: "Text", group: .capture,
        symbol: "text.viewfinder", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_T), key: "T"),
        modules: [.captureButton])
    /// Records an area of the screen as a video, no sound (ScreenRecorder).
    /// Ahmed, 2026-12-17: "let's add record screen, we can start with area
    /// only, no sound, similar to screenshot". The same crosshair as the
    /// area screenshot; the button or ⌃⌥⇧A again stops it.
    static let record = ToolDescriptor(
        id: .recordArea, name: "Record an area", short: "Record", group: .capture,
        symbol: "record.circle", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_A), key: "A", shift: true),
        modules: [.captureButton, .recentCaptures])
    /// Draw on the live screen, as a presenter does: pen, arrows, boxes,
    /// circles, text and highlight over whatever is showing (LiveDraw). In
    /// the Tools tile since 2026-12-13 (Ahmed: "the markup tool in
    /// screenshots need to moved to tools, and it should write on the
    /// screen like the live screen as a presenter"); until then it was the
    /// Screenshot tile's "Mark up", which opened the newest capture. A
    /// capture is still marked up from its confirmation's click and from
    /// Mark Up on a recent capture, which this tool's being enabled shows.
    static let markup = ToolDescriptor(
        id: .markup, name: "Draw on the screen", short: "Draw", group: .capture,
        symbol: "scribble.variable", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_Q), key: "Q"),
        modules: [.toolButton])
    /// Off (see `enabled`). Its ⌃⌥S went to Send files (2026-12-12): pick
    /// another letter if it is ever turned on.
    static let share = ToolDescriptor(
        id: .shareLink, name: "Share as link", short: "Link", group: .capture,
        symbol: "link", hotkey: nil,
        modules: [.captureButton])
    static let history = ToolDescriptor(
        id: .captureHistory, name: "Capture history", short: "History", group: .capture,
        symbol: "clock.arrow.circlepath", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_H), key: "H"),
        modules: [.recentCaptures])

    static let tidy = ToolDescriptor(
        id: .menuBarTidy, name: "Menu bar cleanup", short: "Tidy menu bar", group: .system,
        symbol: "menubar.rectangle", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_D), key: "D"),
        modules: [.switchCard, .hiddenIcons])

    static let brightness = ToolDescriptor(
        id: .externalBrightness, name: "External monitor brightness", short: "Display", group: .system,
        symbol: "sun.max", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_B), key: "B"),
        modules: [.display])

    static let clipboard = ToolDescriptor(
        id: .clipboardHistory, name: "Clipboard history", short: "Clipboard", group: .text,
        symbol: "list.clipboard", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_V), key: "V"),
        modules: [.toolButton])

    /// The link on the clipboard without its tracking parts (utm_source,
    /// fbclid, si...), put back on the clipboard (CleanLink, LinkCleaner).
    /// Only when asked, never by itself.
    static let cleanLink = ToolDescriptor(
        id: .cleanLink, name: "Clean a copied link", short: "Clean link", group: .text,
        symbol: "link", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_L), key: "L"),
        modules: [.toolButton])

    static let ruler = ToolDescriptor(
        id: .screenRuler, name: "Screen ruler", short: "Ruler", group: .measure,
        symbol: "ruler", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_R), key: "R"),
        modules: [.toolButton])

    /// The Tools button opens the panel; the hotkey copies a new password
    /// straight away (AppModel.performHotkey).
    static let password = ToolDescriptor(
        id: .passwordGenerator, name: "Password generator", short: "Password", group: .text,
        symbol: "key", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_G), key: "G"),
        modules: [.toolButton])

    static let worldClock = ToolDescriptor(
        id: .worldClock, name: "World clock", short: "Clock", group: .system,
        symbol: "globe", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_Z), key: "Z"),
        modules: [.clock])

    static let activity = ToolDescriptor(
        id: .systemActivity, name: "CPU and memory", short: "Activity", group: .system,
        symbol: "gauge.with.dots.needle.33percent", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_M), key: "M"),
        modules: [.activity])

    static let textActions = ToolDescriptor(
        id: .textActions, name: "Text actions", short: "Text actions", group: .text,
        symbol: "character.cursor.ibeam", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_X), key: "X"),
        modules: [.switchCard])

    /// Hold ⌃⌥O and speak; the words are typed where the cursor is. A
    /// quick tap keeps listening until the next tap. Its switch card turns
    /// it on and off (Dictation.swift, DictationViews.swift).
    static let dictation = ToolDescriptor(
        id: .dictation, name: "Type with your voice", short: "Voice typing", group: .text,
        symbol: "mic", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_O), key: "O"),
        modules: [.switchCard])

    /// ⌃⌥C picks a color at once; the Tools button opens the Colors panel.
    static let color = ToolDescriptor(
        id: .colorPicker, name: "Color picker", short: "Colors", group: .measure,
        symbol: "eyedropper", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_C), key: "C"),
        modules: [.toolButton])

    static let speed = ToolDescriptor(
        id: .speedTest, name: "Test internet speed", short: "Speed", group: .system,
        symbol: "speedometer", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_K), key: "K"),
        modules: [.speed])

    static let awake = ToolDescriptor(
        id: .keepAwake, name: "Keep awake", short: "Keep awake", group: .system,
        symbol: "cup.and.saucer", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_E), key: "E"),
        modules: [.switchCard])

    static let download = ToolDescriptor(
        id: .download, name: "Download video or audio", short: "Download", group: .capture,
        symbol: "arrow.down.circle", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_Y), key: "Y"),
        modules: [.toolButton])

    /// Files to and from other devices on the same network: a QR link for
    /// any browser, and LocalSend's protocol for devices with that app
    /// (Tools/Send).
    static let sendFiles = ToolDescriptor(
        id: .sendFiles, name: "Send files", short: "Send", group: .capture,
        symbol: "paperplane", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_S), key: "S"),
        modules: [.toolButton])

    /// Pictures and videos made smaller, saved in another format, or a
    /// video made into a GIF; the original is kept (Tools/Convert,
    /// 2026-12-28). No letter of its own: files come in by a drop (on the
    /// notch, where it sits beside Send, or on the panel), Choose Files…,
    /// or a capture's Convert.
    static let convert = ToolDescriptor(
        id: .convert, name: "Compress and convert files", short: "Convert", group: .capture,
        symbol: "arrow.triangle.swap", hotkey: nil,
        modules: [.toolButton])

    /// Windows on halves, thirds and quarters, and their arrangement saved
    /// and put back (Tools/Windows). No letter of its own: its keys are
    /// ⌃⌥ with the arrows, Return and the digits, registered by
    /// WindowSnapper and WindowLayouts.
    static let windows = ToolDescriptor(
        id: .windows, name: "Arrange windows", short: "Windows", group: .system,
        symbol: "rectangle.split.2x1", hotkey: nil,
        modules: [.toolButton])

    /// A small Eddeh icon at the text box with the focus, in any app: the
    /// clipboard sorted to fit the box, voice typing, a strong password
    /// (Tools/TextBox, 2026-12-23, Ahmed's picks on the prototype). A
    /// switch in Enable; no letter of its own.
    static let textBoxes = ToolDescriptor(
        id: .textBoxes, name: "Eddeh at text boxes", short: "Text boxes", group: .text,
        symbol: "text.cursor", hotkey: nil,
        modules: [.switchCard])

    /// Locks the keyboard while you wipe it; the pointer unlocks it and it
    /// unlocks by itself after a minute (Tools/KeyboardLock, 2026-12-28).
    /// No letter of its own: a key press would be the first thing a wipe
    /// sends, and the button is the way in.
    static let keyboardLock = ToolDescriptor(
        id: .keyboardLock, name: "Lock the keyboard to clean it", short: "Clean keys", group: .system,
        symbol: "keyboard", hotkey: nil,
        modules: [.toolButton])

    /// QR codes (Tools/QR, 2026-12-28, item 1 of the Toolbox for Mac list
    /// Ahmed took whole: "all 6"). ⌃⌥J reads every code on the screens at
    /// once; the Tools button opens the panel, which also makes codes from
    /// a link, text or a Wi-Fi network. J was free, nothing in QR is.
    static let qr = ToolDescriptor(
        id: .qr, name: "QR codes", short: "QR", group: .measure,
        symbol: "qrcode.viewfinder", hotkey: Hotkey(keyCode: UInt32(kVK_ANSI_J), key: "J"),
        modules: [.toolButton])

    static let all: [ToolDescriptor] = [area, window, screen, web, text, record, share, history, tidy, awake, textActions, dictation, textBoxes, brightness, clipboard, cleanLink,
                                        color, ruler, password, worldClock, activity, speed, download, sendFiles, convert, windows,
                                        markup, qr, keyboardLock]

    /// The tools this build shows and registers hotkeys for. Leave a tool
    /// out to hide its tile, hotkey and links while keeping its code.
    /// Share link is built but off until an upload host is picked
    /// (Ahmed, 2026-12-04: "Hold off on uploading"). See server/share.
    /// Share link waits for a host; Ahmed dropped the world clock (2026-12-04).
    static let enabled: [ToolDescriptor] = all.filter {
        $0.id != .shareLink && $0.id != .worldClock
    }

    /// Enabled tools that bring this module, in catalog order.
    static func tools(for module: HomeModule) -> [ToolDescriptor] {
        enabled.filter { $0.modules.contains(module) }
    }

    static func shows(_ module: HomeModule) -> Bool {
        !tools(for: module).isEmpty
    }

    static func isEnabled(_ tool: ToolDescriptor) -> Bool {
        enabled.contains { $0.id == tool.id }
    }
}
