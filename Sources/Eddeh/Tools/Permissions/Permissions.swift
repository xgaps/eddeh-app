import AppKit
import ApplicationServices
import AVFoundation
import Speech

/// What macOS has to allow before some tools work, named by what the
/// person gets ("Take screenshots"), with macOS's own name underneath
/// (Ahmed, 2026-12-05: titles say the function, not the permission). The
/// Permissions panel introduces each one before any system prompt shows:
/// once by itself on the first launch, later from the hand at the top of
/// the panel, and when a tool finds one missing (`AppModel.needs`).
enum Permission: String, CaseIterable, Identifiable {
    /// Screen Recording.
    case screenRecording
    /// Accessibility.
    case accessibility
    /// Microphone and Speech Recognition, asked one after the other.
    case voice
    /// The Desktop, Documents and Downloads folders.
    case folders

    var id: String { rawValue }

    var title: String {
        switch self {
        case .screenRecording: return "Take screenshots"
        case .accessibility: return "Click and paste for you"
        case .voice: return "Type with your voice"
        case .folders: return "See what takes up space"
        }
    }

    /// What macOS calls it, in System Settings.
    var macName: String {
        switch self {
        case .screenRecording: return "Screen Recording"
        case .accessibility: return "Accessibility"
        case .voice: return "Microphone and Speech Recognition"
        case .folders: return "Desktop, Documents and Downloads"
        }
    }

    /// What it's for, at more length: the first-launch setup's page.
    var explanation: String {
        switch self {
        case .screenRecording:
            return "Eddeh needs to see your screen to take screenshots, copy text off it and show the menu bar icons it hides. Nothing is recorded or sent anywhere."
        case .accessibility:
            return "Eddeh clicks hidden menu bar icons, pastes from your clipboard history, reads the text you select, types what you say and moves windows."
        case .voice:
            return "Hold fn and talk, and your words are typed where the cursor is. Eddeh listens only while you hold the keys, and turns speech into text on this Mac. It also writes out videos that have no captions."
        case .folders:
            return "Eddeh looks through these folders for large files, and saves the videos you download to Downloads. It only measures sizes and never deletes anything."
        }
    }

    var symbol: String {
        switch self {
        case .screenRecording: return "camera.viewfinder"
        case .accessibility: return "cursorarrow.click.2"
        case .voice: return "mic"
        case .folders: return "internaldrive"
        }
    }

    /// Its list in System Settings › Privacy & Security.
    var settingsAddress: String {
        let base = "x-apple.systempreferences:com.apple.preference.security?"
        switch self {
        case .screenRecording: return base + "Privacy_ScreenCapture"
        case .accessibility: return base + "Privacy_Accessibility"
        case .voice:
            // The one that's off, Microphone first.
            let micOff = AVCaptureDevice.authorizationStatus(for: .audio) != .authorized
            return base + (micOff ? "Privacy_Microphone" : "Privacy_SpeechRecognition")
        case .folders: return base + "Privacy_FilesAndFolders"
        }
    }
}

enum PermissionState: Equatable {
    /// Not allowed, and Allow will ask (or lead to System Settings).
    case notAsked
    case allowed
    /// Screen Recording: macOS applies it only after Eddeh reopens.
    case needsRelaunch
    /// Turned down; only System Settings can change it now.
    case denied
}

@MainActor
final class Permissions: ObservableObject {
    static let shared = Permissions()

    @Published private(set) var states: [Permission: PermissionState] = [:]
    /// The panel opened for a tool: its rows are marked and the line on top
    /// says what needs them.
    @Published private(set) var flagged: Set<Permission> = []
    @Published private(set) var reason: String?
    /// The first-launch setup: one page at a time instead of the list.
    @Published var setupMode = false
    /// 0 is the welcome, then the permissions in `allCases` order, then the
    /// summary. Kept, so a setup cut short by System Settings or a relaunch
    /// goes on where it was.
    @Published var setupStep = UserDefaults.standard.integer(forKey: "PermissionsSetupStep") {
        didSet { UserDefaults.standard.set(setupStep, forKey: "PermissionsSetupStep") }
    }
    static let setupSteps = Permission.allCases.count + 2
    private static let setupDoneKey = "PermissionsSetupDone"
    var setupDone: Bool { defaults.bool(forKey: Self.setupDoneKey) }

