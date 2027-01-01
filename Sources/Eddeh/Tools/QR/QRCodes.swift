import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins
import CoreWLAN
import Vision

// QR codes (2026-12-28). Ahmed said "all 6" to the coordinator's list of
// tools taken from Toolbox for Mac; this is item 1: "QR codes: read one on
// the screen, or make one from a link or your Wi-Fi".
//
// - Reading: every screen is captured inside Eddeh (as text capture does,
//   CGWindowListCreateImage) and Vision looks for codes. Nothing leaves the
//   Mac, and a link is never opened by itself: it is copied, and a click on
//   the confirmation opens it.
// - Making: Core Image's QR generator, black on white with a quiet zone of
//   four modules, copied, saved or dragged out as a PNG.

// MARK: What a code says

/// The text in a code, sorted by what it is for: a link opens, a Wi-Fi
/// code gives its password, anything else is text.
struct QRPayload: Equatable {
    enum Kind: Equatable {
        case link(URL)
        case wifi(WiFiCode)
        case email(String)
        case phone(String)
        case text
    }

    let text: String
    let kind: Kind

    init(_ text: String) {
        self.text = text
        self.kind = Self.classify(text)
    }

    private static func classify(_ text: String) -> Kind {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lower = trimmed.lowercased()
        if lower.hasPrefix("wifi:"), let code = WiFiCode(parsing: trimmed) { return .wifi(code) }
        if lower.hasPrefix("mailto:") { return .email(String(trimmed.dropFirst(7)).components(separatedBy: "?")[0]) }
        if lower.hasPrefix("tel:") { return .phone(String(trimmed.dropFirst(4))) }
        if !trimmed.contains(" "), !trimmed.contains("\n"), let url = URL(string: trimmed),
           let scheme = url.scheme?.lowercased(), ["http", "https"].contains(scheme), url.host != nil {
            return .link(url)
        }
        return .text
    }

    /// One line for a list row: the link without its scheme, the network's
    /// name, or the text's first line.
    var title: String {
        switch kind {
        case .link(let url):
            var shown = url.absoluteString
            for prefix in ["https://", "http://"] where shown.lowercased().hasPrefix(prefix) {
                shown.removeFirst(prefix.count)
            }
            if shown.hasPrefix("www.") { shown.removeFirst(4) }
            return shown.hasSuffix("/") ? String(shown.dropLast()) : shown
        case .wifi(let code): return "Wi-Fi “\(code.name)”"
        case .email(let address): return address
        case .phone(let number): return number
        case .text:
            let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
            return first.trimmingCharacters(in: .whitespaces)
        }
    }

    var symbol: String {
        switch kind {
        case .link: return "link"
        case .wifi: return "wifi"
        case .email: return "envelope"
        case .phone: return "phone"
        case .text: return "text.alignleft"
        }
    }
}

/// A Wi-Fi code, `WIFI:T:WPA;S:<name>;P:<password>;H:true;;`: what phones
/// read to join a network. In the name and password `\ ; , : "` are
/// escaped with a backslash.
struct WiFiCode: Equatable {
    enum Security: String, CaseIterable, Identifiable {
        case wpa = "WPA", wep = "WEP", none = "nopass"
        var id: String { rawValue }
        var title: String {
            switch self {
            case .wpa: return "WPA/WPA2/WPA3"
            case .wep: return "WEP"
            case .none: return "None"
            }
        }
    }

    var name: String
    var password: String
    var security: Security = .wpa
    var hidden = false

    var payload: String {
        var text = "WIFI:T:\(security.rawValue);S:\(Self.escape(name));"
        if security != .none { text += "P:\(Self.escape(password));" }
        if hidden { text += "H:true;" }
        return text + ";"
    }

    init(name: String, password: String, security: Security = .wpa, hidden: Bool = false) {
        self.name = name
        self.password = password
        self.security = security
        self.hidden = hidden
    }

