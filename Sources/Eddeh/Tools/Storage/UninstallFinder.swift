import Foundation

// MARK: What an uninstall would move

/// One thing that would go to the Trash with an app: the app itself, its
/// settings file, a cache folder.
struct UninstallPiece: Identifiable, Equatable, Sendable {
    var id: String { path }
    let path: String
    /// What it is, in a word or two: "Settings", "Cache", "App data".
    let kind: String
    /// Ticked when the list shows. Everything in the Library folder is;
    /// what lies elsewhere (a hidden folder in the home, /Users/Shared)
    /// isn't, since other tools may use it too.
    let byDefault: Bool
    /// Its size; nil until it is measured.
    var bytes: Int64?
}

/// What removing one app takes: the app, what it left in the Library
/// folder, and what lies where only an administrator can move it.
struct UninstallPlan: Equatable, Sendable {
    /// The app's bundle.
    let app: String
    let name: String
    let bundle: String
    let version: String
    /// The app first, then its leftovers, Library folders first.
    var pieces: [UninstallPiece]
    /// Found in /Library, for every user of the Mac: Eddeh leaves these
    /// (moving them needs an administrator) and names them.
    var leftInPlace: [UninstallPiece]
    /// Without Full Disk Access, apps' containers weren't looked into:
    /// macOS would ask, or refuse.
    let containersSkipped: Bool
}

/// Finds what an app keeps outside its bundle, the way an uninstaller
/// does: folders and files named by its bundle id in the Library folder,
/// folders named by the app's own names where apps use names, and the
/// Storage catalog's places for the app. It only reads; AppUninstall does
/// the moving, to the Trash.
///
/// It errs on the side of leaving things. A name another installed app
/// also uses is not the app's; com.vendor.App.helper is the app's, but
/// not when com.vendor.App.helper is an installed app of its own (Chrome
/// and com.google.Chrome.canary); a maker's shared folder (Adobe, Google,
/// Microsoft, a team's shared group container) is never taken; nothing in
/// iCloud or a cloud drive is taken, since the Trash there deletes from
/// the cloud too.
struct UninstallFinder {
    let home: String
    /// Folders apps are installed in.
    var appFolders: [String]
    /// Eddeh has Full Disk Access: containers can be looked into.
    let fullAccess: Bool
    /// The Storage catalog, for the app's known places.
    var catalog: StorageCatalog = .shared
    /// Where the system-wide folders are; "" on a Mac. Tests point it at
    /// a made-up folder.
    var root = ""

    init(home: String, fullAccess: Bool, root: String = "") {
        self.home = home
        self.fullAccess = fullAccess
        self.root = root
        appFolders = [root + "/Applications", root + "/Applications/Utilities", home + "/Applications"]
    }

    // MARK: Which apps may be removed

    /// Why Eddeh won't remove this app, or nil if it will.
    static func refusal(app: String, bundle: String, eddeh: String?) -> String? {
        let lower = bundle.lowercased()
        if !app.hasSuffix(".app") { return "This isn't an app." }
        if app.hasPrefix("/System/") || lower.hasPrefix("com.apple.") {
            return "This app is part of macOS, so it stays."
        }
        if let eddeh, lower == eddeh.lowercased() {
            return "Eddeh can't remove itself. Quit it and drag it from Applications to the Trash."
        }
        return nil
    }

    // MARK: The plan

