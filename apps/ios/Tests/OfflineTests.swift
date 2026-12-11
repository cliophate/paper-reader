import Foundation
import XCTest
@testable import Paper

final class OfflineTests: XCTestCase {
    @MainActor
    func testRebuildAppliesDeletionsAndLabelReplacement() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try OfflineStore(directory: directory)
        let keep = entry("keep", time: 20)
        let remove = entry("remove", time: 10, starred: true)
        try rebuild(store, entries: [keep, remove])
        try store.saveArticle(article(keep), cap: 500)
        try store.saveArticle(article(remove), cap: 500)

        let changes = try page(time: 125, entries: """
            {"id":"keep","feedId":"feed","linkNumber":20,"read":true,"starred":false,
             "stateRevision":2,"modifiedAtMs":123,"labelIds":[4]}
            """, deleted: #""remove""#, labels: #"{"id":4,"title":"Fieldwork"}"#)
        try store.apply(changes, etag: "one", after: XCTUnwrap(store.checkpoint()))
        XCTAssertTrue(try XCTUnwrap(store.entries(in: .all, feedIDs: ["feed"], limit: 10).first).read)
        XCTAssertEqual(try store.article("keep")?.labels.map(\.title), ["Fieldwork"])
        XCTAssertNil(try store.article("remove"))
        XCTAssertTrue(try store.entries(in: .starred, feedIDs: [], limit: 10).isEmpty)

        try store.apply(page(time: 130), etag: nil, after: XCTUnwrap(store.checkpoint()))
        XCTAssertEqual(try store.labels(), [])
        XCTAssertEqual(try store.article("keep")?.labels.count, 0)
    }

    @MainActor
    func testSyncResetsAndContinuesFromServerClockWithTiedPagesAnd304() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try OfflineStore(directory: directory)
        let stale = entry("stale", time: 10)
        try rebuild(store, entries: [stale])
        try store.saveArticle(article(stale), cap: 500)
        try store.enqueue(stale, operation: .star)

