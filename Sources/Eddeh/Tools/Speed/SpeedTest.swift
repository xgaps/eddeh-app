import Foundation

/// Internet speed, measured with macOS's own `networkQuality` tool
/// (/usr/bin/networkQuality, macOS 12+). It talks to Apple's servers, so
/// nothing third-party is needed. `-s` runs download and upload one after
/// the other, as speedtest.net does, which takes about 20 seconds. `-c`
/// prints one JSON object at the end: throughputs in bits per second and,
/// since macOS 13, `base_rtt` (idle latency in ms).
///
/// While it runs, `live` says how far it is (Ahmed, 2026-12-13: "can the
/// internet speed test show some progress when testing ?"). With `-c`
/// networkQuality prints nothing until the end, so the live numbers come
/// from the Mac's own byte counters on its Wi-Fi and Ethernet interfaces
/// (`InterfaceBytes`), read four times a second: what comes in is the
/// download, what goes out the upload, and which of the two runs tells
/// the phase. They read a few percent above networkQuality's own result
/// (packet headers, other traffic); the result replaces them at the end.
@MainActor
final class SpeedTest: ObservableObject {
    static let shared = SpeedTest()

    struct Result: Codable, Equatable {
        var download: Double   // bits per second
        var upload: Double     // bits per second
        var latency: Double?   // ms, idle (Speedtest's "Ping")
        var downLatency: Double?  // ms, while downloading
        var upLatency: Double?    // ms, while uploading
        var interface: String?
        var date: Date
    }

    @Published private(set) var last: Result?
    @Published private(set) var running = false
    @Published private(set) var failed = false
    /// How far a running test is; nil when none runs. After a test that
    /// worked it stays `.done` for a moment, so the ring can close.
    @Published private(set) var live: Live?

    enum Phase: String {
        /// networkQuality is fetching its configuration; little flows yet.
        case starting
        case download
        case upload
        /// The result is in; the ring closes, then `live` goes.
        case done

        /// The gauge's name while it runs.
        var title: String {
            switch self {
            case .starting: return "Testing"
            case .download: return "Download"
            case .upload: return "Upload"
            case .done: return "Internet"
            }
        }
    }

    struct Live: Equatable {
        var phase: Phase = .starting
        /// Bits per second over the last second, in and out.
        var down: Double = 0
        var up: Double = 0
        /// 0...1 for a ring. networkQuality doesn't say how long each
        /// direction runs (until its numbers settle, a few seconds to
        /// about ten), so each half creeps toward its end and the upload
        /// starts the second half.
        var progress: Double = 0

        /// The rate of the direction being measured.
        var current: Double { phase == .upload ? up : down }
    }

