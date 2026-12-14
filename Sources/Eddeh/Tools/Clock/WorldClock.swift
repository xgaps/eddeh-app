import Foundation

/// A city on the world clock: a time zone and the name shown for it.
struct ClockCity: Codable, Identifiable, Equatable, Hashable {
    /// The time zone identifier, such as "Asia/Tokyo".
    let zone: String
    let name: String

    var id: String { "\(zone)|\(name)" }
    var timeZone: TimeZone { TimeZone(identifier: zone) ?? .current }

    /// The region part of the identifier, "America" or "Asia", for search results.
    var region: String {
        let parts = zone.split(separator: "/")
        return parts.count > 1 ? parts[0].replacingOccurrences(of: "_", with: " ") : ""
    }
}

/// The world clock's cities, saved in UserDefaults (`WorldClockCities`).
/// The home's Clock card shows the first two; the Clock panel lists all
/// of them and adds more from a search over macOS's time zones.
@MainActor
final class WorldClock: ObservableObject {
    static let shared = WorldClock()
    static let maxCities = 8

    @Published private(set) var cities: [ClockCity]
    @Published var query = ""
    /// The highlighted search result, moved with the arrow keys.
    @Published var selectedIndex = 0

    private let key = "WorldClockCities"

    private init() {
        if let data = UserDefaults.standard.data(forKey: key),
           let saved = try? JSONDecoder().decode([ClockCity].self, from: data) {
            cities = saved
        } else {
            cities = [ClockCity(zone: "America/New_York", name: "New York"),
                      ClockCity(zone: "Asia/Tokyo", name: "Tokyo")]
        }
    }

    var isFull: Bool { cities.count >= Self.maxCities }

    func add(_ city: ClockCity) {
        guard !cities.contains(city), !isFull else { return }
        cities.append(city)
        query = ""
        selectedIndex = 0
        save()
    }

    func remove(_ city: ClockCity) {
        cities.removeAll { $0 == city }
        save()
    }

    func moveToTop(_ city: ClockCity) {
        guard let index = cities.firstIndex(of: city), index > 0 else { return }
        cities.remove(at: index)
        cities.insert(city, at: 0)
        save()
    }

