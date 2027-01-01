import AppKit
import UniformTypeIdentifiers

/// Removes an app with what it left on the Mac, from the Storage panel
/// (2026-12-28: "remove an app with its leftovers, inside Storage", one
/// of six tools Ahmed said yes to). It shows what would go first, every piece with a
/// tick, and moves only what is ticked, and only to the Trash: nothing is
/// deleted, Undo puts everything back while the panel is open, and the
/// Trash's Put Back after. UninstallFinder finds the pieces.
@MainActor
final class AppUninstall: ObservableObject {
    static let shared = AppUninstall()

    enum Phase: Equatable {
        case finding
        case ready
        case moving
        case done
    }

    /// The app being removed, while the panel shows it.
    @Published private(set) var plan: UninstallPlan?
    /// Why this app can't be removed here; the panel says it in place of
    /// the list.
    @Published private(set) var refusal: String?
    @Published private(set) var phase: Phase = .finding
    /// The pieces that will go.
    @Published var ticked: Set<String> = []
    /// The app, or one of its own helpers, is running.
    @Published private(set) var isRunning = false
    /// After the move: what went and what didn't.
    @Published private(set) var outcome: Outcome?

    struct Moved: Equatable, Sendable {
        let original: String
        let trashed: URL
        let bytes: Int64
    }

    struct Outcome: Equatable, Sendable {
        var moved: [Moved] = []
        /// Paths with what stopped them.
        var failed: [(path: String, reason: String)] = []
        /// macOS kept Eddeh from changing an app (App Management).
        var needsAppManagement = false
        var undone = false

        static func == (a: Outcome, b: Outcome) -> Bool {
            a.moved == b.moved && a.failed.map(\.path) == b.failed.map(\.path)
                && a.needsAppManagement == b.needsAppManagement && a.undone == b.undone
        }
    }

    private var measuring: Task<Void, Never>?
    private var watching: Task<Void, Never>?
    private var forgotten: StorageResult?
    /// The panel's model while a move runs, to keep the panel open under
    /// macOS's questions.
    private var holder: AppModel?

    private init() {}

    var isShowing: Bool { plan != nil || refusal != nil }

    /// The size of what is ticked; nil while any of it is being measured.
    var tickedBytes: Int64? {
        guard let plan else { return nil }
        var total: Int64 = 0
        for piece in plan.pieces where ticked.contains(piece.path) {
            guard let bytes = piece.bytes else { return nil }
            total += bytes
        }
        return total
    }

    // MARK: Which apps

    /// Whether Storage offers Uninstall for this app: not one of macOS's,
    /// not Eddeh.
    static func canOffer(_ app: String) -> Bool {
        if let known = offerable[app] { return known }
        let bundle = Bundle(path: app)?.bundleIdentifier ?? ""
        let answer = !bundle.isEmpty
            && UninstallFinder.refusal(app: app, bundle: bundle, eddeh: Bundle.main.bundleIdentifier) == nil
        offerable[app] = answer
        return answer
    }

    private static var offerable: [String: Bool] = [:]

    // MARK: Showing it

    /// Shows what removing the app would take, in the Storage panel.
    func begin(app: String) {
        close()
        let bundle = Bundle(path: app)?.bundleIdentifier ?? ""
        if let reason = UninstallFinder.refusal(app: app, bundle: bundle, eddeh: Bundle.main.bundleIdentifier) {
            refusal = reason
            plan = UninstallPlan(app: app, name: Self.title(of: app), bundle: bundle, version: "", pieces: [],
                                 leftInPlace: [], containersSkipped: false)
            phase = .ready
            return
        }
        phase = .finding
        plan = UninstallPlan(app: app, name: Self.title(of: app), bundle: bundle, version: "", pieces: [],
                             leftInPlace: [], containersSkipped: false)
        let home = FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
        measuring = Task.detached(priority: .userInitiated) {
            let full = StorageScanner.hasFullAccess(home: home)
            let found = UninstallFinder(home: home, fullAccess: full).plan(app: app)
            await MainActor.run {
                let store = AppUninstall.shared
                guard store.plan?.app == app, store.phase == .finding else { return }
                guard let found else {
                    store.refusal = "This app is no longer there."
                    store.phase = .ready
                    return
                }
                store.plan = found
                store.ticked = Set(found.pieces.filter(\.byDefault).map(\.path))
                store.phase = .ready
                store.watchRunning()
            }
            guard let found else { return }
            UninstallFinder.measure(found.pieces) { index, bytes in
                Task { @MainActor in
                    let store = AppUninstall.shared
                    guard store.plan?.app == app, var plan = store.plan, index < plan.pieces.count,
                          plan.pieces[index].path == found.pieces[index].path else { return }
                    plan.pieces[index].bytes = bytes
                    store.plan = plan
                }
            }
        }
    }

