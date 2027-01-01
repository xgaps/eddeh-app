import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Pictures, with ImageIO alone: read once (turned upright, scaled if
/// asked), written in the format wanted. Runs off the main thread.
enum PictureConvert {
    /// What `ConvertFile.detail` shows, and whether it has more than one
    /// picture in it.
    static func describe(_ url: URL) -> (detail: String, animated: Bool) {
        let kind = url.pathExtension.uppercased()
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return (kind, false) }
        let count = CGImageSourceGetCount(source)
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = props[kCGImagePropertyPixelWidth] as? Int,
              let height = props[kCGImagePropertyPixelHeight] as? Int else {
            return (kind, count > 1)
        }
        // Orientations 5 to 8 turn the picture a quarter.
        let turned = ((props[kCGImagePropertyOrientation] as? Int) ?? 1) >= 5
        let size = turned ? "\(height) × \(width)" : "\(width) × \(height)"
        return ("\(kind) · \(size)", count > 1)
    }

    /// Makes `url` smaller in its own kind of format: a JPEG stays a JPEG
    /// at a lower quality, a HEIC a HEIC, a picture with see-through parts
    /// stays a PNG (only a smaller size helps it), and any other opaque
    /// picture (PNG, TIFF, BMP, WebP) becomes a JPEG.
    static func compress(_ url: URL, level: CompressLevel, into folder: URL) throws -> URL {
        let source = try open(url)
        if CGImageSourceGetCount(source) > 1, UTType(filenameExtension: url.pathExtension.lowercased())?.conforms(to: .gif) == true {
            throw ConvertError("An animated GIF can't be made smaller here")
        }
        let image = try picture(source, maxSide: level.pictureMaxSide)
        let current = PictureFormat(type: UTType(filenameExtension: url.pathExtension.lowercased()))
        let format: PictureFormat
        switch current {
        case .heic where PictureFormat.writable.contains(.heic): format = .heic
        case .jpeg: format = .jpeg
        case .webp where PictureFormat.writable.contains(.webp): format = .webp
        default: format = isSeeThrough(image) ? .png : .jpeg
        }
        let base = url.deletingPathExtension().lastPathComponent
        let out = ConvertFiles.unique("\(base) (\(level.title.lowercased()))", ext: format.fileExtension, in: folder)
        try write(image, as: format, quality: level.pictureQuality, metadata: metadata(source), to: out)
        return out
    }

    /// The same picture in `format`, at the same size. The first picture
    /// of an animated GIF.
    static func convert(_ url: URL, to format: PictureFormat, into folder: URL) throws -> URL {
        let source = try open(url)
        let image = try picture(source, maxSide: nil)
        let base = url.deletingPathExtension().lastPathComponent
        let out = ConvertFiles.unique(base, ext: format.fileExtension, in: folder)
        try write(image, as: format, quality: 0.9, metadata: metadata(source), to: out)
        return out
    }

    // MARK: Reading

    private static func open(_ url: URL) throws -> CGImageSource {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), CGImageSourceGetCount(source) > 0 else {
            throw ConvertError("Can't read this picture")
        }
        return source
    }

    /// The first picture, upright, its longest side `maxSide` at most.
    private static func picture(_ source: CGImageSource, maxSide: Int?) throws -> CGImage {
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let width = props?[kCGImagePropertyPixelWidth] as? Int ?? 0
        let height = props?[kCGImagePropertyPixelHeight] as? Int ?? 0
        let longest = max(width, height)
        let side = min(maxSide ?? longest, longest)
        // A "thumbnail" as large as the picture is the whole picture, and
        // it is the one call that also turns it upright.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: max(side, 1),
        ]
        guard longest > 0, let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ConvertError("Can't read this picture")
        }
        return image
    }

    /// The source's camera, place and caption data, with the orientation
    /// taken out (the picture is upright now).
    private static func metadata(_ source: CGImageSource) -> [CFString: Any] {
        guard let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return [:] }
        var kept: [CFString: Any] = [:]
        for key in [kCGImagePropertyExifDictionary, kCGImagePropertyGPSDictionary, kCGImagePropertyIPTCDictionary] {
            if let value = props[key] { kept[key] = value }
        }
        if var tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] {
            tiff[kCGImagePropertyTIFFOrientation] = 1
            kept[kCGImagePropertyTIFFDictionary] = tiff
        }
        kept[kCGImagePropertyOrientation] = 1
        return kept
    }

    /// True if some pixel is not fully opaque. Only pictures with an alpha
    /// channel are looked at, at most 512 pixels on a side.
    private static func isSeeThrough(_ image: CGImage) -> Bool {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return false
        default: break
        }
        let scale = min(1, 512 / Double(max(image.width, image.height)))
        let width = max(1, Int(Double(image.width) * scale))
        let height = max(1, Int(Double(image.height) * scale))
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height,
                                          bitsPerComponent: 8, bytesPerRow: width * 4,
                                          space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .low
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return true }
        var index = 3
        while index < pixels.count {
            if pixels[index] < 255 { return true }
            index += 4
        }
        return false
    }

    // MARK: Writing

    /// Writes `image`. A JPEG gets a white ground under see-through parts
    /// (they would turn black otherwise).
    private static func write(_ image: CGImage, as format: PictureFormat, quality: Double,
                              metadata: [CFString: Any], to url: URL) throws {
        var picture = image
        if !format.keepsTransparency, let flat = flattened(image) { picture = flat }
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, format.type.identifier as CFString, 1, nil) else {
            throw ConvertError("This Mac can't write \(format.title)")
        }
        var props = metadata
        if format.isLossy { props[kCGImageDestinationLossyCompressionQuality] = quality }
        CGImageDestinationAddImage(destination, picture, props as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            try? FileManager.default.removeItem(at: url)
            throw ConvertError("Couldn't save the \(format.title)")
        }
    }

    private static func flattened(_ image: CGImage) -> CGImage? {
        switch image.alphaInfo {
        case .none, .noneSkipFirst, .noneSkipLast: return nil
        default: break
        }
        let space = image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpace(name: CGColorSpace.sRGB)!
        guard let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: space,
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let rect = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(rect)
        context.draw(image, in: rect)
        return context.makeImage()
    }
}

/// Where results go, and their names.
enum ConvertFiles {
    /// Beside the original, unless it is in Eddeh's own folders (a
    /// capture) or that folder can't be written: then Downloads.
    static func folder(for url: URL) -> URL {
        let folder = url.deletingLastPathComponent()
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("Eddeh").standardizedFileURL.path
        let path = folder.standardizedFileURL.path
        let ours = support.map { path == $0 || path.hasPrefix($0 + "/") } ?? false
        if !ours && FileManager.default.isWritableFile(atPath: path) { return folder }
        return FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? folder
    }

    /// "name.ext", or "name 2.ext" and on when that is taken.
    static func unique(_ base: String, ext: String, in folder: URL) -> URL {
        var url = folder.appendingPathComponent(base).appendingPathExtension(ext)
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = folder.appendingPathComponent("\(base) \(number)").appendingPathExtension(ext)
            number += 1
        }
        return url
    }

    static func size(of url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