    /// Reads the fields in any order; nil without a network name.
    init?(parsing text: String) {
        guard text.lowercased().hasPrefix("wifi:") else { return nil }
        var fields: [String: String] = [:]
        var key = ""
        var value = ""
        var readingKey = true
        var escaped = false
        for character in text.dropFirst(5) {
            if escaped {
                if readingKey { key.append(character) } else { value.append(character) }
                escaped = false
            } else if character == "\\" {
                escaped = true
            } else if readingKey && character == ":" {
                readingKey = false
            } else if character == ";" {
                if !key.isEmpty { fields[key.uppercased()] = value }
                key = ""
                value = ""
                readingKey = true
            } else if readingKey {
                key.append(character)
            } else {
                value.append(character)
            }
        }
        if !key.isEmpty, !readingKey { fields[key.uppercased()] = value }
        guard let name = fields["S"], !name.isEmpty else { return nil }
        self.name = name
        self.password = fields["P"] ?? ""
        switch (fields["T"] ?? "").uppercased() {
        case "WEP": security = .wep
        case "NOPASS", "": security = (fields["P"] ?? "").isEmpty ? .none : .wpa
        default: security = .wpa
        }
        hidden = (fields["H"] ?? "").lowercased() == "true"
    }

    private static func escape(_ text: String) -> String {
        var out = ""
        for character in text {
            if "\\;,:\"".contains(character) { out.append("\\") }
            out.append(character)
        }
        return out
    }
}

// MARK: Reading

/// Finds codes in an image with Vision, on the Mac.
enum QRReader {
    struct Found {
        let payload: QRPayload
        /// Where it is in the image, in pixels from the top left.
        let box: CGRect
    }

    static func codes(in image: CGImage) async -> [Found] {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                continuation.resume(returning: detect(image))
            }
        }
    }

    private static func detect(_ image: CGImage) -> [Found] {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr, .microQR, .aztec]
        let handler = VNImageRequestHandler(cgImage: image, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }
        let width = CGFloat(image.width)
        let height = CGFloat(image.height)
        var seen = Set<String>()
        return (request.results ?? []).compactMap { observation in
            guard let text = observation.payloadStringValue, !text.isEmpty, seen.insert(text).inserted
            else { return nil }
            let box = observation.boundingBox
            return Found(payload: QRPayload(text),
                         box: CGRect(x: box.minX * width, y: (1 - box.maxY) * height,
                                     width: box.width * width, height: box.height * height))
        }
    }

    /// Every screen, captured inside Eddeh (screencapture started by Eddeh
    /// only sees the wallpaper on Ahmed's Mac, see AreaSelector). Codes
    /// are sorted top to bottom, then left to right, in global space.
    static func scanScreens() async -> [QRPayload] {
        var displays = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(displays.count), &displays, &count) == .success else { return [] }
        var found: [(payload: QRPayload, place: CGPoint)] = []
        for display in displays.prefix(Int(count)) {
            let bounds = CGDisplayBounds(display)
            guard let image = CGWindowListCreateImage(bounds, .optionOnScreenOnly, kCGNullWindowID, [.bestResolution])
            else { continue }
            let scale = CGFloat(image.width) / max(bounds.width, 1)
            for code in await codes(in: image) where !found.contains(where: { $0.payload == code.payload }) {
                found.append((code.payload, CGPoint(x: bounds.minX + code.box.minX / scale,
                                                     y: bounds.minY + code.box.minY / scale)))
            }
        }
        return found.sorted {
            abs($0.place.y - $1.place.y) > 40 ? $0.place.y < $1.place.y : $0.place.x < $1.place.x
        }.map { $0.payload }
    }
}

// MARK: Making

enum QRMaker {
    /// Black modules on white with a four-module quiet zone, each module
    /// `module` pixels, drawn without smoothing so the edges stay sharp.
    /// Nil for empty text or text too long for a code (about 2,900 bytes
    /// at the medium correction level).
    static func image(for text: String, module: Int = 12) -> CGImage? {
        guard !text.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let context = CIContext(options: [.useSoftwareRenderer: false])
        guard let small = context.createCGImage(output, from: output.extent) else { return nil }
        // Core Image's code has a one-module margin of its own; three more
        // make the four a scanner expects.
        let margin = 3
        let side = (small.width + margin * 2) * module
        guard let bitmap = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpaceCreateDeviceGray(),
                                     bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        bitmap.setFillColor(gray: 1, alpha: 1)
        bitmap.fill(CGRect(x: 0, y: 0, width: side, height: side))
        bitmap.interpolationQuality = .none
        bitmap.draw(small, in: CGRect(x: margin * module, y: margin * module,
                                      width: small.width * module, height: small.height * module))
        return bitmap.makeImage()
    }

