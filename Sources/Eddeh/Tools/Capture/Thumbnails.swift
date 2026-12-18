import AppKit
import AVFoundation
import ImageIO

/// Small, cached previews for the recents row and history grid. Decoding a
/// 5K screenshot at full size for a 70 pt tile would be wasteful.
@MainActor
final class Thumbnails {
    static let shared = Thumbnails()
    private let cache = NSCache<NSURL, NSImage>()

    func cached(_ url: URL) -> NSImage? {
        cache.object(forKey: url as NSURL)
    }

    func load(_ url: URL, maxPixel: Int = 480) async -> NSImage? {
        if let hit = cached(url) { return hit }
        let cgImage = await Task.detached(priority: .utility) { () -> CGImage? in
            if Self.isVideo(url) {
                return await Self.makeVideoThumbnail(url, maxPixel: maxPixel)
            }
            return Self.makeThumbnail(url, maxPixel: maxPixel)
        }.value
        guard let cgImage else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.setObject(image, forKey: url as NSURL)
        return image
    }

    nonisolated static func isVideo(_ url: URL) -> Bool {
        ["mp4", "mov", "m4v"].contains(url.pathExtension.lowercased())
    }

    /// A recording's picture: a frame a little after its start (the very
    /// first can be the moment the crosshair left).
    nonisolated private static func makeVideoThumbnail(_ url: URL, maxPixel: Int) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        return try? await generator.image(at: CMTime(seconds: 0.2, preferredTimescale: 600)).image
    }

    nonisolated private static func makeThumbnail(_ url: URL, maxPixel: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        // A whole web page is many times taller than wide: scale it by its
        // width, then keep the top, so the thumbnail shows the page's head
        // sharply instead of a blurry sliver of the middle.
        var limit = maxPixel
        var tall = false
        if let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let width = props[kCGImagePropertyPixelWidth] as? Int,
           let height = props[kCGImagePropertyPixelHeight] as? Int,
           width > 0, height > width * 2 {
            tall = true
            limit = min(maxPixel * height / width, 12_000)
        }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: limit,
        ]
        guard let thumb = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        guard tall else { return thumb }
        let top = CGRect(x: 0, y: 0, width: thumb.width, height: min(thumb.height, thumb.width * 10 / 16))
        return thumb.cropping(to: top) ?? thumb
    }
}
