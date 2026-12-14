import Foundation

// MARK: What a scan gives

/// A folder or file that makes up a part, and its size.
struct StoragePlaceSize: Codable, Sendable, Equatable {
    let path: String
    let bytes: Int64
    /// What the folder is, where its own name doesn't say: a simulator's
    /// device and system ("iPhone 15 Pro, iOS 17.2").
    var label: String? = nil
}

/// One part of an item: Chrome's cache, a project folder's node_modules.
struct StoragePart: Codable, Sendable, Equatable, Identifiable {
    var id: String { key }
    let key: String
    let name: String
    /// "safe" (comes back by itself), "care" (comes back, at a cost) or
    /// "keep".
    let clear: String
    let what: String
    /// How to clear it, where there is a way worth saying.
    let how: String
    let bytes: Int64
    /// How many folders matched (33 extensions, 17 node_modules).
    let count: Int
    /// What of it lies in folders changed in the last days the part's
    /// kind names (a project worked on this week): not counted as safe
    /// to clear. nil in a result from before 2026-12-13.
    let recent: Int64?
    /// The largest folders of the part, at most five.
    let places: [StoragePlaceSize]

    /// What of it is safe to clear, for a part that is.
    var safeBytes: Int64 { clear == "safe" ? max(bytes - (recent ?? 0), 0) : 0 }

    // scan.py writes the same result, with these names.
    enum CodingKeys: String, CodingKey {
        case key, name, clear, what, how, bytes, count, recent
        case places = "where"
    }
}

/// An app, a tool or a folder, with everything of it added up.
struct StorageEntry: Codable, Sendable, Equatable, Identifiable {
    let id: String
    let name: String
    /// "apps", "developer", "files", "system" or "other".
    let group: String
    let about: String
    /// The app's bundle, for its icon.
    let app: String?
    let symbol: String?
    /// A folder of the person's own files.
    let folder: Bool
    /// That folder's path.
    let path: String?
    let bytes: Int64
    /// What of it is safe to clear.
    let safe: Int64
    let parts: [StoragePart]
}

/// A local snapshot on the startup disk that keeps deleted files: Time
/// Machine's or another backup app's. macOS doesn't say how much one
/// holds.
struct StorageSnapshot: Codable, Sendable, Equatable {
    let name: String
    /// "Time Machine", else the name's first three parts ("com.bombich.ccc").
    let owner: String

    /// The Data volume's snapshots, from diskutil, which touches no other
    /// volume (tmutil opens every mounted one, which with a network share
    /// makes macOS ask). Apple's own short-lived ones are left out. nil
    /// when diskutil gave no answer.
    static func read() -> [StorageSnapshot]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = ["apfs", "listSnapshots", "/System/Volumes/Data", "-plist"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let listing = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
        else { return nil }
        return (listing["Snapshots"] as? [[String: Any]] ?? []).compactMap { entry in
            let name = (entry["SnapshotName"] as? String) ?? (entry["Name"] as? String) ?? ""
            return owner(of: name).map { StorageSnapshot(name: name, owner: $0) }
        }
    }

    /// Whose a snapshot is, by its reverse-DNS name; nil for Apple's own
    /// and for names that aren't reverse-DNS.
    static func owner(of name: String) -> String? {
        guard name.range(of: "^[A-Za-z0-9-]+(\\.[A-Za-z0-9_-]+){2,}", options: .regularExpression) != nil
        else { return nil }
        if name.hasPrefix("com.apple.TimeMachine.") { return "Time Machine" }
        if name.hasPrefix("com.apple.") { return nil }
        return name.split(separator: ".").prefix(3).joined(separator: ".")
    }
}

/// The startup disk's container, as diskutil counts it.
struct StorageVolumes: Codable, Sendable, Equatable {
    let total: Int64
    /// Free in the container, without what macOS could free.
    let free: Int64
    /// The System, Preboot, Recovery and VM volumes.
    let system: Int64
    /// The Data volume: everything else on the Mac.
    let data: Int64

    static func read() -> StorageVolumes? {
        guard let listing = plist(["apfs", "list", "-plist"]), let root = plist(["info", "-plist", "/"]),
              let container = (root["APFSContainerReference"] as? String) ?? (root["ParentWholeDisk"] as? String)
        else { return nil }
        for entry in listing["Containers"] as? [[String: Any]] ?? [] {
            guard entry["ContainerReference"] as? String == container else { continue }
            var system: Int64 = 0
            var data: Int64 = 0
            for volume in entry["Volumes"] as? [[String: Any]] ?? [] {
                let used = number(volume["CapacityInUse"])
                if (volume["Roles"] as? [String] ?? []).contains("Data") { data += used } else { system += used }
            }
            return StorageVolumes(total: number(entry["CapacityCeiling"]), free: number(entry["CapacityFree"]),
                                  system: system, data: data)
        }
        return nil
    }

    private static func number(_ value: Any?) -> Int64 {
        (value as? NSNumber)?.int64Value ?? 0
    }

    private static func plist(_ arguments: [String]) -> [String: Any]? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/diskutil")
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }
}

