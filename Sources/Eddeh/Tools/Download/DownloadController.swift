import AppKit

/// The Download panel's state. A download keeps going when the popover
/// closes and ends with the HUD, like web page capture.
@MainActor
final class DownloadController: ObservableObject {
    @Published var address = "" {
        didSet { if address != oldValue { lookUpSoon() } }
    }
    @Published var kind: DownloadKind {
        didSet { UserDefaults.standard.set(kind.rawValue, forKey: "DownloadKind") }
    }
    /// 0 is the best there is.
    @Published var height: Int {
        didSet { UserDefaults.standard.set(height, forKey: "DownloadHeight") }
    }
    @Published var audioFormat: AudioFormat {
        didSet { UserDefaults.standard.set(audioFormat.rawValue, forKey: "DownloadAudioFormat") }
    }

    @Published private(set) var tools = DownloadTools.find()
    /// Getting the tools: nil when not, else 0...1.
    @Published private(set) var installProgress: Double?
    @Published private(set) var installName = ""

    @Published private(set) var info: VideoInfo?
    @Published private(set) var lookingUp = false

    /// Nil when idle, else 0...1 (or -1 while the amount isn't known).
    @Published private(set) var progress: Double?
    @Published private(set) var stage = ""
    @Published private(set) var detail = ""
    /// The last result or error.
    @Published private(set) var status: String?
    @Published private(set) var failed = false
    @Published private(set) var lastFile: URL?

    private var lookup: Task<Void, Never>?
    private var job: Task<Void, Never>?

    static let standardHeights = [2160, 1440, 1080, 720, 480, 360]

    init() {
        kind = DownloadKind(rawValue: UserDefaults.standard.string(forKey: "DownloadKind") ?? "") ?? .video
        height = UserDefaults.standard.object(forKey: "DownloadHeight") as? Int ?? 1080
        audioFormat = AudioFormat(rawValue: UserDefaults.standard.string(forKey: "DownloadAudioFormat") ?? "") ?? .m4a
    }

