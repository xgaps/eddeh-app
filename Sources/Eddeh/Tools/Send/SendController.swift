import AppKit
import CoreImage
import Security
import SystemConfiguration

/// Send: files from this Mac to another device on the same network, and
/// back. Two ways, one small web server (HTTPServer):
/// - a link with a QR code that any phone or computer opens in its
///   browser, no app needed;
/// - LocalSend's open protocol (github.com/localsend/protocol, v2), so
///   phones and PCs with the LocalSend app show up here, take files from
///   Eddeh and send files to it.
/// Nothing leaves the local network.
@MainActor
final class SendController: ObservableObject {
    /// LocalSend's port. When it is taken (the LocalSend app itself may be
    /// running on this Mac), any free port.
    static let preferredPort: UInt16 = 53317
    /// A link stops by itself this long after it was last used.
    static let linkLife: TimeInterval = 30 * 60

    struct Link: Equatable {
        let url: String
        let qr: NSImage?
        var downloads = 0
    }

    struct Outgoing: Equatable {
        enum State: Equatable {
            case asking, sending, done
            case failed(String)
        }
        let peer: PeerDevice
        var state = State.asking
        var sent: Int64 = 0
        let total: Int64
        let count: Int

        var isActive: Bool { state == .asking || state == .sending }
        var fraction: Double { total > 0 ? min(1, Double(sent) / Double(total)) : 0 }
    }

    struct Incoming: Equatable {
        enum State: Equatable { case asking, receiving }
        let requestID: UUID
        let from: String
        let ip: String
        let files: [LocalSendFile]
        var state = State.asking
        var session = ""
        var tokens: [String: String] = [:]
        var done: Set<String> = []
        /// Bytes so far of the files arriving now, by file id.
        var arriving: [String: Int64] = [:]
        var doneBytes: Int64 = 0
        var saved: [URL] = []
        /// A folder that came with the files, and where it went in Downloads.
        var folders: [String: URL] = [:]
        var lastActivity = Date()

        var total: Int64 { files.reduce(0) { $0 + $1.size } }
        var fraction: Double {
            let got = doneBytes + arriving.values.reduce(0, +)
            return total > 0 ? min(1, Double(got) / Double(total)) : 0
        }
        /// "3 files" or "1 file".
        var count: String { files.count == 1 ? "1 file" : "\(files.count) files" }
        /// "IMG_1.jpg and 2 more · 12 MB"
        var summary: String {
            let first = files.first?.fileName.split(separator: "/").last.map(String.init) ?? ""
            let names = files.count > 1 ? "\(first) and \(files.count - 1) more" : first
            return "\(names) · \(SendPage.size(total))"
        }
    }

    /// A text message another device sent.
    struct Note: Equatable {
        let from: String
        let text: String
    }

    @Published private(set) var files: [SendFile] = []
    @Published private(set) var link: Link?
    @Published private(set) var peers: [PeerDevice] = []
    @Published private(set) var searching = false
    @Published private(set) var outgoing: Outgoing?
    @Published private(set) var incoming: Incoming?
    @Published private(set) var note: Note?
    /// The last thing that happened, in words.
    @Published private(set) var status: String?
    @Published private(set) var failed = false
    @Published private(set) var lastReceived: [URL] = []
    /// Files on the clipboard when the panel opened, to offer them.
    @Published private(set) var copiedFiles: [URL] = []
    /// The port the server listens on, nil while it is off.
    @Published private(set) var port: UInt16?
    /// Other devices can find this Mac and send to it while the panel is
    /// closed too. Off by default: then only while Send is open.
    @Published var staysVisible = UserDefaults.standard.bool(forKey: "SendReceiveOn") {
        didSet {
            UserDefaults.standard.set(staysVisible, forKey: "SendReceiveOn")
            updateServer()
        }
    }

    /// A device wants to send, or sent a message: the panel should show.
    var onIncoming: () -> Void = {}
    var isPanelVisible: () -> Bool = { false }

    /// The name other devices see: the Mac's name in System Settings.
    let alias: String = SCDynamicStoreCopyComputerName(nil, nil).map { $0 as String } ?? "Mac"
    private let fingerprint: String
    private let client = LocalSendClient()
    private let discovery = LocalSendDiscovery()
    private var server: HTTPServer?
    private var panelOpen = false
    private var ticker: Task<Void, Never>?

    /// This Mac's address when the server started or last looked: the
    /// link and the multicast group are made for it.
    private var address: String?

