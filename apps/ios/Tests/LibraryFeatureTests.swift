import Foundation
import XCTest
@testable import Paper

final class LibraryFeatureTests: XCTestCase {
    func testGroupsHighlightsWithNotesAndOrdersByNewestPassage() throws {
        let response = try fixture("highlight-library", as: LibraryAnnotationPage.self)
        XCTAssertNil(response.next)
        let groups = HighlightGroup.grouped(response)
        XCTAssertEqual(groups.map(\.id), ["synthetic-entry-12", "synthetic-entry-11"])
        XCTAssertEqual(groups[0].highlights.map(\.id), [88, 42])
        XCTAssertEqual(groups[0].highlights[0].notes.map(\.note), ["Check the original ferry route."])
        XCTAssertFalse(groups[0].highlights.contains { $0.id == 89 })
        XCTAssertEqual(HighlightGroup.grouped(response, matching: "FERRY ROUTE")[0].highlights.map(\.id), [88])
    }

    func testSearchResultResolvesParentPassageAcrossPages() throws {
        let response = try fixture("highlight-search", as: LibraryAnnotationPage.self)
        let groups = HighlightGroup.grouped(response)
        XCTAssertEqual(groups.first?.highlights.first?.id, 88)
        XCTAssertEqual(groups.first?.highlights.first?.anchor.quote.exact, "Past surveys will stay in the harbor office.")

        let saved = try JSONEncoder().encode(response)
        let decoded = try JSONDecoder().decode(LibraryAnnotationPage.self, from: saved)
        XCTAssertEqual(decoded.parents, response.parents)
    }

    func testSortsBriefingsAndDecodesReadState() throws {
        let items = try fixture("briefing-list", as: [BriefingSummary].self)
        let sorted = BriefingSummary.newestFirst(items)
        XCTAssertEqual(sorted.map(\.id), ["synthetic-evening", "synthetic-morning"])
        XCTAssertEqual(sorted.map(\.isRead), [true, false])
        XCTAssertEqual(sorted[1].headline, "The harbor survey")
        XCTAssertEqual(sorted[1].readStatus, "1 unread")
        for prefix in [
            "Paper morning | ", "Paper evening | ",
            "Paper morning briefing | ", "paper evening briefing | ",
            "Morning Paper Briefing | ", "Evening Paper Briefing | ",
        ] {
            let summary = BriefingSummary(id: "x", kind: .morning, subject: prefix + "Harbor update",
                                          createdAt: "2026-09-11T06:10:00.000Z", acknowledgedAt: nil,
                                          entryCount: 1, unreadCount: 1, missingCount: 0)
            XCTAssertEqual(summary.headline, "Harbor update", prefix)
        }
        let plain = BriefingSummary(id: "y", kind: .morning, subject: "Harbor update",
                                    createdAt: "2026-09-11T06:10:00.000Z", acknowledgedAt: nil,
                                    entryCount: 1, unreadCount: 1, missingCount: 0)
        XCTAssertEqual(plain.headline, "Harbor update")
    }

