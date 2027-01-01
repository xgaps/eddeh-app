import AppKit
import Combine
import UniformTypeIdentifiers

/// The Convert panel's state: the files dropped in, the one job running,
/// and what came of the last run. One file at a time, in order; the
/// originals are never changed (Tools/Convert, 2026-12-28).
@MainActor
final class FileConvert: ObservableObject {
    static let shared = FileConvert()

    @Published private(set) var files: [ConvertFile] = []
    /// The last run's results, in the files' order.
    @Published private(set) var results: [ConvertResult] = []
    /// Files on the clipboard (copied in Finder), offered while the list
    /// is empty.
    @Published private(set) var copiedFiles: [URL] = []
    /// "2 files aren't pictures or videos".
    @Published var note: String?

    struct Running: Equatable {
        var action: ConvertAction
        var name: String
        /// This file's place in the run, from 1.
        var index: Int
        var total: Int
        var progress: Double
    }
    @Published private(set) var running: Running?

    var hasPictures: Bool { files.contains { $0.kind == .picture } }
    var hasVideos: Bool { files.contains { $0.kind == .video } }
    var totalSize: Int64 { files.reduce(0) { $0 + $1.size } }

    /// Set by AppModel: whether the panel shows, so a run that ends with
    /// the panel closed says so in a confirmation.
    var isPanelVisible: () -> Bool = { false }
    /// Set by AppModel: opens the panel on Convert.
    var showPanel: () -> Void = {}

    private var task: Task<Void, Never>?

    // MARK: Files

    func panelOpened() {
        let found = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        copiedFiles = ((found as? [URL]) ?? []).filter { ConvertFile.kind(of: $0) != nil || $0.hasDirectoryPath }
    }

    func addCopiedFiles() {
        add(copiedFiles)
        copiedFiles = []
    }

    /// Adds pictures and videos; a folder gives the ones directly in it.
    /// Anything else is left out, and the note says how many.
    func add(_ urls: [URL]) {
        var known = Set(files.map { $0.url.standardizedFileURL.path })
        var added: [ConvertFile] = []
        var others = 0
        for url in Self.expand(urls) {
            let path = url.standardizedFileURL.path
            guard !known.contains(path) else { continue }
            guard let kind = ConvertFile.kind(of: url) else { others += 1; continue }
            known.insert(path)
            added.append(ConvertFile(url: url, kind: kind, size: ConvertFiles.size(of: url)))
        }
        files.append(contentsOf: added)
        note = others == 0 ? nil
            : others == 1 ? "1 file isn't a picture or a video, so it was left out."
            : "\(others) files aren't pictures or videos, so they were left out."
        if !added.isEmpty { results = [] }
        for file in added { describe(file) }
        DebugHooks.note("convert: added \(added.count), left out \(others), \(files.count) in the list")
    }

    func remove(_ file: ConvertFile) {
        files.removeAll { $0.id == file.id }
    }

    func clear() {
        guard running == nil else { return }
        files = []
        results = []
        note = nil
    }

