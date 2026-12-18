import AppKit
import AVFoundation
import ScreenCaptureKit

/// Records an area of the screen to an .mp4, no sound (2026-12-17, Ahmed:
/// "let's add record screen, we can start with area only, no sound,
/// similar to screenshot").
///
/// The area comes from Eddeh's own crosshair (AreaSelector). The frames
/// come from ScreenCaptureKit (an SCStream of the area's display, cut to
/// the area with `sourceRect`) and go straight into an AVAssetWriter as
/// H.264. SCRecordingOutput would do the writing for us but needs macOS
/// 15; Ahmed's Mac is on 14.6.
///
/// While it records: a thin outline just outside the area (it never shows
/// in the video) and a small pill under the area with a stop button and
/// the time. The Record button or ⌃⌥⇧A again also stops it. The movie
/// goes into Capture history like a screenshot, and its file is copied.
@MainActor
final class ScreenRecorder {
    static let shared = ScreenRecorder()

    enum StartResult {
        case started
        case needsPermission
        case failed(String)
    }

    enum Finish {
        /// The movie at `url`: its size in pixels and length in seconds.
        case saved(url: URL, width: Int, height: Int, duration: Double)
        /// Stopped before a single frame came: no file is left.
        case empty
        case failed(String)
    }

    /// Called on the main actor once a recording has ended and its file
    /// is written (or gone). AppModel keeps it in history.
    var onFinish: (Finish) -> Void = { _ in }

    var isRecording: Bool { session != nil }
    /// Between the stop and the file being written.
    private(set) var isStopping = false

    /// Pixels per side at most: H.264's level 5.2 tops out at 4096 x 2304
    /// (36,864 macroblocks), so a larger area is scaled down to fit.
    static let maxWidth = 4096
    static let maxHeight = 2304

    private final class Session {
        let stream: SCStream
        let writer: RecordingWriter
        let url: URL
        let area: CGRect          // global top-left points, on one screen
        let displayID: CGDirectDisplayID
        let pixelWidth: Int
        let pixelHeight: Int
        let started = Date()
        let chrome: RecordingChrome

        init(stream: SCStream, writer: RecordingWriter, url: URL, area: CGRect, displayID: CGDirectDisplayID,
             pixelWidth: Int, pixelHeight: Int, chrome: RecordingChrome) {
            self.stream = stream
            self.writer = writer
            self.url = url
            self.area = area
            self.displayID = displayID
            self.pixelWidth = pixelWidth
            self.pixelHeight = pixelHeight
            self.chrome = chrome
        }
    }

    private var session: Session?

    // MARK: Start

    /// Starts recording `area` (global top-left points, as AreaSelector
    /// gives it) into a new file at `url`. The area is cut to the screen
    /// that holds most of it.
    func start(area: CGRect, to url: URL) async -> StartResult {
        guard session == nil, !isStopping else { return .failed("Already recording") }
        guard CGPreflightScreenCaptureAccess() else { return .needsPermission }

        // The screen that holds most of the area, and the area cut to it.
        var best: (screen: NSScreen, rect: CGRect)?
        for screen in NSScreen.screens {
            let frame = AreaSelector.globalTopLeft(screen.frame)
            let part = frame.intersection(area)
            guard !part.isNull, part.width > 0, part.height > 0 else { continue }
            if best == nil || part.width * part.height > best!.rect.width * best!.rect.height {
                best = (screen, part)
            }
        }
        guard let best, let displayID = best.screen.displayID else {
            return .failed("That area isn't on a screen")
        }
        let screen = best.screen
        let rawRect = best.rect
        let rect = CGRect(x: rawRect.minX.rounded(), y: rawRect.minY.rounded(),
                          width: rawRect.width.rounded(), height: rawRect.height.rounded())
        guard rect.width >= 4, rect.height >= 4 else { return .failed("That area is too small to record") }

        // Pixels: the screen's own, scaled down to what H.264 takes, even.
        let scale = screen.backingScaleFactor
        var width = Double(rect.width * scale)
        var height = Double(rect.height * scale)
        let fit = min(1, Double(Self.maxWidth) / width, Double(Self.maxHeight) / height)
        width *= fit
        height *= fit
        let pixelWidth = max(2, Int(width) / 2 * 2)
        let pixelHeight = max(2, Int(height) / 2 * 2)

        // The outline and the stop pill go up first, so they can be left
        // out of the stream by their window numbers.
        let chrome = RecordingChrome(area: rect, screen: screen)
        chrome.onStop = { [weak self] in self?.stop() }
        chrome.show()

        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            chrome.close()
            DebugHooks.note("record: no shareable content: \(error.localizedDescription)")
            return CGPreflightScreenCaptureAccess() ? .failed("The screen couldn't be recorded") : .needsPermission
        }
        guard let display = content.displays.first(where: { $0.displayID == displayID }) else {
            chrome.close()
            return .failed("The screen couldn't be recorded")
        }
        let own = Set(chrome.windowNumbers)
        let excluded = content.windows.filter { own.contains(Int($0.windowID)) }
        let filter = SCContentFilter(display: display, excludingWindows: excluded)

