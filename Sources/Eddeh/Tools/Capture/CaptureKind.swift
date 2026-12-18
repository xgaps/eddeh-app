import Foundation

enum CaptureKind: String, Codable, CaseIterable {
    case area, window, screen, web
    /// A video of an area (ScreenRecorder), an .mp4 in the same folder.
    case recording

    var title: String {
        switch self {
        case .area: return "Area"
        case .window: return "Window"
        case .screen: return "Full screen"
        case .web: return "Web page"
        case .recording: return "Recording"
        }
    }
}

struct Shot: Codable, Identifiable, Hashable {
    let id: UUID
    let kind: CaptureKind
    let createdAt: Date
    let width: Int
    let height: Int
    let fileName: String
    /// For web pages, the site's host.
    var source: String? = nil
    /// For recordings, how long the video is, in seconds.
    var duration: Double? = nil
    /// The share link, once uploaded (ShareService). Reused until it expires.
    var link: ShareLink?

    var liveLink: ShareLink? {
        guard let link, link.expires > Date().addingTimeInterval(60) else { return nil }
        return link
    }

    var sizeText: String { "\(width.formatted()) × \(height.formatted())" }

    var isVideo: Bool { kind == .recording }

    /// "0:07", "1:02:15".
    var durationText: String? {
        guard let duration else { return nil }
        let total = Int(duration.rounded())
        let (hours, minutes, seconds) = (total / 3600, total / 60 % 60, total % 60)
        return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, seconds)
                         : String(format: "%d:%02d", minutes, seconds)
    }

    /// "Area · 1,280 × 720", "Recording · 2,560 × 1,440 · 0:12".
    var summary: String {
        [kind.title, sizeText, durationText].compactMap { $0 }.joined(separator: " · ")
    }
}

struct ShareLink: Codable, Hashable {
    let url: String
    let expires: Date
}