    static func png(_ image: CGImage) -> Data? {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
    }
}

// MARK: This Mac's Wi-Fi

/// The network this Mac is on, the ones it has joined, and a saved
/// password, for the Wi-Fi code. macOS 14.4 and later give an app the
/// network's name only with Location Services allowed, which Eddeh doesn't
/// ask for: then `networksetup` is tried, and if that says nothing either,
/// the name is typed or picked from the saved networks.
enum WiFiInfo {
    static var interfaceName: String {
        CWWiFiClient.shared().interface()?.interfaceName ?? "en0"
    }

    /// The current network's name, or nil.
    static func currentNetwork() async -> String? {
        if let name = CWWiFiClient.shared().interface()?.ssid(), !name.isEmpty { return name }
        let output = await run("/usr/sbin/networksetup", ["-getairportnetwork", interfaceName])
        // "Current Wi-Fi Network: Home"; when it can't tell, a sentence
        // without the colon.
        guard let line = output?.split(separator: "\n").first, let colon = line.range(of: "Network: ")
        else { return nil }
        let name = line[colon.upperBound...].trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? nil : name
    }

    /// The networks this Mac has joined, most preferred first.
    static func savedNetworks() async -> [String] {
        guard let output = await run("/usr/sbin/networksetup", ["-listpreferredwirelessnetworks", interfaceName])
        else { return [] }
        // A heading line, then one network per line, indented with a tab.
        return output.split(separator: "\n").dropFirst()
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// The saved password, from the keychain. macOS asks for the Mac's
    /// password (or Touch ID) first; nil if that is cancelled or there is
    /// none.
    static func savedPassword(for network: String) async -> String? {
        let output = await run("/usr/bin/security",
                               ["find-generic-password", "-D", "AirPort network password", "-a", network, "-w"])
        let password = output?.trimmingCharacters(in: .newlines) ?? ""
        return password.isEmpty ? nil : password
    }

    /// The tool's standard output, or nil when it fails.
    private static func run(_ path: String, _ arguments: [String]) async -> String? {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { process in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: process.terminationStatus == 0 ? String(data: data, encoding: .utf8) : nil)
            }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: nil)
            }
        }
    }
}

// MARK: The panel's state

/// What the QR panel shows: the codes read lately and the code being made.
/// Nothing is written to disk: a code read can hold a Wi-Fi password.
@MainActor
final class QRCodes: ObservableObject {
    static let shared = QRCodes()

    enum MakeMode: String, CaseIterable, Identifiable {
        case text, wifi
        var id: String { rawValue }
        var title: String { self == .text ? "Link or Text" : "Wi-Fi" }
    }

    /// Codes read, newest first, at most eight.
    @Published private(set) var recent: [QRPayload] = []
    /// The codes of the last scan, when it found more than one.
    @Published var lastScan: [QRPayload] = []
    @Published var scanning = false