        // sourceRect is in the display's own points, from its top left.
        let bounds = CGDisplayBounds(displayID)
        let config = SCStreamConfiguration()
        config.sourceRect = rect.offsetBy(dx: -bounds.minX, dy: -bounds.minY)
        config.width = pixelWidth
        config.height = pixelHeight
        config.minimumFrameInterval = CMTime(value: 1, timescale: RecordingWriter.framesPerSecond)
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.colorSpaceName = CGColorSpace.sRGB
        config.showsCursor = true
        config.queueDepth = 6

        let writer: RecordingWriter
        do {
            writer = try RecordingWriter(url: url, width: pixelWidth, height: pixelHeight)
        } catch {
            chrome.close()
            return .failed("The recording couldn't be started")
        }
        let stream = SCStream(filter: filter, configuration: config, delegate: writer)
        do {
            try stream.addStreamOutput(writer, type: .screen, sampleHandlerQueue: writer.queue)
            try await stream.startCapture()
        } catch {
            chrome.close()
            writer.discard()
            DebugHooks.note("record: start failed: \(error.localizedDescription)")
            return .failed("The recording couldn't be started")
        }
        writer.onStreamError = { error in
            Task { @MainActor in
                DebugHooks.note("record: the stream stopped: \(error.localizedDescription)")
                ScreenRecorder.shared.stop()
            }
        }

        session = Session(stream: stream, writer: writer, url: url, area: rect, displayID: displayID,
                          pixelWidth: pixelWidth, pixelHeight: pixelHeight, chrome: chrome)
        chrome.started = Date()
        DebugHooks.note("record: started \(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height)) pt "
                        + "on display \(displayID), \(pixelWidth)x\(pixelHeight) px, \(url.lastPathComponent)")
        return .started
    }

    // MARK: Stop

    /// Ends the recording and writes the file; `onFinish` says how it went,
    /// then `completion` runs (used when Eddeh quits).
    func stop(_ completion: (() -> Void)? = nil) {
        guard let session else {
            completion?()
            return
        }
        self.session = nil
        isStopping = true
        let stoppedAt = CACurrentMediaTime()
        // Nothing after this moment goes in: not the stop click, not the
        // outline going away.
        session.writer.stopTaking(at: stoppedAt)
        session.chrome.close()
        let stream = session.stream
        let writer = session.writer
        let url = session.url
        let width = session.pixelWidth
        let height = session.pixelHeight
        Task { @MainActor in
            try? await stream.stopCapture()
            let outcome = await writer.finish(stoppedAt: stoppedAt)
            self.isStopping = false
            let finish: Finish
            switch outcome {
            case .written(let duration, let frames):
                DebugHooks.note("record: saved \(url.lastPathComponent), \(frames) frames, "
                                + String(format: "%.2f s", duration))
                finish = .saved(url: url, width: width, height: height, duration: duration)
            case .empty:
                DebugHooks.note("record: nothing was recorded")
                finish = .empty
            case .failed(let message):
                DebugHooks.note("record: failed: \(message)")
                finish = .failed("The recording couldn't be saved")
            }
            self.onFinish(finish)
            completion?()
        }
    }

    // MARK: State (debug hooks)

    struct State: Codable {
        var recording: Bool
        var stopping: Bool
        var area: [Double]?
        var display: UInt32?
        var pixels: [Int]?
        var frames: Int?
        var elapsed: Double?
        var file: String?
        var pill: [Double]?
    }

    func state() -> State {
        guard let session else {
            return State(recording: false, stopping: isStopping)
        }
        let a = session.area
        let pill = session.chrome.pillFrame
        return State(
            recording: true, stopping: isStopping,
            area: [a.minX, a.minY, a.width, a.height].map(Double.init),
            display: session.displayID,
            pixels: [session.pixelWidth, session.pixelHeight],
            frames: session.writer.frameCount,
            elapsed: Date().timeIntervalSince(session.started),
            file: session.url.lastPathComponent,
            pill: pill.map { [$0.minX, $0.minY, $0.width, $0.height].map(Double.init) })
    }
}

