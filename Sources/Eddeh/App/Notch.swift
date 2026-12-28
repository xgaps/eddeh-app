import AppKit
import Combine
import CoreMediaIO
import SwiftUI

/// The camera housing at the top of a MacBook screen, in screen coordinates.
struct NotchGeometry: Equatable {
    let screenID: CGDirectDisplayID
    let screenFrame: NSRect
    /// The notch itself: centered, flush with the top of the screen.
    let rect: NSRect

    /// nil on screens without a notch (an external display, older Macs).
    @MainActor
    static func of(_ screen: NSScreen) -> NotchGeometry? {
        let height = screen.safeAreaInsets.top
        guard height > 0, let id = screen.displayID,
              let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea else { return nil }
        let frame = screen.frame
        let width = frame.width - left.width - right.width
        guard width > 40 else { return nil }
        let rect = NSRect(x: frame.minX + left.width, y: frame.maxY - height, width: width, height: height)
        return NotchGeometry(screenID: id, screenFrame: frame, rect: rect)
    }
}

/// Whether any camera is in use, by any app. CoreMediaIO's "running
/// somewhere" flag, checked every 2 s; no camera permission needed. It
/// lights the menu bar arrow's green dot. The notch showed it too (a
/// green camera and the call's time beside it) until Ahmed took that out
/// on 2026-12-11.
/// Camlight's mirror doesn't count: it isn't a call, so the state stays
/// as it was before the mirror opened. Camlight (the Mirror's own app,
/// xgaps/camlight) says what its camera is on for with the distributed
/// notification `io.camlight.camera`, whose object is one word: "mirror"
/// (again every second while it lasts), "call" (an app reads Camlight's
/// camera, which counts like any call) or "off". Its end is CameraSignal
/// in Camlight: keep the two in step.
@MainActor
final class CameraWatch: ObservableObject {
    static let shared = CameraWatch()

    /// When the camera turned on; nil while it's off.
    @Published private(set) var since: Date?
    /// Debug hook: force on or off; nil follows the hardware.
    var override: Bool? { didSet { check() } }
    private var timer: Timer?
    private var camlightObserver: NSObjectProtocol?
    /// When Camlight last said its camera is on for the mirror only.
    private var mirrorSaid = Date.distantPast
    /// "mirror" is believed this long after it was last said, so a
    /// Camlight that quit or crashed doesn't hide a call for good.
    private static let mirrorTrust: TimeInterval = 3

    private init() {
        camlightObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("io.camlight.camera"), object: nil, queue: .main
        ) { note in
            guard let word = note.object as? String else { return }
            Task { @MainActor in CameraWatch.shared.camlightSaid(word) }
        }
        check()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            Task { @MainActor in CameraWatch.shared.check() }
        }
    }

    private func camlightSaid(_ word: String) {
        if word == "mirror" {
            mirrorSaid = Date()
        } else {
            // "call" or "off": the mirror no longer explains the camera.
            mirrorSaid = .distantPast
            check()
        }
    }

    /// For the debug hooks: Camlight's mirror explains the camera right now.
    var mirrorHolds: Bool { Date().timeIntervalSince(mirrorSaid) < Self.mirrorTrust }

    func check() {
        if override == nil, mirrorHolds { return }
        let on = override ?? Self.anyCameraRunning()
        if on, since == nil { since = Date() }
        if !on, since != nil { since = nil }
    }

    nonisolated static func anyCameraRunning() -> Bool {
        var address = CMIOObjectPropertyAddress(
            mSelector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices),
            mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
            mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
        let system = CMIOObjectID(kCMIOObjectSystemObject)
        var size: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(system, &address, 0, nil, &size) == noErr, size > 0 else { return false }
        var devices = [CMIOObjectID](repeating: 0, count: Int(size) / MemoryLayout<CMIOObjectID>.size)
        var used: UInt32 = 0
        guard CMIOObjectGetPropertyData(system, &address, 0, nil, size, &used, &devices) == noErr else { return false }
        for device in devices {
            var running = CMIOObjectPropertyAddress(
                mSelector: CMIOObjectPropertySelector(kCMIODevicePropertyDeviceIsRunningSomewhere),
                mScope: CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal),
                mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
            var value: UInt32 = 0
            var got: UInt32 = 0
            let status = CMIOObjectGetPropertyData(device, &running, 0, nil, UInt32(MemoryLayout<UInt32>.size), &got, &value)
            if status == noErr, value != 0 { return true }
        }
        return false
    }
}

