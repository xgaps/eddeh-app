import AppKit
import ApplicationServices

/// Captures the whole page open in one of the person's browser windows,
/// with whatever they are signed in to: the browser itself draws it, and
/// Eddeh only scrolls it and takes the window's picture once a screenful.
///
/// Two ways:
/// - **Scripted** (Safari, Chrome, Edge, Brave, Chromium, when the
///   browser's "Allow JavaScript from Apple Events" is on): a script in
///   the page scrolls it to exact places, makes sticky headers scroll
///   with the page and hides fixed ones on every screenful but the top,
///   as `WebPageCapture` does; afterwards everything goes back and the
///   page is where it was.
/// - **Matched** (Firefox, Arc, Vivaldi, or the others without that
///   setting): scroll events posted to the window, and each screenful
///   lined up with the one before by picture. A band that stays put at the
///   top or bottom (a fixed header or footer) shows once. The page ends at
///   its top.
///
/// The window comes to the front for it (browsers stop drawing windows
/// that are hidden), and switching apps stops it.
@MainActor
final class BrowserPageCapture {
    /// Matched even where a script could run (debug hook `web match on`).
    static var forceMatch = false

    struct Outcome {
        let result: WebPageCapture.Result
        /// When the matched way stood in for the scripted one: why, and
        /// what to turn on for the exact way.
        let hint: String?
    }

    private let window: BrowserWindow
    private var axWindow: AXWindow?
    private var turnedOnAccessibility = false

    /// While macOS asks whether Eddeh may control the browser (the panel
    /// stays open under the prompt).
    var onAsking: (Bool) -> Void = { _ in }
    /// Right before the browser comes to the front (the panel closes).
    var onStart: () -> Void = {}

    init(window: BrowserWindow) {
        self.window = window
    }

    private var name: String { window.browser.name }

    func capture(progress: @escaping (String, Double) -> Void) async throws -> Outcome {
        guard CGPreflightScreenCaptureAccess() else { throw BrowserCaptureError.noScreenRecording }
        guard WindowList.bounds(of: window.id) != nil else { throw BrowserCaptureError.windowGone }
        defer { tearDown() }
        var hint: String?
        if window.browser.scripting != .none && !Self.forceMatch {
            progress("Asking \(name)", 0.02)
            let status = await askPermission()
            if status == noErr {
                do {
                    return Outcome(result: try await scripted(progress: progress), hint: nil)
                } catch BrowserCaptureError.javaScriptOff(let browser) {
                    hint = "For an exact capture that keeps your place: " + browser.javaScriptSetting
                } catch BrowserCaptureError.notAllowed(let browser) {
                    hint = "Eddeh isn't allowed to control \(browser.name) "
                        + "(System Settings › Privacy & Security › Automation), so it scrolled the page itself."
                }
            } else {
                hint = "Eddeh isn't allowed to control \(name) "
                    + "(System Settings › Privacy & Security › Automation), so it scrolled the page itself."
            }
            DebugHooks.note("browser capture: \(name) not scripted (permission \(status)), matching")
        }
        guard AXIsProcessTrusted() else { throw BrowserCaptureError.noAccessibility }
        return Outcome(result: try await matched(progress: progress), hint: hint)
    }

    private func askPermission() async -> OSStatus {
        let browser = window.browser
        let now = await Task.detached { BrowserScripting.permission(browser, ask: false) }.value
        guard now == -1744 else { return now }
        onAsking(true)
        let answer = await Task.detached { BrowserScripting.permission(browser, ask: true) }.value
        onAsking(false)
        return answer
    }

    // MARK: Scripted

    private struct PageInfo: Decodable {
        let iw: Double
        let ih: Double
        let y: Double
        let inner: Bool
        let host: String
    }

    /// Where the part that scrolls is (CSS pixels, in the viewport) and
    /// how far it is scrolled.
    private struct Geometry: Decodable {
        let y: Double
        let h: Double
        let x: Double
        let t: Double
        let w: Double
        let vh: Double
    }

