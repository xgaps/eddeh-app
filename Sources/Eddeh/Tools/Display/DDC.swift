import CoreGraphics
import Foundation
import IOKit

// IOAVService is private IOKit API on Apple Silicon: the display controller's
// I2C channel to an external display. m1ddc, MonitorControl and Lunar use it
// the same way; this is Eddeh's own code.
@_silgen_name("IOAVServiceCreateWithService")
private func IOAVServiceCreateWithService(_ allocator: CFAllocator?, _ service: io_service_t) -> Unmanaged<CFTypeRef>?
@_silgen_name("IOAVServiceReadI2C")
private func IOAVServiceReadI2C(_ service: CFTypeRef, _ chip: UInt32, _ offset: UInt32, _ buffer: UnsafeMutableRawPointer, _ size: UInt32) -> IOReturn
@_silgen_name("IOAVServiceWriteI2C")
private func IOAVServiceWriteI2C(_ service: CFTypeRef, _ chip: UInt32, _ offset: UInt32, _ buffer: UnsafeMutableRawPointer, _ size: UInt32) -> IOReturn

/// DDC/CI over an external display's I2C channel: read and set VCP codes
/// such as brightness (0x10). Calls block for tens of milliseconds, so run
/// them off the main thread, one at a time per display.
final class DDCChannel: @unchecked Sendable {
    static let brightness: UInt8 = 0x10

    private let service: CFTypeRef
    private static let chip: UInt32 = 0x37      // DDC/CI device address
    private static let offset: UInt32 = 0x51    // host address

    private init(service: CFTypeRef) { self.service = service }

    /// Reads a VCP code: (current, maximum), or nil if the display didn't answer.
    func read(_ code: UInt8) -> (current: Int, max: Int)? {
        var packet: [UInt8] = [0x82, 0x01, code]
        packet.append(Self.checksum(packet))
        var reply = [UInt8](repeating: 0, count: 12)
        for _ in 0..<4 {
            usleep(10_000)
            guard IOAVServiceWriteI2C(service, Self.chip, Self.offset, &packet, UInt32(packet.count)) == kIOReturnSuccess else { continue }
            usleep(50_000)
            guard IOAVServiceReadI2C(service, Self.chip, Self.offset, &reply, UInt32(reply.count)) == kIOReturnSuccess else { continue }
            // 6E 88 02 <result> <code> <type> <max hi> <max lo> <cur hi> <cur lo> <checksum>
            var sum: UInt8 = 0x50
            for byte in reply[0..<10] { sum ^= byte }
            guard reply[2] == 0x02, reply[3] == 0, reply[4] == code, sum == reply[10] else { continue }
            let max = Int(reply[6]) << 8 | Int(reply[7])
            let current = Int(reply[8]) << 8 | Int(reply[9])
            return (current, max)
        }
        return nil
    }

    @discardableResult
    func write(_ code: UInt8, value: Int) -> Bool {
        var packet: [UInt8] = [0x84, 0x03, code, UInt8((value >> 8) & 0xFF), UInt8(value & 0xFF)]
        packet.append(Self.checksum(packet))
        for _ in 0..<2 {
            if IOAVServiceWriteI2C(service, Self.chip, Self.offset, &packet, UInt32(packet.count)) == kIOReturnSuccess {
                return true
            }
            usleep(20_000)
        }
        return false
    }

    private static func checksum(_ packet: [UInt8]) -> UInt8 {
        packet.reduce(UInt8(0x6E) ^ UInt8(offset)) { $0 ^ $1 }
    }

    /// One channel per external display, keyed by display ID. Walks the
    /// IOKit registry in order: each display's AppleCLCD2 entry (with its
    /// vendor, product and serial) comes before its DCPAVServiceProxy.
    static func channels() -> [CGDirectDisplayID: DDCChannel] {
        var found: [(vendor: Int, product: Int, serial: Int, channel: DDCChannel)] = []
        var iterator = io_iterator_t()
        let root = IORegistryGetRootEntry(kIOMainPortDefault)
        guard IORegistryEntryCreateIterator(root, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS
        else { return [:] }
        defer { IOObjectRelease(iterator) }

        var last: (vendor: Int, product: Int, serial: Int)?
        while case let entry = IOIteratorNext(iterator), entry != 0 {
            defer { IOObjectRelease(entry) }
            var nameBuffer = [CChar](repeating: 0, count: 128)
            IOObjectGetClass(entry, &nameBuffer)
            let className = String(cString: nameBuffer)
            if className == "AppleCLCD2" || className == "IOMobileFramebufferShim" {
                if let attributes = property(entry, "DisplayAttributes") as? [String: Any],
                   let product = attributes["ProductAttributes"] as? [String: Any] {
                    last = (product["LegacyManufacturerID"] as? Int ?? 0,
                            product["ProductID"] as? Int ?? 0,
                            product["SerialNumber"] as? Int ?? 0)
                } else {
                    last = nil
                }
            } else if className == "DCPAVServiceProxy",
                      property(entry, "Location") as? String == "External",
                      let service = IOAVServiceCreateWithService(kCFAllocatorDefault, entry)?.takeRetainedValue() {
                let ids = last ?? (0, 0, 0)
                found.append((ids.vendor, ids.product, ids.serial, DDCChannel(service: service)))
            }
        }

        var result: [CGDirectDisplayID: DDCChannel] = [:]
        let externals = activeDisplays().filter { CGDisplayIsBuiltin($0) == 0 }
        for display in externals {
            let vendor = Int(CGDisplayVendorNumber(display))
            let model = Int(CGDisplayModelNumber(display))
            let serial = Int(CGDisplaySerialNumber(display))
            if let index = found.firstIndex(where: { $0.vendor == vendor && $0.product == model && ($0.serial == serial || $0.serial == 0 || serial == 0) }) {
                result[display] = found.remove(at: index).channel
            }
        }
        // One display and one channel left over: they belong together.
        let unmatched = externals.filter { result[$0] == nil }
        if unmatched.count == 1, found.count == 1 { result[unmatched[0]] = found[0].channel }
        return result
    }

    private static func property(_ entry: io_registry_entry_t, _ key: String) -> Any? {
        IORegistryEntryCreateCFProperty(entry, key as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue()
    }

    static func activeDisplays() -> [CGDirectDisplayID] {
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        CGGetActiveDisplayList(16, &ids, &count)
        return Array(ids.prefix(Int(count)))
    }
}

/// The built-in screen's brightness, through the private DisplayServices
/// framework (as Control Center does). 0...1.
enum BuiltInBrightness {
    private typealias Get = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias Set = @convention(c) (CGDirectDisplayID, Float) -> Int32

    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_LAZY)
    private static let getter: Get? = symbol("DisplayServicesGetBrightness")
    private static let setter: Set? = symbol("DisplayServicesSetBrightness")

    private static func symbol<T>(_ name: String) -> T? {
        guard let handle, let pointer = dlsym(handle, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }

    static func get(_ display: CGDirectDisplayID) -> Double? {
        var value: Float = 0
        guard let getter, getter(display, &value) == 0 else { return nil }
        return Double(value)
    }

    @discardableResult
    static func set(_ value: Double, for display: CGDirectDisplayID) -> Bool {
        guard let setter else { return false }
        return setter(display, Float(min(max(value, 0), 1))) == 0
    }
}
