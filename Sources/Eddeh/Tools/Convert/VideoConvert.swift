import AVFoundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Videos, with AVFoundation alone: export sessions for smaller files and
/// other formats, an image generator and ImageIO for GIFs. Nothing here
/// needs the ffmpeg that Download can fetch.
enum VideoConvert {
    /// "MOV · 0:42 · 1920 × 1080".
    static func describe(_ url: URL) async -> String {
        let kind = url.pathExtension.uppercased()
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration) else { return kind }
        var parts = [kind, clock(duration.seconds)]
        if let size = await displaySize(asset) {
            parts.append("\(Int(size.width.rounded())) × \(Int(size.height.rounded()))")
        }
        return parts.joined(separator: " · ")
    }

    /// The picture's size as it plays (a phone's upright video is taller
    /// than wide).
    static func displaySize(_ asset: AVAsset) async -> CGSize? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let loaded = try? await track.load(.naturalSize, .preferredTransform) else { return nil }
        let size = loaded.0.applying(loaded.1)
        return CGSize(width: abs(size.width), height: abs(size.height))
    }

    static func clock(_ seconds: Double) -> String {
        guard seconds.isFinite else { return "0:00" }
        let total = Int(seconds.rounded())
        return total >= 3600
            ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%d:%02d", total / 60, total % 60)
    }

    // MARK: Export

    /// A smaller copy at `level`'s preset, as MP4.
    static func compress(_ url: URL, level: CompressLevel, into folder: URL,
                         progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let base = url.deletingPathExtension().lastPathComponent
        let out = ConvertFiles.unique("\(base) (\(level.title.lowercased()))", ext: "mp4", in: folder)
        try await export(AVURLAsset(url: url), preset: level.videoPreset, type: .mp4, to: out, progress: progress)
        return out
    }

    /// The same video in another container, or its sound alone. The
    /// picture and sound are copied as they are when the new container
    /// takes them (no loss, seconds); otherwise they are encoded again at
    /// the highest quality.
    static func convert(_ url: URL, to format: VideoFormat, into folder: URL,
                        progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let base = url.deletingPathExtension().lastPathComponent
        let out = ConvertFiles.unique(base, ext: format.fileExtension, in: folder)
        if format == .sound {
            let sound = (try? await asset.loadTracks(withMediaType: .audio)) ?? []
            guard !sound.isEmpty else { throw ConvertError("This video has no sound") }
            try await export(asset, preset: AVAssetExportPresetAppleM4A, type: .m4a, to: out, progress: progress)
            return out
        }
        do {
            try await export(asset, preset: AVAssetExportPresetPassthrough, type: format.fileType, to: out, progress: progress)
        } catch {
            try? FileManager.default.removeItem(at: out)
            try await export(asset, preset: AVAssetExportPresetHighestQuality, type: format.fileType, to: out, progress: progress)
        }
        return out
    }

    /// The session holder that the cancel and progress closures share.
    private final class Running: @unchecked Sendable {
        let session: AVAssetExportSession
        init(_ session: AVAssetExportSession) { self.session = session }
    }

    private static func export(_ asset: AVAsset, preset: String, type: AVFileType, to url: URL,
                               progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let session = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw ConvertError("This video can't be saved that way")
        }
        session.outputURL = url
        session.outputFileType = type
        session.shouldOptimizeForNetworkUse = true
        let running = Running(session)
        // The session has no progress callback: read it a few times a second.
        let ticker = Task.detached {
            while !Task.isCancelled {
                progress(Double(running.session.progress))
                try? await Task.sleep(nanoseconds: 250_000_000)
            }
        }
        defer { ticker.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                running.session.exportAsynchronously {
                    switch running.session.status {
                    case .completed:
                        done.resume()
                    case .cancelled:
                        done.resume(throwing: CancellationError())
                    default:
                        let reason = running.session.error?.localizedDescription ?? "unknown"
                        done.resume(throwing: ConvertError("Couldn't save it: \(reason)"))
                    }
                }
            }
        } onCancel: {
            running.session.cancelExport()
        }
        progress(1)
    }

    // MARK: GIF

    /// The most frames a GIF gets, and the fewest per second: a longer
    /// clip gets fewer frames a second, and past a minute it is refused.
    static let gifMaxFrames = 300
    static let gifMinFPS = 5.0

    /// A looping GIF of the whole video, `size.width` wide at most.
    static func gif(_ url: URL, size: GIFSize, into folder: URL,
                    progress: @escaping @Sendable (Double) -> Void) async throws -> URL {
        let asset = AVURLAsset(url: url)
        let duration = try await asset.load(.duration).seconds
        guard duration.isFinite, duration > 0 else { throw ConvertError("Can't read this video") }
        let longest = Double(gifMaxFrames) / gifMinFPS
        guard duration <= longest + 0.5 else {
            throw ConvertError("GIFs are for short clips: this one is \(clock(duration)), up to \(clock(longest)) works")
        }
        let fps = min(size.fps, Double(gifMaxFrames) / duration)
        let count = max(1, Int((duration * fps).rounded(.down)))
        let step = 1 / fps

        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: size.width, height: size.width * 4)
        let tolerance = CMTime(seconds: step / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance

        let base = url.deletingPathExtension().lastPathComponent
        let out = ConvertFiles.unique(base, ext: "gif", in: folder)
        guard let destination = CGImageDestinationCreateWithURL(out as CFURL, UTType.gif.identifier as CFString, count, nil) else {
            throw ConvertError("Couldn't start the GIF")
        }
        CGImageDestinationSetProperties(destination, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0],
        ] as CFDictionary)
        // GIF counts in hundredths of a second.
        let delay = (step * 100).rounded() / 100
        let frame = [
            kCGImagePropertyGIFDictionary: [
                kCGImagePropertyGIFDelayTime: delay,
                kCGImagePropertyGIFUnclampedDelayTime: delay,
            ],
        ] as CFDictionary

        do {
            for index in 0..<count {
                try Task.checkCancellation()
                let time = CMTime(seconds: Double(index) * step, preferredTimescale: 600)
                let image = try await generator.image(at: time).image
                CGImageDestinationAddImage(destination, image, frame)
                progress(Double(index + 1) / Double(count) * 0.9)
            }
            guard CGImageDestinationFinalize(destination) else { throw ConvertError("Couldn't save the GIF") }
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
        progress(1)
        return out
    }
}