    private func scripted(progress: @escaping (String, Double) -> Void) async throws -> WebPageCapture.Result {
        let browser = window.browser
        guard let scriptWindow = try BrowserScripting.windowID(browser, matching: window.bounds) else {
            throw BrowserCaptureError.windowGone
        }
        func js(_ source: String) throws -> String {
            try BrowserScripting.javaScript(source, browser: browser, window: scriptWindow)
        }
        func geometry(_ y: Double?) throws -> Geometry {
            let text = try js(Scripts.geometry(y))
            guard let data = text.data(using: .utf8), let value = try? JSONDecoder().decode(Geometry.self, from: data)
            else { throw BrowserCaptureError.script("The page didn't answer") }
            return value
        }

        // The first question: a browser with the setting off says so here,
        // before anything on the page changed.
        let infoText = try js(Scripts.prepare)
        guard let infoData = infoText.data(using: .utf8),
              let info = try? JSONDecoder().decode(PageInfo.self, from: infoData), info.iw > 0, info.ih > 0
        else { throw BrowserCaptureError.script("The page didn't answer") }
        DebugHooks.note("browser capture: \(name) scripted, viewport \(Int(info.iw))x\(Int(info.ih)), inner \(info.inner)")

        onStart()
        do {
            _ = try? BrowserScripting.run("""
                tell application id "\(browser.rawValue)"
                  set index of window id \(scriptWindow) to 1
                  activate
                end tell
                """, browser: browser)
            try await bringToFront()

            var g = try geometry(0)
            try await Task.sleep(nanoseconds: 300_000_000)
            guard let probe = windowImage() else { throw BrowserCaptureError.snapshotFailed }
            let win = WindowList.bounds(of: window.id) ?? window.bounds
            let k = CGFloat(probe.width) / max(win.width, 1)
            // The page's own place in the window, in points: from
            // Accessibility, else under the toolbar at the right.
            var viewport: CGRect
            var s: CGFloat
            if let area = await webArea(in: win) {
                s = area.width / CGFloat(info.iw)
                viewport = CGRect(x: area.minX, y: area.minY, width: area.width,
                                  height: min(area.height, CGFloat(info.ih) * s))
            } else {
                s = min(1, win.width / CGFloat(info.iw))
                viewport = CGRect(x: win.maxX - CGFloat(info.iw) * s, y: win.maxY - CGFloat(info.ih) * s,
                                  width: CGFloat(info.iw) * s, height: CGFloat(info.ih) * s)
            }
            let perCSS = s * k  // image pixels per CSS pixel
            DebugHooks.note("browser capture: window \(Int(win.width))x\(Int(win.height)) at \(k)x, "
                + "page at \(Int(viewport.minX - win.minX)),\(Int(viewport.minY - win.minY)) "
                + "\(Int(viewport.width))x\(Int(viewport.height)), \(s) pt per CSS px")

            func visible(_ g: Geometry) -> (top: Double, bottom: Double, left: Double, right: Double) {
                (max(g.t, 0), min(g.t + g.vh, info.ih), max(g.x, 0), min(g.x + g.w, info.iw))
            }

            // Down once, so lazy images and scroll effects load.
            let cap = Double(WebPageCapture.maxHeight)
            var y = 0.0
            while y < min(g.h, cap) {
                try Task.checkCancellation()
                try checkFront()
                progress("Loading the whole page", 0.08 + 0.37 * y / min(g.h, cap))
                g = try geometry(y)
                try await Task.sleep(nanoseconds: 180_000_000)
                let v = visible(g)
                y += max(v.bottom - v.top, 100)
            }
            // Stay at the bottom and work up (see WebPageCapture: scroll
            // animations that reset on the way back up).
            _ = try geometry(1e9)
            try await Task.sleep(nanoseconds: 1_000_000_000)
            _ = try js(Scripts.unstick)
            g = try geometry(nil)
            let total = min(g.h, cap)
            let cut = g.h > cap
            let first = visible(g)
            let step = max(first.bottom - first.top, 100)
            g = try geometry(max(0, total - step))
            let lastY = g.y
            var positions = Array(stride(from: 0.0, to: lastY, by: step))
            positions.append(lastY)

            let width = Int(((first.right - first.left) * Double(perCSS)).rounded())
            let height = Int((total * Double(perCSS)).rounded())
            guard width > 0, height > 0, let context = Self.makeContext(width: width, height: height) else {
                throw BrowserCaptureError.snapshotFailed
            }
            // Window corners are see-through: white under them.
            context.setFillColor(.white)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))

