import AppKit
import ApplicationServices
import AVFoundation
import Speech
import Security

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
    /// Screen Recording: macOS applies it only after Eddeh reopens. Only
    /// while the Eddeh that asked is still running.
    case needsRelaunch
    /// Screen Recording: asked before, Eddeh has reopened since, and it is
    /// still off. Allow asks once more (`clearOldAnswer`).
    case stillOff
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
    var setupSteps: Int { setupList.count + 2 }
    /// The setup's pages: every permission on the first launch, only the
    /// ones macOS turned off when it opens again (`setupAgain`).
    @Published private(set) var setupList: [Permission] = Permission.allCases
    /// The setup opened because macOS dropped what was allowed before (a
    /// copy signed another way, such as the download after a build), not
    /// on the first launch: its welcome says so.
    @Published private(set) var setupAgain = false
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
    /// This copy's designated requirement, as when the answers were kept.
    private static let signatureKey = "PermissionsSignature"
    /// What was allowed at the last look, to see what macOS took away.
    private static let allowedKey = "PermissionsAllowed"      // [rawValue]
    private static let setupListKey = "PermissionsSetupList"  // [rawValue]
    private static let setupAgainKey = "PermissionsSetupAgain"
    private static let folderNames = ["Desktop", "Documents", "Downloads"]

    /// Read from disk only when the panel opens and after asking.
    private var folders: PermissionState = .notAsked
    private var liveTimer: Timer?
    private var watchUntil = Date.distantPast
    /// Asked since this Eddeh started.
    private var askedNow: Set<Permission> = []
    /// Times Screen Recording was asked for and stayed off after a reopen.
    private static let screenTriesKey = "PermissionsScreenTries"
    /// Clearing the old answer didn't help: say how to do it by hand.
    var needsRemovingByHand: Bool { defaults.integer(forKey: Self.screenTriesKey) >= 2 }

    /// What was allowed when this copy last ran, read before anything is
    /// checked (nil: never recorded, an Eddeh from before 2026-12-22).
    private var allowedBefore: Set<Permission>?
    /// macOS ties every permission to the app's signature. Another one
    /// (the website's download after a build of the team's, or the other
    /// way round) is a new app to it: everything is off again.
    private(set) var signatureChanged = false

    private init() {
        allowedBefore = (defaults.stringArray(forKey: Self.allowedKey))
            .map { Set($0.compactMap(Permission.init(rawValue:))) }
        if let list = defaults.stringArray(forKey: Self.setupListKey) {
            let pages = list.compactMap(Permission.init(rawValue:))
            if !pages.isEmpty { setupList = pages }
        }
        setupAgain = defaults.bool(forKey: Self.setupAgainKey)
        checkSignature()
        // Reads the folders only when this same copy was allowed them
        // before: a read the person never allowed shows macOS's prompt,
        // with no word from Eddeh first (it did on 2026-12-22).
        folders = foldersState()
        refresh()
    }

    /// Answers kept by a copy signed another way say nothing about this
    /// one: drop them, so no folder is read at launch and the setup asks
    /// again with Eddeh's own words first.
    private func checkSignature() {
        let current = Self.ownSignature()
        let saved = defaults.string(forKey: Self.signatureKey)
        guard saved != current || current == nil else { return }
        let hadRecord = allowedBefore != nil
        let foldersWereAllowed = (defaults.dictionary(forKey: Self.foldersKey) as? [String: Bool])
            .map { answers in Self.folderNames.allSatisfy { answers[$0] == true } } ?? false
        if allowedBefore == nil {
            // An older Eddeh kept no record: what it asked for and the
            // folders it was given stand for what was allowed.
            var before = Set((defaults.stringArray(forKey: Self.askedKey) ?? []).compactMap(Permission.init(rawValue:)))
            before.remove(.folders)
            if foldersWereAllowed { before.insert(.folders) }
            allowedBefore = before
        } else if foldersWereAllowed {
            allowedBefore?.insert(.folders)
        }
        // An older Eddeh kept no signature: a switch that was on and is off
        // now says this copy is signed another way too. Without that sign
        // it is most likely the same copy, updated.
        let before = allowedBefore ?? []
        let offNow = (before.contains(.accessibility) && !AXIsProcessTrusted())
            || (before.contains(.screenRecording) && !CGPreflightScreenCaptureAccess())
        signatureChanged = saved != nil || offNow
        // No folder is read until the person allows them to this copy:
        // macOS may hold them for another signature, and then a read shows
        // its prompt with no word from Eddeh.
        defaults.removeObject(forKey: Self.foldersKey)
        if signatureChanged || current == nil {
            // macOS will show its prompts again: Allow should ask, not send
            // the person to System Settings, and Screen Recording isn't
            // waiting for a reopen.
            for key in [Self.askedKey, Self.screenTriesKey] {
                defaults.removeObject(forKey: key)
            }
        }
        if let current { defaults.set(current, forKey: Self.signatureKey) }
        // Guessed from an older Eddeh's answers with nothing lost: no reason
        // to show the setup again.
        if !hadRecord, !signatureChanged { allowedBefore = [] }
        DebugHooks.note("permissions: signature \(saved == nil ? "first seen" : "changed"), \(signatureChanged ? "answers dropped" : "answers kept"), allowed before \(before.map(\.rawValue).sorted())")
    }

    /// The designated requirement of the running copy: what macOS checks a
    /// permission against.
    nonisolated static func ownSignature() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode else { return nil }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(staticCode, [], &requirement) == errSecSuccess,
              let requirement else { return nil }
        var text: CFString?
        guard SecRequirementCopyString(requirement, [], &text) == errSecSuccess, let text else { return nil }
        return text as String
    }

    /// The line while Screen Recording waits for a reopen.
    var relaunchText: String {
        needsRemovingByHand
            ? "Remove Eddeh with −, add it with +, then reopen it."
            : "Once it's on in System Settings, reopen Eddeh to finish."
    }

    /// The list in System Settings, for doing it by hand; from then on the
    /// row offers Reopen Eddeh.
    func openByHand() {
        markAsked(.screenRecording)
        defaults.set(Date(), forKey: Self.resumeKey)
        refresh()
        openSettings(.screenRecording)
    }

    /// The line for a Screen Recording that stayed off after a reopen.
    var stillOffText: String {
        needsRemovingByHand
            ? "Still off. In System Settings, remove Eddeh with −, then add it with +."
            : "Still off in macOS. Allow it once more."
    }

    func state(_ permission: Permission) -> PermissionState { states[permission] ?? .notAsked }
    func isAllowed(_ permission: Permission) -> Bool { state(permission) == .allowed }

    // MARK: Status

    func refresh() {
        var next: [Permission: PermissionState] = [:]
        if CGPreflightScreenCaptureAccess() {
            next[.screenRecording] = .allowed
            if defaults.object(forKey: Self.screenTriesKey) != nil { defaults.removeObject(forKey: Self.screenTriesKey) }
        } else if askedNow.contains(.screenRecording) {
            next[.screenRecording] = .needsRelaunch
        } else {
            // Asked by an Eddeh that has reopened since: reopening again
            // won't change it (Ahmed was stuck on "Reopen Eddeh", 2026-12-22).
            next[.screenRecording] = wasAsked(.screenRecording) ? .stillOff : .notAsked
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
        let allowed = Permission.allCases.filter { next[$0] == .allowed }.map(\.rawValue)
        if defaults.stringArray(forKey: Self.allowedKey) != allowed {
            defaults.set(allowed, forKey: Self.allowedKey)
        }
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

    /// `resume`: come back to this panel when macOS reopens Eddeh for
    /// Screen Recording.
    func request(_ permission: Permission, resume: Bool = true) {
        if state(permission) == .denied {
            openSettings(permission)
            return
        }
        let firstTime = !askedNow.contains(permission)
        markAsked(permission)
        switch permission {
        case .screenRecording:
            guard !CGPreflightScreenCaptureAccess() else { return refresh() }
            // macOS asks to quit and reopen when the switch goes on.
            if resume { defaults.set(Date(), forKey: Self.resumeKey) }
            // The system prompt shows once per answer kept; asked again by
            // this same Eddeh, go to the list in System Settings.
            guard firstTime else { return openSettings(permission) }
            defaults.set(defaults.integer(forKey: Self.screenTriesKey) + 1, forKey: Self.screenTriesKey)
            refresh()
            Task { @MainActor in
                let cleared = await Self.clearOldAnswer("ScreenCapture")
                if !CGRequestScreenCaptureAccess(), !cleared { self.openSettings(permission) }
                self.refresh()
            }
        case .accessibility:
            guard !AXIsProcessTrusted() else { return refresh() }
            watchForAccessibility()
            guard firstTime else { return openSettings(permission) }
            Task { @MainActor in
                let cleared = await Self.clearOldAnswer("Accessibility")
                let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                if !AXIsProcessTrustedWithOptions([key: true] as CFDictionary), !cleared {
                    self.openSettings(permission)
                }
            }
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

    /// macOS keeps an answer with the signature of the copy that got it.
    /// From a copy signed another way it still shows as a switch that is on
    /// in System Settings, but counts for nothing ("Failed to match existing
    /// code requirement" in its log), and turning it off and on doesn't
    /// help: it has to go before macOS asks again. So does a switch left
    /// off. Only Eddeh's own entry, only when this permission is off, and
    /// only when the person clicks Allow. No administrator needed.
    nonisolated private static func clearOldAnswer(_ service: String) async -> Bool {
        guard let id = Bundle.main.bundleIdentifier else { return false }
        let ok = await Task.detached { () -> Bool in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            process.arguments = ["reset", service, id]
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            do { try process.run() } catch { return false }
            process.waitUntilExit()
            return process.terminationStatus == 0
        }.value
        await DebugHooks.note("permissions: cleared the old \(service) answer: \(ok)")
        return ok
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
        askedNow.insert(permission)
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
            startSetup(Permission.allCases, again: false)
            return true
        }
        // What was allowed before and isn't now: macOS dropped it (another
        // signature, or its settings reset). Once, with Eddeh's reasons
        // first, for those only.
        let before = allowedBefore ?? []
        allowedBefore = nil
        let lost = Permission.allCases.filter { before.contains($0) && state($0) != .allowed }
        if !lost.isEmpty {
            defaults.removeObject(forKey: Self.resumeKey)
            DebugHooks.note("permissions: macOS turned off \(lost.map(\.rawValue)), setup again")
            startSetup(lost, again: true)
            return true
        }
        if let at = defaults.object(forKey: Self.resumeKey) as? Date {
            defaults.removeObject(forKey: Self.resumeKey)
            refresh()
            guard Date().timeIntervalSince(at) < 15 * 60 else { return false }
            setupMode = !setupDone
            // Reopen moved the setup on, but it's still off: back to its page.
            if setupMode, state(.screenRecording) == .stillOff,
               let page = setupList.firstIndex(of: .screenRecording), setupStep == page + 2 {
                setupStep = page + 1
            }
            return true
        }
        return false
    }

    /// Starts the setup on its welcome with these pages.
    func startSetup(_ pages: [Permission], again: Bool) {
        setupList = pages.isEmpty ? Permission.allCases : pages
        setupAgain = again
        defaults.set(setupList.map(\.rawValue), forKey: Self.setupListKey)
        defaults.set(again, forKey: Self.setupAgainKey)
        defaults.removeObject(forKey: Self.setupDoneKey)
        setupStep = 0
        setupMode = true
    }

    /// Reopen Eddeh so Screen Recording applies, and come back here.
    func relaunch() {
        defaults.set(Date(), forKey: Self.resumeKey)
        MenuBarApps.relaunch()
    }

    /// For the debug hooks: forget the first launch and the answers kept.
    func resetForTesting() {
        for key in [Self.setupShownKey, Self.askedKey, Self.foldersKey, Self.resumeKey, Self.setupDoneKey,
                    Self.screenTriesKey, "PermissionsSetupStep",
                    Self.setupListKey, Self.setupAgainKey] {
            defaults.removeObject(forKey: key)
        }
        folders = .notAsked
        askedNow = []
        setupStep = 0
        setupList = Permission.allCases
        setupAgain = false
        refresh()
    }
}
