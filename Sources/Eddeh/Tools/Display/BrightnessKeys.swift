import AppKit

/// Listens for the keyboard's brightness keys with an event tap (needs
/// Accessibility). `onKey(up)` returns true to keep the key from macOS.
@MainActor
final class BrightnessKeys {
    var onKey: (Bool) -> Bool = { _ in false }
    private var tap: CFMachPort?
    private var source: CFRunLoopSource?

    private static let systemDefined = CGEventType(rawValue: 14)!  // NX_SYSDEFINED
    private static let brightnessUp = 2    // NX_KEYTYPE_BRIGHTNESS_UP
    private static let brightnessDown = 3  // NX_KEYTYPE_BRIGHTNESS_DOWN

    @discardableResult
    func start() -> Bool {
        guard tap == nil else { return true }
        guard AXIsProcessTrusted() else { return false }
        let mask = CGEventMask(1) << Self.systemDefined.rawValue
        let refcon = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: { _, type, event, refcon in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let keys = Unmanaged<BrightnessKeys>.fromOpaque(refcon).takeUnretainedValue()
                return MainActor.assumeIsolated { keys.handle(type: type, event: event) }
            }, userInfo: refcon)
        else { return false }
        self.tap = tap
        source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        return true
    }

    func stop() {
        if let source { CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes) }
        if let tap { CGEvent.tapEnable(tap: tap, enable: false) }
        tap = nil
        source = nil
    }

    private func handle(type: CGEventType, event: CGEvent) -> Unmanaged<CGEvent>? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return Unmanaged.passUnretained(event)
        }
        guard type == Self.systemDefined,
              let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else {
            return Unmanaged.passUnretained(event)
        }
        let key = (ns.data1 & 0xFFFF_0000) >> 16
        let down = ((ns.data1 & 0xFF00) >> 8) == 0x0A
        guard key == Self.brightnessUp || key == Self.brightnessDown else {
            return Unmanaged.passUnretained(event)
        }
        // Key up events go wherever the key down went.
        if !down { return handledLast ? nil : Unmanaged.passUnretained(event) }
        handledLast = onKey(key == Self.brightnessUp)
        return handledLast ? nil : Unmanaged.passUnretained(event)
    }

    private var handledLast = false

    /// For testing: post a brightness key press and release.
    static func post(up: Bool) {
        let key = up ? brightnessUp : brightnessDown
        for state in [0x0A, 0x0B] {
            let data1 = (key << 16) | (state << 8)
            NSEvent.otherEvent(
                with: .systemDefined, location: .zero, modifierFlags: NSEvent.ModifierFlags(rawValue: UInt(state << 8)),
                timestamp: 0, windowNumber: 0, context: nil, subtype: 8, data1: data1, data2: -1)?
                .cgEvent?.post(tap: .cghidEventTap)
        }
    }
}
