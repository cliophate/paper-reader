import Foundation

struct PaperServer {
    let url: URL

    init(_ address: String) throws {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: address, encodingInvalidCharacters: false),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme?.lowercased() == "https",
              let host = parts.host, !host.isEmpty,
              parts.port.map({ 1...65535 ~= $0 }) ?? true,
              parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil,
              parts.percentEncodedPath.isEmpty || parts.percentEncodedPath == "/" else {
            throw PaperError.invalidServer
        }
        parts.scheme = "https"
        parts.path = "/"
        guard let origin = parts.url else { throw PaperError.invalidServer }
        self.url = origin
    }

    func authorizationURL(_ relative: String) throws -> URL {
        guard let parts = URLComponents(string: relative),
              parts.scheme == nil, parts.host == nil, parts.user == nil,
              parts.fragment == nil, !relative.hasPrefix("//"),
              parts.percentEncodedPath == "/authorize" || parts.percentEncodedPath == "authorize",
              let url = URL(string: relative, relativeTo: url)?.absoluteURL else {
            throw PaperError.invalidResponse
        }
        return url
    }

    func endpoint(_ path: String, query: [URLQueryItem] = []) throws -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            throw PaperError.invalidServer
        }
        parts.path = path
        parts.queryItems = query.isEmpty ? nil : query
        parts.percentEncodedQuery = parts.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
        guard let url = parts.url else { throw PaperError.invalidServer }
        return url
    }
}

enum PaperError: LocalizedError {
    case invalidServer, invalidResponse, invalidCallback, expiredRequest
    case incompatibleServer, expiredSignIn, unreachable, connectionNotTrusted
    case redirect, server(Int, String?)

    var errorDescription: String? {
        switch self {
        case .invalidServer: "Enter the full HTTPS address of your Paper server."
        case .invalidResponse: "The server returned a response Paper could not read. Check the server address and version."
        case .invalidCallback: "Paper could not verify the sign-in response. Start sign-in again."
        case .expiredRequest: "This sign-in request expired. Start sign-in again."
        case .incompatibleServer: "This server needs Paper mobile API version 1 and device sign-in support if login is enabled."
        case .expiredSignIn: "Sign in to your Paper server to continue."
        case .unreachable: "Paper could not reach your server. Check your connection and any VPN or tailnet you use."
        case .connectionNotTrusted: "Paper could not verify the server's HTTPS connection."
        case .redirect: "The server redirected an API request. Check the server address and proxy settings."
        case let .server(status, message): message ?? "The server returned HTTP \(status)."
        }
    }
}

enum Stream: Hashable {
    case all, starred, category(String), feed(String), view(String)

    var query: [URLQueryItem] {
        switch self {
        case .all: [URLQueryItem(name: "kind", value: "all")]
        case .starred: [URLQueryItem(name: "kind", value: "starred")]
        case let .category(id): [URLQueryItem(name: "kind", value: "category"), URLQueryItem(name: "id", value: id)]
        case let .feed(id): [URLQueryItem(name: "kind", value: "feed"), URLQueryItem(name: "id", value: id)]
        case let .view(id): [URLQueryItem(name: "kind", value: "view"), URLQueryItem(name: "id", value: id)]
        }
    }
}

struct NavigationSnapshot: Decodable {
    let unread: Int
    let starred: Int
    let folders: [Folder]
    let uncategorized: [Feed]
    let savedViews: [SavedView]

    func title(for stream: Stream) -> String {
        switch stream {
        case .all: "All"
        case .starred: "Starred"
        case let .category(id): folders.first { $0.id == id }?.title ?? "Folder"
        case let .feed(id):
            (folders.lazy.flatMap(\.feeds).first { $0.id == id } ??
                uncategorized.first { $0.id == id })?.title ?? "Feed"
        case let .view(id): savedViews.first { $0.id == id }?.title ?? "Saved view"
        }
    }
}

struct Folder: Decodable, Identifiable {
    let id: String
    let title: String
    let unread: Int
    let feeds: [Feed]
}

struct Feed: Decodable, Identifiable {
    let id: String
    let title: String
    let url: String
    let unread: Int
}