/// A confirmation shown in the notch for a moment (what the HUD toast
/// shows on screens without one).
struct NotchFlash: Equatable {
    let id = UUID()
    let message: String
    let symbol: String
    let imageURL: URL?
    let swatch: NSColor?

    /// What the circle shows for it: a new confirmation with the same icon
    /// (a brightness key held down) keeps the icon as it is.
    var iconKey: String { swatch != nil ? "swatch" : symbol }
}

/// Where the dimmed Eddeh mark rests beside the notch. The screen has no
/// pixels behind the camera housing, so nothing drawn inside the notch's
/// own rect can be seen: the mark needs black of its own beside it.
enum NotchMark: String {
    /// A black circle left of the notch, joined to it by a thin neck.
    case drop
    /// The same circle with a small gap and no neck.
    case bubble
    /// An ear on the notch's left with the mark in it.
    case left
    /// An ear on each side: the mark left, a caret right on hover.
    case both
    /// No mark; the notch is invisible at rest.
    case off

    private static let key = "NotchMark"

    static var saved: NotchMark {
        get { UserDefaults.standard.string(forKey: key).flatMap(NotchMark.init(rawValue:)) ?? .drop }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: key) }
    }

    var isCircle: Bool { self == .drop || self == .bubble }
}

/// How far something reaches past the notch: to the left, to the right,
/// and below it.
struct NotchReach: Equatable {
    var left: CGFloat = 0
    var right: CGFloat = 0
    var down: CGFloat = 0

    /// The larger of the two, side by side.
    func union(_ other: NotchReach) -> NotchReach {
        NotchReach(left: max(left, other.left), right: max(right, other.right), down: max(down, other.down))
    }
}

/// The resting mark's measures. Outside the model, so a shape's path (not
/// on the main actor) can read them.
enum NotchLook {
    /// The ear the mark sits in (`left`, `both`).
    static let markEar: CGFloat = 24
    /// The mark, and its gap to the notch's edge in an ear.
    static let markSize: CGFloat = 12
    static let markGap: CGFloat = 5
    /// How bright the mark is until the pointer is on the notch.
    static let markDim: Double = 0.38
    /// The circle the mark rests in (`drop`, `bubble`): its size, how much
    /// larger it is under the pointer, and its gap to the notch's edge.
    static let circleSize: CGFloat = 24
    static let circleHover: CGFloat = 2
    static let dropGap: CGFloat = 9
    static let bubbleGap: CGFloat = 6
}

/// What the notch window draws.
@MainActor
final class NotchModel: ObservableObject {
    @Published var notchSize = CGSize(width: 185, height: 32)
    @Published var hovering = false
    @Published var panelOpen = false
    @Published var flash: NotchFlash?
    @Published var mark = NotchMark.saved
    /// With the circle, whether a confirmation's words still show right of
    /// the notch (on unless the debug hook turned them off, to compare).
    @Published var flashText = UserDefaults.standard.object(forKey: NotchModel.flashTextKey) as? Bool ?? true
    static let flashTextKey = "NotchFlashText"

    /// The hover hint grows the notch this much on each side and down.
    static let hintGrowth = CGSize(width: 6, height: 4)
    /// What shows beside the camera.
    enum Content: Equatable {
        case nothing, flash, mark
    }

    var content: Content {
        if panelOpen { return .nothing }
        if flash != nil { return .flash }
        return mark == .off ? .nothing : .mark
    }

    /// The circle beside the notch is there: at rest, and through a
    /// confirmation, whose icon it shows in the mark's place.
    var circleShows: Bool { !panelOpen && mark.isCircle }

