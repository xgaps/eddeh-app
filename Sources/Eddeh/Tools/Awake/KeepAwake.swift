import AppKit
import IOKit.pwr_mgt

/// Keeps the Mac and its screen awake with power assertions, the way the
/// Caffeine app and `caffeinate -di` do, without a helper process: the
/// Mac doesn't sleep, the screen doesn't dim, go dark or lock, and no
/// screen saver starts. With "Keep the display on" off only the Mac stays
/// awake (`caffeinate -i`) and the screen may sleep. The assertions belong
/// to Eddeh, so other apps' sleep prevention is untouched, and macOS
/// drops them if Eddeh quits. Closing the lid still sleeps the Mac.
///
/// A session runs indefinitely, until a time, or while an app runs.
/// Schedules (days plus a from–to time) start and stop sessions of their
/// own; a session started by hand wins over a schedule.
///
/// A session started by hand is saved (UserDefaults KeepAwakeSession) and
/// taken up again when Eddeh starts, if it would still be running: an
/// update, a crash or a restart of the Mac used to end it without a word.
@MainActor
final class KeepAwake: ObservableObject {
    static let shared = KeepAwake()

    enum Session: Equatable {
        case indefinitely
        case until(Date)
        case whileRunning(bundleID: String, name: String)
        case schedule(UUID, until: Date)
    }

    @Published private(set) var session: Session? {
        didSet { saveSession() }
    }
    /// The last custom length, in minutes (UserDefaults KeepAwakeCustom).
    @Published var customMinutes: Int {
        didSet { defaults.set(customMinutes, forKey: Keys.custom) }
    }
    /// Also keep the display from sleeping (UserDefaults KeepAwakeScreenOn;
    /// on unless turned off, as Caffeine does it. Until 2026-12-12 it was
    /// KeepAwakeDisplay and off by default, so the screen went dark and
    /// locked with Keep awake on: Ahmed, "It goes to sleep").
    @Published var keepsDisplayOn: Bool {
        didSet {
            defaults.set(keepsDisplayOn, forKey: Keys.display)
            if session != nil { setAssertion(on: true) }
        }
    }
    @Published private(set) var schedules: [AwakeSchedule] {
        didSet { saveSchedules() }
    }

    var isOn: Bool { session != nil }

    private let defaults = UserDefaults.standard
    /// The Mac stays awake: held for the whole session.
    private var assertion: IOPMAssertionID?
    /// The screen stays on: held beside it while `keepsDisplayOn`.
    private var displayAssertion: IOPMAssertionID?
    private var timer: Timer?
    private var appObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    /// A schedule stopped by hand stays off until this window ends
    /// (UserDefaults KeepAwakeSkipped, so a relaunch doesn't start it again).
    private var skipped: [UUID: Date] = [:] {
        didSet { if skipped != oldValue { saveSkipped() } }
    }

    private enum Keys {
        static let custom = "KeepAwakeCustom"
        static let display = "KeepAwakeScreenOn"
        static let schedules = "KeepAwakeSchedules"
        static let session = "KeepAwakeSession"
        static let skipped = "KeepAwakeSkipped"
    }