struct SavedView: Decodable, Identifiable {
    let id: String
    let title: String
    let query: String
}

struct EntryPage: Decodable {
    let items: [Entry]
    let continuation: String
}

struct Entry: Decodable, Identifiable {
    let id: String
    let feedId: String
    let feedTitle: String
    let feedUrl: String
    let title: String
    let displayTitle: String?
    let excerpt: String
    let timestamp: Int64
    var read: Bool
    var starred: Bool
    let readingMinutes: Int

    var headline: String { displayTitle.flatMap { $0.isEmpty ? nil : $0 } ?? title }
    var date: Date { Date(timeIntervalSince1970: Double(timestamp) / 1000) }
}

struct ReadingPreferences: Decodable {
    private struct Setting: Decodable {
        let value: String
    }

    private var values: [String: Setting] = [:]
    static let defaults = ReadingPreferences()

    var baseSize: CGFloat {
        switch values["size"]?.value {
        case "small": 17
        case "large": 21
        default: 19
        }
    }

    /// Reader measure in ch, matching the web reader's narrow, standard and wide widths.
    var measure: Int {
        switch values["width"]?.value {
        case "narrow": 60
        case "wide": 78
        default: 68
        }
    }

    var lineHeight: Double {
        switch values["spacing"]?.value {
        case "compact": 1.55
        case "spacious": 1.88
        default: 1.72
        }
    }
}

struct Article: Decodable {
    struct Label: Decodable {
        let title: String
    }

    let summary: Entry
    let author: String
    let url: String
    let contentHtml: String
    let labels: [Label]

    var originalURL: URL? { URL(string: url, encodingInvalidCharacters: false)?.readerLink }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        summary = try Entry(from: decoder)
        author = try fields.decode(String.self, forKey: .author)
        url = try fields.decode(String.self, forKey: .url)
        contentHtml = try fields.decode(String.self, forKey: .contentHtml)
        labels = try fields.decodeIfPresent([Label].self, forKey: .labels) ?? []
    }

    private enum CodingKeys: String, CodingKey {
        case author, url, contentHtml, labels
    }
}

extension URL {
    var readerLink: URL? {
        guard let scheme = scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = host(), !host.isEmpty, user() == nil, password() == nil else { return nil }
        return self
    }
}

struct ServerStatus: Decodable {
    enum SignInMode: Equatable {
        case tokenless, deviceFlow
    }

    struct Auth: Decodable {
        let enabled: Bool
        let bearerTokens: Bool?
        let pkceDeviceFlow: Bool?
    }

    let apiVersion: Int
    let auth: Auth

    func signInMode() throws -> SignInMode {
        guard apiVersion == 1 else { throw PaperError.incompatibleServer }
        if !auth.enabled { return .tokenless }
        guard auth.bearerTokens == true, auth.pkceDeviceFlow == true else { throw PaperError.incompatibleServer }
        return .deviceFlow
    }
}

struct DeviceAuthorization: Decodable {
    let authorizeUrl: String
    let expiresAt: Int64
}

struct AppToken: Decodable {
    let token: String
    let scope: String
}

enum ArticleOperation: String, Encodable {
    case read, unread, star, unstar
}

struct PaperAPI {
    enum NavigationResult {
        case updated(NavigationSnapshot, etag: String?)
        case notModified
    }

    let server: PaperServer
    var token: String? = nil

    func startSignIn(challenge: String, state: String) async throws -> DeviceAuthorization {
        struct Body: Encodable {
            let name = "Paper for iPad"
            let codeChallenge: String
            let redirectUri = DeviceSignIn.redirectURI
            let state: String
        }
        return try await post("/api/auth/device/start", body: Body(codeChallenge: challenge, state: state))
    }

    func exchange(code: String, verifier: String) async throws -> AppToken {
        struct Body: Encodable {
            let code: String
            let codeVerifier: String
        }
        let token: AppToken = try await post("/api/auth/device/exchange", body: Body(code: code, codeVerifier: verifier))
        guard token.scope == "paper-app", !token.token.isEmpty else { throw PaperError.invalidResponse }
        return token
    }

