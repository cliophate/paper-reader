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
        case .incompatibleServer: "This server needs Paper mobile API version 1 and owner sign-in."
        case .expiredSignIn: "Your Paper sign-in expired. Sign in again."
        case .unreachable: "Paper could not reach your server. Check your connection and any VPN or tailnet you use."
        case .connectionNotTrusted: "Paper could not verify the server's HTTPS connection."
        case .redirect: "The server redirected an API request. Check the server address and proxy settings."
        case let .server(status, message): message ?? "The server returned HTTP \(status)."
        }
    }
}

enum Stream: Hashable {
    case all, starred, feed(String), view(String)

    var query: [URLQueryItem] {
        switch self {
        case .all: [URLQueryItem(name: "kind", value: "all")]
        case .starred: [URLQueryItem(name: "kind", value: "starred")]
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
    let read: Bool
    let starred: Bool
    let readingMinutes: Int

    var headline: String { displayTitle.flatMap { $0.isEmpty ? nil : $0 } ?? title }
    var date: Date { Date(timeIntervalSince1970: Double(timestamp) / 1000) }
}

struct ServerStatus: Decodable {
    struct Auth: Decodable {
        let enabled: Bool
        let bearerTokens: Bool
        let pkceDeviceFlow: Bool
    }

    let apiVersion: Int
    let auth: Auth
    let features: [String: Bool]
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

    func status() async throws -> ServerStatus {
        let (data, _) = try await request("/api/status")
        let status: ServerStatus = try decode(data)
        guard status.apiVersion == 1, status.auth.enabled,
              status.auth.bearerTokens, status.auth.pkceDeviceFlow else { throw PaperError.incompatibleServer }
        return status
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
                let error: String
                let code: String?
            }
            let body = try? JSONDecoder().decode(ErrorBody.self, from: data)
            if status == 401, token != nil, body?.code == "login-required" { throw PaperError.expiredSignIn }
            throw PaperError.server(status, body?.error)
        }
        return (data, response)
    }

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
