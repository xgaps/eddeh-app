import AppKit
import CoreAudio
import Foundation
import IOKit.ps
import Network

/// A light check of the internet once a day, at a random time of the day
/// (Ahmed, 2026-12-18: first "a sample for 100k" every hour, built and
/// installed; then "let's do 2mb but every day once", "like random time of
/// the day"): 2 MB from Apple's networkQuality servers plus three tiny
/// requests for the ping, where a full test moves close to a gigabyte on
/// a fast line. A random time, so the days compare like with like over
/// time instead of always the same busy hour.
///
/// **What it can and can't tell.** 2 MB lasts long enough for TCP to get
/// going, so it follows the line's speed far better than 100 KB did
/// (which read about 25 Mbps on his line: latency), but on a fast line it
/// still ends before full speed and reads under it. It is only compared
/// with earlier samples, never shown as the speed.
///
/// **Nothing is kept:** the bytes are counted as they arrive and
/// dropped (an ephemeral session, no cache), so no file is written; only
/// the numbers go into `speed-samples.json`.
///
/// **When it differs from usual** (his ask, 08:11 UTC, about the 100 KB
/// sample: "if the speed to download that 100k file is slower than usual or faster than usual do
/// the actuall test ... if it was done couple hours ago and the speed has
/// changed little bit ignore it, or if it was done like 20 minutes ago and
/// speed changed dramatically do the thing and alert the user", then "it
/// can be smart"): see `judge`. A second sample must agree first, then the full test runs,
/// and if it differs from the full test before it, a confirmation says so.
///
/// Skipped on a phone's hotspot or Low Data Mode, on battery, while a
/// camera or the microphone is in use (a call), while a full test runs,
/// right after waking, and while the network is busy (an upload, a call
/// on another device's screen share...).
@MainActor
final class SpeedSample: ObservableObject {
    static let shared = SpeedSample()

    struct Entry: Codable, Equatable {
        var date: Date
        /// ms: the lowest of three round trips on a warm connection.
        var ping: Double?
        /// ms: the TCP handshake of the first request.
        var connect: Double?
        /// Bytes of the sample that arrived, and in how long (from the
        /// first byte to the last).
        var bytes: Int
        var seconds: Double?
        var interface: String?
        var failed: Bool

        /// Bits per second of the sample. Not the line's speed (see above).
        var rate: Double? {
            guard !failed, let seconds, seconds > 0.0005, bytes >= SpeedSample.size / 2 else { return nil }
            return Double(bytes) * 8 / seconds
        }
    }

    /// What to do with a sample that came in.
    enum Decision: Equatable {
        /// Fewer than `baselineLeast` earlier samples to compare with.
        case noBaseline
        /// The change is within what samples do by themselves, given how
        /// long ago the last full test was.
        case usual
        /// The last full test was under `cooldown` ago.
        case tooSoon
        /// `dailyLimit` full tests ran by themselves in the last 24 hours.
        case limit
        /// Run the full test.
        case test
    }

    /// How a sample compares with usual, for `judge`'s caller and the log.
    struct Judgment {
        /// The sample over usual (2 = twice as fast, 0.5 = half).
        var ratio: Double
        /// How much samples vary by themselves (log spread).
        var noise: Double
        /// The change in units of that spread.
        var score: Double
        /// The score needed now, given the last full test's age.
        var needed: Double
        var decision: Decision

        var summary: String {
            String(format: "%.2fx usual, spread %.2f, score %.1f of %.1f needed: ", ratio, noise, score, needed)
                + String(describing: decision)
        }
    }

    @Published private(set) var entries: [Entry] = []
    @Published private(set) var running = false
    /// Why the last check that was due didn't run; nil once one ran.
    @Published private(set) var skipped: String?

