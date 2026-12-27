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
/// the time. The Record button or ⌃⌥⇧A again also stops it.
///
/// The area can be resized and moved while it records, by handles on the
/// outline (2026-12-27, Ahmed: "the screen recorder, can we change it's
/// size while recording ?"; see RecordingChrome). The movie keeps the size it started with: the new area
/// is fitted into it, scaled to keep its shape, with black bars where the
/// shapes differ (Claude's call). The area stays on the screen it started
/// on. The movie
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
        /// What is recorded now: global top-left points, on one screen.
        /// Dragging the outline changes it.
        var area: CGRect
        /// The area the stream was last told about.
        var appliedArea: CGRect
        /// A configuration change is on its way to the stream.
        var updating = false
        /// How many times the stream took a new area.
        var resizes = 0
        let displayID: CGDirectDisplayID
        /// The display's frame, global top-left points (sourceRect is from
        /// its top left).
        let displayBounds: CGRect
        let config: SCStreamConfiguration
        let pixelWidth: Int
        let pixelHeight: Int
        let started = Date()
        let chrome: RecordingChrome

        init(stream: SCStream, writer: RecordingWriter, url: URL, area: CGRect, displayID: CGDirectDisplayID,
             displayBounds: CGRect, config: SCStreamConfiguration,
             pixelWidth: Int, pixelHeight: Int, chrome: RecordingChrome) {
            self.stream = stream
            self.writer = writer
            self.url = url
            self.area = area
            self.appliedArea = area
            self.displayID = displayID
            self.displayBounds = displayBounds
            self.config = config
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
        chrome.onResize = { [weak self] area in self?.areaChanged(area) }
        chrome.show()

        // Every window of the outline, its handles and the pill must be
        // found, or it shows in the movie when the area is dragged smaller
        // (the stream's area catches up a moment later). It did on
        // 2026-12-27 in Ahmed's first test of the handles: the list was
        // asked for on-screen windows only, right after they were ordered
        // in, and some weren't in it yet. Now all windows are asked for
        // (ours exist from their creation), and again for up to a second
        // until every one is there.
        let own = Set(chrome.windowNumbers)
        var content: SCShareableContent?
        var excluded: [SCWindow] = []
        for attempt in 0..<10 {
            if attempt > 0 { try? await Task.sleep(nanoseconds: 100_000_000) }
            do {
                let list = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
                content = list
                excluded = list.windows.filter { own.contains(Int($0.windowID)) }
                if excluded.count == own.count { break }
            } catch {
                chrome.close()
                DebugHooks.note("record: no shareable content: \(error.localizedDescription)")
                return CGPreflightScreenCaptureAccess() ? .failed("The screen couldn't be recorded") : .needsPermission
            }
        }
        if excluded.count < own.count {
            DebugHooks.note("record: only \(excluded.count) of Eddeh's \(own.count) recording windows found to leave out")
        }
        guard let content, let display = content.displays.first(where: { $0.displayID == displayID }) else {
            chrome.close()
            return .failed("The screen couldn't be recorded")
        }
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
        // When the area is dragged to another shape, it is fitted into the
        // movie's frame (destinationRect) with black around it.
        config.backgroundColor = CGColor.black
        if #available(macOS 14.0, *) {
            config.preservesAspectRatio = true
        }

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
                          displayBounds: bounds, config: config,
                          pixelWidth: pixelWidth, pixelHeight: pixelHeight, chrome: chrome)
        chrome.started = Date()
        DebugHooks.note("record: started \(Int(rect.minX)),\(Int(rect.minY)) \(Int(rect.width))x\(Int(rect.height)) pt "
                        + "on display \(displayID), \(pixelWidth)x\(pixelHeight) px, \(url.lastPathComponent), "
                        + "\(excluded.count) of \(own.count) own windows left out")
        return .started
    }

    // MARK: Resize

    /// The outline was dragged: the stream records `area` from now on.
    /// Changes come many times a second while dragging; one goes to the
    /// stream at a time, and the newest wins.
    private func areaChanged(_ area: CGRect) {
        guard let session else { return }
        session.area = area
        guard !session.updating else { return }
        session.updating = true
        Task { @MainActor in
            while self.session === session, session.appliedArea != session.area {
                let target = session.area
                Self.configure(session.config, for: target, displayBounds: session.displayBounds,
                               pixelWidth: session.pixelWidth, pixelHeight: session.pixelHeight)
                do {
                    try await session.stream.updateConfiguration(session.config)
                    session.appliedArea = target
                    session.resizes += 1
                } catch {
                    DebugHooks.note("record: resize failed: \(error.localizedDescription)")
                    break
                }
            }
            session.updating = false
            if self.session === session, session.appliedArea == session.area {
                let a = session.area
                DebugHooks.note("record: area \(Int(a.minX)),\(Int(a.minY)) \(Int(a.width))x\(Int(a.height)) pt")
            }
        }
    }

    /// Points `config` at `area`, fitted into the movie's frame: as large
    /// as it goes with its shape kept, in the middle, whole pixels.
    private static func configure(_ config: SCStreamConfiguration, for area: CGRect, displayBounds: CGRect,
                                  pixelWidth: Int, pixelHeight: Int) {
        config.sourceRect = area.offsetBy(dx: -displayBounds.minX, dy: -displayBounds.minY)
        let w = Double(pixelWidth)
        let h = Double(pixelHeight)
        let fit = min(w / Double(area.width), h / Double(area.height))
        let fw = min(w, (Double(area.width) * fit).rounded())
        let fh = min(h, (Double(area.height) * fit).rounded())
        config.destinationRect = CGRect(x: ((w - fw) / 2).rounded(.down), y: ((h - fh) / 2).rounded(.down),
                                        width: fw, height: fh)
    }

    /// Debug hooks: as if the outline had been dragged to `area` (global
    /// top-left points), kept on the recording's screen.
    func debugResize(to area: CGRect) {
        guard let session else {
            DebugHooks.note("record: not recording")
            return
        }
        session.chrome.setArea(area)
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
        /// The area the stream records now, and how often it changed.
        var applied: [Double]?
        var resizes: Int?
    }

    func state() -> State {
        guard let session else {
            return State(recording: false, stopping: isStopping)
        }
        let a = session.area
        let applied = session.appliedArea
        let pill = session.chrome.pillFrame
        return State(
            recording: true, stopping: isStopping,
            area: [a.minX, a.minY, a.width, a.height].map(Double.init),
            display: session.displayID,
            pixels: [session.pixelWidth, session.pixelHeight],
            frames: session.writer.frameCount,
            elapsed: Date().timeIntervalSince(session.started),
            file: session.url.lastPathComponent,
            pill: pill.map { [$0.minX, $0.minY, $0.width, $0.height].map(Double.init) },
            applied: [applied.minX, applied.minY, applied.width, applied.height].map(Double.init),
            resizes: session.resizes)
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

/// What shows while recording: an outline just outside the area, its
/// handles, and a pill with a stop button and the time. None of it is in
/// the video: it lies outside the recorded area (or is left out of the
/// stream by window number).
///
/// The handles (2026-12-27, Ahmed, after trying the first version where
/// every side and corner resized: "only you can change that corner and add
/// two other lines on top and left to expand it's hight or width", "and top
/// right corner should have move icon where i can move the box around"):
/// - a white L bracket on the top left corner: width and height;
/// - a short thick line in the middle of the top side: height;
/// - one in the middle of the left side: width;
/// - a round move button at the top right corner: moves the whole area,
///   same size.
/// The right and bottom sides and the other corners don't resize. Each
/// handle is a small window of its own just outside the area, so clicks
/// inside the area still reach the apps being recorded; the outline's own
/// window takes no mouse. The pill follows the area until it is moved by
/// hand.
@MainActor
final class RecordingChrome {
    var onStop: () -> Void = {}
    /// The area was resized or moved (global top-left points).
    var onResize: (CGRect) -> Void = { _ in }
    var started = Date() {
        didSet { pillView.started = started }
    }

    /// What is recorded: global top-left points.
    private(set) var area: CGRect
    /// The screen the recording is on (AppKit's coordinates); the area
    /// can't be dragged off it.
    private let screenFrame: NSRect
    private let visibleFrame: NSRect
    private let outline: NSPanel
    private var handles: [(panel: NSPanel, part: RecordingHandle)] = []
    private let pill: NSPanel
    private let pillView: RecordingPillView
    /// The pill was dragged by hand: it stays where it was put.
    private var pillMoved = false
    private var timer: Timer?

    /// How far outside the area the outline's line reaches (the line is
    /// never in the video).
    static let rim: CGFloat = 2
    /// How far outside the area a handle can be grabbed.
    static let grip: CGFloat = 8
    /// The smallest area a drag leaves.
    static let minimumSide: CGFloat = 40
    /// The handles (Ahmed: "add like larger border on the corner where it
    /// can be resized ... outside border with 2px distance from the
    /// border"): 3 pt thick, 2 pt outside the outline's line.
    static let handleWidth: CGFloat = 3
    static let handleGap: CGFloat = 2
    /// The bracket's arms, from the area's corner.
    static let bracketArm: CGFloat = 20
    /// The top and left lines.
    static let lineLength: CGFloat = 28
    /// The move button, and its gap from the area's top right corner.
    static let moveSize: CGFloat = 22
    static let moveGap: CGFloat = 4
    static let pillSize = NSSize(width: 92, height: 32)
    static let pillGap: CGFloat = 10

    /// The middle of the handles' line, outside the area.
    static var handleOffset: CGFloat { rim + handleGap + handleWidth / 2 }

    init(area: CGRect, screen: NSScreen) {
        self.area = area
        screenFrame = screen.frame
        visibleFrame = screen.visibleFrame

        outline = Self.panel(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
        outline.ignoresMouseEvents = true

        pill = Self.panel(frame: NSRect(origin: .zero, size: Self.pillSize))
        pill.hasShadow = true
        pillView = RecordingPillView(frame: NSRect(origin: .zero, size: Self.pillSize))
        pill.contentView = pillView

        outline.contentView = RecordingOutlineView(chrome: self)
        for part in RecordingHandle.allCases {
            let panel = Self.panel(frame: NSRect(x: 0, y: 0, width: 10, height: 10))
            panel.ignoresMouseEvents = false
            panel.contentView = RecordingHandleView(part: part, chrome: self)
            handles.append((panel, part))
        }

        pillView.onStop = { [weak self] in self?.onStop() }
        pillView.onMoved = { [weak self] in self?.pillMoved = true }
        layout()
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

    var windowNumbers: [Int] { [outline.windowNumber] + handles.map { $0.panel.windowNumber } + [pill.windowNumber] }
    var pillFrame: CGRect? { pill.isVisible ? AreaSelector.globalTopLeft(pill.frame) : nil }

    /// The area in AppKit's coordinates (bottom left of the main screen).
    var appKitArea: NSRect { AreaSelector.globalTopLeft(area) }  // the same flip both ways

    func show() {
        outline.orderFrontRegardless()
        for handle in handles { handle.panel.orderFrontRegardless() }
        pill.orderFrontRegardless()
        timer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.pillView.needsDisplay = true }
        }
    }

    func close() {
        timer?.invalidate()
        timer = nil
        outline.orderOut(nil)
        for handle in handles { handle.panel.orderOut(nil) }
        pill.orderOut(nil)
    }

    // MARK: Resizing and moving

    /// A handle dragged from `start` (AppKit) by `delta` points: the new
    /// area, whole points, at least `minimumSide`, on the screen. Only the
    /// top and left sides move; the bottom right corner stays.
    func drag(_ sides: RecordingSides, from start: NSRect, by delta: CGVector) {
        var minX = start.minX, maxY = start.maxY
        let bounds = screenFrame
        let least = Self.minimumSide
        if sides.contains(.left) { minX = min(max(start.minX + delta.dx, bounds.minX), start.maxX - least) }
        if sides.contains(.top) { maxY = max(min(start.maxY + delta.dy, bounds.maxY), start.minY + least) }
        let rect = NSRect(x: minX.rounded(), y: start.minY.rounded(),
                          width: (start.maxX - minX).rounded(), height: (maxY - start.minY).rounded())
        setArea(AreaSelector.globalTopLeft(rect))
    }

    /// The move button dragged from `start` (AppKit) by `delta`: the same
    /// size, kept on the screen.
    func move(from start: NSRect, by delta: CGVector) {
        let bounds = screenFrame
        let x = min(max(start.minX + delta.dx, bounds.minX), bounds.maxX - start.width)
        let y = min(max(start.minY + delta.dy, bounds.minY), bounds.maxY - start.height)
        let rect = NSRect(x: x.rounded(), y: y.rounded(), width: start.width, height: start.height)
        setArea(AreaSelector.globalTopLeft(rect))
    }

    /// Moves the outline and its handles (and the pill, unless it was
    /// moved by hand) to `newArea`, global top-left points, kept on the
    /// screen, and tells the recorder.
    func setArea(_ newArea: CGRect) {
        let bounds = AreaSelector.globalTopLeft(screenFrame)
        var rect = newArea.intersection(bounds)
        guard !rect.isNull else { return }
        rect = CGRect(x: rect.minX.rounded(), y: rect.minY.rounded(),
                      width: max(Self.minimumSide, rect.width.rounded()),
                      height: max(Self.minimumSide, rect.height.rounded()))
        rect.origin.x = min(rect.minX, bounds.maxX - rect.width)
        rect.origin.y = min(rect.minY, bounds.maxY - rect.height)
        guard rect != area else { return }
        area = rect
        layout()
        onResize(rect)
    }

    /// Where each handle is drawn and grabbed, in AppKit's coordinates.
    @MainActor
    struct Layout {
        let area: NSRect
        /// The bracket's corner and arm length (from that corner).
        let bracketCorner: NSPoint
        let bracketArm: CGFloat
        /// The top line from x0 to x1 at y, the left line from y0 to y1 at x.
        let top: (x0: CGFloat, x1: CGFloat, y: CGFloat)
        let left: (y0: CGFloat, y1: CGFloat, x: CGFloat)
        let move: NSRect

        init(area a: NSRect, screen: NSRect) {
            area = a
            let off = RecordingChrome.handleOffset
            bracketCorner = NSPoint(x: a.minX - off, y: a.maxY + off)
            bracketArm = min(RecordingChrome.bracketArm, a.width / 3, a.height / 3) + off
            let horizontal = min(RecordingChrome.lineLength, a.width / 3)
            top = (a.midX - horizontal / 2, a.midX + horizontal / 2, a.maxY + off)
            let vertical = min(RecordingChrome.lineLength, a.height / 3)
            left = (a.midY - vertical / 2, a.midY + vertical / 2, a.minX - off)
            // Above the top right corner, its right edge with the area's;
            // inside the corner when there is no room above.
            let size = RecordingChrome.moveSize
            let gap = RecordingChrome.moveGap
            var y = a.maxY + gap
            if y + size > screen.maxY { y = a.maxY - gap - size }
            move = NSRect(x: a.maxX - size, y: y, width: size, height: size)
        }

        /// The window a handle takes the mouse in.
        func frame(of part: RecordingHandle) -> NSRect {
            let g = RecordingChrome.grip
            let slack: CGFloat = 4
            switch part {
            case .cornerAcross:
                return NSRect(x: area.minX - g, y: area.maxY, width: g + bracketArm - RecordingChrome.handleOffset + slack,
                              height: g)
            case .cornerDown:
                let arm = bracketArm - RecordingChrome.handleOffset + slack
                return NSRect(x: area.minX - g, y: area.maxY - arm, width: g, height: arm)
            case .top:
                return NSRect(x: top.x0 - slack, y: area.maxY, width: top.x1 - top.x0 + 2 * slack, height: g)
            case .left:
                return NSRect(x: area.minX - g, y: left.y0 - slack, width: g, height: left.y1 - left.y0 + 2 * slack)
            case .move:
                return move
            }
        }
    }

    var layoutNow: Layout { Layout(area: appKitArea, screen: screenFrame) }

    private func layout() {
        let now = layoutNow
        let reach = Self.grip + Self.moveGap + Self.moveSize
        outline.setFrame(now.area.insetBy(dx: -reach, dy: -reach), display: true)
        outline.contentView?.needsDisplay = true
        for handle in handles {
            handle.panel.setFrame(now.frame(of: handle.part), display: true)
            handle.panel.contentView?.needsDisplay = true
        }
        if !pillMoved { placePill() }
    }

    /// The pill: under the area, else over it, else inside its bottom.
    private func placePill() {
        let frame = appKitArea
        let visible = visibleFrame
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
        pill.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }
}

/// The parts of the outline that take the mouse.
enum RecordingHandle: CaseIterable {
    /// The top left bracket's two arms.
    case cornerAcross, cornerDown
    case top, left
    case move

    var sides: RecordingSides {
        switch self {
        case .cornerAcross, .cornerDown: return [.left, .top]
        case .top: return .top
        case .left: return .left
        case .move: return []
        }
    }
}

struct RecordingSides: OptionSet {
    let rawValue: Int
    static let left = RecordingSides(rawValue: 1)
    static let right = RecordingSides(rawValue: 2)
    static let top = RecordingSides(rawValue: 4)
    static let bottom = RecordingSides(rawValue: 8)
}

private final class RecordingPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Draws the outline (a white line with a dark edge 2 pt outside the
/// area, as the area selector draws its rectangle), the bracket, the two
/// lines and the move button. Its window takes no mouse.
private final class RecordingOutlineView: NSView {
    private weak var chrome: RecordingChrome?

    init(chrome: RecordingChrome) {
        self.chrome = chrome
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("RecordingOutlineView is created in code")
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let window, let chrome else { return }
        let origin = window.frame.origin
        func local(_ p: NSPoint) -> NSPoint { NSPoint(x: p.x - origin.x, y: p.y - origin.y) }
        let now = chrome.layoutNow
        let rim = RecordingChrome.rim

        let line = now.area.insetBy(dx: -rim, dy: -rim).offsetBy(dx: -origin.x, dy: -origin.y)
        let outer = NSBezierPath(rect: line.insetBy(dx: 0.5, dy: 0.5))
        outer.lineWidth = 1
        NSColor.black.withAlphaComponent(0.55).setStroke()
        outer.stroke()
        let inner = NSBezierPath(rect: line.insetBy(dx: 1.5, dy: 1.5))
        inner.lineWidth = 1
        NSColor.white.withAlphaComponent(0.9).setStroke()
        inner.stroke()

        // The bracket and the two lines, a dark edge around the white.
        let handles = NSBezierPath()
        let c = now.bracketCorner
        handles.move(to: local(NSPoint(x: c.x + now.bracketArm, y: c.y)))
        handles.line(to: local(c))
        handles.line(to: local(NSPoint(x: c.x, y: c.y - now.bracketArm)))
        handles.move(to: local(NSPoint(x: now.top.x0, y: now.top.y)))
        handles.line(to: local(NSPoint(x: now.top.x1, y: now.top.y)))
        handles.move(to: local(NSPoint(x: now.left.x, y: now.left.y0)))
        handles.line(to: local(NSPoint(x: now.left.x, y: now.left.y1)))
        handles.lineJoinStyle = .miter
        handles.lineCapStyle = .butt
        handles.lineWidth = RecordingChrome.handleWidth + 1.5
        NSColor.black.withAlphaComponent(0.55).setStroke()
        handles.stroke()
        handles.lineWidth = RecordingChrome.handleWidth
        NSColor.white.setStroke()
        handles.stroke()

        // The move button: a dark circle with the four-way arrows.
        let move = now.move.offsetBy(dx: -origin.x, dy: -origin.y)
        let circle = NSBezierPath(ovalIn: move.insetBy(dx: 0.5, dy: 0.5))
        NSColor(white: 0.16, alpha: 0.96).setFill()
        circle.fill()
        NSColor.white.withAlphaComponent(0.3).setStroke()
        circle.lineWidth = 1
        circle.stroke()
        let config = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
            .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
        if let symbol = NSImage(systemSymbolName: "arrow.up.and.down.and.arrow.left.and.right",
                                accessibilityDescription: "Move")?.withSymbolConfiguration(config) {
            let size = symbol.size
            symbol.draw(in: NSRect(x: move.midX - size.width / 2, y: move.midY - size.height / 2,
                                   width: size.width, height: size.height))
        }
    }
}

/// One handle: takes the mouse over its small window (nearly clear, so
/// the window server gives it the mouse), shows the pointer for what it
/// does, and resizes or moves the area when dragged.
private final class RecordingHandleView: NSView {
    let part: RecordingHandle
    private weak var chrome: RecordingChrome?
    private var dragging = false
    private var dragStart = NSPoint.zero
    private var dragArea = NSRect.zero

    init(part: RecordingHandle, chrome: RecordingChrome) {
        self.part = part
        self.chrome = chrome
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
        toolTip = part == .move ? "Move the area" : "Resize the area"
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .mouseMoved, .activeAlways, .inVisibleRect,
                                                 .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("RecordingHandleView is created in code")
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }

    private var cursor: NSCursor {
        if part == .move { return dragging ? .closedHand : .openHand }
        return RecordingCursors.cursor(for: part.sides)
    }

    override func cursorUpdate(with event: NSEvent) { cursor.set() }
    override func mouseEntered(with event: NSEvent) { cursor.set() }
    override func mouseMoved(with event: NSEvent) { cursor.set() }

    override func mouseExited(with event: NSEvent) {
        if !dragging { NSCursor.arrow.set() }
    }

    override func mouseDown(with event: NSEvent) {
        guard let chrome else { return }
        dragging = true
        dragStart = NSEvent.mouseLocation
        dragArea = chrome.appKitArea
        cursor.set()
    }

    override func mouseDragged(with event: NSEvent) {
        guard dragging, let chrome else { return }
        let now = NSEvent.mouseLocation
        let delta = CGVector(dx: now.x - dragStart.x, dy: now.y - dragStart.y)
        if part == .move {
            chrome.move(from: dragArea, by: delta)
        } else {
            chrome.drag(part.sides, from: dragArea, by: delta)
        }
        cursor.set()
    }

    override func mouseUp(with event: NSEvent) {
        dragging = false
        if let window, window.frame.contains(NSEvent.mouseLocation) {
            cursor.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    override func draw(_ dirtyRect: NSRect) {
        // Nearly clear, so the window server gives this window the mouse
        // (fully clear pixels pass clicks on). The outline's view draws
        // what shows.
        NSColor.black.withAlphaComponent(0.01).setFill()
        bounds.fill()
    }
}

/// Resize pointers for the outline's sides and corners. AppKit has no
/// diagonal ones before macOS 15, so those are drawn here.
@MainActor
enum RecordingCursors {
    static func cursor(for sides: RecordingSides) -> NSCursor {
        let horizontal = sides.contains(.left) || sides.contains(.right)
        let vertical = sides.contains(.top) || sides.contains(.bottom)
        if horizontal && vertical {
            // Top left and bottom right share one; the other two the other.
            let falling = (sides.contains(.left) && sides.contains(.top))
                || (sides.contains(.right) && sides.contains(.bottom))
            return falling ? fallingDiagonal : risingDiagonal
        }
        if horizontal { return .resizeLeftRight }
        if vertical { return .resizeUpDown }
        return .arrow
    }

    /// ↖↘
    private static let fallingDiagonal = diagonal(rising: false)
    /// ↗↙
    private static let risingDiagonal = diagonal(rising: true)

    private static func diagonal(rising: Bool) -> NSCursor {
        let size: CGFloat = 18
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { _ in
            // From one corner to the other, with an arrowhead at each end.
            let a = rising ? NSPoint(x: 3, y: 3) : NSPoint(x: 3, y: size - 3)
            let b = rising ? NSPoint(x: size - 3, y: size - 3) : NSPoint(x: size - 3, y: 3)
            func arrow() -> NSBezierPath {
                let path = NSBezierPath()
                path.move(to: a)
                path.line(to: b)
                let dx = b.x - a.x, dy = b.y - a.y
                let length = (dx * dx + dy * dy).squareRoot()
                let ux = dx / length, uy = dy / length
                let head: CGFloat = 5
                for (tip, sign) in [(a, CGFloat(1)), (b, CGFloat(-1))] {
                    let back = NSPoint(x: tip.x + sign * ux * head, y: tip.y + sign * uy * head)
                    path.move(to: NSPoint(x: back.x - uy * head * 0.8, y: back.y + ux * head * 0.8))
                    path.line(to: tip)
                    path.line(to: NSPoint(x: back.x + uy * head * 0.8, y: back.y - ux * head * 0.8))
                }
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                return path
            }
            let outline = arrow()
            outline.lineWidth = 4
            NSColor.white.setStroke()
            outline.stroke()
            let line = arrow()
            line.lineWidth = 1.6
            NSColor.black.setStroke()
            line.stroke()
            return true
        }
        return NSCursor(image: image, hotSpot: NSPoint(x: size / 2, y: size / 2))
    }
}

/// A dark capsule: a red stop button and the time since the start. A
/// press elsewhere on it moves it.
private final class RecordingPillView: NSView {
    var onStop: () -> Void = {}
    /// Dragged by hand: it then stays put when the area is resized.
    var onMoved: () -> Void = {}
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
            onMoved()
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
