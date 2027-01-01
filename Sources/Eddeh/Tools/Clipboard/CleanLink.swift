import AppKit

/// Clean link (⌃⌥L, the Tools button, "Copy/Paste Clean Link" in the
/// Clipboard panel): the link on the clipboard without its tracking parts
/// (LinkCleaner). Only when asked: a copy is never changed by itself.
@MainActor
enum CleanLink {
    enum Outcome: Equatable {
        /// Parts taken out, links changed.
        case cleaned(removed: Int, links: Int)
        case alreadyClean
        case noLink
    }

    private static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    private static let urlName = NSPasteboard.PasteboardType("public.url-name")

    /// Cleans the links on the clipboard and puts the result back, with its
    /// rich text and HTML cleaned too. Other formats (web archives, browser
    /// bookmarks) are left out, since they would still carry the old link.
    @discardableResult
    static func cleanClipboard(history: ClipboardHistory? = nil) -> Outcome {
        let pasteboard = NSPasteboard.general
        let types = pasteboard.types ?? []
        // A password or a file is never touched.
        if types.contains(concealed) { return .noLink }
        if let files = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]),
           !files.isEmpty { return .noLink }
        let urlString = pasteboard.string(forType: .URL)
        guard let text = pasteboard.string(forType: .string) ?? urlString,
              text.range(of: "http", options: .caseInsensitive) != nil else { return .noLink }
        guard let result = LinkCleaner.clean(text: text) else {
            return LinkCleaner.linkRanges(in: text).isEmpty ? .noLink : .alreadyClean
        }

        let entry = NSPasteboardItem()
        entry.setString(result.text, forType: .string)
        if let urlString {
            entry.setString(LinkCleaner.clean(text: urlString)?.text ?? urlString, forType: .URL)
        }
        if let title = pasteboard.string(forType: urlName) { entry.setString(title, forType: urlName) }
        for type in [NSPasteboard.PasteboardType.html, .rtf] {
            if let data = pasteboard.data(forType: type) { entry.setData(cleaned(data, type: type), forType: type) }
        }
        let original = text
        pasteboard.clearContents()
        pasteboard.writeObjects([entry])
        // The history records the clean copy; the tracked one goes.
        history?.forgetText(original)
        DebugHooks.note("link clean: \(result.removed) parts out of \(result.links) links")
        return .cleaned(removed: result.removed, links: result.links)
    }

    /// The links in an HTML or RTF copy, cleaned. RTF is ASCII with escapes,
    /// and a link in it has none, so it is cleaned as text.
    static func cleaned(_ data: Data, type: NSPasteboard.PasteboardType) -> Data {
        if type == .html {
            guard let html = String(data: data, encoding: .utf8), let result = LinkCleaner.clean(html: html) else { return data }
            return Data(result.text.utf8)
        }
        guard let rtf = String(data: data, encoding: .isoLatin1), let result = LinkCleaner.clean(text: rtf),
              let back = result.text.data(using: .isoLatin1) else { return data }
        return back
    }

    /// What the confirmation says.
    static func message(for outcome: Outcome) -> (String, String) {
        switch outcome {
        case let .cleaned(removed, links):
            let parts = removed == 1 ? "1 tracking part" : "\(removed) tracking parts"
            return (links == 1 ? "Link cleaned · \(parts) removed" : "\(links) links cleaned · \(parts) removed", "link")
        case .alreadyClean:
            return ("This link has no tracking", "checkmark")
        case .noLink:
            return ("No link on the clipboard", "link")
        }
    }
}

extension ClipboardHistory {
    /// The Clipboard panel's Copy/Paste Clean Link: the item itself becomes
    /// the clean link (and its rich text and HTML copies), so the history
    /// keeps no tracked copy of it. nil when it has nothing to clean.
    func cleanLinks(in item: ClipItem) -> ClipItem? {
        guard item.kind == .text, item.secret == nil, let text = item.text,
              let result = LinkCleaner.clean(text: text),
              let index = items.firstIndex(where: { $0.id == item.id }) else { return nil }
        var clean = items[index]
        clean.text = result.text
        clean.bytes = result.text.utf8.count
        for (type, name) in clean.extras ?? [:] {
            guard let data = try? Data(contentsOf: url(name)) else { continue }
            try? CleanLink.cleaned(data, type: NSPasteboard.PasteboardType(type)).write(to: url(name), options: .atomic)
        }
        // The same clean text already in the list: that one goes.
        if let duplicate = items.firstIndex(where: { $0.id != item.id && $0.kind == .text && $0.text == result.text && !$0.pinned }) {
            delete(items[duplicate])
        }
        replace(clean)
        return clean
    }
}

extension AppModel {
    /// ⌃⌥L and the Tools button: the link on the clipboard, cleaned in place.
    func cleanClipboardLink() {
        closePopover()
        let (message, symbol) = CleanLink.message(for: CleanLink.cleanClipboard(history: clips))
        HUD.shared.show(message, symbol: symbol, duration: 2)
    }

    /// The Clipboard panel's menu: the item becomes its clean link, then is pasted.
    func pasteCleanLink(_ item: ClipItem) {
        pasteClip(clips.cleanLinks(in: item) ?? item, plain: false)
    }

    func copyCleanLink(_ item: ClipItem) {
        guard let clean = clips.cleanLinks(in: item) else {
            copyClip(item)
            return
        }
        clips.write(clean)
        closePopover()
        HUD.shared.show("Clean link copied", symbol: "link")
    }
}
