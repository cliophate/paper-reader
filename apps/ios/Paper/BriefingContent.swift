import Foundation

enum BriefingKind: String, Codable, CaseIterable, Sendable {
    case morning, evening

    var title: String { rawValue.capitalized }
}

enum BriefingFeedback: String, Codable, CaseIterable, Identifiable, Equatable, Sendable {
    case useful
    case tooBroad = "too_broad"
    case missed

    var id: Self { self }

    var title: String {
        switch self {
        case .useful: "Useful"
        case .tooBroad: "Too broad"
        case .missed: "Missed"
        }
    }
}

struct BriefingSummary: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let kind: BriefingKind
    let subject: String
    let createdAt: String
    let acknowledgedAt: String?
    let entryCount: Int
    let unreadCount: Int
    let missingCount: Int
    var feedback: BriefingFeedback? = nil

    private static let subjectPrefixes = [
        "Paper morning briefing | ",
        "Paper evening briefing | ",
        "Paper morning | ",
        "Paper evening | ",
        "Morning Paper Briefing | ",
        "Evening Paper Briefing | ",
    ]

    var headline: String {
        for prefix in Self.subjectPrefixes {
            if let range = subject.range(of: prefix, options: [.anchored, .caseInsensitive]) {
                return String(subject[range.upperBound...])
            }
        }
        return subject
    }

    var date: Date? { paperLibraryDate(createdAt) }
    var isRead: Bool { acknowledgedAt != nil && unreadCount == 0 }

    var readStatus: String {
        if unreadCount > 0 { return "\(unreadCount) unread" }
        return isRead ? "Read" : "Source stories read"
    }

    static func newestFirst(_ items: [Self]) -> [Self] {
        items
            .map { (item: $0, date: $0.date ?? .distantPast) }
            .sorted { ($0.date, $0.item.id) > ($1.date, $1.item.id) }
            .map(\.item)
    }
}

struct BriefingDetail: Codable, Sendable {
    struct Selection: Codable, Sendable {
        struct Story: Codable, Sendable {
            let collectionId: String?
            let backgroundEntryIds: [String]?
            let headline: String
            let summary: String
            let bullets: [String]?
            let entryIds: [String]
            let role: String?
            let imageEntryId: String?
        }

        struct Notice: Codable, Sendable {
            let entryId: String
            let reason: String
            let summary: String
        }

        struct Social: Codable, Sendable {
            let entryId: String
            let summary: String
        }

        let intro: String?
        let news: [Story]
        let worthNoticing: [Notice]
        let social: [Social]
    }

    struct Source: Codable, Sendable {
        let id: String
        let title: String
        let feedTitle: String
        let author: String
        let read: Bool
        let thumbnailUrl: String
        let kind: String
        let text: String
    }

    var summary: BriefingSummary
    let selection: Selection
    let sources: [Source]

    init(from decoder: any Decoder) throws {
        summary = try BriefingSummary(from: decoder)
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        selection = try fields.decode(Selection.self, forKey: .selection)
        sources = try fields.decode([Source].self, forKey: .sources)
    }

    func encode(to encoder: any Encoder) throws {
        try summary.encode(to: encoder)
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(selection, forKey: .selection)
        try fields.encode(sources, forKey: .sources)
    }

    private enum CodingKeys: String, CodingKey { case selection, sources }
}

struct BriefingJob: Decodable, Equatable, Sendable {
    enum Status: String, Decodable, Sendable { case idle, running, completed, failed }

    let status: Status
    let jobId: String?
    let kind: BriefingKind?
    let briefingId: String?
    let error: String?
}

private let isoDateWithFraction = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
private let isoDateWhole = Date.ISO8601FormatStyle()

func paperLibraryDate(_ value: String) -> Date? {
    (try? isoDateWithFraction.parse(value)) ?? (try? isoDateWhole.parse(value))
}

struct BriefingDocument: Equatable {
    let title: String
    let date: String
    let body: String
}