    nonisolated static let size = 2_000_000
    /// The daily sample falls at a random time between these (seconds
    /// after local midnight, 9:00 to 21:00), when the Mac is likely awake
    /// and in use. Asleep then, it runs at the first look after.
    nonisolated static let dayFrom: TimeInterval = 9 * 3600
    nonisolated static let dayTo: TimeInterval = 21 * 3600
    /// No full test starts by itself under this long after the last one,
    /// and at most `dailyLimit` a day do (each moves close to a gigabyte
    /// on a fast line).
    nonisolated static let cooldown: TimeInterval = 10 * 60
    nonisolated static let dailyLimit = 3
    /// Samples compared with: the last `baselineCount` on the same
    /// interface (at least `baselineLeast`), taken after `baselineFrom`:
    /// about two weeks of days.
    static let baselineCount = 14
    nonisolated static let baselineLeast = 2
    /// The network counts as busy over this (bits per second, over 2 s).
    nonisolated static let busyIn = 5_000_000.0
    nonisolated static let busyOut = 1_000_000.0
    private static let keepFor: TimeInterval = 30 * 24 * 3600
    private static let onKey = "SpeedSampleDaily"
    private static let lastKey = "SpeedSampleLast"
    /// When the next daily sample is due.
    private static let nextKey = "SpeedSampleNext"
    private static let baselineKey = "SpeedSampleBaselineFrom"
    private static let autoKey = "SpeedSampleAutoTests"

    nonisolated static let configURL = URL(string: "https://mensura.cdn-apple.com/api/v1/gm/config")!
    nonisolated static let smallURL = URL(string: "https://mensura.cdn-apple.com/api/v1/gm/small")!
    nonisolated static let largeURL = URL(string: "https://mensura.cdn-apple.com/api/v1/gm/large")!

    var isOn: Bool {
        get { UserDefaults.standard.object(forKey: Self.onKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: Self.onKey); objectWillChange.send() }
    }

    private var timer: Timer?
    private var wakeObserver: NSObjectProtocol?
    private var holdUntil = Date().addingTimeInterval(120)
    private let monitor = NWPathMonitor()
    private var path = PathState()

    struct PathState {
        var satisfied = true
        var expensive = false
        var constrained = false
        var interface: String?
    }

