import AppKit
import Foundation
import IOKit

/// The internal SSD's own health log (NVMe SMART), as smartctl reads it.
struct SSDHealth: Equatable {
    /// "APPLE SSD AP0512Z", from the drive's Device Characteristics.
    let model: String?
    /// NVMe "Percentage Used": the drive's own estimate of its rated
    /// endurance used so far. 100 is the rated life; it can go past that.
    let percentUsed: Int
    /// Spare blocks left, and the level where the drive warns.
    let availableSpare: Int
    let spareThreshold: Int
    /// NVMe critical warning bits; 0 is fine.
    let criticalWarning: UInt8
    /// Celsius.
    let temperature: Int?
    let bytesWritten: UInt64
    let bytesRead: UInt64
    let powerOnHours: UInt64
    let powerCycles: UInt64
    let unsafeShutdowns: UInt64
    let mediaErrors: UInt64

    enum Condition { case good, worn, failing }

    var condition: Condition {
        if criticalWarning != 0 || mediaErrors > 0 || availableSpare < spareThreshold { return .failing }
        if percentUsed >= 80 { return .worn }
        return .good
    }

    var conditionTitle: String {
        switch condition {
        case .good: return "Good"
        case .worn: return "Worn"
        case .failing: return "Check drive"
        }
    }
}

/// Reads the NVMe SMART log through IOKit's NVMe SMART user client, the
/// same plug-in smartctl uses (smartmontools' os_darwin, studied; no code
/// copied). No root and nothing to install: macOS exposes it on
/// IONVMeBlockStorageDevice entries marked "NVMe SMART Capable".
enum NVMeSMART {
    // From the SDK's NVMeSMARTLibExternal.h (not imported into Swift).
    private static let userClientType = CFUUIDGetConstantUUIDWithBytes(
        nil, 0xAA, 0x0F, 0xA6, 0xF9, 0xC2, 0xD6, 0x45, 0x7F, 0xB1, 0x0B, 0x59, 0xA1, 0x32, 0x53, 0x29, 0x2F)
    private static let smartInterface = CFUUIDGetConstantUUIDWithBytes(
        nil, 0xCC, 0xD1, 0xDB, 0x19, 0xFD, 0x9A, 0x4D, 0xAF, 0xBF, 0x95, 0x12, 0x45, 0x4B, 0x23, 0x0A, 0xB6)
    // kIOCFPlugInInterfaceID, a macro Swift doesn't see.
    private static let plugInInterface = CFUUIDGetConstantUUIDWithBytes(
        nil, 0xC2, 0x44, 0xE8, 0x58, 0x10, 0x9C, 0x11, 0xD4, 0x91, 0xD4, 0x00, 0x50, 0xE4, 0xC6, 0x42, 0x6F)

    /// The interface's function table: IUnknown's four pointers (reserved,
    /// QueryInterface, AddRef, Release), then version and revision (two
    /// UInt16, padded to 8), then SMARTReadData.
    private static let releaseOffset = 24
    private static let readDataOffset = 40

    private typealias ReadData = @convention(c) (UnsafeMutableRawPointer?, UnsafeMutableRawPointer?) -> Int32
    private typealias Release = @convention(c) (UnsafeMutableRawPointer?) -> UInt32

