import AppKit
import ApplicationServices
import ImageIO
import UniformTypeIdentifiers

/// Where the Web page panel takes its page from: an address Eddeh loads
/// itself, or a page open in one of the person's browsers (signed in).
enum WebSource: String {
    case address, browser
}

/// The Web page panel's state: the address, the width, and a capture in
/// progress. A capture keeps going when the popover closes; it ends with
/// the HUD, like the other captures.
@MainActor
final class WebCaptureController: ObservableObject {
    @Published var source: WebSource {
        didSet { UserDefaults.standard.set(source.rawValue, forKey: "WebCaptureSource") }
    }
    /// The browsers' windows, read while the panel shows Browser.
    @Published private(set) var windows: [BrowserWindow] = []
    @Published var selectedWindowID: CGWindowID?
    @Published var address: String
    @Published var device: WebDevice {
        didSet { UserDefaults.standard.set(device.rawValue, forKey: "WebCaptureDevice") }
    }
    /// Nil when idle, else 0...1.
    @Published private(set) var progress: Double?
    @Published private(set) var stage = ""
    /// The last result or error, under the button.
    @Published private(set) var status: String?

    private let history: CaptureHistory
    private var task: Task<Void, Never>?
    /// Called with the new shot (AppModel selects it).
    var onSaved: (Shot) -> Void = { _ in }
    /// Keeps the panel open under macOS's prompt (true), or lets it go.
    var holdPanel: (Bool) -> Void = { _ in }
    /// Closes the panel: the browser comes to the front for the capture.
    var closePanel: () -> Void = {}
    /// A permission is missing: the panel shows why.
    var needs: ([Permission], String) -> Void = { _, _ in }

    init(history: CaptureHistory) {
        self.history = history
        address = UserDefaults.standard.string(forKey: "WebCaptureAddress") ?? ""
        device = WebDevice(rawValue: UserDefaults.standard.string(forKey: "WebCaptureDevice") ?? "") ?? .desktop
        source = WebSource(rawValue: UserDefaults.standard.string(forKey: "WebCaptureSource") ?? "") ?? .address
    }

    // MARK: From a browser

    /// Reads the browsers' windows again. The one picked stays picked
    /// while it is open; else the front one is.
    func refreshWindows() {
        let now = BrowserWindow.list()
        if now != windows { windows = now }
        if selectedWindowID == nil || !now.contains(where: { $0.id == selectedWindowID }) {
            selectedWindowID = now.first?.id
        }
    }

    var selectedWindow: BrowserWindow? {
        windows.first { $0.id == selectedWindowID }
    }

    /// Captures the whole page in the picked browser window. The browser
    /// comes to the front and is scrolled; switching apps stops it.
    func startBrowser() {
        guard !isBusy else { return }
        refreshWindows()
        guard let window = selectedWindow else {
            status = "Open a page in Safari, Chrome, Edge, Brave or Firefox."
            return
        }
        guard CGPreflightScreenCaptureAccess() else {
            needs([.screenRecording], "Eddeh needs your OK to take screenshots of the page.")
            return
        }
        if window.browser.scripting == .none && !AXIsProcessTrusted() {
            needs([.accessibility], "Eddeh needs your OK to scroll \(window.browser.name) for you.")
            return
        }
        status = nil
        progress = 0
        stage = "Starting"
        task = Task { @MainActor in
            defer { progress = nil }
            let capture = BrowserPageCapture(window: window)
            capture.onAsking = { [weak self] asking in self?.holdPanel(asking) }
            capture.onStart = { [weak self] in
                self?.closePanel()
                HUD.shared.show("Capturing the page · switch apps to stop", symbol: "safari", duration: 2.5)
            }
            do {
                let outcome = try await capture.capture { [weak self] stage, value in
                    if self?.stage != stage { DebugHooks.note("web stage: \(stage)") }
                    self?.stage = stage
                    self?.progress = value
                }
                try Task.checkCancellation()
                try await save(outcome.result, hint: outcome.hint)
                DebugHooks.note("web: \(window.browser.name) window -> saved, hint \(outcome.hint != nil)")
            } catch is CancellationError {
                status = nil
            } catch BrowserCaptureError.noAccessibility {
                status = BrowserCaptureError.noAccessibility.localizedDescription
                needs([.accessibility], "Eddeh needs your OK to scroll \(window.browser.name) for you.")
            } catch {
                status = error.localizedDescription
                HUD.shared.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill", duration: 3)
                DebugHooks.note("web: \(window.browser.name) window failed: \(error)")
            }
        }
    }

    /// Writes the page to history and the clipboard, and says so.
    private func save(_ result: WebPageCapture.Result, hint: String? = nil) async throws {
        let fileURL = history.makeFileURL()
        let image = SendableImage(image: result.image)
        let written = await Task.detached(priority: .userInitiated) {
            Self.writePNG(image, to: fileURL)
        }.value
        guard written, let shot = history.add(fileURL: fileURL, kind: .web, source: result.host) else {
            throw WebCaptureError.snapshotFailed
        }
        Clipboard.copyImage(at: fileURL)
        let bytes = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
        status = "\(result.host) · \(shot.sizeText) px · \(size)"
            + (result.cut ? ". Cut at \(result.image.height.formatted()) px." : "")
            + (hint.map { "\n" + $0 } ?? "")
        onSaved(shot)
        HUD.shared.show("Whole page saved to history and copied", imageURL: history.url(for: shot))
        DebugHooks.note("web: saved \(shot.sizeText) \(size) cut=\(result.cut)")
    }

    var isBusy: Bool { progress != nil }

    /// When the panel opens: a web address on the clipboard wins over the
    /// last one used.
    func prefillFromClipboard() {
        guard !isBusy, let text = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            text.count < 2000, text.lowercased().hasPrefix("http"),
            WebPageCapture.url(from: text) != nil
        else { return }
        address = text
    }

    func start() {
        guard !isBusy else { return }
        guard let url = WebPageCapture.url(from: address) else {
            status = WebCaptureError.badAddress.localizedDescription
            return
        }
        UserDefaults.standard.set(address, forKey: "WebCaptureAddress")
        status = nil
        progress = 0
        stage = "Loading"
        let device = device
        task = Task { @MainActor in
            defer { progress = nil }
            let capture = WebPageCapture()
            do {
                let result = try await capture.capture(url, device: device) { [weak self] stage, value in
                    if self?.stage != stage { DebugHooks.note("web stage: \(stage)") }
                    self?.stage = stage
                    self?.progress = value
                }
                try Task.checkCancellation()
                try await save(result)
                DebugHooks.note("web: \(url.absoluteString) \(device.rawValue)")
            } catch is CancellationError {
                status = nil
            } catch {
                status = error.localizedDescription
                HUD.shared.show(error.localizedDescription, symbol: "exclamationmark.triangle.fill", duration: 3)
                DebugHooks.note("web: \(url.absoluteString) failed: \(error)")
            }
        }
    }

    func cancel() {
        task?.cancel()
        task = nil
    }

    nonisolated private static func writePNG(_ image: SendableImage, to url: URL) -> Bool {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
        else { return false }
        CGImageDestinationAddImage(destination, image.image, nil)
        return CGImageDestinationFinalize(destination)
    }
}