            for (index, requested) in positions.enumerated().reversed() {
                try Task.checkCancellation()
                try checkFront()
                let g = try geometry(requested)
                _ = try js(index == 0 ? Scripts.showFixed : Scripts.hideFixed)
                try await Task.sleep(nanoseconds: 300_000_000)
                progress("Capturing", 0.5 + 0.45 * Double(positions.count - index) / Double(positions.count))
                try checkFront()
                guard let image = windowImage() else { throw BrowserCaptureError.snapshotFailed }
                let v = visible(g)
                let rect = CGRect(
                    x: (viewport.minX - win.minX) * k + CGFloat(v.left) * perCSS,
                    y: (viewport.minY - win.minY) * k + CGFloat(v.top) * perCSS,
                    width: CGFloat(v.right - v.left) * perCSS,
                    height: CGFloat(v.bottom - v.top) * perCSS
                ).integral
                guard let piece = image.cropping(to: rect) else { throw BrowserCaptureError.snapshotFailed }
                let top = CGFloat(g.y + v.top - g.t) * perCSS
                context.draw(piece, in: CGRect(
                    x: 0, y: CGFloat(height) - top.rounded() - CGFloat(piece.height),
                    width: CGFloat(piece.width), height: CGFloat(piece.height)))
            }
            guard let result = context.makeImage() else { throw BrowserCaptureError.snapshotFailed }
            _ = try? js(Scripts.restore(info.y))
            progress("Saving", 0.97)
            DebugHooks.note("browser capture: \(positions.count) screenfuls, \(width)x\(height) px, cut \(cut)")
            return WebPageCapture.Result(image: result, host: info.host.isEmpty ? name : info.host, cut: cut)
        } catch {
            _ = try? js(Scripts.restore(info.y))
            throw error
        }
    }

    // MARK: Matched

    private func matched(progress: @escaping (String, Double) -> Void) async throws -> WebPageCapture.Result {
        onStart()
        try await bringToFront()
        guard let probe = windowImage() else { throw BrowserCaptureError.snapshotFailed }
        let win = WindowList.bounds(of: window.id) ?? window.bounds
        let k = CGFloat(probe.width) / max(win.width, 1)
        let imageBounds = CGRect(x: 0, y: 0, width: probe.width, height: probe.height)

        progress("Going to the top", 0.05)
        // Points of the page's own place; the whole window when
        // Accessibility doesn't say (the toolbar then counts as a fixed band).
        var viewport = win
        var crop = imageBounds
        var center = CGPoint(x: win.midX, y: win.midY)
        func measure() async {
            viewport = await webArea(in: win) ?? win
            crop = CGRect(x: (viewport.minX - win.minX) * k, y: (viewport.minY - win.minY) * k,
                          width: viewport.width * k, height: viewport.height * k).integral.intersection(imageBounds)
            center = CGPoint(x: viewport.midX, y: viewport.midY)
        }
        await measure()

        // Down is negative. If the first step moves the page the other way,
        // the sign is turned and it starts again from the top.
        var down: CGFloat = -1
        var frames: [Frame] = []
        var offsets: [Int] = []
        var bands = (top: 0, bottom: 0)
        var cut = false
        attempt: for _ in 0..<2 {
            try await scrollToTop(down: down, at: center)
            await measure()
            var last = try await settledFrame(crop)
            frames = [last]
            offsets = [0]
            bands = (0, 0)
            var offset = 0
            let height = last.rows.height
            let stepPoints = viewport.height * 0.5
            let expected = Int(stepPoints * k)
            let capPixels = Int(WebPageCapture.maxHeight * k)
            var firstStep = true
            while true {
                try Task.checkCancellation()
                try checkFront()
                progress("Capturing", min(0.92, 0.1 + 0.82 * Double(offset) / Double(max(capPixels, 1))))
                scroll(down * stepPoints, at: center)
                let next = try await settledFrame(crop, after: last.rows)
                if next.rows.same(as: last.rows) {
                    if firstStep && frames.count == 1 {
                        // Nothing moved: try the other way once.
                        down = -down
                        firstStep = false
                        scroll(down * stepPoints, at: center)
                        let other = try await settledFrame(crop, after: last.rows)
                        if other.rows.same(as: last.rows) { break }
                        continue attempt
                    }
                    break
                }
                if frames.count == 1 { bands = Rows.fixedBands(last.rows, next.rows) }
                guard let shift = Rows.shift(from: last.rows, to: next.rows, bands: bands, expected: expected) else {
                    DebugHooks.note("browser capture: lost track after \(frames.count) screenfuls")
                    throw BrowserCaptureError.lostTrack
                }
                if shift < 0 {
                    // The page went up: the sign is the other way round.
                    guard frames.count == 1 else { break }
                    down = -down
                    continue attempt
                }
                firstStep = false
                if shift == 0 { break }
                offset += shift
                frames.append(next)
                offsets.append(offset)
                last = next
                if offset + height > capPixels {
                    cut = true
                    break
                }
            }
            break attempt
        }
        guard let first = frames.first else { throw BrowserCaptureError.snapshotFailed }
        if frames.count == 1 {
            DebugHooks.note("browser capture: \(name) didn't scroll (one screenful)")
        }

        let width = first.image.width
        let height = first.image.height
        let total = (offsets.last ?? 0) + height
        guard let context = Self.makeContext(width: width, height: total) else { throw BrowserCaptureError.snapshotFailed }
        context.setFillColor(.white)
        context.fill(CGRect(x: 0, y: 0, width: width, height: total))
        func draw(_ image: CGImage, rows: Range<Int>, at top: Int) {
            guard !rows.isEmpty,
                  let piece = image.cropping(to: CGRect(x: 0, y: rows.lowerBound, width: width, height: rows.count))
            else { return }
            context.draw(piece, in: CGRect(x: 0, y: total - top - piece.height, width: piece.width, height: piece.height))
        }
        draw(first.image, rows: 0..<height, at: 0)
        for (frame, offset) in zip(frames, offsets).dropFirst() {
            draw(frame.image, rows: bands.top..<(height - bands.bottom), at: offset + bands.top)
        }
        // The last screenful's own bottom band (a fixed footer) ends the page.
        if frames.count > 1, bands.bottom > 0, let last = frames.last, let offset = offsets.last {
            draw(last.image, rows: (height - bands.bottom)..<height, at: offset + height - bands.bottom)
        }
        guard let result = context.makeImage() else { throw BrowserCaptureError.snapshotFailed }
        progress("Saving", 0.97)
        DebugHooks.note("browser capture: \(name) matched, \(frames.count) screenfuls, shifts \(offsets), "
            + "bands \(bands.top)/\(bands.bottom), \(width)x\(total) px, cut \(cut)")
        try? await scrollToTop(down: down, at: center)
        let title = window.title.count > 60 ? String(window.title.prefix(60)) + "…" : window.title
        return WebPageCapture.Result(image: result, host: title, cut: cut)
    }

    private struct Frame {
        let image: CGImage
        let rows: Rows
    }

    /// The window's page once it stops moving (smooth scrolling, a page
    /// settling), up to 2 s.
    private func settledFrame(_ crop: CGRect, after previous: Rows? = nil) async throws -> Frame {
        var last: Frame?
        for _ in 0..<16 {
            try await Task.sleep(nanoseconds: 130_000_000)
            try checkFront()
            guard let image = windowImage()?.cropping(to: crop), let rows = Rows(image) else { continue }
            let frame = Frame(image: image, rows: rows)
            if let last, rows.same(as: last.rows) { return frame }
            last = frame
        }
        guard let last else { throw BrowserCaptureError.snapshotFailed }
        return last
    }

    private func scrollToTop(down: CGFloat, at point: CGPoint) async throws {
        for _ in 0..<6 {
            scroll(-down * 40_000, at: point)
            try await Task.sleep(nanoseconds: 40_000_000)
        }
        try await Task.sleep(nanoseconds: 500_000_000)
    }

    /// Scroll events aimed at the window, in pieces apps take whole. The
    /// pointer doesn't move.
    private func scroll(_ points: CGFloat, at point: CGPoint) {
        var left = points
        while abs(left) >= 1 {
            let piece = max(-1500, min(1500, left))
            left -= piece
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1,
                                      wheel1: Int32(piece.rounded()), wheel2: 0, wheel3: 0)
            else { return }
            event.location = point
            event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(window.pid))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(window.id))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(window.id))
            event.setIntegerValueField(Self.windowIDField, value: Int64(window.id))
            event.postToPid(window.pid)
        }
    }

    private static let windowIDField = CGEventField(rawValue: 0x33)!

    // MARK: The window

    private func bringToFront() async throws {
        let ax = AXWindow.find(pid: window.pid, id: window.id, frame: window.bounds)
        axWindow = ax
        if let ax {
            AXUIElementPerformAction(ax.element, kAXRaiseAction as CFString)
            AXUIElementSetAttributeValue(ax.element, kAXMainAttribute as CFString, kCFBooleanTrue)
        }
        AXUIElementSetAttributeValue(AXWindow.app(window.pid), kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        NSRunningApplication(processIdentifier: window.pid)?.activate(options: [])
        for _ in 0..<40 where !isInFront {
            try await Task.sleep(nanoseconds: 50_000_000)
        }
        guard isInFront else { throw BrowserCaptureError.notInFront(name) }
        // The window draws itself as the front one.
        try await Task.sleep(nanoseconds: 350_000_000)
    }

    private var isInFront: Bool {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid else { return false }
        return WindowList.onScreen().first { $0.pid == window.pid }?.id == window.id
    }

    private func checkFront() throws {
        guard NSWorkspace.shared.frontmostApplication?.processIdentifier == window.pid else {
            throw BrowserCaptureError.interrupted(name)
        }
    }

    private func windowImage() -> CGImage? {
        CGWindowListCreateImage(.null, .optionIncludingWindow, window.id, [.boundsIgnoreFraming, .bestResolution])
    }

    /// The page's own place in the window (top-left points), from
    /// Accessibility: the outermost web area, cut to the scroll area around
    /// it (Safari's web area is as tall as the page) and to the window.
    /// Chromium browsers show their pages to Accessibility only once
    /// asked (AXManualAccessibility); that is turned back off after.
    private func webArea(in win: CGRect) async -> CGRect? {
        guard AXIsProcessTrusted() else { return nil }
        guard let root = (axWindow ?? AXWindow.find(pid: window.pid, id: window.id, frame: window.bounds))?.element
        else { return nil }
        if window.browser.scripting != .safari && !turnedOnAccessibility {
            let app = AXWindow.app(window.pid)
            if (AX.value(app, "AXManualAccessibility") as? Bool) != true {
                AXUIElementSetAttributeValue(app, "AXManualAccessibility" as CFString, kCFBooleanTrue)
                turnedOnAccessibility = true
            }
        }
        AXUIElementSetMessagingTimeout(root, 0.5)
        for attempt in 0..<8 {
            if let area = AX.webArea(under: root) {
                var rect = AX.frame(area) ?? .null
                if let parent = AX.parent(area), AX.role(parent) == "AXScrollArea", let outer = AX.frame(parent) {
                    rect = rect.intersection(outer)
                }
                rect = rect.intersection(win)
                if !rect.isNull, rect.width > 100, rect.height > 100 {
                    if attempt > 0 { DebugHooks.note("browser capture: web area after \(attempt) tries") }
                    return rect
                }
            }
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        DebugHooks.note("browser capture: no web area from Accessibility")
        return nil
    }

    private func tearDown() {
        if turnedOnAccessibility {
            AXUIElementSetAttributeValue(AXWindow.app(window.pid), "AXManualAccessibility" as CFString, kCFBooleanFalse)
            turnedOnAccessibility = false
        }
    }

    private static func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }
}

