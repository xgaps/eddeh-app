import Foundation

/// A rule names a part for a folder or file inside a place: by where it
/// is under the place ("*/Cache", one pattern per folder level) or by its
/// name anywhere under it ("**/node_modules").
struct StorageRule: Sendable {
    /// The pattern's folder levels, or the one name of a "**/" rule.
    let levels: [String]
    /// Which levels hold a wildcard (*, ?, [); the others are compared as text.
    let wild: [Bool]
    /// Matches by name anywhere under the place.
    let anywhere: Bool
    /// The part's key (see `StorageCatalog.kinds`).
    let kind: String
    /// "child:<name>": only a folder that holds <name>. "sibling:<name>":
    /// only beside <name>. "buildtag": only a folder with Cargo's or Swift
    /// Package Manager's CACHEDIR.TAG. "older:<days>": only what hasn't
    /// changed for that many days. Joined by "|" (any) and "," (all).
    /// nil: always.
    let condition: String?
}

/// A place the catalog names for an item.
struct StoragePlace: Sendable {
    /// With ~ for the home folder, $TMPDIR, and * in a name.
    let path: String
    let kind: String
    let rules: [StorageRule]
    /// macOS refuses it, or asks, unless Eddeh has Full Disk Access.
    let fullAccess: Bool
}

/// An app or a kind of data the catalog knows.
struct StorageItemSpec: Sendable {
    let id: String
    let name: String
    let group: String
    let about: String
    let bundles: [String]
    let names: [String]
    let symbol: String?
    let folder: Bool
    /// For an item that is a bucket of folders: whether they can go, and
    /// what they are.
    let clear: String
    let what: String
    /// The item's own words for a part, over the shared ones.
    let kinds: [String: [String: String]]
    let places: [StoragePlace]
}

/// A folder whose children are shared out: apps, apps' data by owner, a
/// bucket of folders under one item, or the home folder.
struct StorageRoot: Sendable {
    let path: String
    /// "apps", "appdata", "bucket" or "home".
    let type: String
    let kind: String
    let rules: [StorageRule]
    let item: String
    let fullAccess: Bool
    /// Children macOS refuses without Full Disk Access.
    let skipWithoutFullAccess: [String]
}

struct StorageGroup: Sendable, Identifiable {
    let id: String
    let name: String
}

/// What Storage knows about where space goes: scripts/storage/catalog.json,
/// carried in StorageCatalogData. scripts/storage/scan.py reads the same
/// file and does the same steps, to try a change without building the app.
struct StorageCatalog: Sendable {
    let groups: [StorageGroup]
    /// A part's name, what it is, whether it can go ("safe", "care",
    /// "keep") and how, by key.
    let kinds: [String: [String: String]]
    /// Rules that several places share, by name ("chromium", "projects").
    let ruleSets: [String: [StorageRule]]
    let roots: [StorageRoot]
    let items: [StorageItemSpec]
    /// Sentences the scan needs for what the catalog doesn't name: "left"
    /// (a folder no app in Applications owns) and "appFolder" (a folder in
    /// Applications that isn't one app's).
    let words: [String: String]
    /// A line about an app the catalog doesn't name, by its App Store
    /// category without "public.app-category." ("games": "A game.").
    let categories: [String: String]
    /// The group for such an app, by category; "apps" for the rest.
    let categoryGroups: [String: String]

    static let shared = StorageCatalog(json: StorageCatalogData.json)

    init(json: String) {
        let root = (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any] ?? [:]
        let sets = (root["rules"] as? [String: Any] ?? [:]).mapValues { Self.rules(listed: $0) }

        func rules(_ spec: Any?) -> [StorageRule] {
            if let names = spec as? String {
                return names.split(separator: "+").flatMap { sets[String($0)] ?? [] }
            }
            return Self.rules(listed: spec)
        }

        ruleSets = sets
        groups = (root["groups"] as? [[String: Any]] ?? []).map {
            StorageGroup(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "")
        }
        kinds = Self.words(root["kinds"])
        words = root["words"] as? [String: String] ?? [:]
        categories = root["categories"] as? [String: String] ?? [:]
        categoryGroups = root["categoryGroups"] as? [String: String] ?? [:]
        roots = (root["roots"] as? [[String: Any]] ?? []).map { entry in
            StorageRoot(path: entry["path"] as? String ?? "",
                        type: entry["type"] as? String ?? "",
                        kind: entry["kind"] as? String ?? "data",
                        rules: rules(entry["rules"]),
                        item: entry["item"] as? String ?? "",
                        fullAccess: entry["fullAccess"] as? Bool ?? false,
                        skipWithoutFullAccess: entry["skipWithoutFullAccess"] as? [String] ?? [])
        }
        items = (root["items"] as? [[String: Any]] ?? []).map { entry in
            let places = (entry["places"] as? [[String: Any]] ?? []).map { place in
                StoragePlace(path: place["path"] as? String ?? "",
                             kind: place["kind"] as? String ?? "data",
                             rules: rules(place["rules"]),
                             fullAccess: place["fullAccess"] as? Bool ?? false)
            }
            return StorageItemSpec(id: entry["id"] as? String ?? "",
                                   name: entry["name"] as? String ?? "",
                                   group: entry["group"] as? String ?? "other",
                                   about: entry["about"] as? String ?? "",
                                   bundles: entry["bundles"] as? [String] ?? [],
                                   names: entry["names"] as? [String] ?? [],
                                   symbol: entry["symbol"] as? String,
                                   folder: entry["folder"] as? Bool ?? false,
                                   clear: entry["clear"] as? String ?? "keep",
                                   what: entry["what"] as? String ?? "",
                                   kinds: Self.words(entry["kinds"]),
                                   places: places)
        }
    }

    /// [["*/Cache", "cache"], ["**/Pods", "build", "sibling:Podfile"]].
    private static func rules(listed spec: Any?) -> [StorageRule] {
        (spec as? [[String]] ?? []).compactMap { rule in
            guard rule.count >= 2 else { return nil }
            let anywhere = rule[0].hasPrefix("**/")
            let pattern = anywhere ? String(rule[0].dropFirst(3)) : rule[0]
            let levels = anywhere ? [pattern] : pattern.components(separatedBy: "/")
            let wild = levels.map { level in level.contains { $0 == "*" || $0 == "?" || $0 == "[" } }
            return StorageRule(levels: levels, wild: wild, anywhere: anywhere, kind: rule[1],
                               condition: rule.count > 2 ? rule[2] : nil)
        }
    }

    private static func words(_ value: Any?) -> [String: [String: String]] {
        (value as? [String: Any] ?? [:]).compactMapValues { $0 as? [String: String] }
    }

    func groupName(_ id: String) -> String {
        groups.first { $0.id == id }?.name ?? "Other"
    }
}
