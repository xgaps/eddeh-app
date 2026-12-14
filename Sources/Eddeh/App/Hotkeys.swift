import Carbon.HIToolbox
import Foundation

/// System-wide hotkeys through Carbon's RegisterEventHotKey. It needs no
/// Accessibility permission, unlike a global key event monitor. A hotkey
/// can also ask for its release (dictation is held while you speak), and
/// a hotkey can be taken away again (Esc only while dictating).
final class HotkeyCenter {
    private struct Entry {
        let ref: EventHotKeyRef
        let press: () -> Void
        let release: (() -> Void)?
    }

    private var entries: [UInt32: Entry] = [:]
    private var nextID: UInt32 = 1
    private var eventHandler: EventHandlerRef?
    private static let signature: OSType = 0x4544_4448 // "EDDH"

    init() {
        var specs = [
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
            EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased)),
        ]
        let userData = Unmanaged.passUnretained(self).toOpaque()
        InstallEventHandler(GetApplicationEventTarget(), { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            guard status == noErr else { return status }
            let center = Unmanaged<HotkeyCenter>.fromOpaque(userData).takeUnretainedValue()
            center.fire(hotKeyID.id, pressed: GetEventKind(event) == UInt32(kEventHotKeyPressed))
            return noErr
        }, specs.count, &specs, userData, &eventHandler)
    }

    deinit {
        entries.values.forEach { UnregisterEventHotKey($0.ref) }
        if let eventHandler { RemoveEventHandler(eventHandler) }
    }

    /// Returns the hotkey's id, or nil when the combination is taken by
    /// another app or the system. `release` runs when the key comes up.
    @discardableResult
    func register(keyCode: UInt32, modifiers: UInt32, release: (() -> Void)? = nil,
                  handler: @escaping () -> Void) -> UInt32? {
        let id = nextID
        nextID += 1
        var ref: EventHotKeyRef?
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        let status = RegisterEventHotKey(keyCode, modifiers, hotKeyID, GetApplicationEventTarget(), 0, &ref)
        guard status == noErr, let ref else { return nil }
        entries[id] = Entry(ref: ref, press: handler, release: release)
        return id
    }

    func unregister(_ id: UInt32) {
        guard let entry = entries.removeValue(forKey: id) else { return }
        UnregisterEventHotKey(entry.ref)
    }

    private func fire(_ id: UInt32, pressed: Bool) {
        guard let entry = entries[id] else { return }
        if pressed { entry.press() } else { entry.release?() }
    }
}
