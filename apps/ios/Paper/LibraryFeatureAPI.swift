import Foundation

extension PaperAPI {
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

    func canGenerateBriefings() async throws -> Bool {
        struct Status: Decodable {
            let briefingConfigured: Bool?
        }
        let (data, _) = try await request("/api/status")
        let status: Status = try decode(data)
        return status.briefingConfigured == true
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
              link.scheme == server.url.scheme, link.host?.lowercased() == server.url.host?.lowercased(),
              (link.port ?? 443) == (server.url.port ?? 443) else { return nil }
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