/// Everything a scan found.
struct StorageResult: Codable, Sendable, Equatable {
    var date: Date?
    /// Eddeh had Full Disk Access, so nothing was left out.
    let fullAccess: Bool
    /// Desktop, Documents and Downloads were read.
    let folders: Bool
    /// Names of what macOS keeps Eddeh out of.
    let leftOut: [String]
    /// Apps' private containers were left out.
    let containersLeftOut: Bool
    let files: Int
    /// Folders that refused to be read.
    let denied: Int
    let seconds: Double
    /// Places walked.
    let units: Int
    let counted: Int64
    let safe: Int64
    /// What APFS clones (a Finder duplicate, a copy made with cp -c)
    /// would have added a second time: counted once. nil in a result from
    /// before 2026-12-13.
    let clones: Int64?
    let items: [StorageEntry]
    var volumes: StorageVolumes?
    /// Local snapshots that keep deleted files on the disk. nil when
    /// they weren't read.
    var snapshots: [StorageSnapshot]?

    enum CodingKeys: String, CodingKey {
        case date, fullAccess, folders, leftOut, containersLeftOut, files, denied, seconds, units, counted, safe,
             clones, items, snapshots
        case volumes = "disk"
    }
}

// MARK: The scan

/// Adds up what is on the Mac by what it is, from StorageCatalog: the
/// catalog's own places first, then every app, every folder apps keep
/// data in (shared out by whose it is), and the folders in the home.
/// scripts/storage/scan.py is the same steps in Python; keep the two in
/// step.
///
/// It only reads: it lists folders and adds up file sizes, and opens no
/// file but apps' Info.plist. Without Full Disk Access it stays out of
/// every place macOS would ask about or refuse and names what it left
/// out.
final class StorageScanner: @unchecked Sendable {
    struct Options: Sendable {
        var home: String
        /// Also /Applications, /Library and the like (off in tests on a
        /// made-up home).
        var systemRoots = true
        var fullAccess: Bool
        /// Desktop, Documents and Downloads may be read.
        var folders: Bool
        /// $TMPDIR.
        var temporary: String?
    }

    struct Progress: Sendable {
        let done: Int
        let total: Int
        let files: Int
        /// What is counted so far, every couple of seconds.
        let snapshot: StorageResult?
    }

    static let concurrentUnits = 5
    static let promptingFolders: Set<String> = ["Desktop", "Documents", "Downloads"]
    static let weakWords: Set<String> = ["app", "mac", "macos", "osx", "desktop", "client", "helper", "agent",
                                         "launcher", "ios", "shared"]
    /// An app's updater keeps its downloads beside the app's own cache.
    static let updaterEndings = [".shipit", "-updater"]
    static let categoryPrefix = "public.app-category."
    /// A file this large or larger is asked whether it is an APFS clone.
    static let cloneCheckFrom: Int64 = 16384
    /// The CACHEDIR.TAG signature (bford.info/cachedir), and what Cargo
    /// and Swift Package Manager write under it: only theirs say "this is
    /// a build".
    static let cacheTagSignature = Array("Signature: 8a477f597d28d172789f06886806bc55".utf8)
    static let buildToolTags = [Array("cargo".utf8), Array("Swift Package Manager".utf8)]

    /// Reading this file is refused, with no question asked, unless the
    /// app has Full Disk Access.
    static func hasFullAccess(home: String) -> Bool {
        let descriptor = open(home + "/Library/Application Support/com.apple.TCC/TCC.db", O_RDONLY)
        guard descriptor >= 0 else { return false }
        close(descriptor)
        return true
    }

    private final class Item {
        let id: String
        var name: String
        var group: String
        var about: String
        var app: String?
        var symbol: String?
        var folder = false
        var path: String?
        var clear = "keep"
        var what = ""
        var kinds: [String: [String: String]] = [:]
        var parts: [String: Tally] = [:]

        init(id: String, name: String, group: String, about: String) {
            self.id = id
            self.name = name
            self.group = group
            self.about = about
        }
    }

    private struct Tally {
        var bytes: Int64 = 0
        var count = 0
        /// What lies in folders changed within the kind's recentDays.
        var recent: Int64 = 0
        var places: [String: Int64] = [:]
    }

    /// A place to walk, for one item.
    private struct Unit: Sendable {
        let path: String
        let item: String
        let kind: String
        let rules: [StorageRule]
        /// Places inside it that belong to another unit, or to nobody yet.
        var exclude: Set<String> = []
        /// How many folders down the deepest of those is.
        var excludeDepth = 0
    }

    private struct InstalledApp {
        let name: String
        let path: String
        /// Its App Store category without "public.app-category.", every
        /// kind of game as "games"; "" when the app names none.
        let category: String
    }

    private struct LinkID: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    private struct CloneID: Hashable {
        let device: dev_t
        let clone: UInt64
    }

    /// Bytes for one part from one folder.
    private struct Slot {
        let kind: String
        let origin: String
        var bytes: Int64 = 0
        /// The latest change (contents or status, seconds since 1970)
        /// of a folder a rule matched, or of anything under it.
        var newest: Double = 0

        mutating func touch(_ info: stat) {
            newest = max(newest, StorageScanner.changed(info))
        }
    }

    /// Where a folder being walked stands: its levels under the unit
    /// (kept only while a placed rule could still match), and the slot
    /// its files add to.
    private struct Frame {
        var levels: [String]
        var tracking: Bool
        var slot: Int
        var matched: Bool
    }

    private let catalog: StorageCatalog
    private let options: Options
    private let flag: LargeFileScanner.Flag