extension BriefingDetail {
    @MainActor
    func document(server: PaperServer) -> BriefingDocument {
        let sources = Dictionary(self.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let escape = ReaderTemplate.escape
        func sourceList(_ ids: [String]) -> String {
            var seen = Set<String>()
            let items = ids.filter { seen.insert($0).inserted }.map { id -> String in
                guard let source = sources[id],
                      let link = try? server.endpoint("/", query: [URLQueryItem(name: "entry", value: id)]) else {
                    return "<li>Source story is no longer available.</li>"
                }
                let state = source.read ? "Read" : "Unread"
                return """
                <li><a href="\(escape(link.absoluteString))">\(escape(source.title))</a>
                <span class="metadata">\(escape(source.feedTitle)) · \(state)</span></li>
                """
            }.joined()
            return items.isEmpty ? "" : "<ul class=\"sources\">\(items)</ul>"
        }

        let news = selection.news.filter { $0.role == "lead" } + selection.news.filter { $0.role != "lead" }
        var body = ""
        if news.isEmpty, selection.worthNoticing.isEmpty, selection.social.isEmpty {
            body += "<p>Nothing cleared the bar for this briefing.</p>"
        }
        if let intro = selection.intro, !intro.isEmpty { body += "<p>\(escape(intro))</p>" }
        for (index, story) in news.enumerated() {
            let bullets = story.role == "lead" ? [] : story.bullets ?? []
            let lead = story.role == "lead" || (index == 0 && bullets.isEmpty)
            let imageURL = story.imageEntryId.flatMap { sources[$0]?.thumbnailUrl }
                .flatMap { $0.isEmpty ? nil : URL(string: $0, relativeTo: server.url)?.absoluteURL.readerLink }
            let image = bullets.isEmpty ? imageURL.map { "<img src=\"\(escape($0.absoluteString))\" alt=\"\">" } ?? "" : ""
            let text = bullets.isEmpty ? "<p>\(escape(story.summary))</p>"
                : "<ul>\(bullets.map { "<li>\(escape($0))</li>" }.joined())</ul>"
            let cited = Set(story.entryIds)
            let background = (story.backgroundEntryIds ?? []).filter { !cited.contains($0) }
            body += """
            <section>\(lead ? image : "")<h2>\(escape(story.headline))</h2>\(lead ? "" : image)\(text)
            <p class="metadata">Based on \(cited.count) \(cited.count == 1 ? "source" : "sources")</p>
            \(sourceList(story.entryIds))
            """
            if !background.isEmpty {
                let count = Set(background).count
                body += "<p class=\"metadata\">\(count) background \(count == 1 ? "source" : "sources")</p>\(sourceList(background))"
            }
            if let collection = story.collectionId,
               let link = try? server.endpoint("/pulse", query: [
                URLQueryItem(name: "collection", value: collection), URLQueryItem(name: "filter", value: "new")
               ]) {
                body += "<p><a href=\"\(escape(link.absoluteString))\">Follow this story in Pulse</a></p>"
            }
            body += "</section>"
        }
        if !selection.worthNoticing.isEmpty {
            body += "<section><h2>Worth noticing</h2>"
            for item in selection.worthNoticing {
                body += sourceList([item.entryId])
                body += "<p>\(escape(item.summary.isEmpty ? item.reason : item.summary))</p>"
            }
            body += "</section>"
        }
        if !selection.social.isEmpty {
            body += "<section><h2>Seen in the feeds</h2>"
            for item in selection.social {
                let source = sources[item.entryId]
                let author = source?.author ?? ""
                if !author.isEmpty { body += "<h3>\(escape(author))</h3>" }
                let original = source?.text ?? ""
                let social = ["x", "threads", "bluesky", "mastodon"].contains(source?.kind ?? "")
                let text = social && !original.isEmpty && original.utf16.count <= 700 ? original
                    : item.summary.isEmpty ? original : item.summary
                body += "<p>\(escape(text))</p>\(sourceList([item.entryId]))"
            }
            body += "</section>"
        }

        return BriefingDocument(
            title: "\(summary.kind.title) briefing",
            date: summary.date?.formatted(date: .long, time: .shortened) ?? "Date unavailable",
            body: body
        )
    }
}
