import AppKit
import ImageIO

/// The QR tool's debug hooks (DebugHooks, verb `qr`). Results go to the
/// debug log or a JSON file; a code's text is logged only by its length
/// and kind, never in full (a Wi-Fi code holds a password).
@MainActor
enum QRDebug {
    static func run(_ arg: String, _ arg2: String, model: AppModel) async {
        let codes = QRCodes.shared
        switch arg {
        case "scan":
            // qr scan: as ⌃⌥J. qr scan x,y,w,h: that rectangle, in global
            // top-left points, no crosshair.
            model.scanQR(rect: arg2.isEmpty ? nil : arg2)
        case "area":
            // As the panel's Scan an Area: waits for a drag.
            model.scanQR(area: true)
        case "file":
            // qr file <png>: read a picture the way a scan does; writes
            // /tmp/eddeh-qr-file.json with each code's kind, length and box.
            guard
                let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: arg2) as CFURL, nil),
                let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
            else { return DebugHooks.note("qr: can't read \(arg2)") }
            let found = await QRReader.codes(in: image)
            let out = found.map {
                ["symbol": $0.payload.symbol, "chars": $0.payload.text.count,
                 "box": [$0.box.minX, $0.box.minY, $0.box.width, $0.box.height]] as [String: Any]
            }
            DebugHooks.note("qr: file \(image.width)x\(image.height), \(found.count) codes")
            write(out, to: "/tmp/eddeh-qr-file.json")
        case "make":
            // qr make <png path> <text>: the panel's code for that text,
            // saved as a PNG, then read back to check it.
            let words = arg2.split(separator: " ", maxSplits: 1).map(String.init)
            guard words.count == 2, let image = QRMaker.image(for: words[1]), let data = QRMaker.png(image)
            else { return DebugHooks.note("qr: make needs <png path> <text>") }
            try? data.write(to: URL(fileURLWithPath: words[0]))
            let back = await QRReader.codes(in: image)
            DebugHooks.note("qr: made \(image.width) px, reads back \(back.first?.payload.text == words[1] ? "the same" : "differently")")
        case "text":
            codes.mode = .text
            codes.text = arg2
        case "wifi":
            // qr wifi: what the panel would fill in (name and saved
            // networks; never the password).
            codes.mode = .wifi
            let current = await WiFiInfo.currentNetwork()
            let saved = await WiFiInfo.savedNetworks()
            DebugHooks.note("qr: wifi interface \(WiFiInfo.interfaceName), current \(current == nil ? "unknown" : "known"), \(saved.count) saved")
        case "clear":
            codes.clearRecent()
        case "state":
            let state: [String: Any] = [
                "mode": codes.mode.rawValue,
                "recent": codes.recent.map { ["symbol": $0.symbol, "chars": $0.text.count] },
                "lastScan": codes.lastScan.count,
                "scanning": codes.scanning,
                "makeChars": codes.makePayload.count,
                "madePixels": codes.made?.width ?? 0,
                "tooLong": codes.tooLong,
                "wifiNameKnown": !codes.wifi.name.isEmpty,
                "wifiPasswordFilled": !codes.wifi.password.isEmpty,
                "savedNetworks": codes.savedNetworks.count,
            ]
            write(state, to: arg2.isEmpty ? "/tmp/eddeh-qr.json" : arg2)
        default:
            model.perform(.qr)
        }
    }

    private static func write(_ object: Any, to path: String) {
        if let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}
