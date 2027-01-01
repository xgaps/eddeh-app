import AppKit
import AVFoundation
import ImageIO
import UniformTypeIdentifiers

/// What the Convert panel can do with a file. Pictures and videos only:
/// the original is never changed, the result is a new file beside it.
enum ConvertAction: Hashable {
    /// Pictures and videos: a smaller file in the same kind of format.
    case compress(CompressLevel)
    /// Pictures: the same picture in another format.
    case picture(PictureFormat)
    /// Videos: another container, or only the sound.
    case video(VideoFormat)
    /// Videos: a looping GIF.
    case gif(GIFSize)

    /// "Making smaller", "Making a GIF": the progress line.
    var doing: String {
        switch self {
        case .compress: return "Making smaller"
        case .picture(let format): return "Saving as \(format.title)"
        case .video(.sound): return "Taking the sound out"
        case .video(let format): return "Saving as \(format.title)"
        case .gif: return "Making a GIF"
        }
    }

    func fits(_ file: ConvertFile) -> Bool {
        switch self {
        case .compress: return true
        case .picture: return file.kind == .picture
        case .video, .gif: return file.kind == .video
        }
    }
}

/// How much smaller. The same three words for pictures and videos; what
/// each does is in `pictureQuality`, `pictureMaxSide` and `videoPreset`.
enum CompressLevel: String, CaseIterable, Hashable {
    case smaller, small, smallest

    var title: String {
        switch self {
        case .smaller: return "Smaller"
        case .small: return "Small"
        case .smallest: return "Smallest"
        }
    }

    /// JPEG and HEIC quality, 0 to 1.
    var pictureQuality: Double {
        switch self {
        case .smaller: return 0.8
        case .small: return 0.7
        case .smallest: return 0.55
        }
    }

    /// The longest side in pixels at most; nil keeps the size.
    var pictureMaxSide: Int? {
        switch self {
        case .smaller: return nil
        case .small: return 2560
        case .smallest: return 1600
        }
    }

    /// AVFoundation's presets. Smaller keeps up to 1080p as HEVC (about
    /// half of H.264 at the same look; plays on Apple devices and recent
    /// PCs); Small and Smallest are H.264, which plays everywhere.
    var videoPreset: String {
        switch self {
        case .smaller: return AVAssetExportPresetHEVC1920x1080
        case .small: return AVAssetExportPreset1280x720
        case .smallest: return AVAssetExportPreset960x540
        }
    }

    var tip: String {
        switch self {
        case .smaller:
            return "Pictures keep their size at a little less quality. Videos up to 1080p, as HEVC."
        case .small:
            return "Pictures up to 2560 pixels wide. Videos up to 720p, as H.264, which plays everywhere."
        case .smallest:
            return "Pictures up to 1600 pixels wide. Videos up to 540p, for a chat or an email."
        }
    }
}

enum PictureFormat: String, CaseIterable, Hashable {
    case jpeg, png, heic, tiff, webp

    var title: String {
        switch self {
        case .jpeg: return "JPEG"
        case .png: return "PNG"
        case .heic: return "HEIC"
        case .tiff: return "TIFF"
        case .webp: return "WebP"
        }
    }

    var type: UTType {
        switch self {
        case .jpeg: return .jpeg
        case .png: return .png
        case .heic: return .heic
        case .tiff: return .tiff
        case .webp: return .webP
        }
    }

    var fileExtension: String {
        switch self {
        case .jpeg: return "jpg"
        case .png: return "png"
        case .heic: return "heic"
        case .tiff: return "tiff"
        case .webp: return "webp"
        }
    }

    var isLossy: Bool { self == .jpeg || self == .heic || self == .webp }
    var keepsTransparency: Bool { self != .jpeg }

    var tip: String {
        switch self {
        case .jpeg: return "Opens everywhere. See-through parts become white."
        case .png: return "No loss, keeps see-through parts. Larger for photos."
        case .heic: return "About half of JPEG at the same look. Apple devices and recent PCs."
        case .tiff: return "No loss, for print and editing apps. Large."
        case .webp: return "Small, for the web."
        }
    }