    func signInMode() async throws -> ServerStatus.SignInMode {
        let (data, _) = try await request("/api/status")
        let status: ServerStatus = try decode(data)
        return try status.signInMode()
    }

    func navigation(etag: String?) async throws -> NavigationResult {
        let (data, response) = try await request("/api/navigation", etag: etag)
        if response.statusCode == 304 { return .notModified }
        return .updated(try decode(data), etag: response.value(forHTTPHeaderField: "ETag"))
    }

    func entries(in stream: Stream, matching search: String, after continuation: String = "") async throws -> EntryPage {
        var query = stream.query
        query.append(URLQueryItem(name: "includeContent", value: "0"))
        query.append(URLQueryItem(name: "unread", value: "0"))
        if !search.isEmpty { query.append(URLQueryItem(name: "q", value: search)) }
        if !continuation.isEmpty { query.append(URLQueryItem(name: "continuation", value: continuation)) }
        let (data, _) = try await request("/api/entries", query: query)
        return try decode(data)
    }

    func readingPreferences() async throws -> ReadingPreferences {
        let (data, _) = try await request("/api/settings/reading")
        return try decode(data)
    }

    func article(_ id: String) async throws -> Article {
        struct Body: Encodable {
            let id: String
        }
        struct Result: Decodable {
            let entry: Article
        }
        let result: Result = try await post("/api/entries/item", body: Body(id: id))
        guard result.entry.summary.id == id else { throw PaperError.invalidResponse }
        return result.entry
    }

    func update(_ id: String, operation: ArticleOperation) async throws {
        struct Body: Encodable {
            let ids: [String]
            let operation: ArticleOperation
        }
        struct Result: Decodable {
            let ok: Bool
        }
        let result: Result = try await post("/api/entries/state", body: Body(ids: [id], operation: operation))
        guard result.ok else { throw PaperError.invalidResponse }
    }

    private func post<Body: Encodable, Response: Decodable>(_ path: String, body: Body) async throws -> Response {
        let (data, _) = try await request(path, body: JSONEncoder().encode(body))
        return try decode(data)
    }

    private func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw PaperError.invalidResponse }
    }

    private func request(
        _ path: String, query: [URLQueryItem] = [], etag: String? = nil, body: Data? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: try server.endpoint(path, query: query), timeoutInterval: 25)
        #if DEBUG && targetEnvironment(simulator)
        if let fixtures = Self.simulatorFixtures {
            let fixtureKey = if path == "/api/entries/item",
                                let body,
                                let request = try? JSONDecoder().decode([String: String].self, from: body),
                                let id = request["id"] {
                "\(path):\(id)"
            } else {
                path
            }
            guard let fixture = fixtures[fixtureKey],
                  let url = request.url,
                  let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil) else {
                throw PaperError.invalidResponse
            }
            return (Data(fixture.utf8), response)
        }
        #endif
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let body {
            request.httpMethod = "POST"
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let (data, raw): (Data, URLResponse)
        do {
            (data, raw) = try await Self.session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .secureConnectionFailed, .serverCertificateHasBadDate, .serverCertificateUntrusted,
                 .serverCertificateHasUnknownRoot, .serverCertificateNotYetValid, .appTransportSecurityRequiresSecureConnection:
                throw PaperError.connectionNotTrusted
            default: throw PaperError.unreachable
            }
        }

        guard let response = raw as? HTTPURLResponse else { throw PaperError.invalidResponse }
        let status = response.statusCode
        if status == 304, etag != nil { return (data, response) }
        if (300..<400).contains(status) { throw PaperError.redirect }
        guard (200..<300).contains(status) else {
            struct ErrorBody: Decodable {
                let error: String?
                let code: String?
            }
            let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
            if status == 401, body?.code == "login-required" { throw PaperError.expiredSignIn }
            throw PaperError.server(status, body?.error)
        }
        return (data, response)
    }

    #if DEBUG && targetEnvironment(simulator)
    static let simulatorFixtures = ProcessInfo.processInfo.environment["PAPER_UI_FIXTURES"].map {
        (try? JSONDecoder().decode([String: String].self, from: Data($0.utf8))) ?? [:]
    }
    #endif

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }()

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