    /// The notch's own black shape: how far it reaches past the notch.
    var ears: NotchReach {
        if panelOpen { return NotchReach() }
        if let flash {
            if !circleShows {
                let ear = flashEar(flash)
                return NotchReach(left: ear, right: ear)
            }
            // The icon is in the circle: only the words need room.
            if flashText { return NotchReach(right: flashWordsEar(flash)) }
        }
        var ears = NotchReach()
        if !mark.isCircle {
            if mark != .off { ears.left = NotchLook.markEar }
            if mark == .both { ears.right = NotchLook.markEar }
        }
        // The little expand under the pointer, in every state (Ahmed's
        // numbers; with the circle it stays: he missed it at once).
        if hovering {
            ears.left += Self.hintGrowth.width
            ears.right += Self.hintGrowth.width
            ears.down = Self.hintGrowth.height
        }
        return ears
    }

    /// The circle's box: from the notch's left edge to the circle's far
    /// side at its largest.
    var circleBox: CGFloat {
        (mark == .bubble ? NotchLook.bubbleGap : NotchLook.dropGap) + NotchLook.circleSize + NotchLook.circleHover / 2
    }

    /// Everything drawn, the circle included: what the window has to cover.
    var reach: NotchReach {
        var reach = ears
        // The circle sits past the notch's own edge, wherever that is.
        if circleShows { reach.left += circleBox }
        return reach
    }

    var shapeSize: CGSize {
        let reach = reach
        return CGSize(width: notchSize.width + reach.left + reach.right, height: notchSize.height + reach.down)
    }

    func flashEar(_ flash: NotchFlash) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let text = min((flash.message as NSString).size(withAttributes: [.font: font]).width, 320)
        let icon: CGFloat = flash.imageURL != nil ? 34 : 16
        return ceil(max(text, icon)) + 28
    }

    /// The right side when the icon is in the circle: the words, and a
    /// capture's thumbnail before them (too small to read in the circle).
    func flashWordsEar(_ flash: NotchFlash) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 12, weight: .medium)
        let text = min((flash.message as NSString).size(withAttributes: [.font: font]).width, 320)
        let thumbnail: CGFloat = flash.swatch == nil && flash.imageURL != nil ? 34 + 8 : 0
        return ceil(text) + thumbnail + 28
    }

    /// The widest a side ever gets (the longest confirmation), and the
    /// tallest the shape gets: the size of the canvas the view draws in.
    static let widestEar: CGFloat = 400
    var canvasSize: CGSize {
        CGSize(width: notchSize.width + 2 * Self.widestEar, height: notchSize.height + Self.hintGrowth.height + 4)
    }
}

/// The notch window: at rest a black circle joined to the notch with the
/// dimmed Eddeh mark (or an ear, or nothing, see NotchMark), brighter and
/// a little larger on hover. A confirmation turns the circle's mark into
/// its icon for a moment, with its words right of the camera. A click opens Eddeh's panel out of the notch; a click
/// while it's open closes it. Only on a screen with a notch.
@MainActor
final class NotchController: NSObject {
    private(set) static var shared: NotchController?

    let model = NotchModel()
    private(set) var geometry: NotchGeometry?
    var onClick: () -> Void = {}
    /// Files are being dragged over the notch; then, dropped on it.
    var onFileDrag: () -> Void = {}
    var onFileDrop: ([URL]) -> Void = { _ in }

    private var window: NotchWindow?
    private var hosting: NSView?
    private var shownReach = NotchReach()
    private var shrinkTask: Task<Void, Never>?
    private var flashTask: Task<Void, Never>?
    private var flashAction: (() -> Void)?

    override init() {
        super.init()
        Self.shared = self
        NotificationCenter.default.addObserver(
            self, selector: #selector(screensChanged),
            name: NSApplication.didChangeScreenParametersNotification, object: nil)
        rebuild()
    }

    /// The screen with the notch, if one is connected.
    var screen: NSScreen? {
        guard let geometry else { return nil }
        return NSScreen.screens.first { $0.displayID == geometry.screenID }
    }