    /// The formats this Mac's ImageIO can write: WebP only on a macOS that
    /// has its encoder, HEIC on Macs with the hardware for it.
    static var writable: [PictureFormat] {
        let types = Set((CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? [])
        return allCases.filter { types.contains($0.type.identifier) }
    }

    /// The format a file already is, if it is one of these.
    init?(type: UTType?) {
        guard let type else { return nil }
        if type.conforms(to: .jpeg) { self = .jpeg }
        else if type.conforms(to: .png) { self = .png }
        else if type.conforms(to: .heic) || type.conforms(to: .heif) { self = .heic }
        else if type.conforms(to: .tiff) { self = .tiff }
        else if type.conforms(to: .webP) { self = .webp }
        else { return nil }
    }
}

enum VideoFormat: String, CaseIterable, Hashable {
    case mp4, mov, sound

    var title: String {
        switch self {
        case .mp4: return "MP4"
        case .mov: return "MOV"
        case .sound: return "Sound only"
        }
    }

    var fileType: AVFileType {
        switch self {
        case .mp4: return .mp4
        case .mov: return .mov
        case .sound: return .m4a
        }
    }

    var fileExtension: String {
        switch self {
        case .mp4: return "mp4"
        case .mov: return "mov"
        case .sound: return "m4a"
        }
    }

    var tip: String {
        switch self {
        case .mp4: return "Plays on any phone, computer and website. The picture is copied as it is when it can be."
        case .mov: return "Apple's format, for QuickTime, Final Cut and iMovie."
        case .sound: return "The sound alone, as an M4A file."
        }
    }
}

/// A GIF's width and frames per second. A GIF holds every frame whole,
/// so it is kept small: 300 frames at most (see GIFMaker).
enum GIFSize: String, CaseIterable, Hashable {
    case small, medium, large

    var title: String {
        switch self {
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large"
        }
    }

    var width: Int {
        switch self {
        case .small: return 480
        case .medium: return 640
        case .large: return 960
        }
    }

    var fps: Double {
        switch self {
        case .small: return 10
        case .medium: return 12
        case .large: return 15
        }
    }

    var tip: String { "Up to \(width) pixels wide, \(Int(fps)) frames a second, loops" }
}

/// A file in the Convert panel.
struct ConvertFile: Identifiable, Equatable {
    enum Kind { case picture, video }

    let id = UUID()
    let url: URL
    let kind: Kind
    let size: Int64
    /// "HEIC · 4032 × 3024", "MOV · 0:42 · 1920 × 1080"; filled in after
    /// the file is read.
    var detail = ""
    /// A GIF or a HEIC with more than one picture.
    var isAnimated = false

    var name: String { url.lastPathComponent }
    var type: UTType? { UTType(filenameExtension: url.pathExtension.lowercased()) }

    /// Pictures and videos, by their extension. Nil for anything else.
    static func kind(of url: URL) -> Kind? {
        guard let type = UTType(filenameExtension: url.pathExtension.lowercased()) else { return nil }
        if type.conforms(to: .image) && !type.conforms(to: .pdf) { return .picture }
        if type.conforms(to: .movie) || type.conforms(to: .video) { return .video }
        return nil
    }

    static func == (a: ConvertFile, b: ConvertFile) -> Bool {
        a.id == b.id && a.detail == b.detail && a.isAnimated == b.isAnimated
    }
}

/// What came of one file.
struct ConvertResult: Identifiable {
    enum Outcome {
        /// A new file, `bytes` long; the original was `before`.
        case saved(bytes: Int64, before: Int64)
        /// Nothing written, and why ("Already a JPEG").
        case skipped(String)
        case failed(String)
    }

    let id = UUID()
    let sourceName: String
    let output: URL?
    let outcome: Outcome

    var isSaved: Bool {
        if case .saved = outcome { return true }
        return false
    }

    /// "1.2 MB → 340 KB, 72% smaller", or why nothing was saved.
    var summary: String {
        switch outcome {
        case .saved(let bytes, let before):
            let sizes = "\(ConvertResult.size(before)) → \(ConvertResult.size(bytes))"
            guard before > 0 else { return ConvertResult.size(bytes) }
            let change = Double(bytes) / Double(before)
            if change < 0.995 {
                return "\(sizes), \(Int(((1 - change) * 100).rounded()))% smaller"
            } else if change > 1.005 {
                return "\(sizes), larger"
            }
            return sizes
        case .skipped(let why), .failed(let why):
            return why
        }
    }

    static func size(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

/// A failure with words for the panel.
struct ConvertError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}
