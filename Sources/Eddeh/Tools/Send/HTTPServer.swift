import Foundation
import Network

/// A small HTTP/1.1 server for Send: it takes uploads from LocalSend apps
/// and serves the files behind a link to a browser. One request per
/// connection, then the connection closes. No third-party code.
struct HTTPRequest: Sendable {
    /// Tells one request from another (a held answer, a dropped connection).
    let id = UUID()
    let method: String
    /// Without the query, percent-decoded.
    let path: String
    let query: [String: String]
    /// Names in lower case.
    let headers: [String: String]
    let remoteIP: String
}

/// What to do with a request's body, decided before it is read.
enum HTTPBodyPlan: Sendable {
    /// Keep it in memory, up to this many bytes.
    case collect(limit: Int)
    /// Write it to this file as it arrives. `progress` gets the bytes so
    /// far, on the server's queue.
    case write(to: URL, progress: @Sendable (Int64) -> Void)
    /// Don't read it; answer with this.
    case reject(HTTPResponse)
}

enum HTTPBody: Sendable {
    case data(Data)
    case file(URL, bytes: Int64)
    /// The connection ended before the whole body came.
    case aborted
}

struct HTTPResponse: Sendable {
    enum Body: Sendable {
        case none
        case data(Data)
        /// `size` bytes of the file, starting `from` bytes in. `progress`
        /// gets the bytes sent so far and whether that was all, on the
        /// server's queue.
        case file(URL, from: Int64, size: Int64, progress: (@Sendable (Int64, Bool) -> Void)?)
    }

    var status: Int
    var headers: [String: String] = [:]
    var body: Body = .none

    static func empty(_ status: Int) -> HTTPResponse { HTTPResponse(status: status) }

    static func json(_ data: Data, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: .data(data))
    }

    static func html(_ text: String, status: Int = 200) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "text/html; charset=utf-8", "Cache-Control": "no-store"],
                     body: .data(Data(text.utf8)))
    }

    static func text(_ text: String, status: Int) -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "text/plain; charset=utf-8"], body: .data(Data(text.utf8)))
    }
}

/// Which part of a file a request's Range header asks for. A video
/// player asks for parts: to start before the whole file came, and to
/// jump ahead. Safari on an iPhone plays nothing from a server that
/// can't.
enum HTTPRange: Equatable, Sendable {
    /// All of it: no Range header, or one this server doesn't follow
    /// (several parts at once).
    case whole
    case part(from: Int64, count: Int64)
    /// It starts past the end of the file.
    case beyond

    static func parse(_ header: String?, size: Int64) -> HTTPRange {
        guard let header, size > 0 else { return .whole }
        let text = header.trimmingCharacters(in: .whitespaces).lowercased()
        guard text.hasPrefix("bytes="), !text.contains(",") else { return .whole }
        let spec = text.dropFirst(6)
        guard let dash = spec.firstIndex(of: "-") else { return .whole }
        let first = spec[..<dash].trimmingCharacters(in: .whitespaces)
        let last = spec[spec.index(after: dash)...].trimmingCharacters(in: .whitespaces)
        if first.isEmpty {
            // "bytes=-500": the last 500 bytes.
            guard let tail = Int64(last) else { return .whole }
            guard tail > 0 else { return .beyond }
            let count = min(tail, size)
            return .part(from: size - count, count: count)
        }
        guard let start = Int64(first), start >= 0 else { return .whole }
        guard start < size else { return .beyond }
        var end = size - 1
        if !last.isEmpty {
            guard let given = Int64(last), given >= start else { return .whole }
            end = min(given, size - 1)
        }
        return .part(from: start, count: end - start + 1)
    }
}

final class HTTPServer: @unchecked Sendable {
    typealias Planner = @Sendable (HTTPRequest, @escaping @Sendable (HTTPBodyPlan) -> Void) -> Void
    typealias Responder = @Sendable (HTTPRequest, HTTPBody, @escaping @Sendable (HTTPResponse) -> Void) -> Void

    /// Both are called on the server's queue and may answer later, from
    /// any thread.
    private let planner: Planner
    private let responder: Responder
    /// A connection ended after its whole request came and before it was
    /// answered (someone waiting for an answer gave up). On the server's
    /// queue.
    private let dropped: @Sendable (HTTPRequest) -> Void

    fileprivate let queue = DispatchQueue(label: "app.eddeh.send.http")
    private var listener: NWListener?
    private var connections: [ObjectIdentifier: HTTPConnection] = [:]