    /// Whether confirmations for this screen go in the notch.
    func flashes(on screen: NSScreen?) -> Bool {
        guard let geometry, let id = screen?.displayID else { return false }
        return id == geometry.screenID
    }

    /// With `onClick`, a click on the notch while the confirmation shows
    /// runs it in place of opening the panel ("Copied · click to mark up"),
    /// and the confirmation stays while the pointer is on the notch.
    func flash(_ message: String, symbol: String, imageURL: URL?, swatch: NSColor?, duration: TimeInterval,
               onClick: (() -> Void)? = nil) {
        model.flash = NotchFlash(message: message, symbol: symbol, imageURL: imageURL, swatch: swatch)
        flashAction = onClick
        updateFrame()
        flashTask?.cancel()
        flashTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(duration * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            while self.flashAction != nil, self.model.hovering {
                try? await Task.sleep(nanoseconds: 200_000_000)
                guard !Task.isCancelled else { return }
            }
            self.endFlash()
        }
    }

    private func endFlash() {
        flashTask?.cancel()
        flashTask = nil
        flashAction = nil
        model.flash = nil
        updateFrame()
    }

    /// A click on the notch: the showing confirmation's own action if it
    /// has one, else the panel.
    func clicked() {
        if model.flash != nil, let action = flashAction {
            endFlash()
            action()
        } else {
            onClick()
        }
    }

    /// Whether a click on the notch would now run a confirmation's action.
    var flashIsClickable: Bool { model.flash != nil && flashAction != nil }

    func setPanelOpen(_ open: Bool) {
        model.panelOpen = open
        if open {
            // A confirmation would sit on top of the open panel.
            flashTask?.cancel()
            flashAction = nil
            model.flash = nil
        }
        updateFrame()
    }

    func setHovering(_ hovering: Bool) {
        guard model.hovering != hovering else { return }
        model.hovering = hovering
        updateFrame()
    }

    /// Where the dimmed mark rests; kept for the next launch.
    func setMark(_ mark: NotchMark) {
        NotchMark.saved = mark
        model.mark = mark
        updateFrame()
    }

    @objc private func screensChanged() {
        rebuild()
    }

    private func rebuild() {
        let found = NSScreen.screens.compactMap { NotchGeometry.of($0) }.first
        geometry = found
        guard let found else {
            window?.orderOut(nil)
            return
        }
        model.notchSize = found.rect.size
        let window = self.window ?? makeWindow()
        self.window = window
        shownReach = NotchReach()
        updateFrame()
        window.orderFrontRegardless()
    }

    private func makeWindow() -> NotchWindow {
        let window = NotchWindow()
        let tracking = NotchTrackingView(frame: NSRect(x: 0, y: 0, width: 200, height: 40))
        tracking.onHover = { [weak self] inside in self?.setHovering(inside) }
        tracking.onClick = { [weak self] in self?.clicked() }
        tracking.onFileDrag = { [weak self] in self?.onFileDrag() }
        tracking.onFileDrop = { [weak self] urls in self?.onFileDrop(urls) }
        tracking.registerForDraggedTypes([.fileURL])
        // The view draws in a canvas of one size whose middle stays on the
        // notch's middle (see place): the window around it changes size and
        // side, and only clips it.
        let hosting = NSHostingView(rootView: NotchView(model: model))
        hosting.sizingOptions = []
        hosting.autoresizingMask = []
        tracking.addSubview(hosting)
        self.hosting = hosting
        window.contentView = tracking
        return window
    }