    /// Back to the list. A finished move stays in the Trash.
    func close() {
        guard phase != .moving else { return }
        measuring?.cancel()
        measuring = nil
        watching?.cancel()
        watching = nil
        plan = nil
        refusal = nil
        outcome = nil
        ticked = []
        isRunning = false
        phase = .finding
    }

    func toggle(_ piece: UninstallPiece) {
        guard phase == .ready else { return }
        if ticked.contains(piece.path) { ticked.remove(piece.path) } else { ticked.insert(piece.path) }
    }

    /// The system's chooser on Applications, for an app the list doesn't
    /// show (it lists only what is 50 MB and up).
    func choose(model: AppModel) {
        guard !model.holdsPanelOpen else { return }
        model.activateForTyping()
        model.holdsPanelOpen = true
        let chooser = NSOpenPanel()
        chooser.canChooseFiles = true
        chooser.canChooseDirectories = false
        chooser.allowsMultipleSelection = false
        chooser.treatsFilePackagesAsDirectories = false
        chooser.allowedContentTypes = [.application]
        chooser.directoryURL = URL(fileURLWithPath: "/Applications", isDirectory: true)
        chooser.prompt = "Choose"
        chooser.message = "Choose an app to remove with what it left. Eddeh shows what goes before anything moves."
        chooser.level = NSWindow.Level(rawValue: NSWindow.Level.statusBar.rawValue + 1)
        chooser.begin { response in
            MainActor.assumeIsolated {
                model.holdsPanelOpen = false
                if response == .OK, let url = chooser.url {
                    AppUninstall.shared.begin(app: url.standardizedFileURL.path)
                }
                if model.popoverIsVisible { model.openPopover() }
            }
        }
    }

    // MARK: A running app

    /// The app's own processes: it, and helpers inside its bundle.
    private func running() -> [NSRunningApplication] {
        guard let plan else { return [] }
        return NSWorkspace.shared.runningApplications.filter { running in
            if let bundle = running.bundleIdentifier, bundle.lowercased() == plan.bundle.lowercased() { return true }
            guard let path = running.bundleURL?.standardizedFileURL.path else { return false }
            return path == plan.app || path.hasPrefix(plan.app + "/")
        }
    }