    private init() {
        let custom = UserDefaults.standard.integer(forKey: Keys.custom)
        customMinutes = custom > 0 ? custom : 30
        keepsDisplayOn = UserDefaults.standard.object(forKey: Keys.display) as? Bool ?? true
        if let data = UserDefaults.standard.data(forKey: Keys.schedules),
           let saved = try? JSONDecoder().decode([AwakeSchedule].self, from: data) {
            schedules = saved
        } else {
            schedules = []
        }
        if let saved = UserDefaults.standard.dictionary(forKey: Keys.skipped) as? [String: Double] {
            let now = Date()
            for (key, end) in saved {
                let date = Date(timeIntervalSince1970: end)
                if let id = UUID(uuidString: key), date > now { skipped[id] = date }
            }
        }
        // The session from before Eddeh last quit, if it would still run.
        if let saved = Self.savedSession() {
            session = saved
            setAssertion(on: true)
            DebugHooks.note("awake: taken up again, \(describe(saved))")
        } else {
            UserDefaults.standard.removeObject(forKey: Keys.session)
        }
        appObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            MainActor.assumeIsolated { self?.appQuit(app?.bundleIdentifier) }
        }
        // Timers don't fire during sleep; check again right after waking.
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        timer?.tolerance = 3
        tick()
    }

    // MARK: Sessions

    func start(_ next: Session) {
        if case .whileRunning(let id, _) = next, !Self.isRunning(id) { return }
        // A session started by hand replaces a running schedule; when it
        // ends inside the schedule's window, the schedule takes over again.
        session = next
        setAssertion(on: true)
        DebugHooks.note("awake: \(describe(next))")
    }

    func start(minutes: Int) {
        start(.until(Date().addingTimeInterval(TimeInterval(max(1, minutes)) * 60)))
    }

    /// Turning it off by hand also keeps any schedule in its window off
    /// until that window ends; a session that simply runs out doesn't.
    func stop(byHand: Bool = true) {
        if byHand {
            let now = Date()
            for schedule in schedules where !schedule.isPaused {
                if let end = schedule.activeWindowEnd(at: now) { skipped[schedule.id] = end }
            }
        }
        session = nil
        setAssertion(on: false)
        DebugHooks.note("awake: off")
    }

    /// The round button and ⌃⌥E: on indefinitely, or off.
    func toggle() {
        if isOn { stop() } else { start(.indefinitely) }
    }

    /// The end of a timed session or of a schedule's window.
    var endDate: Date? {
        switch session {
        case .until(let date), .schedule(_, let date): return date
        default: return nil
        }
    }

    private func appQuit(_ bundleID: String?) {
        guard case .whileRunning(let id, _) = session, id == bundleID, !Self.isRunning(id) else { return }
        stop(byHand: false)
    }

    private func tick() {
        let now = Date()
        skipped = skipped.filter { $0.value > now }
        if let end = endDate, end <= now { stop(byHand: false) }
        if case .whileRunning(let id, _) = session, !Self.isRunning(id) { stop(byHand: false) }
        if case .schedule(let id, _) = session, !schedules.contains(where: { $0.id == id && !$0.isPaused }) {
            stop(byHand: false)
        }
        // A schedule starts a session only when nothing else is running.
        guard session == nil else { return }
        for schedule in schedules where !schedule.isPaused && skipped[schedule.id] == nil {
            if let end = schedule.activeWindowEnd(at: now) {
                session = .schedule(schedule.id, until: end)
                setAssertion(on: true)
                DebugHooks.note("awake: schedule \(schedule.summary)")
                return
            }
        }
    }

    // MARK: Schedules

    func addSchedule(_ schedule: AwakeSchedule) {
        schedules.append(schedule)
        tick()
    }

    func setPaused(_ paused: Bool, for id: UUID) {
        guard let index = schedules.firstIndex(where: { $0.id == id }) else { return }
        schedules[index].isPaused = paused
        if !paused { skipped[id] = nil }
        tick()
    }

    func deleteSchedule(_ id: UUID) {
        schedules.removeAll { $0.id == id }
        skipped[id] = nil
        tick()
    }

    // MARK: Across relaunches

    /// Sessions started by hand are saved; a schedule's session isn't,
    /// since its schedule starts it again.
    private func saveSession() {
        var saved: [String: Any]?
        switch session {
        case .indefinitely: saved = ["kind": "indefinitely"]
        case .until(let end): saved = ["kind": "until", "end": end.timeIntervalSince1970]
        case .whileRunning(let id, let name): saved = ["kind": "app", "bundleID": id, "name": name]
        case .schedule, nil: saved = nil
        }
        if let saved { defaults.set(saved, forKey: Keys.session) } else { defaults.removeObject(forKey: Keys.session) }
    }

    /// The saved session, if it would still be running now.
    private static func savedSession(now: Date = Date()) -> Session? {
        guard let saved = UserDefaults.standard.dictionary(forKey: Keys.session),
              let kind = saved["kind"] as? String else { return nil }
        switch kind {
        case "indefinitely":
            return .indefinitely
        case "until":
            guard let end = saved["end"] as? Double, end > now.timeIntervalSince1970 else { return nil }
            return .until(Date(timeIntervalSince1970: end))
        case "app":
            guard let id = saved["bundleID"] as? String, isRunning(id) else { return nil }
            return .whileRunning(bundleID: id, name: saved["name"] as? String ?? id)
        default:
            return nil
        }
    }

    private func saveSkipped() {
        if skipped.isEmpty {
            defaults.removeObject(forKey: Keys.skipped)
        } else {
            let saved = Dictionary(uniqueKeysWithValues: skipped.map { ($0.key.uuidString, $0.value.timeIntervalSince1970) })
            defaults.set(saved, forKey: Keys.skipped)
        }
    }

    private func saveSchedules() {
        if let data = try? JSONEncoder().encode(schedules) { defaults.set(data, forKey: Keys.schedules) }
    }

    // MARK: Power assertion

    /// Two assertions, as `caffeinate -di` holds them: one keeps the Mac
    /// from idle sleep, the other keeps the screen from dimming, sleeping
    /// and locking. The first stays when the second goes, so the Mac is
    /// never without one while a session runs.
    private func setAssertion(on: Bool) {
        setAssertion(&assertion, type: "PreventUserIdleSystemSleep", on: on)
        setAssertion(&displayAssertion, type: "PreventUserIdleDisplaySleep", on: on && keepsDisplayOn)
    }

    private func setAssertion(_ held: inout IOPMAssertionID?, type: String, on: Bool) {
        if on == (held != nil) { return }
        if let id = held {
            IOPMAssertionRelease(id)
            held = nil
            return
        }
        var id = IOPMAssertionID(0)
        let result = IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 "Eddeh: Keep awake" as CFString, &id)
        if result == kIOReturnSuccess {
            held = id
        } else {
            DebugHooks.note("awake: \(type) failed \(result)")
        }
    }

    /// For the debug hook: which assertions Eddeh holds now.
    var heldAssertions: [String] {
        (assertion != nil ? ["PreventUserIdleSystemSleep"] : []) + (displayAssertion != nil ? ["PreventUserIdleDisplaySleep"] : [])
    }

    // MARK: Apps

    static func isRunning(_ bundleID: String) -> Bool {
        !NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).isEmpty
    }

    /// Apps with a Dock icon, by name, without Eddeh.
    static func runningApps() -> [NSRunningApplication] {
        var seen = Set<String>()
        return NSWorkspace.shared.runningApplications
            .filter { $0.activationPolicy == .regular && $0.bundleIdentifier != Bundle.main.bundleIdentifier }
            .filter { app in app.bundleIdentifier.map { seen.insert($0).inserted } ?? false }
            .sorted { ($0.localizedName ?? "").localizedCaseInsensitiveCompare($1.localizedName ?? "") == .orderedAscending }
    }

    // MARK: Text

    /// The switch card's second line: "Off", "On", "45 min left",
    /// "While Xcode runs", "Until 5:00 PM".
    func detail(now: Date = Date()) -> String {
        switch session {
        case nil: return "Off"
        case .indefinitely: return "On"
        case .until(let end): return Self.left(until: end, now: now)
        case .whileRunning(_, let name): return "While \(name) runs"
        case .schedule(_, let end): return "Until \(Self.time(end))"
        }
    }

    static func left(until end: Date, now: Date = Date()) -> String {
        let minutes = Int((end.timeIntervalSince(now) / 60).rounded(.up))
        if minutes < 1 { return "Less than 1 min left" }
        return length(minutes) + " left"
    }

    /// "15 min", "1 h", "1 h 30 min".
    static func length(_ minutes: Int) -> String {
        let h = minutes / 60, m = minutes % 60
        if h == 0 { return "\(m) min" }
        return m == 0 ? "\(h) h" : "\(h) h \(m) min"
    }

    nonisolated static func time(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        return formatter.string(from: date)
    }

    private func describe(_ session: Session) -> String {
        switch session {
        case .indefinitely: return "on"
        case .until(let end): return "until \(end)"
        case .whileRunning(let id, _): return "while \(id)"
        case .schedule(let id, let end): return "schedule \(id) until \(end)"
        }
    }
}

