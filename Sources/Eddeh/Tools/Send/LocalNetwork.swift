import Foundation

/// This Mac's addresses on the local network (IPv4, Wi-Fi and Ethernet).
enum LocalNetwork {
    struct Address: Equatable {
        let interface: String
        /// In host byte order.
        let value: UInt32

        var ip: String { LocalNetwork.dotted(value) }

        /// The other addresses of its /24, the ones a home or office
        /// network hands out.
        var neighbors: [String] {
            let base = value & 0xFFFF_FF00
            return (1...254).map { base | UInt32($0) }.filter { $0 != value }.map(LocalNetwork.dotted)
        }
    }

    static func dotted(_ value: UInt32) -> String {
        "\(value >> 24).\((value >> 16) & 255).\((value >> 8) & 255).\(value & 255)"
    }

    /// Every en* interface that is up with an IPv4 address; link-local
    /// addresses (169.254) and VPN tunnels are left out.
    static func addresses() -> [Address] {
        var list: [Address] = []
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0 else { return [] }
        defer { freeifaddrs(first) }
        var cursor = first
        while let entry = cursor {
            cursor = entry.pointee.ifa_next
            let flags = Int32(entry.pointee.ifa_flags)
            guard flags & IFF_UP != 0, flags & IFF_LOOPBACK == 0,
                  let address = entry.pointee.ifa_addr, Int32(address.pointee.sa_family) == AF_INET else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") else { continue }
            let value = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
                UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
            }
            guard value >> 16 != 0xA9FE, value != 0 else { continue }
            list.append(Address(interface: name, value: value))
        }
        return list
    }

    /// The address other devices should use: the one macOS itself sends
    /// from, when that is Wi-Fi or Ethernet; else the first there is.
    static func primary() -> Address? {
        let all = addresses()
        guard all.count > 1, let routed = routedAddress() else { return all.first }
        return all.first { $0.value == routed } ?? all.first
    }

    /// The source address of the default route. Nothing is sent: a UDP
    /// socket is only pointed at an outside address.
    private static func routedAddress() -> UInt32? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        var target = sockaddr_in()
        target.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        target.sin_family = sa_family_t(AF_INET)
        target.sin_port = UInt16(53).bigEndian
        target.sin_addr.s_addr = inet_addr("192.0.2.1")
        let connected = withUnsafePointer(to: &target) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else { return nil }
        var local = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &local) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        guard named == 0 else { return nil }
        return UInt32(bigEndian: local.sin_addr.s_addr)
    }
}
