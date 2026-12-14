import AppKit
import Darwin
import Foundation

/// One app's share of the Mac, for the Activity panel's process list.
struct AppUsage: Identifiable, Equatable {
    /// The app bundle's path, or the process name for a tool outside an app.
    let id: String
    let name: String
    let bundlePath: String?
    /// Share of one core summed over the app's processes: 1.0 is one full core.
    let cpu: Double
    let memory: UInt64
    /// Every process counted in this row (an app's helpers included).
    let pids: [pid_t]
    /// An app with a Dock icon, listed first when "List Apps First" is on.
    let isApp: Bool
    /// Eddeh itself and processes macOS can't run without (loginwindow):
    /// listed, but not offered for quitting.
    let isProtected: Bool
    /// The app bundle or executable whose signature is checked.
    let checkPath: String?
}

/// CPU and memory, read from the kernel the way Activity Monitor does.
/// The totals are sampled every 2 seconds all the time (cheap: two host
/// calls) so the card's graph has a history; the per-app list is read only
/// while the Activity panel is open.
@MainActor
final class SystemActivity: ObservableObject {
    static let shared = SystemActivity()
    static let interval: TimeInterval = 2
    static let historyLength = 60

    /// Busy share of all cores, 0...1.
    @Published private(set) var cpu: Double = 0
    @Published private(set) var cpuUser: Double = 0
    @Published private(set) var cpuSystem: Double = 0
    /// The last two minutes of `cpu`, oldest first.
    @Published private(set) var cpuHistory: [Double] = []

    /// Activity Monitor's "Memory Used": app memory, wired and compressed.
    @Published private(set) var memoryUsed: UInt64 = 0
    @Published private(set) var memoryCached: UInt64 = 0
    @Published private(set) var swapUsed: UInt64 = 0
    let memoryTotal = ProcessInfo.processInfo.physicalMemory
    @Published private(set) var pressure: Pressure = .normal

    /// Every process the user owns, summed per app, read while the panel is open.
    @Published private(set) var processes: [AppUsage] = []

    enum SortKey: String { case cpu, memory }
    @Published var sortKey: SortKey = SortKey(rawValue: UserDefaults.standard.string(forKey: "ActivitySort") ?? "") ?? .cpu {
        didSet {
            UserDefaults.standard.set(sortKey.rawValue, forKey: "ActivitySort")
            confirming = nil
        }
    }
    @Published var appsFirst: Bool = UserDefaults.standard.object(forKey: "ActivityAppsFirst") as? Bool ?? true {
        didSet { UserDefaults.standard.set(appsFirst, forKey: "ActivityAppsFirst") }
    }

    /// The "unverified" filter; not saved, so the list is whole next time.
    @Published var onlyUnverified = false {
        didSet { confirming = nil }
    }

    /// The list as shown: heaviest first by the chosen key.
    var sortedProcesses: [AppUsage] {
        processes.sorted { a, b in
            switch sortKey {
            case .cpu: return a.cpu != b.cpu ? a.cpu > b.cpu : a.memory > b.memory
            case .memory: return a.memory != b.memory ? a.memory > b.memory : a.cpu > b.cpu
            }
        }
    }

    enum Pressure {
        case normal, warning, critical
        var title: String {
            switch self {
            case .normal: return "normal"
            case .warning: return "elevated"
            case .critical: return "critical"
            }
        }
    }

    private var timer: Timer?
    private var lastTicks: [UInt32]?
    private var lastProcessTimes: [pid_t: UInt64] = [:]
    private var lastProcessSample: UInt64 = 0
    private var panelOpen = false

