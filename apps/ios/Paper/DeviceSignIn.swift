import CryptoKit
import Foundation
import Security

enum DeviceSignIn {
    static let scheme = "io.github.cliophate.paper"
    static let redirectURI = "\(scheme)://signin/callback"

    static func randomString() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let result = bytes.withUnsafeMutableBytes { buffer in
            SecRandomCopyBytes(kSecRandomDefault, buffer.count, buffer.baseAddress!)
        }
        guard result == errSecSuccess else { throw KeychainError() }
        return base64URL(Data(bytes))
    }

    static func challenge(for verifier: String) -> String {
        base64URL(Data(SHA256.hash(data: Data(verifier.utf8))))
    }

    static func code(from callback: URL, state: String) throws -> String {
        guard let parts = URLComponents(url: callback, resolvingAgainstBaseURL: false),
              parts.scheme == scheme, parts.host == "signin", parts.percentEncodedPath == "/callback",
              parts.user == nil, parts.password == nil, parts.port == nil, parts.fragment == nil,
              let items = parts.queryItems else { throw PaperError.invalidCallback }

        let codes = items.filter { $0.name == "code" }
        let states = items.filter { $0.name == "state" }
        guard states.count == 1, states.first?.value == state,
              codes.count == 1, let code = codes.first?.value,
              code.wholeMatch(of: /[A-Za-z0-9_-]{43}/) != nil else { throw PaperError.invalidCallback }
        return code
    }

    private static func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}

struct KeychainError: LocalizedError {
    var errorDescription: String? { "Paper could not access secure storage. Unlock your iPad and try again." }
}

enum SessionKeychain {
    struct Credential: Codable, Sendable {
        let server: URL
        let token: String?
    }

    private static var query: [String: Any] {
        var account = "session"
        #if DEBUG && targetEnvironment(simulator)
        if PaperAPI.hasSimulatorFixtures { account = "simulator-test-session" }
        #endif
        return [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "io.github.cliophate.paper",
            kSecAttrAccount as String: account
        ]
    }

    @concurrent static func loadAsync() async throws -> Credential? {
        try load()
    }

    @concurrent static func saveAsync(_ credential: Credential) async throws {
        try save(credential)
    }

    @concurrent static func removeAsync() async throws {
        try remove()
    }

    static func load() throws -> Credential? {
        var item: CFTypeRef?
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = item as? Data,
              let credential = try? JSONDecoder().decode(Credential.self, from: data) else { throw KeychainError() }
        return credential
    }

    static func save(_ credential: Credential) throws {
        let data = try JSONEncoder().encode(credential)
        let attributes: [String: Any] = [
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        let updated = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updated == errSecSuccess { return }
        guard updated == errSecItemNotFound,
              SecItemAdd(query.merging(attributes) { _, value in value } as CFDictionary, nil) == errSecSuccess else {
            throw KeychainError()
        }
    }

    static func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw KeychainError() }
    }
}
