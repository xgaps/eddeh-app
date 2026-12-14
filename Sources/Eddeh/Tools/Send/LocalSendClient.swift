import Foundation

/// Eddeh as the sender: the calls it makes to another device's LocalSend
/// server.
final class LocalSendClient: NSObject, URLSessionDelegate, @unchecked Sendable {
    private var made: URLSession?
    private let lock = NSLock()

    private var session: URLSession {
        lock.lock()
        defer { lock.unlock() }
        if let made { return made }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.waitsForConnectivity = false
        configuration.httpCookieStorage = nil
        configuration.urlCache = nil
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        made = session
        return session
    }

    /// LocalSend apps encrypt with a certificate each one makes for itself,
    /// which no authority has signed, so it is accepted as it comes. Only
    /// devices found on the local network are ever called. (The protocol
    /// lets a sender compare the certificate with the fingerprint the
    /// device announced; Eddeh doesn't yet.)
    func urlSession(_ session: URLSession,
                    didReceive challenge: URLAuthenticationChallenge) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
           let trust = challenge.protectionSpace.serverTrust {
            return (.useCredential, URLCredential(trust: trust))
        }
        return (.performDefaultHandling, nil)
    }

    /// POSTs JSON (or nothing). Nil when the device can't be reached.
    func post(_ url: URL, json: Data?, timeout: TimeInterval) async -> (status: Int, data: Data)? {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        if let json {
            request.httpBody = json
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse else { return nil }
        return (http.statusCode, data)
    }

    /// Tells a device that announced itself who this Mac is.
    func register(with peer: PeerDevice, info: LocalSendInfo) async -> Bool {
        guard let url = URL(string: peer.base + LocalSendPath.register),
              let body = try? JSONEncoder().encode(info) else { return false }
        return await post(url, json: body, timeout: 5)?.status == 200
    }

    /// Sends one file as the body of a POST. `started` gets the task, to
    /// read its progress and to cancel it. The status, or nil when the
    /// connection failed or was cancelled.
    func upload(_ file: URL, to url: URL, type: String,
                started: @escaping @Sendable (URLSessionUploadTask) -> Void) async -> Int? {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 120
        request.setValue(type, forHTTPHeaderField: "Content-Type")
        let uploads = session
        return await withCheckedContinuation { continuation in
            let task = uploads.uploadTask(with: request, fromFile: file) { _, response, _ in
                continuation.resume(returning: (response as? HTTPURLResponse)?.statusCode)
            }
            started(task)
            task.resume()
        }
    }

    /// For networks that drop multicast: asks every address who it is, the
    /// way LocalSend itself falls back. `found` gets each device's answer,
    /// its address and whether it answered over https.
    func scan(_ hosts: [String], port: Int, info: LocalSendInfo,
              found: @escaping @Sendable (LocalSendInfo, String, Bool) -> Void) async {
        guard let body = try? JSONEncoder().encode(info) else { return }
        var rest = hosts[...]
        while !rest.isEmpty, !Task.isCancelled {
            let batch = rest.prefix(64)
            rest = rest.dropFirst(64)
            await withTaskGroup(of: Void.self) { group in
                for host in batch {
                    group.addTask {
                        for https in [true, false] {
                            guard let url = URL(string: "\(https ? "https" : "http")://\(host):\(port)" + LocalSendPath.register),
                                  let reply = await self.post(url, json: body, timeout: 1.2), reply.status == 200,
                                  let answer = try? JSONDecoder().decode(LocalSendInfo.self, from: reply.data)
                            else { continue }
                            found(answer, host, https)
                            return
                        }
                    }
                }
            }
        }
    }
}
