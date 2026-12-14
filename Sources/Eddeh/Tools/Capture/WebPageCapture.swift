import AppKit
import WebKit

/// The page widths offered in the Web page panel.
enum WebDevice: String, CaseIterable, Identifiable {
    case desktop, tablet, phone

    var id: String { rawValue }

    var title: String {
        switch self {
        case .desktop: return "Desktop"
        case .tablet: return "Tablet"
        case .phone: return "Phone"
        }
    }

    /// CSS pixels, as in the prototype.
    var width: CGFloat {
        switch self {
        case .desktop: return 1440
        case .tablet: return 1024
        case .phone: return 390
        }
    }

    /// The height of one screenful while scrolling.
    var viewportHeight: CGFloat {
        switch self {
        case .desktop: return 900
        case .tablet: return 1366
        case .phone: return 844
        }
    }

    /// Phones get an iPhone user agent so sites serve their mobile page.
    /// iPads ask for desktop pages by default, so the tablet keeps the Mac's.
    var userAgent: String? {
        switch self {
        case .phone:
            return "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 "
                + "(KHTML, like Gecko) Version/18.0 Mobile/15E148 Safari/604.1"
        case .desktop, .tablet:
            return nil
        }
    }
}

enum WebCaptureError: LocalizedError {
    case badAddress
    case loadFailed(String)
    case timedOut
    case snapshotFailed

    var errorDescription: String? {
        switch self {
        case .badAddress: return "That doesn't look like a web address"
        case .loadFailed(let reason): return "The page didn't load: \(reason)"
        case .timedOut: return "The page took too long to load"
        case .snapshotFailed: return "The page couldn't be drawn"
        }
    }
}

/// A CGImage handed between the main actor and the PNG writer.
struct SendableImage: @unchecked Sendable {
    let image: CGImage
}

/// Captures a whole web page as one tall image. The page loads in a
/// WKWebView in a borderless window that never shows on screen, at the
/// device's width and one screenful high. Eddeh scrolls through the page
/// once to load lazy images and play scroll animations, then takes one
/// snapshot per screenful from the bottom up, drawing each at its scroll
/// position into one image. Sticky elements are made to scroll with the
/// page and fixed ones are hidden on every screenful but the top one, so
/// headers appear once.
@MainActor
final class WebPageCapture: NSObject, WKNavigationDelegate {
    /// Longer pages are cut here (CSS pixels): infinite feeds never end.
    /// 20,000 fits long landing pages (trysteer.ai is about 20,000); at 2x
    /// it is a 460 MB bitmap for the seconds of stitching (Ahmed's call,
    /// 2026-12-04).
    static let maxHeight: CGFloat = 20_000

    struct Result {
        let image: CGImage
        let host: String
        let cut: Bool
    }

    private var webView: WKWebView?
    private var window: NSWindow?
    private var loadContinuation: CheckedContinuation<Void, Error>?
    private var committed = false

    /// Turns what was typed into a URL: adds https:// when there is no scheme.
    static func url(from text: String) -> URL? {
        var text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !text.contains(" ") else { return nil }
        if !text.lowercased().hasPrefix("http://") && !text.lowercased().hasPrefix("https://") {
            text = "https://" + text
        }
        guard let url = URL(string: text), let host = url.host, host.contains(".") || host == "localhost"
        else { return nil }
        return url
    }