    nonisolated private static let tool = "/usr/bin/networkQuality"
    private static let storeKey = "SpeedTestLast"
    private var pid: Int32?
    private var canceled = false
    private var sampler: Task<Void, Never>?
    private var meter = Meter()
    /// Counts runs, so a late "clear the done state" can't end a new run.
    private var generation = 0
    /// Called once the running test ends (`run(then:)`).
    private var afterRun: ((Result?) -> Void)?

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.storeKey) {
            last = try? JSONDecoder().decode(Result.self, from: data)
        }
    }

    static var isAvailable: Bool { FileManager.default.isExecutableFile(atPath: tool) }

    /// Starts a test unless one is running. With `announce`, the HUD shows
    /// the result (used by the hotkey, when the popover may be closed).
    /// `then` gets the result (nil when it failed or was stopped); the
    /// hourly sample uses it to say when the speed changed.
    func run(announce: Bool = false, then: ((Result?) -> Void)? = nil) {
        guard !running else {
            if announce { HUD.shared.show("Testing internet speed…", symbol: "speedometer") }
            return
        }
        guard Self.isAvailable else {
            failed = true
            if announce { HUD.shared.show("networkQuality isn't on this Mac", symbol: "exclamationmark.triangle") }
            return
        }
        running = true
        failed = false
        canceled = false
        afterRun = then
        generation += 1
        startSampling()
        if announce { HUD.shared.show("Testing internet speed…", symbol: "speedometer") }

        Task.detached(priority: .utility) {
            let result = Self.measure { pid in
                Task { @MainActor in SpeedTest.shared.pid = pid }
            }
            await MainActor.run { SpeedTest.shared.finish(result, announce: announce) }
        }
    }

    /// Stops a running test; the card goes back to the last result.
    func cancel() {
        guard running else { return }
        canceled = true
        if let pid { kill(pid, SIGTERM) }
    }

    /// Runs networkQuality and waits for it (off the main thread).
    nonisolated private static func measure(started: @escaping @Sendable (Int32) -> Void) -> Result? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = ["-c", "-s"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return nil }
        let pid = process.processIdentifier
        started(pid)
        // Stop a test that hangs (no network, a captive portal).
        let watchdog = DispatchWorkItem { kill(pid, SIGTERM) }
        DispatchQueue.global().asyncAfter(deadline: .now() + 90, execute: watchdog)
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        watchdog.cancel()
        return parse(data)
    }

    private func finish(_ result: Result?, announce: Bool) {
        running = false
        pid = nil
        sampler?.cancel()
        sampler = nil
        DebugHooks.note("speed: live \(meter.summary)")
        let after = afterRun
        afterRun = nil
        defer { after?(result) }
        if result != nil {
            // Close the ring, then let it fade (RingGauge keeps its length
            // while it fades).
            live = Live(phase: .done, down: live?.down ?? 0, up: live?.up ?? 0, progress: 1)
            let run = generation
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 600_000_000)
                guard let self, self.generation == run, !self.running else { return }
                self.live = nil
            }
        } else {
            live = nil
        }
        if let result {
            DebugHooks.note("speed: \(Self.mbps(result.download)) down, \(Self.mbps(result.upload)) up, "
                + "\(result.latency.map(Self.ms) ?? "no latency") via \(result.interface ?? "?")")
        } else {
            DebugHooks.note("speed: failed")
        }
        guard let result else {
            failed = !canceled
            if announce { HUD.shared.show("Speed test failed", symbol: "wifi.exclamationmark") }
            return
        }
        last = result
        if let data = try? JSONEncoder().encode(result) {
            UserDefaults.standard.set(data, forKey: Self.storeKey)
        }
        if announce {
            HUD.shared.show("↓ \(Self.mbps(result.download))  ↑ \(Self.mbps(result.upload))", symbol: "speedometer", duration: 4)
        }
    }

    // MARK: Live progress

    private func startSampling() {
        meter = Meter()
        meter.sample(InterfaceBytes.read())
        live = Live()
        sampler?.cancel()
        sampler = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, self.running, !Task.isCancelled else { return }
                let before = self.meter.phase
                self.live = self.meter.sample(InterfaceBytes.read())
                if self.meter.phase != before {
                    DebugHooks.note("speed: \(self.meter.phase.rawValue) from \(String(format: "%.1f", self.meter.elapsed)) s")
                }
            }
        }
    }

    /// Turns byte counters into rates, a phase and a progress.
    struct Meter {
        private var previous: [String: InterfaceBytes.Counts] = [:]
        private var totalIn: UInt64 = 0
        private var totalOut: UInt64 = 0
        /// Running totals over the last second (time, in, out).
        private var window: [(time: TimeInterval, inBytes: UInt64, outBytes: UInt64)] = []
        private let start = ProcessInfo.processInfo.systemUptime
        private var phaseStart: TimeInterval = 0
        private var upVotes = 0
        private var progress: Double = 0
        private var peakDown: Double = 0
        private var peakUp: Double = 0
        private(set) var phase: Phase = .starting

        var elapsed: TimeInterval { ProcessInfo.processInfo.systemUptime - start }

        var summary: String {
            "peak ↓ \(SpeedTest.mbps(peakDown)) ↑ \(SpeedTest.mbps(peakUp)), ended \(phase.rawValue) at "
                + String(format: "%.1f s", elapsed)
        }

        @discardableResult
        mutating func sample(_ counts: [String: InterfaceBytes.Counts]) -> Live {
            for (name, now) in counts {
                guard let before = previous[name] else { continue }
                // The counters are 32 bits and wrap; a counter that went
                // back (the interface came up again) counts as nothing.
                let inDelta = now.inBytes &- before.inBytes
                let outDelta = now.outBytes &- before.outBytes
                if inDelta < 1 << 31 { totalIn += UInt64(inDelta) }
                if outDelta < 1 << 31 { totalOut += UInt64(outDelta) }
            }
            previous = counts
            let time = elapsed
            window.append((time: time, inBytes: totalIn, outBytes: totalOut))
            while window.count > 2, time - window[1].time >= 1 { window.removeFirst() }

            // Shown: over the last second, so the number doesn't jitter.
            // The phase goes by the last look alone, so it turns quickly.
            var down = 0.0, up = 0.0, downNow = 0.0, upNow = 0.0
            if let first = window.first, let last = window.last, last.time - first.time > 0.1 {
                let span = last.time - first.time
                down = Double(last.inBytes - first.inBytes) * 8 / span
                up = Double(last.outBytes - first.outBytes) * 8 / span
                let before = window[window.count - 2]
                let step = last.time - before.time
                if step > 0.05 {
                    downNow = Double(last.inBytes - before.inBytes) * 8 / step
                    upNow = Double(last.outBytes - before.outBytes) * 8 / step
                }
            }

            // `-s` downloads first, then uploads. A download also sends
            // a little (acknowledgements), so the upload counts as started
            // once more goes out than comes in for two looks in a row.
            let floor = 2_000_000.0
            switch phase {
            case .starting:
                if downNow > floor, downNow >= upNow { enter(.download, at: time) }
                else if upNow > floor, upNow > downNow { enter(.upload, at: time) }
            case .download:
                upVotes = (upNow > floor / 2 && upNow > downNow * 1.5) ? upVotes + 1 : 0
                if upVotes >= 2 { enter(.upload, at: time) }
            case .upload, .done:
                break
            }
            if phase == .download { peakDown = max(peakDown, down) }
            if phase == .upload { peakUp = max(peakUp, up) }

            let inPhase = time - phaseStart
            let creep = 1 - exp(-inPhase / 5)
            let target: Double
            switch phase {
            case .starting: target = 0.05 * (1 - exp(-time / 1.5))
            case .download: target = 0.05 + 0.43 * creep
            case .upload: target = 0.5 + 0.47 * creep
            case .done: target = 1
            }
            progress = max(progress, target)
            return Live(phase: phase, down: down, up: up, progress: progress)
        }

        private mutating func enter(_ next: Phase, at time: TimeInterval) {
            phase = next
            phaseStart = time
            upVotes = 0
        }
    }

    nonisolated static func parse(_ data: Data) -> Result? {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let down = (json["dl_throughput"] as? NSNumber)?.doubleValue,
              let up = (json["ul_throughput"] as? NSNumber)?.doubleValue,
              down > 0 || up > 0 else { return nil }
        var latency = (json["base_rtt"] as? NSNumber)?.doubleValue
        if latency == nil, let rpm = (json["responsiveness"] as? NSNumber)?.doubleValue, rpm > 0 {
            latency = 60_000 / rpm
        }
        // Latency under load: networkQuality reports responsiveness in
        // round trips per minute (RPM) while each direction runs.
        func loaded(_ key: String) -> Double? {
            guard let rpm = (json[key] as? NSNumber)?.doubleValue, rpm > 0 else { return nil }
            return 60_000 / rpm
        }
        return Result(download: down, upload: up, latency: latency,
                      downLatency: loaded("dl_responsiveness"), upLatency: loaded("ul_responsiveness"),
                      interface: json["interface_name"] as? String, date: Date())
    }

    /// "412 Mbps", "8.4 Mbps", "1.2 Gbps".
    nonisolated static func mbps(_ bitsPerSecond: Double) -> String {
        let value = bitsPerSecond / 1_000_000
        if value >= 1000 { return String(format: "%.1f Gbps", value / 1000) }
        if value >= 10 { return String(format: "%.0f Mbps", value) }
        return String(format: "%.1f Mbps", value)
    }

    /// The big number and its unit for the card: "698" Mbps, "31.5",
    /// "8.42", or "1.25" Gbps. Fewer decimals as the number grows, so it
    /// stays about four digits wide.
    nonisolated static func bigNumber(_ bitsPerSecond: Double) -> (value: String, unit: String) {
        var value = bitsPerSecond / 1_000_000
        var unit = "Mbps"
        if value >= 1000 { value /= 1000; unit = "Gbps" }
        let format = value >= 100 ? "%.0f" : (value >= 10 ? "%.1f" : "%.2f")
        return (String(format: format, value), unit)
    }

    nonisolated static func ms(_ value: Double) -> String { String(format: "%.0f ms", value) }
}

/// Bytes in and out so far on each Wi-Fi and Ethernet interface (en*)
/// that is up, from `getifaddrs`. VPN tunnels are left out: what goes
/// through one also goes through en*, and would count twice.
enum InterfaceBytes {
    struct Counts {
        var inBytes: UInt32
        var outBytes: UInt32
    }

    static func read() -> [String: Counts] {
        var list: [String: Counts] = [:]
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [:] }
        defer { freeifaddrs(first) }
        var cursor = first
        while let entry = cursor {
            cursor = entry.pointee.ifa_next
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.pointee.ifa_addr, Int32(address.pointee.sa_family) == AF_LINK,
                  let data = entry.pointee.ifa_data else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let stats = data.assumingMemoryBound(to: if_data.self).pointee
            list[name] = Counts(inBytes: stats.ifi_ibytes, outBytes: stats.ifi_obytes)
        }
        return list
    }
}