    /// The internal drive's health, or nil if no drive answers (an
    /// external boot disk, a Mac without the plug-in).
    static func read() -> SSDHealth? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOBlockStorageDevice"),
                                           &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var found: [(service: io_object_t, internal: Bool)] = []
        while true {
            let service = IOIteratorNext(iterator)
            guard service != 0 else { break }
            if property(service, "NVMe SMART Capable") != nil {
                let protocolInfo = property(service, "Protocol Characteristics") as? [String: Any]
                let location = protocolInfo?["Physical Interconnect Location"] as? String
                found.append((service, location == nil || location == "Internal"))
            } else {
                IOObjectRelease(service)
            }
        }
        defer { found.forEach { IOObjectRelease($0.service) } }
        for candidate in found.sorted(by: { $0.internal && !$1.internal }) {
            if let health = read(candidate.service) { return health }
        }
        return nil
    }

    private static func property(_ service: io_object_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    private static func read(_ service: io_object_t) -> SSDHealth? {
        var plugin: UnsafeMutablePointer<UnsafeMutablePointer<IOCFPlugInInterface>?>?
        var score: Int32 = 0
        guard IOCreatePlugInInterfaceForService(service, userClientType, plugInInterface, &plugin, &score) == KERN_SUCCESS,
              let plugin else { return nil }
        defer { IODestroyPlugInInterface(plugin) }

        var raw: UnsafeMutableRawPointer?
        let queried = withUnsafeMutablePointer(to: &raw) { pointer in
            plugin.pointee?.pointee.QueryInterface(UnsafeMutableRawPointer(plugin),
                                                   CFUUIDGetUUIDBytes(smartInterface), pointer) ?? -1
        }
        guard queried == 0, let interface = raw else { return nil }
        let table = interface.load(as: UnsafeRawPointer.self)
        defer {
            let release = unsafeBitCast(table.load(fromByteOffset: releaseOffset, as: UnsafeRawPointer.self),
                                        to: Release.self)
            _ = release(interface)
        }
        let readData = unsafeBitCast(table.load(fromByteOffset: readDataOffset, as: UnsafeRawPointer.self),
                                     to: ReadData.self)
        // struct nvme_smart_log is one 512-byte log page.
        var log = [UInt8](repeating: 0, count: 512)
        let result = log.withUnsafeMutableBytes { readData(interface, $0.baseAddress) }
        guard result == 0 else { return nil }

        let characteristics = property(service, "Device Characteristics") as? [String: Any]
        let model = (characteristics?["Product Name"] as? String)?.trimmingCharacters(in: .whitespaces)
        return parse(log, model: model)
    }

    /// NVMe 1.4, figure 194 (SMART / Health Information, log page 02h).
    /// The 16-byte counters are read as their low 8 bytes.
    static func parse(_ log: [UInt8], model: String?) -> SSDHealth? {
        guard log.count >= 192 else { return nil }
        func u64(_ offset: Int) -> UInt64 {
            (0..<8).reduce(UInt64(0)) { $0 | UInt64(log[offset + $1]) << (8 * UInt64($1)) }
        }
        let kelvin = Int(log[1]) | Int(log[2]) << 8
        // A data unit is 1,000 blocks of 512 bytes.
        let unit: UInt64 = 512_000
        let (written, writtenOverflow) = u64(48).multipliedReportingOverflow(by: unit)
        let (read, readOverflow) = u64(32).multipliedReportingOverflow(by: unit)
        return SSDHealth(
            model: model?.isEmpty == false ? model : nil,
            percentUsed: Int(log[5]),
            availableSpare: Int(log[3]),
            spareThreshold: Int(log[4]),
            criticalWarning: log[0],
            temperature: kelvin > 200 ? kelvin - 273 : nil,
            bytesWritten: writtenOverflow ? .max : written,
            bytesRead: readOverflow ? .max : read,
            powerOnHours: u64(128),
            powerCycles: u64(112),
            unsafeShutdowns: u64(144),
            mediaErrors: u64(160))
    }
}

/// Space on the startup disk, as System Settings counts it ("available"
/// includes purgeable space macOS frees when it needs to).
struct DiskSpace: Equatable {
    let name: String
    let total: Int64
    let available: Int64
    var used: Int64 { max(total - available, 0) }

    static func read() -> DiskSpace? {
        // The home folder is on the Data volume; its capacity is the
        // container's, the same number Finder shows for Macintosh HD.
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard let values = try? home.resourceValues(forKeys: [
            .volumeTotalCapacityKey, .volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey,
        ]), let total = values.volumeTotalCapacity else { return nil }
        let available = values.volumeAvailableCapacityForImportantUsage ?? Int64(values.volumeAvailableCapacity ?? 0)
        let root = try? URL(fileURLWithPath: "/").resourceValues(forKeys: [.volumeLocalizedNameKey])
        return DiskSpace(name: root?.volumeLocalizedName ?? "Macintosh HD", total: Int64(total), available: available)
    }
}

