import Foundation

/// What to get from a link.
enum DownloadKind: String, CaseIterable, Identifiable {
    case video, audio, transcript
    var id: String { rawValue }

    var title: String {
        switch self {
        case .video: return "Video"
        case .audio: return "Audio"
        case .transcript: return "Transcript"
        }
    }

    var buttonTitle: String {
        switch self {
        case .video: return "Download Video"
        case .audio: return "Download Audio"
        case .transcript: return "Get Transcript"
        }
    }
}

enum AudioFormat: String, CaseIterable, Identifiable {
    case m4a, mp3
    var id: String { rawValue }
    var title: String { rawValue.uppercased() }
}

/// What yt-dlp says about a link (`yt-dlp -J`).
struct VideoInfo: Sendable {
    let url: String
    let title: String
    let uploader: String?
    let duration: Double?
    let thumbnail: URL?
    /// Video heights on offer, tallest first.
    let heights: [Int]
    /// The spoken language, when the site says (YouTube does).
    let language: String?
    /// Subtitle languages people wrote, and automatic captions.
    let subtitles: [String]
    let captions: [String]

    var durationText: String? {
        guard let duration, duration > 0 else { return nil }
        let seconds = Int(duration.rounded())
        let (h, m, s) = (seconds / 3600, seconds / 60 % 60, seconds % 60)
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    init?(json data: Data, url: String) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        // A playlist link with --no-playlist still gives the one video; a
        // bare playlist gives entries: take the first.
        let info = (object["entries"] as? [[String: Any]])?.first ?? object
        self.url = (info["webpage_url"] as? String) ?? url
        title = (info["title"] as? String) ?? (info["id"] as? String) ?? "Untitled"
        uploader = (info["uploader"] as? String) ?? (info["channel"] as? String)
        duration = info["duration"] as? Double
        thumbnail = (info["thumbnail"] as? String).flatMap(URL.init(string:))
        let formats = info["formats"] as? [[String: Any]] ?? []
        let heights = formats.compactMap { format -> Int? in
            guard (format["vcodec"] as? String) != "none", let height = format["height"] as? Int, height > 0
            else { return nil }
            return height
        }
        self.heights = Array(Set(heights)).sorted(by: >)
        language = info["language"] as? String
        let written = (info["subtitles"] as? [String: Any]) ?? [:]
        subtitles = written.keys.filter { $0 != "live_chat" }
        captions = Array(((info["automatic_captions"] as? [String: Any]) ?? [:]).keys)
    }

    /// The subtitle track for a transcript: one people wrote in the video's
    /// language (or English), else the automatic captions of the spoken
    /// language. YouTube's automatic captions come translated into every
    /// language; "-orig" marks the untranslated one.
    var transcriptTrack: (language: String, automatic: Bool)? {
        let spoken = language.map { $0.split(separator: "-").first.map(String.init) ?? $0 }
        func pick(_ list: [String], _ wanted: [String]) -> String? {
            for want in wanted {
                if let hit = list.first(where: { $0 == want }) { return hit }
            }
            for want in wanted where !want.hasSuffix("-orig") {
                if let hit = list.sorted().first(where: { $0.hasPrefix(want + "-") }) { return hit }
            }
            return nil
        }
        let manualWanted = [spoken, "en"].compactMap { $0 }
        if let lang = pick(subtitles, manualWanted) ?? (spoken == nil ? subtitles.sorted().first : nil) {
            return (lang, false)
        }
        let original = captions.first { $0.hasSuffix("-orig") }
        let autoWanted = (spoken.map { ["\($0)-orig", $0] } ?? []) + [original, "en-orig", "en"].compactMap { $0 }
        if let lang = pick(captions, autoWanted) { return (lang, true) }
        if let lang = subtitles.sorted().first { return (lang, false) }
        return nil
    }
}

/// One yt-dlp progress line, as printed by our --progress-template.
struct DownloadProgress: Sendable {
    var fraction: Double?
    var downloaded: Double
    var total: Double?
    var speed: Double?
    var isAudioPart: Bool
    var finished: Bool
}

