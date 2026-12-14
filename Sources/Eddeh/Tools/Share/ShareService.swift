import Foundation
import Security

/// Uploads a capture to Eddeh's share server (server/share, a Cloudflare
/// Worker with an R2 bucket) and returns a short link that expires after
/// 7 days. The server's address is `ShareEndpoint` in UserDefaults (or
/// `defaultEndpoint`); the upload key lives in the Keychain. Nothing is
/// uploaded unless the person asks for a link.
enum ShareService {
    /// Filled in once the Worker is deployed. `ShareEndpoint` overrides it.
    static let defaultEndpoint: String? = nil

    enum Failure: Error {
        case notSetUp
        case tooLarge
        case server(String)
        case network(String)

        var message: String {
            switch self {
            case .notSetUp: return "Sharing isn't set up yet"
            case .tooLarge: return "The capture is too big to share"
            case .server(let text): return "Upload failed: \(text)"
            case .network(let text): return "Couldn't upload: \(text)"
            }
        }
    }

    static let maxBytes = 25 * 1024 * 1024

    static var endpoint: URL? {
        let text = UserDefaults.standard.string(forKey: "ShareEndpoint") ?? defaultEndpoint
        guard let text, !text.isEmpty else { return nil }
        return URL(string: text.hasSuffix("/") ? String(text.dropLast()) : text)
    }

    static var isSetUp: Bool { endpoint != nil && UploadKey.read() != nil }

    static func upload(fileURL: URL) async -> Result<ShareLink, Failure> {
        guard let endpoint, let key = UploadKey.read() else { return .failure(.notSetUp) }
        guard let data = try? Data(contentsOf: fileURL) else { return .failure(.server("the file couldn't be read")) }
        guard data.count <= maxBytes else { return .failure(.tooLarge) }

        var request = URLRequest(url: endpoint.appendingPathComponent("upload"), timeoutInterval: 60)
        request.httpMethod = "PUT"
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        request.setValue("image/png", forHTTPHeaderField: "Content-Type")
        do {
            let (body, response) = try await URLSession.shared.upload(for: request, from: data)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 || status == 201 else {
                let text = String(data: body, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
                return .failure(.server(text?.isEmpty == false ? text! : "HTTP \(status)"))
            }
            struct Reply: Decodable { let url: String; let expires: Date }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            guard let reply = try? decoder.decode(Reply.self, from: body) else {
                return .failure(.server("unexpected reply"))
            }
            return .success(ShareLink(url: reply.url, expires: reply.expires))
        } catch {
            return .failure(.network(error.localizedDescription))
        }
    }
}

/// The share server's upload key, a generic password in the login
/// Keychain. Set it once with the debug hook `share key <key>`, or with
/// `defaults write app.eddeh.mac ShareUploadKey <key>`, which Eddeh moves
/// into the Keychain at the next upload and then deletes.
enum UploadKey {
    private static let service = "app.eddeh.share"
    private static let account = "upload-key"

    static func read() -> String? {
        if let pending = UserDefaults.standard.string(forKey: "ShareUploadKey"), !pending.isEmpty,
           save(pending) {
            UserDefaults.standard.removeObject(forKey: "ShareUploadKey")
        }
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
            kSecReturnData: true, kSecMatchLimit: kSecMatchLimitOne,
        ]
        var result: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let key = String(data: data, encoding: .utf8), !key.isEmpty
        else { return nil }
        return key
    }

    @discardableResult
    static func save(_ key: String) -> Bool {
        let base: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData] = Data(key.utf8)
        add[kSecAttrLabel] = "Eddeh share upload key"
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}