    private var linkWanted = false
    private var linkToken = ""
    private var linkDeadline = Date.distantFuture

    private var pendingAnswer: (@Sendable (HTTPResponse) -> Void)?
    private var askTimeout: Task<Void, Never>?

    private var sendTask: Task<Void, Never>?
    private var uploadTask: URLSessionUploadTask?
    private var uploadBase: Int64 = 0
    private var outgoingSession: String?
    private var refreshTask: Task<Void, Never>?

    private var downloads: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }
    private let parts = FileManager.default.temporaryDirectory.appendingPathComponent("EddehSend", isDirectory: true)

    init() {
        let defaults = UserDefaults.standard
        if let saved = defaults.string(forKey: "SendFingerprint"), saved.count >= 16 {
            fingerprint = saved
        } else {
            // Not a secret: it only tells this Mac's own announcements
            // from other devices'.
            fingerprint = (UUID().uuidString + UUID().uuidString).replacingOccurrences(of: "-", with: "").lowercased()
            defaults.set(fingerprint, forKey: "SendFingerprint")
        }
        try? FileManager.default.removeItem(at: parts)
        discovery.onInfo = { [weak self] info, ip in
            Task { @MainActor in self?.heard(info, from: ip) }
        }
        updateServer()
    }

    // MARK: Panel

    func panelOpened() {
        copiedFiles = Self.filesOnClipboard()
        guard !panelOpen else { return }
        panelOpen = true
        updateServer()
        if port != nil { refresh() }
    }

    func panelClosed() {
        guard panelOpen else { return }
        panelOpen = false
        updateServer()
    }

    private static func filesOnClipboard() -> [URL] {
        let found = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (found as? [URL]) ?? []
    }

    // MARK: Files

    func add(_ urls: [URL]) {
        var known = Set(files.map { $0.url.standardizedFileURL.path })
        var added: [SendFile] = []
        for file in SendFile.expand(urls) where !known.contains(file.url.standardizedFileURL.path) {
            known.insert(file.url.standardizedFileURL.path)
            added.append(file)
        }
        guard !added.isEmpty else { return }
        files.append(contentsOf: added)
        clearResult()
    }

    func addCopiedFiles() {
        add(copiedFiles)
        copiedFiles = []
    }

    func remove(_ file: SendFile) {
        files.removeAll { $0.id == file.id }
        if files.isEmpty { stopLink() }
        clearResult()
    }

    func clearFiles() {
        files = []
        stopLink()
        clearResult()
    }

    var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }

    /// A finished send's line goes when the files change.
    private func clearResult() {
        if let outgoing, !outgoing.isActive { self.outgoing = nil }
        status = nil
        failed = false
    }

    func revealReceived() {
        if lastReceived.isEmpty {
            NSWorkspace.shared.open(downloads)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting(lastReceived)
        }
    }

    func dismissNote() { note = nil }

    func copyNote() {
        guard let note else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(note.text, forType: .string)
    }

    // MARK: Server

    private var isWanted: Bool {
        panelOpen || staysVisible || linkWanted || incoming != nil || outgoing?.isActive == true
    }

    /// The server and the device search run only while something needs
    /// them.
    private func updateServer() {
        if isWanted, server == nil {
            startServer()
        } else if !isWanted, server != nil {
            stopServer()
        }
    }

    private func startServer() {
        let server = HTTPServer(planner: { [weak self] request, answer in
            Task { @MainActor in
                guard let self else { return answer(.reject(.empty(404))) }
                answer(self.plan(request))
            }
        }, responder: { [weak self] request, body, answer in
            Task { @MainActor in
                guard let self else { return answer(.empty(404)) }
                self.respond(request, body, answer)
            }
        }, dropped: { [weak self] request in
            Task { @MainActor in self?.dropped(request) }
        })
        self.server = server
        server.start(preferred: Self.preferredPort) { [weak self] port in
            Task { @MainActor in self?.serverStarted(server, port: port) }
        }
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                self?.tick()
            }
        }
    }

    private func serverStarted(_ started: HTTPServer, port: UInt16?) {
        guard started === server else { return }
        guard let port else {
            DebugHooks.note("send: no port could be opened")
            stopServer()
            linkWanted = false
            status = "Eddeh couldn't open a port on this Mac"
            failed = true
            return
        }
        self.port = port
        address = LocalNetwork.primary()?.ip
        DebugHooks.note("send: listening on \(port)")
        discovery.start()
        if linkWanted { makeLink() }
        refresh()
    }

    private func stopServer() {
        server?.stop()
        server = nil
        discovery.stop()
        ticker?.cancel()
        ticker = nil
        refreshTask?.cancel()
        refreshTask = nil
        port = nil
        link = nil
        peers = []
        searching = false
        DebugHooks.note("send: server off")
    }

    private func tick() {
        checkAddress()
        if link != nil, Date() > linkDeadline { stopLink() }
        if let incoming, incoming.state == .receiving, Date().timeIntervalSince(incoming.lastActivity) > 60 {
            endIncoming("The files from \(incoming.from) stopped coming", failed: true)
        }
    }

    /// The Mac moved to another network or got another address (seen on
    /// Ahmed's Mac in the first test: .50 became .51). The multicast
    /// group still sent from the old address, so nothing went out, and a
    /// link kept pointing at it.
    private func checkAddress() {
        let now = LocalNetwork.primary()?.ip
        guard port != nil, now != address else { return }
        address = now
        // Off every network: wait until it is back.
        guard let now else { return }
        DebugHooks.note("send: this Mac's address is now \(now)")
        discovery.stop()
        discovery.start()
        if link != nil { makeLink() }
        refresh()
    }

    /// For the debug hook `send network`: as if the address had changed.
    func forgetAddress() { address = nil }

    private func ownInfo(announce: Bool? = nil) -> LocalSendInfo {
        LocalSendInfo(alias: alias, version: "2.1", deviceModel: "Mac", deviceType: "desktop",
                      fingerprint: fingerprint, port: Int(port ?? Self.preferredPort), proto: "http",
                      download: false, announce: announce)
    }

    private var ownInfoJSON: Data { (try? JSONEncoder().encode(ownInfo())) ?? Data() }

    // MARK: Requests

    /// Before a request's body is read: an upload goes straight to a file.
    private func plan(_ request: HTTPRequest) -> HTTPBodyPlan {
        guard request.method == "POST" else { return .collect(limit: 0) }
        guard request.path == LocalSendPath.upload else { return .collect(limit: 4 << 20) }
        guard var incoming, incoming.state == .receiving else { return .reject(.empty(403)) }
        guard request.query["sessionId"] == incoming.session else { return .reject(.empty(409)) }
        guard request.remoteIP == incoming.ip, let id = request.query["fileId"],
              let token = incoming.tokens[id], request.query["token"] == token,
              !incoming.done.contains(id), incoming.arriving[id] == nil else { return .reject(.empty(403)) }
        let folder = parts.appendingPathComponent(incoming.session, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        incoming.arriving[id] = 0
        incoming.lastActivity = Date()
        self.incoming = incoming
        let session = incoming.session
        let pace = Pace()
        return .write(to: folder.appendingPathComponent(id), progress: { [weak self] bytes in
            guard pace.due(every: 0.15) else { return }
            Task { @MainActor in self?.arrived(bytes, of: id, session: session) }
        })
    }

    private func arrived(_ bytes: Int64, of id: String, session: String) {
        guard var incoming, incoming.session == session, let before = incoming.arriving[id], bytes > before else { return }
        incoming.arriving[id] = bytes
        incoming.lastActivity = Date()
        self.incoming = incoming
    }

    private func respond(_ request: HTTPRequest, _ body: HTTPBody, _ answer: @escaping @Sendable (HTTPResponse) -> Void) {
        switch (request.method, request.path) {
        case ("POST", LocalSendPath.register):
            if case .data(let data) = body, let info = try? JSONDecoder().decode(LocalSendInfo.self, from: data) {
                notePeer(info, ip: request.remoteIP)
            }
            answer(.json(ownInfoJSON))
        case ("GET", LocalSendPath.info):
            answer(.json(ownInfoJSON))
        case ("POST", LocalSendPath.prepareUpload):
            prepareUpload(request, body, answer)
        case ("POST", LocalSendPath.upload):
            uploaded(request, body, answer)
        case ("POST", LocalSendPath.cancel):
            if let incoming, incoming.ip == request.remoteIP,
               incoming.state == .asking || request.query["sessionId"] == incoming.session {
                endIncoming("\(incoming.from) cancelled", failed: false)
            }
            answer(.empty(200))
        case ("GET", _), ("HEAD", _):
            linkRequest(request, answer)
        default:
            answer(.empty(404))
        }
    }

    // MARK: Link

    /// Starts the link: a page with the files at an address only someone
    /// who sees the QR code or the link knows.
    func startLink() {
        guard !files.isEmpty, !linkWanted else { return }
        linkWanted = true
        linkToken = Self.newToken()
        if port != nil { makeLink() } else { updateServer() }
    }

    func stopLink() {
        guard linkWanted else { return }
        linkWanted = false
        link = nil
        SendPreview.shared.forget()
        updateServer()
    }

    func copyLink() {
        guard let link else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(link.url, forType: .string)
    }

    private func makeLink() {
        guard let port else { return }
        guard let address = LocalNetwork.primary() else {
            linkWanted = false
            status = "This Mac isn't on a network"
            failed = true
            updateServer()
            return
        }
        let url = "http://\(address.ip):\(port)/\(linkToken)"
        link = Link(url: url, qr: Self.qrCode(url), downloads: link?.downloads ?? 0)
        linkDeadline = Date().addingTimeInterval(Self.linkLife)
        DebugHooks.note("send: link \(url)")
    }

    /// Eight characters that are easy to tell apart, in case the link is
    /// typed.
    private static func newToken() -> String {
        let letters = Array("abcdefghjkmnpqrstuvwxyz23456789")
        var bytes = [UInt8](repeating: 0, count: 8)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return String(bytes.map { letters[Int($0) % letters.count] })
    }

    static func qrCode(_ text: String) -> NSImage? {
        guard let filter = CIFilter(name: "CIQRCodeGenerator") else { return nil }
        filter.setValue(Data(text.utf8), forKey: "inputMessage")
        filter.setValue("M", forKey: "inputCorrectionLevel")
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let image = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: output.extent.width, height: output.extent.height))
    }

    /// GET /<token> is the page, /<token>/f/<id> a file to keep,
    /// /<token>/v/<id> the same file to look at or play in the browser,
    /// and /<token>/t/<id> a small picture of it (?s=l a larger one).
    private func linkRequest(_ request: HTTPRequest, _ answer: @escaping @Sendable (HTTPResponse) -> Void) {
        let pieces = request.path.split(separator: "/").map(String.init)
        guard link != nil, pieces.first == linkToken else { return answer(.text("Nothing here.", status: 404)) }
        linkDeadline = Date().addingTimeInterval(Self.linkLife)
        if pieces.count == 1 {
            var page = HTTPResponse.html(SendPage.html(files: files, from: alias, token: linkToken))
            page.headers["Content-Security-Policy"] = SendPage.policy
            return answer(page)
        }
        guard pieces.count == 3, let file = files.first(where: { $0.id == pieces[2] }) else {
            return answer(.text("This file is no longer shared.", status: 404))
        }
        switch pieces[1] {
        case "t":
            let side = request.query["s"] == "l" ? SendPreview.large : SendPreview.small
            SendPreview.shared.jpeg(of: file, side: side) { data in
                guard let data else { return answer(.empty(404)) }
                // A file's id never stands for another file, so the
                // browser may keep its picture.
                answer(HTTPResponse(status: 200, headers: ["Content-Type": "image/jpeg", "Cache-Control": "private, max-age=3600"],
                                    body: .data(data)))
            }
        case "f", "v":
            answer(fileResponse(file, keep: pieces[1] == "f", range: request.headers["range"]))
        default:
            answer(.text("Nothing here.", status: 404))
        }
    }

    /// The file itself: to keep (`keep`), or to show in the browser. A
    /// Range header gets that part only, which is how a phone plays a
    /// video and jumps in it.
    private func fileResponse(_ file: SendFile, keep: Bool, range: String?) -> HTTPResponse {
        guard let number = (try? FileManager.default.attributesOfItem(atPath: file.url.path))?[.size] as? NSNumber else {
            return .text("This file is no longer shared.", status: 404)
        }
        let size = number.int64Value
        var headers = ["Content-Type": keep ? file.type : file.viewType, "Cache-Control": "no-store", "Accept-Ranges": "bytes",
                       "Content-Disposition": SendPage.disposition(file.fileName, attachment: keep)]
        // A web page or drawing that is shown, not kept, runs no scripts.
        if !keep, file.type == "text/html" || file.type == "image/svg+xml" {
            headers["Content-Security-Policy"] = "sandbox"
        }
        var status = 200
        var from: Int64 = 0
        var count = size
        switch HTTPRange.parse(range, size: size) {
        case .whole:
            break
        case .part(let start, let length):
            status = 206
            from = start
            count = length
            headers["Content-Range"] = "bytes \(start)-\(start + length - 1)/\(size)"
        case .beyond:
            headers["Content-Range"] = "bytes */\(size)"
            return HTTPResponse(status: 416, headers: headers)
        }
        // Only a whole file that was kept counts as a download; looking
        // at it or playing it doesn't.
        let counts = keep && count == size
        let pace = Pace()
        return HTTPResponse(status: status, headers: headers, body: .file(file.url, from: from, size: count, progress: { [weak self] _, all in
            guard all || pace.due(every: 5) else { return }
            Task { @MainActor in self?.linkUsed(finished: all && counts) }
        }))
    }

    private func linkUsed(finished: Bool) {
        guard link != nil else { return }
        linkDeadline = Date().addingTimeInterval(Self.linkLife)
        if finished { link?.downloads += 1 }
    }

    // MARK: Receiving

    /// Another device asks to send files. The answer waits for Accept or
    /// Decline in the panel (a minute at most).
    private func prepareUpload(_ request: HTTPRequest, _ body: HTTPBody, _ answer: @escaping @Sendable (HTTPResponse) -> Void) {
        guard case .data(let data) = body,
              let prepare = try? JSONDecoder().decode(LocalSendPrepare.self, from: data), !prepare.files.isEmpty
        else { return answer(.empty(400)) }
        notePeer(prepare.info, ip: request.remoteIP)
        let list = prepare.files.values.sorted {
            $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending
        }
        // A text message is a "file" whose text comes along: nothing to
        // transfer.
        if list.count == 1, list[0].fileType.hasPrefix("text/"), let text = list[0].preview, !text.isEmpty {
            note = Note(from: prepare.info.alias, text: text)
            DebugHooks.note("send: a message from \(prepare.info.alias), \(text.count) characters")
            answer(.empty(204))
            onIncoming()
            return
        }
        guard incoming == nil else { return answer(.empty(409)) }
        let asked = Incoming(requestID: request.id, from: prepare.info.alias, ip: request.remoteIP, files: list)
        incoming = asked
        pendingAnswer = answer
        DebugHooks.note("send: \(asked.from) asks to send \(asked.count), \(asked.total) bytes")
        askTimeout?.cancel()
        askTimeout = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 60_000_000_000)
            guard !Task.isCancelled, let self, self.incoming?.requestID == asked.requestID,
                  self.incoming?.state == .asking else { return }
            self.endIncoming("\(asked.from) wanted to send \(asked.count), and nobody answered", failed: false)
        }
        onIncoming()
    }

    func accept() {
        guard var incoming, incoming.state == .asking, let answer = pendingAnswer else { return }
        incoming.session = UUID().uuidString
        for file in incoming.files { incoming.tokens[file.id] = UUID().uuidString }
        incoming.state = .receiving
        incoming.lastActivity = Date()
        self.incoming = incoming
        pendingAnswer = nil
        askTimeout?.cancel()
        status = nil
        let reply = LocalSendSession(sessionId: incoming.session, files: incoming.tokens)
        answer(.json((try? JSONEncoder().encode(reply)) ?? Data()))
    }

    /// Decline while asked, or stop what is arriving.
    func decline() {
        guard let incoming else { return }
        endIncoming(incoming.state == .asking ? nil : "Stopped the files from \(incoming.from)", failed: false)
    }

    /// One file has arrived whole (or its connection broke).
    private func uploaded(_ request: HTTPRequest, _ body: HTTPBody, _ answer: @escaping @Sendable (HTTPResponse) -> Void) {
        guard var incoming, incoming.state == .receiving, request.query["sessionId"] == incoming.session,
              let id = request.query["fileId"], let file = incoming.files.first(where: { $0.id == id }),
              incoming.arriving[id] != nil else {
            if case .file(let part, _) = body { try? FileManager.default.removeItem(at: part) }
            return answer(.empty(403))
        }
        incoming.arriving[id] = nil
        incoming.lastActivity = Date()
        switch body {
        case .file(let part, let bytes):
            let target = destination(for: file.fileName, in: &incoming)
            do {
                try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: part, to: target)
            } catch {
                DebugHooks.note("send: couldn't save a file: \(error.localizedDescription)")
                try? FileManager.default.removeItem(at: part)
                self.incoming = incoming
                answer(.empty(500))
                endIncoming("A file from \(incoming.from) couldn't be saved in Downloads", failed: true)
                return
            }
            incoming.done.insert(id)
            incoming.doneBytes += bytes
            incoming.saved.append(target)
            self.incoming = incoming
            answer(.empty(200))
            if incoming.done.count == incoming.tokens.count { finishIncoming() }
        case .aborted:
            self.incoming = incoming
            endIncoming("The files from \(incoming.from) stopped coming", failed: true)
        case .data:
            self.incoming = incoming
            answer(.empty(400))
        }
    }

    private func finishIncoming() {
        guard let incoming else { return }
        let text = "Received \(incoming.count) from \(incoming.from)"
        DebugHooks.note("send: \(text)")
        lastReceived = incoming.saved
        endIncoming(text, failed: false)
        if !isPanelVisible() { HUD.shared.show(text, symbol: "arrow.down.circle.fill", duration: 2.5) }
    }

    /// Ends what was asked or is arriving. Files that arrived whole stay.
    private func endIncoming(_ text: String?, failed: Bool) {
        guard let incoming else { return }
        askTimeout?.cancel()
        askTimeout = nil
        pendingAnswer?(.empty(403))
        pendingAnswer = nil
        if !incoming.session.isEmpty {
            try? FileManager.default.removeItem(at: parts.appendingPathComponent(incoming.session, isDirectory: true))
        }
        if !incoming.saved.isEmpty { lastReceived = incoming.saved }
        self.incoming = nil
        status = text
        self.failed = failed
        updateServer()
    }

    /// The sender went away while its request waited for an answer.
    private func dropped(_ request: HTTPRequest) {
        guard let incoming, incoming.requestID == request.id, incoming.state == .asking else { return }
        pendingAnswer = nil
        endIncoming("\(incoming.from) cancelled", failed: false)
    }

    /// Where a received file goes in Downloads. A name can carry folders
    /// ("Trip/a.jpg"); nothing in it can point outside Downloads.
    private func destination(for name: String, in incoming: inout Incoming) -> URL {
        let pieces = name.split(whereSeparator: { $0 == "/" || $0 == "\\" })
            .map { Self.safeName(String($0)) }
            .filter { !$0.isEmpty }
        guard let last = pieces.last else { return Self.unused(downloads.appendingPathComponent("File")) }
        guard pieces.count > 1 else { return Self.unused(downloads.appendingPathComponent(last)) }
        let top = pieces[0]
        let root: URL
        if let known = incoming.folders[top] {
            root = known
        } else {
            root = Self.unused(downloads.appendingPathComponent(top, isDirectory: true))
            incoming.folders[top] = root
        }
        var url = root
        for piece in pieces.dropFirst() { url.appendPathComponent(piece) }
        return Self.unused(url)
    }

    private static func safeName(_ piece: String) -> String {
        var name = String(piece.unicodeScalars.filter { $0.value >= 32 && $0.value != 127 })
        name = name.replacingOccurrences(of: ":", with: "-").trimmingCharacters(in: .whitespaces)
        if name == "." || name == ".." { return "" }
        if name.count > 200 {
            let ext = (name as NSString).pathExtension
            name = String(name.prefix(190)) + (ext.isEmpty || ext.count > 8 ? "" : "." + ext)
        }
        return name
    }

    /// "a.jpg", then "a 2.jpg", "a 3.jpg" when the name is taken.
    private static func unused(_ url: URL) -> URL {
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let ext = url.pathExtension
        let stem = url.deletingPathExtension().lastPathComponent
        let folder = url.deletingLastPathComponent()
        for number in 2..<10_000 {
            let name = ext.isEmpty ? "\(stem) \(number)" : "\(stem) \(number).\(ext)"
            let next = folder.appendingPathComponent(name)
            if !FileManager.default.fileExists(atPath: next.path) { return next }
        }
        return folder.appendingPathComponent(UUID().uuidString + (ext.isEmpty ? "" : "." + ext))
    }

    // MARK: Devices

    /// Asks who is there: over multicast, and when nobody answers that
    /// way, address by address.
    func refresh() {
        guard port != nil else { return }
        let mark = Date()
        searching = true
        // Does nothing while the group is up; tries again after it failed.
        discovery.start()
        announce()
        refreshTask?.cancel()
        refreshTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled, let self else { return }
            if !self.peers.contains(where: { $0.lastSeen >= mark }) { await self.scan() }
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            // Whoever didn't answer this time is gone (its app is closed).
            self.peers.removeAll { $0.lastSeen < mark && $0.fingerprint != self.outgoing?.peer.fingerprint }
            self.searching = false
        }
    }

    /// LocalSend announces a few times, since UDP can lose one.
    private func announce() {
        let info = ownInfo(announce: true)
        discovery.send(info)
        for delay in [0.1, 0.5, 2.0] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self, self.port != nil else { return }
                    self.discovery.send(info)
                }
            }
        }
    }

    private func scan() async {
        guard let address = LocalNetwork.primary() else { return }
        DebugHooks.note("send: nobody answered the announcement, asking \(address.ip)'s neighbors")
        let port = Int(Self.preferredPort)
        await client.scan(address.neighbors, port: port, info: ownInfo()) { [weak self] info, ip, https in
            // The answer names neither: they are what worked.
            var found = info
            found.port = port
            found.proto = https ? "https" : "http"
            let peer = found
            Task { @MainActor in self?.notePeer(peer, ip: ip) }
        }
    }

    /// A device announced itself or answered an announcement.
    private func heard(_ info: LocalSendInfo, from ip: String) {
        guard port != nil, let peer = notePeer(info, ip: ip), info.announce == true else { return }
        // It asked who is there: tell it, over its own server when it has
        // one, else to the group.
        let own = ownInfo()
        Task { [weak self] in
            guard let self else { return }
            if await !self.client.register(with: peer, info: own) {
                self.discovery.send(self.ownInfo(announce: false))
            }
        }
    }

    @discardableResult
    private func notePeer(_ info: LocalSendInfo, ip: String) -> PeerDevice? {
        guard info.fingerprint != fingerprint, !ip.isEmpty else { return nil }
        let peer = PeerDevice(fingerprint: info.fingerprint, alias: info.alias, model: info.deviceModel,
                              type: info.deviceType, ip: ip, port: info.port ?? Int(Self.preferredPort),
                              https: info.proto != "http", lastSeen: Date())
        if let index = peers.firstIndex(where: { $0.fingerprint == peer.fingerprint }) {
            peers[index] = peer
        } else {
            peers.append(peer)
            peers.sort { $0.alias.localizedStandardCompare($1.alias) == .orderedAscending }
            DebugHooks.note("send: found \(peer.alias) at \(peer.base)")
        }
        return peer
    }

    // MARK: Sending

    /// Offers the files to a device. Its person has to accept there.
    func send(to peer: PeerDevice) {
        guard !files.isEmpty, outgoing?.isActive != true else { return }
        let list = files
        outgoing = Outgoing(peer: peer, total: totalSize, count: list.count)
        outgoingSession = nil
        status = nil
        failed = false
        updateServer()
        sendTask = Task { [weak self] in await self?.run(list, to: peer) }
    }

    private func run(_ list: [SendFile], to peer: PeerDevice) async {
        var offered: [String: LocalSendFile] = [:]
        for file in list {
            offered[file.id] = LocalSendFile(id: file.id, fileName: file.name, size: file.size, fileType: file.type)
        }
        guard let url = URL(string: peer.base + LocalSendPath.prepareUpload),
              let body = try? JSONEncoder().encode(LocalSendPrepare(info: ownInfo(), files: offered)) else {
            return finishOutgoing(.failed("Couldn't reach \(peer.alias)"))
        }
        // The answer comes when the person there accepts or declines.
        let reply = await client.post(url, json: body, timeout: 180)
        guard !Task.isCancelled else { return }
        guard let reply else { return finishOutgoing(.failed("Couldn't reach \(peer.alias)")) }
        switch reply.status {
        case 200: break
        case 204: return finishOutgoing(.done)
        case 401: return finishOutgoing(.failed("\(peer.alias) asks for a PIN, which Eddeh can't enter yet"))
        case 403: return finishOutgoing(.failed("\(peer.alias) declined"))
        case 409: return finishOutgoing(.failed("\(peer.alias) is busy with another transfer"))
        default: return finishOutgoing(.failed("\(peer.alias) couldn't take the files"))
        }
        guard let session = try? JSONDecoder().decode(LocalSendSession.self, from: reply.data) else {
            return finishOutgoing(.failed("\(peer.alias) couldn't take the files"))
        }
        outgoingSession = session.sessionId
        outgoing?.state = .sending
        let progress = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard let self, !Task.isCancelled, let task = self.uploadTask, task.state == .running else { continue }
                self.outgoing?.sent = self.uploadBase + task.countOfBytesSent
            }
        }
        defer { progress.cancel() }
        var sent: Int64 = 0
        for file in list {
            // No token: the receiver doesn't want this one.
            guard let token = session.files[file.id] else { continue }
            var address = URLComponents(string: peer.base + LocalSendPath.upload)
            address?.queryItems = [URLQueryItem(name: "sessionId", value: session.sessionId),
                                   URLQueryItem(name: "fileId", value: file.id),
                                   URLQueryItem(name: "token", value: token)]
            guard let target = address?.url else { continue }
            uploadBase = sent
            let result = await client.upload(file.url, to: target, type: file.type) { [weak self] task in
                Task { @MainActor in self?.uploadTask = task }
            }
            uploadTask = nil
            guard !Task.isCancelled else { return }
            guard result == 200 else {
                return finishOutgoing(.failed(result == nil ? "The connection to \(peer.alias) was lost"
                                                            : "\(peer.alias) stopped the transfer"))
            }
            sent += file.size
            outgoing?.sent = sent
        }
        finishOutgoing(.done)
    }

    private func finishOutgoing(_ state: Outgoing.State) {
        guard var outgoing else { return }
        outgoing.state = state
        if state == .done { outgoing.sent = outgoing.total }
        self.outgoing = outgoing
        sendTask = nil
        uploadTask = nil
        outgoingSession = nil
        let what = outgoing.count == 1 ? "1 file" : "\(outgoing.count) files"
        switch state {
        case .done:
            DebugHooks.note("send: sent \(what) to \(outgoing.peer.alias)")
            if !isPanelVisible() {
                HUD.shared.show("Sent \(what) to \(outgoing.peer.alias)", symbol: "paperplane.fill", duration: 2.5)
            }
        case .failed(let text):
            DebugHooks.note("send: failed: \(text)")
            if !isPanelVisible() {
                HUD.shared.show(text, symbol: "exclamationmark.triangle.fill", duration: 3)
            }
        default:
            break
        }
        updateServer()
    }

    func cancelSending() {
        guard let outgoing, outgoing.isActive else { return }
        sendTask?.cancel()
        sendTask = nil
        uploadTask?.cancel()
        uploadTask = nil
        // Tell the other side, so its window doesn't keep waiting.
        var address = URLComponents(string: outgoing.peer.base + LocalSendPath.cancel)
        if let outgoingSession { address?.queryItems = [URLQueryItem(name: "sessionId", value: outgoingSession)] }
        if let url = address?.url {
            Task { [client] in _ = await client.post(url, json: nil, timeout: 5) }
        }
        outgoingSession = nil
        self.outgoing = nil
        DebugHooks.note("send: cancelled")
        updateServer()
    }

    // MARK: Debug

    /// For the debug hook `send state`: what the panel shows, as JSON.
    func writeState(to path: String) {
        var state: [String: Any] = [
            "alias": alias,
            "visible": staysVisible,
            "panelOpen": panelOpen,
            "searching": searching,
            "files": files.map {
                ["id": $0.id, "name": $0.name, "size": $0.size, "type": $0.type, "kind": $0.kind.rawValue,
                 "picture": $0.hasPicture] as [String: Any]
            },
            "peers": peers.map { ["alias": $0.alias, "address": $0.base, "type": $0.type ?? "", "model": $0.model ?? ""] },
            "copiedFiles": copiedFiles.count,
            "received": lastReceived.map(\.path),
        ]
        if let port { state["port"] = Int(port) }
        if let address = LocalNetwork.primary() { state["ip"] = address.ip }
        if let link { state["link"] = ["url": link.url, "downloads": link.downloads, "qr": link.qr != nil] as [String: Any] }
        if let status { state["status"] = status }
        state["failed"] = failed
        if let note { state["note"] = ["from": note.from, "characters": note.text.count] as [String: Any] }
        if let incoming {
            state["incoming"] = ["from": incoming.from, "state": incoming.state == .asking ? "asking" : "receiving",
                                 "files": incoming.files.count, "bytes": incoming.total,
                                 "fraction": incoming.fraction] as [String: Any]
        }
        if let outgoing {
            let name: String
            switch outgoing.state {
            case .asking: name = "asking"
            case .sending: name = "sending"
            case .done: name = "done"
            case .failed(let text): name = "failed: \(text)"
            }
            state["outgoing"] = ["to": outgoing.peer.alias, "state": name, "sent": outgoing.sent,
                                 "total": outgoing.total] as [String: Any]
        }
        if let data = try? JSONSerialization.data(withJSONObject: state, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}

/// Lets something happen at most once per interval, from any thread.
private final class Pace: @unchecked Sendable {
    private var last = Date.distantPast
    private let lock = NSLock()

    func due(every seconds: TimeInterval) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        let now = Date()
        guard now.timeIntervalSince(last) >= seconds else { return false }
        last = now
        return true
    }
}