    // The plan: written by one thread before the walks start.
    private var items: [String: Item] = [:]
    private var units: [Unit] = []
    private var claimed: Set<String> = []
    private var leftOut: Set<String> = []
    private var containersLeftOut = false
    private var byBundle: [String: String] = [:]
    private var byName: [String: String] = [:]
    private var appleNames: Set<String> = []
    private var apps: [String: InstalledApp] = [:]
    private var appNames: [String: String] = [:]
    private var rootPaths: Set<String> = []

    // The walks: behind the lock.
    private let lock = NSLock()
    private var seenLinks: Set<LinkID> = []
    private var seenClones: Set<CloneID> = []
    private var cloneBytes: Int64 = 0
    private var files = 0
    private var denied = 0
    private var done = 0
    private var lastSnapshot = Date()
    private var started = Date()
    /// When the scan began, for "older:" and recent changes.
    private let now = Date().timeIntervalSince1970

    init(catalog: StorageCatalog = .shared, options: Options, flag: LargeFileScanner.Flag) {
        self.catalog = catalog
        self.options = options
        self.flag = flag
    }

    // MARK: Paths

    private func expand(_ path: String) -> String? {
        if path.hasPrefix("$TMPDIR") {
            guard options.systemRoots, let temporary = options.temporary, !temporary.isEmpty else { return nil }
            return Self.normalized(temporary + "/" + String(path.dropFirst("$TMPDIR".count)))
        }
        if path == "~" { return options.home }
        if path.hasPrefix("~/") { return Self.normalized(options.home + "/" + String(path.dropFirst(2))) }
        return options.systemRoots ? Self.normalized(path) : nil
    }

    /// Without "." and "..", doubled or trailing slashes.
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

    /// The paths a pattern with * in its names stands for. As in a shell,
    /// * doesn't match a name that starts with a dot.
    private static func glob(_ pattern: String) -> [String] {
        var found = [pattern.hasPrefix("/") ? "" : "."]
        for part in pattern.split(separator: "/").map(String.init) {
            var next: [String] = []
            for base in found {
                if !part.contains("*") {
                    next.append(base + "/" + part)
                    continue
                }
                let names = (try? FileManager.default.contentsOfDirectory(atPath: base.isEmpty ? "/" : base)) ?? []
                for name in names.sorted() where matches(part, name) {
                    if name.hasPrefix("."), !part.hasPrefix(".") { continue }
                    next.append(base + "/" + name)
                }
            }
            found = next
        }
        return found
    }

    private static func matches(_ pattern: String, _ name: String) -> Bool {
        fnmatch(pattern, name, 0) == 0
    }

    /// There is something at the path (a link counts, wherever it leads).
    private static func exists(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0
    }

