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
        // Callers that interpolate opaque IDs pass percent-encoded path segments.
        // Preserve those escapes so an encoded slash cannot become a separator.
        parts.percentEncodedPath = path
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
    case all, starred, category(String), feed(String), view(String), label(Int)

    var requestBody: [String: String] {
        Dictionary(uniqueKeysWithValues: query.map { ($0.name, $0.value ?? "") })
    }

    var query: [URLQueryItem] {
        switch self {
        case .all: [URLQueryItem(name: "kind", value: "all")]
        case .starred: [URLQueryItem(name: "kind", value: "starred")]
        case let .category(id): [URLQueryItem(name: "kind", value: "category"), URLQueryItem(name: "id", value: id)]
        case let .feed(id): [URLQueryItem(name: "kind", value: "feed"), URLQueryItem(name: "id", value: id)]
        case let .label(id): [URLQueryItem(name: "kind", value: "label"), URLQueryItem(name: "id", value: String(id))]
        case let .view(id): [URLQueryItem(name: "kind", value: "view"), URLQueryItem(name: "id", value: id)]
        }
    }
}

struct UnreadDeltas {
    private(set) var feeds: [String: Int] = [:]
    private(set) var labels: [Int: Int] = [:]

    mutating func add(_ delta: Int, feed: String, labels ids: [Int]) {
        feeds[feed, default: 0] += delta
        for id in Set(ids) { labels[id, default: 0] += delta }
    }
}

struct NavigationSnapshot: Codable, Equatable {
    let unread: Int
    let starred: Int
    let folders: [Folder]
    let uncategorized: [Feed]
    let savedViews: [SavedView]
    var labels: [SyncLabel]? = nil

    func adjustingCounts(unreadByFeed byFeed: [String: Int], unreadByLabel: [Int: Int] = [:],
                         starredDelta: Int = 0, unreadTotal: Int? = nil) -> Self {
        guard !byFeed.isEmpty || !unreadByLabel.isEmpty || starredDelta != 0 || unreadTotal != nil else { return self }
        func count(_ feed: Feed) -> Feed {
            Feed(id: feed.id, title: feed.title, url: feed.url, unread: max(0, feed.unread + (byFeed[feed.id] ?? 0)),
                 iconUrl: feed.iconUrl)
        }
        let adjustedLabels = unreadByLabel.isEmpty ? labels : labels?.map { label in
            var adjusted = label
            if let count = label.unreadCount, let delta = unreadByLabel[label.id] {
                adjusted.unreadCount = max(0, count + delta)
            }
            return adjusted
        }
        var seen = Set<String>()
        var total = unread
        for folder in folders {
            for feed in folder.feeds where seen.insert(feed.id).inserted {
                total += byFeed[feed.id] ?? 0
            }
        }
        for feed in uncategorized where seen.insert(feed.id).inserted {
            total += byFeed[feed.id] ?? 0
        }
        return NavigationSnapshot(unread: unreadTotal ?? max(0, total), starred: max(0, starred + starredDelta),
                                  folders: folders.map { folder in
            let feeds = folder.feeds.map(count)
            return Folder(id: folder.id, title: folder.title, unread: feeds.reduce(0) { $0 + $1.unread }, feeds: feeds)
        }, uncategorized: uncategorized.map(count), savedViews: savedViews, labels: adjustedLabels)
    }

    var iconsByFeed: [String: String] {
        var icons = [String: String]()
        for feed in folders.flatMap(\.feeds) + uncategorized {
            if let icon = feed.iconUrl, !icon.isEmpty { icons[feed.id] = icon }
        }
        return icons
    }

    func title(for stream: Stream) -> String {
        switch stream {
        case .all: "All"
        case .starred: "Starred"
        case let .category(id): folders.first { $0.id == id }?.title ?? "Folder"
        case let .feed(id):
            (folders.lazy.flatMap(\.feeds).first { $0.id == id } ??
                uncategorized.first { $0.id == id })?.title ?? "Feed"
        case let .label(id): labels?.first { $0.id == id }?.title ?? "Label"
        case let .view(id): savedViews.first { $0.id == id }?.title ?? "Saved view"
        }
    }
}