        let current = entry("current", time: 20, read: true)
        let transport = FixtureTransport(
            changes: [
                .page(try page(time: 200, reset: true), etag: nil),
                .page(try page(time: 225, cursor: 210, link: 20, more: true, entries: """
                    {"id":"current","feedId":"feed","linkNumber":20,"read":true,"starred":false,
                     "stateRevision":1,"modifiedAtMs":210,"labelIds":[]}
                    """), etag: "page"),
                .page(try page(time: 230, cursor: 210, link: 21, more: true), etag: "second-page"),
                .page(try page(time: 230), etag: "finished"),
                .notModified
            ], library: [current], states: ["stale": OfflineState(read: false, starred: true, stateRevision: 2)])
        let library = OfflineLibrary(directory: directory)
        library.updateNavigation(navigation)
        let synced = await library.refresh(api: transport)
        XCTAssertTrue(synced, library.issue ?? "")
        XCTAssertNil(try store.article("stale"))
        XCTAssertEqual(try library.entries(in: .all, limit: 10).map(\.id), ["current"])
        XCTAssertEqual(try store.checkpoint()?.cursor, SyncCursor(time: 230))
        XCTAssertEqual(try store.checkpoint()?.etag, "finished")
        XCTAssertEqual(library.pendingCount, 0)
        let unchanged = await library.refresh(api: transport)
        XCTAssertTrue(unchanged, library.issue ?? "")
        XCTAssertEqual(try store.checkpoint()?.cursor, SyncCursor(time: 230))
        XCTAssertEqual(try store.checkpoint()?.etag, "finished")
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.cursor), [
            .init(time: 100), .init(time: 200), .init(time: 210, link: 20), .init(time: 210, link: 21), .init(time: 230)
        ])
        XCTAssertEqual(requests.map(\.etag), [nil, nil, nil, nil, "finished"])
    }

    @MainActor
    func testEvictionKeepsStarsAndNewestUnreadUnderBothLimits() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try OfflineStore(directory: directory)
        let starred = entry("star", time: 5, read: true, starred: true)
        let old = entry("old", time: 10)
        let newer = entry("new", time: 15)
        let newest = entry("newest", time: 20)
        try rebuild(store, entries: [newest, newer, old, starred])
        for item in [starred, old, newer, newest] { try store.saveArticle(article(item), cap: 3) }
        XCTAssertEqual(try store.usage().articles, 3)
        XCTAssertFalse(try store.downloaded(old.id))
        XCTAssertTrue(try store.downloaded(newer.id))

        let budget = Int64(try JSONEncoder().encode(article(newest)).count + JSONEncoder().encode(article(starred)).count)
        try store.prune(cap: 3, byteLimit: budget)
        XCTAssertEqual(try store.usage().articles, 2)
        XCTAssertTrue(try store.downloaded(starred.id))
        XCTAssertTrue(try store.downloaded(newest.id))
        XCTAssertFalse(try store.downloaded(newer.id))

        try store.prune(cap: 0, byteLimit: 1)
        XCTAssertTrue(try store.downloaded(starred.id))
        XCTAssertEqual(try store.usage().articles, 1)

        try store.enqueue(newest, operation: .star)
        try store.saveArticle(article(newest), cap: 1)
        XCTAssertFalse(try store.downloaded(newest.id))
        XCTAssertTrue(try store.downloaded(starred.id))
    }

    @MainActor
    func testQueuedEditsSurviveRelaunchRetryAndRevisionConflict() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try OfflineStore(directory: directory)
        let original = entry("current", time: 20)
        try rebuild(store, entries: [original])
        try store.saveNavigation(navigation)
        try store.enqueue(original, operation: .read)
        try store.enqueue(original, operation: .star)
        XCTAssertTrue(try store.projected(original).read)
        XCTAssertTrue(try store.projected(original).starred)

        let transport = FixtureTransport(
            changes: [.page(try page(time: 101), etag: "finished"), .notModified, .notModified],
            library: [original], states: [original.id: OfflineState(read: false, starred: false, stateRevision: 1)],
            writes: [
                .failure(.server(503, nil)),
                .success(.saved(OfflineState(read: true, starred: false, stateRevision: 2))),
                .success(.conflict(OfflineState(read: false, starred: false, stateRevision: 3)))
            ])
        let library = OfflineLibrary(directory: directory)
        XCTAssertEqual(library.pendingCount, 2)
        let first = await library.refresh(api: transport)
        XCTAssertTrue(first, library.issue ?? "")
        XCTAssertEqual(try store.queueHeads().first?.retry?.attempts, 1)

        let restored = OfflineLibrary(directory: directory)
        let tooEarly = await restored.refresh(api: transport)
        XCTAssertTrue(tooEarly, restored.issue ?? "")
        XCTAssertEqual(restored.pendingCount, 2)
        let replayed = await restored.refresh(api: transport, expedite: true)
        XCTAssertTrue(replayed, restored.issue ?? "")
        XCTAssertEqual(restored.pendingCount, 0)
        XCTAssertNotNil(restored.notice)
        XCTAssertFalse(try store.projected(original).read)
        XCTAssertFalse(try store.projected(original).starred)
        let writes = await transport.expectedRevisions
        XCTAssertEqual(writes, [1, 1, 2])
        XCTAssertNotNil(try OfflineStore(directory: directory).notice())
    }

    @MainActor
    func testUnsupportedServerKeepsOnlineMode() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = OfflineLibrary(directory: directory)
        let refreshed = await library.refresh(api: FixtureTransport(changes: [.unsupported], library: []))
        XCTAssertTrue(refreshed)
        XCTAssertEqual(library.supported, false)
        XCTAssertFalse(library.hasLocalLists)
    }

    @MainActor
    func testRebuildStopsAtEachWindowLimit() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let unread = (1...5_200).map { entry("unread-\($0)", time: Int64($0)) }
        let stars = (1...2_200).map { entry("star-\($0)", time: Int64($0), read: true, starred: true) }
        let read = (1...650).map { entry("read-\($0)", time: Int64(10_000 + $0), read: true) }
        let transport = FixtureTransport(
            changes: [.page(try page(time: 100), etag: nil), .page(try page(time: 101), etag: nil)],
            library: unread + stars + read, order: "oldest"
        )
        let library = OfflineLibrary(directory: directory, window: OfflineWindow(articleRequests: 0))
        library.updateNavigation(navigation)
        let synced = await library.refresh(api: transport)
        XCTAssertTrue(synced, library.issue ?? "")
        let all = try library.entries(in: .all, limit: 6_000)
        XCTAssertEqual(all.filter { !$0.read }.count, 5_000)
        XCTAssertEqual(all.filter(\.read).count, 500)
        XCTAssertTrue(all.contains { $0.id == "unread-5200" })
        XCTAssertFalse(all.contains { $0.id == "unread-200" })
        XCTAssertTrue(all.contains { $0.id == "read-650" })
        XCTAssertFalse(all.contains { $0.id == "read-150" })
        let starred = try library.entries(in: .starred, limit: 3_000)
        XCTAssertEqual(starred.count, 2_000)
        XCTAssertTrue(starred.contains { $0.id == "star-2200" })
        let requests = await transport.listRequests
        XCTAssertEqual(requests, 33, "30 pages plus one order probe for each window")
    }

    @MainActor
    func testBulkChangesToUnknownReadEntriesUseNoArticleRequests() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let window = OfflineWindow(unread: 5, starred: 5, recentRead: 2)
        let store = try OfflineStore(directory: directory, window: window)
        let latest = entry("latest", time: 10_000, read: true)
        let next = entry("next", time: 9_000, read: true)
        let newRead = entry("new-read", time: 11_000, read: true)
        try rebuild(store, entries: [latest, next])

        let pages: [ChangeResult] = try (1...5).map { index in
            let rows = try (1...500).map { row in
                try change(entry("old-\(index)-\(row)", time: Int64(row), read: true))
            }.joined(separator: ",")
            return .page(try page(time: 200, cursor: Int64(100 + index), link: Int64(index),
                                  more: index < 5, entries: rows), etag: nil)
        }
        let transport = FixtureTransport(changes: pages, library: [newRead, latest, next])
        let library = OfflineLibrary(directory: directory, window: window)
        library.updateNavigation(navigation)
        let synced = await library.refresh(api: transport)
        XCTAssertTrue(synced, library.issue ?? "")
        XCTAssertEqual(try library.entries(in: .all, limit: 10).map(\.id), ["new-read", "latest"])
        XCTAssertTrue(try store.missingSummaries(limit: 10).isEmpty)
        let articleRequests = await transport.articleRequests
        let listRequests = await transport.listRequests
        XCTAssertEqual(articleRequests, [])
        XCTAssertEqual(listRequests, 1)
    }

    @MainActor
    func testWindowPruningKeepsPendingEditsAndStars() throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try OfflineStore(directory: directory, window: OfflineWindow(recentRead: 1))
        let newest = entry("newest", time: 50, read: true)
        let stale = entry("stale", time: 20)
        let pending = entry("pending", time: 10)
        let star = entry("star", time: 5, read: true, starred: true)
        try rebuild(store, entries: [newest, stale, pending, star])
        try store.saveArticle(article(star), cap: 500)
        try store.enqueue(pending, operation: .read)

        let rows = [stale, pending].map { original in
            entry(original.id, time: original.timestamp, read: true)
        }
        let changes = try page(time: 125, entries: rows.map(change).joined(separator: ","))
        try store.apply(changes, etag: nil, after: XCTUnwrap(store.checkpoint()))
        XCTAssertEqual(try store.entries(in: .all, feedIDs: ["feed"], limit: 10).map(\.id), ["newest", "pending"])
        XCTAssertEqual(try store.entries(in: .starred, feedIDs: [], limit: 10).map(\.id), ["star"])
        XCTAssertTrue(try store.downloaded("star"))
        XCTAssertEqual(try store.edits().map(\.entryID), ["pending"])
    }

    @MainActor
    func testHydrationBudgetResumesOnNextSync() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let window = OfflineWindow(articleRequests: 3)
        let store = try OfflineStore(directory: directory, window: window)
        try rebuild(store, entries: [])
        let arrivals = (1...7).map { entry("new-\($0)", time: Int64($0)) }
        let update = try page(time: 200, entries: arrivals.map(change).joined(separator: ","))
        let transport = FixtureTransport(changes: [.page(update, etag: "caught-up"), .notModified],
                                         library: arrivals)
        let library = OfflineLibrary(directory: directory, window: window)
        library.updateNavigation(navigation)
        let first = await library.refresh(api: transport)
        XCTAssertTrue(first, library.issue ?? "")
        let firstRequests = await transport.articleRequests
        XCTAssertEqual(firstRequests.sorted(), ["new-5", "new-6", "new-7"])
        XCTAssertEqual(try store.missingSummaries(limit: 10).count, 4)
        let second = await library.refresh(api: transport)
        XCTAssertTrue(second, library.issue ?? "")
        let secondRequests = await transport.articleRequests
        XCTAssertEqual(secondRequests.sorted(), ["new-2", "new-3", "new-4", "new-5", "new-6", "new-7"])
        XCTAssertEqual(try store.missingSummaries(limit: 10), ["new-1"])
    }

    private func entry(_ id: String, time: Int64, read: Bool = false, starred: Bool = false) -> Entry {
        Entry(id: id, feedId: "feed", feedTitle: "Field Notes", feedUrl: "", title: id, displayTitle: nil,
              excerpt: "", timestamp: time, read: read, starred: starred, readingMinutes: 1,
              linkNumber: time, stateRevision: 1, modifiedAtMs: time)
    }

    private func article(_ entry: Entry) -> Article {
        Article(summary: entry, author: "", url: "https://notes.example.org", contentHtml: "<p>Example article</p>",
                fullText: false, labels: [])
    }

    private var navigation: NavigationSnapshot {
        NavigationSnapshot(unread: 0, starred: 0, folders: [],
                           uncategorized: [Feed(id: "feed", title: "Field Notes", url: "", unread: 0)], savedViews: [])
    }

    private func temporaryDirectory() -> URL {
        URL.temporaryDirectory.appending(path: "Paper offline test \(UUID())", directoryHint: .isDirectory)
    }

    @MainActor
    private func rebuild(_ store: OfflineStore, entries: [Entry]) throws {
        try store.startRebuild(page(time: 100))
        try store.rebuild(EntryPage(items: entries, continuation: "", order: "newest"), at: XCTUnwrap(store.checkpoint()))
        try store.rebuild(EntryPage(items: entries, continuation: "", order: "newest"), at: XCTUnwrap(store.checkpoint()))
        try store.rebuild(EntryPage(items: entries, continuation: "", order: "newest"), at: XCTUnwrap(store.checkpoint()))
    }

    private func change(_ entry: Entry) throws -> String {
        let bytes = try JSONSerialization.data(withJSONObject: [
            "id": entry.id, "feedId": entry.feedId, "linkNumber": entry.timestamp, "read": entry.read,
            "starred": entry.starred, "stateRevision": 2, "modifiedAtMs": 101, "labelIds": []
        ])
        return String(decoding: bytes, as: UTF8.self)
    }

    private func page(
        time: Int64, cursor: Int64? = nil, link: Int64 = 0, more: Bool = false, reset: Bool = false,
        entries: String = "", deleted: String = "", labels: String = ""
    ) throws -> ChangePage {
        try JSONDecoder().decode(ChangePage.self, from: Data("""
            {"serverTimeMs":\(time),"cursor":\(cursor ?? time),"cursorLinkNumber":\(link),"hasMore":\(more),
             "reset":\(reset),"entries":[\(entries)],"deletedEntryIds":[\(deleted)],"labels":[\(labels)]}
            """.utf8))
    }
}