    /// What removing the app at this path would take, or nil if it isn't
    /// an app. Sizes are left for later (`measure`).
    func plan(app rawApp: String) -> UninstallPlan? {
        let app = Self.normalized(rawApp)
        guard app.hasSuffix(".app"), Self.isOwnFolder(app) else { return nil }
        let info = Self.info(app)
        let file = String((app as NSString).lastPathComponent.dropLast(4))
        let bundle = (info["CFBundleIdentifier"] as? String ?? "")
        let name = (info["CFBundleDisplayName"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? file
        let version = info["CFBundleShortVersionString"] as? String ?? ""
        var plan = UninstallPlan(app: app, name: name, bundle: bundle, version: version,
                                 pieces: [UninstallPiece(path: app, kind: "The app", byDefault: true)],
                                 leftInPlace: [], containersSkipped: !fullAccess)
        guard !bundle.isEmpty else { return plan }

        let others = installedApps(besides: app)
        let target = Target(bundle: bundle, info: info, file: file, others: others)
        var found: [UninstallPiece] = []
        var system: [UninstallPiece] = []

        let library = home + "/Library"
        // [folder, what it holds, matched by names too]
        let places: [(String, String, Bool)] = [
            ("Application Support", "App data", true),
            ("Caches", "Cache", true),
            ("Logs", "Logs", true),
            ("HTTPStorages", "Website data", false),
            ("WebKit", "Website data", false),
            ("Cookies", "Website data", false),
            ("Saved Application State", "Saved windows", false),
            ("Preferences", "Settings", false),
            ("Preferences/ByHost", "Settings", false),
            ("Application Scripts", "Scripts", false),
            ("LaunchAgents", "Starts at login", false),
        ]
        for (folder, kind, byName) in places {
            for path in matches(in: library + "/" + folder, target, byName: byName) {
                found.append(UninstallPiece(path: path, kind: kind, byDefault: true))
            }
        }
        if fullAccess {
            for path in matches(in: library + "/Containers", target, byName: false) {
                found.append(UninstallPiece(path: path, kind: "Sandbox container", byDefault: true))
            }
            for path in matches(in: library + "/Group Containers", target, byName: false) {
                found.append(UninstallPiece(path: path, kind: "Shared container", byDefault: true))
            }
        }
        for path in crashReports(in: library + "/Logs/DiagnosticReports", target) {
            found.append(UninstallPiece(path: path, kind: "Crash report", byDefault: true))
        }
        // Hidden folders in the home and the XDG ones: often a command line
        // tool's, which may outlive the app. Shown, not ticked.
        for folder in [home, home + "/.config", home + "/.cache", home + "/.local/share"] {
            for name in Self.names(in: folder) ?? [] {
                if folder == home, !name.hasPrefix(".") { continue }
                let bare = name.hasPrefix(".") ? String(name.dropFirst()) : name
                guard target.isName(bare) || target.isID(bare) else { continue }
                found.append(UninstallPiece(path: folder + "/" + name, kind: "Settings outside Library", byDefault: false))
            }
        }
        // The catalog's places for this app.
        for (path, kind) in catalogPlaces(target) {
            if path.hasPrefix(home + "/") {
                found.append(UninstallPiece(path: path, kind: kind, byDefault: path.hasPrefix(library + "/")))
            } else if path.hasPrefix(root + "/Library/") {
                system.append(UninstallPiece(path: path, kind: kind, byDefault: false))
            } else if path.hasPrefix(root + "/Users/Shared/") {
                found.append(UninstallPiece(path: path, kind: kind, byDefault: false))
            }
        }
        // For every user: left in place, named.
        let wide = root + "/Library"
        let systemPlaces: [(String, String, Bool)] = [
            ("Application Support", "App data", true),
            ("Caches", "Cache", false),
            ("Logs", "Logs", false),
            ("Preferences", "Settings", false),
            ("LaunchAgents", "Starts at login", false),
            ("LaunchDaemons", "Runs in the background", false),
            ("PrivilegedHelperTools", "Helper", false),
        ]
        for (folder, kind, byName) in systemPlaces {
            for path in matches(in: wide + "/" + folder, target, byName: byName) {
                system.append(UninstallPiece(path: path, kind: kind, byDefault: false))
            }
        }

        plan.pieces += Self.outermost(found.filter { !Self.isCloud($0.path, home: home) && $0.path != app })
            .sorted { Self.order($0, $1, library: library) }
        plan.leftInPlace = Self.outermost(system).sorted { $0.path < $1.path }
        return plan
    }

    /// Adds every piece's size, one at a time (`each` is called after each).
    static func measure(_ pieces: [UninstallPiece], each: (Int, Int64) -> Void) {
        for (index, piece) in pieces.enumerated() {
            each(index, size(of: piece.path))
        }
    }

    // MARK: Matching

    /// The app being removed, and what tells its folders from others'.
    struct Target {
        let bundle: String
        /// Its names, folded ("googlechrome"): four letters and up, used by
        /// no other installed app, not a maker's or a generic word.
        let names: Set<String>
        /// The program's own name, for crash reports ("Slack").
        let executable: String
        /// Other installed apps' bundle ids, lowercased.
        let others: Set<String>

        init(bundle: String, info: [String: Any], file: String, others: [String: [String]]) {
            self.bundle = bundle.lowercased()
            executable = info["CFBundleExecutable"] as? String ?? ""
            self.others = Set(others.keys)
            let taken = Set(others.values.flatMap { $0 })
            var names: Set<String> = []
            let last = bundle.split(separator: ".").last.map(String.init) ?? ""
            for raw in [file, info["CFBundleName"] as? String ?? "", info["CFBundleDisplayName"] as? String ?? "",
                        executable, last] {
                let folded = UninstallFinder.fold(raw)
                if folded.count >= 4, !UninstallFinder.genericWords.contains(folded), !taken.contains(folded) {
                    names.insert(folded)
                }
            }
            self.names = names
        }

        /// A name that is the bundle id, or one of its helpers'
        /// (com.vendor.App.helper), without a team or group in front and an
        /// ending such as .plist. A helper's id that is another installed
        /// app's (com.google.Chrome.canary) is that app's.
        func isID(_ raw: String) -> Bool {
            let key = UninstallFinder.idKey(raw)
            if key == bundle { return true }
            guard key.hasPrefix(bundle + ".") else { return false }
            for other in others where other.count > bundle.count && (key == other || key.hasPrefix(other + ".")) {
                return false
            }
            return true
        }

        func isName(_ raw: String) -> Bool {
            let folded = UninstallFinder.fold(raw)
            return !folded.isEmpty && names.contains(folded)
        }
    }

    /// The entries of a folder that are the app's.
    private func matches(in folder: String, _ target: Target, byName: Bool) -> [String] {
        (Self.names(in: folder) ?? []).compactMap { name in
            let path = folder + "/" + name
            if name.hasPrefix(".") { return nil }
            if target.isID(name) || (byName && Self.isOwnFolder(path) && target.isName(name)) { return path }
            return nil
        }
    }

    /// Crash reports by the program's name: "Slack_2026-12-01-101010_Mac.ips",
    /// "Slack-2026-12-01-101010.ips".
    private func crashReports(in folder: String, _ target: Target) -> [String] {
        let program = target.executable
        guard program.count >= 4 else { return [] }
        return (Self.names(in: folder) ?? []).compactMap { name in
            guard name.hasPrefix(program + "_") || name.hasPrefix(program + "-") else { return nil }
            let ending = (name as NSString).pathExtension
            return ["ips", "crash", "spin", "hang", "diag"].contains(ending) ? folder + "/" + name : nil
        }
    }

    /// The catalog's places for the app, when the catalog names it and no
    /// other app of the same entry is installed (Word's places are
    /// Office's while Excel is there). A place counts only when its own
    /// name is one of the app's names or carries its bundle id, so a
    /// maker's folder (Adobe, Google/GoogleUpdater) stays.
    private func catalogPlaces(_ target: Target) -> [(String, String)] {
        guard let spec = catalog.items.first(where: { $0.bundles.contains { $0.lowercased() == target.bundle } })
        else { return [] }
        let siblings = spec.bundles.map { $0.lowercased() }.filter { $0 != target.bundle }
        if siblings.contains(where: { target.others.contains($0) }) { return [] }
        var extra = Set([spec.name].map(Self.fold))
        for name in spec.names { extra.insert(Self.fold(name)) }
        extra = extra.filter { $0.count >= 4 && !Self.genericWords.contains($0) }
        var found: [(String, String)] = []
        for place in spec.places {
            if place.fullAccess && !fullAccess { continue }
            for path in expand(place.path) {
                let last = (path as NSString).lastPathComponent
                let bare = last.hasPrefix(".") ? String(last.dropFirst()) : last
                let folded = Self.fold(bare)
                guard path.lowercased().contains(target.bundle) || target.names.contains(folded)
                        || extra.contains(folded) else { continue }
                var words = catalog.kinds[place.kind] ?? [:]
                words.merge(spec.kinds[place.kind] ?? [:]) { $1 }
                found.append((path, words["name"] ?? "App data"))
            }
        }
        return found
    }

    /// A catalog path that exists: ~ for the home, * in its last name.
    private func expand(_ pattern: String) -> [String] {
        var path = pattern
        if path.hasPrefix("$TMPDIR") { return [] }
        if path == "~" { return [] }
        if path.hasPrefix("~/") { path = home + "/" + path.dropFirst(2) } else { path = root + path }
        path = Self.normalized(path)
        let folder = (path as NSString).deletingLastPathComponent
        let last = (path as NSString).lastPathComponent
        if folder.contains("*") { return [] }
        if !last.contains("*") { return Self.exists(path) ? [path] : [] }
        return (Self.names(in: folder) ?? []).filter { name in
            !name.hasPrefix(".") && fnmatch(last, name, 0) == 0
        }.map { folder + "/" + $0 }
    }

    /// Every installed app but this one: bundle id, lowercased, and its
    /// folded names.
    private func installedApps(besides app: String) -> [String: [String]] {
        var found: [String: [String]] = [:]
        func note(_ path: String) {
            guard path != app else { return }
            let info = Self.info(path)
            guard let bundle = info["CFBundleIdentifier"] as? String else { return }
            let file = String((path as NSString).lastPathComponent.dropLast(4))
            let names = [file, info["CFBundleName"] as? String ?? "", info["CFBundleDisplayName"] as? String ?? "",
                         info["CFBundleExecutable"] as? String ?? ""].map(Self.fold).filter { !$0.isEmpty }
            found[bundle.lowercased(), default: []] += names
        }
        for folder in appFolders {
            for name in Self.names(in: folder) ?? [] {
                let path = folder + "/" + name
                if name.hasSuffix(".app") {
                    note(path)
                } else if Self.isOwnFolder(path) {
                    // A suite's folder: Microsoft Office, Adobe Photoshop 2025.
                    for inner in Self.names(in: path) ?? [] where inner.hasSuffix(".app") { note(path + "/" + inner) }
                }
            }
        }
        return found
    }

    // MARK: Words

    /// Lowercased letters and digits only: "Brave-Browser" and "Brave
    /// Browser" fold the same.
    static func fold(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map(Character.init))
    }

    /// "UBF8T346G9.com.vendor.App.plist" → "com.vendor.app".
    static func idKey(_ raw: String) -> String {
        var name = raw
        for ending in [".plist", ".savedState", ".binarycookies"] where name.hasSuffix(ending) {
            name.removeLast(ending.count)
        }
        name = withoutTeam(name)
        if name.hasPrefix("group.") { name.removeFirst("group.".count) }
        return name.lowercased()
    }

    /// "UBF8T346G9.com.vendor.app" without the developer team in front.
    static func withoutTeam(_ name: String) -> String {
        let start = Array(name.utf8.prefix(11))
        guard start.count == 11, start[10] == UInt8(ascii: "."),
              start[..<10].allSatisfy({ ($0 >= 65 && $0 <= 90) || ($0 >= 48 && $0 <= 57) }) else { return name }
        return String(name.dropFirst(11))
    }

    /// Names that say what a folder is, or whose it is as a maker, not
    /// which app: never taken by name.
    static let genericWords: Set<String> = [
        "app", "apps", "application", "applications", "mac", "macos", "osx", "desktop", "client", "helper",
        "agent", "launcher", "shared", "data", "cache", "caches", "logs", "support", "common", "default",
        "user", "users", "library", "plugins", "plugin", "update", "updater", "updates", "settings", "config",
        "local", "share", "temp", "tools", "electron", "apple", "google", "microsoft", "adobe", "mozilla",
        "jetbrains", "github", "amazon", "facebook", "meta", "icloud", "cloud", "music", "photos", "mail",
        "notes", "books", "news", "home", "maps", "calendar", "contacts", "messages", "preview", "finder",
        "safari", "siri", "keychain", "keychains", "containers", "group", "browser", "player", "studio", "code",
        "pro", "lite", "free", "beta", "setup", "installer", "uninstaller", "service", "services", "daemon",
    ]

    // MARK: Files

    /// iCloud and cloud drives: the Trash there deletes from the cloud.
    static func isCloud(_ path: String, home: String) -> Bool {
        path.hasPrefix(home + "/Library/CloudStorage/") || path.hasPrefix(home + "/Library/Mobile Documents/")
    }

    /// Only the outermost of paths inside each other.
    static func outermost(_ pieces: [UninstallPiece]) -> [UninstallPiece] {
        var kept: [UninstallPiece] = []
        var seen: Set<String> = []
        for piece in pieces.sorted(by: { $0.path.count < $1.path.count }) {
            if seen.contains(piece.path) { continue }
            if kept.contains(where: { piece.path.hasPrefix($0.path + "/") }) { continue }
            seen.insert(piece.path)
            kept.append(piece)
        }
        return kept
    }

    /// Ticked ones first, the Library's in a fixed order of folders.
    private static func order(_ a: UninstallPiece, _ b: UninstallPiece, library: String) -> Bool {
        if a.byDefault != b.byDefault { return a.byDefault }
        return a.path.localizedStandardCompare(b.path) == .orderedAscending
    }

    static func info(_ app: String) -> [String: Any] {
        guard let data = FileManager.default.contents(atPath: app + "/Contents/Info.plist"),
              let read = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        else { return [:] }
        return read
    }

    static func names(in folder: String) -> [String]? {
        (try? FileManager.default.contentsOfDirectory(atPath: folder))?.sorted()
    }

    static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// A folder itself, not a link to one.
    static func isOwnFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    static func normalized(_ path: String) -> String {
        var parts: [Substring] = []
        for part in path.split(separator: "/") {
            if part == "." { continue }
            if part == ".." {
                if !parts.isEmpty { parts.removeLast() }
                continue
            }
            parts.append(part)
        }
        return (path.hasPrefix("/") ? "/" : "") + parts.joined(separator: "/")
    }

    /// What a file or folder takes on the disk; links aren't followed and
    /// other disks aren't entered.
    static func size(of path: String) -> Int64 {
        var info = stat()
        guard lstat(path, &info) == 0 else { return 0 }
        var total = Int64(info.st_blocks) * 512
        guard (info.st_mode & S_IFMT) == S_IFDIR else { return total }
        let device = info.st_dev
        var stack = [path]
        while let folder = stack.popLast() {
            guard let names = try? FileManager.default.contentsOfDirectory(atPath: folder) else { continue }
            for name in names {
                let inner = folder + "/" + name
                var entry = stat()
                guard lstat(inner, &entry) == 0, entry.st_dev == device else { continue }
                total += Int64(entry.st_blocks) * 512
                if (entry.st_mode & S_IFMT) == S_IFDIR { stack.append(inner) }
            }
        }
        return total
    }
}