    @MainActor
    func testBriefingUsesStructuredContentAndPaperSourceLinks() throws {
        let original = try fixture("briefing-morning", as: BriefingDetail.self)
        let detail = try JSONDecoder().decode(BriefingDetail.self, from: JSONEncoder().encode(original))
        let server = try PaperServer("https://paper.example.org")
        let document = detail.document(server: server)
        XCTAssertEqual(document.title, "Morning briefing")
        XCTAssertTrue(document.body.contains(#"<ul class="sources">"#))
        XCTAssertTrue(document.body.contains("Field Notes · Unread"))
        XCTAssertTrue(document.body.contains("Field Notes · Read"))
        XCTAssertTrue(document.body.contains("<h2>A new chart for the harbor</h2>"))
        XCTAssertTrue(document.body.contains("href=\"https://paper.example.org/?entry=synthetic-entry-12\""))
        XCTAssertFalse(document.body.contains("Synthetic email"))

        let article = try XCTUnwrap(URL(string: "https://paper.example.org/feed/7/field-notes/a/42"))
        let defaultPort = try XCTUnwrap(URL(string: "HTTPS://paper.example.org:443/a/42"))
        let alternatePort = try XCTUnwrap(URL(string: "https://paper.example.org:8443/a/42"))
        let external = try XCTUnwrap(URL(string: "https://other.example.org/a/42"))
        XCTAssertEqual(PaperArticleLink(article, server: server), .number(42))
        XCTAssertEqual(PaperArticleLink(defaultPort, server: server), .number(42))
        XCTAssertNil(PaperArticleLink(alternatePort, server: server))
        XCTAssertNil(PaperArticleLink(external, server: server))
    }

    func testHighlightFeedQueryBatchesDistinctURLsWithinLimit() {
        let first = "https://example.org/one?a=1&b=2"
        let second = "https://example.org/two"
        let oversized = "https://example.org/" + String(repeating: "%e9", count: 2_000)
        let query = PaperAPI.highlightFeedQuery([first, first, oversized, second, #"https://example.org/"bad""#])
        XCTAssertEqual(query, "url:\"\(first)\" OR url:\"\(second)\"")
    }

    func testRefreshPrunesBriefingDetailsAndPreventsOldReaderFromSavingThem() async throws {
        let directory = URL.temporaryDirectory.appending(path: "Paper briefing test \(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let detail = try fixture("briefing-morning", as: BriefingDetail.self)
        let summaries = try fixture("briefing-list", as: [BriefingSummary].self)
        try await store.saveBriefingSummaries(summaries)
        try await store.saveBriefing(detail)
        let before: BriefingDetail? = try await store.libraryFeature("briefing:synthetic-morning")
        XCTAssertEqual(before?.summary.id, detail.summary.id)
        try await store.saveBriefingSummaries(summaries.filter { $0.id != detail.summary.id })
        let pruned: BriefingDetail? = try await store.libraryFeature("briefing:synthetic-morning")
        XCTAssertNil(pruned)
        try await store.saveBriefing(detail)
        let savedAgain: BriefingDetail? = try await store.libraryFeature("briefing:synthetic-morning")
        XCTAssertNil(savedAgain)
    }

    func testSavedReaderNotesUseLibraryFallbackAndClearWithDownloads() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let page = try fixture("highlight-search", as: LibraryAnnotationPage.self)
        try await store.saveLibraryFeature(page, as: "highlight-library")
        let entry = "synthetic-entry-12"
        let fallback = try await store.savedAnnotations(entry)
        XCTAssertEqual(fallback?.map(\.id), [90, 88])
        XCTAssertEqual(fallback?.last?.anchor, page.parents[88])
        try await store.saveLibraryFeature([LibraryAnnotation](), as: "annotations:" + entry)
        let cached = try await store.savedAnnotations(entry)
        XCTAssertEqual(cached, [])
        try await store.clear()
        let cleared = try await store.savedAnnotations(entry)
        XCTAssertNil(cleared)
    }

    func testHighlightFeedCacheEvictsOldestMetadata() async throws {
        let directory = URL.temporaryDirectory.appending(path: "Paper highlight feeds test \(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        try await store.saveHighlightFeedTitles(["old": "Old source"])
        let new = Dictionary(uniqueKeysWithValues: (1...500).map { ("entry-\($0)", "New source") })
        try await store.saveHighlightFeedTitles(new)
        let cached = try await store.highlightFeedTitles(for: Array(new.keys) + ["old"], navigation: [:])
        XCTAssertEqual(cached, new)
    }

    @MainActor
    func testOpeningLargeCachedHighlightsLeavesMainActorResponsive() async {
        let directory = URL.temporaryDirectory.appending(path: "Paper highlight responsiveness test \(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let offline = OfflineLibrary(directory: directory)
        let passage = String(repeating: "A survey of the harbor. ", count: 100)
        let anchor = PassageAnchor(body: .feed, quote: .init(exact: passage, prefix: "", suffix: ""),
                                   position: .init(start: 0, end: passage.utf16.count))
        let rows = (1...6_000).map { id in
            LibraryAnnotation(id: id, entryId: "article-\(id)", parentId: nil, anchor: anchor, note: "",
                              createdAt: "2026-09-11T12:00:00.000Z", title: "Survey \(id)", author: "",
                              publishedAt: "2026-09-10T12:00:00.000Z", url: nil)
        }
        await offline.saveLibraryFeature(LibraryAnnotationPage(items: rows, parents: [:], next: nil),
                                         as: "highlight-library")

        let clock = ContinuousClock()
        var lastTick = clock.now
        var longestGap = Duration.zero
        var ticks = 0
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled {
                do { try await clock.sleep(for: .milliseconds(20)) } catch { return }
                let now = clock.now
                longestGap = max(longestGap, lastTick.duration(to: now))
                lastTick = now
                ticks += 1
            }
        }
        let cached = await PreparedHighlights.cached(in: offline)
        longestGap = max(longestGap, lastTick.duration(to: clock.now))
        heartbeat.cancel()
        await heartbeat.value

        XCTAssertEqual(cached?.groups.count, rows.count)
        XCTAssertEqual(cached?.groups.first?.id, "article-6000")
        XCTAssertGreaterThan(ticks, 0)
        XCTAssertLessThan(longestGap, .milliseconds(200))
    }

    func testDecodesBriefingGenerationStatus() throws {
        let data = Data(#"{"status":"completed","kind":"morning","startedAt":"2026-09-11T06:00:00.000Z","jobId":"synthetic-job","finishedAt":"2026-09-11T06:10:00.000Z","briefingId":"synthetic-morning"}"#.utf8)
        let job = try JSONDecoder().decode(BriefingJob.self, from: data)
        XCTAssertEqual(job.status, .completed)
        XCTAssertEqual(job.kind, .morning)
        XCTAssertEqual(job.briefingId, "synthetic-morning")
    }

    private func fixture<Value: Decodable>(_ name: String, as type: Value.Type) throws -> Value {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        return try JSONDecoder().decode(type, from: Data(contentsOf: url))
    }
}