// MARK: - Writer

/// Takes the stream's frames on its own queue and writes them as H.264
/// into an .mp4. Frames come only when something on screen changed, so
/// the movie has a variable frame rate; the last frame is held until the
/// moment of the stop.
final class RecordingWriter: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "app.eddeh.recorder", qos: .userInitiated)
    /// The most frames a second the stream gives.
    static let framesPerSecond: Int32 = 60
    var onStreamError: (@Sendable (Error) -> Void)?

    enum Outcome {
        case written(duration: Double, frames: Int)
        case empty
        case failed(String)
    }

    private let url: URL
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    // Touched on `queue` only.
    private var started = false
    private var firstTime = CMTime.invalid
    private var lastTime = CMTime.invalid
    private var lastSample: CMSampleBuffer?
    private var lastArrival: CFTimeInterval = 0
    private var stopAt: CFTimeInterval?
    private var frames = 0

    init(url: URL, width: Int, height: Int) throws {
        self.url = url
        writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        // About 0.12 bits a pixel at 30 changed frames a second: screen
        // content is mostly still, so this is plenty for sharp text.
        let bitRate = min(max(Double(width * height) * 30 * 0.12, 2_000_000), 30_000_000)
        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitRate,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
                AVVideoExpectedSourceFrameRateKey: Int(Self.framesPerSecond),
                AVVideoMaxKeyFrameIntervalDurationKey: 2,
            ],
        ]
        input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        input.expectsMediaDataInRealTime = true
        super.init()
        guard writer.canAdd(input) else { throw RecordingError.cantAddInput }
        writer.add(input)
        guard writer.startWriting() else { throw writer.error ?? RecordingError.cantStart }
    }

    enum RecordingError: Error { case cantAddInput, cantStart }

    /// How many frames went in so far.
    var frameCount: Int { queue.sync { frames } }

    // MARK: SCStreamOutput

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, stopAt == nil, sampleBuffer.isValid,
              writer.status == .writing else { return }
        // Only frames with new pixels: idle and blank ones carry none.
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                as? [[SCStreamFrameInfo: Any]],
              let raw = attachments.first?[.status] as? Int,
              SCFrameStatus(rawValue: raw) == .complete
        else { return }
        let time = sampleBuffer.presentationTimeStamp
        guard time.isValid else { return }
        if !started {
            writer.startSession(atSourceTime: time)
            started = true
            firstTime = time
        }
        guard input.isReadyForMoreMediaData, !lastTime.isValid || time > lastTime else { return }
        if input.append(sampleBuffer) {
            frames += 1
            lastTime = time
            lastSample = sampleBuffer
            lastArrival = CACurrentMediaTime()
        }
    }

    // MARK: SCStreamDelegate

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamError?(error)
    }

    // MARK: Ending

    /// From this moment on, frames are dropped.
    func stopTaking(at time: CFTimeInterval) {
        queue.async { self.stopAt = time }
    }

    /// Writes the file: the last frame held until `stoppedAt`.
    func finish(stoppedAt: CFTimeInterval) async -> Outcome {
        await withCheckedContinuation { continuation in
            queue.async {
                self.stopAt = self.stopAt ?? stoppedAt
                guard self.started, self.frames > 0, self.writer.status == .writing else {
                    if self.writer.status == .writing { self.writer.cancelWriting() }
                    try? FileManager.default.removeItem(at: self.url)
                    continuation.resume(returning: self.frames > 0 ? .failed("writer stopped") : .empty)
                    return
                }
                // The last frame stays on screen until the stop, and at
                // least a sixtieth of a second, so it isn't lost.
                var end = self.lastTime
                if let last = self.lastSample {
                    let gap = max(stoppedAt - self.lastArrival, 1.0 / Double(Self.framesPerSecond))
                    let time = CMTimeAdd(self.lastTime, CMTime(seconds: gap, preferredTimescale: 6000))
                    if let copy = Self.retimed(last, at: time), self.input.isReadyForMoreMediaData,
                       self.input.append(copy) {
                        end = time
                    }
                }
                self.lastSample = nil
                self.input.markAsFinished()
                self.writer.endSession(atSourceTime: end)
                let duration = CMTimeSubtract(end, self.firstTime).seconds
                let frames = self.frames
                self.writer.finishWriting {
                    if self.writer.status == .completed {
                        continuation.resume(returning: .written(duration: duration, frames: frames))
                    } else {
                        try? FileManager.default.removeItem(at: self.url)
                        continuation.resume(returning: .failed(self.writer.error?.localizedDescription ?? "unknown"))
                    }
                }
            }
        }
    }

    /// A start that failed: no file is kept.
    func discard() {
        queue.async {
            if self.writer.status == .writing { self.writer.cancelWriting() }
            try? FileManager.default.removeItem(at: self.url)
        }
    }

    private static func retimed(_ buffer: CMSampleBuffer, at time: CMTime) -> CMSampleBuffer? {
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: time, decodeTimeStamp: .invalid)
        var copy: CMSampleBuffer?
        let status = CMSampleBufferCreateCopyWithNewTiming(
            allocator: kCFAllocatorDefault, sampleBuffer: buffer,
            sampleTimingEntryCount: 1, sampleTimingArray: &timing, sampleBufferOut: &copy)
        return status == noErr ? copy : nil
    }
}