    /// A folder, or a link to one.
    private static func isFolder(_ path: String) -> Bool {
        var info = stat()
        return stat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    /// A folder itself, not a link to one.
    private static func isOwnFolder(_ path: String) -> Bool {
        var info = stat()
        return lstat(path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFDIR
    }

    private static func names(in folder: String) -> [String]? {
        (try? FileManager.default.contentsOfDirectory(atPath: folder))?.sorted()
    }

    // MARK: The catalog

    /// A part's name, what it is and whether it can go: the shared kind,
    /// with the item's own words over it.
    private func words(_ item: Item, _ key: String) -> [String: String] {
        if key.hasPrefix("b:") {
            return ["name": String(key.dropFirst(2)), "clear": item.clear, "what": item.what]
        }
        var merged = catalog.kinds[key] ?? [:]
        merged.merge(item.kinds[key] ?? [:]) { $1 }
        return merged
    }

    /// The item with this id, made if there is none yet.
    private func item(_ id: String, name: String, group: String, about: String = "",
                      folder: Bool = false, path: String? = nil) -> Item {
        if let found = items[id] { return found }
        let made = Item(id: id, name: name, group: group, about: about)
        made.folder = folder
        made.path = path
        items[id] = made
        return made
    }

    private func loadItems() {
        for spec in catalog.items {
            let made = item(spec.id, name: spec.name, group: spec.group, about: spec.about, folder: spec.folder)
            made.symbol = spec.symbol
            made.clear = spec.clear
            made.what = spec.what
            made.kinds = spec.kinds
            for bundle in spec.bundles { byBundle[bundle.lowercased()] = spec.id }
            for name in spec.names { byName[name.lowercased()] = spec.id }
        }
    }

    private static func title(of app: String) -> String {
        String((app as NSString).lastPathComponent.dropLast(4))
    }

    /// Notes an app: its bundle id, the names its folders may carry and
    /// its App Store category, from its Info.plist. Returns the bundle id.
    @discardableResult
    private func register(_ path: String) -> String {
        var info: [String: Any] = [:]
        if let data = FileManager.default.contents(atPath: path + "/Contents/Info.plist"),
           let read = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any] {
            info = read
        }
        let title = Self.title(of: path)
        var bundle = (info["CFBundleIdentifier"] as? String ?? "").lowercased()
        if bundle.isEmpty { bundle = "app." + title.lowercased() }
        if apps[bundle] == nil {
            var category = (info["LSApplicationCategoryType"] as? String ?? "").lowercased()
            if category.hasPrefix(Self.categoryPrefix) { category.removeFirst(Self.categoryPrefix.count) }
            if category.hasSuffix("-games") { category = "games" }
            apps[bundle] = InstalledApp(name: title, path: path, category: category)
        }
        if appNames[title.lowercased()] == nil { appNames[title.lowercased()] = bundle }
        // What the app may call its folders: its short name, its shown
        // name, its program's name.
        for key in ["CFBundleName", "CFBundleDisplayName", "CFBundleExecutable"] {
            let other = (info[key] as? String ?? "").lowercased()
            if other.count >= 3, !Self.weakWords.contains(other), appNames[other] == nil { appNames[other] = bundle }
        }
        return bundle
    }

    private func indexApps() {
        var roots = [options.home + "/Applications"]
        if options.systemRoots {
            roots += ["/Applications", "/Applications/Utilities", "/System/Applications",
                      "/System/Applications/Utilities"]
        }
        for root in roots {
            for name in Self.names(in: root) ?? [] {
                let path = root + "/" + name
                if name.hasSuffix(".app") {
                    register(path)
                } else if Self.isOwnFolder(path) {
                    // A folder of apps (a suite's folder, Setapp).
                    for inner in Self.names(in: path) ?? [] where inner.hasSuffix(".app") {
                        register(path + "/" + inner)
                    }
                }
            }
        }
    }

    /// The item for an installed app: the catalog's if it knows the app by
    /// its bundle id or by its name, else one of its own, with a line about
    /// it from its App Store category.
    private func appItem(_ bundle: String) -> Item {
        let app = apps[bundle]
        let found: Item
        if let id = byBundle[bundle] ?? app.flatMap({ byName[$0.name.lowercased()] }), let known = items[id] {
            found = known
        } else {
            let category = app?.category ?? ""
            found = item("app:" + bundle, name: app?.name ?? bundle,
                         group: catalog.categoryGroups[category] ?? "apps",
                         about: catalog.categories[category] ?? "")
        }
        if found.app == nil { found.app = app?.path }
        return found
    }

    private var macOS: Item {
        item("macos-services", name: "macOS services", group: "system")
    }

    /// Whose data a folder in Application Support, Caches, Containers and
    /// the like is, from its name.
    private func owner(_ folder: String) -> Item {
        var name = folder
        if name.hasSuffix(".savedState") { name.removeLast(".savedState".count) }
        name = Self.withoutTeam(name)
        if name.hasPrefix("group.") { name.removeFirst("group.".count) }
        for ending in Self.updaterEndings where name.count > ending.count && name.lowercased().hasSuffix(ending) {
            name.removeLast(ending.count)
        }
        let key = name.lowercased()
        if let id = byBundle[key], let found = items[id] { return found }
        if let id = byName[key], let found = items[id] { return found }
        if apps[key] != nil { return appItem(key) }
        if let bundle = appNames[key] { return appItem(bundle) }
        // A helper or extension: com.vendor.App.Helper belongs to com.vendor.App.
        var best: String?
        for bundle in Array(byBundle.keys) + Array(apps.keys) where key.hasPrefix(bundle + ".") {
            if let current = best, current.count >= bundle.count { continue }
            best = bundle
        }
        if let best {
            if let id = byBundle[best], let found = items[id] { return found }
            return appItem(best)
        }
        if key.hasPrefix("com.apple.") || key == "apple" || key == "cloudkit" || key == "siri"
            || appleNames.contains(name) {
            return macOS
        }
        let words = key.split(separator: ".").map(String.init)
        let named = name.split(separator: ".").map(String.init)
        var short = key
        var pretty = name
        if words.count >= 3, named.count == words.count, Self.isShortWord(words[0]) {
            let index = Self.weakWords.contains(words[words.count - 1]) ? words.count - 2 : words.count - 1
            short = words[index]
            pretty = named[index]
        }
        return item("x:" + short, name: pretty, group: "apps", about: catalog.words["left"] ?? "")
    }

    /// A maker's folder (Application Support/Blackmagic Design) can hold a
    /// folder per app. One that carries an installed app's bundle id or
    /// name goes to that app. Apple's own apps are left out: their names
    /// (Music, Photos, Mail) are also what apps call their folders.
    private func shareOut(_ folder: String, _ root: StorageRoot) {
        guard Self.isOwnFolder(folder) else { return }
        for name in Self.names(in: folder) ?? [] {
            let path = folder + "/" + name
            if claimed.contains(path) || !Self.isOwnFolder(path) { continue }
            let key = name.lowercased()
            var match: String?
            if apps[key] != nil {
                match = key
            } else if key.count >= 4 {
                match = appNames[key]
            }
            guard let bundle = match, !bundle.hasPrefix("com.apple.") else { continue }
            add(path, appItem(bundle), root.kind, root.rules)
        }
    }

    /// "UBF8T346G9.com.vendor.app" without the developer team in front.
    private static func withoutTeam(_ name: String) -> String {
        let start = Array(name.utf8.prefix(11))
        guard start.count == 11, start[10] == UInt8(ascii: "."),
              start[..<10].allSatisfy({ ($0 >= 65 && $0 <= 90) || ($0 >= 48 && $0 <= 57) }) else { return name }
        return String(name.dropFirst(11))
    }

    /// "com", "org", "io": two to six small letters.
    private static func isShortWord(_ word: String) -> Bool {
        (2...6).contains(word.utf8.count) && word.utf8.allSatisfy { $0 >= 97 && $0 <= 122 }
    }

    // MARK: What to walk

    private func add(_ path: String, _ item: Item, _ kind: String, _ rules: [StorageRule] = []) {
        units.append(Unit(path: path, item: item.id, kind: kind, rules: rules))
    }

    @discardableResult
    private func addApp(_ path: String) -> Item {
        let entry = appItem(register(path))
        add(path, entry, "app")
        return entry
    }

    private func plan() {
        loadItems()
        indexApps()
        let system = macOS
        for root in catalog.roots {
            appleNames.formUnion(root.skipWithoutFullAccess)
            if let path = expand(root.path) { rootPaths.insert(path) }
        }

        // The catalog's own places first: they claim their paths.
        for spec in catalog.items {
            guard let entry = items[spec.id] else { continue }
            for place in spec.places {
                guard let pattern = expand(place.path) else { continue }
                let candidates = pattern.contains("*") ? Self.glob(pattern) : [pattern]
                for found in candidates {
                    let path = Self.normalized(found)
                    if claimed.contains(path) || !Self.exists(path) { continue }
                    claimed.insert(path)
                    let asks = Self.promptingFolders.contains((path as NSString).lastPathComponent)
                        && (path as NSString).deletingLastPathComponent == options.home
                    if (place.fullAccess && !options.fullAccess) || (asks && !options.folders) {
                        leftOut.insert(entry.name)
                        continue
                    }
                    add(path, entry, place.kind, place.rules)
                }
            }
        }

        for root in catalog.roots {
            guard let base = expand(root.path), Self.isFolder(base) else { continue }
            if root.fullAccess && !options.fullAccess {
                if root.type == "appdata" {
                    claimed.insert(base)
                    containersLeftOut = true
                }
                continue
            }
            guard let names = Self.names(in: base) else { continue }
            let skip: Set<String> = options.fullAccess ? [] : Set(root.skipWithoutFullAccess)
            for name in names {
                let path = base + "/" + name
                if claimed.contains(path) || name == ".DS_Store" || name == ".localized" { continue }
                switch root.type {
                case "apps":
                    if name.hasSuffix(".app") {
                        addApp(path)
                    } else if Self.isOwnFolder(path) {
                        // A folder in Applications: a suite's apps, or a
                        // game with its data beside it. The apps in it are
                        // apps; the rest goes to the one app it holds, else
                        // to an item named after the folder.
                        let owners = (Self.names(in: path) ?? []).filter { $0.hasSuffix(".app") }
                            .map { addApp(path + "/" + $0) }
                        let entry: Item
                        if let first = owners.first, owners.allSatisfy({ $0 === first }) {
                            entry = first
                        } else {
                            entry = item("folder:" + name, name: name, group: "apps",
                                         about: catalog.words["appFolder"] ?? "", folder: true, path: path)
                        }
                        add(path, entry, "appfiles")
                    }
                case "appdata":
                    if skip.contains(name) { continue }
                    let entry = owner(name)
                    if entry === system, !options.fullAccess, base.hasSuffix("Application Support") { continue }
                    let lower = name.lowercased()
                    if Self.updaterEndings.contains(where: { lower.hasSuffix($0) }), !entry.id.hasPrefix("x:") {
                        add(path, entry, "updates")
                    } else {
                        if entry.id.hasPrefix("x:"), !root.fullAccess { shareOut(path, root) }
                        add(path, entry, root.kind, root.rules)
                    }
                case "bucket":
                    if rootPaths.contains(path) { continue }
                    if base == options.home + "/Library", name == "Application Support" || name == "Caches" { continue }
                    guard let bucket = items[root.item] else { continue }
                    var label = name
                    if root.item == "hidden-other" { label = "~/" + String(path.dropFirst(options.home.count + 1)) }
                    add(path, bucket, "b:" + label)
                case "home":
                    if name == "Library" || name == "Applications" || rootPaths.contains(path) { continue }
                    if name.hasPrefix(".") {
                        add(path, item("hidden-other", name: "Hidden folders in your home", group: "developer"),
                            "b:~/" + name)
                    } else if Self.isOwnFolder(path) {
                        let entry = item("home:" + name, name: name, group: "files", about: "A folder in your home.",
                                         folder: true, path: path)
                        add(path, entry, "files", catalog.ruleSets["projects"] ?? [])
                    } else {
                        add(path, item("home:", name: "Loose files in your home", group: "files", folder: true), "files")
                    }
                default:
                    break
                }
            }
            claimed.insert(base)
        }

        // A unit never walks into a place that belongs to another one.
        let everything = claimed.union(units.map(\.path)).sorted()
        for index in units.indices {
            let prefix = units[index].path + "/"
            var low = 0
            var high = everything.count
            while low < high {
                let middle = (low + high) / 2
                if everything[middle] < prefix { low = middle + 1 } else { high = middle }
            }
            var inside: Set<String> = []
            var depth = 0
            let skipped = prefix.utf8.count
            while low < everything.count, everything[low].hasPrefix(prefix) {
                let path = everything[low]
                inside.insert(path)
                depth = max(depth, path.utf8.dropFirst(skipped).reduce(1) { $1 == UInt8(ascii: "/") ? $0 + 1 : $0 })
                low += 1
            }
            units[index].exclude = inside
            units[index].excludeDepth = depth
        }
    }

    // MARK: Walking

    /// A file's allocated size. A file with several names (hard links)
    /// counts once on the whole Mac, and so does a family of APFS clones
    /// that still share all their blocks.
    private func size(of info: stat, at path: @autoclosure () -> String) -> Int64 {
        if info.st_nlink > 1 {
            let link = LinkID(device: info.st_dev, inode: info.st_ino)
            lock.lock()
            let isNew = seenLinks.insert(link).inserted
            lock.unlock()
            if !isNew { return 0 }
        }
        let bytes = Int64(info.st_blocks) * 512
        if bytes >= Self.cloneCheckFrom, info.st_nlink == 1, let clone = Self.cloneID(path()) {
            lock.lock()
            defer { lock.unlock() }
            if !seenClones.insert(CloneID(device: info.st_dev, clone: clone)).inserted {
                cloneBytes += bytes
                return 0
            }
        }
        return bytes
    }

    /// The clone id of a file that shares every block with another, else
    /// nil (also where the volume can't say). getattrlist's extended
    /// common attributes come back in the fork group (sys/attr.h:
    /// ATTR_CMNEXT_CLONEID 0x100, ATTR_CMNEXT_EXT_FLAGS 0x200,
    /// EF_SHARES_ALL_BLOCKS 0x40; FSOPT_NOFOLLOW | FSOPT_ATTR_CMN_EXTENDED).
    static func cloneID(_ path: String) -> UInt64? {
        var wanted = attrlist()
        wanted.bitmapcount = 5 // ATTR_BIT_MAP_COUNT
        wanted.forkattr = 0x100 | 0x200
        var buffer = [UInt8](repeating: 0, count: 32)
        let answer = buffer.withUnsafeMutableBytes { raw in
            getattrlist(path, &wanted, raw.baseAddress, raw.count, UInt32(0x1 | 0x20))
        }
        guard answer == 0 else { return nil }
        // A length, then the clone id and the flags, packed.
        return buffer.withUnsafeBytes { raw -> UInt64? in
            let length = raw.loadUnaligned(fromByteOffset: 0, as: UInt32.self)
            let clone = raw.loadUnaligned(fromByteOffset: 4, as: UInt64.self)
            let flags = raw.loadUnaligned(fromByteOffset: 12, as: UInt64.self)
            guard length >= 20, flags & 0x40 != 0 else { return nil }
            return clone
        }
    }

    /// When a file or folder last changed, its contents or its status.
    static func changed(_ info: stat) -> Double {
        Double(max(info.st_mtimespec.tv_sec, info.st_ctimespec.tv_sec))
    }

    private func count(files more: Int, denied refused: Int) -> Int {
        lock.lock()
        defer { lock.unlock() }
        files += more
        denied += refused
        return files
    }

    private static func name(of entry: UnsafeMutablePointer<FTSENT>) -> String {
        guard let path = entry.pointee.fts_path else { return "" }
        return String(cString: path + (Int(entry.pointee.fts_pathlen) - Int(entry.pointee.fts_namelen)))
    }

    private static func path(of entry: UnsafeMutablePointer<FTSENT>) -> String {
        guard let path = entry.pointee.fts_path else { return "" }
        return String(cString: path)
    }

    /// A rule's condition: atoms joined by "|" (any) and "," (all).
    /// "child:<name>": the folder holds <name>. "sibling:<name>": <name>
    /// is beside it. "buildtag": it holds a CACHEDIR.TAG that Cargo or
    /// Swift Package Manager wrote. "older:<days>": it hasn't changed
    /// (its own contents or status) for that many days.
    private func holds(_ condition: String?, _ entry: UnsafeMutablePointer<FTSENT>) -> Bool {
        guard let condition, !condition.isEmpty else { return true }
        let path = Self.path(of: entry)
        return condition.split(separator: ",").allSatisfy { all in
            all.split(separator: "|").contains { holds(atom: String($0), path, entry.pointee.fts_statp) }
        }
    }

    private func holds(atom: String, _ path: String, _ info: UnsafeMutablePointer<stat>?) -> Bool {
        let what = atom.prefix { $0 != ":" }
        let name = atom.count > what.count ? String(atom.dropFirst(what.count + 1)) : ""
        switch what {
        case "child":
            return FileManager.default.fileExists(atPath: path + "/" + name)
        case "sibling":
            return FileManager.default.fileExists(atPath: (path as NSString).deletingLastPathComponent + "/" + name)
        case "buildtag":
            return Self.isBuildTag(path + "/CACHEDIR.TAG")
        case "older":
            guard let info, let days = Double(name) else { return false }
            return Self.changed(info.pointee) < now - days * 86400
        default:
            return true
        }
    }

    /// A CACHEDIR.TAG that a build tool wrote. Backup tools honour the
    /// tag too, and people put it on folders they keep (a VM, Downloads),
    /// so only Cargo's and Swift Package Manager's count.
    static func isBuildTag(_ path: String) -> Bool {
        let descriptor = open(path, O_RDONLY)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var head = [UInt8](repeating: 0, count: 512)
        let count = head.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
        guard count > 0 else { return false }
        let text = Array(head.prefix(count))
        guard text.starts(with: cacheTagSignature) else { return false }
        return buildToolTags.contains { tag in
            text.count >= tag.count && (0...(text.count - tag.count)).contains { text[$0..<($0 + tag.count)].elementsEqual(tag) }
        }
    }

    /// The part a placed rule gives the folder or file `name` under the
    /// levels `above`.
    private func placed(_ rules: [StorageRule], above: [String], name: String,
                        entry: UnsafeMutablePointer<FTSENT>) -> String? {
        let depth = above.count + 1
        search: for rule in rules where rule.levels.count == depth {
            for index in 0..<depth {
                let text = index < above.count ? above[index] : name
                if rule.wild[index] {
                    if !Self.matches(rule.levels[index], text) { continue search }
                } else if rule.levels[index] != text {
                    continue search
                }
            }
            if holds(rule.condition, entry) { return rule.kind }
        }
        return nil
    }

    /// Adds up everything under a unit's path, by part. What is under a
    /// folder a rule matched goes to that rule's part. Symbolic links are
    /// not followed, other disks not entered.
    private func walk(_ unit: Unit, tick: (Int) -> Void) -> (slots: [Slot], counts: [String: Int]) {
        var placed: [StorageRule] = []
        var anywhere: [String: StorageRule] = [:]
        for rule in unit.rules {
            if rule.anywhere { anywhere[rule.levels[0]] = rule } else { placed.append(rule) }
        }
        let deepest = placed.map(\.levels.count).max() ?? 0
        var slots = [Slot(kind: unit.kind, origin: unit.path)]
        var counts: [String: Int] = [:]
        var newFiles = 0
        var refused = 0

        var top = stat()
        guard lstat(unit.path, &top) == 0 else { return (slots, counts) }
        guard (top.st_mode & S_IFMT) == S_IFDIR else {
            slots[0].bytes += size(of: top, at: unit.path)
            slots[0].touch(top)
            tick(count(files: 1, denied: 0))
            return (slots, counts)
        }
        let device = top.st_dev
        let stream: UnsafeMutablePointer<FTS>? = unit.path.withCString { cPath in
            var paths: [UnsafeMutablePointer<CChar>?] = [strdup(cPath), nil]
            defer { free(paths[0]) }
            return fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil)
        }
        guard let stream else { return (slots, counts) }
        defer { fts_close(stream) }

        // frames[n] is the folder n levels under the unit that is being
        // read now; an entry at level n lies in frames[n - 1].
        var frames: [Frame] = []
        var seen = 0
        while let entry = fts_read(stream) {
            seen += 1
            if seen % 8192 == 0 {
                if flag.isCancelled { break }
                tick(count(files: newFiles, denied: refused))
                newFiles = 0
                refused = 0
            }
            let level = Int(entry.pointee.fts_level)
            switch Int32(entry.pointee.fts_info) {
            case FTS_D:
                if level <= 0 {
                    frames = [Frame(levels: [], tracking: true, slot: 0, matched: false)]
                    continue
                }
                guard level <= frames.count else {
                    _ = fts_set(stream, entry, FTS_SKIP)
                    continue
                }
                if let info = entry.pointee.fts_statp, info.pointee.st_dev != device {
                    _ = fts_set(stream, entry, FTS_SKIP)
                    continue
                }
                if level <= unit.excludeDepth, unit.exclude.contains(Self.path(of: entry)) {
                    _ = fts_set(stream, entry, FTS_SKIP)
                    continue
                }
                let parent = frames[level - 1]
                var frame = Frame(levels: [], tracking: false, slot: parent.slot, matched: parent.matched)
                if !parent.matched {
                    let canPlace = parent.tracking && parent.levels.count < deepest
                    if canPlace || !anywhere.isEmpty {
                        let name = Self.name(of: entry)
                        var found: String?
                        if canPlace {
                            found = self.placed(placed, above: parent.levels, name: name, entry: entry)
                            frame.levels = parent.levels + [name]
                            frame.tracking = true
                        }
                        if found == nil, let rule = anywhere[name], holds(rule.condition, entry) {
                            found = rule.kind
                        }
                        if let found {
                            counts[found, default: 0] += 1
                            var slot = Slot(kind: found, origin: Self.path(of: entry))
                            if let info = entry.pointee.fts_statp { slot.touch(info.pointee) }
                            slots.append(slot)
                            frame = Frame(levels: [], tracking: false, slot: slots.count - 1, matched: true)
                        }
                    }
                } else if let info = entry.pointee.fts_statp {
                    slots[parent.slot].touch(info.pointee)
                }
                if frames.count > level { frames.removeLast(frames.count - level) }
                frames.append(frame)
            case FTS_F:
                newFiles += 1
                guard level >= 1, level <= frames.count, let info = entry.pointee.fts_statp else { continue }
                let parent = frames[level - 1]
                let bytes = size(of: info.pointee, at: Self.path(of: entry))
                if !parent.matched, parent.tracking, parent.levels.count < deepest,
                   let found = self.placed(placed, above: parent.levels, name: Self.name(of: entry), entry: entry) {
                    counts[found, default: 0] += 1
                    var slot = Slot(kind: found, origin: Self.path(of: entry), bytes: bytes)
                    slot.touch(info.pointee)
                    slots.append(slot)
                } else {
                    slots[parent.slot].bytes += bytes
                    if parent.matched { slots[parent.slot].touch(info.pointee) }
                }
            case FTS_DNR, FTS_ERR:
                refused += 1
            case FTS_DP, FTS_DC, FTS_NS, FTS_NSOK:
                break
            default:
                // Links, sockets and devices: files without a size worth counting.
                newFiles += 1
            }
        }
        tick(count(files: newFiles, denied: refused))
        return (slots, counts)
    }