    func capture(_ url: URL, device: WebDevice, progress: @escaping (String, Double) -> Void) async throws -> Result {
        defer { tearDown() }
        let viewport = NSRect(x: 0, y: 0, width: device.width, height: device.viewportHeight)

        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        // Muted videos may play (pages start them when they scroll in, and
        // show a play button over a paused one); nothing with sound does.
        config.mediaTypesRequiringUserActionForPlayback = .audio
        config.applicationNameForUserAgent = "Version/18.0 Safari/605.1.15"
        let webView = WKWebView(frame: viewport, configuration: config)
        webView.navigationDelegate = self
        if let agent = device.userAgent { webView.customUserAgent = agent }
        // Capture the page in its own colors, not the Mac's dark mode: a
        // light appearance makes prefers-color-scheme "light", the default
        // most visitors get, and sites that are dark by design stay dark.
        webView.appearance = NSAppearance(named: .aqua)
        // The window is off every screen, so macOS reports it occluded and
        // WebKit would treat the page as hidden: no animation frames, no
        // IntersectionObserver, so lazy images and scroll-in content never
        // show. Safari's own WebKit setting turns that check off.
        if webView.responds(to: NSSelectorFromString("_setWindowOcclusionDetectionEnabled:")) {
            webView.setValue(false, forKey: "windowOcclusionDetectionEnabled")
        }
        self.webView = webView

        // Off every screen: left of the leftmost one. It is ordered in, so
        // WebKit lays out and paints the page, but nobody sees it.
        let window = NSWindow(contentRect: viewport, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.collectionBehavior = [.canJoinAllSpaces, .ignoresCycle, .transient]
        window.contentView = webView
        let left = NSScreen.screens.map(\.frame.minX).min() ?? 0
        window.setFrameOrigin(NSPoint(x: left - device.width - 4000, y: 0))
        window.orderFrontRegardless()
        self.window = window

        progress("Loading", 0.05)
        try await load(url, in: webView)

        // No scrollbars in the picture, and scrollTo jumps instead of gliding.
        _ = try? await webView.callAsyncJavaScript(Self.prepareScript, contentWorld: .defaultClient)
        try await Task.sleep(nanoseconds: 800_000_000)

        // Scroll down once so lazy images and scroll effects load.
        var height = try await pageHeight(webView)
        var y: CGFloat = 0
        while y < min(height, Self.maxHeight) {
            progress("Loading the whole page", 0.15 + 0.35 * Double(y / min(height, Self.maxHeight)))
            await js(webView, "window.scrollTo(0, \(Int(y)))")
            try await Task.sleep(nanoseconds: 180_000_000)
            y += device.viewportHeight
            height = try await pageHeight(webView)
        }
        // Stay at the bottom. Going back to the top would undo scroll
        // animations that reset when their section leaves downwards (GSAP's
        // common "play complete none reset"), and the way down would then
        // catch them half played. Screenfuls are taken from the bottom up.
        await js(webView, "window.scrollTo(0, document.documentElement.scrollHeight)")
        _ = try? await webView.callAsyncJavaScript(Self.waitForImagesScript, contentWorld: .defaultClient)
        _ = try? await webView.callAsyncJavaScript(Self.seekVideosScript, contentWorld: .defaultClient)
        try await Task.sleep(nanoseconds: 400_000_000)

        let state = await js(webView,
            "return document.visibilityState + ' imgs=' + document.images.length + ' incomplete=' + Array.from(document.images).filter(i => !i.complete || !i.naturalWidth).length")
        DebugHooks.note("web page: \(state ?? "nil") occlusion visible=\(window.occlusionState.contains(.visible))")

        _ = try? await webView.callAsyncJavaScript(Self.unstickScript, contentWorld: .defaultClient)
        height = try await pageHeight(webView)
        let total = min(height, Self.maxHeight)
        let cut = height > Self.maxHeight

        // Where the window can scroll to. 0 for pages that scroll an inner
        // box instead: one screenful then.
        await js(webView, "window.scrollTo(0, \(Int(max(0, total - device.viewportHeight))))")
        try await Task.sleep(nanoseconds: 50_000_000)
        let lastY = CGFloat((await js(webView, "return window.scrollY") as? Double) ?? 0)
        var positions = Array(stride(from: CGFloat(0), to: lastY, by: device.viewportHeight))
        positions.append(lastY)

        var context: CGContext?
        var scale: CGFloat = 1
        for (index, requested) in positions.enumerated().reversed() {
            // Headers that are fixed (or turn fixed on scroll) show once, at
            // the top: hidden on every screenful but the first.
            await js(webView, "window.scrollTo(0, \(Int(requested)))")
            _ = try? await webView.callAsyncJavaScript(
                index == 0 ? Self.showFixedScript : Self.hideFixedScript, contentWorld: .defaultClient)
            try await Task.sleep(nanoseconds: 250_000_000)
            let scrollY = CGFloat((await js(webView, "return window.scrollY") as? Double) ?? 0)
            let done = Double(positions.count - index) / Double(positions.count)
            progress("Capturing", 0.5 + 0.45 * done)

            let snapshot = try await snapshotImage(webView)
            if context == nil {
                scale = CGFloat(snapshot.width) / device.width
                context = Self.makeContext(width: Int(device.width * scale), height: Int(total * scale))
            }
            guard let context else { throw WebCaptureError.snapshotFailed }
            // CoreGraphics counts from the bottom.
            let frameHeight = CGFloat(snapshot.height)
            let top = scrollY * scale
            context.draw(snapshot, in: CGRect(
                x: 0, y: CGFloat(context.height) - top - frameHeight,
                width: CGFloat(snapshot.width), height: frameHeight))
        }

        guard let image = context?.makeImage() else { throw WebCaptureError.snapshotFailed }
        progress("Saving", 0.97)
        return Result(image: image, host: url.host ?? url.absoluteString, cut: cut)
    }

    // MARK: Loading

    private func load(_ url: URL, in webView: WKWebView) async throws {
        committed = false
        // After 20 s, go on with what has loaded if anything has; some pages
        // never finish (ads, trackers, long polls).
        let timeout = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 20_000_000_000)
            guard let self, !Task.isCancelled else { return }
            if self.committed {
                webView.stopLoading()
                self.finishLoad(nil)
            } else {
                self.finishLoad(WebCaptureError.timedOut)
            }
        }
        defer { timeout.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                loadContinuation = continuation
                webView.load(URLRequest(url: url))
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finishLoad(CancellationError()) }
        }
    }

    private func finishLoad(_ error: Error?) {
        guard let continuation = loadContinuation else { return }
        loadContinuation = nil
        if let error { continuation.resume(throwing: error) } else { continuation.resume() }
    }

    nonisolated func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        MainActor.assumeIsolated { committed = true }
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        MainActor.assumeIsolated { finishLoad(nil) }
    }

    nonisolated func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        MainActor.assumeIsolated {
            // A failure after the page showed (a cancelled subresource) still
            // leaves a page to capture.
            finishLoad(committed ? nil : WebCaptureError.loadFailed(error.localizedDescription))
        }
    }

    nonisolated func webView(
        _ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error
    ) {
        MainActor.assumeIsolated { finishLoad(WebCaptureError.loadFailed(error.localizedDescription)) }
    }

    // MARK: Drawing

    private func pageHeight(_ webView: WKWebView) async throws -> CGFloat {
        let value = await js(webView,
            "return Math.max(document.documentElement.scrollHeight, document.body ? document.body.scrollHeight : 0)")
        return max(CGFloat((value as? Double) ?? 0), webView.bounds.height)
    }

    /// Runs a function body in the page and returns its result. Not the
    /// async evaluateJavaScript: it traps when the script returns undefined
    /// (window.scrollTo does), since its result isn't optional.
    @discardableResult
    private func js(_ webView: WKWebView, _ body: String) async -> Any? {
        do {
            return try await webView.callAsyncJavaScript(body, contentWorld: .page)
        } catch {
            return nil
        }
    }

    private func snapshotImage(_ webView: WKWebView) async throws -> CGImage {
        let config = WKSnapshotConfiguration()
        config.afterScreenUpdates = true
        let image = try await webView.takeSnapshot(configuration: config)
        var rect = CGRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            throw WebCaptureError.snapshotFailed
        }
        return cgImage
    }

    private static func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }

    private func tearDown() {
        webView?.stopLoading()
        webView?.navigationDelegate = nil
        window?.orderOut(nil)
        window?.contentView = nil
        webView = nil
        window = nil
        finishLoad(CancellationError())
    }

    // MARK: Scripts

    private static let prepareScript = """
        const style = document.createElement('style');
        style.textContent = `
          ::-webkit-scrollbar { display: none !important; width: 0 !important; height: 0 !important; }
          html, body { scroll-behavior: auto !important; }`;
        (document.head || document.documentElement).appendChild(style);
        """

    /// Waits up to 4 s for images that are still loading, and for web fonts.
    private static let waitForImagesScript = """
        const pending = Array.from(document.images).filter(i => !i.complete)
          .map(i => new Promise(r => { i.addEventListener('load', r); i.addEventListener('error', r); }));
        const fonts = document.fonts ? document.fonts.ready : Promise.resolve();
        await Promise.race([Promise.all([...pending, fonts]), new Promise(r => setTimeout(r, 4000))]);
        """

    /// Sticky elements scroll with the page, so they show once, in place.
    private static let unstickScript = """
        for (const el of document.querySelectorAll('body *')) {
          if (getComputedStyle(el).position === 'sticky') {
            el.style.setProperty('position', 'relative', 'important');
            el.style.setProperty('top', 'auto', 'important');
            el.style.setProperty('bottom', 'auto', 'important');
          }
        }
        """

    private static let hideFixedScript = """
        for (const el of document.querySelectorAll('body *')) {
          if (getComputedStyle(el).position === 'fixed') {
            el.style.setProperty('visibility', 'hidden', 'important');
            el.dataset.eddehHidden = '1';
          }
        }
        """

    /// Videos that just started show their first frame, often a fade from
    /// white. Moves each one into its clip (as far as 40%, at most 5 s), so
    /// the picture shows what it is about. Waits up to 2 s.
    private static let seekVideosScript = """
        const seeks = Array.from(document.querySelectorAll('video'))
          .filter(v => v.readyState >= 1 && isFinite(v.duration) && v.duration > 1)
          .map(v => new Promise(r => {
            v.addEventListener('seeked', r, { once: true });
            v.currentTime = Math.min(v.duration * 0.4, 5);
          }));
        await Promise.race([Promise.all(seeks), new Promise(r => setTimeout(r, 2000))]);
        """

    private static let showFixedScript = """
        for (const el of document.querySelectorAll('[data-eddeh-hidden]')) {
          el.style.removeProperty('visibility');
          delete el.dataset.eddehHidden;
        }
        """
}