    init(planner: @escaping Planner, responder: @escaping Responder,
         dropped: @escaping @Sendable (HTTPRequest) -> Void = { _ in }) {
        self.planner = planner
        self.responder = responder
        self.dropped = dropped
    }

    /// Listens on `preferred`, or on any free port when that one is taken
    /// (the LocalSend app itself may be running on this Mac). `completion`
    /// gets the port, or nil when no port could be opened; on the server's
    /// queue.
    func start(preferred: UInt16, completion: @escaping @Sendable (UInt16?) -> Void) {
        queue.async { self.listen(on: preferred, fallback: true, completion: completion) }
    }

    private func listen(on port: UInt16, fallback: Bool, completion: @escaping @Sendable (UInt16?) -> Void) {
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let wanted = port == 0 ? NWEndpoint.Port.any : (NWEndpoint.Port(rawValue: port) ?? .any)
        guard let listener = try? NWListener(using: parameters, on: wanted) else {
            if fallback && port != 0 { listen(on: 0, fallback: false, completion: completion) } else { completion(nil) }
            return
        }
        // Only the first of these states counts; all on the server's queue.
        let answered = Once()
        listener.stateUpdateHandler = { [weak self, weak listener] state in
            guard let self, let listener else { return }
            switch state {
            case .ready:
                guard answered.first() else { return }
                self.listener = listener
                completion(listener.port?.rawValue)
            case .failed, .waiting:
                guard answered.first() else { return }
                listener.cancel()
                if fallback && port != 0 {
                    self.listen(on: 0, fallback: false, completion: completion)
                } else {
                    completion(nil)
                }
            default:
                break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            let handler = HTTPConnection(connection: connection, server: self)
            self.connections[ObjectIdentifier(handler)] = handler
            handler.start()
        }
        listener.start(queue: queue)
    }

    func stop() {
        queue.async {
            self.listener?.cancel()
            self.listener = nil
            for connection in self.connections.values { connection.cancel() }
            self.connections.removeAll()
        }
    }

    fileprivate func plan(_ request: HTTPRequest, completion: @escaping @Sendable (HTTPBodyPlan) -> Void) {
        planner(request, completion)
    }

    fileprivate func respond(_ request: HTTPRequest, _ body: HTTPBody, completion: @escaping @Sendable (HTTPResponse) -> Void) {
        responder(request, body, completion)
    }

    fileprivate func unanswered(_ request: HTTPRequest) {
        dropped(request)
    }

    fileprivate func closed(_ connection: HTTPConnection) {
        connections[ObjectIdentifier(connection)] = nil
    }

    static func reason(_ status: Int) -> String {
        switch status {
        case 100: return "Continue"
        case 200: return "OK"
        case 204: return "No Content"
        case 206: return "Partial Content"
        case 400: return "Bad Request"
        case 401: return "Unauthorized"
        case 403: return "Forbidden"
        case 404: return "Not Found"
        case 409: return "Conflict"
        case 413: return "Payload Too Large"
        case 416: return "Range Not Satisfiable"
        case 422: return "Unprocessable Entity"
        case 429: return "Too Many Requests"
        case 431: return "Request Header Fields Too Large"
        default: return status >= 500 ? "Internal Server Error" : "OK"
        }
    }
}

/// True once, then false.
private final class Once: @unchecked Sendable {
    private var used = false
    func first() -> Bool {
        guard !used else { return false }
        used = true
        return true
    }
}

/// One connection: reads one request, answers it, closes. Everything runs
/// on the server's queue.
private final class HTTPConnection: @unchecked Sendable {
    private static let headLimit = 64 * 1024
    private static let chunk = 256 * 1024
    private static let headEnd = Data("\r\n\r\n".utf8)

    private let connection: NWConnection
    private weak var server: HTTPServer?
    private let queue: DispatchQueue

    private var head = Data()
    private var request: HTTPRequest?
    private var plan: HTTPBodyPlan?
    /// Bytes of a body with a Content-Length that are still to come.
    private var remaining: Int64 = 0
    private var chunked: ChunkDecoder?
    private var collected = Data()
    private var file: FileHandle?
    private var fileURL: URL?
    private var received: Int64 = 0
    private var bodyDone = false
    private var answered = false
    private var closed = false

    init(connection: NWConnection, server: HTTPServer) {
        self.connection = connection
        self.server = server
        self.queue = server.queue
    }