/// Days of the week plus a from–to time. A window that ends before it
/// starts runs past midnight and belongs to the day it starts.
struct AwakeSchedule: Codable, Identifiable, Equatable {
    var id = UUID()
    /// Calendar weekdays, 1 = Sunday ... 7 = Saturday.
    var days: Set<Int>
    /// Minutes after midnight.
    var start: Int
    var end: Int
    var isPaused = false

    /// If the schedule is running at `now`, when this window ends.
    func activeWindowEnd(at now: Date, calendar: Calendar = .current) -> Date? {
        let today = calendar.startOfDay(for: now)
        let minute = calendar.component(.hour, from: now) * 60 + calendar.component(.minute, from: now)
        let weekday = calendar.component(.weekday, from: now)
        func at(_ day: Date, _ minutes: Int) -> Date? {
            calendar.date(byAdding: .minute, value: minutes, to: day)
        }
        if end > start {
            guard days.contains(weekday), minute >= start, minute < end else { return nil }
            return at(today, end)
        }
        guard end != start else { return nil }
        // Past midnight: from start today to end tomorrow, or the tail of
        // yesterday's window.
        if days.contains(weekday), minute >= start {
            return calendar.date(byAdding: .day, value: 1, to: today).flatMap { at($0, end) }
        }
        let yesterday = weekday == 1 ? 7 : weekday - 1
        if days.contains(yesterday), minute < end { return at(today, end) }
        return nil
    }

    /// "Weekdays · 9:00 AM – 5:00 PM".
    var summary: String { "\(daysText) · \(Self.clock(start)) – \(Self.clock(end))" }

    var daysText: String {
        let calendar = Calendar.current
        let symbols = calendar.shortWeekdaySymbols
        if days.count == 7 { return "Every day" }
        if days == [2, 3, 4, 5, 6] { return "Weekdays" }
        if days == [1, 7] { return "Weekends" }
        if days.isEmpty { return "No days" }
        // In the week's order for this Mac, with runs of 3+ as "Mon–Thu".
        let order = (0..<7).map { (calendar.firstWeekday - 1 + $0) % 7 + 1 }
        var parts: [String] = []
        var run: [Int] = []
        func flush() {
            if run.count >= 3 {
                parts.append("\(symbols[run.first! - 1])–\(symbols[run.last! - 1])")
            } else {
                parts += run.map { symbols[$0 - 1] }
            }
            run = []
        }
        for day in order {
            if days.contains(day) { run.append(day) } else { flush() }
        }
        flush()
        return parts.joined(separator: ", ")
    }

    static func clock(_ minutes: Int) -> String {
        let day = Calendar.current.startOfDay(for: Date())
        return KeepAwake.time(day.addingTimeInterval(TimeInterval(minutes % 1440) * 60))
    }
}