// MARK: - Outline and stop pill

/// What shows while recording: an outline just outside the area and a
/// pill with a stop button and the time. Neither is in the video: the
/// outline lies outside the recorded area and both windows are left out
/// of the stream.
@MainActor
final class RecordingChrome {
    var onStop: () -> Void = {}
    var started = Date() {
        didSet { pillView.started = started }
    }

    private let outline: NSPanel
    private let pill: NSPanel
    private let pillView: RecordingPillView
    private var timer: Timer?

    /// How far outside the area the outline's window reaches.
    static let rim: CGFloat = 2
    static let pillSize = NSSize(width: 92, height: 32)
    static let pillGap: CGFloat = 10

    init(area: CGRect, screen: NSScreen) {
        // AppKit's coordinates (bottom left of the main screen).
        let mainHeight = NSScreen.screens.first?.frame.maxY ?? 0
        let frame = NSRect(x: area.minX, y: mainHeight - area.maxY, width: area.width, height: area.height)

        outline = Self.panel(frame: frame.insetBy(dx: -Self.rim, dy: -Self.rim))
        outline.ignoresMouseEvents = true
        outline.contentView = RecordingOutlineView(frame: NSRect(origin: .zero, size: outline.frame.size))

        // The pill: under the area, else over it, else inside its bottom.
        let visible = screen.visibleFrame
        let size = Self.pillSize
        var x = frame.midX - size.width / 2
        x = min(max(x, visible.minX + 8), visible.maxX - size.width - 8)
        var y = frame.minY - Self.pillGap - size.height
        if y < visible.minY + 4 {
            y = frame.maxY + Self.pillGap
            if y + size.height > visible.maxY - 4 {
                y = max(frame.minY + 12, visible.minY + 4)
            }
        }
        pill = Self.panel(frame: NSRect(x: x, y: y, width: size.width, height: size.height))
        pill.hasShadow = true
        pillView = RecordingPillView(frame: NSRect(origin: .zero, size: size))
        pill.contentView = pillView
        pillView.onStop = { [weak self] in self?.onStop() }
    }