    private init() {
        entries = Self.load()
        monitor.pathUpdateHandler = { path in
            let state = PathState(satisfied: path.status == .satisfied, expensive: path.isExpensive,
                                  constrained: path.isConstrained,
                                  interface: path.availableInterfaces.first?.name)
            Task { @MainActor in SpeedSample.shared.path = state }
        }
        monitor.start(queue: DispatchQueue(label: "app.eddeh.speed-sample.path"))
        // Right after waking the network may not be back yet.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { SpeedSample.shared.holdUntil = Date().addingTimeInterval(90) }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { _ in
            MainActor.assumeIsolated { SpeedSample.shared.check() }
        }
        timer?.tolerance = 30
        // The first look a little after launch (`holdUntil`).
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 125_000_000_000)
            SpeedSample.shared.check()
        }
    }

    // MARK: When

    /// A random time between `dayFrom` and `dayTo` on the day of `day`.
    nonisolated static func randomTime(onDayOf day: Date) -> Date {
        Calendar.current.startOfDay(for: day).addingTimeInterval(Double.random(in: dayFrom..<dayTo))
    }

    /// When the next daily sample is due. The first time: a random time
    /// today if it is still ahead, else tomorrow.
    var due: Date {
        if let next = UserDefaults.standard.object(forKey: Self.nextKey) as? Date { return next }
        var next = Self.randomTime(onDayOf: Date())
        if next <= Date(), let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) {
            next = Self.randomTime(onDayOf: tomorrow)
        }
        UserDefaults.standard.set(next, forKey: Self.nextKey)
        return next
    }

    /// After the day's sample: a random time tomorrow.
    private func scheduleNext() {
        guard let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date()) else { return }
        let next = Self.randomTime(onDayOf: tomorrow)
        UserDefaults.standard.set(next, forKey: Self.nextKey)
        DebugHooks.note("speed sample: next at \(next)")
    }

    /// Takes a sample if one is due and nothing stands in the way; a skipped
    /// one is tried again at the next look (every 5 minutes). `now` (the
    /// debug hook) takes one whatever the time, still with the skips unless
    /// `force`, and leaves the day's sample where it is.
    func check(now: Bool = false, force: Bool = false) {
        guard !running, isOn || now else { return }
        guard now || Date() >= due else { return }
        if !force, let reason = skipReason() {
            if skipped != reason { DebugHooks.note("speed sample: skipped, \(reason)") }
            skipped = reason
            return
        }
        running = true
        Task { @MainActor in
            if !force, let busy = await Self.busyNetwork() {
                DebugHooks.note("speed sample: skipped, the network is busy (\(busy))")
                skipped = "the network is busy"
                running = false
                return
            }
            UserDefaults.standard.set(Date(), forKey: Self.lastKey)
            if !now { scheduleNext() }
            skipped = nil
            let entry = await Self.measureOff(interface: path.interface)
            add(entry)
            note(entry)
            await react(to: entry, force: force)
            running = false
        }
    }

    /// Why a sample shouldn't run now, in words for the log and the tooltip.
    func skipReason() -> String? {
        if !path.satisfied { return "no network" }
        if path.expensive { return "on a phone's hotspot" }
        if path.constrained { return "Low Data Mode is on" }
        if Self.onBattery() { return "on battery" }
        if CameraWatch.shared.since != nil { return "a camera is on" }
        if Self.microphoneInUse() { return "the microphone is in use" }
        if SpeedTest.shared.running { return "a speed test is running" }
        if Date() < holdUntil { return "just started or woke" }
        return nil
    }

    nonisolated static func onBattery() -> Bool {
        // kIOPMBatteryPowerKey is "Battery Power".
        let source = IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String?
        return source == "Battery Power"
    }

    /// Any app recording from the input device macOS uses.
    static func microphoneInUse() -> Bool {
        guard let device = SoundDevice.defaultDevice(input: true) else { return false }
        var address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceIsRunningSomewhere,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var running = UInt32(0)
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &address, 0, nil, &size, &running) == noErr && running != 0
    }

    /// The in and out rates over 2 s when either is over its limit.
    static func busyNetwork() async -> String? {
        let before = InterfaceBytes.read()
        let start = ProcessInfo.processInfo.systemUptime
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        let after = InterfaceBytes.read()
        let span = ProcessInfo.processInfo.systemUptime - start
        guard span > 0.5 else { return nil }
        var inBytes = 0.0, outBytes = 0.0
        for (name, now) in after {
            guard let then = before[name] else { continue }
            let inDelta = now.inBytes &- then.inBytes, outDelta = now.outBytes &- then.outBytes
            if inDelta < 1 << 31 { inBytes += Double(inDelta) }
            if outDelta < 1 << 31 { outBytes += Double(outDelta) }
        }
        let down = inBytes * 8 / span, up = outBytes * 8 / span
        guard down > busyIn || up > busyOut else { return nil }
        return "↓ \(SpeedTest.mbps(down)) ↑ \(SpeedTest.mbps(up))"
    }

    // MARK: Changes from usual

    /// The usual sample rates on this interface: the last samples since
    /// the baseline was last set.
    func baselineRates(interface: String?, before date: Date) -> [Double] {
        let from = UserDefaults.standard.object(forKey: Self.baselineKey) as? Date ?? .distantPast
        return entries.filter { $0.date >= from && $0.date < date && $0.interface == interface }
            .suffix(Self.baselineCount).compactMap(\.rate)
    }

    /// "Smart" (Ahmed, 08:13 UTC, after his examples: "what i mean is it
    /// can be smart"): no fixed steps. How far the sample moved is measured
    /// against how much samples on this line vary by themselves (the
    /// spread of the earlier ones, in log terms), and the move needed
    /// shrinks smoothly as the last full test gets older: right after a
    /// test only a dramatic move counts, hours later a clear one does, a
    /// little one never does. On a steady line with a spread of 0.15 that
    /// is about 2.9 times usual (or a third) 20 minutes after a test, 1.9
    /// times two hours after, 1.35 times after six hours or with no test.
    /// With one sample a day the last test is mostly days old, so it is
    /// the last case unless he ran one himself that day.
    nonisolated static func judge(rate: Double, usual rates: [Double], sinceTest: TimeInterval?,
                                  autoToday: Int) -> Judgment {
        let logs = rates.filter { $0 > 0 }.map { log($0) }.sorted()
        guard rate > 0, logs.count >= baselineLeast else {
            return Judgment(ratio: 1, noise: 0, score: 0, needed: 0, decision: .noBaseline)
        }
        func median(_ list: [Double]) -> Double {
            let middle = list.count / 2
            return list.count % 2 == 1 ? list[middle] : (list[middle - 1] + list[middle]) / 2
        }
        let center = median(logs)
        // A robust spread (median absolute deviation). With few samples it
        // can't be trusted to be small, so it starts at a guess and only
        // the samples' own spread can raise it; it never goes under 0.15
        // (about 16%), or a very steady line would test at every wobble
        // (samples at different times of the day differ more than samples
        // an hour apart did).
        let mad = median(logs.map { abs($0 - center) }.sorted()) * 1.4826
        let guess = logs.count >= 5 ? 0.15 : 0.25
        let noise = max(mad, guess)
        let move = abs(log(rate) - center)
        let score = move / noise
        // 2 spreads when the last test is long ago or there is none, up to
        // 8 right after one, halving every 1.4 hours (an e-folding of 2 h).
        let age = sinceTest ?? .infinity
        let needed = 2.0 + 6.0 * exp(-age / 7200)
        let decision: Decision
        if score < needed || move < log(1.25) {
            decision = .usual
        } else if autoToday >= dailyLimit {
            decision = .limit
        } else if age < cooldown {
            decision = .tooSoon
        } else {
            decision = .test
        }
        return Judgment(ratio: exp(log(rate) - center), noise: noise, score: score, needed: needed, decision: decision)
    }

    private var autoTests: [Date] {
        get { (UserDefaults.standard.array(forKey: Self.autoKey) as? [Date] ?? []).filter { Date().timeIntervalSince($0) < 86400 } }
        set { UserDefaults.standard.set(newValue, forKey: Self.autoKey) }
    }

    private func react(to entry: Entry, force: Bool) async {
        guard let rate = entry.rate else { return }
        let rates = baselineRates(interface: entry.interface, before: entry.date)
        let sinceTest = SpeedTest.shared.last.map { Date().timeIntervalSince($0.date) }
        let first = Self.judge(rate: rate, usual: rates, sinceTest: sinceTest, autoToday: autoTests.count)
        DebugHooks.note("speed sample: \(first.summary)")
        guard first.decision == .test else { return }

        // One sample can be off by itself: a second one must move the same
        // way, at least half as far in the same units.
        let again = await Self.measureOff(interface: path.interface)
        add(again)
        note(again)
        guard let second = again.rate else { return }
        let check = Self.judge(rate: second, usual: rates, sinceTest: sinceTest, autoToday: autoTests.count)
        DebugHooks.note("speed sample: again \(check.summary)")
        guard (check.ratio > 1) == (first.ratio > 1), check.score >= first.needed / 2 else {
            DebugHooks.note("speed sample: the second sample doesn't agree, no full test")
            return
        }
        guard force || skipReason() == nil else { return }

        autoTests = autoTests + [Date()]
        // The samples from now on are compared with these two.
        UserDefaults.standard.set(entry.date, forKey: Self.baselineKey)
        let before = SpeedTest.shared.last
        DebugHooks.note("speed sample: running the full test")
        SpeedTest.shared.run(announce: false) { result in
            SpeedSample.shared.fullTestDone(result, before: before)
        }
    }

    /// Says so when the full test differs from the one before it by 30%
    /// or more (same interface). A sample that was off alone says nothing.
    private func fullTestDone(_ result: SpeedTest.Result?, before: SpeedTest.Result?) {
        guard let result else { return }
        guard let before, before.interface == result.interface, before.download > 0, result.download > 0 else {
            DebugHooks.note("speed sample: full test done, nothing to compare with")
            return
        }
        let ratio = result.download / before.download
        DebugHooks.note("speed sample: full test \(SpeedTest.mbps(result.download)), was \(SpeedTest.mbps(before.download))")
        guard ratio <= 1 / 1.3 || ratio >= 1.3 else { return }
        let word = ratio < 1 ? "slower" : "faster"
        HUD.shared.show("Internet \(word): ↓ \(SpeedTest.mbps(result.download)), was \(SpeedTest.mbps(before.download))",
                        symbol: ratio < 1 ? "wifi.exclamationmark" : "speedometer", duration: 6)
    }

    // MARK: Words

    /// A line for the Internet gauge's tooltip.
    var helpLine: String? {
        guard isOn else { return nil }
        if let skipped { return "Daily check skipped: \(skipped), trying again soon." }
        guard let last = entries.last else { return nil }
        let time = DateFormatter.localizedString(from: last.date, dateStyle: .short, timeStyle: .short)
        if last.failed { return "Daily check \(time) couldn't reach the internet." }
        return "Daily check \(time): ping \(last.ping.map(SpeedTest.ms) ?? "unknown")."
    }

    private func note(_ entry: Entry) {
        if entry.failed {
            DebugHooks.note("speed sample: failed via \(entry.interface ?? "?")")
            return
        }
        DebugHooks.note("speed sample: \(entry.bytes) bytes in "
            + "\(entry.seconds.map { String(format: "%.0f ms", $0 * 1000) } ?? "?"), "
            + "ping \(entry.ping.map(SpeedTest.ms) ?? "?"), connect \(entry.connect.map(SpeedTest.ms) ?? "?") "
            + "via \(entry.interface ?? "?")")
    }

    // MARK: Store

    private static var storeURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Eddeh", isDirectory: true)
            .appendingPathComponent("speed-samples.json")
    }

    private static func load() -> [Entry] {
        guard let data = try? Data(contentsOf: storeURL),
              let list = try? JSONDecoder().decode([Entry].self, from: data) else { return [] }
        return list.filter { Date().timeIntervalSince($0.date) < keepFor }
    }

    private func add(_ entry: Entry) {
        entries.append(entry)
        entries.removeAll { Date().timeIntervalSince($0.date) >= Self.keepFor }
        let url = Self.storeURL
        let list = entries
        Task.detached(priority: .utility) {
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            if let data = try? JSONEncoder().encode(list) { try? data.write(to: url, options: .atomic) }
        }
    }

    /// The JSON of the debug hook: settings, state and the samples.
    func stateJSON() -> Data? {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let list = (try? JSONSerialization.jsonObject(with: encoder.encode(entries))) ?? []
        let info: [String: Any] = [
            "on": isOn, "running": running, "skipped": skipped ?? "", "skipNow": skipReason() ?? "",
            "interface": path.interface ?? "", "autoTestsToday": autoTests.count,
            "next": ISO8601DateFormatter().string(from: due),
            "baseline": baselineRates(interface: path.interface, before: Date()),
            "entries": list,
        ]
        return try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys])
    }

    // MARK: Measuring

    private nonisolated static func measureOff(interface: String?) async -> Entry {
        await Task.detached(priority: .utility) { await SpeedSample.measure(interface: interface) }.value
    }

    /// The config (warms the connection and says where the files are),
    /// three tiny requests for the ping, then 2 MB.
    nonisolated static func measure(interface: String?) async -> Entry {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 15
        // 2 MB takes 16 s at 1 Mbps.
        config.timeoutIntervalForResource = 45
        config.httpMaximumConnectionsPerHost = 1
        config.waitsForConnectivity = false
        // A second guard besides the skips.
        config.allowsExpensiveNetworkAccess = false
        config.allowsConstrainedNetworkAccess = false
        let session = URLSession(configuration: config)
        defer { session.invalidateAndCancel() }
        var entry = Entry(date: Date(), ping: nil, connect: nil, bytes: 0, seconds: nil, interface: interface, failed: true)

        let first = await Fetch.get(Self.configURL, cap: 16_384, in: session)
        guard first.ok else { return entry }
        entry.connect = first.handshake
        var small = smallURL, large = largeURL
        if let json = try? JSONSerialization.jsonObject(with: first.data) as? [String: Any],
           let urls = json["urls"] as? [String: Any] {
            if let text = urls["small_https_download_url"] as? String, let url = URL(string: text) { small = url }
            if let text = urls["large_https_download_url"] as? String, let url = URL(string: text) { large = url }
        }

        var trips: [Double] = []
        for _ in 0..<3 {
            let ping = await Fetch.get(small, cap: 4096, in: session)
            if ping.ok, let trip = ping.roundTrip { trips.append(trip) }
        }
        entry.ping = trips.min()

        var request = URLRequest(url: large)
        request.setValue("bytes=0-\(size - 1)", forHTTPHeaderField: "Range")
        let sample = await Fetch.get(request, cap: size, in: session)
        entry.bytes = sample.count
        entry.seconds = sample.transfer
        entry.failed = !sample.ok || sample.count < size / 2
        return entry
    }
}