    func start() {
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .failed, .cancelled: self?.finish()
            default: break
            }
        }
        connection.start(queue: queue)
        readHead()
    }

    func cancel() {
        connection.cancel()
    }

    /// The connection is gone: tell whoever waits for a body, and tidy up.
    private func finish() {
        guard !closed else { return }
        closed = true
        try? file?.close()
        file = nil
        if let request, plan != nil, !bodyDone {
            if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
            server?.respond(request, .aborted) { _ in }
        } else if let request, bodyDone, !answered {
            server?.unanswered(request)
        }
        server?.closed(self)
    }

    private var remoteIP: String {
        guard case .hostPort(let host, _) = connection.endpoint else { return "" }
        var text = "\(host)"
        if let percent = text.firstIndex(of: "%") { text = String(text[..<percent]) }
        if text.hasPrefix("::ffff:") { text = String(text.dropFirst(7)) }
        return text
    }

    // MARK: Reading

    private func readHead() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.chunk) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.head.append(data)
                if let range = self.head.range(of: Self.headEnd) {
                    let headData = Data(self.head[self.head.startIndex..<range.lowerBound])
                    let rest = Data(self.head[range.upperBound...])
                    self.head = Data()
                    self.gotHead(headData, rest: rest)
                } else if self.head.count > Self.headLimit {
                    self.send(.empty(431))
                } else if isComplete || error != nil {
                    self.connection.cancel()
                } else {
                    self.readHead()
                }
            } else if isComplete || error != nil {
                self.connection.cancel()
            } else {
                self.readHead()
            }
        }
    }

    private func gotHead(_ data: Data, rest: Data) {
        let lines = String(decoding: data, as: UTF8.self).components(separatedBy: "\r\n")
        let first = (lines.first ?? "").split(separator: " ")
        guard first.count >= 2 else { return send(.empty(400)) }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            headers[name] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let target = String(first[1])
        let components = URLComponents(string: target)
        var query: [String: String] = [:]
        for item in components?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let request = HTTPRequest(method: String(first[0]).uppercased(), path: components?.path ?? target,
                                  query: query, headers: headers, remoteIP: remoteIP)
        self.request = request

        if headers["transfer-encoding"]?.lowercased().contains("chunked") == true {
            chunked = ChunkDecoder()
        } else {
            remaining = max(Int64(headers["content-length"] ?? "") ?? 0, 0)
        }
        if headers["expect"]?.lowercased() == "100-continue" {
            connection.send(content: Data("HTTP/1.1 100 Continue\r\n\r\n".utf8), completion: .contentProcessed { _ in })
        }
        guard let server else { return connection.cancel() }
        server.plan(request) { [weak self] plan in
            self?.queue.async { self?.begin(plan, rest: rest) }
        }
    }

    private func begin(_ plan: HTTPBodyPlan, rest: Data) {
        guard !closed else { return }
        switch plan {
        case .reject(let response):
            bodyDone = true
            self.plan = plan
            return send(response)
        case .collect(let limit):
            guard remaining <= Int64(limit) else {
                bodyDone = true
                self.plan = plan
                return send(.empty(413))
            }
        case .write(let url, _):
            FileManager.default.createFile(atPath: url.path, contents: nil)
            guard let handle = try? FileHandle(forWritingTo: url) else {
                bodyDone = true
                self.plan = plan
                return send(.empty(500))
            }
            file = handle
            fileURL = url
        }
        self.plan = plan
        if chunked == nil && remaining == 0 {
            bodyFinished()
        } else if rest.isEmpty {
            readBody()
        } else {
            consume(rest)
        }
    }

    private func readBody() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.chunk) { [weak self] data, _, isComplete, error in
            guard let self, !self.closed else { return }
            if let data, !data.isEmpty {
                self.consume(data)
            } else if isComplete || error != nil {
                self.connection.cancel()
            } else {
                self.readBody()
            }
        }
    }

    private func consume(_ data: Data) {
        var piece = data
        var done = false
        if chunked != nil {
            piece = chunked?.feed(data) ?? Data()
            if chunked?.bad == true { return send(.empty(400)) }
            done = chunked?.done == true
        } else {
            if Int64(piece.count) > remaining { piece = piece.prefix(Int(remaining)) }
            remaining -= Int64(piece.count)
            done = remaining == 0
        }
        if !piece.isEmpty {
            switch plan {
            case .collect(let limit):
                collected.append(piece)
                if collected.count > limit {
                    bodyDone = true
                    return send(.empty(413))
                }
            case .write(_, let progress):
                do {
                    try file?.write(contentsOf: piece)
                } catch {
                    // The disk is full, or the folder went away.
                    return connection.cancel()
                }
                received += Int64(piece.count)
                progress(received)
            default:
                break
            }
        }
        if done { bodyFinished() } else { readBody() }
    }

    private func bodyFinished() {
        guard let request, let server else { return connection.cancel() }
        bodyDone = true
        try? file?.close()
        file = nil
        let body: HTTPBody
        if let fileURL { body = .file(fileURL, bytes: received) } else { body = .data(collected) }
        collected = Data()
        server.respond(request, body) { [weak self] response in
            self?.queue.async { self?.send(response) }
        }
        watchForClose()
    }

    /// While the answer is being made (a person may be deciding), notice
    /// the other side going away.
    private func watchForClose() {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1024) { [weak self] _, _, isComplete, error in
            guard let self, !self.closed, !self.answered else { return }
            if isComplete || error != nil { self.connection.cancel() } else { self.watchForClose() }
        }
    }

    // MARK: Answering

    private func send(_ response: HTTPResponse) {
        guard !closed, !answered else { return }
        answered = true
        var length: Int64 = 0
        switch response.body {
        case .none: length = 0
        case .data(let data): length = Int64(data.count)
        case .file(_, _, let size, _): length = size
        }
        var text = "HTTP/1.1 \(response.status) \(HTTPServer.reason(response.status))\r\n"
        for (name, value) in response.headers { text += "\(name): \(value)\r\n" }
        text += "Content-Length: \(length)\r\nConnection: close\r\n\r\n"
        var first = Data(text.utf8)
        // HEAD: what GET would say, without the body.
        if request?.method == "HEAD" { return sendLast(first) }

        switch response.body {
        case .none:
            sendLast(first)
        case .data(let data):
            first.append(data)
            sendLast(first)
        case .file(let url, let from, let size, let progress):
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                return sendLast(Data("HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8))
            }
            if from > 0 { try? handle.seek(toOffset: UInt64(from)) }
            connection.send(content: first, completion: .contentProcessed { [weak self] error in
                guard let self, error == nil else {
                    try? handle.close()
                    self?.connection.cancel()
                    return
                }
                self.sendFile(handle, sent: 0, size: size, progress: progress)
            })
        }
    }

    private func sendFile(_ handle: FileHandle, sent: Int64, size: Int64, progress: (@Sendable (Int64, Bool) -> Void)?) {
        let want = Int(min(Int64(Self.chunk), size - sent))
        let piece = want > 0 ? ((try? handle.read(upToCount: want)) ?? Data()) : Data()
        guard !piece.isEmpty else {
            try? handle.close()
            progress?(sent, sent >= size)
            return sendLast(Data())
        }
        connection.send(content: piece, completion: .contentProcessed { [weak self] error in
            guard let self, error == nil, !self.closed else {
                try? handle.close()
                progress?(sent, false)
                self?.connection.cancel()
                return
            }
            let total = sent + Int64(piece.count)
            if total < size { progress?(total, false) }
            self.sendFile(handle, sent: total, size: size, progress: progress)
        })
    }

    /// The last bytes, then the connection closes.
    private func sendLast(_ data: Data) {
        connection.send(content: data.isEmpty ? nil : data, contentContext: .finalMessage, isComplete: true,
                        completion: .contentProcessed { [weak self] _ in
                            self?.connection.cancel()
                        })
    }
}