struct Folder: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let unread: Int
    let feeds: [Feed]
}

struct Feed: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let url: String
    let unread: Int
    var iconUrl: String? = nil
}

struct SavedView: Codable, Equatable, Identifiable {
    let id: String
    let title: String
    let query: String
}

struct EntryPage: Decodable {
    let items: [Entry]
    let continuation: String
    let order: String?
    var previousContinuation: String? = nil
}

struct Entry: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let feedId: String
    let feedTitle: String
    let feedUrl: String
    let title: String
    let displayTitle: String?
    var excerpt: String
    let timestamp: Int64
    var read: Bool
    var starred: Bool
    var readingMinutes: Int
    var kind: String? = nil
    var linkNumber: Int64? = nil
    var stateRevision: Int64? = nil
    var modifiedAtMs: Int64? = nil
    var labels: [Article.Label]? = nil
    var url: String? = nil
    var thumbnailUrl: String? = nil
    var searchSnapshot: String? = nil
    var readingPosition: Double? = nil
    var lastReadAt: String? = nil

    var originalURL: URL? { url.flatMap { URL(string: $0, encodingInvalidCharacters: false)?.readerLink } }

    var imageURL: URL? {
        guard let value = thumbnailUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
              let image = URL(string: value, relativeTo: originalURL)?.absoluteURL.readerLink,
              image.scheme?.lowercased() == "https" else { return nil }
        return image
    }

    var headline: String { displayTitle.flatMap { $0.isEmpty ? nil : $0 } ?? title }
    var date: Date { Date(timeIntervalSince1970: Double(timestamp) / 1000) }
}

struct Article: Codable, Sendable {
    struct Label: Codable, Equatable, Sendable {
        let title: String
        var id: Int? = nil
    }

    var summary: Entry
    let author: String
    let url: String
    let contentHtml: String
    let fullText: Bool
    var labels: [Label]
    let feedBody: FullArticle?

