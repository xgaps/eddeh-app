import CryptoKit
import Foundation

/// The command line tools the downloader runs: yt-dlp, ffmpeg and ffprobe
/// (to merge video and audio and convert audio), and Deno (yt-dlp needs a
/// JavaScript runtime for YouTube since 2025.11).
///
/// Copies installed with Homebrew are used first. Anything missing can be
/// fetched into Eddeh's own folder with one click ("Get Tools"):
/// yt-dlp's standalone macOS build and Deno from their GitHub releases
/// (checked against the published SHA-256 sums), ffmpeg and ffprobe from
/// Martin Riedl's macOS builds. Eddeh's own yt-dlp updates itself once a day.
struct DownloadTools: Sendable {
    var ytdlp: URL?
    var ffmpeg: URL?
    var ffprobe: URL?
    /// Deno, or Node as a stand-in (yt-dlp accepts both).
    var jsRuntime: (name: String, url: URL)?

    var canDownload: Bool { ytdlp != nil }
    /// Without ffmpeg, yt-dlp can only fetch files that already hold video
    /// and audio together (360p on YouTube) and can't convert audio.
    var canMerge: Bool { ffmpeg != nil && ffprobe != nil }
    var isComplete: Bool { ytdlp != nil && canMerge && jsRuntime != nil }

