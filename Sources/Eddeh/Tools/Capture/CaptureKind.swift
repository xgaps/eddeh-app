import Foundation

enum CaptureKind: String, Codable, CaseIterable {
    case area, window, screen, web

    var title: String {
        switch self {
        case .area: return "Area"
        case .window: return "Window"
        case .screen: return "Full screen"
        case .web: return "Web page"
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
    /// The share link, once uploaded (ShareService). Reused until it expires.
    var link: ShareLink?

    var liveLink: ShareLink? {
        guard let link, link.expires > Date().addingTimeInterval(60) else { return nil }
        return link
    }

    var sizeText: String { "\(width.formatted()) × \(height.formatted())" }
}

struct ShareLink: Codable, Hashable {
    let url: String
    let expires: Date
}
