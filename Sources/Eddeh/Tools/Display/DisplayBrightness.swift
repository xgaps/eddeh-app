import AppKit
import Combine

/// One screen's brightness, as the Display card shows it.
struct ScreenBrightness: Identifiable, Equatable {
    let id: CGDirectDisplayID
    let name: String
    let isBuiltIn: Bool
    /// 0...1. nil until read, or when the screen can't be controlled.
    var value: Double?
    var canControl: Bool
}

/// Brightness for every screen: the built-in one through DisplayServices,
/// external ones over DDC/CI. Reads when the popover shows the Display card;
/// while a slider drags, writes go out at most every 60 ms per screen, and
/// the last value always goes out.
@MainActor
final class DisplayBrightness: ObservableObject {
    /// External screens first, then the built-in one.
    @Published private(set) var screens: [ScreenBrightness] = []
    @Published private(set) var keysOn = UserDefaults.standard.bool(forKey: DisplayBrightness.keysKey)

    static let keysKey = "BrightnessKeysForExternal"
    private var channels: [CGDirectDisplayID: DDCChannel] = [:]
    private var maxima: [CGDirectDisplayID: Int] = [:]
    private var pending: [CGDirectDisplayID: Double] = [:]
    private var writing: Set<CGDirectDisplayID> = []
    private let queue = DispatchQueue(label: "app.eddeh.ddc")
    private var observer: NSObjectProtocol?
    private let keys = BrightnessKeys()

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.channels = [:]
                Task { await self?.refresh() }
            }
        }
        keys.onKey = { [weak self] up in self?.handleKey(up: up) ?? false }
        if keysOn { keys.start() }
    }

    /// Lists the screens and reads their brightness.
    func refresh() async {
        if channels.isEmpty { channels = await onQueue { DDCChannel.channels() } }
        var list: [ScreenBrightness] = []
        for screen in NSScreen.screens {
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { continue }
            let builtIn = CGDisplayIsBuiltin(id) != 0
            let old = screens.first { $0.id == id }
            list.append(ScreenBrightness(
                id: id, name: screen.localizedName, isBuiltIn: builtIn,
                value: old?.value, canControl: old?.canControl ?? (builtIn || channels[id] != nil)))
        }
        screens = list.sorted { !$0.isBuiltIn && $1.isBuiltIn }

        for screen in screens {
            let id = screen.id
            guard !writing.contains(id) else { continue }
            var value: Double?
            if screen.isBuiltIn {
                value = BuiltInBrightness.get(id)
            } else if let channel = channels[id] {
                let reading = await onQueue { channel.read(DDCChannel.brightness) }
                if let reading, reading.max > 0 {
                    maxima[id] = reading.max
                    value = Double(reading.current) / Double(reading.max)
                }
            }
            update(id) { $0.value = value; $0.canControl = value != nil }
        }
    }

    /// From a slider: show the value now, send it soon.
    func set(_ value: Double, for id: CGDirectDisplayID) {
        let value = min(max(value, 0), 1)
        update(id) { $0.value = value }
        pending[id] = value
        if !writing.contains(id) { flush(id) }
    }

    private func flush(_ id: CGDirectDisplayID) {
        guard let value = pending.removeValue(forKey: id),
              let screen = screens.first(where: { $0.id == id }) else {
            writing.remove(id)
            return
        }
        writing.insert(id)
        let channel = channels[id]
        let maximum = maxima[id] ?? 100
        let builtIn = screen.isBuiltIn
        queue.async { [weak self] in
            if builtIn {
                BuiltInBrightness.set(value, for: id)
            } else if let channel {
                channel.write(DDCChannel.brightness, value: Int((value * Double(maximum)).rounded()))
            }
            usleep(60_000)
            Task { @MainActor in self?.flush(id) }
        }
    }

    // MARK: Brightness keys

    func setKeysOn(_ on: Bool) {
        keysOn = on
        UserDefaults.standard.set(on, forKey: Self.keysKey)
        if on {
            if !keys.start() {
                Permissions.shared.need([.accessibility], reason: "Eddeh needs your OK to use the brightness keys.")
            }
        } else {
            keys.stop()
        }
    }

    /// A brightness key while the pointer is on an external screen Eddeh can
    /// control: step it by 1/16 and keep the key from macOS. Otherwise
    /// macOS handles the key as usual.
    private func handleKey(up: Bool) -> Bool {
        let pointer = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { NSMouseInRect(pointer, $0.frame, false) }),
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              CGDisplayIsBuiltin(id) == 0
        else { return false }
        if channels.isEmpty { channels = DDCChannel.channels() }
        guard channels[id] != nil else { return false }
        if !screens.contains(where: { $0.id == id }) {
            screens.insert(ScreenBrightness(id: id, name: screen.localizedName, isBuiltIn: false, value: nil, canControl: true), at: 0)
        }
        var current = screens.first { $0.id == id }?.value
        if current == nil, let reading = channels[id]?.read(DDCChannel.brightness), reading.max > 0 {
            maxima[id] = reading.max
            current = Double(reading.current) / Double(reading.max)
        }
        guard let current else { return false }
        let step = 1.0 / 16
        let next = ((current / step).rounded() + (up ? 1 : -1)) * step
        set(next, for: id)
        let percent = Int((min(max(next, 0), 1) * 100).rounded())
        HUD.shared.show("\(screen.localizedName) · \(percent)%", symbol: up ? "sun.max.fill" : "sun.min.fill", duration: 1)
        return true
    }

    // MARK: Helpers

    private func update(_ id: CGDirectDisplayID, _ change: (inout ScreenBrightness) -> Void) {
        guard let index = screens.firstIndex(where: { $0.id == id }) else { return }
        change(&screens[index])
    }

    private func onQueue<T>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: work()) }
        }
    }
}