/// One of a folder's largest items: a file, or a folder or package
/// counted as one item.
struct LargeFile: Identifiable, Equatable, Sendable {
    var id: String { path }
    let path: String
    let size: Int64
    var isFolder = false
    /// An app, a Photos library and other folders Finder shows as one file:
    /// measured as one item, but not opened by Look Inside.
    var isPackage = false
    /// The time limit came before the folder was measured to the end, so
    /// `size` is what was counted by then ("over 12.3 GB").
    var isPartial = false

    var name: String { (path as NSString).lastPathComponent }
    /// Look Inside lists its contents.
    var canLookInside: Bool { isFolder && !isPackage }

    /// The folder it's in, with the home folder as ~.
    var folder: String {
        let parent = (path as NSString).deletingLastPathComponent
        return (parent as NSString).abbreviatingWithTildeInPath
    }
}

/// Storage's plain readings: space, SSD health, and a folder's largest
/// items after Look Inside. What takes the space by app is StorageScan.
@MainActor
final class DiskHealth: ObservableObject {
    static let shared = DiskHealth()

    @Published private(set) var space: DiskSpace?
    @Published private(set) var ssd: SSDHealth?
    /// False until the first read finishes, so the panel can say "Reading…".
    @Published private(set) var loaded = false

    @Published private(set) var largeFiles: [LargeFile] = []
    @Published private(set) var scanning = false
    /// Items measured so far, of `itemCount` ("Measuring 12 of 40…").
    @Published private(set) var scannedCount = 0
    @Published private(set) var itemCount = 0
    /// The scan hit its time limit; the list holds what was found by then.
    @Published private(set) var scanStoppedEarly = false
    @Published private(set) var lastScan: Date?
    /// Folders opened with Look Inside, outermost first; empty at the top,
    /// where the Storage panel shows its own list. Reset when it closes.
    @Published private(set) var folderStack: [String] = []

    /// Each level's list, so going up shows it again without measuring.
    private struct Level {
        var items: [LargeFile]
        var stoppedEarly: Bool
        var count: Int
        var date: Date
    }
    private var levels: [String: Level] = [:]
    /// Sizes measured to the end, by path, reused when a folder's children
    /// were measured before.
    private var knownSizes: [String: Int64] = [:]
    private var scanFlag: LargeFileScanner.Flag?
    nonisolated private static let topLevelKey = ""
    private var levelKey: String { folderStack.last ?? Self.topLevelKey }

    static let largeFileLimit = 15
    static let insideMinimum: Int64 = 1_000_000

    private var scanTask: Task<Void, Never>?
    private let queue = DispatchQueue(label: "app.eddeh.disk", qos: .utility)