/// Reads a body sent with "Transfer-Encoding: chunked".
private struct ChunkDecoder {
    private static let lineEnd = Data("\r\n".utf8)
    private var buffer = Data()
    /// Bytes left in the chunk being read; -1 while its size line is read.
    private var need = -1
    private(set) var done = false
    private(set) var bad = false

    mutating func feed(_ data: Data) -> Data {
        buffer.append(data)
        var out = Data()
        while !done && !bad {
            if need < 0 {
                guard let range = buffer.range(of: Self.lineEnd) else {
                    if buffer.count > 1024 { bad = true }
                    break
                }
                let line = String(decoding: buffer[buffer.startIndex..<range.lowerBound], as: UTF8.self)
                buffer = Data(buffer[range.upperBound...])
                let hex = line.split(separator: ";").first.map(String.init) ?? ""
                guard let size = Int(hex.trimmingCharacters(in: .whitespaces), radix: 16), size >= 0 else {
                    bad = true
                    break
                }
                // Anything after the last chunk (trailers) is not needed.
                if size == 0 { done = true } else { need = size }
            } else if need > 0 {
                guard !buffer.isEmpty else { break }
                let take = min(need, buffer.count)
                out.append(buffer.prefix(take))
                buffer = Data(buffer.dropFirst(take))
                need -= take
            } else {
                // The line end after a chunk's bytes.
                guard buffer.count >= 2 else { break }
                buffer = Data(buffer.dropFirst(2))
                need = -1
            }
        }
        return out
    }
}