    private init() {
        sample()
        timer = Timer.scheduledTimer(withTimeInterval: Self.interval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sample() }
        }
        timer?.tolerance = 0.5
    }

    /// The Activity panel calls this on appear and disappear.
    func setPanelOpen(_ open: Bool) {
        panelOpen = open
        if open {
            lastProcessTimes = [:]
            sampleApps()
        } else {
            processes = []
            confirming = nil
            onlyUnverified = false
        }
    }

    private func sample() {
        sampleCPU()
        sampleMemory()
        if panelOpen { sampleApps() }
    }

    // MARK: CPU

    private func sampleCPU() {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        // user, system, idle, nice
        let ticks = [info.cpu_ticks.0, info.cpu_ticks.1, info.cpu_ticks.2, info.cpu_ticks.3]
        defer { lastTicks = ticks }
        guard let last = lastTicks else { return }
        // The counters wrap around; &- keeps the difference right.
        let delta = zip(ticks, last).map { Double($0 &- $1) }
        let total = delta.reduce(0, +)
        guard total > 0 else { return }
        cpuUser = (delta[0] + delta[3]) / total
        cpuSystem = delta[1] / total
        cpu = min(max(cpuUser + cpuSystem, 0), 1)
        cpuHistory.append(cpu)
        if cpuHistory.count > Self.historyLength { cpuHistory.removeFirst(cpuHistory.count - Self.historyLength) }
    }

    // MARK: Memory

    private func sampleMemory() {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return }
        var pageSize: vm_size_t = 0
        host_page_size(mach_host_self(), &pageSize)
        let page = UInt64(pageSize)
        let internalPages = UInt64(stats.internal_page_count)
        let purgeable = UInt64(stats.purgeable_count)
        let app = internalPages > purgeable ? internalPages - purgeable : 0
        memoryUsed = (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
        memoryCached = (UInt64(stats.external_page_count) + purgeable) * page

        var swap = xsw_usage()
        var size = MemoryLayout<xsw_usage>.size
        if sysctlbyname("vm.swapusage", &swap, &size, nil, 0) == 0 {
            swapUsed = swap.xsu_used
        }
        var level: Int32 = 0
        size = MemoryLayout<Int32>.size
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) == 0 {
            pressure = level >= 4 ? .critical : (level >= 2 ? .warning : .normal)
        }
    }

    // MARK: Apps

    /// CPU time per process since the last sample, summed per app: helper
    /// processes inside an app bundle count toward that app. Processes of
    /// other users (root daemons, WindowServer) can't be read without
    /// privileges and are left out.
    private func sampleApps() {
        let now = mach_absolute_time()
        let previous = lastProcessTimes
        let elapsedTicks = lastProcessSample == 0 ? 0 : now &- lastProcessSample
        lastProcessSample = now

        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        let elapsed = Double(elapsedTicks) * Double(timebase.numer) / Double(timebase.denom)  // ns

        var times: [pid_t: UInt64] = [:]
        var totals: [String: (name: String, bundle: String?, path: String?, cpu: Double, memory: UInt64, pids: [pid_t], isApp: Bool)] = [:]
        for pid in Self.allPIDs() {
            guard let usage = Self.usage(of: pid) else { continue }
            let cpuTime = usage.ri_user_time &+ usage.ri_system_time
            times[pid] = cpuTime
            var share = 0.0
            if elapsed > 0, let before = previous[pid], cpuTime >= before {
                // rusage times are in mach ticks on Apple Silicon.
                let ns = Double(cpuTime - before) * Double(timebase.numer) / Double(timebase.denom)
                share = ns / elapsed
            }
            let owner = Self.owner(of: pid)
            var entry = totals[owner.id] ?? (owner.name, owner.bundle, owner.path, 0, 0, [], false)
            entry.cpu += share
            entry.memory += usage.ri_phys_footprint
            entry.pids.append(pid)
            if owner.bundle != nil, !entry.isApp,
               NSRunningApplication(processIdentifier: pid)?.activationPolicy == .regular {
                entry.isApp = true
            }
            totals[owner.id] = entry
        }
        lastProcessTimes = times
        let own = ProcessInfo.processInfo.processIdentifier
        processes = totals.map { key, value in
            AppUsage(id: key, name: value.name, bundlePath: value.bundle, cpu: value.cpu, memory: value.memory,
                     pids: value.pids, isApp: value.isApp,
                     isProtected: value.pids.contains(own) || Self.protectedNames.contains(value.name),
                     checkPath: value.pids.contains(own) ? nil : value.path)
        }
        checkTrust(of: processes.compactMap(\.checkPath))
    }

    // MARK: Unverified code

    /// Reasons each checked path is unverified (empty: fine), by path.
    @Published private(set) var trustIssues: [String: [String]] = [:]
    private var trustPending: Set<String> = []
    private let trustQueue = DispatchQueue(label: "app.eddeh.codetrust", qos: .utility)

    /// Checks signatures of paths not seen yet, off the main thread; each
    /// path once per launch.
    private func checkTrust(of paths: [String]) {
        let fresh = Set(paths).subtracting(trustIssues.keys).subtracting(trustPending)
        guard !fresh.isEmpty else { return }
        trustPending.formUnion(fresh)
        trustQueue.async {
            var found: [String: [String]] = [:]
            for path in fresh { found[path] = CodeTrust.issues(for: path) }
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let activity = SystemActivity.shared
                    activity.trustIssues.merge(found) { $1 }
                    activity.trustPending.subtract(fresh)
                }
            }
        }
    }

    /// Why this row is unverified, or nil when it's fine or not checked yet.
    func issues(of item: AppUsage) -> [String]? {
        guard let path = item.checkPath, let list = trustIssues[path], !list.isEmpty else { return nil }
        return list
    }

    /// Quitting these logs you out or stops the Mac working.
    private static let protectedNames: Set<String> = ["loginwindow", "launchd", "WindowServer", "kernel_task"]

    // MARK: Quit

    /// The row asking "Quit …?" in the panel.
    struct Confirmation: Equatable {
        let id: String
        let force: Bool
    }
    @Published var confirming: Confirmation?

    /// The row's Quit button: quit, then say so in the HUD.
    func confirmQuit(_ item: AppUsage, force: Bool) {
        confirming = nil
        let signalled = quit(item, force: force)
        guard !signalled.isEmpty else {
            HUD.shared.show("Couldn't quit \(item.name)", symbol: "exclamationmark.triangle.fill")
            return
        }
        HUD.shared.show(force ? "Force quit \(item.name)" : "Quitting \(item.name)", symbol: "xmark.circle")
        guard !force else { return }
        // A plain Quit can be refused (an unsaved document, a hung app).
        // After a few seconds, if it's still there, the row offers Force Quit.
        DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                let alive = signalled.filter { kill($0, 0) == 0 || errno == EPERM }
                guard !alive.isEmpty else { return }
                DebugHooks.note("activity: \(item.name) still running after Quit: \(alive)")
                HUD.shared.show("\(item.name) didn't quit", symbol: "exclamationmark.triangle.fill", duration: 2.5)
                if self.panelOpen { self.confirming = .init(id: item.id, force: true) }
            }
        }
    }

    /// For the debug hooks: the first listed process whose name starts with `prefix`.
    func process(named prefix: String) -> AppUsage? {
        sortedProcesses.first { $0.name.lowercased().hasPrefix(prefix.lowercased()) }
    }

    /// Quits an app the way the Dock does (it may ask to save), or with
    /// `force`, the way Force Quit does, then SIGKILLs any of its processes
    /// left over. A plain process gets SIGTERM (SIGKILL with `force`), and
    /// so do the processes it started, children first, so a dev server's
    /// workers don't outlive it. Raycast's Kill Process sends SIGKILL even
    /// for a plain Kill and stops trees the same way; Eddeh asks nicely
    /// first. Returns the pids it signalled (empty: nothing could be).
    @discardableResult
    func quit(_ item: AppUsage, force: Bool) -> [pid_t] {
        guard !item.isProtected else { return [] }
        let running = NSWorkspace.shared.runningApplications.filter { app in
            if let path = item.bundlePath, app.bundleURL?.path == path { return true }
            return item.pids.contains(app.processIdentifier) && app.activationPolicy != .prohibited
        }
        var signalled: [pid_t] = []
        for app in running where force ? app.forceTerminate() : app.terminate() {
            signalled.append(app.processIdentifier)
        }
        if signalled.isEmpty || force {
            // Plain processes, or what's left of a force-quit app: the
            // row's processes and everything they started, deepest first.
            let targets = Self.withDescendants(item.pids)
            let own = ProcessInfo.processInfo.processIdentifier
            for pid in targets where pid != own && !signalled.contains(pid) {
                if kill(pid, force ? SIGKILL : SIGTERM) == 0 { signalled.append(pid) }
            }
        }
        // Read the list again soon, so the row goes away.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.panelOpen else { return }
                self.sampleApps()
            }
        }
        return signalled
    }

    /// `roots` and every process below them, children before parents.
    private static func withDescendants(_ roots: [pid_t]) -> [pid_t] {
        var children: [pid_t: [pid_t]] = [:]
        for pid in allPIDs() {
            var info = proc_bsdinfo()
            let size = Int32(MemoryLayout<proc_bsdinfo>.size)
            guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { continue }
            children[pid_t(info.pbi_ppid), default: []].append(pid)
        }
        var order: [pid_t] = []
        var seen = Set<pid_t>()
        func visit(_ pid: pid_t) {
            guard seen.insert(pid).inserted else { return }
            for child in children[pid] ?? [] where child > 1 { visit(child) }
            order.append(pid)
        }
        roots.forEach(visit)
        return order
    }

    private static func allPIDs() -> [pid_t] {
        let capacity = Int(proc_listallpids(nil, 0)) + 64
        guard capacity > 64 else { return [] }
        var pids = [pid_t](repeating: 0, count: capacity)
        let count = pids.withUnsafeMutableBufferPointer {
            proc_listallpids($0.baseAddress, Int32($0.count * MemoryLayout<pid_t>.size))
        }
        return Array(pids.prefix(Int(max(count, 0)))).filter { $0 > 0 }
    }

    private static func usage(of pid: pid_t) -> rusage_info_v2? {
        var info = rusage_info_v2()
        let result = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) {
                proc_pid_rusage(pid, RUSAGE_INFO_V2, $0)
            }
        }
        return result == 0 ? info : nil
    }

    private static var owners: [pid_t: (id: String, name: String, bundle: String?, path: String?)] = [:]

    /// The app a process belongs to: the outermost .app bundle around its
    /// executable, so "Google Chrome Helper (Renderer)" counts as Chrome.
    private static func owner(of pid: pid_t) -> (id: String, name: String, bundle: String?, path: String?) {
        if let known = owners[pid] { return known }
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        let path = length > 0 ? String(cString: buffer) : ""
        let result: (id: String, name: String, bundle: String?, path: String?)
        if let range = path.range(of: ".app/"), let bundle = appBundle(String(path[..<range.lowerBound]) + ".app") {
            let name = FileManager.default.displayName(atPath: bundle)
                .replacingOccurrences(of: ".app", with: "")
            result = (bundle, name, bundle, bundle)
        } else {
            var name = [CChar](repeating: 0, count: 256)
            proc_name(pid, &name, UInt32(name.count))
            let short = String(cString: name)
            let display = short.isEmpty ? (path as NSString).lastPathComponent : short
            result = ("proc:" + display, display.isEmpty ? "pid \(pid)" : display, nil, path.isEmpty ? nil : path)
        }
        if owners.count > 4000 { owners.removeAll() }
        owners[pid] = result
        return result
    }

    /// Only apps people install or open count as apps: a .app inside a
    /// framework (identityservicesd) or a tool's private folder has no icon
    /// of its own and is shown as a process.
    private static func isAppFolder(_ path: String) -> Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return ["/Applications/", "/System/Applications/", home + "/Applications/",
                "/System/Library/CoreServices/"].contains { path.hasPrefix($0) }
    }

    /// The installed app a bundle stands for. Chrome runs from a signed
    /// copy under /private/var/folders, so a bundle elsewhere is matched to
    /// the installed app with its bundle ID; with none it's a process.
    private static func appBundle(_ path: String) -> String? {
        if isAppFolder(path) { return path }
        guard let id = Bundle(path: path)?.bundleIdentifier,
              let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id),
              isAppFolder(url.path) else { return nil }
        return url.path
    }

    // MARK: Formatting

    static func bytes(_ value: UInt64) -> String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .memory
        formatter.allowedUnits = value >= 1 << 30 ? [.useGB] : [.useMB, .useKB]
        return formatter.string(fromByteCount: Int64(value))
    }

    static func percent(_ value: Double) -> String {
        "\(Int((value * 100).rounded()))%"
    }
}
