import AppKit
import SwiftUI

/// Picked colors: the last nine picks and the favorites, kept in
/// ~/Library/Application Support/Eddeh/Colors.json. Also the Colors
/// panel's state: the color shown, the convert field and the copy format.
@MainActor
final class ColorLibrary: ObservableObject {
    static let shared = ColorLibrary()
    static let recentLimit = 9
    static let favoriteLimit = 36

    struct Entry: Codable, Identifiable, Hashable {
        var id = UUID()
        var color: ColorValue
        var date: Date
    }

    private struct Stored: Codable {
        var recent: [Entry]
        var favorites: [Entry]
    }

    /// Newest first.
    @Published private(set) var recent: [Entry] = []
    /// In the order they were added.
    @Published private(set) var favorites: [Entry] = []
    /// The color the panel shows, when the field is empty.
    @Published var selection: ColorValue?
    /// The Convert field.
    @Published var input = ""

    /// What a pick copies (UserDefaults `ColorCopyFormat`).
    @Published var copyFormat: ColorFormat {
        didSet { UserDefaults.standard.set(copyFormat.rawValue, forKey: "ColorCopyFormat") }
    }

    private(set) var fileURL: URL

    static var defaultURL: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Eddeh/Colors.json")
    }

    private init() {
        copyFormat = ColorFormat(rawValue: UserDefaults.standard.string(forKey: "ColorCopyFormat") ?? "") ?? .hex
        fileURL = Self.defaultURL
        load()
    }

    /// The color typed in the field, if it reads as one.
    var typed: ColorValue? { ColorValue(css: input) }

    /// What the panel shows: the typed color, else the selected one, else
    /// the last pick.
    var current: ColorValue? {
        typed ?? selection ?? recent.first?.color ?? favorites.first?.color
    }

    func isFavorite(_ color: ColorValue) -> Bool {
        favorites.contains { $0.color.key == color.key }
    }

    /// A new pick goes to the top; the same color again moves up.
    func add(_ color: ColorValue) {
        recent.removeAll { $0.color.key == color.key }
        recent.insert(Entry(color: color, date: Date()), at: 0)
        if recent.count > Self.recentLimit { recent.removeLast(recent.count - Self.recentLimit) }
        save()
    }

    func toggleFavorite(_ color: ColorValue) {
        if isFavorite(color) {
            favorites.removeAll { $0.color.key == color.key }
        } else {
            favorites.append(Entry(color: color, date: Date()))
            if favorites.count > Self.favoriteLimit { favorites.removeFirst(favorites.count - Self.favoriteLimit) }
        }
        save()
    }

    func removeRecent(_ entry: Entry) {
        recent.removeAll { $0.id == entry.id }
        if selection?.key == entry.color.key { selection = nil }
        save()
    }

    func clearRecent() {
        recent.removeAll()
        selection = nil
        save()
    }

    /// Puts the color on the clipboard as text in that format.
    @discardableResult
    func copy(_ color: ColorValue, as format: ColorFormat) -> String {
        let text = format.string(for: color)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        return text
    }

    // MARK: Storage

    /// Debug hook: a sample file for screenshots, or nil for the real one.
    func useFile(_ url: URL?) {
        fileURL = url ?? Self.defaultURL
        selection = nil
        input = ""
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else {
            recent = []
            favorites = []
            return
        }
        recent = Array(stored.recent.prefix(Self.recentLimit))
        favorites = stored.favorites
    }

    private func save() {
        let stored = Stored(recent: recent, favorites: favorites)
        guard let data = try? JSONEncoder().encode(stored) else { return }
        try? FileManager.default.createDirectory(at: fileURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: fileURL, options: .atomic)
    }
}

/// The system's color loupe (NSColorSampler), the same one the macOS color
/// panel's eyedropper shows. It needs no Screen Recording permission.
@MainActor
enum ScreenColorPicker {
    private static var sampler: NSColorSampler?

    static var isPicking: Bool { sampler != nil }

    /// The color under the click, or nil when Esc cancels.
    static func pick() async -> ColorValue? {
        return await withCheckedContinuation { continuation in
            let sampler = NSColorSampler()
            Self.sampler = sampler
            sampler.show { color in
                let value = color.flatMap(ColorValue.init(nsColor:))
                continuation.resume(returning: value)
                Task { @MainActor in Self.sampler = nil }
            }
        }
    }
}