    /// The window is as big as the shape. While the shape grows it takes the
    /// new size at once; while it shrinks it keeps the old size until the
    /// animation is over, so nothing is cut off.
    private func updateFrame() {
        guard window != nil, geometry != nil else { return }
        let target = model.reach
        place(shownReach.union(target))
        shownReach = target
        shrinkTask?.cancel()
        shrinkTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled, let self else { return }
            self.place(self.model.reach)
        }
    }

    private func place(_ reach: NotchReach) {
        guard let window, let geometry else { return }
        let notch = geometry.rect
        let minX = (notch.minX - reach.left).rounded()
        let maxX = (notch.maxX + reach.right).rounded()
        let height = notch.height + reach.down
        let frame = NSRect(x: minX, y: geometry.screenFrame.maxY - height, width: maxX - minX, height: height)
        if frame != window.frame { window.setFrame(frame, display: false) }
        // The canvas: its middle on the notch's middle, its top at the
        // top of the screen, wherever the window's edges are.
        let canvas = model.canvasSize
        let host = NSRect(x: notch.midX - frame.minX - canvas.width / 2, y: frame.height - canvas.height,
                          width: canvas.width, height: canvas.height)
        if hosting?.frame != host { hosting?.frame = host }
        window.displayIfNeeded()
    }

    /// For the debug hooks.
    var windowFrame: NSRect? { window?.frame }
}

/// Above the menu bar and the panel, never key, on every Space.
private final class NotchWindow: NSPanel {
    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 200, height: 32),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("NotchWindow is created in code")
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    /// The notch sits in the menu bar; don't let AppKit push the window down.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Takes every mouse event in the window: hover in and out, and clicks.
private final class NotchTrackingView: NSView {
    var onHover: (Bool) -> Void = { _ in }
    var onClick: () -> Void = {}
    private var area: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        self.area = area
    }

    override func hitTest(_ point: NSPoint) -> NSView? {
        frame.contains(point) ? self : nil
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func mouseEntered(with event: NSEvent) { onHover(true) }
    override func mouseExited(with event: NSEvent) { onHover(false) }
    override func mouseDown(with event: NSEvent) { onClick() }

    // Files dragged from Finder or another app, for Send.
    var onFileDrag: () -> Void = {}
    var onFileDrop: ([URL]) -> Void = { _ in }

    private func files(_ sender: NSDraggingInfo) -> [URL] {
        let found = sender.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (found as? [URL]) ?? []
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard !files(sender).isEmpty else { return [] }
        onFileDrag()
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        files(sender).isEmpty ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let urls = files(sender)
        guard !urls.isEmpty else { return false }
        onFileDrop(urls)
        return true
    }
}

/// Black, flush with the top of the screen, round at the bottom.
struct NotchShape: Shape {
    var radius: CGFloat