    /// Where "Get Tools" puts its copies.
    static let folder: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Eddeh/Bin", isDirectory: true)
    }()

    private static let searchFolders = ["/opt/homebrew/bin", "/usr/local/bin"].map { URL(fileURLWithPath: $0) }

    static func find() -> DownloadTools {
        func locate(_ name: String, own: String? = nil) -> URL? {
            for dir in searchFolders {
                let url = dir.appendingPathComponent(name)
                if FileManager.default.isExecutableFile(atPath: url.path) { return url }
            }
            let mine = folder.appendingPathComponent(own ?? name)
            return FileManager.default.isExecutableFile(atPath: mine.path) ? mine : nil
        }
        var tools = DownloadTools()
        tools.ytdlp = locate("yt-dlp")
        tools.ffmpeg = locate("ffmpeg")
        tools.ffprobe = locate("ffprobe")
        if let deno = locate("deno") {
            tools.jsRuntime = ("deno", deno)
        } else if let node = locate("node") {
            tools.jsRuntime = ("node", node)
        }
        return tools
    }

    /// True when yt-dlp is Eddeh's own copy, which Eddeh keeps up to date.
    var ownsYtdlp: Bool { ytdlp?.deletingLastPathComponent().standardizedFileURL == Self.folder.standardizedFileURL }

    /// Arguments every yt-dlp run gets: where ffmpeg and the JS runtime are.
    var commonArguments: [String] {
        var args = ["--no-warnings", "--no-playlist", "--ignore-config"]
        if let ffmpeg { args += ["--ffmpeg-location", ffmpeg.deletingLastPathComponent().path] }
        if let js = jsRuntime { args += ["--js-runtimes", "\(js.name):\(js.url.path)"] }
        return args
    }

    /// A GUI app's PATH is only /usr/bin:/bin:/usr/sbin:/sbin; yt-dlp also
    /// looks for its helpers on PATH.
    var environment: [String: String] {
        var env = ProcessInfo.processInfo.environment
        let extra = ([Self.folder] + Self.searchFolders).map(\.path)
        env["PATH"] = (extra + [env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"]).joined(separator: ":")
        return env
    }

    // MARK: Getting the tools

    enum InstallError: LocalizedError {
        case download(String)
        case checksum(String)
        case unzip(String)

        var errorDescription: String? {
            switch self {
            case .download(let name): return "\(name) couldn't be downloaded. Check the connection and try again."
            case .checksum(let name): return "\(name) didn't match its published checksum, so it wasn't installed."
            case .unzip(let name): return "\(name) couldn't be unpacked."
            }
        }
    }

    private struct Item {
        let name: String
        let files: [String]
        let url: String
        /// Where the SHA-256 is published, and how to find it there.
        let sumURL: String?
        let sumKey: String?
        let zipped: Bool
        /// Rough size in MB, for the progress bar's weights.
        let weight: Double
    }

    private static var arm: Bool {
        #if arch(arm64)
        return true
        #else
        return false
        #endif
    }

    private static func items(for tools: DownloadTools) -> [Item] {
        var list: [Item] = []
        if tools.ytdlp == nil {
            list.append(Item(
                name: "yt-dlp", files: ["yt-dlp"],
                url: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/yt-dlp_macos",
                sumURL: "https://github.com/yt-dlp/yt-dlp/releases/latest/download/SHA2-256SUMS",
                sumKey: "yt-dlp_macos", zipped: false, weight: 37))
        }
        if tools.jsRuntime == nil {
            let file = arm ? "deno-aarch64-apple-darwin.zip" : "deno-x86_64-apple-darwin.zip"
            list.append(Item(
                name: "Deno", files: ["deno"],
                url: "https://github.com/denoland/deno/releases/latest/download/\(file)",
                sumURL: "https://github.com/denoland/deno/releases/latest/download/\(file).sha256sum",
                sumKey: nil, zipped: true, weight: 39))
        }
        if !tools.canMerge {
            let arch = arm ? "arm64" : "amd64"
            for program in ["ffmpeg", "ffprobe"] where (program == "ffmpeg" ? tools.ffmpeg : tools.ffprobe) == nil {
                list.append(Item(
                    name: program, files: [program],
                    url: "https://ffmpeg.martin-riedl.de/redirect/latest/macos/\(arch)/release/\(program).zip",
                    sumURL: nil, sumKey: nil, zipped: true, weight: 30))
            }
        }
        return list
    }

    /// The names of what "Get Tools" would fetch, for the panel's note.
    static func missingNames(_ tools: DownloadTools) -> [String] {
        items(for: tools).map(\.name)
    }

    /// Downloads whatever is missing into `folder`. `progress` gets the
    /// tool's name and 0...1 overall.
    static func install(missingFrom tools: DownloadTools,
                        progress: @escaping @MainActor (String, Double) -> Void) async throws {
        let list = items(for: tools)
        guard !list.isEmpty else { return }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let total = list.reduce(0) { $0 + $1.weight }
        var done = 0.0
        for item in list {
            let base = done
            await progress(item.name, base / total)
            let file = try await fetch(item.url, name: item.name) { fraction in
                Task { @MainActor in progress(item.name, (base + fraction * item.weight) / total) }
            }
            defer { try? FileManager.default.removeItem(at: file) }
            if let sumURL = item.sumURL {
                try await verify(file, sumURL: sumURL, key: item.sumKey, name: item.name)
            }
            if item.zipped {
                let unpacked = FileManager.default.temporaryDirectory
                    .appendingPathComponent("eddeh-unzip-\(UUID().uuidString)", isDirectory: true)
                defer { try? FileManager.default.removeItem(at: unpacked) }
                guard await ToolProcess.run(URL(fileURLWithPath: "/usr/bin/ditto"),
                                            ["-x", "-k", file.path, unpacked.path]).status == 0
                else { throw InstallError.unzip(item.name) }
                for name in item.files {
                    guard let found = findFile(named: name, in: unpacked) else { throw InstallError.unzip(item.name) }
                    try place(found, as: name)
                }
            } else {
                try place(file, as: item.files[0])
            }
            done += item.weight
        }
        await progress("", 1)
    }

    private static func findFile(named name: String, in folder: URL) -> URL? {
        let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)
        while let url = walker?.nextObject() as? URL {
            if url.lastPathComponent == name { return url }
        }
        return nil
    }

    private static func place(_ file: URL, as name: String) throws {
        let target = folder.appendingPathComponent(name)
        try? FileManager.default.removeItem(at: target)
        try FileManager.default.copyItem(at: file, to: target)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
        // Fetched by URLSession, so there's no quarantine flag; clear one
        // anyway in case the file came with it.
        removexattr(target.path, "com.apple.quarantine", 0)
    }

    private static func fetch(_ address: String, name: String,
                              progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        guard let url = URL(string: address) else { throw InstallError.download(name) }
        do {
            let (file, response) = try await URLSession.shared.download(from: url, delegate: ProgressDelegate(progress))
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw InstallError.download(name) }
            let kept = FileManager.default.temporaryDirectory.appendingPathComponent("eddeh-\(UUID().uuidString)")
            try FileManager.default.moveItem(at: file, to: kept)
            return kept
        } catch let error as InstallError {
            throw error
        } catch {
            throw InstallError.download(name)
        }
    }

    private static func verify(_ file: URL, sumURL: String, key: String?, name: String) async throws {
        guard let url = URL(string: sumURL),
              let reply = try? await URLSession.shared.data(from: url),
              (reply.1 as? HTTPURLResponse)?.statusCode == 200,
              let sums = String(data: reply.0, encoding: .utf8)
        else { throw InstallError.download(name) }
        // "<hash>  <file>" lines; a .sha256sum file holds just one.
        let expected = sums.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let parts = line.split(whereSeparator: \.isWhitespace).map(String.init)
            guard let hash = parts.first, hash.count == 64 else { return nil }
            if let key { return parts.last?.trimmingCharacters(in: CharacterSet(charactersIn: "*")) == key ? hash : nil }
            return hash
        }.first
        guard let expected, let contents = try? Data(contentsOf: file, options: .mappedIfSafe) else {
            throw InstallError.checksum(name)
        }
        let actual = SHA256.hash(data: contents).map { String(format: "%02x", $0) }.joined()
        guard actual == expected.lowercased() else { throw InstallError.checksum(name) }
    }

    /// Updates Eddeh's own yt-dlp at most once a day. Sites change often and
    /// an old yt-dlp is the usual reason a download fails.
    static func updateIfDue(_ tools: DownloadTools) async {
        guard tools.ownsYtdlp, let ytdlp = tools.ytdlp else { return }
        let key = "DownloadToolsUpdated"
        let last = UserDefaults.standard.double(forKey: key)
        guard Date().timeIntervalSince1970 - last > 86_400 else { return }
        UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: key)
        let result = await ToolProcess.run(ytdlp, ["-U"], environment: tools.environment)
        await DebugHooks.note("download: yt-dlp -U -> \(result.status) \(result.output.suffix(200))")
    }
}

private final class ProgressDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    let progress: @Sendable (Double) -> Void
    init(_ progress: @escaping @Sendable (Double) -> Void) { self.progress = progress }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        progress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {}
}
