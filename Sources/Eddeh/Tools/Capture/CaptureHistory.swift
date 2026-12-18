import Foundation
import ImageIO

/// Recent captures, kept as PNG files plus a small JSON index in
/// ~/Library/Application Support/Eddeh/Captures. Shots older than
/// `keepDays` are deleted at launch and after each new capture.
@MainActor
final class CaptureHistory: ObservableObject {
    static let keepDays = 30

    @Published private(set) var shots: [Shot] = []
    let folder: URL

    private var indexURL: URL { folder.appendingPathComponent("history.json") }
    private let fileManager = FileManager.default

    init(folder: URL? = nil) {
        if let folder {
            self.folder = folder
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            self.folder = support.appendingPathComponent("Eddeh/Captures", isDirectory: true)
        }
        try? fileManager.createDirectory(at: self.folder, withIntermediateDirectories: true)
        load()
        prune()
    }

    func url(for shot: Shot) -> URL {
        folder.appendingPathComponent(shot.fileName)
    }

    /// "Capture 2026-12-03 at 05.12.33.png", like macOS names its
    /// screenshots; "Recording 2026-12-17 at 03.10.02.mp4" for a recording.
    func makeFileURL(date: Date = Date(), prefix: String = "Capture", ext: String = "png") -> URL {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
        let base = "\(prefix) \(formatter.string(from: date))"
        var name = "\(base).\(ext)"
        var n = 2
        while fileManager.fileExists(atPath: folder.appendingPathComponent(name).path) {
            name = "\(base) (\(n)).\(ext)"
            n += 1
        }
        return folder.appendingPathComponent(name)
    }

    func add(fileURL: URL, kind: CaptureKind, source: String? = nil) -> Shot? {
        guard let size = Self.pixelSize(of: fileURL) else { return nil }
        let shot = Shot(
            id: UUID(), kind: kind, createdAt: Date(),
            width: size.width, height: size.height, fileName: fileURL.lastPathComponent,
            source: source)
        shots.insert(shot, at: 0)
        prune()
        save()
        return shot
    }

    /// A finished screen recording (ScreenRecorder): its size and length
    /// come from the recorder, since ImageIO can't read a movie.
    func addRecording(fileURL: URL, width: Int, height: Int, duration: Double) -> Shot {
        let shot = Shot(
            id: UUID(), kind: .recording, createdAt: Date(),
            width: width, height: height, fileName: fileURL.lastPathComponent,
            duration: duration)
        shots.insert(shot, at: 0)
        prune()
        save()
        return shot
    }

    func setLink(_ link: ShareLink, for id: UUID) {
        guard let index = shots.firstIndex(where: { $0.id == id }) else { return }
        shots[index].link = link
        save()
    }

    func delete(_ shot: Shot) {
        try? fileManager.removeItem(at: url(for: shot))
        shots.removeAll { $0.id == shot.id }
        save()
    }

    func prune(now: Date = Date()) {
        let cutoff = now.addingTimeInterval(-Double(Self.keepDays) * 86_400)
        let old = shots.filter { $0.createdAt < cutoff }
        guard !old.isEmpty else { return }
        old.forEach { try? fileManager.removeItem(at: url(for: $0)) }
        shots.removeAll { $0.createdAt < cutoff }
        save()
    }

    private func load() {
        guard let data = try? Data(contentsOf: indexURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let saved = try? decoder.decode([Shot].self, from: data) else { return }
        // Drop entries whose file was deleted in Finder.
        shots = saved.filter { fileManager.fileExists(atPath: url(for: $0).path) }
        if shots.count != saved.count { save() }
    }

    private func save() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        guard let data = try? encoder.encode(shots) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private static func pixelSize(of url: URL) -> (width: Int, height: Int)? {
        guard
            let source = CGImageSourceCreateWithURL(url as CFURL, nil),
            let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
            let width = props[kCGImagePropertyPixelWidth] as? Int,
            let height = props[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        return (width, height)
    }
}