    var animatableData: CGFloat {
        get { radius }
        set { radius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let r = min(radius, rect.width / 2, rect.height)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r), control: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// The app icon's 2 × 2 keys, the top-right one sky blue.
struct EddehMark: View {
    var size: CGFloat = 13

    var body: some View {
        let key = size * 6 / 14, gap = size * 2 / 14
        VStack(spacing: gap) {
            HStack(spacing: gap) {
                RoundedRectangle(cornerRadius: key * 0.2).fill(Color.white).frame(width: key, height: key)
                RoundedRectangle(cornerRadius: key * 0.2).fill(Color(nsColor: MenuBarIcon.lit)).frame(width: key, height: key)
            }
            HStack(spacing: gap) {
                RoundedRectangle(cornerRadius: key * 0.2).fill(Color.white).frame(width: key, height: key)
                RoundedRectangle(cornerRadius: key * 0.2).fill(Color.white).frame(width: key, height: key)
            }
        }
        .accessibilityHidden(true)
    }
}

private struct NotchView: View {
    @ObservedObject var model: NotchModel
    /// The circle shrinks into the notch's edge and grows out of it. It
    /// goes quicker than it comes: on the shape's spring the dim mark was
    /// still there 0.25 s later, over the opening panel's black or beside
    /// a confirmation's icon.
    static let circleInOut = AnyTransition.scale(scale: 0.4, anchor: .trailing).combined(with: .opacity)

    /// The canvas is centered on the notch (see NotchController.place). The
    /// shape and what sits beside the camera are laid out around that
    /// middle: a left side as wide as the shape reaches left, the notch,
    /// a right side as wide as it reaches right.
    var body: some View {
        let ears = model.ears
        let notch = model.notchSize
        let height = notch.height + ears.down
        let grown = ears.down > 0 || ears.left + ears.right > 60
        let content = model.content
        ZStack(alignment: .top) {
            // What sits beside the camera is cut to the black shape as it
            // is on screen. The words are laid out where they end up at
            // once, while the shape gets there on its spring: without the
            // cut a confirmation's words showed on the menu bar for about
            // 150 ms as it came and as it went. (A `.clipped()` on the
            // right side alone didn't do it: that side is 0 pt wide at
            // rest, and its cut went to the full width at once.)
            // The cut is on the content alone, so the black's own edge is
            // drawn once, as it always was.
            ZStack(alignment: .top) {
                NotchShape(radius: grown ? 13 : 10)
                    .fill(Color.black)
                HStack(spacing: 0) {
                    left(content)
                        .frame(width: ears.left, alignment: .trailing)
                    Color.clear.frame(width: notch.width)
                    right(content)
                        .frame(width: ears.right, alignment: .leading)
                }
                .frame(height: height)
                .opacity(model.panelOpen ? 0 : 1)
                .clipShape(NotchShape(radius: grown ? 13 : 10))
            }
            .frame(width: notch.width + ears.left + ears.right, height: height)
            // Reaching further on one side moves the whole shape that way.
            .offset(x: (ears.right - ears.left) / 2)
            // The circle's box, its right edge on the black shape's left
            // edge, moving out with it when the notch expands under the
            // pointer; the clear half keeps the pair centered on the notch.
            // The circle comes out of the notch and goes back into it: the
            // box is laid out where it is drawn and the offset comes after,
            // so the transition's trailing anchor is the notch's edge.
            // With the circle itself offset, the anchor was the canvas's
            // middle, and the mark slid 80 pt across the opening panel.
            HStack(spacing: 0) {
                ZStack {
                    if model.circleShows {
                        NotchCircle(joined: model.mark == .drop, lit: model.hovering, flash: model.flash)
                            .transition(.asymmetric(insertion: Self.circleInOut,
                                                    removal: Self.circleInOut.animation(.easeOut(duration: 0.14))))
                    }
                }
                .frame(width: model.circleBox, height: notch.height)
                Color.clear.frame(width: notch.width + model.circleBox, height: notch.height)
            }
            .offset(x: -ears.left)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .foregroundColor(.white)
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: ears)
        .animation(.spring(response: 0.38, dampingFraction: 0.84), value: content)
        .animation(.easeOut(duration: 0.2), value: model.flash)
        .environment(\.colorScheme, .dark)
    }

    /// A confirmation hugs the camera: its icon at the left side's inner
    /// edge, its text from the right side's inner edge. The resting mark
    /// keeps its distance to the notch's edge, so it stays put while the
    /// shape grows on hover.
    @ViewBuilder
    private func left(_ content: NotchModel.Content) -> some View {
        switch content {
        case .flash:
            // With the circle, the icon is in the circle.
            if let flash = model.flash, !model.circleShows {
                Group {
                    if let swatch = flash.swatch {
                        Circle()
                            .fill(Color(nsColor: swatch))
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
                            .frame(width: 14, height: 14)
                    } else if let url = flash.imageURL {
                        Color.clear
                            .frame(width: 34, height: 22)
                            .overlay(ThumbnailView(url: url))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    } else {
                        Image(systemName: flash.symbol).font(.system(size: 13, weight: .semibold))
                    }
                }
                .padding(.horizontal, 14)
            }
        case .mark:
            if !model.mark.isCircle {
                EddehMark(size: NotchLook.markSize)
                    .opacity(model.hovering ? 1 : NotchLook.markDim)
                    .padding(.trailing, NotchLook.markGap)
            }
        case .nothing:
            EmptyView()
        }
    }

    @ViewBuilder
    private func right(_ content: NotchModel.Content) -> some View {
        switch content {
        case .flash:
            if let flash = model.flash, model.flashText || !model.circleShows {
                HStack(spacing: 8) {
                    if model.circleShows, flash.swatch == nil, let url = flash.imageURL {
                        Color.clear
                            .frame(width: 34, height: 22)
                            .overlay(ThumbnailView(url: url))
                            .clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                    Text(flash.message)
                        .font(.system(size: 12, weight: .medium))
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                .padding(.horizontal, 14)
            }
        case .mark:
            // Only with an ear on the right too.
            if model.mark == .both, model.hovering {
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundColor(Color(white: 0.6))
                    .padding(.leading, NotchLook.markGap + 2)
            }
        case .nothing:
            EmptyView()
        }
    }

}

/// The resting mark in its black circle left of the notch, drawn in a box
/// whose right edge is the notch's left edge. While a confirmation shows,
/// the mark turns into its icon (Ahmed, 2026-12-11: "let's make the
/// attached icon animate to change to that icon's action temperoraly"),
/// and back when it ends: one shrinks away as the other grows in.
private struct NotchCircle: View {
    let joined: Bool
    let lit: Bool
    let flash: NotchFlash?

    static let swap = AnyTransition.scale(scale: 0.3).combined(with: .opacity)

    var body: some View {
        // The circle is at its hover size while it says something.
        let large = lit || flash != nil
        let grow = large ? NotchLook.circleHover / 2 : 0
        let gap = joined ? NotchLook.dropGap : NotchLook.bubbleGap
        ZStack(alignment: .trailing) {
            NotchDrop(radius: NotchLook.circleSize / 2 + grow, gap: gap,
                      neck: joined ? (large ? 6.5 : 5.5) : 0, pinch: large ? 3.6 : 2.8)
                .fill(Color.black)
            ZStack {
                if let flash {
                    icon(flash)
                        .id(flash.iconKey)
                        .transition(Self.swap)
                } else {
                    EddehMark(size: NotchLook.markSize)
                        .opacity(lit ? 1 : NotchLook.markDim)
                        .transition(Self.swap)
                }
            }
            .frame(width: NotchLook.circleSize, height: NotchLook.circleSize)
            .padding(.trailing, gap)
            .animation(.spring(response: 0.34, dampingFraction: 0.66), value: flash?.iconKey)
        }
    }

    /// The confirmation's icon at the mark's size: its color for a picked
    /// color, else its symbol (a capture's thumbnail goes with the words).
    @ViewBuilder
    private func icon(_ flash: NotchFlash) -> some View {
        if let swatch = flash.swatch {
            Circle()
                .fill(Color(nsColor: swatch))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.35), lineWidth: 0.5))
                .frame(width: 13, height: 13)
        } else {
            Image(systemName: flash.symbol)
                .resizable()
                .scaledToFit()
                .font(.system(size: 13, weight: .bold))
                .frame(width: 14, height: 12.5)
        }
    }
}

/// A circle left of the rect's right edge and, with a neck, the bridge
/// from it to that edge: thick where it leaves the circle and where it
/// meets the edge, pinched in between, like a drop leaving the notch.
private struct NotchDrop: Shape {
    var radius: CGFloat
    /// From the circle at its resting size to the right edge.
    let gap: CGFloat
    /// Half the neck's height at the right edge; 0 for no neck.
    var neck: CGFloat
    /// Half its height at its thinnest.
    var pinch: CGFloat

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(radius, AnimatablePair(neck, pinch)) }
        set {
            radius = newValue.first
            neck = newValue.second.first
            pinch = newValue.second.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let center = CGPoint(x: rect.maxX - gap - NotchLook.circleSize / 2, y: rect.midY)
        var path = Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius,
                                          width: 2 * radius, height: 2 * radius))
        guard neck > 0 else { return path }
        // Where the neck leaves the circle: 38 degrees above and below.
        let dx = radius * 0.788, dy = radius * 0.616
        let edge = rect.maxX + 0.5
        let middle = (center.x + dx + edge) / 2
        path.move(to: CGPoint(x: center.x + dx, y: center.y - dy))
        path.addQuadCurve(to: CGPoint(x: edge, y: center.y - neck),
                          control: CGPoint(x: middle, y: center.y - pinch))
        path.addLine(to: CGPoint(x: edge, y: center.y + neck))
        path.addQuadCurve(to: CGPoint(x: center.x + dx, y: center.y + dy),
                          control: CGPoint(x: middle, y: center.y + pinch))
        path.closeSubpath()
        return path
    }
}

