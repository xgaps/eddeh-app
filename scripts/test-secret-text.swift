// Cases for SecretText (Sources/Eddeh/Tools/Clipboard/SecretText.swift).
// Run: scripts/test-secret-text.sh. Every key here is made up, and key
// headers are put together at run time so the public export check passes.
let pk = "PRIVATE" + " KEY"
import Foundation

func rand(_ n: Int, _ alphabet: String = "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789") -> String {
    let chars = Array(alphabet)
    var rng = SystemRandomNumberGenerator()
    return String((0..<n).map { _ in chars[Int(rng.next() % UInt64(chars.count))] })
}
let hex = "0123456789abcdef"

// What should be found, and the label's start.
let secrets: [(String, String)] = [
    ("-----BEGIN OPENSSH \(pk)-----\nb3BlbnNzaC1rZXktdjEAAAAA\n-----END OPENSSH \(pk)-----", "Private key"),
    ("-----BEGIN RSA \(pk)-----\nMIIEpAIBAAKCAQEA\n-----END RSA \(pk)-----", "Private key"),
    ("-----BEGIN PGP \(pk) BLOCK-----", "Private key"),
    ("sk-ant-api03-" + rand(90, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-") + "AA", "API key · Anthropic"),
    ("sk-proj-" + rand(120, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-"), "API key · OpenAI"),
    ("OPENAI_API_KEY=sk-proj-" + rand(80), "API key · OpenAI"),
    ("ghp_" + rand(36), "Token · GitHub"),
    ("github_pat_" + rand(22) + "_" + rand(59), "Token · GitHub"),
    ("git clone https://x-access-token:ghs_" + rand(36) + "@github.com/a/b.git", "Token · GitHub"),
    ("glpat-" + rand(20), "Token · GitLab"),
    ("AKIA" + rand(16, "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567"), "Key · AWS"),
    ("aws_secret_access_key = " + rand(40, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/+"), "Secret"),
    ("AIza" + rand(35), "API key · Google"),
    ("sk_live_" + rand(24), "Key · Stripe"),
    ("rk_test_" + rand(24), "Key · Stripe"),
    ("xoxb-" + rand(11, "0123456789") + "-" + rand(12, "0123456789") + "-" + rand(24), "Token · Slack"),
    ("https://hooks.slack.com/services/T" + rand(8, "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789") + "/B" + rand(8, "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789") + "/" + rand(24), "Webhook · Slack"),
    ("123456789:AA" + rand(33), "Token · Telegram"),
    ("SG." + rand(22) + "." + rand(43), "API key · SendGrid"),
    ("npm_" + rand(36), "Token · npm"),
    ("hf_" + rand(34), "Token · Hugging Face"),
    ("dop_v1_" + rand(64, hex), "Token · DigitalOcean"),
    ("lin_api_" + rand(40), "API key · Linear"),
    ("gsk_" + rand(52), "API key · Groq"),
    ("DefaultEndpointsProtocol=https;AccountName=x;AccountKey=" + rand(86, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789+/") + "==", "Key · Azure"),
    ("eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0." + rand(43), "Token"),
    ("Authorization: Bearer " + rand(40), "Token"),
    ("curl -H 'Authorization: token " + rand(40) + "' https://api.example.org", "Token"),
    ("postgres://admin:" + rand(16) + "@db.internal:5432/app", "Password in a link"),
    ("DATABASE_PASSWORD=Xk29!qpL7z", "Password"),
    ("export GITHUB_TOKEN=" + rand(40), "Secret"),
    ("{\"password\": \"Tr0ub4dor&3x\"}", "Password"),
    ("db:\n  host: localhost\n  password: s3cr3tValue99\n", "Password"),
    ("client_secret: " + rand(32), "Secret"),
    ("4111 1111 1111 1111", "Card number"),
    ("5555-5555-5555-4444", "Card number"),
    ("378282246310005", "Card number"),
    ("Tr0ub4dor&3", "Password"),
    ("x7#Kp2!mQz9w", "Password"),
    ("correct-Horse-7", "Password"),
    ("P@ssw0rd!2026", "Password"),
    ("aB3dE9fGhK", "Password"),
    (rand(16) + "9Z", "Password"),
    (rand(32, "abcdefghijklmnopqrstuvwxyz0123456789"), "Key"),
    ("  Qw8$zr!Lm2pX  \n", "Password"),
    // Found by the network, not the rules.
    ("Summer2024", "Password"),
    ("hey, login is ahmed and the pass is C0NZ!cFlwv", "Password"),
    ("DATABASE_PASSWORD=$9!seB1qRmUR", "Password"),
]

// What must be left alone.
let plain: [String] = [
    "Hello, world!", "See you at 5", "iPhone15", "MacBookPro18,3", "base64Encoded", "utf8String",
    "git push -u origin claude/project-thread-7qytq5", "token = \"\"",
    "5c1cd95", "5c1cd95f0e6b1d4a8e8f0b3c2a1d4e5f6a7b8c9d", "#33a6ff", "0xDEADBEEF",
    "3F2504E0-4F89-11D3-9A0C-0305E82C3301", "{3F2504E0-4F89-11D3-9A0C-0305E82C3301}",
    "1,299.00", "$1,299.00", "2026-12-28", "12:30:45", "+1 (555) 123-4567", "+15551234567", "1234567890123",
    "v1.2.3-beta.1", "6.0.3", "10.0.0.1:8080", "192.168.1.1", "a4:83:e7:1f:22:9c",
    "https://github.com/xgaps/eddeh/pull/12?x=Ab3", "https://www.youtube.com/watch?v=dQw4w9WgXcQ", "www.example.com/Path1", "eddeh.app", "api.github.com/repos",
    "/Users/me/sites/eddeh", "~/Library/Logs/Eddeh-debug.log", "./scripts/build-app.sh", "Sources/Eddeh/App/AppModel.swift",
    "ahmed+test@example.com", "report_v2.pdf", "IMG_2041.HEIC", "Package.swift",
    "user.firstName", "app.eddeh.mac", "NSApp.keyWindow?.firstResponder", "getUser()", "print(x, y)",
    "kVK_ANSI_V", "MAX_RETRY_COUNT_2", "snake_case_name", "kebab-case-name2", "--no-quiet", "-Xlinker",
    "@someone42", "#Eddeh2026", "$HOME", "%APPDATA%", "--output=report.txt", "-Xlinker",
    "NSAppKeyWindow", "getElementsByTagName", "XMLHttpRequestUpload", "user_id=42", "Content-Type: application/json", "std::vector",
    "tableView:cellForRowAt:", "DE89370400440532013000",
    "password = getPassword()", "token: string", "auth_token: Optional[str]", "PASSWORD_MIN_LENGTH = 12",
    "password: ${DB_PASSWORD}", "API_KEY=your-api-key-here", "API_KEY=<your key>", "SECRET_KEY=xxxxxxxxxxxx",
    "token = request.token", "\"password\": \"\"", "password_reset_url: https://x.example.com/reset",
    "postgres://user:password@localhost/db", "https://user:@example.com",
    "Here is a long paragraph about API keys and passwords that mentions sk- and ghp_ prefixes but holds none.",
    "func check() {\n    let pasteboard = NSPasteboard.general\n    guard pauses == 0 else { return }\n}",
    "4111 1111 1111 1112", "1111 1111 1111 1111", "Order 12345678901234 shipped",
    "The meeting is at 10:30 in room B2-14.",
]

var failures = 0
for (text, want) in secrets {
    let got = SecretText.detect(text)
    if got == nil || !(got!.hasPrefix(want)) {
        failures += 1
        print("MISSED  want \(want), got \(got ?? "nil"): \(text.prefix(70))")
    }
}
for text in plain {
    if let got = SecretText.detect(text) {
        failures += 1
        print("WRONG   \(got): \(text.prefix(70))")
    }
}

// Random passwords from a generator: how many are found.
var found = 0, total = 0
for length in [10, 12, 16, 20, 24] {
    for _ in 0..<400 {
        total += 1
        if SecretText.detect(rand(length, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789!@#$%^&*-_")) != nil { found += 1 }
    }
}
var foundAlnum = 0
for _ in 0..<1000 where SecretText.detect(rand(12)) != nil { foundAlnum += 1 }

precondition(SecretNet.shared != nil, "SecretNet.bin not loaded")

// Speed on a big text.
let big = String(repeating: "let value = compute(input) // a line of ordinary code 12345\n", count: 3000)
let start = Date()
_ = SecretText.detect(big)
let ms = Date().timeIntervalSince(start) * 1000

print("\(secrets.count) secrets, \(plain.count) plain texts, \(failures) wrong")
print("generated passwords with symbols found: \(found) of \(total); 12 letters and digits: \(foundAlnum) of 1000")
print(String(format: "180 KB of code: %.1f ms", ms))
exit(failures == 0 ? 0 : 1)
