import AppKit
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
        let cgImage = await Task.detached(priority: .utility) {
            Self.makeThumbnail(url, maxPixel: maxPixel)
        }.value
        guard let cgImage else { return nil }
        let image = NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        cache.setObject(image, forKey: url as NSURL)
        return image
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