/// The scripts run in the person's own page. Everything they change is
/// marked (`data-eddeh-…`) and put back by `restore`, the page's own
/// style attributes included. Each is one expression whose value goes back
/// to Eddeh as text.
private enum Scripts {
    /// The part that scrolls: the page, or (for pages that scroll a box
    /// of their own, like many web apps) the largest box that does.
    private static let scroller = """
        var eddehDoc = document.scrollingElement || document.documentElement;
        function eddehScroller() {
          var el = document.querySelector('[data-eddeh-scroller]');
          return el || null;
        }
        function eddehKeep(el) {
          if (!el.hasAttribute('data-eddeh-style')) {
            el.setAttribute('data-eddeh-style', el.hasAttribute('style') ? el.getAttribute('style') : '@none@');
          }
        }
        """

    /// Hides scrollbars and smooth scrolling, finds what scrolls, and
    /// answers the viewport's size, where the page is and its host.
    static let prepare = """
        (function () {
          \(scroller)
          if (!document.getElementById('eddeh-capture-style')) {
            var style = document.createElement('style');
            style.id = 'eddeh-capture-style';
            style.textContent = '::-webkit-scrollbar { display: none !important; } '
              + '* { scrollbar-width: none !important; } '
              + 'html, body, * { scroll-behavior: auto !important; }';
            (document.head || document.documentElement).appendChild(style);
          }
          var inner = false;
          if (eddehDoc.scrollHeight <= window.innerHeight + 40) {
            var best = null, bestArea = 0;
            var all = document.querySelectorAll('body *');
            for (var i = 0; i < all.length && i < 20000; i++) {
              var el = all[i];
              if (el.scrollHeight <= el.clientHeight + 40 || el.clientHeight < 150) continue;
              var o = getComputedStyle(el).overflowY;
              if (o !== 'auto' && o !== 'scroll' && o !== 'overlay') continue;
              var r = el.getBoundingClientRect();
              var w = Math.max(0, Math.min(r.right, window.innerWidth) - Math.max(r.left, 0));
              var h = Math.max(0, Math.min(r.bottom, window.innerHeight) - Math.max(r.top, 0));
              if (w * h > bestArea) { bestArea = w * h; best = el; }
            }
            if (best) { best.setAttribute('data-eddeh-scroller', '1'); inner = true; }
          }
          var s = eddehScroller();
          return JSON.stringify({
            iw: window.innerWidth, ih: window.innerHeight,
            y: s ? s.scrollTop : window.scrollY, inner: inner, host: location.host || ''
          });
        })()
        """