/// One request that counts its bytes and drops them (keeping at most
/// `keep` for the config), stops at `cap`, and says when things happened.
private final class Fetch: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    struct Outcome {
        var ok = false
        var count = 0
        var data = Data()
        /// ms: TCP handshake (nil on a reused connection).
        var handshake: Double?
        /// ms: request sent to the first byte of the answer.
        var roundTrip: Double?
        /// s: first byte to last.
        var transfer: Double?
    }

    private let cap: Int
    private let keep: Int
    private let lock = NSLock()
    private var outcome = Outcome()
    private var status = 0
    private var resumedAt: TimeInterval = 0
    private var responseAt: TimeInterval?
    private var firstByteAt: TimeInterval?
    private var endAt: TimeInterval?
    private var capped = false
    private var done: CheckedContinuation<Outcome, Never>?

    private init(cap: Int, keep: Int) {
        self.cap = cap
        self.keep = keep
    }

    static func get(_ url: URL, cap: Int, in session: URLSession) async -> Outcome {
        await get(URLRequest(url: url), cap: cap, in: session)
    }

    static func get(_ request: URLRequest, cap: Int, in session: URLSession) async -> Outcome {
        var request = request
        request.cachePolicy = .reloadIgnoringLocalCacheData
        let fetch = Fetch(cap: cap, keep: cap <= 16_384 ? cap : 0)
        let task = session.dataTask(with: request)
        task.delegate = fetch
        return await withCheckedContinuation { continuation in
            fetch.lock.lock()
            fetch.done = continuation
            fetch.resumedAt = Self.now
            fetch.lock.unlock()
            task.resume()
        }
    }

    private static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        lock.lock()
        status = (response as? HTTPURLResponse)?.statusCode ?? 0
        responseAt = Self.now
        lock.unlock()
        completionHandler(.allow)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.lock()
        let time = Self.now
        if firstByteAt == nil { firstByteAt = time }
        let take = min(data.count, cap - outcome.count)
        outcome.count += take
        if outcome.data.count < keep { outcome.data.append(data.prefix(min(take, keep - outcome.data.count))) }
        let full = outcome.count >= cap
        if full && !capped { capped = true; endAt = time }
        lock.unlock()
        if full { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let last = metrics.transactionMetrics.last else { return }
        lock.lock()
        if !last.isReusedConnection, let start = last.connectStartDate {
            let end = last.secureConnectionStartDate ?? last.connectEndDate
            if let end { outcome.handshake = end.timeIntervalSince(start) * 1000 }
        }
        if let sent = last.requestStartDate, let answered = last.responseStartDate {
            outcome.roundTrip = answered.timeIntervalSince(sent) * 1000
        }
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        let time = Self.now
        if endAt == nil { endAt = time }
        outcome.ok = (capped || error == nil) && (200..<300).contains(status)
        if outcome.roundTrip == nil, let responseAt { outcome.roundTrip = (responseAt - resumedAt) * 1000 }
        if let firstByteAt, let endAt, outcome.count > 0 { outcome.transfer = endAt - firstByteAt }
        let continuation = done
        done = nil
        let result = outcome
        lock.unlock()
        continuation?.resume(returning: result)
    }
}