    // MARK: Running

    /// Plans, then walks five places at a time. nil when cancelled.
    func run(progress: @escaping @Sendable (Progress) -> Void) -> StorageResult? {
        started = Date()
        lastSnapshot = started
        plan()
        if flag.isCancelled { return nil }
        let total = units.count
        progress(Progress(done: 0, total: total, files: 0, snapshot: nil))

        let group = DispatchGroup()
        let workers = DispatchQueue(label: "app.eddeh.storage.units", qos: .utility, attributes: .concurrent)
        let gate = DispatchSemaphore(value: Self.concurrentUnits)
        for unit in units {
            gate.wait()
            if flag.isCancelled {
                gate.signal()
                break
            }
            group.enter()
            workers.async { [self] in
                defer {
                    gate.signal()
                    group.leave()
                }
                let walked = walk(unit) { files in
                    progress(Progress(done: self.finished(), total: total, files: files, snapshot: self.snapshotIfDue()))
                }
                if flag.isCancelled { return }
                merge(walked.slots, walked.counts, into: unit.item)
                progress(Progress(done: finished(adding: 1), total: total, files: count(files: 0, denied: 0),
                                  snapshot: snapshotIfDue()))
            }
        }
        group.wait()
        if flag.isCancelled { return nil }
        lock.lock()
        defer { lock.unlock() }
        return result()
    }