    func finishSetup() {
        defaults.set(true, forKey: Self.setupDoneKey)
        setupMode = false
    }
    /// A system prompt Eddeh asked for is on screen: the panel stays open
    /// when it loses focus or a click lands outside it.
    @Published private(set) var isAsking = false

    private let defaults = UserDefaults.standard
    private static let setupShownKey = "PermissionsSetupShown"
    private static let askedKey = "PermissionsAsked"          // [rawValue]
    private static let foldersKey = "PermissionsFolders"      // [name: Bool]
    private static let resumeKey = "PermissionsResumeAt"      // Date
    private static let folderNames = ["Desktop", "Documents", "Downloads"]

    /// Read from disk only when the panel opens and after asking.
    private var folders: PermissionState = .notAsked
    private var liveTimer: Timer?
    private var watchUntil = Date.distantPast

    private init() {
        folders = foldersState()
        refresh()
    }

    func state(_ permission: Permission) -> PermissionState { states[permission] ?? .notAsked }
    func isAllowed(_ permission: Permission) -> Bool { state(permission) == .allowed }

    // MARK: Status

    func refresh() {
        var next: [Permission: PermissionState] = [:]
        if CGPreflightScreenCaptureAccess() {
            next[.screenRecording] = .allowed
        } else {
            next[.screenRecording] = wasAsked(.screenRecording) ? .needsRelaunch : .notAsked
        }
        next[.accessibility] = AXIsProcessTrusted() ? .allowed : .notAsked
        let mic = AVCaptureDevice.authorizationStatus(for: .audio)
        let speech = SFSpeechRecognizer.authorizationStatus()
        if mic == .authorized, speech == .authorized {
            next[.voice] = .allowed
        } else if mic == .denied || mic == .restricted || speech == .denied || speech == .restricted {
            next[.voice] = .denied
        } else {
            next[.voice] = .notAsked
        }
        next[.folders] = folders
        if next != states { states = next }
        flagged = flagged.filter { next[$0] != .allowed }
        if flagged.isEmpty { reason = nil }
    }

    /// Folder access has no status call: reading the folder is the check,
    /// and the first read shows the prompt. So only folders asked before are
    /// read again (that never prompts); the answers are kept.
    private func foldersState() -> PermissionState {
        let answers = defaults.dictionary(forKey: Self.foldersKey) as? [String: Bool] ?? [:]
        guard !answers.isEmpty else { return .notAsked }
        var allOK = true
        for name in Self.folderNames {
            guard answers[name] != nil else { allOK = false; continue }
            let ok = Self.canRead(name)
            if !ok { return .denied }
        }
        return allOK ? .allowed : .notAsked
    }

