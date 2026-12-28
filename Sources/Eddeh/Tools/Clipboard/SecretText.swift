import Foundation

/// Tells whether a copied text is a password, a key or other secret, and
/// what kind ("API key · GitHub", "Private key", "Password"), so Clipboard
/// history can hide it and keep it only for a few minutes.
///
/// Three ways, strongest first:
/// 1. Known formats: keys and tokens with a fixed prefix or shape
///    (GitHub, OpenAI, AWS, Stripe, Slack...), private key blocks, JWTs,
///    passwords inside links, card numbers that pass the Luhn check.
/// 2. Lines that give a secret a name: `API_KEY=...`, `"password": "..."`,
///    `export GITHUB_TOKEN=...`, `Authorization: Bearer ...`.
/// 3. One word that looks typed by a password generator or a person making
///    a password: 8 to 64 characters, no spaces, three kinds of characters
///    or a long random run of two. Hashes, UUIDs, numbers, versions,
///    paths, links, emails, file names and code names are left alone.
/// 4. A small neural network (`SecretNet`, bardsai/password-detector) for
///    what the rules can't name: a password in a chat line ("the pass is
///    ..."), in code or config without a telling name, or made of words
///    and digits. What it finds is still checked against the shapes in 3,
///    so hashes, UUIDs and links stay out.
///
/// Copies marked by the app (nspasteboard.org's ConcealedType) and copies
/// made while a password manager is in front are skipped before this
/// (`ClipboardHistory.skippedTypes`, `skippedApps`).
///
/// Foundation only, so it can be tested off the Mac (`scripts/test-secret-text.sh`).
enum SecretText {
    /// The kind of secret, or nil.
    static func detect(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 200_000 else { return nil }
        if let label = knownFormat(in: text) { return label }
        if let label = namedSecret(in: text) { return label }
        if text.utf8.count <= 120, let label = cardNumber(text) { return label }
        if let label = passwordLike(text) { return label }
        // A plain link: only a value whose name says so (?token=, &sig=).
        let oneLink = text.range(of: #"^https?://\S+$"#, options: .regularExpression) != nil
        if oneLink, text.range(of: #"(?i)[?&][\w.-]*(token|key|secret|sig|pass|auth|code)[\w.-]*="#,
                               options: .regularExpression) == nil { return nil }
        if let net = SecretNet.shared, let hit = SecretScan.best(in: text, net: net),
           !looksLikeID(hit.value.trimmingCharacters(in: .whitespacesAndNewlines)) {
            switch hit.kind {
            case "password": return "Password"
            case "api_key": return "API key"
            case "token": return "Token"
            case "private_key": return "Private key"
            default: return "Secret"
            }
        }
        return nil
    }

    /// Rules only, without the network (for tests).
    static func detectByRules(_ raw: String) -> String? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.utf8.count <= 200_000 else { return nil }
        return knownFormat(in: text) ?? namedSecret(in: text)
            ?? (text.utf8.count <= 120 ? cardNumber(text) : nil) ?? passwordLike(text)
    }

    // MARK: 1. Known formats

    private struct Format {
        let label: String
        let regex: NSRegularExpression
    }

