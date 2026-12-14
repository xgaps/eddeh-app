import AppKit
import ApplicationServices
import AVFoundation
import Carbon.HIToolbox
import Speech

/// Type with your voice in any app, the Wispr Flow way: hold fn and speak,
/// let go and the words are typed where the cursor is (Ahmed's pick,
/// 2026-12-05). ⌃⌥O does the same, and a quick tap of it keeps listening
/// until the next tap; Esc throws it away.
///
/// Speech becomes text on the Mac (Apple's on-device recognizer, see
/// SpeechStream), streamed while you talk. The text goes in with a paste
/// (⌘V, which works in every app, Electron included), and the clipboard
/// is put back afterwards. Each dictation is also kept in Clipboard
/// history, so nothing said is lost when no field took it.
@MainActor
final class Dictation: ObservableObject {
    static let shared = Dictation()

    enum Phase { case idle, listening, finishing }

    @Published private(set) var phase: Phase = .idle
    /// The switch card in the popover (Ahmed, 2026-12-05). Off: fn and
    /// ⌃⌥O do nothing and the microphone is never touched.
    @Published var isOn = UserDefaults.standard.object(forKey: "VoiceTypingOn") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isOn, forKey: "VoiceTypingOn")
            if !isOn { fnPending?.cancel(); fnPending = nil; cancel() }
        }
    }
    @Published private(set) var handsFree = false
    @Published private(set) var text = ""
    /// The last loudness samples, oldest first, for the pill's bars.
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: DictationPill.barCount)

    /// Set by AppDelegate: Esc is a hotkey only while dictating.
    var hotkeys: HotkeyCenter?
    /// Set by AppModel: kept out of history while pasting, then added once.
    var clips: ClipboardHistory?

    /// A tap shorter than this keeps listening (hands-free).
    static let tapLength: TimeInterval = 0.35
    /// Hands-free stops on its own after this long.
    static let handsFreeLimit: TimeInterval = 10 * 60

    private var stream: SpeechStream?
    private var recognizer: SFSpeechRecognizer?
    private var recognizerLocale: String?
    private var pressedAt = Date.distantPast
    private var releasedAt = Date.distantPast
    private var startedAt = Date.distantPast
    private var escapeID: UInt32?
    private var watchdog: Timer?
    private var sawKeyDown = false
    private var keyUpChecks = 0
    private var lastLevelAt = Date.distantPast
    private var lastInsert: (pid: pid_t, at: Date)?
    /// Which key a hold is waiting on: ⌃⌥O's O, or fn.
    private enum HoldKey { case letterO, fn }
    private var holdKey = HoldKey.letterO
    private var fnMonitors: [Any] = []
    private var fnPending: Task<Void, Never>?
    private let pill = DictationPill()

    // MARK: Hotkey

    /// ⌃⌥O down: start, or end a hands-free dictation.
    func hotkeyDown() {
        switch phase {
        case .idle:
            guard isOn else {
                HUD.shared.show("Type with your voice is off", symbol: "mic.slash", duration: 1.6)
                return
            }
            pressedAt = Date()
            holdKey = .letterO
            start(handsFree: false)
        case .listening where handsFree:
            Task { await stop(insert: true) }
        default:
            break
        }
    }

    /// ⌃⌥O up: a hold ends and types; a short tap keeps listening.
    func hotkeyUp() {
        guard phase == .listening, !handsFree else { return }
        if Date().timeIntervalSince(pressedAt) < Self.tapLength {
            handsFree = true
            DebugHooks.note("dictation: hands-free")
        } else {
            Task { await stop(insert: true) }
        }
    }

    /// From the popover or the debug hooks: start hands-free, or stop.
    func toggle() {
        if phase == .idle {
            holdKey = .letterO
            start(handsFree: true)
        } else if phase == .listening {
            Task { await stop(insert: true) }
        }
    }

    // MARK: fn

    /// fn is a modifier, so it can't be a Carbon hotkey: it's watched with
    /// event monitors (they need Accessibility, which Eddeh has). Holding
    /// fn alone for 0.15 s starts listening, so fn chords (fn+arrows,
    /// fn+F keys, fn+Delete) never turn the microphone on; a key pressed
    /// while listening means it was a chord after all, and throws it away.
    /// macOS also acts on fn by itself ("Press 🌐 key to" in Keyboard
    /// settings); set that to Do Nothing (`fnKeyAction` reads it).
    func watchFnKey() {
        guard fnMonitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated { Dictation.shared.handleFn(event) }
        }) { fnMonitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { event in
            MainActor.assumeIsolated { Dictation.shared.handleFn(event) }
            return event
        }) { fnMonitors.append(local) }
    }

    /// macOS's "Press 🌐 key to" setting: 0 Do Nothing, 1 Change Input
    /// Source, 2 Show Emoji & Symbols, 3 Start Dictation; nil when unset.
    nonisolated static var fnKeyAction: Int? {
        CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, "com.apple.HIToolbox" as CFString) as? Int
    }

    private var fnHolding: Bool { phase == .listening && !handsFree && holdKey == .fn }

    private func handleFn(_ event: NSEvent) {
        let others: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        switch event.type {
        case .flagsChanged where event.keyCode == UInt16(kVK_Function):
            if event.modifierFlags.contains(.function) {
                guard isOn, phase == .idle, event.modifierFlags.intersection(others).isEmpty else { return }
                fnPending?.cancel()
                fnPending = Task {
                    try? await Task.sleep(nanoseconds: 150_000_000)
                    guard !Task.isCancelled, phase == .idle else { return }
                    fnPending = nil
                    holdKey = .fn
                    pressedAt = Date()
                    start(handsFree: false)
                }
            } else {
                fnPending?.cancel()
                fnPending = nil
                if fnHolding { Task { await stop(insert: true) } }
            }
        case .flagsChanged:
            // ⌘, ⌥, ⌃ or ⇧ joined fn: a shortcut, not speech.
            guard !event.modifierFlags.intersection(others).isEmpty else { return }
            fnPending?.cancel()
            fnPending = nil
            if fnHolding { cancel() }
        case .keyDown:
            fnPending?.cancel()
            fnPending = nil
            if fnHolding { cancel() }
        default:
            break
        }
    }

    // MARK: Session

    /// - Parameter file: for tests, an audio file instead of the microphone.
    func start(handsFree: Bool, file: URL? = nil) {
        guard phase == .idle, isOn else { return }
        guard SFSpeechRecognizer.authorizationStatus() == .authorized,
              file != nil || AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        else {
            // The Permissions panel says what it's for before macOS asks.
            Permissions.shared.need([.voice], reason: "Eddeh needs your OK to type with your voice.")
            return
        }
        guard let recognizer = currentRecognizer() else { return }

        let stream = SpeechStream(recognizer: recognizer, onText: { text in
            Task { @MainActor in Dictation.shared.received(text) }
        }, onLevel: { level in
            Task { @MainActor in Dictation.shared.received(level: level) }
        })
        stream.start()
        if file == nil {
            do {
                try stream.startMicrophone()
            } catch {
                stream.cancel()
                DebugHooks.note("dictation: microphone failed: \(error)")
                HUD.shared.show("Eddeh can't use the microphone", symbol: "mic.slash", duration: 2.5)
                return
            }
        }
        self.stream = stream
        self.handsFree = handsFree
        text = ""
        levels = Array(repeating: 0, count: DictationPill.barCount)
        phase = .listening
        startedAt = Date()
        sawKeyDown = false
        keyUpChecks = 0
        escapeID = hotkeys?.register(keyCode: UInt32(kVK_Escape), modifiers: 0) {
            MainActor.assumeIsolated { Dictation.shared.cancel() }
        }
        startWatchdog()
        pill.show(self)
        DebugHooks.note("dictation: start \(handsFree ? "hands-free" : "hold \(holdKey)") \(recognizer.locale.identifier)"
            + (file.map { " file \($0.path)" } ?? ""))

        if let file {
            Task {
                do {
                    try await stream.feed(file: file)
                } catch {
                    DebugHooks.note("dictation: file failed: \(error)")
                }
                if self.stream === stream, phase == .listening { await stop(insert: true) }
            }
        }
    }

    /// Stops listening, waits for the last words, and types the text.
    func stop(insert: Bool) async {
        guard phase == .listening, let stream else { return }
        phase = .finishing
        endSession()
        let released = Date()
        releasedAt = released
        let raw = await stream.finish(timeout: 1.5)
        let heard = Date().timeIntervalSince(released)
        let error = stream.error
        self.stream = nil
        let result = Self.cleaned(raw)
        pill.hide()
        DebugHooks.note(String(format: "dictation: final in %.0f ms: \"%@\" (raw \"%@\")", heard * 1000, result, raw)
            + (error.map { " error \($0)" } ?? ""))

        if result.isEmpty {
            if insert { HUD.shared.show("Didn't catch that", symbol: "mic.slash", duration: 1.4) }
        } else if insert {
            await insertText(result)
            DebugHooks.note(String(format: "dictation: typed %.0f ms after the key came up",
                                   Date().timeIntervalSince(released) * 1000))
        }
        text = ""
        phase = .idle
    }

    /// Esc: throw the dictation away.
    func cancel() {
        guard phase == .listening else { return }
        endSession()
        stream?.cancel()
        stream = nil
        pill.hide()
        text = ""
        phase = .idle
        DebugHooks.note("dictation: cancelled")
    }

    private func endSession() {
        watchdog?.invalidate()
        watchdog = nil
        if let escapeID { hotkeys?.unregister(escapeID) }
        escapeID = nil
    }

    private func received(_ text: String) {
        guard phase != .idle else { return }
        self.text = text
    }

    /// Bars move about 20 times a second; louder samples in between win.
    private func received(level: Float) {
        guard phase == .listening else { return }
        let now = Date()
        if now.timeIntervalSince(lastLevelAt) >= 0.05 {
            levels.removeFirst()
            levels.append(level)
            lastLevelAt = now
        } else if let last = levels.last, level > last {
            levels[levels.count - 1] = level
        }
    }

    /// Carbon sometimes misses a hotkey's release (⌃ or ⌥ let go first),
    /// so while a hold lasts, the O key itself is checked too. A key never
    /// seen down (the state can't be read) leaves it to Carbon.
    private func startWatchdog() {
        watchdog = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            MainActor.assumeIsolated { Dictation.shared.checkKey() }
        }
    }

    private func checkKey() {
        guard phase == .listening else { return }
        if handsFree {
            if Date().timeIntervalSince(startedAt) > Self.handsFreeLimit { Task { await stop(insert: true) } }
            return
        }
        let down = holdKey == .fn
            ? CGEventSource.flagsState(.combinedSessionState).contains(.maskSecondaryFn)
            : CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(kVK_ANSI_O))
        if down {
            sawKeyDown = true
            keyUpChecks = 0
        } else if sawKeyDown {
            keyUpChecks += 1
            if keyUpChecks >= 2 {
                if holdKey == .fn { Task { await stop(insert: true) } } else { hotkeyUp() }
            }
        }
    }

    // MARK: Recognizer and permissions

    /// The Mac's language, or UserDefaults `DictationLocale` (e.g. "en-GB").
    /// Only recognizers that work without a network are used.
    private func currentRecognizer() -> SFSpeechRecognizer? {
        let wanted = UserDefaults.standard.string(forKey: "DictationLocale")
        if let recognizer, recognizerLocale == wanted, recognizer.supportsOnDeviceRecognition {
            return recognizer
        }
        var found = wanted.flatMap { SFSpeechRecognizer(locale: Locale(identifier: $0)) } ?? SFSpeechRecognizer()
        if wanted == nil, found?.supportsOnDeviceRecognition != true {
            found = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
        }
        guard let found, found.supportsOnDeviceRecognition else {
            let locale = found?.locale ?? Locale(identifier: wanted ?? "en-US")
            let name = Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier
            DebugHooks.note("dictation: no on-device recognizer for \(locale.identifier)")
            HUD.shared.show("This Mac can't turn \(name) speech into text on its own", symbol: "mic.slash", duration: 3)
            return nil
        }
        guard found.isAvailable else {
            HUD.shared.show("Speech recognition isn't available right now", symbol: "mic.slash", duration: 2.5)
            return nil
        }
        recognizer = found
        recognizerLocale = wanted
        return found
    }

    // MARK: Typing

    /// What the focused element in the app in front is.
    enum Field: Equatable {
        /// A text field; `previous` is the character before the cursor
        /// ("" at the start of the field), nil when it can't be read.
        case text(previous: String?)
        /// Something that takes no text (a Finder list, a button).
        case other
        /// The app didn't say (Chromium and Electron apps, games).
        case unknown
    }

    /// Pastes the text where the cursor is, with a space before it when
    /// it continues a word. When the focused element takes no text, the
    /// text is only copied. When it's unclear, it's pasted and also left
    /// on the clipboard.
    private func insertText(_ text: String) async {
        await waitForModifiersUp()
        guard let app = NSWorkspace.shared.frontmostApplication else { return }
        let pid = app.processIdentifier
        guard AXIsProcessTrusted() else {
            paste(text, keep: true, post: false)
            remember(text, in: app)
            HUD.shared.show("Copied. Allow Accessibility so Eddeh can type it.", symbol: "doc.on.doc", duration: 3)
            return
        }
        var field = await Task.detached { Dictation.focusedField(pid: pid) }.value
        // Finder's windows and desktop answer with no clear role, and it
        // has no text to type into outside a rename.
        if field == .unknown, app.bundleIdentifier == "com.apple.finder" { field = .other }
        var output = text
        switch field {
        case .other:
            paste(text, keep: true, post: false)
            remember(text, in: app)
            HUD.shared.show("No text field, so it's copied", symbol: "doc.on.doc", duration: 2)
            DebugHooks.note("dictation: no text field in \(app.localizedName ?? "?"), copied")
            return
        case .text(let previous?):
            if Self.needsSpace(after: previous, before: text) { output = " " + text }
        case .text(.none), .unknown:
            // Can't see the cursor: a second dictation in a row in the
            // same app gets a space, like the words were said together.
            if let lastInsert, lastInsert.pid == pid, Date().timeIntervalSince(lastInsert.at) < 120,
               !(text.first.map { ",.;:!?)".contains($0) } ?? false) {
                output = " " + text
            }
        }
        let sure = field != .unknown
        paste(output, keep: !sure, post: true)
        DebugHooks.note(String(format: "dictation: ⌘V %.0f ms after the key came up",
                               Date().timeIntervalSince(releasedAt) * 1000))
        lastInsert = (pid, Date())
        remember(text, in: app)
        DebugHooks.note("dictation: pasted into \(app.localizedName ?? "?") (\(field))"
            + (sure ? "" : ", left on the clipboard"))
        if sure {
            // The app reads the clipboard when it handles ⌘V; give it time.
            try? await Task.sleep(nanoseconds: 450_000_000)
            restoreClipboard()
        }
    }

    private var savedClipboard: [[(NSPasteboard.PasteboardType, Data)]]?
    private var ourChange = 0

    /// Puts the text on the clipboard (marked transient unless it's kept,
    /// so other clipboard managers skip it) and posts ⌘V.
    private func paste(_ text: String, keep: Bool, post: Bool) {
        let pasteboard = NSPasteboard.general
        savedClipboard = keep ? nil : SelectionReader.snapshot(pasteboard)
        clips?.pauseWatching()
        pasteboard.clearContents()
        let item = NSPasteboardItem()
        item.setString(text, forType: .string)
        if !keep {
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.TransientType"))
            item.setData(Data(), forType: NSPasteboard.PasteboardType("org.nspasteboard.AutoGeneratedType"))
        }
        pasteboard.writeObjects([item])
        ourChange = pasteboard.changeCount
        if post { ClipboardHistory.pasteIntoFrontApp() }
        if keep { clips?.resumeWatching() }
    }

    /// The clipboard as it was, unless something was copied since.
    private func restoreClipboard() {
        let pasteboard = NSPasteboard.general
        if let saved = savedClipboard, pasteboard.changeCount == ourChange {
            SelectionReader.restore(saved, to: pasteboard)
        }
        savedClipboard = nil
        clips?.resumeWatching()
    }

    /// Every dictation goes into Clipboard history (⌃⌥V), as if copied in
    /// the app it was said into.
    private func remember(_ text: String, in app: NSRunningApplication) {
        clips?.add(ClipItem(id: UUID(), kind: .text, text: text, bytes: text.utf8.count,
                            appBundleID: app.bundleIdentifier, appName: app.localizedName, copiedAt: Date()))
    }

    /// The hotkey's ⌃⌥ may still be held when the O comes up; a paste with
    /// them down could be read as another shortcut. Waits up to 1.5 s.
    /// Only ⌃ and ⌥: a ⌘ some app posted and never let go of stays in the
    /// state for minutes, and waiting on it only made every paste late.
    private func waitForModifiersUp() async {
        let held: CGEventFlags = [.maskControl, .maskAlternate]
        for _ in 0..<100 {
            if CGEventSource.flagsState(.combinedSessionState).intersection(held).isEmpty { return }
            try? await Task.sleep(nanoseconds: 15_000_000)
        }
    }

    nonisolated static func needsSpace(after previous: String, before text: String) -> Bool {
        guard let last = previous.last, let first = text.first else { return false }
        if last.isWhitespace || "([{“‘\"'/-–—".contains(last) { return false }
        if ",.;:!?)]}”’%".contains(first) { return false }
        return true
    }

    nonisolated private static let textRoles: Set<String> = [
        "AXTextField", "AXTextArea", "AXComboBox", "AXSecureTextField", "AXSearchField"]
    /// Web content and custom views may still take a paste.
    nonisolated private static let unclearRoles: Set<String> = ["AXWebArea", "AXGroup", "AXUnknown", ""]

    /// Accessibility, every call bounded by 0.25 s.
    nonisolated static func focusedField(pid: pid_t) -> Field {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(app, kAXFocusedUIElementAttribute as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXUIElementGetTypeID()
        else { return .unknown }
        // swiftlint:disable:next force_cast
        let focused = value as! AXUIElement
        AXUIElementSetMessagingTimeout(focused, 0.25)
        var roleValue: CFTypeRef?
        AXUIElementCopyAttributeValue(focused, kAXRoleAttribute as CFString, &roleValue)
        let role = roleValue as? String ?? ""

        var rangeValue: CFTypeRef?
        guard AXUIElementCopyAttributeValue(focused, kAXSelectedTextRangeAttribute as CFString, &rangeValue) == .success,
              let rangeValue, CFGetTypeID(rangeValue) == AXValueGetTypeID()
        else {
            if textRoles.contains(role) { return .text(previous: nil) }
            return unclearRoles.contains(role) ? .unknown : .other
        }
        // Finder's file list answers a selected range too (at 0), so a
        // range alone doesn't make a text field; the role has to agree.
        guard textRoles.contains(role) else { return unclearRoles.contains(role) ? .unknown : .other }
        var range = CFRange()
        // swiftlint:disable:next force_cast
        guard AXValueGetValue(rangeValue as! AXValue, .cfRange, &range) else { return .text(previous: nil) }
        if range.location <= 0 { return .text(previous: "") }
        var before = CFRange(location: range.location - 1, length: 1)
        guard let beforeValue = AXValueCreate(.cfRange, &before) else { return .text(previous: nil) }
        var stringValue: CFTypeRef?
        if AXUIElementCopyParameterizedAttributeValue(
            focused, kAXStringForRangeParameterizedAttribute as CFString, beforeValue, &stringValue) == .success,
           let previous = stringValue as? String {
            return .text(previous: previous)
        }
        return .text(previous: nil)
    }

    // MARK: Cleanup

    /// Drops filler words ("um", "uh") the recognizer sometimes keeps,
    /// and tidies the spaces and the first letter after that.
    nonisolated static func cleaned(_ raw: String) -> String {
        var text = raw
        let fillers = #"(?i)\b(?:um+|uh+|erm+|uhm+|hmm+)\b[,.]?\s*"#
        text = text.replacingOccurrences(of: fillers, with: "", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+([,.;:!?])"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s{2,}"#, with: " ", options: .regularExpression)
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if raw.first?.isUppercase == true, let first = text.first, first.isLowercase {
            text = first.uppercased() + text.dropFirst()
        }
        return text
    }
}
