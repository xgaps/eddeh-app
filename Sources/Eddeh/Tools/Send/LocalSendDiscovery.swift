import Foundation
import Network

/// LocalSend's way of finding devices: each one says who it is to the
/// multicast group 224.0.0.167:53317 (UDP), and whoever hears an
/// announcement answers.
final class LocalSendDiscovery: @unchecked Sendable {
    static let group = "224.0.0.167"
    static let port: UInt16 = 53317

    /// What a device said and the address it came from; on this class's
    /// queue. Set before `start`.
    var onInfo: (@Sendable (LocalSendInfo, String) -> Void)?

    private let queue = DispatchQueue(label: "app.eddeh.send.discovery")
    private var connection: NWConnectionGroup?
    private var ready = false
    /// Messages asked for before the group was ready.
    private var waiting: [Data] = []

    func start() {
        queue.async {
            guard self.connection == nil, let port = NWEndpoint.Port(rawValue: Self.port),
                  let multicast = try? NWMulticastGroup(for: [.hostPort(host: NWEndpoint.Host(Self.group), port: port)])
            else { return }
            let parameters = NWParameters.udp
            parameters.allowLocalEndpointReuse = true
            let connection = NWConnectionGroup(with: multicast, using: parameters)
            connection.setReceiveHandler(maximumMessageSize: 65_535, rejectOversizedMessages: true) { [weak self] message, content, _ in
                guard let self, let content,
                      let info = try? JSONDecoder().decode(LocalSendInfo.self, from: content) else { return }
                var ip = ""
                if let endpoint = message.remoteEndpoint, case .hostPort(let host, _) = endpoint {
                    ip = Self.plain(host)
                }
                self.onInfo?(info, ip)
            }
            connection.stateUpdateHandler = { [weak self, weak connection] state in
                // A group that was stopped or replaced says nothing more.
                guard let self, let connection, self.connection === connection else { return }
                switch state {
                case .ready:
                    self.ready = true
                    let waiting = self.waiting
                    self.waiting = []
                    for data in waiting { connection.send(content: data) { _ in } }
                case .failed(let error):
                    // Another program may hold the port (the LocalSend app
                    // on this Mac). Dropped, so the next `start` tries again.
                    self.ready = false
                    self.waiting = []
                    self.connection = nil
                    connection.cancel()
                    DebugHooks.noteFromAnywhere("send: multicast failed: \(error)")
                case .cancelled:
                    self.ready = false
                default:
                    break
                }
            }
            self.connection = connection
            connection.start(queue: self.queue)
        }
    }

    func stop() {
        queue.async {
            self.connection?.cancel()
            self.connection = nil
            self.ready = false
            self.waiting = []
        }
    }

    /// Says this to every device listening.
    func send(_ info: LocalSendInfo) {
        guard let data = try? JSONEncoder().encode(info) else { return }
        queue.async {
            guard let connection = self.connection else { return }
            if self.ready {
                connection.send(content: data) { _ in }
            } else if self.waiting.count < 8 {
                self.waiting.append(data)
            }
        }
    }

    /// "192.168.1.20" from a host that may carry an interface ("%en0").
    static func plain(_ host: NWEndpoint.Host) -> String {
        var text = "\(host)"
        if let percent = text.firstIndex(of: "%") { text = String(text[..<percent]) }
        if text.hasPrefix("::ffff:") { text = String(text.dropFirst(7)) }
        return text
    }
}
