import AVFoundation
import CoreGraphics
import Foundation
import ImageIO
import QuickLookThumbnailing
import UniformTypeIdentifiers

/// Small pictures of the shared files for the link's page, so a phone can
/// show a photo, a video's frame or a document's first page before
/// anything is downloaded, also for kinds its browser can't open (HEIC,
/// RAW, Pages, Keynote). Made by macOS when the page asks, kept in memory
/// until the link stops.
final class SendPreview: @unchecked Sendable {
    static let shared = SendPreview()

    /// The longer side in pixels: for the grid of many files, and for one
    /// file shown large.
    static let small = 640
    static let large = 1600

    /// The pictures made so far, oldest first in `order`. Not an NSCache,
    /// which may let go of what it holds whenever it likes: in one test
    /// run, on a Mac short of memory, it kept nothing, and every request
    /// made its picture again.
    private var pictures: [String: Data] = [:]
    private var order: [String] = []
    private var bytes = 0
    private static let most = 64 << 20
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "app.eddeh.send.preview", qos: .userInitiated, attributes: .concurrent)

    private init() {}

    /// The link stopped: its pictures aren't needed any more.
    func forget() {
        lock.lock()
        pictures.removeAll()
        order.removeAll()
        bytes = 0
        lock.unlock()
    }

    /// A JPEG of the file, or nil when macOS has no picture for it (an
    /// archive, a sound without a cover). `completion` may come on any
    /// thread.
    func jpeg(of file: SendFile, side: Int, completion: @escaping @Sendable (Data?) -> Void) {
        let key = "\(file.id)-\(side)"
        if let data = kept(key) { return completion(data) }
        queue.async {
            if file.kind == .image, let data = SendPreview.fromImage(file.url, side: side) {
                self.keep(data, as: key)
                return completion(data)
            }
            // A sound's picture is the cover inside the file. Without one
            // macOS draws a gray note, which says less than the page's
            // own mark.
            if file.kind == .audio {
                Task.detached(priority: .userInitiated) {
                    let data = await SendPreview.cover(of: file.url, side: side)
                    if let data { self.keep(data, as: key) }
                    completion(data)
                }
                return
            }
            // Everything else, and pictures ImageIO can't read (SVG), as
            // Finder would show them.
            let request = QLThumbnailGenerator.Request(fileAt: file.url, size: CGSize(width: side, height: side),
                                                       scale: 1, representationTypes: .thumbnail)
            QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { representation, _ in
                guard let image = representation?.cgImage, let data = SendPreview.encode(image) else { return completion(nil) }
                self.keep(data, as: key)
                completion(data)
            }
        }
    }

    private func kept(_ key: String) -> Data? {
        lock.lock()
        defer { lock.unlock() }
        return pictures[key]
    }

    /// The oldest pictures go when all of them pass 64 MB.
    private func keep(_ data: Data, as key: String) {
        lock.lock()
        defer { lock.unlock() }
        guard pictures[key] == nil else { return }
        pictures[key] = data
        order.append(key)
        bytes += data.count
        while bytes > SendPreview.most, order.count > 1 {
            bytes -= pictures.removeValue(forKey: order.removeFirst())?.count ?? 0
        }
    }

    /// Width over height of a picture as it is shown (turned as its
    /// orientation says), read from the file's header only.
    static func ratio(of file: SendFile) -> Double? {
        guard file.kind == .image, let source = CGImageSourceCreateWithURL(file.url as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        let turned = ((properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5
        return turned ? height / width : width / height
    }

    private static func fromImage(_ url: URL, side: Int) -> Data? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return fromSource(source, side: side)
    }

    /// The cover inside a sound file (an album's picture), if it has one.
    private static func cover(of url: URL, side: Int) async -> Data? {
        guard let metadata = try? await AVURLAsset(url: url).load(.commonMetadata) else { return nil }
        for item in AVMetadataItem.metadataItems(from: metadata, filteredByIdentifier: .commonIdentifierArtwork) {
            if let data = try? await item.load(.dataValue),
               let source = CGImageSourceCreateWithData(data as CFData, nil),
               let jpeg = fromSource(source, side: side) {
                return jpeg
            }
        }
        return nil
    }

    private static func fromSource(_ source: CGImageSource, side: Int) -> Data? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        return encode(image)
    }

    /// As a JPEG in sRGB on white: a JPEG has no see-through parts, and
    /// without the white they would come out black.
    private static func encode(_ image: CGImage) -> Data? {
        let width = image.width, height = image.height
        guard width > 0, height > 0,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let whole = CGRect(x: 0, y: 0, width: width, height: height)
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(whole)
        context.interpolationQuality = .high
        context.draw(image, in: whole)
        guard let flat = context.makeImage() else { return nil }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: 0.8]
        CGImageDestinationAddImage(destination, flat, options as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return data as Data
    }
}
