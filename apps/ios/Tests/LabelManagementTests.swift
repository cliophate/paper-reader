import XCTest
@testable import Paper

final class LabelManagementTests: XCTestCase {
    func testEntryIDsAreEncodedAsOnePathSegment() throws {
        XCTAssertEqual(LabelManagement.entryPathSegment("a/b:c d?e#f"), "a%2Fb%3Ac%20d%3Fe%23f")
        XCTAssertEqual(LabelManagement.entryPathSegment("plain-id"), "plain-id")
        XCTAssertEqual(LabelManagement.entryPathSegment("x%2Fy"), "x%252Fy")
        let server = try PaperServer("https://paper.example.org")
        let encoded = LabelManagement.entryPathSegment("tag:google.com,2005:reader/item/0001")
        let url = try server.endpoint("/api/entries/\(encoded)/labels")
        XCTAssertEqual(url.absoluteString, "https://paper.example.org/api/entries/tag%3Agoogle.com%2C2005%3Areader%2Fitem%2F0001/labels")
    }

    func testSyncLabelAndWrappedLabelsDecode() throws {
        let label = try JSONDecoder().decode(SyncLabel.self, from: Data(#"{"id":7,"title":"Research","count":3,"unreadCount":2}"#.utf8))
        XCTAssertEqual(label, SyncLabel(id: 7, title: "Research", count: 3, unreadCount: 2))
        struct Payload: Decodable { let labels: [Article.Label] }
        let payload = try JSONDecoder().decode(Payload.self, from: Data(#"{"labels":[{"id":7,"title":"Research"}]}"#.utf8))
        XCTAssertEqual(payload.labels, [Article.Label(title: "Research", id: 7)])
        let encoded = try JSONEncoder().encode(payload.labels)
        XCTAssertEqual(try JSONDecoder().decode([Article.Label].self, from: encoded), payload.labels)
    }

    func testAvailableLabelsExcludeAssignedIDs() {
        let all = [SyncLabel(id: 1, title: "One"), SyncLabel(id: 2, title: "Two")]
        let result = LabelManagement.available(all, assigned: [Article.Label(title: "One", id: 1)])
        XCTAssertEqual(result.map(\.id), [2])
    }

    func testApplyingLabelsPreservesArticleContentAndSummaryFields() {
        let entry = Entry(id: "e", feedId: "f", feedTitle: "Feed", feedUrl: "https://example.com", title: "Title",
                          displayTitle: nil, excerpt: "Excerpt", timestamp: 1, read: false, starred: false,
                          readingMinutes: 1, labels: [])
        let article = Article(summary: entry, author: "Author", url: "https://example.com/a", contentHtml: "<p>Body</p>",
                              fullText: true, labels: [], feedBody: nil)
        let labels = [Article.Label(title: "One", id: 1)]
        let updated = LabelManagement.applying(labels, to: article)
        XCTAssertEqual(updated.labels, labels)
        XCTAssertEqual(updated.summary.labels, labels)
        XCTAssertEqual(updated.contentHtml, article.contentHtml)
        XCTAssertEqual(updated.author, article.author)
        XCTAssertEqual(updated.summary.title, article.summary.title)
    }
}