    private func finished(adding more: Int = 0) -> Int {
        lock.lock()
        defer { lock.unlock() }
        done += more
        return done
    }

    private func merge(_ slots: [Slot], _ counts: [String: Int], into id: String) {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = items[id] else { return }
        for slot in slots where slot.bytes > 0 {
            entry.parts[slot.kind, default: Tally()].bytes += slot.bytes
            entry.parts[slot.kind, default: Tally()].places[slot.origin, default: 0] += slot.bytes
            // A project worked on this week isn't safe to clear.
            if let days = Double(words(entry, slot.kind)["recentDays"] ?? ""), days > 0,
               slot.newest >= now - days * 86400 {
                entry.parts[slot.kind, default: Tally()].recent += slot.bytes
            }
        }
        for (kind, count) in counts {
            entry.parts[kind, default: Tally()].count += count
        }
    }

    /// What is counted so far, at most every two seconds.
    private func snapshotIfDue() -> StorageResult? {
        lock.lock()
        defer { lock.unlock() }
        guard Date().timeIntervalSince(lastSnapshot) >= 2 else { return nil }
        lastSnapshot = Date()
        return result()
    }

    /// Call with the lock held.
    private func result() -> StorageResult {
        var listed: [StorageEntry] = []
        for entry in items.values {
            var parts: [StoragePart] = []
            for (key, tally) in entry.parts where tally.bytes > 0 {
                let text = words(entry, key)
                let places = tally.places.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
                    .prefix(5).map { StoragePlaceSize(path: $0.key, bytes: $0.value, label: Self.simulatorName($0.key)) }
                parts.append(StoragePart(key: key, name: text["name"] ?? key, clear: text["clear"] ?? "keep",
                                         what: text["what"] ?? "", how: text["how"] ?? "",
                                         bytes: tally.bytes, count: tally.count, recent: min(tally.recent, tally.bytes),
                                         places: places))
            }
            guard !parts.isEmpty else { continue }
            parts.sort { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name < $1.name }
            let total = parts.reduce(Int64(0)) { $0 + $1.bytes }
            let safe = parts.reduce(Int64(0)) { $0 + $1.safeBytes }
            listed.append(StorageEntry(id: entry.id, name: entry.name, group: entry.group, about: entry.about,
                                       app: entry.app, symbol: entry.symbol, folder: entry.folder, path: entry.path,
                                       bytes: total, safe: safe, parts: parts))
        }
        listed.sort { $0.bytes != $1.bytes ? $0.bytes > $1.bytes : $0.name < $1.name }
        return StorageResult(date: Date(), fullAccess: options.fullAccess, folders: options.folders,
                             leftOut: leftOut.sorted(), containersLeftOut: containersLeftOut,
                             files: files, denied: denied,
                             seconds: (Date().timeIntervalSince(started) * 10).rounded() / 10,
                             units: units.count,
                             counted: listed.reduce(Int64(0)) { $0 + $1.bytes },
                             safe: listed.reduce(Int64(0)) { $0 + $1.safe },
                             clones: cloneBytes,
                             items: listed, volumes: nil, snapshots: nil)
    }

    /// "iPhone 15 Pro, iOS 17.2" for a simulator's folder
    /// (CoreSimulator/Devices/<UUID> or XCTestDevices/<UUID>), from its
    /// device.plist.
    static func simulatorName(_ path: String) -> String? {
        let parent = (path as NSString).deletingLastPathComponent
        guard parent.hasSuffix("/CoreSimulator/Devices") || parent.hasSuffix("/XCTestDevices"),
              let data = FileManager.default.contents(atPath: path + "/device.plist"),
              let info = (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any],
              let name = info["name"] as? String, !name.isEmpty
        else { return nil }
        let runtime = (info["runtime"] as? String ?? "").split(separator: ".").last.map { String($0) } ?? ""
        let words = runtime.split(separator: "-").map(String.init)
        if words.count >= 2, Int(words[1]) != nil {
            return "\(name), \(words[0]) \(words.dropFirst().joined(separator: "."))"
        }
        return name
    }
}