    /// Scrolls to `y` CSS pixels (nil: stays; past the end: the bottom)
    /// and answers where the scrolling part is.
    static func geometry(_ y: Double?) -> String {
        let target = y.map { String(Int($0.rounded())) } ?? "null"
        return """
            (function () {
              \(scroller)
              var y = \(target);
              var s = eddehScroller();
              if (s) {
                if (y !== null) { s.scrollTo({ top: y, left: s.scrollLeft, behavior: 'auto' }); }
                var r = s.getBoundingClientRect();
                return JSON.stringify({
                  y: s.scrollTop, h: s.scrollHeight, x: r.left + s.clientLeft, t: r.top + s.clientTop,
                  w: s.clientWidth, vh: s.clientHeight
                });
              }
              if (y !== null) { window.scrollTo({ top: y, left: window.scrollX, behavior: 'auto' }); }
              var h = Math.max(eddehDoc.scrollHeight, document.body ? document.body.scrollHeight : 0);
              return JSON.stringify({
                y: window.scrollY, h: h, x: 0, t: 0,
                w: document.documentElement.clientWidth || window.innerWidth, vh: window.innerHeight
              });
            })()
            """
    }

    /// Sticky parts scroll with the page (shown once, in place).
    static let unstick = """
        (function () {
          \(scroller)
          var all = document.querySelectorAll('body *'), n = 0;
          for (var i = 0; i < all.length && i < 20000; i++) {
            var el = all[i];
            if (getComputedStyle(el).position !== 'sticky') continue;
            eddehKeep(el);
            el.style.setProperty('position', 'relative', 'important');
            el.style.setProperty('top', 'auto', 'important');
            el.style.setProperty('bottom', 'auto', 'important');
            n++;
          }
          return String(n);
        })()
        """