enum DownloadError: LocalizedError {
    case noTools
    case tool(String)
    case noTranscript
    case cancelled

    var errorDescription: String? {
        switch self {
        case .noTools: return "Get the download tools first."
        case .tool(let message): return message
        case .noTranscript: return "This video has no captions."
        case .cancelled: return "Cancelled."
        }
    }
}

/// Runs yt-dlp for the Download panel.
struct VideoDownloader: Sendable {
    let tools: DownloadTools

    static let marker = "EDDEH|"

    func info(for url: String) async throws -> VideoInfo {
        guard let ytdlp = tools.ytdlp else { throw DownloadError.noTools }
        let result = await ToolProcess.run(ytdlp, tools.commonArguments + ["-J", "--", url],
                                           environment: tools.environment)
        try Task.checkCancellation()
        guard result.status == 0, let info = VideoInfo(json: Data(result.output.utf8), url: url) else {
            throw DownloadError.tool(Self.message(from: result.errors))
        }
        return info
    }

    /// Downloads into `folder`. Returns the saved file.
    func download(_ url: String, kind: DownloadKind, height: Int, audio: AudioFormat, to folder: URL,
                  progress: @escaping @Sendable (DownloadProgress) -> Void,
                  stage: @escaping @Sendable (String) -> Void) async throws -> URL {
        guard let ytdlp = tools.ytdlp else { throw DownloadError.noTools }
        var args = tools.commonArguments
        // --print implies --quiet, which hides the [Merger] and
        // [ExtractAudio] lines the stages come from; --no-quiet keeps them.
        args += ["--newline", "--progress", "--no-simulate", "--no-quiet", "--no-overwrites", "--no-mtime",
                 "--progress-template",
                 "download:\(Self.marker)%(progress.status)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s"
                    + "|%(progress.total_bytes_estimate)s|%(progress.speed)s|%(info.vcodec)s",
                 "--print", "before_dl:\(Self.marker)FORMAT|%(format_id)s",
                 "--print", "after_move:\(Self.marker)FILE|%(filepath)s",
                 "-P", folder.path, "-o", "%(title).150B.%(ext)s"]
        args += formatArguments(kind: kind, height: height, audio: audio)
        args += ["--", url]

        let state = ParseState()
        let result = await ToolProcess.run(ytdlp, args, environment: tools.environment) { line in
            guard let range = line.range(of: Self.marker) else {
                // Steps after the download ([Merger], [ExtractAudio]).
                if line.hasPrefix("[Merger]") || line.hasPrefix("[VideoRemuxer]") { stage("Joining video and audio") }
                if line.hasPrefix("[ExtractAudio]") { stage("Converting audio") }
                return
            }
            let fields = line[range.upperBound...].split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            switch fields.first ?? "" {
            case "FORMAT":
                state.parts = max(1, (fields.dropFirst().first ?? "").split(separator: "+").count)
            case "FILE":
                state.file = fields.dropFirst().joined(separator: "|")
            case "downloading", "finished":
                guard fields.count >= 6 else { return }
                let number = { (s: String) -> Double? in Double(s) }
                let total = number(fields[2]) ?? number(fields[3])
                let downloaded = number(fields[1]) ?? 0
                let audioPart = fields[5] == "none"
                let finished = fields[0] == "finished"
                var fraction = total.map { $0 > 0 ? min(1, downloaded / $0) : 0 }
                // Video then audio: the video is most of the bytes.
                if state.parts > 1, let f = fraction { fraction = audioPart ? 0.9 + 0.1 * f : 0.9 * f }
                if finished && (state.parts == 1 || audioPart) { stage("Finishing") }
                progress(DownloadProgress(fraction: fraction, downloaded: downloaded, total: total,
                                          speed: number(fields[4]), isAudioPart: audioPart, finished: finished))
            default:
                break
            }
        }
        if Task.isCancelled { throw DownloadError.cancelled }
        guard result.status == 0, let path = state.file else {
            throw DownloadError.tool(Self.message(from: result.errors))
        }
        return URL(fileURLWithPath: path)
    }

