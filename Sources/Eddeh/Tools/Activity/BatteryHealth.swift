import Foundation
import IOKit
import IOKit.ps

/// The battery as the battery itself reports it (AppleSmartBattery in the
/// I/O Registry, what `ioreg -rn AppleSmartBattery` prints), plus macOS's
/// own verdict on it from the power sources API.
struct BatteryReading: Equatable {
    /// Charge, 0...100.
    let percent: Int
    let pluggedIn: Bool
    let charging: Bool
    let fullyCharged: Bool
    let cycles: Int
    /// The cycles it's rated for (1,000 on Apple's laptops since 2009).
    let designCycles: Int?
    /// What it holds now when full, and what it held new, in mAh.
    let fullCapacity: Int
    let designCapacity: Int
    /// macOS's condition: "Normal", or "Service Recommended" and the like.
    var condition: String
    var needsService: Bool
    /// Celsius.
    let temperature: Double?
    /// Watts into (positive) or out of (negative) the battery.
    let power: Double?
    let adapterWatts: Int?
    let adapterName: String?
    /// Minutes to empty or to full, when macOS has an estimate.
    let minutesRemaining: Int?

    /// Maximum capacity as System Settings shows it, when macOS gave it
    /// (see `MacBatteryReport`).
    var reportedHealth: Double?

    /// Maximum capacity: what a full charge holds now against new. macOS's
    /// own figure when there is one, since NominalChargeCapacity ÷
    /// DesignCapacity reads a point or two lower than System Settings.
    var health: Double {
        if let reportedHealth { return reportedHealth }
        return designCapacity > 0 ? Double(fullCapacity) / Double(designCapacity) : 0
    }
}

/// Reads the battery and keeps one health sample a day, so the panel can
/// show how maximum capacity changes over months.
@MainActor
final class BatteryHealth: ObservableObject {
    static let shared = BatteryHealth()

    @Published private(set) var reading: BatteryReading?
    @Published private(set) var history: [BatterySample] = []

    private var logTimer: Timer?
    private var liveTimer: Timer?

    private init() {
        history = BatteryLog.load()
    }

    /// Started at launch: reads once and writes today's sample, then checks
    /// again every few hours (the Mac may stay up for weeks).
    func startLogging() {
        refresh()
        logTimer = Timer.scheduledTimer(withTimeInterval: 4 * 3600, repeats: true) { _ in
            MainActor.assumeIsolated { BatteryHealth.shared.refresh() }
        }
        logTimer?.tolerance = 600
    }

    /// While the Battery panel is open the charge and power move, so it
    /// reads every 5 seconds.
    func setLive(_ live: Bool) {
        liveTimer?.invalidate()
        liveTimer = nil
        guard live else { return }
        refresh()
        liveTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { _ in
            MainActor.assumeIsolated { BatteryHealth.shared.refresh() }
        }
        liveTimer?.tolerance = 1
    }

    /// System Settings' Maximum Capacity and condition, from
    /// `system_profiler`, read at most once an hour.
    private var report: MacBatteryReport?
    private var reportDate: Date?
    private var reportLoading = false

    func refresh() {
        guard var reading = Self.read() else { self.reading = nil; return }
        if let report { report.apply(to: &reading) }
        self.reading = reading
        if reportDate.map({ Date().timeIntervalSince($0) > 3600 }) ?? true {
            loadReport()
        } else {
            record(reading)
        }
    }

    private func loadReport() {
        guard !reportLoading else { return }
        reportLoading = true
        Task.detached(priority: .utility) {
            let report = MacBatteryReport.read()
            await MainActor.run {
                let battery = BatteryHealth.shared
                battery.reportLoading = false
                battery.reportDate = Date()
                if let report { battery.report = report }
                guard var reading = battery.reading else { return }
                battery.report?.apply(to: &reading)
                battery.reading = reading
                battery.record(reading)
            }
        }
    }

    private func record(_ reading: BatteryReading) {
        guard reading.designCapacity > 0, reading.fullCapacity > 0 else { return }
        let today = Calendar.current.startOfDay(for: Date())
        let sample = BatterySample(date: today, health: reading.health, cycles: reading.cycles)
        // Today's sample is kept up to date (the first read of the day may
        // come before macOS's own figure arrives).
        if let last = history.last, Calendar.current.isDate(last.date, inSameDayAs: today) {
            guard last.health != sample.health || last.cycles != sample.cycles else { return }
            history[history.count - 1] = sample
        } else {
            history.append(sample)
        }
        BatteryLog.save(history)
    }

    // MARK: Reading

    /// nil on a Mac without a battery.
    static func read() -> BatteryReading? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSmartBattery"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        var unmanaged: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &unmanaged, kCFAllocatorDefault, 0) == KERN_SUCCESS,
              let props = unmanaged?.takeRetainedValue() as? [String: Any],
              props["BatteryInstalled"] as? Bool ?? true else { return nil }

        func int(_ key: String, in dict: [String: Any]? = nil) -> Int? {
            ((dict ?? props)[key] as? NSNumber)?.intValue
        }

        let design = int("DesignCapacity") ?? 0
        // On Apple silicon MaxCapacity is a percentage (100); the mAh a full
        // charge holds is NominalChargeCapacity, else AppleRawMaxCapacity.
        // On Intel MaxCapacity is in mAh.
        var full = int("NominalChargeCapacity") ?? int("AppleRawMaxCapacity") ?? 0
        if full == 0, let max = int("MaxCapacity"), max > 100 { full = max }

