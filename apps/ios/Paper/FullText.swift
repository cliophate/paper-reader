import Foundation

enum FullTextMode: String, CaseIterable {
    case auto, always, never

    var title: String {
        switch self {
        case .auto: "Auto"
        case .always: "Always"
        case .never: "Never automatically"
        }
    }

    func shouldFetch(learned: Bool) -> Bool {
        self == .always || (self == .auto && learned)
    }
}

struct FullTextLearning: Codable {
    private var articles: [String: [String]] = [:]

    func learned(_ feedID: String) -> Bool { articles[feedID]?.count == 3 }

    mutating func record(feedID: String, articleID: String) {
        guard !learned(feedID), !articles[feedID, default: []].contains(articleID) else { return }
        articles[feedID, default: []].append(articleID)
    }
}

struct FullArticle: Codable, Equatable {
    let contentHtml: String
    let byline: String
    let excerpt: String
    let readingMinutes: Int
}

extension Article {
    var supportsFullText: Bool { summary.kind == "article" && originalURL != nil }

    var content: FullArticle {
        FullArticle(contentHtml: contentHtml, byline: author, excerpt: summary.excerpt, readingMinutes: summary.readingMinutes)
    }

    func replacingContent(with full: FullArticle) -> Article {
        let feed = feedBody ?? content
        var updated = summary
        updated.excerpt = full.excerpt.isEmpty ? feed.excerpt : full.excerpt
        updated.readingMinutes = full.readingMinutes
        return Article(summary: updated, author: feed.byline.isEmpty ? full.byline : feed.byline,
                       url: url, contentHtml: full.contentHtml, fullText: true, labels: labels, feedBody: feed)
    }

    var feedVersion: Article? {
        guard let feedBody else { return nil }
        var original = summary
        original.excerpt = feedBody.excerpt
        original.readingMinutes = feedBody.readingMinutes
        return Article(summary: original, author: feedBody.byline, url: url, contentHtml: feedBody.contentHtml,
                       fullText: false, labels: labels)
    }
}
