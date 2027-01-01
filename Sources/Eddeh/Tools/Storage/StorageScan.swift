import AppKit
import SwiftUI

/// One share of the disk in the Storage bar: a group of items, what
/// wasn't looked at, or free space.
struct StorageShare: Identifiable, Equatable {
    let id: String
    let name: String
    let bytes: Int64
}

/// What takes the space on this Mac, for the Storage panel: runs the scan
/// off the main thread, keeps the last result between launches, and works
/// out the bar's shares. It only reads; nothing is ever deleted.
@MainActor
final class StorageScan: ObservableObject {
    static let shared = StorageScan()

    /// The last finished scan.
    @Published private(set) var result: StorageResult?
    /// What a running scan has counted so far.
    @Published private(set) var partial: StorageResult?
    @Published private(set) var scanning = false
    /// Places measured, of `total` ("Measuring 412 of 1,010…").
    @Published private(set) var done = 0
    @Published private(set) var total = 0
    @Published private(set) var files = 0
    /// Eddeh has Full Disk Access now (read when the panel opens).
    @Published private(set) var fullAccess = false
    /// The item whose parts show.
    @Published var openItem: String?
    /// A result from a file is showing (debug hook `storage show`).
    @Published private(set) var isSample = false

    private var flag: LargeFileScanner.Flag?
    private var task: Task<Void, Never>?
    private var kept: StorageResult?

    private init() {
        result = Self.load()
    }

    /// What the panel lists: the running scan's count, else the last one.
    var shown: StorageResult? { partial ?? result }

    // MARK: Scanning

    /// The Storage panel calls this when it appears.
    func panelOpened() {
        let home = Self.home
        Task.detached(priority: .utility) {
            let full = StorageScanner.hasFullAccess(home: home)
            await MainActor.run { StorageScan.shared.fullAccess = full }
        }
    }

    /// Measures the Mac. About three minutes on a full disk; the list
    /// fills in as it goes.
    func scan() {
        stop()
        if isSample { show(sample: nil) }
        let flag = LargeFileScanner.Flag()
        self.flag = flag
        scanning = true
        done = 0
        total = 0
        files = 0
        let folders = Permissions.shared.isAllowed(.folders)
        let home = Self.home
        let temporary = ProcessInfo.processInfo.environment["TMPDIR"] ?? NSTemporaryDirectory()
        task = Task.detached(priority: .utility) {
            let full = StorageScanner.hasFullAccess(home: home)
            let options = StorageScanner.Options(home: home, fullAccess: full, folders: folders || full,
                                                 temporary: temporary)
            let scanner = StorageScanner(options: options, flag: flag)
            let volumes = StorageVolumes.read()
            let snapshots = StorageSnapshot.read()
            let found = scanner.run { update in
                Task { @MainActor in
                    let store = StorageScan.shared
                    guard store.flag === flag else { return }
                    store.done = max(store.done, update.done)
                    store.total = update.total
                    store.files = max(store.files, update.files)
                    if var snapshot = update.snapshot {
                        snapshot.volumes = volumes
                        store.partial = snapshot
                    }
                }
            }
            await MainActor.run {
                let store = StorageScan.shared
                guard store.flag === flag else { return }
                store.flag = nil
                store.scanning = false
                store.partial = nil
                store.fullAccess = full
                guard var result = found else { return }
                result.volumes = volumes
                result.snapshots = snapshots
                store.result = result
                StorageScan.save(result)
                DebugHooks.note(String(format: "storage: measured %d places, %d files, %d folders refused, %.1f s; counted %@, safe to clear %@, clones counted once %@, %d snapshots, full access %@",
                                       result.units, result.files, result.denied, result.seconds,
                                       Storage.bytes(result.counted), Storage.bytes(result.safe),
                                       Storage.bytes(result.clones ?? 0), snapshots?.count ?? -1,
                                       result.fullAccess ? "yes" : "no"))
            }
        }
    }

    /// Stops a running scan; the last finished one shows again.
    func stop() {
        flag?.cancel()
        flag = nil
        task?.cancel()
        task = nil
        scanning = false
        partial = nil
    }

    // MARK: After an uninstall