    /// Folders give their own files (not their subfolders'), hidden ones
    /// left out, 500 at most.
    private static func expand(_ urls: [URL]) -> [URL] {
        var out: [URL] = []
        for url in urls {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else { continue }
            if isFolder.boolValue {
                let inside = (try? FileManager.default.contentsOfDirectory(
                    at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])) ?? []
                out += inside.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
                    .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            } else {
                out.append(url)
            }
            if out.count >= 500 { break }
        }
        return Array(out.prefix(500))
    }

    /// Reads a file's kind, size in pixels and length, off the main thread.
    private func describe(_ file: ConvertFile) {
        let url = file.url
        Task { [weak self] in
            var detail = ""
            var animated = false
            switch file.kind {
            case .picture:
                (detail, animated) = await Task.detached { PictureConvert.describe(url) }.value
            case .video:
                detail = await VideoConvert.describe(url)
            }
            guard let self, let index = self.files.firstIndex(where: { $0.id == file.id }) else { return }
            self.files[index].detail = detail
            self.files[index].isAnimated = animated
        }
    }

    // MARK: Running

    /// The files `action` works on.
    func targets(for action: ConvertAction) -> [ConvertFile] {
        files.filter { action.fits($0) }
    }

    /// Runs `action` on every file it fits, one after another.
    func run(_ action: ConvertAction) {
        guard running == nil else { return }
        let targets = self.targets(for: action)
        guard !targets.isEmpty else { return }
        results = []
        note = nil
        DebugHooks.note("convert: \(action) on \(targets.count) files")
        task = Task { [weak self] in
            for (offset, file) in targets.enumerated() {
                guard let self, !Task.isCancelled else { break }
                self.running = Running(action: action, name: file.name, index: offset + 1,
                                       total: targets.count, progress: 0)
                let result = await self.convert(file, action)
                self.results.append(result)
                DebugHooks.note("convert: \(file.name) → \(result.output?.lastPathComponent ?? "-"): \(result.summary)")
            }
            self?.finished(action)
        }
    }

    func cancel() {
        task?.cancel()
    }

    private func finished(_ action: ConvertAction) {
        running = nil
        task = nil
        let saved = results.filter(\.isSaved)
        guard !isPanelVisible() else { return }
        // The panel was closed meanwhile (or never opened): say it here.
        if let first = saved.first, saved.count == 1, let output = first.output {
            HUD.shared.show("Saved \(output.lastPathComponent) · click to show", symbol: "checkmark",
                            duration: 3, onClick: { NSWorkspace.shared.activateFileViewerSelecting([output]) })
        } else if !saved.isEmpty {
            HUD.shared.show("Saved \(saved.count) files · click to show", symbol: "checkmark",
                            duration: 3, onClick: { [weak self] in self?.showPanel() })
        } else if let first = results.first {
            HUD.shared.show(first.summary, symbol: "exclamationmark.circle", duration: 3,
                            onClick: { [weak self] in self?.showPanel() })
        }
    }

    private func setProgress(_ value: Double) {
        guard var current = running else { return }
        current.progress = min(max(value, 0), 1)
        running = current
    }

    /// One file. A result that isn't smaller than the original (when that
    /// was the point) is thrown away.
    private func convert(_ file: ConvertFile, _ action: ConvertAction) async -> ConvertResult {
        let folder = ConvertFiles.folder(for: file.url)
        let source = file.url
        let progress: @Sendable (Double) -> Void = { value in
            Task { @MainActor in FileConvert.shared.setProgress(value) }
        }
        do {
            let output: URL
            switch action {
            case .compress(let level):
                if file.kind == .picture {
                    output = try await Task.detached { try PictureConvert.compress(source, level: level, into: folder) }.value
                } else {
                    output = try await VideoConvert.compress(source, level: level, into: folder, progress: progress)
                }
                let bytes = ConvertFiles.size(of: output)
                if bytes >= Int64(Double(file.size) * 0.97) {
                    try? FileManager.default.removeItem(at: output)
                    return ConvertResult(sourceName: file.name, output: nil,
                                         outcome: .skipped("Already small: \(level.title) wouldn't save anything"))
                }
                return ConvertResult(sourceName: file.name, output: output, outcome: .saved(bytes: bytes, before: file.size))

            case .picture(let format):
                if PictureFormat(type: file.type) == format {
                    return ConvertResult(sourceName: file.name, output: nil, outcome: .skipped("Already a \(format.title)"))
                }
                output = try await Task.detached { try PictureConvert.convert(source, to: format, into: folder) }.value

            case .video(let format):
                if format != .sound, let type = file.type, type.conforms(to: format == .mp4 ? .mpeg4Movie : .quickTimeMovie) {
                    return ConvertResult(sourceName: file.name, output: nil, outcome: .skipped("Already a \(format.title)"))
                }
                output = try await VideoConvert.convert(source, to: format, into: folder, progress: progress)

            case .gif(let size):
                output = try await VideoConvert.gif(source, size: size, into: folder, progress: progress)
            }
            return ConvertResult(sourceName: file.name, output: output,
                                 outcome: .saved(bytes: ConvertFiles.size(of: output), before: file.size))
        } catch is CancellationError {
            return ConvertResult(sourceName: file.name, output: nil, outcome: .skipped("Stopped"))
        } catch let error as ConvertError {
            return ConvertResult(sourceName: file.name, output: nil, outcome: .failed(error.message))
        } catch {
            return ConvertResult(sourceName: file.name, output: nil, outcome: .failed(error.localizedDescription))
        }
    }

    // MARK: Results

    var savedOutputs: [URL] { results.compactMap { $0.isSaved ? $0.output : nil } }

    /// The file itself on the clipboard, so pasting in Mail, Messages or
    /// Slack attaches it. A picture or GIF under 20 MB also goes as its
    /// data, for apps that only take pictures.
    func copy(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        var items: [NSPasteboardItem] = []
        for url in urls {
            let item = NSPasteboardItem()
            item.setString(url.absoluteString, forType: .fileURL)
            if urls.count == 1, let type = UTType(filenameExtension: url.pathExtension.lowercased()),
               type.conforms(to: .image), ConvertFiles.size(of: url) < 20_000_000,
               let data = try? Data(contentsOf: url) {
                item.setData(data, forType: NSPasteboard.PasteboardType(type.identifier))
            }
            items.append(item)
        }
        pasteboard.writeObjects(items)
        HUD.shared.show(urls.count == 1 ? "Copied \(urls[0].lastPathComponent)" : "Copied \(urls.count) files",
                        symbol: "doc.on.doc")
    }

    func reveal(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    // MARK: Debug hooks

    /// convert add <path> | convert clear | convert run <action> | convert
    /// cancel | convert state <json path>. Actions: smaller, small,
    /// smallest, jpeg, png, heic, tiff, webp, mp4, mov, sound, gif-small,
    /// gif-medium, gif-large.
    func debugCommand(_ verb: String, _ rest: String) {
        switch verb {
        case "add": add([URL(fileURLWithPath: rest)])
        case "clear": clear()
        case "cancel": cancel()
        case "run":
            let actions: [String: ConvertAction] = [
                "smaller": .compress(.smaller), "small": .compress(.small), "smallest": .compress(.smallest),
                "jpeg": .picture(.jpeg), "png": .picture(.png), "heic": .picture(.heic), "tiff": .picture(.tiff),
                "webp": .picture(.webp), "mp4": .video(.mp4), "mov": .video(.mov), "sound": .video(.sound),
                "gif-small": .gif(.small), "gif-medium": .gif(.medium), "gif-large": .gif(.large), "gif": .gif(.medium),
            ]
            if let action = actions[rest] { run(action) } else { DebugHooks.note("convert: no action \(rest)") }
        case "state":
            let info: [String: Any] = [
                "files": files.map { ["name": $0.name, "size": $0.size, "detail": $0.detail,
                                      "kind": $0.kind == .picture ? "picture" : "video", "animated": $0.isAnimated] as [String: Any] },
                "results": results.map { ["source": $0.sourceName, "output": $0.output?.path ?? "",
                                          "summary": $0.summary, "saved": $0.isSaved] as [String: Any] },
                "running": running.map { ["name": $0.name, "index": $0.index, "total": $0.total,
                                          "progress": $0.progress] as [String: Any] } ?? [:],
                "writable": PictureFormat.writable.map(\.title),
                "note": note ?? "",
            ]
            if let data = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted, .sortedKeys]) {
                try? data.write(to: URL(fileURLWithPath: rest.isEmpty ? "/tmp/eddeh-convert.json" : rest))
            }
        default: break
        }
    }
}
