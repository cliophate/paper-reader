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
        try store.rebuild(EntryPage(items: [], continuation: "", order: "newest"), at: XCTUnwrap(store.checkpoint()))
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
    private var states: [String: OfflineState]
    private var writes: [Result<MutationResult, PaperError>]
    private(set) var requests: [Request] = []
    private(set) var expectedRevisions: [Int64?] = []

    init(changes: [ChangeResult], library: [Entry], states: [String: OfflineState] = [:],
         writes: [Result<MutationResult, PaperError>] = []) {
        self.changes = changes
        self.library = library
        self.states = states
        self.writes = writes
    }

    func changes(after cursor: SyncCursor?, etag: String?) async throws -> ChangeResult {
        requests.append(Request(cursor: cursor, etag: etag))
        guard !changes.isEmpty else { throw PaperError.invalidResponse }
        return changes.removeFirst()
    }

    func entries(in stream: Paper.Stream, matching search: String, after continuation: String, limit: Int?) async throws -> EntryPage {
        EntryPage(items: stream == .starred ? library.filter(\.starred) : library, continuation: "", order: "newest")
    }

    func article(_ id: String) async throws -> Article {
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
