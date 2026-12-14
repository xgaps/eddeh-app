import AppKit
import Security

/// Random characters, or words joined by a separator.
enum PasswordMode: String, Codable, CaseIterable, Identifiable {
    case characters, words

    var id: Self { self }
    var title: String { self == .characters ? "Characters" : "Words" }
}

/// What the generator makes. Saved in UserDefaults (`PasswordOptions`).
struct PasswordOptions: Codable, Equatable {
    var mode: PasswordMode = .characters
    var length = 20
    var uppercase = true
    var lowercase = true
    var digits = true
    var symbols = true
    /// Leaves out I, l, 1, |, O, 0 and o, for passwords read aloud or typed
    /// from a screen.
    var avoidLookAlikes = false
    var wordCount = 6
    var separator = "-"
    var capitalize = false
    var addNumber = false

    static let lengthRange = 8...64
    static let wordRange = 3...10
    static let separators = ["-", ".", "_", " "]

    static let upper = "ABCDEFGHIJKLMNOPQRSTUVWXYZ"
    static let lower = "abcdefghijklmnopqrstuvwxyz"
    static let numbers = "0123456789"
    /// Symbols that sites accept almost everywhere: no quotes, backslash,
    /// angle brackets or spaces.
    static let symbolSet = "!#$%&*+-.=?@^_~"
    static let lookAlikes: Set<Character> = ["I", "l", "1", "|", "O", "0", "o"]

    /// The enabled character sets, look-alikes removed. Never empty: with
    /// every set off, lowercase letters are used.
    var characterSets: [[Character]] {
        var sets: [String] = []
        if uppercase { sets.append(Self.upper) }
        if lowercase { sets.append(Self.lower) }
        if digits { sets.append(Self.numbers) }
        if symbols { sets.append(Self.symbolSet) }
        if sets.isEmpty { sets = [Self.lower] }
        return sets.map { set in
            Array(set).filter { !avoidLookAlikes || !Self.lookAlikes.contains($0) }
        }
    }

    var enabledSetCount: Int {
        [uppercase, lowercase, digits, symbols].filter { $0 }.count
    }
}

/// Uniform random numbers from the system's CSPRNG (SecRandomCopyBytes).
enum SecureRandom {
    /// A number in 0..<bound, without modulo bias (rejection sampling).
    static func below(_ bound: Int) -> Int {
        precondition(bound > 0 && bound <= Int(UInt32.max))
        let range = UInt64(UInt32.max) + 1
        let limit = range - range % UInt64(bound)
        while true {
            var value: UInt32 = 0
            let status = withUnsafeMutableBytes(of: &value) { buffer in
                SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
            }
            // Never fall back to a weaker source.
            guard status == errSecSuccess else { fatalError("SecRandomCopyBytes failed: \(status)") }
            if UInt64(value) < limit { return Int(UInt64(value) % UInt64(bound)) }
        }
    }

    static func element<T>(of array: [T]) -> T { array[below(array.count)] }
}

enum PasswordMaker {
    /// A password for these options. In character mode every enabled set
    /// appears at least once (when the length allows): candidates without
    /// one are thrown away and drawn again, so the rest stays uniform.
    static func make(_ options: PasswordOptions) -> String {
        switch options.mode {
        case .characters: return characters(options)
        case .words: return words(options)
        }
    }

    private static func characters(_ options: PasswordOptions) -> String {
        let sets = options.characterSets
        let pool = sets.flatMap { $0 }
        let length = options.length
        while true {
            let candidate = (0..<length).map { _ in SecureRandom.element(of: pool) }
            if length < sets.count { return String(candidate) }
            if sets.allSatisfy({ set in candidate.contains(where: set.contains) }) { return String(candidate) }
        }
    }

