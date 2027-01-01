import AppKit
import SwiftUI

/// Clean keys (Tools tile): the keyboard is locked while you wipe it.
/// Ahmed, 2026-12-28, "all 6" of a list that had "Clean keyboard: lock the
/// keys while you wipe them".
///
/// An event tap (needs Accessibility) holds back every key press: letters,
/// modifiers, fn, and the media row (brightness, volume, play), so a wipe
/// types nothing, switches nothing and changes no setting. The pointer is
/// left alone. The screens go dark with a card on each that counts down;
/// its Unlock button (the pointer) ends it at once, and it ends by itself
/// when the time is up, so nobody can be locked out. "1 more minute" adds
/// time, up to `longest` in all.
///
/// It also ends when the Mac sleeps, the screen locks or the user session
/// changes (the password must be typeable there), and the tap fails open:
/// if Eddeh hangs, macOS disables the tap and keys work again; if Eddeh
/// quits, the tap goes with it. macOS doesn't let an app hold back the
/// power button, Touch ID or ⌘⌥Esc. Caps Lock's light can still toggle
/// (the hardware does it), so Eddeh says so when it unlocks with Caps Lock
/// changed.
@MainActor
final class KeyboardLock: ObservableObject {
    static let shared = KeyboardLock()

    /// How long one lock lasts, and the most "1 more minute" can make it.
    nonisolated static let standard: TimeInterval = 60
    static let more: TimeInterval = 60
    static let longest: TimeInterval = 5 * 60

    @Published private(set) var isLocked = false
    @Published private(set) var remaining: TimeInterval = 0
    /// Key presses held back in this lock (key downs and media keys).
    @Published private(set) var held = 0

    private var startedAt: Date?
    private var endsAt: Date?
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?
    private var ticker: Task<Void, Never>?
    private var windows: [OverlayWindow] = []
    private var observers: [(NotificationCenter, NSObjectProtocol)] = []
    private var previousApp: NSRunningApplication?
    private var capsLockAtStart = false

    private static let systemDefined = CGEventType(rawValue: 14)!  // NX_SYSDEFINED
    private static let mediaKeys = 8  // NX_SUBTYPE_AUX_CONTROL_BUTTONS

    var canAddTime: Bool {
        guard let startedAt, let endsAt else { return false }
        return endsAt.timeIntervalSince(startedAt) + 1 < Self.longest
    }

    // MARK: Locking and unlocking