    nonisolated private static func canRead(_ name: String) -> Bool {
        let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(name)
        return (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil
    }

    /// Checks every second while the panel shows, so a switch turned on in
    /// System Settings shows at once.
    func startLiveChecks() {
        folders = foldersState()
        refresh()
        liveTimer?.invalidate()
        liveTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in Permissions.shared.refresh() }
        }
    }

    func stopLiveChecks() {
        liveTimer?.invalidate()
        liveTimer = nil
    }

    // MARK: Asking

    func request(_ permission: Permission) {
        if state(permission) == .denied {
            openSettings(permission)
            return
        }
        markAsked(permission)
        switch permission {
        case .screenRecording:
            // The system prompt shows only the first time; after that
            // CGRequestScreenCaptureAccess does nothing, so go to Settings.
            // macOS asks to quit and reopen when the switch goes on; come
            // back to this panel if that happens soon.
            defaults.set(Date(), forKey: Self.resumeKey)
            let firstTime = !defaults.bool(forKey: "PermissionsScreenPrompted")
            defaults.set(true, forKey: "PermissionsScreenPrompted")
            if !CGRequestScreenCaptureAccess(), !firstTime { openSettings(permission) }
            refresh()
        case .accessibility:
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
            let firstTime = !defaults.bool(forKey: "PermissionsAXPrompted")
            defaults.set(true, forKey: "PermissionsAXPrompted")
            if !AXIsProcessTrustedWithOptions([key: firstTime] as CFDictionary), !firstTime {
                openSettings(permission)
            }
            watchForAccessibility()
        case .voice:
            ask {
                if AVCaptureDevice.authorizationStatus(for: .audio) == .notDetermined {
                    _ = await AVCaptureDevice.requestAccess(for: .audio)
                }
                if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                    _ = await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                        SFSpeechRecognizer.requestAuthorization { _ in continuation.resume() }
                    }
                }
            }
        case .folders:
            ask {
                var answers = UserDefaults.standard.dictionary(forKey: Self.foldersKey) as? [String: Bool] ?? [:]
                for name in Self.folderNames {
                    // Blocks until the person answers that folder's prompt.
                    let ok = await Task.detached { Self.canRead(name) }.value
                    answers[name] = ok
                    UserDefaults.standard.set(answers, forKey: Self.foldersKey)
                }
            }
        }
    }

    /// Runs a request whose system prompt shows over the panel, keeping the
    /// panel open until it's answered.
    private func ask(_ body: @escaping @MainActor () async -> Void) {
        guard !isAsking else { return }
        isAsking = true
        Task { @MainActor in
            await body()
            // The click that answered the prompt is still being handled.
            try? await Task.sleep(nanoseconds: 250_000_000)
            self.isAsking = false
            self.folders = self.foldersState()
            self.refresh()
            self.onAnswered()
        }
    }

    /// Set by AppModel: gives the panel focus back after a prompt.
    var onAnswered: () -> Void = {}
    /// Set by AppModel: opens the setup again where it was.
    var onResumeSetup: () -> Void = {}
    /// Set by AppModel (`needs`): opens the panel on these rows.
    var onNeed: ([Permission], String) -> Void = { _, _ in }

    /// For tools without the model: open Permissions on these rows.
    func need(_ permissions: [Permission], reason: String) {
        onNeed(permissions, reason)
    }

    /// Accessibility is switched on in System Settings, usually with the
    /// panel closed: say so when it happens.
    private func watchForAccessibility() {
        watchUntil = Date().addingTimeInterval(180)
        Task { @MainActor in
            while Date() < self.watchUntil {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if AXIsProcessTrusted() {
                    self.watchUntil = .distantPast
                    self.refresh()
                    if self.defaults.bool(forKey: Self.setupShownKey), !self.setupDone {
                        // Switched on from the setup: carry on with it.
                        self.onResumeSetup()
                    } else {
                        HUD.shared.show("Eddeh can click and paste for you now", symbol: "checkmark.circle.fill")
                    }
                    return
                }
            }
        }
    }

    func openSettings(_ permission: Permission?) {
        let address = permission?.settingsAddress ?? "x-apple.systempreferences:com.apple.preference.security"
        if let url = URL(string: address) { NSWorkspace.shared.open(url) }
    }

    func markAsked(_ permission: Permission) {
        var asked = Set(defaults.stringArray(forKey: Self.askedKey) ?? [])
        asked.insert(permission.rawValue)
        defaults.set(Array(asked), forKey: Self.askedKey)
    }

    private func wasAsked(_ permission: Permission) -> Bool {
        (defaults.stringArray(forKey: Self.askedKey) ?? []).contains(permission.rawValue)
    }

    // MARK: When the panel opens

    /// Marks the rows a tool needs, with the line that says why.
    func flag(_ permissions: [Permission], reason: String) {
        flagged = Set(permissions)
        self.reason = reason
        setupMode = false
    }

    func clearFlags() {
        flagged = []
        reason = nil
    }

    /// The first launch shows the setup once. After a relaunch for Screen
    /// Recording that started here, the panel comes back.
    func shouldOpenAtLaunch() -> Bool {
        if !defaults.bool(forKey: Self.setupShownKey) {
            defaults.set(true, forKey: Self.setupShownKey)
            setupStep = 0
            setupMode = true
            return true
        }
        if let at = defaults.object(forKey: Self.resumeKey) as? Date {
            defaults.removeObject(forKey: Self.resumeKey)
            refresh()
            guard Date().timeIntervalSince(at) < 15 * 60 else { return false }
            setupMode = !setupDone
            return true
        }
        return false
    }

    /// Reopen Eddeh so Screen Recording applies, and come back here.
    func relaunch() {
        defaults.set(Date(), forKey: Self.resumeKey)
        MenuBarApps.relaunch()
    }

    /// For the debug hooks: forget the first launch and the answers kept.
    func resetForTesting() {
        for key in [Self.setupShownKey, Self.askedKey, Self.foldersKey, Self.resumeKey, Self.setupDoneKey,
                    "PermissionsAXPrompted", "PermissionsScreenPrompted", "PermissionsSetupStep"] {
            defaults.removeObject(forKey: key)
        }
        folders = .notAsked
        setupStep = 0
        refresh()
    }
}
