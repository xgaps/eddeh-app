import AppKit
import CoreGraphics
import ImageIO

enum AreaSelection {
    case image(CGImage)
    case cancelled
    case needsPermission
    case failed(String)
}

enum CaptureResult {
    case saved(Shot)
    case cancelled
    case needsPermission
    case failed(String)
}

/// Takes screenshots with macOS's own /usr/sbin/screencapture, so area and
/// window selection look and behave exactly like ⌘⇧4: crosshair, live size,
/// Esc to cancel, window highlight. The tool runs as our child process, so the
/// Screen Recording permission it needs is Eddeh's.
@MainActor
final class CaptureService {
    private let history: CaptureHistory
    private var busy = false

    init(history: CaptureHistory) {
        self.history = history
    }

    /// `choosesScreen`: for a full-screen capture on a Mac with more than
    /// one screen, ask which one (ScreenPicker) instead of taking the
    /// screen under the pointer; the Screen button does, since the pointer
    /// is on the panel's screen when it is clicked. `display` names the
    /// screen outright (the debug hooks).
    func capture(_ kind: CaptureKind, choosesScreen: Bool = false,
                 display: CGDirectDisplayID? = nil) async -> CaptureResult {
        guard !busy else { return .cancelled }
        guard CGPreflightScreenCaptureAccess() else {
            // The caller opens Permissions, which explains it before asking.
            return .needsPermission
        }
        busy = true
        defer { busy = false }

        let url = history.makeFileURL()
        var args = ["-t", "png"]
        switch kind {
        case .area: args += ["-i", "-s"]
        case .window: args += ["-i", "-w"]
        case .screen:
            let target: CGDirectDisplayID?
            if let display {
                target = display
            } else if choosesScreen, NSScreen.screens.count > 1 {
                guard let picked = await ScreenPicker.pick() else { return .cancelled }
                target = picked
                // Let the chooser leave the screen and the app from before
                // come back in front before the shot.
                try? await Task.sleep(nanoseconds: 300_000_000)
            } else {
                target = Self.displayUnderMouse()
            }
            let number = Self.displayNumber(of: target)
            let name = NSScreen.screens.first(where: { $0.displayID == target })?.localizedName ?? "?"
            let id = target.map { String($0) } ?? "none"
            DebugHooks.note("capture: screen \(name), display \(id), -D \(number)")
            args += ["-D", String(number)]
        case .web, .recording: return .cancelled  // WebCaptureController, ScreenRecorder
        }
        args.append(url.path)

        let status = await Self.runScreencapture(args)
        guard FileManager.default.fileExists(atPath: url.path) else {
            // Esc during an interactive capture leaves no file behind.
            if kind == .screen || status < 0 {
                return .failed("The screenshot didn't save (screencapture exit \(status))")
            }
            return .cancelled
        }
        guard let shot = history.add(fileURL: url, kind: kind) else {
            return .failed("The screenshot saved but couldn't be read")
        }
        Clipboard.copyImage(at: url)
        return .saved(shot)
    }

    /// Lets the person select an area with Eddeh's own crosshair
    /// (AreaSelector) and returns its pixels, without saving to history or
    /// touching the clipboard. Used by text capture. The pixels are taken
    /// in Eddeh's process: screencapture launched by Eddeh only saw the
    /// wallpaper. `rect` ("x,y,w,h" in global top-left points) skips the
    /// selection; the debug hooks use it to test without dragging.
    func selectArea(rect: String? = nil) async -> AreaSelection {
        guard !busy else { return .cancelled }
        guard CGPreflightScreenCaptureAccess() else { return .needsPermission }
        busy = true
        defer { busy = false }

        let area: CGRect
        if let rect {
            let numbers = rect.split(separator: ",").compactMap { Double($0) }
            guard numbers.count == 4 else { return .failed("Bad region \(rect)") }
            area = CGRect(x: numbers[0], y: numbers[1], width: numbers[2], height: numbers[3])
        } else {
            guard let selected = await AreaSelector.select() else { return .cancelled }
            area = selected
            // Let the selection windows leave the screen before the shot.
            try? await Task.sleep(nanoseconds: 120_000_000)
        }
        guard let image = CGWindowListCreateImage(area, .optionOnScreenOnly, kCGNullWindowID, [.bestResolution])
        else { return .failed("The selection couldn't be captured") }
        return .image(image)
    }

    /// Saves a selection from `selectArea` to history as an area capture.
    func save(_ image: CGImage) -> Shot? {
        let url = history.makeFileURL()
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return history.add(fileURL: url, kind: .area)
    }

    private static func runScreencapture(_ args: [String]) async -> Int32 {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
            process.arguments = args
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: -1)
            }
        }
    }

    private static func displayUnderMouse() -> CGDirectDisplayID? {
        let mouse = NSEvent.mouseLocation
        return NSScreen.screens.first(where: { NSMouseInRect(mouse, $0.frame, false) })?.displayID
    }

    /// screencapture numbers displays from 1 in the order of the active display
    /// list, where 1 is the main display.
    private static func displayNumber(of display: CGDirectDisplayID?) -> Int {
        guard let display else { return 1 }
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return 1 }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return 1 }
        guard let index = ids.firstIndex(of: display) else { return 1 }
        return index + 1
    }
}

enum Clipboard {
    /// Puts the image on the clipboard as PNG and TIFF, the way macOS
    /// screenshots do, so it pastes into chat apps, docs and image editors.
    static func copyImage(at url: URL) {
        guard let data = try? Data(contentsOf: url) else { return }
        let item = NSPasteboardItem()
        item.setData(data, forType: .png)
        // A whole web page as TIFF can pass 200 MB; PNG alone pastes fine
        // in today's apps, so big images skip the TIFF copy.
        let image = NSImage(data: data)
        let pixels = image?.representations.first.map { $0.pixelsWide * $0.pixelsHigh } ?? 0
        if pixels < 16_000_000, let tiff = image?.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }

    /// Puts a file on the clipboard, as Finder's Copy does: a recording
    /// pastes as the movie into Messages, Slack, Mail and Finder.
    static func copyFile(at url: URL) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([url as NSURL])
    }

    /// Puts recognized text on the clipboard: Markdown as plain text for
    /// editors and terminals, and HTML and RTF with real headings, lists
    /// and tables for rich text apps such as Notes, Mail and Pages.
    static func copyText(_ layout: TextLayout) {
        let item = NSPasteboardItem()
        item.setString(layout.markdown, forType: .string)
        let structured = layout.blocks.contains {
            if case .paragraph = $0 { return false }
            return true
        }
        if structured {
            let html = layout.html
            item.setString(html, forType: .html)
            if let data = html.data(using: .utf8),
               let rich = try? NSAttributedString(
                   data: data,
                   options: [.documentType: NSAttributedString.DocumentType.html,
                             .characterEncoding: String.Encoding.utf8.rawValue],
                   documentAttributes: nil),
               let rtf = try? rich.data(from: NSRange(location: 0, length: rich.length),
                                        documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
                item.setData(rtf, forType: .rtf)
            }
        }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([item])
    }
}