    /// Looks every second whether the app runs, while the list shows.
    private func watchRunning() {
        watching?.cancel()
        isRunning = !running().isEmpty
        watching = Task { @MainActor in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard plan != nil, phase == .ready else { continue }
                let now = !running().isEmpty
                if now != isRunning { isRunning = now }
            }
        }
    }

    /// Asks the app to quit, as its own Quit would.
    func quitApp() {
        for app in running() { app.terminate() }
    }

    // MARK: Moving

    /// Moves what is ticked to the Trash, the app last so a failure on it
    /// leaves the rest moved and says so.
    func moveToTrash(model: AppModel?) {
        guard phase == .ready, refusal == nil, let plan, !ticked.isEmpty else { return }
        isRunning = !running().isEmpty
        guard !isRunning else { return }
        phase = .moving
        // macOS may ask whether Eddeh may change other apps: the panel
        // stays open under the question.
        holder = model
        model?.holdsPanelOpen = true
        let pieces = plan.pieces.filter { ticked.contains($0.path) }
            .sorted { a, b in a.path != plan.app && b.path == plan.app }
        Task.detached(priority: .userInitiated) {
            var outcome = Outcome()
            let uid = getuid()
            for piece in pieces {
                if piece.path.contains("/Library/LaunchAgents/") {
                    // Stopped first, so nothing keeps running from the Trash.
                    Self.launchctl(["bootout", "gui/\(uid)", piece.path])
                }
                do {
                    var trashed: NSURL?
                    try FileManager.default.trashItem(at: URL(fileURLWithPath: piece.path), resultingItemURL: &trashed)
                    if let url = trashed as URL? {
                        outcome.moved.append(Moved(original: piece.path, trashed: url, bytes: piece.bytes ?? 0))
                    }
                } catch {
                    let blocked = Self.isPermission(error)
                    if blocked && piece.path == plan.app { outcome.needsAppManagement = true }
                    outcome.failed.append((piece.path, blocked ? "macOS didn't allow it." : error.localizedDescription))
                }
            }
            let finished = outcome
            await MainActor.run {
                let store = AppUninstall.shared
                let outcome = finished
                if let model = store.holder {
                    model.holdsPanelOpen = false
                    if model.popoverIsVisible { model.openPopover() }
                }
                store.holder = nil
                store.outcome = outcome
                store.phase = .done
                if outcome.moved.contains(where: { $0.original == plan.app }) {
                    store.forgotten = StorageScan.shared.forget(app: plan.app)
                }
                DebugHooks.note("uninstall: \(plan.bundle) moved \(outcome.moved.count) (\(Storage.bytes(outcome.moved.reduce(0) { $0 + $1.bytes }))), failed \(outcome.failed.count)\(outcome.needsAppManagement ? ", needs App Management" : "")")
            }
        }
    }

    /// Puts everything that went back where it was, unless something new
    /// took its place.
    func undo() {
        guard phase == .done, var outcome, !outcome.undone else { return }
        let uid = getuid()
        var failed: [(path: String, reason: String)] = []
        for moved in outcome.moved.reversed() {
            if FileManager.default.fileExists(atPath: moved.original) {
                failed.append((moved.original, "Something new is in its place."))
                continue
            }
            do {
                try FileManager.default.moveItem(at: moved.trashed, to: URL(fileURLWithPath: moved.original))
                if moved.original.contains("/Library/LaunchAgents/") {
                    Self.launchctl(["bootstrap", "gui/\(uid)", moved.original])
                }
            } catch {
                failed.append((moved.original, error.localizedDescription))
            }
        }
        outcome.undone = true
        outcome.failed = failed
        self.outcome = outcome
        if let forgotten, failed.isEmpty { StorageScan.shared.putBack(forgotten) }
        forgotten = nil
        DebugHooks.note("uninstall: undone, \(failed.count) not put back")
    }

    func openAppManagement() {
        SystemSettings.open("x-apple.systempreferences:com.apple.preference.security?Privacy_AppBundles")
    }

    // MARK: Helpers

    static func title(of app: String) -> String {
        let name = (app as NSString).lastPathComponent
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    nonisolated private static func isPermission(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteNoPermissionError { return true }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError, underlying.domain == NSPOSIXErrorDomain,
           underlying.code == Int(EPERM) || underlying.code == Int(EACCES) {
            return true
        }
        return error.domain == NSPOSIXErrorDomain && (error.code == Int(EPERM) || error.code == Int(EACCES))
    }

    nonisolated private static func launchctl(_ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/launchctl")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }

    // MARK: Debug hooks

    /// uninstall plan <app path>: finds and measures, then writes
    /// /tmp/eddeh-uninstall.json (moves nothing). uninstall open <app
    /// path>: the Storage panel with it. uninstall state: writes what shows.
    /// uninstall run / undo: only for a test app whose bundle id starts
    /// with app.eddeh.test. (scripts/uninstall/make-test-app.sh), so a hook
    /// can never remove a real app. uninstall close.
    func debug(_ arg: String, _ rest: String, model: AppModel) async {
        let path = (rest as NSString).expandingTildeInPath
        switch arg {
        case "plan", "open":
            if arg == "open" {
                model.go(.storage)
                model.openPopover()
            }
            begin(app: path)
            for _ in 0..<600 {
                if phase != .finding, tickedBytes != nil || plan?.pieces.isEmpty != false { break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            writeState()
        case "run":
            guard let plan, plan.bundle.lowercased().hasPrefix("app.eddeh.test.") else {
                DebugHooks.note("uninstall: run refused, only for a test app (app.eddeh.test.*)")
                return
            }
            moveToTrash(model: model)
            for _ in 0..<100 where phase == .moving { try? await Task.sleep(nanoseconds: 100_000_000) }
            writeState()
        case "undo":
            guard let plan, plan.bundle.lowercased().hasPrefix("app.eddeh.test.") else { return }
            undo()
            writeState()
        case "tick":
            if let piece = plan?.pieces.first(where: { $0.path == path }) { toggle(piece) }
            writeState()
        case "close":
            close()
        default:
            writeState()
        }
    }

    private func writeState() {
        var out: [String: Any] = ["phase": "\(phase)", "running": isRunning]
        if let refusal { out["refusal"] = refusal }
        if let plan {
            out["app"] = plan.app
            out["bundle"] = plan.bundle
            out["name"] = plan.name
            out["version"] = plan.version
            out["containersSkipped"] = plan.containersSkipped
            out["pieces"] = plan.pieces.map { piece -> [String: Any] in
                ["path": piece.path, "kind": piece.kind, "ticked": ticked.contains(piece.path),
                 "byDefault": piece.byDefault, "bytes": piece.bytes ?? -1]
            }
            out["leftInPlace"] = plan.leftInPlace.map { ["path": $0.path, "kind": $0.kind] }
            out["tickedBytes"] = tickedBytes ?? -1
        }
        if let outcome {
            out["moved"] = outcome.moved.map { ["original": $0.original, "trashed": $0.trashed.path] }
            out["failed"] = outcome.failed.map { ["path": $0.path, "reason": $0.reason] }
            out["needsAppManagement"] = outcome.needsAppManagement
            out["undone"] = outcome.undone
        }
        if let data = try? JSONSerialization.data(withJSONObject: out, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: "/tmp/eddeh-uninstall.json"))
        }
        DebugHooks.note("uninstall: \(phase), \(plan?.pieces.count ?? 0) pieces, \(ticked.count) ticked, \(plan?.leftInPlace.count ?? 0) left in place\(refusal.map { ", refused: \($0)" } ?? "")")
    }
}