    /// Space and SSD health, read off the main thread.
    func refresh() {
        queue.async {
            let space = DiskSpace.read()
            let ssd = NVMeSMART.read()
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let disk = DiskHealth.shared
                    disk.space = space
                    disk.ssd = ssd
                    disk.loaded = true
                }
            }
        }
    }

    /// The Storage panel calls this when it appears.
    func panelOpened() {
        refresh()
        dropMissingFiles()
    }

    /// The Storage panel calls this when it goes away: back to the top.
    func panelClosed() {
        guard !folderStack.isEmpty else { return }
        folderStack = []
        show(level: Self.topLevelKey)
    }

    /// Lists a folder's contents, one item per child, 1 MB and up.
    func lookInside(_ path: String) {
        folderStack.append(path)
        show(level: path)
    }

    /// One level up. false at the top, so Esc can leave the panel.
    @discardableResult
    func goUp() -> Bool {
        guard !folderStack.isEmpty else { return false }
        folderStack.removeLast()
        show(level: levelKey)
        return true
    }

    /// Shows a folder's saved list, or measures it if there is none or
    /// it's over a minute old. At the top there is no list of its own.
    private func show(level key: String) {
        stopScan()
        if key != Self.topLevelKey, let level = levels[key] {
            largeFiles = level.items
            scanStoppedEarly = level.stoppedEarly
            scannedCount = level.count
            itemCount = level.count
            lastScan = level.date
            if Date().timeIntervalSince(level.date) > 60 { scanLargeFiles() }
        } else {
            largeFiles = []
            scanStoppedEarly = false
            lastScan = nil
            if key != Self.topLevelKey { scanLargeFiles() }
        }
    }

    private func stopScan() {
        scanFlag?.cancel()
        scanFlag = nil
        scanTask?.cancel()
        scanning = false
    }

    /// Measures the folder that is open, off the main thread: each of its
    /// children is one item. The list fills in as folders finish. Nothing
    /// to do at the top.
    func scanLargeFiles() {
        stopScan()
        let key = levelKey
        guard key != Self.topLevelKey else { return }
        scanning = true
        scannedCount = 0
        itemCount = 0
        scanStoppedEarly = false
        let limit = Self.largeFileLimit
        let minimum = Self.insideMinimum
        let known = knownSizes
        let flag = LargeFileScanner.Flag()
        scanFlag = flag
        scanTask = Task.detached(priority: .utility) {
            let paths = LargeFileScanner.children(of: key)
            let result = LargeFileScanner.scan(paths: paths, limit: limit, minimum: minimum, known: known, flag: flag) { update in
                Task { @MainActor in
                    let disk = DiskHealth.shared
                    guard disk.scanFlag === flag else { return }
                    disk.scannedCount = max(disk.scannedCount, update.measured)
                    disk.itemCount = update.total
                    if let top = update.top { disk.largeFiles = top }
                }
            }
            await MainActor.run {
                let disk = DiskHealth.shared
                guard disk.scanFlag === flag, let result else { return }
                disk.scanFlag = nil
                disk.largeFiles = result.top
                disk.scannedCount = result.items
                disk.itemCount = result.items
                disk.scanStoppedEarly = result.stoppedEarly
                disk.scanning = false
                disk.lastScan = Date()
                disk.knownSizes.merge(result.measured) { $1 }
                disk.levels[key] = Level(items: result.top, stoppedEarly: result.stoppedEarly,
                                         count: result.items, date: Date())
                let place = (key as NSString).abbreviatingWithTildeInPath
                DebugHooks.note(String(format: "storage: scanned %@: %d items, %d files walked, %.1f s, %d listed%@",
                                       place, result.items, result.files, result.seconds, result.top.count,
                                       result.stoppedEarly ? ", stopped early" : ""))
            }
        }
    }

    /// Files moved or deleted since the scan leave the list.
    private func dropMissingFiles() {
        largeFiles.removeAll { !FileManager.default.fileExists(atPath: $0.path) }
    }

    func showInFinder(_ file: LargeFile) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: file.path)])
    }
}

/// The largest items of a folder, for Look Inside: each direct child is
/// one item, a file at its allocated size, or a folder or package at the
/// total allocated size of everything in it. Folders are summed with fts,
/// 5 at a time; after 5 minutes the unfinished ones keep the size counted
/// so far.
enum LargeFileScanner {
    static let timeLimit: TimeInterval = 300
    static let concurrentFolders = 5

    struct Update: Sendable {
        let measured: Int
        let total: Int
        let top: [LargeFile]?
    }

    struct Result: Sendable {
        let top: [LargeFile]
        let items: Int
        let files: Int
        let seconds: Double
        let stoppedEarly: Bool
        /// Sizes measured to the end in this scan.
        let measured: [String: Int64]
    }

