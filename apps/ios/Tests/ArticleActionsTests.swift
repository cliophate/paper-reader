import Foundation
import XCTest
@testable import Paper

final class ArticleActionsTests: XCTestCase {
    func testServicesDecodeOlderAndCurrentServers() throws {
        let old = try JSONDecoder().decode(ReaderServices.self, from: Data("{}".utf8))
        XCTAssertTrue(old.allSaveDestinations.isEmpty)
        XCTAssertFalse(old.hasManualWebhook(for: "feed", folderIds: []))
        let data = Data(#"{"readwiseConfigured":true,"saveDestinations":[{"id":"linkding","name":"Linkding"},{"id":"wallabag","name":"Wallabag"}],"manualWebhooks":[{"feedId":"feed","folderId":"folder"}]}"#.utf8)
        let services = try JSONDecoder().decode(ReaderServices.self, from: data)
        XCTAssertEqual(services.allSaveDestinations.map(\.name), ["Readwise Reader", "Linkding", "Wallabag"])
        XCTAssertTrue(services.hasManualWebhook(for: "feed", folderIds: ["folder"]))
        XCTAssertFalse(services.hasManualWebhook(for: "other", folderIds: ["folder"]))
        XCTAssertFalse(services.hasManualWebhook(for: "feed", folderIds: []))
    }

    func testWebhookWildcards() throws {
        func services(_ feed: String, _ folder: String) throws -> ReaderServices {
            let data = try JSONSerialization.data(withJSONObject: ["manualWebhooks": [["feedId": feed, "folderId": folder]]])
            return try JSONDecoder().decode(ReaderServices.self, from: data)
        }
        XCTAssertTrue(try services("", "").hasManualWebhook(for: "f", folderIds: []))
        XCTAssertTrue(try services("f", "").hasManualWebhook(for: "f", folderIds: []))
        XCTAssertFalse(try services("f", "").hasManualWebhook(for: "g", folderIds: []))
        XCTAssertTrue(try services("", "folder").hasManualWebhook(for: "f", folderIds: ["folder"]))
        XCTAssertFalse(try services("", "folder").hasManualWebhook(for: "f", folderIds: ["other"]))
    }

    func testDestinationPathRejectsUnsafeSegments() throws {
        XCTAssertEqual(try PaperAPI.destinationPath("linkding"), "/api/save/linkding")
        for id in ["", ".", "..", "../report", "a/b", "%2f", "x?y", "é"] {
            XCTAssertThrowsError(try PaperAPI.destinationPath(id))
        }
    }

    func testBodiesAndWebhookResponse() throws {
        let body = ArticleSaveBody(url: "https://example.test/", title: "Article", tags: ["one", "two"])
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(body)) as? [String: Any])
        XCTAssertEqual(json["url"] as? String, "https://example.test/")
        XCTAssertEqual(json["title"] as? String, "Article")
        XCTAssertEqual(json["tags"] as? [String], ["one", "two"])
        let receipt = try JSONDecoder().decode(WebhookReceipt.self, from: Data(#"{"count":2,"message":"Queued"}"#.utf8))
        XCTAssertEqual(receipt.description, "Queued for 2 delivery targets. Queued")
        let client = ArticleReportClient(location: "ipad", viewport: "1024x768", userAgent: "Paper for iPad", theme: "dark", fullText: true)
        for issue in ArticleReportIssue.allCases {
            let report = ArticleReportBody(entryId: "entry", issue: issue, note: "note", client: client)
            let encoded = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(report)) as? [String: Any])
            XCTAssertEqual(encoded["entryId"] as? String, "entry")
            XCTAssertEqual(encoded["issue"] as? String, issue.rawValue)
            let metadata = try XCTUnwrap(encoded["client"] as? [String: Any])
            XCTAssertEqual(metadata["location"] as? String, "ipad")
            XCTAssertEqual(metadata["fullText"] as? Bool, true)
        }
    }
}