    /// Fixed parts (headers, chat buttons, banners) hide on every
    /// screenful but the top one. Never what holds the scrolling part,
    /// and never something that covers most of the window.
    static let hideFixed = """
        (function () {
          \(scroller)
          var s = eddehScroller();
          var all = document.querySelectorAll('body *'), n = 0;
          for (var i = 0; i < all.length && i < 20000; i++) {
            var el = all[i];
            if (el.hasAttribute('data-eddeh-hidden')) continue;
            if (getComputedStyle(el).position !== 'fixed') continue;
            if (s && (el === s || el.contains(s))) continue;
            var r = el.getBoundingClientRect();
            if (r.width > window.innerWidth * 0.6 && r.height > window.innerHeight * 0.6) continue;
            eddehKeep(el);
            el.style.setProperty('visibility', 'hidden', 'important');
            el.setAttribute('data-eddeh-hidden', '1');
            n++;
          }
          return String(n);
        })()
        """

    static let showFixed = """
        (function () {
          var all = document.querySelectorAll('[data-eddeh-hidden]');
          for (var i = 0; i < all.length; i++) {
            all[i].style.removeProperty('visibility');
            all[i].removeAttribute('data-eddeh-hidden');
          }
          return String(all.length);
        })()
        """

    /// Everything back as it was, and the page where it was.
    static func restore(_ y: Double) -> String {
        """
        (function () {
          \(scroller)
          var y = \(Int(y.rounded()));
          var s = eddehScroller();
          var kept = document.querySelectorAll('[data-eddeh-style]');
          for (var i = 0; i < kept.length; i++) {
            var old = kept[i].getAttribute('data-eddeh-style');
            // Reading the attribute first makes the browser write its
            // changed style out now, not over what is put back.
            kept[i].getAttribute('style');
            if (old === '@none@') { kept[i].removeAttribute('style'); } else { kept[i].setAttribute('style', old); }
            kept[i].removeAttribute('data-eddeh-style');
          }
          var hidden = document.querySelectorAll('[data-eddeh-hidden]');
          for (var j = 0; j < hidden.length; j++) { hidden[j].removeAttribute('data-eddeh-hidden'); }
          // Scrolled back before the page's own smooth scrolling returns.
          if (s) {
            s.scrollTo({ top: y, behavior: 'auto' });
            s.removeAttribute('data-eddeh-scroller');
          } else {
            window.scrollTo({ top: y, behavior: 'auto' });
          }
          var style = document.getElementById('eddeh-capture-style');
          if (style) { style.remove(); }
          return 'ok';
        })()
        """
    }
}