/// The open panel's black backdrop. Its mask grows out of the notch when
/// the panel opens and shrinks back into it when it closes.
final class NotchBackdrop: NSView {
    static let radius: CGFloat = 24
    private let shape = CAShapeLayer()
    private var morphing = false
    /// Counts morphs, so one cut short by the next can tell it was.
    private var morphID = 0

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        layer?.mask = shape
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("NotchBackdrop is created in code")
    }

    override func layout() {
        super.layout()
        guard !morphing else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        shape.path = Self.path(bounds, radius: Self.radius)
        CATransaction.commit()
    }

    /// The panel's outline: square at the top, round at the bottom. Layer
    /// coordinates: y grows upward, so the bottom is minY. Every outline has
    /// the same elements, so one can animate into another.
    static func path(_ r: CGRect, radius: CGFloat) -> CGPath {
        let rad = min(radius, r.width / 2, r.height)
        let k: CGFloat = 0.45
        let path = CGMutablePath()
        path.move(to: CGPoint(x: r.minX, y: r.maxY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.maxY))
        path.addLine(to: CGPoint(x: r.maxX, y: r.minY + rad))
        path.addCurve(to: CGPoint(x: r.maxX - rad, y: r.minY),
                      control1: CGPoint(x: r.maxX, y: r.minY + rad * k),
                      control2: CGPoint(x: r.maxX - rad * k, y: r.minY))
        path.addLine(to: CGPoint(x: r.minX + rad, y: r.minY))
        path.addCurve(to: CGPoint(x: r.minX, y: r.minY + rad),
                      control1: CGPoint(x: r.minX + rad * k, y: r.minY),
                      control2: CGPoint(x: r.minX, y: r.minY + rad * k))
        path.closeSubpath()
        return path
    }

    /// Animates the visible outline from one rect to another (view
    /// coordinates), then calls completion. A morph that starts while
    /// another is still running (a second click while the panel is still
    /// opening) carries on from the outline on screen at that moment, not
    /// from `start`: jumping to `start` first showed as a flash. The morph
    /// cut short never calls its completion.
    func morph(from start: CGRect, startRadius: CGFloat, to end: CGRect, endRadius: CGFloat,
               duration: CFTimeInterval, completion: @escaping () -> Void) {
        var from = Self.path(start, radius: startRadius)
        var duration = duration
        if morphing, let shown = shape.presentation()?.path {
            from = shown
            // Less far to go, so less time; never under half.
            let whole = abs(start.height - end.height)
            let left = abs(shown.boundingBoxOfPath.height - end.height)
            if whole > 1 { duration *= 0.5 + 0.5 * min(1, left / whole) }
            let box = shown.boundingBoxOfPath
            DebugHooks.note("notch: morph taken over at \(Int(box.width))x\(Int(box.height)) of "
                + "\(Int(max(start.width, end.width)))x\(Int(max(start.height, end.height))), "
                + "\(Int(duration * 1000)) ms to go")
        }
        morphing = true
        morphID += 1
        let id = morphID
        let growing = end == bounds
        let to = Self.path(end, radius: endRadius)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        CATransaction.setCompletionBlock { [weak self] in
            MainActor.assumeIsolated {
                // Also runs when the next morph replaces this one.
                guard let self, self.morphID == id else { return }
                self.morphing = false
                // The window changed size while the mask grew (the content's
                // height came late): layout() skipped it, so fit it now.
                if growing, self.bounds != end { self.needsLayout = true }
                completion()
            }
        }
        let animation = CABasicAnimation(keyPath: "path")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        // Fast out of the notch, soft landing, as in the prototype.
        animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.32, 0.72, 0, 1)
        shape.path = to
        shape.add(animation, forKey: "morph")
        CATransaction.commit()
    }
}