private actor FixtureTransport: OfflineTransport {
    struct Request: Sendable { let cursor: SyncCursor?; let etag: String? }
    private var changes: [ChangeResult]
    private let library: [Entry]
    private let order: String
    private var states: [String: OfflineState]
    private var writes: [Result<MutationResult, PaperError>]
    private(set) var requests: [Request] = []
    private(set) var expectedRevisions: [Int64?] = []
    private(set) var listRequests = 0
    private(set) var articleRequests: [String] = []

    init(changes: [ChangeResult], library: [Entry], states: [String: OfflineState] = [:],
         writes: [Result<MutationResult, PaperError>] = [], order: String = "newest") {
        self.changes = changes
        self.library = library
        self.states = states
        self.writes = writes
        self.order = order
    }

    func navigation(etag: String?) async throws -> PaperAPI.NavigationResult { .notModified }

    func changes(after cursor: SyncCursor?, etag: String?) async throws -> ChangeResult {
        requests.append(Request(cursor: cursor, etag: etag))
        guard !changes.isEmpty else { throw PaperError.invalidResponse }
        return changes.removeFirst()
    }

    func entries(in stream: Paper.Stream, matching search: String, after continuation: String, limit: Int?,
                 unread: Bool, reverse: Bool) async throws -> EntryPage {
        listRequests += 1
        let newest = (order == "newest") != reverse
        let entries = library.filter {
            (stream != .starred || $0.starred) && (!unread || !$0.read) && (search != "is:read" || $0.read)
        }.sorted { newest ? $0.timestamp > $1.timestamp : $0.timestamp < $1.timestamp }
        let offset = Int(continuation) ?? 0
        let items = Array(entries.dropFirst(offset).prefix(limit ?? 250))
        let next = offset + items.count < entries.count ? String(offset + items.count) : ""
        return EntryPage(items: reverse ? Array(items.reversed()) : items, continuation: reverse ? "" : next,
                         order: order, previousContinuation: reverse ? next : nil)
    }

    func article(_ id: String) async throws -> Article {
        articleRequests.append(id)
        guard let entry = library.first(where: { $0.id == id }) else { throw PaperError.server(404, nil) }
        return Article(summary: entry, author: "", url: "https://notes.example.org", contentHtml: "<p>Example article</p>",
                       fullText: false, labels: [])
    }

    func offlineState(_ id: String) async throws -> OfflineState? { states[id] }

    func update(_ id: String, operation: ArticleOperation, expecting base: OfflineState) async throws -> MutationResult {
        expectedRevisions.append(base.stateRevision)
        guard !writes.isEmpty else { throw PaperError.invalidResponse }
        let result = try writes.removeFirst().get()
        switch result {
        case let .saved(state), let .conflict(state): states[id] = state
        case .missing: states[id] = nil
        }
        return result
    }
}
