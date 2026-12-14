import Foundation
import UniformTypeIdentifiers

/// A file picked to send.
struct SendFile: Identifiable, Equatable, Sendable {
    /// What the link's page can do with a file before it is downloaded.
    enum Kind: String, Sendable {
        case image, video, audio, pdf, text, file
    }

    let id: String
    let url: URL
    /// The name the other side gets. For a file inside a folder that was
    /// added, the path from that folder ("Trip/day 1/a.jpg").
    let name: String
    let size: Int64
    /// MIME type, such as "image/png".
    let type: String
    let kind: Kind
    /// macOS can most likely draw a small picture of it (a photo, a
    /// video's frame, a document's first page).
    let hasPicture: Bool

    /// The name without any folders.
    var fileName: String { name.split(separator: "/").last.map(String.init) ?? name }

    /// The type a browser gets when it shows the file itself: text of any
    /// kind as text (source code has no type of its own that a browser
    /// would show).
    var viewType: String {
        if type.hasPrefix("text/") { return type.contains("charset") ? type : type + "; charset=utf-8" }
        return kind == .text ? "text/plain; charset=utf-8" : type
    }

    /// Types macOS has no MIME type for, which a browser needs to play or
    /// show the file.
    private static let moreTypes = [
        "webm": "video/webm", "mkv": "video/x-matroska", "ogv": "video/ogg",
        "ogg": "audio/ogg", "oga": "audio/ogg", "opus": "audio/opus", "flac": "audio/flac",
        "md": "text/markdown", "markdown": "text/markdown",
        "webp": "image/webp", "avif": "image/avif", "heic": "image/heic", "heif": "image/heif",
    ]

    static func make(_ url: URL, name: String, size: Int64) -> SendFile {
        let ext = url.pathExtension.lowercased()
        let uniform = UTType(filenameExtension: ext)
        let type = uniform?.preferredMIMEType ?? moreTypes[ext] ?? "application/octet-stream"
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12).lowercased()
        let kind = sort(uniform, type: type)
        // Sound has a picture only when a cover is inside the file, and
        // text is shown as text.
        let pictured = kind == .image || kind == .video || kind == .pdf
            || (kind == .file && uniform?.conforms(to: .content) == true)
        return SendFile(id: id, url: url, name: name, size: size, type: type, kind: kind, hasPicture: pictured)
    }

    private static func sort(_ uniform: UTType?, type: String) -> Kind {
        if let uniform {
            if uniform.conforms(to: .image) { return .image }
            if uniform.conforms(to: .movie) || uniform.conforms(to: .video) { return .video }
            if uniform.conforms(to: .audio) { return .audio }
            if uniform.conforms(to: .pdf) { return .pdf }
            // Rich text is a document: its picture says more than its source.
            if uniform.conforms(to: .rtf) { return .file }
            if uniform.conforms(to: .text) { return .text }
        }
        if type.hasPrefix("image/") { return .image }
        if type.hasPrefix("video/") { return .video }
        if type.hasPrefix("audio/") { return .audio }
        if type.hasPrefix("text/") || type == "application/json" || type == "application/xml" { return .text }
        return .file
    }

    /// The files for what was dropped or chosen; a folder gives every file
    /// in it (hidden ones left out), named from the folder down.
    static func expand(_ urls: [URL], limit: Int = 2000) -> [SendFile] {
        var out: [SendFile] = []
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .fileSizeKey]
        for url in urls {
            let url = url.standardizedFileURL
            guard let values = try? url.resourceValues(forKeys: keys) else { continue }
            if values.isDirectory == true {
                let base = url.deletingLastPathComponent().path
                guard let walker = FileManager.default.enumerator(
                    at: url, includingPropertiesForKeys: Array(keys), options: [.skipsHiddenFiles]) else { continue }
                for case let item as URL in walker {
                    guard out.count < limit else { break }
                    guard let found = try? item.resourceValues(forKeys: keys), found.isRegularFile == true else { continue }
                    let path = item.standardizedFileURL.path
                    guard path.hasPrefix(base) else { continue }
                    let name = String(path.dropFirst(base.count)).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
                    out.append(.make(item, name: name, size: Int64(found.fileSize ?? 0)))
                }
            } else if values.isRegularFile == true, out.count < limit {
                out.append(.make(url, name: url.lastPathComponent, size: Int64(values.fileSize ?? 0)))
            }
        }
        return out
    }
}

/// What a device says about itself in LocalSend's protocol (v2): in the
/// multicast announcement, in /register and inside /prepare-upload.
struct LocalSendInfo: Codable, Sendable {
    var alias: String
    var version: String?
    var deviceModel: String?
    /// mobile, desktop, web, headless or server.
    var deviceType: String?
    var fingerprint: String
    var port: Int?
    /// http or https.
    var proto: String?
    var download: Bool?
    var announce: Bool?

    enum CodingKeys: String, CodingKey {
        case alias, version, deviceModel, deviceType, fingerprint, port, download, announce
        case proto = "protocol"
    }
}

struct LocalSendFile: Codable, Equatable, Sendable {
    var id: String
    var fileName: String
    var size: Int64
    var fileType: String
    /// For a text message: the text itself.
    var preview: String?

    init(id: String, fileName: String, size: Int64, fileType: String, preview: String? = nil) {
        self.id = id
        self.fileName = fileName
        self.size = size
        self.fileType = fileType
        self.preview = preview
    }

    // Apps differ in what they leave out; only the id and name are needed.
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(String.self, forKey: .id)
        fileName = try values.decode(String.self, forKey: .fileName)
        size = (try? values.decode(Int64.self, forKey: .size)) ?? 0
        fileType = (try? values.decode(String.self, forKey: .fileType)) ?? "application/octet-stream"
        preview = try? values.decode(String.self, forKey: .preview)
    }
}

/// The body of /prepare-upload.
struct LocalSendPrepare: Codable, Sendable {
    var info: LocalSendInfo
    var files: [String: LocalSendFile]
}

/// The answer to /prepare-upload: a token per file the receiver wants.
struct LocalSendSession: Codable, Sendable {
    var sessionId: String
    var files: [String: String]
}

/// Another device on the network that speaks LocalSend's protocol.
struct PeerDevice: Identifiable, Equatable, Sendable {
    let fingerprint: String
    var alias: String
    var model: String?
    var type: String?
    var ip: String
    var port: Int
    var https: Bool
    var lastSeen: Date

    var id: String { fingerprint }

    var symbol: String {
        switch type {
        case "mobile": return "iphone"
        case "desktop": return "desktopcomputer"
        case "web": return "globe"
        case "headless", "server": return "server.rack"
        default: return "laptopcomputer"
        }
    }

    /// "https://192.168.1.20:53317"
    var base: String {
        let host = ip.contains(":") ? "[\(ip)]" : ip
        return "\(https ? "https" : "http")://\(host):\(port)"
    }
}

enum LocalSendPath {
    static let register = "/api/localsend/v2/register"
    static let info = "/api/localsend/v2/info"
    static let prepareUpload = "/api/localsend/v2/prepare-upload"
    static let upload = "/api/localsend/v2/upload"
    static let cancel = "/api/localsend/v2/cancel"
}