/// A few Accessibility reads.
private enum AX {
    static func value(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
        return value
    }

    static func role(_ element: AXUIElement) -> String? { value(element, kAXRoleAttribute) as? String }

    static func children(_ element: AXUIElement) -> [AXUIElement] {
        (value(element, kAXChildrenAttribute) as? [AXUIElement]) ?? []
    }

    static func parent(_ element: AXUIElement) -> AXUIElement? {
        guard let raw = value(element, kAXParentAttribute), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return (raw as! AXUIElement)
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = value(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero
        var extent = CGSize.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &origin),
              AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
        return CGRect(origin: origin, size: extent)
    }

    /// The shallowest web area, breadth first, looking at no more than
    /// 3,000 elements.
    static func webArea(under root: AXUIElement) -> AXUIElement? {
        var queue: [(AXUIElement, Int)] = [(root, 0)]
        var index = 0
        while index < queue.count && index < 3000 {
            let (element, depth) = queue[index]
            index += 1
            if role(element) == "AXWebArea" { return element }
            if depth < 24 { queue += children(element).map { ($0, depth + 1) } }
        }
        return nil
    }
}

/// A screenful in small: every row at full height, 160 columns of gray,
/// enough to tell where one screenful sits on the one before.
struct Rows {
    static let columns = 160
    let height: Int
    private let gray: [UInt8]