    @Published var mode = MakeMode(rawValue: UserDefaults.standard.string(forKey: "QRMakeMode") ?? "") ?? .text {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: "QRMakeMode") }
    }
    @Published var text = ""
    @Published var wifi = WiFiCode(name: "", password: "")
    @Published var savedNetworks: [String] = []
    /// While macOS asks for the Mac's password for the keychain.
    @Published var readingPassword = false
    @Published var passwordNote: String?

    /// What the code being made says, or "" while it would be empty.
    var makePayload: String {
        switch mode {
        case .text: return text.trimmingCharacters(in: .whitespacesAndNewlines)
        case .wifi: return wifi.name.isEmpty ? "" : wifi.payload
        }
    }

    /// The code being made, kept until its text changes.
    var made: CGImage? {
        let payload = makePayload
        if payload != madeFor {
            madeFor = payload
            madeImage = QRMaker.image(for: payload)
        }
        return madeImage
    }
    private var madeFor = ""
    private var madeImage: CGImage?

    /// The text is too long for one code.
    var tooLong: Bool { !makePayload.isEmpty && made == nil }

    func remember(_ payload: QRPayload) {
        recent.removeAll { $0 == payload }
        recent.insert(payload, at: 0)
        if recent.count > 8 { recent.removeLast(recent.count - 8) }
    }

    func clearRecent() {
        recent = []
        lastScan = []
    }

    /// The panel opened: a link on the clipboard goes into an empty text
    /// field, this Mac's network into an empty Wi-Fi name.
    func panelOpened() {
        if text.isEmpty, let copied = NSPasteboard.general.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           copied.count < 2000, case .link = QRPayload(copied).kind {
            text = copied
        }
        Task { @MainActor in
            savedNetworks = await WiFiInfo.savedNetworks()
            if wifi.name.isEmpty, let current = await WiFiInfo.currentNetwork() { wifi.name = current }
        }
    }

    /// Fills in the network's saved password; macOS asks first.
    func fillSavedPassword() async {
        let name = wifi.name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !readingPassword else { return }
        readingPassword = true
        passwordNote = nil
        defer { readingPassword = false }
        if let password = await WiFiInfo.savedPassword(for: name) {
            wifi.password = password
            if wifi.security == .none { wifi.security = .wpa }
        } else {
            passwordNote = "No saved password for “\(name)” was given. Type it in."
        }
    }

    /// The code being made as a PNG in a temporary folder, for Copy and
    /// dragging out.
    func madeFile() -> URL? {
        guard let image = made, let data = QRMaker.png(image) else { return nil }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Eddeh QR", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName)
        do {
            try data.write(to: url)
            return url
        } catch {
            return nil
        }
    }

    /// "QR code example.com.png", "QR code Wi-Fi Home.png".
    var fileName: String {
        let title: String
        switch mode {
        case .wifi: title = "Wi-Fi " + wifi.name
        case .text: title = QRPayload(makePayload).title
        }
        let cleaned = title.map { "/:\\".contains($0) ? "-" : $0 }.prefix(40)
        return "QR code \(String(cleaned).trimmingCharacters(in: .whitespaces)).png"
    }
}

// MARK: Actions

extension AppModel {
    /// The Tools button's panel, or turns to it.
    func showQR() {
        closeEddehBar()
        if popoverIsVisible { go(.qr) } else { route = .qr }
        openPopover()
    }

    /// ⌃⌥J and the panel's Scan button: reads every code on the screens.
    /// One code is used at once (see `useQR`); several open the panel with
    /// the list. `rect` (debug hooks, "x,y,w,h") or `area` scans part of
    /// the screen instead.
    func scanQR(area: Bool = false, rect: String? = nil) {
        let codes = QRCodes.shared
        guard !codes.scanning else { return }
        let reopen = popoverIsVisible && route == .qr
        closePopover()
        guard CGPreflightScreenCaptureAccess() else {
            needs([.screenRecording], reason: "Eddeh needs your OK to read QR codes on the screen.")
            return
        }
        codes.scanning = true
        Task { @MainActor in
            defer { codes.scanning = false }
            // Let the panel fade out, so a code it shows isn't read.
            try? await Task.sleep(nanoseconds: 180_000_000)
            let found: [QRPayload]
            if area || rect != nil {
                switch await capture.selectArea(rect: rect) {
                case .image(let image):
                    found = await QRReader.codes(in: image).map(\.payload)
                case .cancelled:
                    if reopen { showQR() }
                    return
                case .needsPermission:
                    needs([.screenRecording], reason: "Eddeh needs your OK to read QR codes on the screen.")
                    return
                case .failed(let message):
                    HUD.shared.show(message, symbol: "exclamationmark.triangle.fill", duration: 3)
                    return
                }
            } else {
                found = await QRReader.scanScreens()
            }
            DebugHooks.note("qr: found \(found.count): " + found.map { "\($0.symbol) \($0.text.count) chars" }.joined(separator: ", "))
            for payload in found.reversed() { codes.remember(payload) }
            switch found.count {
            case 0:
                codes.lastScan = []
                HUD.shared.show(area || rect != nil ? "No QR code in that area" : "No QR code on the screen",
                                symbol: "qrcode.viewfinder", duration: 2.2)
                if reopen { showQR() }
            case 1:
                codes.lastScan = []
                useQR(found[0])
                if reopen { showQR() }
            default:
                codes.lastScan = found
                showQR()
            }
        }
    }