    var isBusy: Bool { progress != nil }
    var folder: URL { FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask)[0] }

    /// Heights for the Quality menu: what the video has, else the usual ones.
    var heightChoices: [Int] {
        guard let info, !info.heights.isEmpty else { return Self.standardHeights }
        let top = info.heights[0]
        let list = Self.standardHeights.filter { $0 <= top && info.heights.contains($0) }
        return list.isEmpty ? [top] : list
    }

    static func heightTitle(_ height: Int) -> String {
        switch height {
        case 0: return "Best"
        case 2160: return "4K"
        default: return "\(height)p"
        }
    }

    // MARK: Panel

    /// When the panel opens: look for the tools again (they may have been
    /// installed meanwhile), and take a link from the clipboard.
    func panelOpened() {
        tools = DownloadTools.find()
        let tools = tools
        Task.detached(priority: .utility) { await DownloadTools.updateIfDue(tools) }
        guard !isBusy, let text = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            text.count < 2000, !text.contains(" "), !text.contains("\n"),
            let url = URL(string: text), ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
            url.host != nil
        else { return }
        if address != text { address = text }
    }

    private var normalizedAddress: String? {
        var text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.lowercased().hasPrefix("http") { text = "https://" + text }
        guard let url = URL(string: text), let host = url.host, host.contains(".") else { return nil }
        return text
    }

    /// Looks up the title, length and qualities shortly after typing stops.
    private func lookUpSoon() {
        lookup?.cancel()
        info = nil
        lookingUp = false
        if !isBusy { status = nil; failed = false }
        guard tools.canDownload, let url = normalizedAddress else { return }
        lookup = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 500_000_000)
            guard !Task.isCancelled else { return }
            lookingUp = true
            defer { if !Task.isCancelled { lookingUp = false } }
            do {
                let found = try await VideoDownloader(tools: tools).info(for: url)
                guard !Task.isCancelled else { return }
                info = found
                DebugHooks.note("download info: \(found.title) heights=\(found.heights.prefix(8)) "
                    + "lang=\(found.language ?? "-") subs=\(found.subtitles.count) captions=\(found.captions.count)")
            } catch {
                guard !Task.isCancelled, !isBusy else { return }
                status = error.localizedDescription
                failed = true
                DebugHooks.note("download info failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Getting the tools

    func installTools() {
        guard installProgress == nil else { return }
        installProgress = 0
        status = nil
        failed = false
        let missing = tools
        Task { @MainActor in
            defer { installProgress = nil }
            do {
                try await DownloadTools.install(missingFrom: missing) { [weak self] name, value in
                    self?.installName = name
                    self?.installProgress = value
                }
                tools = DownloadTools.find()
                UserDefaults.standard.set(Date().timeIntervalSince1970, forKey: "DownloadToolsUpdated")
                DebugHooks.note("download tools: yt-dlp=\(tools.ytdlp?.path ?? "-") ffmpeg=\(tools.ffmpeg?.path ?? "-") "
                    + "js=\(tools.jsRuntime?.url.path ?? "-")")
                lookUpSoon()
            } catch {
                tools = DownloadTools.find()
                status = error.localizedDescription
                failed = true
                DebugHooks.note("download tools failed: \(error.localizedDescription)")
            }
        }
    }

    // MARK: Downloading

    func start() {
        guard !isBusy, tools.canDownload else { return }
        guard let url = normalizedAddress else {
            status = "Paste a link to a video."
            failed = true
            return
        }
        status = nil
        failed = false
        progress = -1
        stage = kind == .transcript ? "Looking for captions" : "Starting"
        detail = ""
        let kind = kind, height = height, audio = audioFormat, folder = folder
        let downloader = VideoDownloader(tools: tools)
        // The lookup is cleared whenever the address changes, so it's this link's.
        let known = info
        job = Task { @MainActor in
            defer { progress = nil; job = nil }
            do {
                switch kind {
                case .video, .audio:
                    let file = try await downloader.download(
                        url, kind: kind, height: height, audio: audio, to: folder,
                        progress: { [weak self] value in Task { @MainActor in self?.show(value, kind: kind) } },
                        stage: { [weak self] text in Task { @MainActor in self?.stage = text } })
                    finished(file, message: kind == .video ? "Video saved to Downloads" : "Audio saved to Downloads")
                case .transcript:
                    let info: VideoInfo
                    if let known { info = known } else { info = try await downloader.info(for: url) }
                    try await transcribe(info, downloader: downloader, folder: folder)
                }
            } catch DownloadError.cancelled {
                status = nil
            } catch is CancellationError {
                status = nil
            } catch {
                status = error.localizedDescription
                failed = true
                HUD.shared.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill", duration: 3.5)
                DebugHooks.note("download failed: \(url) \(kind.rawValue): \(error.localizedDescription)")
            }
        }
    }

    func cancel() {
        job?.cancel()
    }

    private func show(_ value: DownloadProgress, kind: DownloadKind) {
        guard isBusy, !value.finished || value.fraction != nil else { return }
        progress = value.fraction ?? -1
        if !value.finished {
            stage = kind == .audio || value.isAudioPart ? "Downloading audio" : "Downloading video"
        }
        let format = { (bytes: Double) in ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }
        var parts: [String] = []
        if let total = value.total {
            // "32.7 of 150.5 MB": the unit once when both share it.
            var done = format(value.downloaded)
            let whole = format(total)
            if let unit = whole.split(separator: " ").last, done.hasSuffix(" " + unit) {
                done = String(done.dropLast(unit.count + 1))
            }
            parts.append("\(done) of \(whole)")
        }
        if let speed = value.speed, speed > 0 { parts.append("\(format(speed))/s") }
        detail = parts.joined(separator: " · ")
    }

    private func finished(_ file: URL, message: String) {
        lastFile = file
        let bytes = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        status = file.lastPathComponent + " · " + ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        HUD.shared.show(message, symbol: "arrow.down.circle.fill", duration: 2.2)
        DebugHooks.note("download: \(file.path) \(bytes) bytes")
    }

    /// Captions when the site has them; otherwise the audio, transcribed on
    /// this Mac. Saved as a .txt in Downloads and copied.
    private func transcribe(_ info: VideoInfo, downloader: VideoDownloader, folder: URL) async throws {
        var body: String
        var note: String?
        if info.transcriptTrack != nil {
            stage = "Getting captions"
            let file = try await downloader.captions(for: info)
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            let raw = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
            body = Transcript.text(fromCaptions: raw)
            DebugHooks.note("download captions: \(info.transcriptTrack.map { "\($0.language) auto=\($0.automatic)" } ?? "") "
                + "\(raw.count) -> \(body.count) chars")
        } else {
            body = ""
        }
        if body.isEmpty {
            stage = "No captions. Downloading the audio"
            let audio = try await downloader.audioForTranscription(info) { [weak self] value in
                Task { @MainActor in
                    guard let self, self.isBusy, let f = value.fraction else { return }
                    self.progress = f * 0.3
                }
            }
            defer { try? FileManager.default.removeItem(at: audio.deletingLastPathComponent()) }
            stage = "Transcribing on this Mac"
            detail = ""
            progress = 0.3
            body = try await SpeechTranscriber.transcribe(audio, language: info.language, duration: info.duration) {
                [weak self] value in
                Task { @MainActor in if self?.isBusy == true { self?.progress = 0.3 + 0.7 * value } }
            }
            note = "Transcribed on this Mac, without captions."
            guard !body.isEmpty else { throw DownloadError.noTranscript }
        }
        let name = Self.fileName(info.title) + ".txt"
        let file = Self.unusedURL(folder.appendingPathComponent(name))
        try Transcript.document(title: info.title, url: info.url, body: body, note: note)
            .write(to: file, atomically: true, encoding: .utf8)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(body, forType: .string)
        lastFile = file
        let words = body.split(whereSeparator: \.isWhitespace).count
        status = "\(file.lastPathComponent) · \(words.formatted()) words"
        HUD.shared.show("Transcript copied and saved to Downloads", symbol: "text.quote", duration: 2.2)
        DebugHooks.note("download transcript: \(file.path) \(words) words")
    }

    static func fileName(_ title: String) -> String {
        let bad = CharacterSet(charactersIn: "/:\\?%*|\"<>").union(.newlines).union(.controlCharacters)
        let cleaned = title.components(separatedBy: bad).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: ".")))
        return cleaned.isEmpty ? "Transcript" : String(cleaned.prefix(150))
    }

    static func unusedURL(_ url: URL) -> URL {
        var candidate = url
        var number = 2
        let base = url.deletingPathExtension().lastPathComponent
        while FileManager.default.fileExists(atPath: candidate.path) {
            candidate = url.deletingLastPathComponent()
                .appendingPathComponent("\(base) \(number)").appendingPathExtension(url.pathExtension)
            number += 1
        }
        return candidate
    }

    func revealLast() {
        if let lastFile, FileManager.default.fileExists(atPath: lastFile.path) {
            NSWorkspace.shared.activateFileViewerSelecting([lastFile])
        } else {
            NSWorkspace.shared.open(folder)
        }
    }
}