    /// yt-dlp's -f and -S for each choice. With ffmpeg: the best video up
    /// to the height, H.264 and AAC preferred among equals so QuickTime
    /// plays it, joined into an MP4. Without ffmpeg only single files work.
    private func formatArguments(kind: DownloadKind, height: Int, audio: AudioFormat) -> [String] {
        switch kind {
        case .video:
            guard tools.canMerge else {
                return ["-f", height > 0 ? "b[height<=\(height)]/b" : "b"]
            }
            let res = height > 0 ? "res:\(height)" : "res"
            return ["-f", "bv*+ba/b", "-S", "\(res),fps,vcodec:h264,acodec:aac", "--merge-output-format", "mp4",
                    "--embed-metadata"]
        case .audio:
            guard tools.canMerge else { return ["-f", "ba[ext=m4a]/ba/b"] }
            return ["-f", "ba[ext=m4a]/ba/b", "-x", "--audio-format", audio.rawValue, "--audio-quality", "0",
                    "--embed-metadata"]
        case .transcript:
            return []
        }
    }

    /// Fetches the captions file into a new temporary folder.
    func captions(for info: VideoInfo) async throws -> URL {
        guard let ytdlp = tools.ytdlp else { throw DownloadError.noTools }
        guard let track = info.transcriptTrack else { throw DownloadError.noTranscript }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("eddeh-subs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let args = tools.commonArguments + [
            "--skip-download", track.automatic ? "--write-auto-subs" : "--write-subs",
            "--sub-langs", track.language, "--sub-format", "vtt/srt/best",
            "-P", folder.path, "-o", "subs.%(ext)s", "--", info.url,
        ]
        let result = await ToolProcess.run(ytdlp, args, environment: tools.environment)
        if Task.isCancelled { throw DownloadError.cancelled }
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        guard let file = files.first(where: { ["vtt", "srt"].contains($0.pathExtension.lowercased()) }) else {
            throw result.status == 0 ? DownloadError.noTranscript : DownloadError.tool(Self.message(from: result.errors))
        }
        return file
    }

    /// The audio alone, into a temporary folder, for on-device transcription.
    func audioForTranscription(_ info: VideoInfo,
                               progress: @escaping @Sendable (DownloadProgress) -> Void) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("eddeh-audio-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return try await download(info.url, kind: .audio, height: 0, audio: .m4a, to: folder,
                                  progress: progress, stage: { _ in })
    }

    /// The useful part of yt-dlp's error output: its last ERROR line,
    /// without the prefixes, in plain words for common cases.
    static func message(from errors: String) -> String {
        let lines = errors.split(whereSeparator: \.isNewline).map(String.init)
        guard var line = lines.last(where: { $0.hasPrefix("ERROR:") }) ?? lines.last else {
            return "The download didn't work."
        }
        line = line.replacingOccurrences(of: "ERROR: ", with: "")
        // "[youtube] abc123: Video unavailable" → "Video unavailable"
        if line.hasPrefix("["), let colon = line.range(of: ": ") { line = String(line[colon.upperBound...]) }
        let lower = line.lowercased()
        if lower.contains("unsupported url") { return "Eddeh can't download from this link." }
        if lower.contains("sign in to confirm your age") { return "This video needs a signed-in account (age check)." }
        if lower.contains("sign in to confirm") { return "The site asked to sign in. Try again in a while." }
        if lower.contains("private video") { return "This video is private." }
        if lower.contains("is not a valid url") { return "That isn't a link." }
        if lower.contains("unable to download webpage") || lower.contains("nodename nor servname") {
            return "The site couldn't be reached."
        }
        if let cut = line.range(of: "; please report this issue") { line = String(line[..<cut.lowerBound]) }
        return line.count > 160 ? String(line.prefix(157)) + "…" : line
    }
}

private final class ParseState: @unchecked Sendable {
    var parts = 1
    var file: String?
}