    /// Set when the person goes to another folder; the walks stop.
    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
        func cancel() { lock.lock(); cancelled = true; lock.unlock() }
    }

    /// The biggest items, at most `limit`, none under `minimum`.
    private struct Top {
        let limit: Int
        let minimum: Int64
        var items: [LargeFile] = []

        mutating func add(_ item: LargeFile) {
            guard item.size >= minimum else { return }
            items.append(item)
            items.sort { $0.size > $1.size }
            if items.count > limit { items.removeLast() }
        }
    }

    /// Inside a folder: its direct children.
    static func children(of folder: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []).map { folder + "/" + $0 }
    }

    /// nil when cancelled.
    static func scan(paths: [String], limit: Int, minimum: Int64, known: [String: Int64], flag: Flag,
                     progress: @escaping @Sendable (Update) -> Void) -> Result? {
        let start = Date()
        let deadline = start.addingTimeInterval(timeLimit)
        progress(Update(measured: 0, total: paths.count, top: nil))

        let lock = NSLock()
        let group = DispatchGroup()
        let workers = DispatchQueue(label: "app.eddeh.disk.items", qos: .utility, attributes: .concurrent)
        let gate = DispatchSemaphore(value: concurrentFolders)
        var top = Top(limit: limit, minimum: minimum)
        var measuredSizes: [String: Int64] = [:]
        var measured = 0
        var files = 0
        var stoppedEarly = false
        for path in paths {
            gate.wait()
            if flag.isCancelled {
                gate.signal()
                break
            }
            group.enter()
            workers.async {
                defer { gate.signal(); group.leave() }
                var size = measure(path, deadline: deadline, flag: flag)
                if let bytes = known[path], size.isFolder, !size.partial || bytes > size.bytes {
                    size.bytes = bytes
                    size.partial = false
                }
                var item = LargeFile(path: path, size: size.bytes, isFolder: size.isFolder, isPartial: size.partial)
                if size.isFolder {
                    item.isPackage = (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.isPackageKey]))?.isPackage ?? false
                }
                lock.lock()
                top.add(item)
                measured += 1
                files += size.files
                if size.partial { stoppedEarly = true } else if size.isFolder { measuredSizes[path] = size.bytes }
                let update = Update(measured: measured, total: paths.count, top: top.items)
                lock.unlock()
                progress(update)
            }
        }
        group.wait()
        if flag.isCancelled { return nil }
        return Result(top: top.items, items: paths.count, files: files,
                      seconds: Date().timeIntervalSince(start), stoppedEarly: stoppedEarly, measured: measuredSizes)
    }

    /// One item's allocated size, with fts (symbolic links not followed,
    /// other volumes not entered). `partial` if the deadline came first.
    static func measure(_ path: String, deadline: Date, flag: Flag) -> (bytes: Int64, files: Int, isFolder: Bool, partial: Bool) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return (0, 0, false, false) }
        if (info.st_mode & S_IFMT) != S_IFDIR {
            return ((info.st_mode & S_IFMT) == S_IFREG ? Int64(info.st_blocks) * 512 : 0, 1, false, false)
        }
        var total: Int64 = 0
        var files = 0
        var seen = 0
        let stream: UnsafeMutablePointer<FTS>? = path.withCString { cPath in
            var paths: [UnsafeMutablePointer<CChar>?] = [strdup(cPath), nil]
            defer { free(paths[0]) }
            return fts_open(&paths, FTS_PHYSICAL | FTS_NOCHDIR | FTS_XDEV, nil)
        }
        guard let stream else { return (0, 0, true, false) }
        defer { fts_close(stream) }
        while let entry = fts_read(stream) {
            seen += 1
            if seen % 4096 == 0, flag.isCancelled || Date() > deadline { return (total, files, true, true) }
            if Int32(entry.pointee.fts_info) == FTS_F, let stat = entry.pointee.fts_statp {
                total += Int64(stat.pointee.st_blocks) * 512
                files += 1
            }
        }
        return (total, files, true, false)
    }
}