    /// A code read: a link is copied (a click on the confirmation opens
    /// it; it never opens by itself), a Wi-Fi code's password is copied
    /// the way the Password tool copies one (cleared after a minute, kept
    /// out of Clipboard history), anything else is copied as text.
    func useQR(_ payload: QRPayload) {
        switch payload.kind {
        case .link(let url):
            copyString(url.absoluteString)
            HUD.shared.show("Copied \(url.host ?? "link") · click to open", symbol: "qrcode", duration: 3,
                            onClick: { NSWorkspace.shared.open(url) })
        case .wifi(let code):
            if code.password.isEmpty {
                HUD.shared.show("“\(code.name)” has no password", symbol: "wifi", duration: 2.5)
            } else {
                PasswordClipboard.copy(code.password)
                HUD.shared.show("Copied the password for “\(code.name)”", symbol: "wifi", duration: 2.5)
            }
        case .email(let address):
            copyString(address)
            HUD.shared.show("Copied \(address)", symbol: "envelope")
        case .phone(let number):
            copyString(number)
            HUD.shared.show("Copied \(number)", symbol: "phone")
        case .text:
            copyString(payload.text)
            HUD.shared.show("Copied the QR code's text", symbol: "qrcode")
        }
    }

    /// Opens what a code says: a link in the browser, an address in Mail.
    func openQR(_ payload: QRPayload) {
        switch payload.kind {
        case .link(let url):
            closePopover()
            NSWorkspace.shared.open(url)
        case .email, .phone:
            if let url = URL(string: payload.text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                closePopover()
                NSWorkspace.shared.open(url)
            }
        case .wifi, .text:
            useQR(payload)
        }
    }

    /// Copy Image: the code being made, as PNG and TIFF.
    func copyMadeQR() {
        guard let url = QRCodes.shared.madeFile() else { return }
        Clipboard.copyImage(at: url)
        closePopover()
        HUD.shared.show("QR code copied", imageURL: url)
    }

    /// Save: the code being made into Downloads; a click on the
    /// confirmation shows it in Finder.
    func saveMadeQR() {
        let codes = QRCodes.shared
        guard let image = codes.made, let data = QRMaker.png(image) else { return }
        let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads")
        var url = downloads.appendingPathComponent(codes.fileName)
        let base = url.deletingPathExtension().lastPathComponent
        var number = 2
        while FileManager.default.fileExists(atPath: url.path) {
            url = downloads.appendingPathComponent("\(base) \(number).png")
            number += 1
        }
        do {
            try data.write(to: url)
        } catch {
            HUD.shared.show("The QR code couldn't be saved", symbol: "exclamationmark.triangle.fill", duration: 3)
            return
        }
        DebugHooks.note("qr: saved \(url.lastPathComponent), \(image.width) px")
        closePopover()
        HUD.shared.show("Saved to Downloads · click to show", imageURL: url, duration: 3,
                        onClick: { NSWorkspace.shared.activateFileViewerSelecting([url]) })
    }

    /// The saved Wi-Fi password: macOS asks for the Mac's password over
    /// the panel, which stays open meanwhile.
    func fillQRWiFiPassword() {
        holdsPanelOpen = true
        Task { @MainActor in
            await QRCodes.shared.fillSavedPassword()
            holdsPanelOpen = false
            if popoverIsVisible { openPopover() }
        }
    }

    private func copyString(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
    }
}