    init?(_ image: CGImage) {
        let height = image.height
        guard height > 0, let context = CGContext(
            data: nil, width: Self.columns, height: height, bitsPerComponent: 8, bytesPerRow: Self.columns,
            space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        context.interpolationQuality = .medium
        context.draw(image, in: CGRect(x: 0, y: 0, width: Self.columns, height: height))
        guard let data = context.data else { return nil }
        // Bitmap memory starts with the top row.
        gray = Array(UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: Self.columns * height))
        self.height = height
    }

    /// The mean difference of two rows, in gray levels.
    private static func difference(_ a: UnsafeBufferPointer<UInt8>, _ rowA: Int,
                                   _ b: UnsafeBufferPointer<UInt8>, _ rowB: Int) -> Int {
        var sum = 0
        let startA = rowA * columns, startB = rowB * columns
        for column in 0..<columns {
            sum += abs(Int(a[startA + column]) - Int(b[startB + column]))
        }
        return sum
    }

    /// Nothing moved: the same picture but for noise.
    func same(as other: Rows) -> Bool {
        guard other.height == height else { return false }
        return gray.withUnsafeBufferPointer { a in
            other.gray.withUnsafeBufferPointer { b in
                var sum = 0, count = 0
                for row in stride(from: 0, to: height, by: 3) {
                    sum += Self.difference(a, row, b, row)
                    count += Self.columns
                }
                return count > 0 && Double(sum) / Double(count) < 0.35
            }
        }
    }

    /// Rows at the top and the bottom that stayed put between two
    /// screenfuls: a fixed header or footer (or the browser's toolbar).
    /// At most a quarter of the height at the top and a fifth at the
    /// bottom, so the steps always overlap.
    static func fixedBands(_ a: Rows, _ b: Rows) -> (top: Int, bottom: Int) {
        guard a.height == b.height else { return (0, 0) }
        let height = a.height
        return a.gray.withUnsafeBufferPointer { pa in
            b.gray.withUnsafeBufferPointer { pb in
                var top = 0
                while top < height / 4 && difference(pa, top, pb, top) < columns { top += 1 }
                var bottom = 0
                while bottom < height / 5 && difference(pa, height - 1 - bottom, pb, height - 1 - bottom) < columns {
                    bottom += 1
                }
                return (top, bottom)
            }
        }
    }

    /// How many rows the page moved up from `a` to `b` (negative: down),
    /// between the fixed bands. Of the shifts that fit about as well as
    /// the best (blank stretches fit many), the one nearest what was
    /// asked for. Nil when nothing fits.
    static func shift(from a: Rows, to b: Rows, bands: (top: Int, bottom: Int), expected: Int) -> Int? {
        guard a.height == b.height else { return nil }
        let height = a.height
        let top = bands.top, bottom = height - bands.bottom
        let reach = bottom - top - 40
        guard reach > 0 else { return nil }
        var costs: [(shift: Int, cost: Double)] = []
        a.gray.withUnsafeBufferPointer { pa in
            b.gray.withUnsafeBufferPointer { pb in
                for shift in -reach...reach where shift != 0 {
                    // b's row r is a's row r + shift.
                    let from = max(top, top - shift), to = min(bottom, bottom - shift)
                    guard to - from >= 40 else { continue }
                    var sum = 0, count = 0
                    for row in stride(from: from, to: to, by: 3) {
                        sum += difference(pa, row + shift, pb, row)
                        count += columns
                    }
                    costs.append((shift, Double(sum) / Double(count)))
                }
            }
        }
        guard let best = costs.min(by: { $0.cost < $1.cost }), best.cost < 8 else { return nil }
        let close = costs.filter { $0.cost <= best.cost + 0.6 }
        return close.min { abs(abs($0.shift) - expected) < abs(abs($1.shift) - expected) }?.shift
    }
}