    private static func panel(frame: NSRect) -> NSPanel {
        let panel = RecordingPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
                                   backing: .buffered, defer: false)
        panel.setFrame(frame, display: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.appearance = NSAppearance(named: .darkAqua)
        return panel
    }

    var windowNumbers: [Int] { [outline.windowNumber, pill.windowNumber] }
    var pillFrame: CGRect? { pill.isVisible ? AreaSelector.globalTopLeft(pill.frame) : nil }

    func show() {
        outline.orderFrontRegardless()
        pill.orderFrontRegardless()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pillView.needsDisplay = true }
        }
    }

    func close() {
        timer?.invalidate()
        timer = nil
        outline.orderOut(nil)
        pill.orderOut(nil)
    }
}

private final class RecordingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// A white line with a dark edge, in the window's rim, just outside the
/// recorded area (as the area selector draws its rectangle).
private final class RecordingOutlineView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        let outer = NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5))
        outer.lineWidth = 1
        NSColor.black.withAlphaComponent(0.55).setStroke()
        outer.stroke()
        let inner = NSBezierPath(rect: bounds.insetBy(dx: 1.5, dy: 1.5))
        inner.lineWidth = 1
        NSColor.white.withAlphaComponent(0.9).setStroke()
        inner.stroke()
    }
}

/// A dark capsule: a red stop button and the time since the start. A
/// press elsewhere on it moves it.
private final class RecordingPillView: NSView {
    var onStop: () -> Void = {}
    var started = Date()
    private var hovering = false

    private var stopRect: NSRect {
        NSRect(x: 4, y: (bounds.height - 24) / 2, width: 24, height: 24)
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        toolTip = "Stop recording · ⌃⌥⇧A"
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("RecordingPillView is created in code")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseMoved(with event: NSEvent) {
        let inside = stopRect.contains(convert(event.locationInWindow, from: nil))
        if inside != hovering {
            hovering = inside
            needsDisplay = true
        }
    }

    override func mouseExited(with event: NSEvent) {
        if hovering {
            hovering = false
            needsDisplay = true
        }
    }

    override func mouseDown(with event: NSEvent) {
        if stopRect.insetBy(dx: -4, dy: -4).contains(convert(event.locationInWindow, from: nil)) {
            onStop()
        } else {
            window?.performDrag(with: event)
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        let capsule = NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2)
        NSColor(white: 0.16, alpha: 0.96).setFill()
        capsule.fill()
        NSColor.white.withAlphaComponent(0.14).setStroke()
        let rim = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.5, dy: 0.5),
                               xRadius: bounds.height / 2 - 0.5, yRadius: bounds.height / 2 - 0.5)
        rim.lineWidth = 1
        rim.stroke()

        // Stop: a red circle with a white square.
        let red = NSColor(srgbRed: 1, green: 0.231, blue: 0.188, alpha: 1)
        (hovering ? red.blended(withFraction: 0.15, of: .white) ?? red : red).setFill()
        NSBezierPath(ovalIn: stopRect).fill()
        NSColor.white.setFill()
        let square = NSRect(x: stopRect.midX - 4.5, y: stopRect.midY - 4.5, width: 9, height: 9)
        NSBezierPath(roundedRect: square, xRadius: 2, yRadius: 2).fill()

        // The time, "0:07" or "1:02:15".
        let seconds = max(0, Int(Date().timeIntervalSince(started)))
        let text = seconds >= 3600
            ? String(format: "%d:%02d:%02d", seconds / 3600, seconds / 60 % 60, seconds % 60)
            : String(format: "%d:%02d", seconds / 60, seconds % 60)
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let string = text as NSString
        let size = string.size(withAttributes: attributes)
        let left = stopRect.maxX + 8
        let room = bounds.width - left - 10
        string.draw(at: NSPoint(x: left + max(0, (room - size.width) / 2), y: (bounds.height - size.height) / 2),
                    withAttributes: attributes)
    }
}