    /// Takes the row of an app that went to the Trash out of the last
    /// result, and its size out of the totals. Returns the result before,
    /// for Undo. What the app left unticked shows again with the next scan.
    func forget(app: String) -> StorageResult? {
        guard !isSample, let before = result, before.items.contains(where: { $0.app == app }) else { return nil }
        let gone = before.items.filter { $0.app == app }
        let bytes = gone.reduce(Int64(0)) { $0 + $1.bytes }
        let safe = gone.reduce(Int64(0)) { $0 + $1.safe }
        let after = StorageResult(date: before.date, fullAccess: before.fullAccess, folders: before.folders,
                                  leftOut: before.leftOut, containersLeftOut: before.containersLeftOut,
                                  files: before.files, denied: before.denied, seconds: before.seconds,
                                  units: before.units, counted: max(before.counted - bytes, 0),
                                  safe: max(before.safe - safe, 0), clones: before.clones,
                                  items: before.items.filter { $0.app != app },
                                  volumes: before.volumes, snapshots: before.snapshots)
        if openItem.map({ id in gone.contains { $0.id == id } }) == true { openItem = nil }
        result = after
        Self.save(after)
        return before
    }

    /// Undo of an uninstall: the result as it was.
    func putBack(_ before: StorageResult) {
        guard !isSample, !scanning else { return }
        result = before
        Self.save(before)
    }

    // MARK: The bar

    /// Free space as Finder says it, what macOS could free of it, and
    /// what of the Mac's data no item accounts for.
    struct Totals: Equatable {
        var total: Int64 = 0
        var free: Int64 = 0
        var purgeable: Int64 = 0
        var notCounted: Int64 = 0
    }

    /// The disk the panel describes: this Mac's, or a sample's own.
    func space(real: DiskSpace?) -> DiskSpace? {
        guard isSample, let volumes = result?.volumes else { return real }
        return DiskSpace(name: "Macintosh HD", total: volumes.total, available: volumes.free)
    }

    /// The disk's shares, largest groups first as the catalog orders
    /// them, then what wasn't looked at. Free space is the rest.
    func shares(space: DiskSpace?) -> (shares: [StorageShare], totals: Totals) {
        guard let shown else { return ([], Totals(total: space?.total ?? 0, free: space?.available ?? 0)) }
        var byGroup: [String: Int64] = [:]
        for item in shown.items { byGroup[item.group, default: 0] += item.bytes }
        var totals = Totals(total: space?.total ?? 0, free: space?.available ?? 0)
        if let volumes = shown.volumes {
            byGroup["system", default: 0] += volumes.system
            if totals.total == 0 { totals.total = volumes.total }
            if space == nil { totals.free = volumes.free }
            totals.purgeable = max(totals.free - volumes.free, 0)
            // While a scan runs, what it hasn't reached yet isn't "not looked at".
            if partial == nil {
                totals.notCounted = max(volumes.data - shown.counted - totals.purgeable, 0)
            }
        }
        var shares = StorageCatalog.shared.groups.compactMap { group -> StorageShare? in
            guard let bytes = byGroup[group.id], bytes > 0 else { return nil }
            return StorageShare(id: group.id, name: group.name, bytes: bytes)
        }
        if totals.notCounted > 0 {
            shares.append(StorageShare(id: "unknown", name: shown.fullAccess ? "Not counted" : "Not looked at",
                                       bytes: totals.notCounted))
        }
        return (shares, totals)
    }

    // MARK: Keeping the last scan

    nonisolated private static var home: String {
        FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL.path
    }

    nonisolated private static var file: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Eddeh", isDirectory: true)
            .appendingPathComponent("Storage.json")
    }

    nonisolated private static func decode(_ url: URL) -> StorageResult? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        return try? decoder.decode(StorageResult.self, from: data)
    }

    nonisolated private static func load() -> StorageResult? {
        decode(file)
    }

    nonisolated private static func save(_ result: StorageResult) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        guard let data = try? encoder.encode(result) else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: .atomic)
    }

    // MARK: Debug hooks

    /// Shows a result from a file in place of this Mac's (what
    /// scripts/storage/scan.py --json writes), for pictures that name none
    /// of the person's own folders. nil puts the real one back. Never saved.
    @discardableResult
    func show(sample path: String?) -> Bool {
        if let path {
            guard var sample = Self.decode(URL(fileURLWithPath: path)) else { return false }
            stop()
            if sample.date == nil { sample.date = Date() }
            if !isSample { kept = result }
            result = sample
            isSample = true
            openItem = nil
            return true
        }
        guard isSample else { return true }
        result = kept
        kept = nil
        isSample = false
        openItem = nil
        return true
    }

    /// Writes the result that shows, as it is kept.
    @discardableResult
    func write(to path: String) -> Bool {
        guard let shown else { return false }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        guard let data = try? encoder.encode(shown) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path), options: .atomic)) != nil
    }
}
