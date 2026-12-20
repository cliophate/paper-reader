import Foundation

extension PaperAPI {
    @concurrent
    func annotationPage(before: Int?, matching search: String) async throws -> LibraryAnnotationPage {
        var query: [URLQueryItem] = []
        if let before { query.append(URLQueryItem(name: "before", value: String(before))) }
        if !search.isEmpty { query.append(URLQueryItem(name: "q", value: String(search.prefix(200)))) }
        let (data, _) = try await request("/api/annotations", query: query)
        let page: LibraryAnnotationPage = try decode(data)
        if let next = page.next, next <= 0 || next >= (before ?? Int.max) {
            throw PaperError.invalidResponse
        }
        return page
    }

    func highlightFeedTitles(for groups: [HighlightGroup]) async throws -> [String: String] {
        let query = Self.highlightFeedQuery(groups.compactMap(\.url))
        guard !query.isEmpty else { return [:] }
        let page = try await entries(in: .all, matching: query, limit: 150)
        let ids = Set(groups.map(\.id))
        return Dictionary(page.items.filter { ids.contains($0.id) && !$0.feedTitle.isEmpty }
            .map { ($0.id, $0.feedTitle) }, uniquingKeysWith: { first, _ in first })
    }

    static func highlightFeedQuery(_ urls: [String]) -> String {
        var terms: [String] = []
        var seen = Set<String>()
        var bytes = 0
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        for url in urls where seen.insert(url).inserted {
            guard !url.isEmpty, !url.contains("\""), !url.contains(where: \.isWhitespace) else { continue }
            let term = "url:\"\(url)\""
            guard let encoded = term.addingPercentEncoding(withAllowedCharacters: unreserved) else { continue }
            let size = encoded.utf8.count + 8 // Includes the separator between terms.
            guard bytes + size <= 4_096 else { continue }
            terms.append(term)
            bytes += size
        }
        return terms.joined(separator: " OR ")
    }

    func briefings() async throws -> [BriefingSummary] {
        let (data, _) = try await request("/api/briefings")
        return try decode(data)
    }

    func briefing(_ id: String) async throws -> BriefingDetail {
        let (data, _) = try await request(briefingPath(id))
        let detail: BriefingDetail = try decode(data)
        guard detail.summary.id == id else { throw PaperError.invalidResponse }
        return detail
    }

    struct BriefingStatus: Decodable, Equatable, Sendable {
        let briefingConfigured: Bool?
        let unreadBriefings: Int?

        var canGenerate: Bool { briefingConfigured == true }
        var unreadCount: Int { max(0, unreadBriefings ?? 0) }
    }

    @concurrent
    func briefingStatus() async throws -> BriefingStatus {
        let (data, _) = try await request("/api/status")
        return try decode(data)
    }

    func canGenerateBriefings() async throws -> Bool {
        try await briefingStatus().canGenerate
    }

    func unreadBriefingsCount() async throws -> Int {
        try await briefingStatus().unreadCount
    }

    func sendBriefingFeedback(_ id: String, feedback: BriefingFeedback) async throws {
        struct Body: Encodable, Sendable {
            let feedback: BriefingFeedback
        }
        struct Result: Decodable, Sendable {
            let ok: Bool
            let feedback: BriefingFeedback
        }
        let result: Result = try await post(briefingPath(id) + "/feedback", body: Body(feedback: feedback))
        guard result.ok, result.feedback == feedback else { throw PaperError.invalidResponse }
    }

    func briefingGeneration() async throws -> BriefingJob {
        let (data, _) = try await request("/api/briefings/generate/status")
        return try decode(data)
    }

    func generateBriefing(_ kind: BriefingKind) async throws -> BriefingJob {
        try await post("/api/briefings/generate", body: ["kind": kind.rawValue])
    }

    func markBriefingRead(_ id: String) async throws -> BriefingDetail {
        struct Result: Decodable {
            let briefing: BriefingDetail
        }
        let result: Result = try await post(briefingPath(id) + "/read", body: [String: String]())
        guard result.briefing.summary.id == id else { throw PaperError.invalidResponse }
        return result.briefing
    }