        // Charge: CurrentCapacity is a percentage on Apple silicon.
        var percent = int("CurrentCapacity") ?? 0
        if let maxPercent = int("MaxCapacity"), maxPercent > 100, maxPercent > 0 {
            percent = Int((Double(percent) / Double(maxPercent) * 100).rounded())
        }

        let voltage = int("Voltage")  // mV
        let amperage = (props["InstantAmperage"] as? NSNumber ?? props["Amperage"] as? NSNumber)?.int64Value  // mA, signed
        var power: Double?
        if let voltage, let amperage, amperage != 0 {
            power = Double(voltage) * Double(amperage) / 1_000_000
        }

        // Hundredths of a degree Celsius.
        let temperature = int("Temperature").flatMap { $0 > 0 ? Double($0) / 100 : nil }

        let adapterDetails = props["AdapterDetails"] as? [String: Any]
        var adapterName = (adapterDetails?["Name"] as? String)?.trimmingCharacters(in: .whitespaces)
        if adapterName?.isEmpty == true { adapterName = nil }
        var adapterWatts = int("Watts", in: adapterDetails)
        if let details = IOPSCopyExternalPowerAdapterDetails()?.takeRetainedValue() as? [String: Any],
           let watts = (details[kIOPSPowerAdapterWattsKey] as? NSNumber)?.intValue, watts > 0 {
            adapterWatts = watts
        }

        let pluggedIn = props["ExternalConnected"] as? Bool ?? false
        let charging = props["IsCharging"] as? Bool ?? false
        let condition = Self.condition()
        let minutes = int(charging ? "AvgTimeToFull" : "AvgTimeToEmpty") ?? int("TimeRemaining")

        return BatteryReading(
            percent: min(max(percent, 0), 100),
            pluggedIn: pluggedIn,
            charging: charging,
            fullyCharged: props["FullyCharged"] as? Bool ?? false,
            cycles: int("CycleCount") ?? 0,
            designCycles: int("DesignCycleCount9C") ?? int("DesignCycleCount"),
            fullCapacity: full,
            designCapacity: design,
            condition: condition.title,
            needsService: condition.needsService,
            temperature: temperature,
            power: power,
            adapterWatts: pluggedIn ? adapterWatts : nil,
            adapterName: pluggedIn ? adapterName : nil,
            // 65535 means "still calculating".
            minutesRemaining: minutes.flatMap { $0 > 0 && $0 < 6000 ? $0 : nil })
    }

    /// The condition System Settings shows, from the power sources API:
    /// BatteryHealthCondition ("Service Recommended", "Check Battery"...)
    /// when macOS has a concern, else BatteryHealth ("Good" → Normal).
    private static func condition() -> (title: String, needsService: Bool) {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else {
            return ("Normal", false)
        }
        for source in list {
            guard let description = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  description[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            if let concern = description["BatteryHealthCondition"] as? String, !concern.isEmpty {
                return (concern, true)
            }
            switch description[kIOPSBatteryHealthKey] as? String {
            case "Poor": return ("Service Recommended", true)
            case "Fair": return ("Fair", false)
            default: return ("Normal", false)
            }
        }
        return ("Normal", false)
    }
}

/// One day's maximum capacity.
struct BatterySample: Codable, Equatable {
    let date: Date
    let health: Double
    let cycles: Int
}

/// `~/Library/Application Support/Eddeh/battery-history.json`, one sample
/// a day, the last 5 years.
enum BatteryLog {
    private static var url: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Eddeh/battery-history.json")
    }

    static func load() -> [BatterySample] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([BatterySample].self, from: data)) ?? []
    }

    static func save(_ samples: [BatterySample]) {
        let kept = samples.suffix(5 * 366)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(Array(kept)) else { return }
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }
}

/// What System Settings and System Information show for the battery. macOS
/// gives its Maximum Capacity ("Maximum Capacity Percent") and condition
/// only to apps with a private entitlement, and on Ahmed's Mac it matched
/// no I/O Registry value (91% against NominalChargeCapacity 89.9% and
/// AppleRawMaxCapacity 87.4%), so it comes from `system_profiler`, which
/// has the entitlement. About 0.1 s; run off the main thread.
struct MacBatteryReport: Sendable {
    var maximumCapacity: Double?
    /// "Good", or what System Information shows instead.
    var health: String?

    func apply(to reading: inout BatteryReading) {
        if let maximumCapacity { reading.reportedHealth = maximumCapacity }
        if let health, health != "Good", !reading.needsService {
            reading.condition = health == "Poor" ? "Service Recommended" : health
            reading.needsService = health != "Fair"
        }
    }

    static func read() -> MacBatteryReport? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/system_profiler")
        process.arguments = ["SPPowerDataType", "-xml"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard let root = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [[String: Any]],
              let items = root.first?["_items"] as? [[String: Any]] else { return nil }
        for item in items {
            guard let info = item["sppower_battery_health_info"] as? [String: Any] else { continue }
            var report = MacBatteryReport()
            if let text = info["sppower_battery_health_maximum_capacity"] as? String,
               let value = Double(text.trimmingCharacters(in: CharacterSet(charactersIn: "% "))), value > 0 {
                report.maximumCapacity = value / 100
            }
            report.health = info["sppower_battery_health"] as? String
            return report
        }
        return nil
    }
}