    /// Locks the keyboard for `seconds` (at most `longest`). False if the
    /// tap couldn't be made (no Accessibility).
    @discardableResult
    func lock(for seconds: TimeInterval = standard) -> Bool {
        guard !isLocked else { return true }
        guard AXIsProcessTrusted(), makeTap() else {
            DebugHooks.note("keys: lock failed, accessibility \(AXIsProcessTrusted())")
            return false
        }
        let now = Date()
        startedAt = now
        endsAt = now.addingTimeInterval(min(max(seconds, 1), Self.longest))
        held = 0
        capsLockAtStart = Self.capsLockOn
        isLocked = true
        updateRemaining()
        previousApp = NSWorkspace.shared.frontmostApplication
        showOverlays()
        watch()
        ticker = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, self.isLocked else { return }
                self.updateRemaining()
                if self.remaining <= 0 { self.unlock(reason: "time") }
            }
        }
        DebugHooks.note("keys: locked for \(Int(endsAt!.timeIntervalSince(now))) s")
        return true
    }

    /// Ends the lock. `reason` is for the debug log: button, time, sleep,
    /// screen lock, session, hook.
    func unlock(reason: String) {
        guard isLocked else { return }
        isLocked = false
        ticker?.cancel()
        ticker = nil
        removeTap()
        for (center, observer) in observers { center.removeObserver(observer) }
        observers = []
        for window in windows { window.orderOut(nil) }
        windows = []
        startedAt = nil
        endsAt = nil
        remaining = 0
        if NSApp.isActive, let previousApp, previousApp != NSRunningApplication.current {
            previousApp.comeForward()
        }
        previousApp = nil
        DebugHooks.note("keys: unlocked (\(reason)), \(held) held back")
        guard reason == "button" || reason == "time" else { return }
        if Self.capsLockOn != capsLockAtStart {
            HUD.shared.show(Self.capsLockOn ? "Keyboard unlocked · Caps Lock is on" : "Keyboard unlocked · Caps Lock is off",
                            symbol: "capslock")
        } else {
            HUD.shared.show("Keyboard unlocked", symbol: "keyboard")
        }
    }

    /// "1 more minute", up to `longest` from the start.
    func addTime() {
        guard isLocked, let startedAt, let endsAt else { return }
        self.endsAt = min(endsAt.addingTimeInterval(Self.more), startedAt.addingTimeInterval(Self.longest))
        updateRemaining()
        DebugHooks.note("keys: \(Int(remaining)) s left")
    }

    private func updateRemaining() {
        remaining = max(0, (endsAt ?? Date()).timeIntervalSinceNow)
    }

    private static var capsLockOn: Bool {
        CGEventSource.flagsState(.combinedSessionState).contains(.maskAlphaShift)
    }

    /// Never keep the keys from a password prompt: sleep, the screen
    /// locking, and a switch to another user all unlock.
    private func watch() {
        let workspace = NSWorkspace.shared.notificationCenter
        let distributed: NotificationCenter = DistributedNotificationCenter.default()
        let ends: [(NotificationCenter, Notification.Name, String)] = [
            (workspace, NSWorkspace.willSleepNotification, "sleep"),
            (workspace, NSWorkspace.screensDidSleepNotification, "sleep"),
            (workspace, NSWorkspace.sessionDidResignActiveNotification, "session"),
            (distributed, Notification.Name("com.apple.screenIsLocked"), "screen lock"),
            (distributed, Notification.Name("com.apple.screensaver.didstart"), "screen saver"),
        ]
        for (center, name, reason) in ends {
            let observer = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.unlock(reason: reason) }
            }
            observers.append((center, observer))
        }
        let screens = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, self.isLocked else { return }
                for window in self.windows { window.orderOut(nil) }
                self.windows = []
                self.showOverlays()
            }
        }
        observers.append((NotificationCenter.default, screens))
    }

    // MARK: The tap

    private func makeTap() -> Bool {
        guard tap == nil else { return true }
        let types: [CGEventType] = [.keyDown, .keyUp, .flagsChanged, Self.systemDefined]
        let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << $1.rawValue) }
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        let callback: CGEventTapCallBack = { _, type, event, refcon in
            guard let refcon else { return Unmanaged.passUnretained(event) }
            let lock = Unmanaged<KeyboardLock>.fromOpaque(refcon).takeUnretainedValue()
            return MainActor.assumeIsolated { lock.handle(type: type, event: event) }
        }
        // The HID tap comes before macOS's own shortcuts (⌘Tab, Spotlight);
        // the session tap is the fallback.
        guard let tap = CGEvent.tapCreate(tap: .cghidEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: callback, userInfo: refcon)
            ?? CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                 eventsOfInterest: mask, callback: callback, userInfo: refcon)
        else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    private func removeTap() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        tap = nil
        source = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if isLocked, let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard isLocked else { return Unmanaged.passUnretained(event) }
        switch type {
        case .keyDown:
            held += 1
            return nil
        case .keyUp, .flagsChanged:
            return nil
        case Self.systemDefined:
            // Only the media row; other system events (mouse buttons) pass.
            guard let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == Self.mediaKeys else {
                return Unmanaged.passUnretained(event)
            }
            if ((ns.data1 & 0xFF00) >> 8) == 0x0A { held += 1 }
            return nil
        default:
            return Unmanaged.passUnretained(event)
        }
    }

    // MARK: The screens

    private func showOverlays() {
        for screen in NSScreen.screens {
            let view = KeyboardLockHostingView(rootView: KeyboardLockView(lock: self))
            view.frame = NSRect(origin: .zero, size: screen.frame.size)
            let window = OverlayWindow(screen: screen, view: view)
            windows.append(window)
            window.orderFrontRegardless()
        }
        NSApp.activate(ignoringOtherApps: true)
        let pointer = NSEvent.mouseLocation
        (windows.first { NSMouseInRect(pointer, $0.frame, false) } ?? windows.first)?.makeKey()
        NSCursor.arrow.set()
    }

    // MARK: Testing

    /// Debug hook: posts an F19 press and release (a key that does nothing
    /// if the lock let it through) and logs whether it was held back.
    func debugTest() {
        let before = held
        let source = CGEventSource(stateID: .hidSystemState)
        for down in [true, false] {
            CGEvent(keyboardEventSource: source, virtualKey: 0x50, keyDown: down)?.post(tap: .cghidEventTap)
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 300_000_000)
            DebugHooks.note("keys test: locked \(self.isLocked), held \(before) -> \(self.held)")
        }
    }

    func debugState() {
        DebugHooks.note("keys state: locked \(isLocked), \(Int(remaining.rounded())) s left, \(held) held back, "
                        + "tap \(tap != nil), screens \(windows.count), accessibility \(AXIsProcessTrusted())")
    }
}

/// The first click on the dark screen goes to the button under it, even
/// before Eddeh is the active app.
private final class KeyboardLockHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// What each screen shows while the keys are locked: the screen dimmed,
/// and a card in its middle with the time left and Unlock.
struct KeyboardLockView: View {
    @ObservedObject var lock: KeyboardLock

    var body: some View {
        ZStack {
            Color.black.opacity(0.82)
            VStack(spacing: 14) {
                Image(systemName: "keyboard")
                    .font(.system(size: 34, weight: .regular))
                    .foregroundStyle(.white.opacity(0.9))
                VStack(spacing: 5) {
                    Text("Keyboard locked")
                        .font(.system(size: 20, weight: .semibold))
                    Text("Wipe away. Nothing you press will type.")
                        .font(.system(size: 13))
                        .foregroundStyle(.white.opacity(0.62))
                }
                Text("Unlocks by itself in \(Self.clock(lock.remaining))")
                    .font(.system(size: 13, weight: .medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.62))
                HStack(spacing: 10) {
                    if lock.canAddTime {
                        Button("1 more minute") { lock.addTime() }
                            .buttonStyle(LockButtonStyle(prominent: false))
                    }
                    Button("Unlock") { lock.unlock(reason: "button") }
                        .buttonStyle(LockButtonStyle(prominent: true))
                }
                .padding(.top, 4)
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 36)
            .padding(.vertical, 28)
            .background(
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(Brand.notchPanel)
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            )
        }
        .ignoresSafeArea()
    }

    static func clock(_ seconds: TimeInterval) -> String {
        let whole = Int(seconds.rounded(.up))
        return String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

private struct LockButtonStyle: ButtonStyle {
    let prominent: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(prominent ? Color.black : Color.white)
            .padding(.horizontal, 18)
            .frame(height: 32)
            .background(Capsule().fill(prominent ? Color.white : Color.white.opacity(0.16)))
            .opacity(configuration.isPressed ? 0.7 : 1)
            .contentShape(Capsule())
    }
}