    func article(number: Int64) async throws -> Article {
        struct Result: Decodable {
            let entry: Article
        }
        let (data, _) = try await request("/api/entries/number/\(number)")
        let result: Result = try decode(data)
        guard result.entry.summary.linkNumber == number else { throw PaperError.invalidResponse }
        return result.entry
    }

    private func briefingPath(_ id: String) throws -> String {
        guard !id.isEmpty, id.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { throw PaperError.invalidResponse }
        return "/api/briefings/\(id)"
    }
}

enum PaperArticleLink: Hashable {
    case entry(String)
    case number(Int64)

    init?(_ url: URL, server: PaperServer) {
        guard let link = url.readerLink,
              let scheme = link.scheme?.lowercased(), scheme == server.url.scheme?.lowercased(),
              link.host?.lowercased() == server.url.host?.lowercased() else { return nil }
        let defaultPort = scheme == "http" ? 80 : 443
        guard (link.port ?? defaultPort) == (server.url.port ?? defaultPort) else { return nil }
        if link.path == "/",
           let id = URLComponents(url: link, resolvingAgainstBaseURL: false)?
            .queryItems?.first(where: { $0.name == "entry" })?.value, !id.isEmpty {
            self = .entry(id)
            return
        }
        let parts = link.path.split(separator: "/")
        guard parts.count >= 2, parts[parts.count - 2] == "a",
              let number = Int64(parts[parts.count - 1]), number > 0 else { return nil }
        switch parts[0] {
        case "a": guard parts.count == 2 else { return nil }
        case "starred", "recent", "offline": guard parts.count == 3 else { return nil }
        case "collection", "view", "label": guard parts.count == 4 else { return nil }
        case "feed", "folder": guard parts.count == 4 || parts.count == 5 else { return nil }
        default: return nil
        }
        self = .number(number)
    }
}

struct PaperPulseLink: Hashable, Sendable {
    let collectionID: String?
    let linkNumber: Int64?
    let filter: PulseArticleFilter?

    init(collectionID: String, filter: PulseArticleFilter? = nil) {
        self.collectionID = collectionID
        self.linkNumber = nil
        self.filter = filter
    }

    init(linkNumber: Int64, filter: PulseArticleFilter? = nil) {
        self.collectionID = nil
        self.linkNumber = linkNumber
        self.filter = filter
    }

    init?(_ url: URL, server: PaperServer) {
        guard let link = url.readerLink,
              let scheme = link.scheme?.lowercased(), scheme == server.url.scheme?.lowercased(),
              link.host?.lowercased() == server.url.host?.lowercased() else { return nil }
        let defaultPort = scheme == "http" ? 80 : 443
        guard (link.port ?? defaultPort) == (server.url.port ?? defaultPort) else { return nil }
        let queryItems = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let filterValue = queryItems.first(where: { $0.name == "filter" })?.value?.lowercased()
        let parsedFilter = filterValue.flatMap(PulseArticleFilter.init(rawValue:))

        let parts = link.path.split(separator: "/")
        if parts == ["pulse"],
           let collection = queryItems.first(where: { $0.name == "collection" })?.value, !collection.isEmpty {
            self.collectionID = collection
            self.linkNumber = nil
            self.filter = parsedFilter
            return
        }
        if parts.isEmpty,
           queryItems.first(where: { $0.name == "view" })?.value == "pulse",
           let collection = queryItems.first(where: { $0.name == "collection" })?.value, !collection.isEmpty {
            self.collectionID = collection
            self.linkNumber = nil
            self.filter = parsedFilter
            return
        }
        if parts.count == 2, parts[0] == "collection",
           let number = Int64(parts[1]), number > 0 {
            self.collectionID = nil
            self.linkNumber = number
            self.filter = parsedFilter
            return
        }
        return nil
    }
}