    private static func words(_ options: PasswordOptions) -> String {
        let list = PasswordWords.all
        var words = (0..<options.wordCount).map { _ in SecureRandom.element(of: list) }
        if options.capitalize { words = words.map { $0.prefix(1).uppercased() + $0.dropFirst() } }
        if options.addNumber {
            let index = SecureRandom.below(words.count)
            words[index] += String(SecureRandom.below(10))
        }
        return words.joined(separator: options.separator)
    }

    /// Bits of entropy: log2 of the number of equally likely results. In
    /// character mode the "one of each set" rule takes a little away; this
    /// leaves that out (under a bit for 12 or more characters).
    static func entropy(_ options: PasswordOptions) -> Double {
        switch options.mode {
        case .characters:
            let pool = options.characterSets.reduce(0) { $0 + $1.count }
            return Double(options.length) * log2(Double(pool))
        case .words:
            var bits = Double(options.wordCount) * log2(Double(PasswordWords.all.count))
            if options.addNumber { bits += log2(10) + log2(Double(options.wordCount)) }
            return bits
        }
    }
}

enum PasswordStrength: Int {
    case weak, fair, strong, veryStrong

    init(bits: Double) {
        switch bits {
        case ..<45: self = .weak
        case ..<60: self = .fair
        case ..<80: self = .strong
        default: self = .veryStrong
        }
    }

    var title: String {
        switch self {
        case .weak: return "Weak"
        case .fair: return "Fair"
        case .strong: return "Strong"
        case .veryStrong: return "Very strong"
        }
    }
}

/// Puts a password on the clipboard marked concealed, so Eddeh's own
/// Clipboard history and other clipboard managers skip it
/// (nspasteboard.org), and takes it off again after a minute unless
/// something else was copied since.
@MainActor
enum PasswordClipboard {
    static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
    static let clearAfter: TimeInterval = 60
    private static var copiedChangeCount: Int?
    private static var clearTask: Task<Void, Never>?

    static func copy(_ password: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.declareTypes([.string, concealed], owner: nil)
        pasteboard.setData(Data(), forType: concealed)
        pasteboard.setString(password, forType: .string)
        let count = pasteboard.changeCount
        copiedChangeCount = count
        clearTask?.cancel()
        clearTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(clearAfter * 1_000_000_000))
            guard !Task.isCancelled else { return }
            clearIfStillOurs()
        }
    }

    /// Empties the clipboard if it still holds the password Eddeh put
    /// there. Also called when Eddeh quits.
    static func clearIfStillOurs() {
        guard let count = copiedChangeCount else { return }
        copiedChangeCount = nil
        let pasteboard = NSPasteboard.general
        if pasteboard.changeCount == count { pasteboard.clearContents() }
    }
}

/// The panel's state: the options and the current password.
@MainActor
final class PasswordGenerator: ObservableObject {
    static let shared = PasswordGenerator()
    private static let defaultsKey = "PasswordOptions"

    @Published var options: PasswordOptions {
        didSet {
            guard options != oldValue else { return }
            save()
            regenerate()
        }
    }
    @Published private(set) var password = ""
    /// The shown password was copied, so the next visit gets a new one.
    private var copied = false

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.defaultsKey),
           let saved = try? JSONDecoder().decode(PasswordOptions.self, from: data) {
            options = saved
        } else {
            options = PasswordOptions()
        }
    }

    var bits: Double { PasswordMaker.entropy(options) }
    var strength: PasswordStrength { PasswordStrength(bits: bits) }

    func regenerate() {
        password = PasswordMaker.make(options)
        copied = false
    }

    /// A new password when the panel opens, unless the one shown hasn't
    /// been copied yet.
    func refreshIfUsed() {
        if copied || password.isEmpty { regenerate() }
    }

    func copy() {
        if password.isEmpty { regenerate() }
        PasswordClipboard.copy(password)
        copied = true
    }

    private func save() {
        if let data = try? JSONEncoder().encode(options) {
            UserDefaults.standard.set(data, forKey: Self.defaultsKey)
        }
    }
}