    var originalURL: URL? { URL(string: url, encodingInvalidCharacters: false)?.readerLink }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        summary = try Entry(from: decoder)
        author = try fields.decode(String.self, forKey: .author)
        url = try fields.decode(String.self, forKey: .url)
        contentHtml = try fields.decode(String.self, forKey: .contentHtml)
        fullText = try fields.decodeIfPresent(Bool.self, forKey: .fullText) ?? false
        labels = try fields.decodeIfPresent([Label].self, forKey: .labels) ?? []
        feedBody = try fields.decodeIfPresent(FullArticle.self, forKey: .feedBody)
    }

    init(summary: Entry, author: String, url: String, contentHtml: String, fullText: Bool,
         labels: [Label], feedBody: FullArticle? = nil) {
        self.summary = summary
        self.author = author
        self.url = url
        self.contentHtml = contentHtml
        self.fullText = fullText
        self.feedBody = feedBody
        self.labels = labels
    }

    func encode(to encoder: Encoder) throws {
        try summary.encode(to: encoder)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(author, forKey: .author)
        try fields.encode(url, forKey: .url)
        try fields.encode(contentHtml, forKey: .contentHtml)
        try fields.encode(fullText, forKey: .fullText)
        try fields.encodeIfPresent(feedBody, forKey: .feedBody)
        try fields.encode(labels, forKey: .labels)
    }

    private enum CodingKeys: String, CodingKey {
        case author, url, contentHtml, fullText, labels, feedBody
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

enum ArticleOperation: String, Codable {
    case read, unread, star, unstar

    var isReadChange: Bool { self == .read || self == .unread }
    var value: Bool { self == .read || self == .star }
}

struct PaperAPI: HighlightTransport, OfflineTransport {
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

    @concurrent
    func signInMode() async throws -> ServerStatus.SignInMode {
        let (data, _) = try await request("/api/status")
        let status: ServerStatus = try decode(data)
        return try status.signInMode()
    }

    @concurrent
    func navigation(etag: String?) async throws -> NavigationResult {
        let (data, response) = try await request("/api/navigation", etag: etag)
        if response.statusCode == 304 { return .notModified }
        return .updated(try decode(data), etag: response.value(forHTTPHeaderField: "ETag"))
    }

    @concurrent
    func entries(in stream: Stream, matching search: String, after continuation: String = "",
                 limit: Int? = nil, unread: Bool = false, reverse: Bool = false) async throws -> EntryPage {
        var query = stream.query
        query.append(URLQueryItem(name: "includeContent", value: "0"))
        query.append(URLQueryItem(name: "unread", value: unread ? "1" : "0"))
        if reverse { query.append(URLQueryItem(name: "reverse", value: "1")) }
        if !search.isEmpty { query.append(URLQueryItem(name: "q", value: search)) }
        if !continuation.isEmpty { query.append(URLQueryItem(name: "continuation", value: continuation)) }
        if let limit { query.append(URLQueryItem(name: "limit", value: String(limit))) }
        let (data, _) = try await request("/api/entries", query: query)
        return try decode(data)
    }

    func setOrder(_ order: String, for stream: Stream) async throws {
        struct Body: Encodable {
            let stream: [String: String]
            let order: String
        }
        struct Response: Decodable { let order: String }
        var scope = stream.requestBody
        if scope["id"] == nil { scope["id"] = scope["kind"] }
        let response: Response = try await post("/api/streams/order", body: Body(stream: scope, order: order))
        guard response.order == order else { throw PaperError.invalidResponse }
    }

    @concurrent
    func unreadViewCounts() async throws -> [String: ViewCount] {
        let (data, _) = try await request("/api/views/counts")
        return try decode(data)
    }

    struct ViewCount: Decodable, Equatable {
        let count: Int
        let capped: Bool
    }

    struct ReadPreview: Decodable {
        let count: Int
        let token: String
    }

    struct ReadReceipt: Decodable, Identifiable {
        private enum CodingKeys: String, CodingKey { case count, undoToken, ids }
        let id = UUID()
        let count: Int
        let undoToken: String?
        let ids: [String]?
    }

    enum RelativeDirection: String, Encodable { case above, below }

    struct RelativeRead: Encodable {
        let stream: [String: String]
        let anchorId: String
        let direction: RelativeDirection
        let unreadOnly: Bool
        let query: String
        let order: String?
        let after = ""
        let before = ""
        let snapshot: String?
        let displayedIds: [String]?

        init(filter: StoryFilter, order: String?, entries: [Entry], anchorId: String, direction: RelativeDirection) throws {
            guard let anchor = entries.first(where: { $0.id == anchorId }) else {
                throw PaperError.server(409, "The list changed. Choose an article again.")
            }
            stream = filter.requestStream.requestBody
            self.anchorId = anchorId
            self.direction = direction
            unreadOnly = filter.readFilter == .unread
            query = filter.searchQuery
            self.order = order
            if !query.isEmpty {
                // MAX_DISPLAYED_SEARCH_IDS in the server search parser.
                guard entries.count <= 4096 else {
                    throw PaperError.server(400, "Narrow the search before marking above or below.")
                }
                guard let token = anchor.searchSnapshot, !token.isEmpty else {
                    throw PaperError.server(409, "The results changed. Refresh the search.")
                }
                snapshot = token
                displayedIds = entries.map(\.id)
            } else {
                snapshot = nil
                displayedIds = nil
            }
        }
    }

    func markRelativeRead(_ request: RelativeRead) async throws -> ReadReceipt {
        try await post("/api/streams/mark-relative-read", body: request)
    }

    func previewRead(_ stream: Stream, matching query: String) async throws -> ReadPreview {
        struct Body: Encodable {
            let stream: [String: String]
            let query: String
        }
        return try await post("/api/streams/preview-read", body: Body(stream: stream.requestBody, query: query))
    }

    func markStreamRead(_ stream: Stream) async throws -> ReadReceipt {
        try await post("/api/streams/mark-read", body: stream.requestBody)
    }

    func confirmRead(_ preview: ReadPreview) async throws -> ReadReceipt {
        try await post("/api/streams/confirm-read", body: ["token": preview.token])
    }

    func undoRead(_ undoToken: String) async throws {
        struct Receipt: Decodable { let ok: Bool }
        let receipt: Receipt = try await post("/api/undo", body: ["token": undoToken])
        guard receipt.ok else { throw PaperError.invalidResponse }
    }

    @concurrent
    func readingPreferences() async throws -> ReadingPreferences {
        let (data, _) = try await request("/api/settings/reading")
        return try decode(data)
    }

    @concurrent
    func writeReadingPreferences(_ write: ReadingPreferenceWrite) async throws -> ReadingPreferences {
        let (data, response) = try await request("/api/settings/reading", method: "PATCH",
                                                 body: JSONEncoder().encode(write), accepting: 409)
        if response.statusCode == 409 {
            struct Conflict: Decodable {
                let error: String
                let code: String?
                let snapshot: ReadingPreferences?
            }
            let conflict = try? decode(data) as Conflict
            throw ReadingPreferenceConflict(message: conflict?.error ?? "Shared reading preferences changed.",
                                            code: conflict?.code, snapshot: conflict?.snapshot)
        }
        return try decode(data)
    }

    @concurrent
    func annotations(_ entryId: String) async throws -> [LibraryAnnotation] {
        struct Page: Decodable {
            let items: [LibraryAnnotation]
            let next: Int?
        }
        var items: [LibraryAnnotation] = []
        var before: Int?
        repeat {
            var query = [URLQueryItem(name: "entryId", value: entryId)]
            if let before { query.append(URLQueryItem(name: "before", value: String(before))) }
            let (data, _) = try await request("/api/annotations", query: query)
            let page: Page = try decode(data)
            if let cursor = page.next, cursor <= 0 || cursor >= (before ?? Int.max) {
                throw PaperError.invalidResponse
            }
            items.append(contentsOf: page.items.filter { $0.entryId == entryId })
            before = page.next
        } while before != nil
        return items
    }

    func createHighlight(_ create: HighlightCreate) async throws -> HighlightReceipt {
        let (data, response) = try await request("/api/annotations", method: "POST", body: JSONEncoder().encode(create))
        guard response.statusCode == 200 || response.statusCode == 201 else { throw PaperError.invalidResponse }
        let receipt: HighlightReceipt = try decode(data)
        guard receipt.id > 0 else { throw PaperError.invalidResponse }
        return receipt
    }

    @concurrent
    func createNote(entryId: String, parentId: Int, note: String, clientId: UUID) async throws -> HighlightReceipt {
        struct Body: Encodable {
            let entryId: String
            let parentId: Int
            let note: String
            let clientId: UUID
        }
        let receipt: HighlightReceipt = try await post("/api/annotations", body: Body(
            entryId: entryId, parentId: parentId, note: note, clientId: clientId
        ))
        guard receipt.id > 0 else { throw PaperError.invalidResponse }
        return receipt
    }

    @concurrent
    func editNote(entryId: String, id: Int, revision: Int, note: String) async throws {
        struct Body: Encodable {
            let revision: Int
            let note: String
        }
        do {
            _ = try await request("/api/annotations/\(id)", method: "PATCH",
                                  body: JSONEncoder().encode(Body(revision: revision, note: note)))
        } catch let PaperError.server(409, message) {
            // A lost response looks like a conflict. Only acknowledge the exact edit.
            let rows = try await annotations(entryId)
            guard rows.contains(where: { $0.id == id && $0.revision == revision + 1 && $0.note == note }) else {
                throw PaperError.server(409, message)
            }
        }
    }

    func deleteHighlight(id: Int, revision: Int) async throws {
        do {
            let query = [URLQueryItem(name: "revision", value: String(revision))]
            _ = try await request("/api/annotations/\(id)", query: query, method: "DELETE")
        } catch let PaperError.server(status, message) where status == 404 && message == "Annotation not found." {
            // A retry can follow a delete whose response was lost.
            return
        }
    }

    @concurrent
    func recentReading() async throws -> [Entry] {
        let (data, _) = try await request("/api/reading")
        return try decode(data)
    }

    func saveReading(_ items: [ReadingEdit]) async throws -> [ReadingReceipt] {
        struct Batch: Encodable { let items: [ReadingEdit] }
        struct Response: Decodable { let results: [ReadingReceipt] }
        let response: Response = try await post("/api/reading/batch", body: Batch(items: items))
        guard response.results.map(\.id) == items.map(\.id) else { throw PaperError.invalidResponse }
        return response.results
    }

    func fullArticle(_ article: Article, refresh: Bool) async throws -> Article {
        struct Request: Encodable {
            let url: String
            let refresh: Bool
            let entryId: String
        }
        guard article.supportsFullText else { throw PaperError.invalidResponse }
        let request = Request(url: article.url, refresh: refresh, entryId: article.summary.id)
        let full: FullArticle = try await post("/api/fulltext", body: request)
        guard !full.contentHtml.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw PaperError.invalidResponse
        }
        return article.replacingContent(with: full)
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

    @concurrent
    func changes(after cursor: SyncCursor?, etag: String?) async throws -> ChangeResult {
        var query = [URLQueryItem(name: "since", value: String(cursor?.time ?? 0)),
                     URLQueryItem(name: "limit", value: cursor == nil ? "1" : "500")]
        if let link = cursor?.link { query.append(URLQueryItem(name: "afterLinkNumber", value: String(link))) }
        let data: Data
        let response: HTTPURLResponse
        do {
            (data, response) = try await request("/api/sync/changes", query: query, etag: etag)
        } catch let PaperError.server(status, _) where [404, 405, 501].contains(status) {
            return .unsupported
        }
        if response.statusCode == 304 { return .notModified }
        if response.mimeType == "text/html" { return .unsupported }
        do {
            let page = try JSONDecoder().decode(ChangePage.self, from: data)
            return .page(page, etag: response.value(forHTTPHeaderField: "ETag"))
        } catch let DecodingError.keyNotFound(key, _) where [
            "reset", "deletedEntryIds", "labels", "cursorLinkNumber", "labelIds"
        ].contains(key.stringValue) {
            // Older versions return changes without the deletion and label fields.
            return .unsupported
        } catch {
            throw PaperError.invalidResponse
        }
    }

    func offlineState(_ id: String) async throws -> OfflineState? {
        struct Body: Encodable { let ids: [String] }
        struct Result: Decodable { let states: [String: OfflineState?] }
        let result: Result = try await post("/api/entries/offline-state", body: Body(ids: [id]))
        guard let state = result.states[id] else { throw PaperError.invalidResponse }
        return state
    }

    func update(_ id: String, operation: ArticleOperation, expecting base: OfflineState) async throws -> MutationResult {
        struct Body: Encodable {
            let ids: [String]
            let operation: ArticleOperation
            let expectedRevisions: [String: Int64]?
        }
        struct Result: Decodable {
            let ok: Bool
            let revisions: [String: Int64]?
            let modifiedAtMs: Int64?
        }
        struct Conflict: Decodable {
            struct State: Decodable {
                let read: Bool
                let starred: Bool
                let revision: Int64
            }
            let code: String
            let states: [String: State]
        }
        let body = Body(ids: [id], operation: operation, expectedRevisions: base.stateRevision.map { [id: $0] })
        let (data, response) = try await request("/api/entries/state", method: "POST",
                                                 body: JSONEncoder().encode(body), accepting: 409)
        if response.statusCode == 409 {
            let conflict: Conflict = try decode(data)
            guard conflict.code == "state-conflict", let state = conflict.states[id] else {
                throw PaperError.invalidResponse
            }
            return .conflict(OfflineState(read: state.read, starred: state.starred, stateRevision: state.revision))
        }
        let result: Result = try decode(data)
        guard result.ok else { throw PaperError.invalidResponse }
        if let revision = result.revisions?[id] {
            var state = base
            state.apply(operation)
            state.stateRevision = revision
            state.modifiedAtMs = result.modifiedAtMs
            return .saved(state)
        }
        guard let state = try await offlineState(id) else { return .missing }
        return state.matches(operation) ? .saved(state) : .conflict(state)
    }

    @concurrent
    func post<Body: Encodable & Sendable, Response: Decodable & Sendable>(
        _ path: String, body: Body, timeout: TimeInterval = 25
    ) async throws -> Response {
        let (data, _) = try await request(path, method: "POST", body: JSONEncoder().encode(body), timeout: timeout)
        return try decode(data)
    }

    func decode<T: Decodable>(_ data: Data) throws -> T {
        do { return try JSONDecoder().decode(T.self, from: data) }
        catch { throw PaperError.invalidResponse }
    }

    @concurrent
    func request(
        _ path: String, query: [URLQueryItem] = [], etag: String? = nil,
        method: String = "GET", body: Data? = nil, accepting: Int? = nil, timeout: TimeInterval = 25
    ) async throws -> (Data, HTTPURLResponse) {
        var request = URLRequest(url: try server.endpoint(path, query: query), timeoutInterval: timeout)
        request.httpMethod = method
        #if DEBUG && targetEnvironment(simulator)
        if let fixtures = Self.simulatorFixtures, let url = request.url {
            if ProcessInfo.processInfo.arguments.contains("--simulate-offline") { throw PaperError.unreachable }
            let suffix: String
            if path == "/api/entries/item", let body,
               let item = try? JSONDecoder().decode([String: String].self, from: body), let id = item["id"] {
                suffix = ":\(id)"
            } else if path == "/api/settings/reading", method == "PATCH", let body,
                      let write = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
                      let values = write["values"] as? [String: String], values.count == 1, let setting = values.keys.first,
                      setting == "columnWidth" || fixtures["PATCH \(path):\(setting)"] != nil {
                if setting == "columnWidth", let value = values[setting] {
                    suffix = ":\(setting):\(value)"
                } else {
                    suffix = ":\(setting)"
                }
            } else if path == "/api/annotations", method == "GET",
                      let entryId = query.first(where: { $0.name == "entryId" })?.value {
                suffix = ":\(entryId)"
            } else if path == "/api/sync/changes",
                      let since = query.first(where: { $0.name == "since" })?.value,
                      fixtures["\(path):\(since)"] != nil {
                suffix = ":\(since)"
            } else if path == "/api/entries", query.contains(where: { $0.name == "kind" && $0.value == "category" }),
                      let id = query.first(where: { $0.name == "id" })?.value, fixtures["\(path):category:\(id)"] != nil {
                suffix = ":category:\(id)"
            } else if path == "/api/entries", query.contains(where: { $0.name == "limit" }),
                      fixtures["\(path):bootstrap"] != nil {
                suffix = ":bootstrap"
            } else if path == "/api/entries", query.contains(where: { $0.name == "continuation" }),
                      fixtures["\(path):next"] != nil {
                suffix = ":next"
            } else if path == "/api/entries", query.contains(where: { $0.name == "unread" && $0.value == "1" }),
                      fixtures["\(path):unread"] != nil {
                suffix = ":unread"
            } else {
                suffix = ""
            }
            let key = method == "GET" ? path + suffix : "\(method) \(path)\(suffix)"
            let fixture = fixtures[key] ?? fixtures[path + suffix]
            if path == "/api/sync/changes", fixture == nil { throw PaperError.server(404, nil) }
            let tag = fixtures["\(key) etag"]
            let status = etag != nil && etag == tag ? 304 : fixtures["\(key) status"].flatMap(Int.init) ?? 200
            guard let fixture,
                  let response = HTTPURLResponse(url: url, statusCode: status,
                                                 httpVersion: nil, headerFields: tag.map { ["ETag": $0] }) else {
                throw PaperError.invalidResponse
            }
            return try checkedResponse(Data(fixture.utf8), response, etag: etag, accepting: accepting)
        }
        #endif
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let etag { request.setValue(etag, forHTTPHeaderField: "If-None-Match") }
        if let body {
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
        return try checkedResponse(data, response, etag: etag, accepting: accepting)
    }

    private func checkedResponse(
        _ data: Data, _ response: HTTPURLResponse, etag: String?, accepting: Int?
    ) throws -> (Data, HTTPURLResponse) {
        let status = response.statusCode
        if status == accepting || (status == 304 && etag != nil) { return (data, response) }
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
    static let hasSimulatorFixtures = ProcessInfo.processInfo.environment["PAPER_UI_FIXTURES"] != nil
    static let simulatorFixtures = ProcessInfo.processInfo.environment["PAPER_UI_FIXTURES"].map {
        (try? JSONDecoder().decode([String: String].self, from: Data($0.utf8))) ?? [:]
    }
    #endif

    // Icons can point to another host. Never send the Paper token or cookies.
    @concurrent
    static func iconData(at url: URL) async throws -> Data {
        #if DEBUG && targetEnvironment(simulator)
        if let fixtures = simulatorFixtures {
            guard !ProcessInfo.processInfo.arguments.contains("--simulate-offline"),
                  let encoded = fixtures[url.path], let data = Data(base64Encoded: encoded) else {
                throw PaperError.unreachable
            }
            return data
        }
        #endif
        return try await iconData(at: url, remainingRedirects: 3)
    }

    private static func iconData(at url: URL, remainingRedirects: Int) async throws -> Data {
        guard url.readerLink != nil, url.scheme?.lowercased() == "https" else { throw PaperError.invalidResponse }
        // The session rejects redirects. Build a fresh, credential-free request for each icon hop.
        let (bytes, raw) = try await iconSession.bytes(for: URLRequest(url: url, timeoutInterval: 12))
        guard let response = raw as? HTTPURLResponse else { throw PaperError.invalidResponse }
        if [301, 302, 303, 307, 308].contains(response.statusCode) {
            bytes.task.cancel()
            guard remainingRedirects > 0, let location = response.value(forHTTPHeaderField: "Location"),
                  let next = URL(string: location, relativeTo: url)?.absoluteURL else { throw PaperError.redirect }
            return try await iconData(at: next, remainingRedirects: remainingRedirects - 1)
        }
        let limit = 512 * 1024
        guard response.statusCode == 200, response.expectedContentLength <= Int64(limit) else {
            bytes.task.cancel()
            throw PaperError.invalidResponse
        }
        var data = Data()
        if response.expectedContentLength > 0 {
            data.reserveCapacity(Int(response.expectedContentLength))
        }
        for try await byte in bytes {
            guard data.count < limit else {
                bytes.task.cancel()
                throw PaperError.invalidResponse
            }
            data.append(byte)
        }
        return data
    }

    @concurrent
    func discussionEvents(entryId: String, receive: @MainActor @Sendable (Discussion.Event) -> Void) async throws {
        #if DEBUG && targetEnvironment(simulator)
        if Self.hasSimulatorFixtures { return }
        #endif
        let url = try server.endpoint("/api/discussion/events", query: [.init(name: "entryId", value: entryId)])
        var request = URLRequest(url: url)
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let (bytes, raw) = try await Self.eventSession.bytes(for: request)
        defer { bytes.task.cancel() }
        guard let response = raw as? HTTPURLResponse else { throw PaperError.invalidResponse }
        if response.statusCode == 401 { throw PaperError.expiredSignIn }
        guard response.statusCode == 200, response.mimeType == "text/event-stream" else { throw PaperError.invalidResponse }
        // Paper emits one JSON data line per event. Comment lines are keepalives.
        var delta = false
        for try await line in bytes.lines {
            try Task.checkCancellation()
            if line == "event: delta" { delta = true }
            guard line.hasPrefix("data: ") else { continue }
            let event = try Discussion.Event(data: Data(line.dropFirst(6).utf8), isDelta: delta)
            await receive(event)
            delta = false
        }
        throw PaperError.unreachable
    }

    private static let eventSession = makeSession(resourceTimeout: 3600)
    private static let session = makeSession()
    private static let iconSession = makeSession(allowStoredCredentials: false)

    private static func makeSession(allowStoredCredentials: Bool = true, resourceTimeout: TimeInterval = 60) -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.timeoutIntervalForRequest = 25
        config.timeoutIntervalForResource = resourceTimeout
        if !allowStoredCredentials { config.urlCredentialStorage = nil }
        config.httpShouldSetCookies = false
        config.httpCookieStorage = nil
        return URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }
}