    func move(_ city: ClockCity, by offset: Int) {
        guard let index = cities.firstIndex(of: city) else { return }
        let target = min(max(index + offset, 0), cities.count - 1)
        guard target != index else { return }
        cities.remove(at: index)
        cities.insert(city, at: target)
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(cities) {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    // MARK: Search

    /// Cities matching the search, best first: names that start with the
    /// query, then names or regions that contain it. Cities already on the
    /// clock are left out.
    var matches: [ClockCity] {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return [] }
        let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
        let fresh = Self.allCities.filter { !cities.contains($0) }
        let starts = fresh.filter { $0.name.range(of: text, options: options.union(.anchored)) != nil }
        let contains = fresh.filter {
            !starts.contains($0)
                && ($0.name.range(of: text, options: options) != nil || $0.zone.range(of: text, options: options) != nil)
        }
        return Array((starts + contains).prefix(6))
    }

    func moveSelection(_ offset: Int) {
        let count = matches.count
        guard count > 0 else { return }
        selectedIndex = min(max(selectedIndex + offset, 0), count - 1)
    }

    /// Every city in macOS's time zone list, plus well-known cities that
    /// share a zone with another (San Francisco is America/Los_Angeles).
    static let allCities: [ClockCity] = {
        var list = TimeZone.knownTimeZoneIdentifiers.compactMap { zone -> ClockCity? in
            let parts = zone.split(separator: "/")
            guard parts.count >= 2, !zone.hasPrefix("Etc/"), !zone.hasPrefix("SystemV/") else { return nil }
            return ClockCity(zone: zone, name: parts.last!.replacingOccurrences(of: "_", with: " "))
        }
        let known = Set(TimeZone.knownTimeZoneIdentifiers)
        list += aliases.compactMap { name, zone in known.contains(zone) ? ClockCity(zone: zone, name: name) : nil }
        return list.sorted { $0.name < $1.name }
    }()

    private static let aliases: [(String, String)] = [
        ("San Francisco", "America/Los_Angeles"), ("Seattle", "America/Los_Angeles"),
        ("San Diego", "America/Los_Angeles"), ("Portland", "America/Los_Angeles"),
        ("Las Vegas", "America/Los_Angeles"), ("Austin", "America/Chicago"),
        ("Dallas", "America/Chicago"), ("Houston", "America/Chicago"),
        ("Boston", "America/New_York"), ("Washington", "America/New_York"),
        ("Miami", "America/New_York"), ("Atlanta", "America/New_York"),
        ("Philadelphia", "America/New_York"), ("Montreal", "America/Toronto"),
        ("Rio de Janeiro", "America/Sao_Paulo"), ("Beijing", "Asia/Shanghai"),
        ("Shenzhen", "Asia/Shanghai"), ("Mumbai", "Asia/Kolkata"),
        ("Delhi", "Asia/Kolkata"), ("New Delhi", "Asia/Kolkata"),
        ("Bangalore", "Asia/Kolkata"), ("Bengaluru", "Asia/Kolkata"),
        ("Abu Dhabi", "Asia/Dubai"), ("Doha", "Asia/Qatar"),
        ("Osaka", "Asia/Tokyo"), ("Kyoto", "Asia/Tokyo"),
        ("Hanoi", "Asia/Bangkok"), ("Ho Chi Minh City", "Asia/Ho_Chi_Minh"),
        ("Geneva", "Europe/Zurich"), ("Munich", "Europe/Berlin"),
        ("Frankfurt", "Europe/Berlin"), ("Hamburg", "Europe/Berlin"),
        ("Barcelona", "Europe/Madrid"), ("Milan", "Europe/Rome"),
        ("Bergen", "Europe/Oslo"), ("Trondheim", "Europe/Oslo"),
        ("Gothenburg", "Europe/Stockholm"), ("Manchester", "Europe/London"),
        ("Edinburgh", "Europe/London"), ("Tel Aviv", "Asia/Jerusalem"),
        ("Ramallah", "Asia/Hebron"), ("Tripoli", "Asia/Beirut"),
        ("Aleppo", "Asia/Damascus"), ("Jeddah", "Asia/Riyadh"),
        ("Alexandria", "Africa/Cairo"), ("Cape Town", "Africa/Johannesburg"),
        ("Melbourne", "Australia/Melbourne"), ("Canberra", "Australia/Sydney"),
        ("Wellington", "Pacific/Auckland"),
    ]

    // MARK: Formatting

    /// "2:41 PM" (or "14:41"), following the Mac's own time format.
    static func time(_ date: Date, in zone: TimeZone) -> String {
        let formatter = DateFormatter()
        formatter.timeStyle = .short
        formatter.dateStyle = .none
        formatter.timeZone = zone
        return formatter.string(from: date)
    }

    /// "Today, +7 hours", "Tomorrow, +9 hours", "Yesterday, −5 hours",
    /// like the Clock app.
    static func offset(_ date: Date, in zone: TimeZone) -> String {
        let seconds = zone.secondsFromGMT(for: date) - TimeZone.current.secondsFromGMT(for: date)
        var local = Calendar(identifier: .gregorian)
        local.timeZone = .current
        var there = local
        there.timeZone = zone
        let a = local.dateComponents([.year, .month, .day], from: date)
        let b = there.dateComponents([.year, .month, .day], from: date)
        let dayA = local.date(from: a) ?? date
        let dayB = local.date(from: b) ?? date
        let days = local.dateComponents([.day], from: dayA, to: dayB).day ?? 0
        let day = days > 0 ? "Tomorrow" : (days < 0 ? "Yesterday" : "Today")
        guard seconds != 0 else { return "\(day), same time" }
        let hours = Double(abs(seconds)) / 3600
        let amount = hours == hours.rounded()
            ? "\(Int(hours))" : String(format: "%g", (hours * 100).rounded() / 100)
        let unit = hours == 1 ? "hour" : "hours"
        return "\(day), \(seconds > 0 ? "+" : "−")\(amount) \(unit)"
    }
}