    /// Each pattern must stand on its own (no letter, digit, - or _ just
    /// before it), so `sk-` inside a longer word doesn't count.
    private static let formats: [Format] = {
        let lead = #"(?<![A-Za-z0-9_-])"#
        let list: [(String, String)] = [
            ("Private key", #"-----BEGIN [A-Z0-9 ]*PRIVATE KEY( BLOCK)?-----"#),
            ("API key · Anthropic", lead + #"sk-ant-[a-z]{2,6}\d{2}-[A-Za-z0-9_-]{40,}"#),
            ("API key · OpenAI", lead + #"sk-(proj|svcacct|admin)-[A-Za-z0-9_-]{40,}"#),
            ("API key · OpenAI", lead + #"sk-[A-Za-z0-9]{20}T3BlbkFJ[A-Za-z0-9]{20}"#),
            ("Token · GitHub", lead + #"gh[pousr]_[A-Za-z0-9]{36,255}"#),
            ("Token · GitHub", lead + #"github_pat_[A-Za-z0-9_]{60,255}"#),
            ("Token · GitLab", lead + #"gl(pat|dt|ptt|rt|cbt)-[A-Za-z0-9_-]{20,}"#),
            ("Key · AWS", lead + #"(AKIA|ASIA|ABIA|ACCA)[A-Z0-9]{16}(?![A-Za-z0-9])"#),
            ("API key · Google", lead + #"AIza[0-9A-Za-z_-]{35}(?![A-Za-z0-9_-])"#),
            ("Token · Google", lead + #"ya29\.[0-9A-Za-z_-]{30,}"#),
            ("Secret · Google", lead + #"GOCSPX-[A-Za-z0-9_-]{28}"#),
            ("Key · Stripe", lead + #"(sk|rk)_(live|test)_[A-Za-z0-9]{20,}"#),
            ("Secret · Stripe", lead + #"whsec_[A-Za-z0-9]{32,}"#),
            ("Token · Slack", lead + #"xox[abposre]-[A-Za-z0-9-]{10,}"#),
            ("Webhook · Slack", #"https://hooks\.slack\.com/services/T[A-Z0-9]+/B[A-Z0-9]+/[A-Za-z0-9]{16,}"#),
            ("Webhook · Discord", #"https://(ptb\.|canary\.)?discord(app)?\.com/api/webhooks/\d+/[A-Za-z0-9_-]{50,}"#),
            ("Token · Telegram", lead + #"\d{8,10}:AA[A-Za-z0-9_-]{33}(?![A-Za-z0-9_-])"#),
            ("API key · SendGrid", lead + #"SG\.[A-Za-z0-9_-]{22}\.[A-Za-z0-9_-]{43}"#),
            ("API key · Twilio", lead + #"SK[0-9a-f]{32}(?![A-Za-z0-9])"#),
            ("API key · Mailgun", lead + #"key-[0-9a-f]{32}(?![A-Za-z0-9])"#),
            ("Token · npm", lead + #"npm_[A-Za-z0-9]{36}"#),
            ("Token · PyPI", lead + #"pypi-AgEIcHlwaS5vcmc[A-Za-z0-9_-]{50,}"#),
            ("Token · Hugging Face", lead + #"hf_[A-Za-z0-9]{34,}"#),
            ("Token · Shopify", lead + #"shp(at|ca|pa|ss)_[a-fA-F0-9]{32}"#),
            ("Token · DigitalOcean", lead + #"do[por]_v1_[a-f0-9]{64}"#),
            ("API key · Linear", lead + #"lin_api_[A-Za-z0-9]{40}"#),
            ("Token · Notion", lead + #"(secret_[A-Za-z0-9]{43}|ntn_[A-Za-z0-9]{40,})"#),
            ("Token · Figma", lead + #"figd_[A-Za-z0-9_-]{40,}"#),
            ("Key · Supabase", lead + #"(sbp_[a-f0-9]{40}|sb_secret_[A-Za-z0-9_-]{20,})"#),
            ("API key · Groq", lead + #"gsk_[A-Za-z0-9]{48,}"#),
            ("API key · xAI", lead + #"xai-[A-Za-z0-9]{70,}"#),
            ("Token · Replicate", lead + #"r8_[A-Za-z0-9]{37}"#),
            ("API key · Perplexity", lead + #"pplx-[A-Za-z0-9]{48}"#),
            ("API key · Postman", lead + #"PMAK-[a-f0-9]{24}-[a-f0-9]{34}"#),
            ("Token · Atlassian", lead + #"ATATT3[A-Za-z0-9_=-]{150,}"#),
            ("Key · Azure", #"(AccountKey|SharedAccessKey)=[A-Za-z0-9+/=]{40,}"#),
            ("Token", lead + #"eyJ[A-Za-z0-9_-]{10,}\.eyJ[A-Za-z0-9_-]{10,}\.[A-Za-z0-9_-]{10,}"#),
            ("Token", #"(?i)\bauthorization\s*:\s*(bearer|basic|token)\s+[A-Za-z0-9._~+/=-]{16,}"#),
            ("Password in a link", #"\b[a-z][a-z0-9+.-]{1,20}://[^\s:/@]+:[^\s/@]{3,}@[^\s/@]"#),
        ]
        return list.compactMap { label, pattern in
            (try? NSRegularExpression(pattern: pattern)).map { Format(label: label, regex: $0) }
        }
    }()

    private static func knownFormat(in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        for format in formats {
            guard let match = format.regex.firstMatch(in: text, range: range) else { continue }
            if format.label == "Password in a link", let found = Range(match.range, in: text) {
                // user:password@ with a placeholder password isn't one.
                let part = text[found].split(separator: ":").dropFirst(2).joined(separator: ":")
                if isPlaceholder(String(part.dropLast(2))) { continue }
            }
            return format.label
        }
        return nil
    }

    // MARK: 2. Named secrets

    /// `NAME = value`, `"name": "value"`, `export NAME=value`, `name: value`,
    /// where the name says password, secret, token or key.
    private static let named = try! NSRegularExpression(pattern:
        #"(?im)(?:^|[\s{,;(])(?:export\s+|set\s+|\$env:)?["']?([A-Za-z0-9_.-]*?(passwd|password|passphrase|pwd|secret|token|api[_.-]?key|apikey|access[_.-]?key|private[_.-]?key|signing[_.-]?key|client[_.-]?secret|credentials?|auth[_.-]?key)[A-Za-z0-9_.-]*)["']?\s*(?::=|=|:)\s*["']?([^\s"',;#]{6,})"#)

    private static func namedSecret(in text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        for match in named.matches(in: text, range: range).prefix(50) {
            guard let nameRange = Range(match.range(at: 1), in: text),
                  let valueRange = Range(match.range(at: 3), in: text) else { continue }
            let name = text[nameRange].lowercased()
            let value = String(text[valueRange])
            // Names that talk about a secret without holding one.
            if ["length", "min", "max", "url", "uri", "file", "path", "type", "count", "expires", "expiry",
                "ttl", "field", "label", "hint", "name", "id_token_hint", "policy", "rule", "endpoint"]
                .contains(where: { name.hasSuffix($0) || name.hasSuffix("_" + $0) }) { continue }
            guard looksLikeValue(value) else { continue }
            let isPassword = ["passwd", "password", "passphrase", "pwd"].contains { name.contains($0) }
            return isPassword ? "Password" : "Secret"
        }
        return nil
    }

    /// A value, not code, a type or a placeholder.
    private static func looksLikeValue(_ value: String) -> Bool {
        if isPlaceholder(value) { return false }
        // Calls, types, lists, references: getPassword(), Optional[str], ${TOKEN}, $TOKEN, process.env.X
        if value.contains(where: { "()[]{}<>`".contains($0) }) || value.hasPrefix("$") || value.contains("${") { return false }
        let lower = value.lowercased()
        if ["true", "false", "null", "nil", "none", "undefined", "string", "required", "optional",
            "env", "secret", "password", "token"].contains(lower) { return false }
        if lower.hasPrefix("process.env") || lower.hasPrefix("os.environ") || lower.hasPrefix("env.")
            || lower.hasPrefix("self.") || lower.hasPrefix("this.") || lower.hasPrefix("config.") { return false }
        // A plain lowercase word or dotted name is code (password: hashedValue, token = request.token).
        if value.range(of: #"^[a-z][A-Za-z]*(\.[A-Za-z_]\w*)*$"#, options: .regularExpression) != nil,
           value.count < 16 { return false }
        return value.count >= 6
    }

    private static func isPlaceholder(_ value: String) -> Bool {
        let lower = value.lowercased()
        if lower.isEmpty || Set(lower).count <= 2 { return true }      // xxxxxx, ******, 000000
        if ["pass", "password", "passwd", "pwd", "secret", "token"].contains(lower) {
            return true
        }
        return ["your", "example", "changeme", "placeholder", "redacted", "dummy", "replace", "<", "xxx", "***",
                "...", "secret_here", "here"].contains { lower.contains($0) }
    }

    // MARK: Card numbers

    private static let cardRegex = try! NSRegularExpression(pattern: #"(?<![\d.-])\d(?:[ -]?\d){12,18}(?![\d.-])"#)

    private static func cardNumber(_ text: String) -> String? {
        let range = NSRange(text.startIndex..., in: text)
        for match in cardRegex.matches(in: text, range: range) {
            guard let found = Range(match.range, in: text) else { continue }
            let digits = text[found].filter(\.isNumber).compactMap(\.wholeNumberValue)
            guard (13...19).contains(digits.count), Set(digits).count > 1, luhn(digits) else { continue }
            let start = digits.prefix(4).reduce(0) { $0 * 10 + $1 }
            let two = start / 100
            let issuer = digits[0] == 4 || (51...55).contains(two) || (2221...2720).contains(start)
                || two == 34 || two == 37 || start == 6011 || two == 65 || two == 35 || two == 36 || two == 62
            if issuer { return "Card number" }
        }
        return nil
    }

    private static func luhn(_ digits: [Int]) -> Bool {
        var sum = 0
        for (index, digit) in digits.reversed().enumerated() {
            if index % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum % 10 == 0
    }

    // MARK: 3. Password-like words

    private static func passwordLike(_ text: String) -> String? {
        guard (8...64).contains(text.count),
              text.allSatisfy({ $0.isASCII && !$0.isWhitespace && $0.asciiValue.map { $0 >= 33 && $0 < 127 } == true })
        else { return nil }
        if looksLikeSomethingElse(text) { return nil }

        var lower = 0, upper = 0, digit = 0, symbol = 0
        for c in text.unicodeScalars {
            switch c.value {
            case 97...122: lower += 1
            case 65...90: upper += 1
            case 48...57: digit += 1
            default: symbol += 1
            }
        }
        let kinds = [lower, upper, digit, symbol].filter { $0 > 0 }.count
        let varied = Double(Set(text).count) / Double(text.count) >= 0.5
        // Three kinds (Tr0ub4dor, k3y!word), or a long random run of two
        // (a 20-character token of letters and digits).
        if kinds >= 3, varied { return "Password" }
        // Random capitals and small letters with few vowels (HRrhyRcUfx);
        // code names in camelCase read like words and have more.
        if kinds == 2, digit + symbol == 0, upper >= 3, lower >= 3, text.count >= 10, varied {
            let vowels = text.lowercased().filter { "aeiou".contains($0) }.count
            if Double(vowels) / Double(text.count) < 0.2 { return "Password" }
        }
        if kinds == 2, text.count >= 20, entropy(text) >= 3.8, lower > 0 || upper > 0, digit + symbol >= 3 {
            return "Key"
        }
        return nil
    }

    /// Where "camelCase words" is in `notSecrets`.
    private static let wordsIndex = 5

    /// Shapes that have three kinds of characters but are not secrets.
    private static let notSecrets: [NSRegularExpression] = [
        #"^[0-9a-fA-F]+$"#,                                            // hashes, hex colors, git commits
        #"^0x[0-9a-fA-F]+$"#,                                          // 0xDEADBEEF
        #"^\{?[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}\}?$"#, // UUIDs
        #"^[+\-]?[\d.,:/\-+()#%$€£]+$"#,                               // numbers, prices, dates, times, phones
        #"^v?\d+(\.\d+)+([-+][\w.\-]+)?$"#,                            // versions, v1.2.3-beta
        #"^[A-Z]?[a-z]+[0-9]*([A-Z][a-z]{2,}[0-9]*)*[!.?]?$"#,         // camelCase words: Summer2024, iPhone15, base64Encoded
        #"^[A-Z][A-Za-z]*(\d+,\d+)$"#,                                 // Mac models: MacBookPro18,3
        #"^[A-Za-z_][\w$]*(\.[A-Za-z_$][\w$]*)+(\(\))?$"#,             // user.firstName, app.eddeh.mac
        #"^[A-Za-z_][\w.]*\(.*\)$"#,                                   // calls: getUser(), print(x)
        #"^[A-Za-z_]\w*((\.|[?!]\.)[A-Za-z_]\w*)+[?!]?$"#,             // NSApp.keyWindow?.firstResponder
        #"^[A-Za-z][a-z0-9]*(_[A-Za-z][a-z0-9]*)+$"#,                  // my_Var2, Max_count
        #"^[A-Za-z][A-Za-z0-9]*(_[A-Za-z0-9]+){2,}$"#,                 // kVK_ANSI_V
        #"^(\$[A-Z_][A-Z0-9_]*|%[A-Za-z_]\w*%)$"#,                     // $HOME, %APPDATA%
        #"^[A-Za-z_][\w.\-]*[=:]"#,                                    // key=value, key:value
        #"^[\w\-]+\.[A-Za-z][A-Za-z0-9]{0,4}$"#,                       // file names: report_v2.pdf
        #"^[a-z0-9]+([_\-][a-z0-9]+)+$"#,                              // snake_case, kebab-case
        #"^[A-Z0-9]+(_[A-Z0-9]+)+$"#,                                  // CONSTANT_CASE
        #"^(-{1,2}[a-z][a-z0-9]*(-[a-z0-9]+)*(=\S*)?|-[A-Za-z][a-z]+)$"#, // --no-quiet, -Xlinker
        #"^[@#][\w.\-]+$"#,                                            // @mentions, #tags
        #"^[^@\s]+@[^@\s]+\.[A-Za-z]{2,}$"#,                           // emails
        #"^(\d{1,3}\.){3}\d{1,3}(:\d+)?$"#,                            // IP addresses
        #"^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}$"#,                   // MAC addresses
        #"^[A-Z]{2}\d{2}[A-Z0-9]{10,30}$"#,                            // IBANs (not secret)
        #"^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+(/\S*)?$"#,                  // domains, domain/path
        #"^\w+(::\w+)+$"#,                                             // Rust and C++ paths
        #"^[A-Za-z]+:[A-Za-z]+(:[A-Za-z]+)*:?$"#,                      // selectors: tableView:cellFor:
    ].map { try! NSRegularExpression(pattern: $0) }

    /// For what the network finds: the same shapes, but a word with digits
    /// (Orbit49lemon, Maplesilver63) may be a password there.
    static func looksLikeID(_ text: String) -> Bool {
        if text.contains("://") && !text.contains("@") { return true }
        if text.contains(where: \.isWhitespace) { return false }
        // Branch names and short paths: claude/project-thread-7qytq5
        if text.range(of: #"^[a-z0-9._-]+(/[a-z0-9._-]+)+$"#, options: .regularExpression) != nil { return true }
        let range = NSRange(text.startIndex..., in: text)
        return notSecrets.enumerated().contains { index, regex in
            index != wordsIndex && regex.firstMatch(in: text, range: range) != nil
        } || (text.hasPrefix("/") || text.hasPrefix("~/") || text.filter { $0 == "/" }.count >= 2)
    }

    private static func looksLikeSomethingElse(_ text: String) -> Bool {
        if text.contains("://") || text.hasPrefix("www.") || text.hasPrefix("/") || text.hasPrefix("~")
            || text.hasPrefix("./") || text.hasPrefix("../") { return true }
        // Paths with two or more slashes: src/app/main.swift
        if text.filter({ $0 == "/" }).count >= 2 { return true }
        let range = NSRange(text.startIndex..., in: text)
        return notSecrets.contains { $0.firstMatch(in: text, range: range) != nil }
    }

    /// Shannon entropy in bits per character.
    private static func entropy(_ text: String) -> Double {
        var counts: [Character: Int] = [:]
        for c in text { counts[c, default: 0] += 1 }
        let n = Double(text.count)
        return counts.values.reduce(0) { total, count in
            let p = Double(count) / n
            return total - p * log2(p)
        }
    }
}
