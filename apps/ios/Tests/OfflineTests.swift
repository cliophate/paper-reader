import Foundation
import XCTest
@testable import Paper

final class OfflineTests: XCTestCase {
    @MainActor
    func testFullTextSurvivesAutoReadAndLateFeedDownloadWithinCacheLimits() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let item = entry("story", time: 20)
        let feed = article(item)
        let full = feed.replacingContent(with: FullArticle(contentHtml: "<p>Whole article</p>", byline: "Writer",
                                                          excerpt: "Whole", readingMinutes: 4))
        try await rebuild(store, entries: [item])
        try await store.enqueue(item, operation: .read)
        assertValue(try await store.cacheOpened(full), true)
        try await store.saveArticle(feed, cap: 500)
        let reopened = OfflineStore(directory: directory)
        let saved = try await reopened.article(item.id)
        XCTAssertEqual(saved?.content, full.content)
        XCTAssertEqual(saved?.feedVersion?.content, feed.content)
        XCTAssertEqual(saved?.fullText, true)
        try await reopened.prune(cap: 0)
        assertValue(try await reopened.downloaded(item.id), false)
    }

    @MainActor
    func testReadingPositionSurvivesReopeningTheStoreAndClearingDownloads() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        var story = entry("progress", time: 20)
        story.readingPosition = 0.2
        story.lastReadAt = "2026-01-02T00:00:00.000Z"
        let original = try await store.readingPosition(story, article: story)
        XCTAssertEqual(original, 0.2)
        try await store.savePosition(0.7, for: story.id)
        let reopened = OfflineStore(directory: directory)
        let local = try await reopened.readingPosition(story, article: story)
        XCTAssertEqual(local, 0.7)
        try await reopened.clear()
        let pending = try await reopened.readingPosition(story, article: story)
        XCTAssertEqual(pending, 0.7)
        story.readingPosition = 0.4
        story.lastReadAt = "2026-01-03T00:00:00.000Z"
        let newer = try await reopened.readingPosition(story, article: story)
        XCTAssertEqual(newer, 0.4)
    }

    @MainActor
    func testLivePageKeepsASelectionFromTheCachedPreview() {
        let open = entry("open", time: 20)
        let other = entry("other", time: 10)
        for story in [open, entry("open", time: 20, read: true)] {
            let result = StoryListModel.preservingSelection(story.id, from: [other, story], in: [other])
            XCTAssertEqual(result, [other, story])
            XCTAssertEqual(StoryListModel.preservingSelection(story.id, from: result, in: []), [story])
            XCTAssertEqual(StoryListModel.preservingSelection(story.id, from: result, in: [open]), [open])
            XCTAssertEqual(StoryListModel.preservingSelection(nil, from: result, in: [other]), [other])
        }
    }

    @MainActor
    func testLivePageOwnsPaginationAfterTheOfflinePreview() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let cached = entry("cached", time: 20)
        let first = entry("first", time: 30)
        let second = entry("second", time: 10)
        try await rebuild(store, entries: [cached])
        let offline = OfflineLibrary(directory: directory)
        await offline.open()
        let api = FixtureTransport(changes: [], library: [first, second], pageSize: 1)
        let filter = StoryFilter(stream: .feed("feed"), query: "")
        let stories = StoryListModel()

        await api.onNextPage {
            XCTAssertEqual(stories.entries, [cached])
            XCTAssertTrue(stories.loading)
            XCTAssertNil(stories.nextPage)
            await stories.reloadLocal(offline, filter: filter)
        }
        await stories.reset(to: filter, api: api, offline: offline, onExpired: { XCTFail() })
        let oldPage = try XCTUnwrap(stories.nextPage)
        XCTAssertEqual(stories.entries, [first])

        // A refresh replaces the list before a row's queued pagination task starts.
        // The replacement can use the same cursor as the page it superseded.
        await stories.reloadCurrent(api: api, offline: offline, onExpired: { XCTFail() })
        await stories.loadNextPage(oldPage, api: api, offline: offline, filter: filter, onExpired: { XCTFail() })
        XCTAssertEqual(stories.entries, [first])

        let livePage = try XCTUnwrap(stories.nextPage)
        await stories.loadNextPage(livePage, api: api, offline: offline, filter: filter, onExpired: { XCTFail() })
        await stories.reloadLocal(offline, filter: filter)
        XCTAssertEqual(stories.entries, [first, second])
        XCTAssertTrue(stories.confirmedPage)
        XCTAssertFalse(stories.showingLocal)
    }

    @MainActor
    func testOpenStoryUpdatesReadStateBeforePersistenceAndAcrossRefresh() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        // The live story hasn't reached the downloaded window yet.
        try await rebuild(store, entries: [])
        let feed = Feed(id: "feed", title: "Test", url: "", unread: 2)
        let folder = Folder(id: "folder", title: "Test", unread: 2, feeds: [feed])
        let labels = [SyncLabel(id: 5, title: "Maps", count: 4, unreadCount: 2),
                      SyncLabel(id: 7, title: "Other", count: 1, unreadCount: 1)]
        let navigation = NavigationSnapshot(unread: 2, starred: 0, folders: [folder], uncategorized: [],
                                            savedViews: [], labels: labels)
        try await store.saveNavigation(navigation)
        let offline = OfflineLibrary(directory: directory)
        await offline.open()
        var story = entry("open", time: 20)
        story.labels = [Article.Label(title: "Maps", id: 5)]
        let api = FixtureTransport(changes: [], library: [story])
        let filter = StoryFilter(stream: .all, query: "", readFilter: .unread)
        let stories = StoryListModel()
        await stories.reset(to: filter, api: api, offline: offline, onExpired: { XCTFail() })
        stories.selection = story.id

        @MainActor func check(read: Bool) throws {
            XCTAssertEqual(stories.selected?.read, read)
            XCTAssertEqual(stories.selected?.readSymbol, read ? "circle" : "circle.fill")
            XCTAssertEqual(stories.selected?.readActionTitle, read ? "Mark unread" : "Mark read")
            let row = try XCTUnwrap(stories.entries.first)
            XCTAssertEqual(stories.displayed(row).read, read)
            let sidebar = try XCTUnwrap(stories.sidebar(offline.navigation))
            XCTAssertEqual(sidebar.unread, read ? 1 : 2)
            XCTAssertEqual(sidebar.folders.first?.unread, sidebar.unread)
            XCTAssertEqual(sidebar.folders.first?.feeds.first?.unread, sidebar.unread)
            XCTAssertEqual(sidebar.unreadCount(in: .label(5)), sidebar.unread)
            XCTAssertEqual(sidebar.unreadCount(in: .label(7)), 1)
            XCTAssertEqual(sidebar.labels?.first?.count, 4)
        }

        try check(read: false)
        let saved = await stories.update(story, operation: .read, onExpired: { XCTFail() }) {
            try check(read: true)
            await stories.load(api: api, offline: offline, filter: filter, replacing: true, onExpired: { XCTFail() })
            try check(read: true)
            try await offline.enqueue(story, operation: .read)
        }
        XCTAssertTrue(saved)
        await stories.reloadLocal(offline, filter: filter)
        try check(read: true)
        let current = try XCTUnwrap(stories.selected)
        let failed = await stories.update(current, operation: .unread, onExpired: { XCTFail() }) {
            try check(read: false)
            throw PaperError.unreachable
        }
        XCTAssertFalse(failed)
        try check(read: true)
    }

    @MainActor
    func testMarkAllProjectsTheWholeFolderAndRollsBackOnFailure() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let offline = OfflineLibrary(directory: directory)
        let unread = entry("first", time: 20)
        let other = entry("second", time: 10)
        let api = FixtureTransport(changes: [], library: [unread, other], pageSize: 1)
        let filter = StoryFilter(stream: .category("design"), query: "", readFilter: .unread)
        let feed = Feed(id: "feed", title: "Test", url: "", unread: 2)
        let outside = Feed(id: "outside", title: "Tides", url: "", unread: 4)
        let folder = Folder(id: "design", title: "Design", unread: 2, feeds: [feed])
        let navigation = NavigationSnapshot(unread: 6, starred: 0, folders: [folder], uncategorized: [outside], savedViews: [])
        let stories = StoryListModel()
        await stories.reset(to: filter, api: api, offline: offline, onExpired: { XCTFail() })
        stories.selection = unread.id
        do {
            _ = try await stories.markAll(in: filter, navigation: navigation) {
                XCTAssertTrue(stories.hasMore)
                XCTAssertEqual(stories.selected?.read, true)
                XCTAssertEqual(stories.sidebar(navigation)?.unread, 4)
                XCTAssertEqual(stories.sidebar(navigation)?.folders.first?.unread, 0)
                XCTAssertEqual(stories.sidebar(navigation)?.uncategorized, [outside])
                await stories.load(api: api, offline: offline, filter: filter, replacing: false, onExpired: { XCTFail() })
                XCTAssertTrue(stories.displayed(other).read)
                throw PaperError.unreachable
            }
            XCTFail("Expected the server failure")
        } catch PaperError.unreachable {}
        XCTAssertFalse(stories.markingAll)
        XCTAssertEqual(stories.selected, unread)
        XCTAssertEqual(stories.displayed(other), other)
        XCTAssertEqual(stories.sidebar(navigation), navigation)
        XCTAssertNil(stories.receipt)

        let receipt = try await stories.markAll(in: filter, navigation: navigation) {
            PaperAPI.ReadReceipt(count: 2, undoToken: "undo", ids: nil)
        }
        XCTAssertEqual(receipt.undoToken, "undo")
        XCTAssertEqual(stories.sidebar(navigation)?.unread, 4)
        stories.finishCountRefresh(receipt.id)
        XCTAssertEqual(stories.sidebar(navigation), navigation)
        XCTAssertTrue(stories.entries.allSatisfy(\.read))
        XCTAssertTrue(stories.caughtUp(in: filter, online: true))
    }

    @MainActor
    func testNextFolderKeepsSortAndSkipsEmptyProjectedPages() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let offline = OfflineLibrary(directory: directory)
        let folder = Folder(id: "design", title: "Design", unread: 0, feeds: [])
        let navigation = NavigationSnapshot(unread: 0, starred: 2, folders: [folder], uncategorized: [], savedViews: [])
        let rows = [entry("plain", time: 1), entry("older", time: 2, starred: true), entry("newer", time: 3, starred: true)]
        let api = FixtureTransport(changes: [], library: rows, order: "oldest", pageSize: 1)
        let filter = StoryFilter(stream: .view("saved"), query: "", readFilter: .starred)
        let request = try XCTUnwrap(FolderRequest(current: "last", filter: filter, navigation: navigation, stars: nil, online: true))
        let page = await request.load(api: api, offline: offline, onExpired: { XCTFail() })
        XCTAssertEqual(page?.filter, StoryFilter(stream: .category("design"), query: "", readFilter: .starred))
        XCTAssertEqual(page?.first.id, "older")
        XCTAssertEqual(page?.stories.entries, [rows[1]])
        XCTAssertEqual(page?.stories.order, "oldest")
        XCTAssertEqual(page?.stories.hasMore, true)
        XCTAssertNil(page?.stories.selection)
    }

    @MainActor
    func testReadFiltersPinOnlyTheOpenArticleUntilTheStreamChanges() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let offline = OfflineLibrary(directory: directory)
        let open = entry("open", time: 20, read: true)
        let star = entry("star", time: 10, starred: true)
        let api = FixtureTransport(changes: [], library: [open, star])
        let stories = StoryListModel()
        let all = StoryFilter(stream: .all, query: "")
        await stories.reset(to: all, api: api, offline: offline, onExpired: { XCTFail() })
        stories.selection = open.id
        for state in [ReadFilter.unread, .starred, .read, .all] {
            await api.onNextPage {
                XCTAssertEqual(stories.selected, open, "The reader must stay mounted during the request")
            }
            let filter = StoryFilter(stream: .all, query: "", readFilter: state)
            await stories.reset(to: filter, api: api, offline: offline, onExpired: { XCTFail() })
            XCTAssertEqual(stories.selected, open)
            XCTAssertEqual(stories.entries, state == .read ? [open] : [open, star])
        }

        let unread = StoryFilter(stream: .all, query: "", readFilter: .unread)
        let empty = FixtureTransport(changes: [], library: [open])
        await stories.reset(to: unread, api: empty, offline: offline, onExpired: { XCTFail() })
        XCTAssertTrue(stories.caughtUp(in: unread, online: true))
        XCTAssertEqual(stories.selected, open)
        await stories.reset(to: all, api: api, offline: offline, onExpired: { XCTFail() })
        XCTAssertEqual(stories.selected, open)
        let feed = StoryFilter(stream: .feed("feed"), query: "")
        await stories.reset(to: feed, api: api, offline: offline, onExpired: { XCTFail() })
        XCTAssertNil(stories.selection)
    }

    @MainActor
    func testPinSurvivesOfflineFilterChangeAndDropsAfterNext() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let open = entry("open", time: 20, read: true)
        let other = entry("other", time: 10)
        try await rebuild(store, entries: [open, other])
        let offline = OfflineLibrary(directory: directory)
        await offline.open()
        let api = FixtureTransport(changes: [], library: [], unreachable: true)
        let stories = StoryListModel()
        let all = StoryFilter(stream: .feed("feed"), query: "")
        await stories.reset(to: all, api: api, offline: offline, onExpired: { XCTFail() })
        stories.selection = open.id
        let unread = StoryFilter(stream: .feed("feed"), query: "", readFilter: .unread)
        await stories.reset(to: unread, api: api, offline: offline, onExpired: { XCTFail() })
        XCTAssertEqual(stories.selected?.id, open.id)
        XCTAssertEqual(stories.entries.map(\.id), [open.id, other.id])
        await stories.move(by: 1, api: api, offline: offline, filter: unread, onExpired: { XCTFail() })
        XCTAssertEqual(stories.selected?.id, other.id)
        XCTAssertEqual(stories.entries.map(\.id), [other.id])
    }

    @MainActor
    func testUnreadNavigationKeepsRowsEvenWhenTheWriteFinishesAfterNext() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let offline = OfflineLibrary(directory: directory)
        let rows = [entry("first", time: 30), entry("second", time: 20), entry("third", time: 10)]
        let api = FixtureTransport(changes: [], library: rows)
        let filter = StoryFilter(stream: .all, query: "", readFilter: .unread)
        let stories = StoryListModel()
        await stories.reset(to: filter, api: api, offline: offline, onExpired: { XCTFail() })
        stories.selection = rows[0].id
        let saved = await stories.update(rows[0], operation: .read, onExpired: { XCTFail() }) {
            await stories.move(by: 1, api: api, offline: offline, filter: filter, onExpired: { XCTFail() })
        }
        XCTAssertTrue(saved)
        XCTAssertEqual(stories.selected?.id, rows[1].id)
        stories.applyRead(true, to: ["second", "third"])
        XCTAssertEqual(stories.entries.map(\.read), [true, true, true])
        XCTAssertTrue(stories.caughtUp(in: filter, online: true))
        await stories.move(by: -1, api: api, offline: offline, filter: filter, onExpired: { XCTFail() })
        XCTAssertEqual(stories.selected?.id, rows[0].id)
        XCTAssertEqual(stories.selected?.read, true)
        stories.applyRead(false, to: ["second", "third"])
        XCTAssertEqual(stories.entries.map(\.read), [true, false, false])
        XCTAssertFalse(stories.caughtUp(in: filter, online: true))
        stories.selection = rows[1].id
        let refreshed = FixtureTransport(changes: [], library: Array(rows.dropFirst()))
        await stories.reloadCurrent(api: refreshed, offline: offline, onExpired: { XCTFail() })
        XCTAssertEqual(stories.selection, "second")
        XCTAssertEqual(stories.entries.map(\.id), ["second", "third"])
    }

    @MainActor
    func testOfflineReadsStayUntilRefreshAndDoNotReappearOnReconnect() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let rows = [entry("first", time: 30), entry("second", time: 20)]
        try await rebuild(store, entries: rows)
        let offline = OfflineLibrary(directory: directory)
        await offline.open()
        let unavailable = FixtureTransport(changes: [], library: rows, unreachable: true)
        let filter = StoryFilter(stream: .feed("feed"), query: "", readFilter: .unread)
        let stories = StoryListModel()
        await stories.reset(to: filter, api: unavailable, offline: offline, onExpired: { XCTFail() })
        XCTAssertTrue(stories.showingLocal)
        XCTAssertFalse(offline.isOnline)
        for row in rows {
            stories.selection = row.id
            let saved = await stories.update(row, operation: .read, onExpired: { XCTFail() }) {
                try await offline.enqueue(row, operation: .read)
            }
            XCTAssertTrue(saved)
        }
        await stories.reloadLocal(offline, filter: filter)
        XCTAssertEqual(stories.entries.map(\.read), [true, true])
        let live = FixtureTransport(changes: [], library: rows)
        await stories.load(api: live, offline: offline, filter: filter, replacing: true, onExpired: { XCTFail() })
        XCTAssertEqual(stories.entries.map(\.id), ["first", "second"])
        await stories.reloadCurrent(api: unavailable, offline: offline, onExpired: { XCTFail() })
        XCTAssertEqual(stories.entries.map(\.id), ["second"])
        XCTAssertEqual(stories.selected?.id, "second")
        stories.selection = nil
        XCTAssertFalse(stories.caughtUp(in: filter, online: false))
        await stories.reloadCurrent(api: live, offline: offline, onExpired: { XCTFail() })
        XCTAssertTrue(stories.entries.isEmpty)
        XCTAssertTrue(stories.caughtUp(in: filter, online: true))
        XCTAssertFalse(stories.caughtUp(in: filter, online: false))
        let search = StoryFilter(stream: .all, query: "charts", readFilter: .unread)
        let empty = FixtureTransport(changes: [], library: [])
        await stories.reset(to: search, api: empty, offline: offline, onExpired: { XCTFail() })
        XCTAssertFalse(stories.caughtUp(in: search, online: true))
    }

    @MainActor
    func testEditsDuringReplacementAndPaginationKeepVisibleRowsOnly() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let offline = OfflineLibrary(directory: directory)
        let first = entry("first", time: 30)
        let second = entry("second", time: 20)
        let api = FixtureTransport(changes: [], library: [first, second, entry("third", time: 10)], pageSize: 2)
        let filter = StoryFilter(stream: .all, query: "", readFilter: .unread)
        let stories = StoryListModel()
        await stories.reset(to: filter, api: api, offline: offline, onExpired: { XCTFail() })
        XCTAssertTrue(stories.hasMore)
        await api.onNextPage {
            XCTAssertTrue(stories.loading)
            let saved = await stories.update(first, operation: .read, onExpired: { XCTFail() }) {}
            XCTAssertTrue(saved)
            let starred = await stories.update(second, operation: .star, onExpired: { XCTFail() }) {}
            XCTAssertTrue(starred)
        }
        await stories.reloadCurrent(api: api, offline: offline, onExpired: { XCTFail() })
        XCTAssertEqual(stories.entries.map(\.id), ["first", "second"])
        XCTAssertTrue(stories.entries[0].read)
        XCTAssertTrue(stories.entries[1].starred)
        await api.onNextPage { stories.applyRead(true, to: ["second", "third"]) }
        await stories.load(api: api, offline: offline, filter: filter, replacing: false, onExpired: { XCTFail() })
        XCTAssertEqual(stories.entries.map(\.id), ["first", "second"])
        XCTAssertEqual(stories.entries.map(\.read), [true, true])
        XCTAssertFalse(stories.hasMore)
    }

    @MainActor
    func testForegroundReloadKeepsOpenReadArticleInUnread() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let offline = OfflineLibrary(directory: directory)
        let rows = [entry("first", time: 30), entry("open", time: 20), entry("last", time: 10)]
        let api = FixtureTransport(changes: [], library: rows)
        let filter = StoryFilter(stream: .all, query: "", readFilter: .unread)
        let stories = StoryListModel()
        await stories.reset(to: filter, api: api, offline: offline, onExpired: { XCTFail() })
        stories.selection = "open"
        let saved = await stories.update(rows[1], operation: .read, onExpired: { XCTFail() }) {}
        XCTAssertTrue(saved)
        stories.applyRead(true, to: ["last"])

        let start = Date.now
        stories.didEnterBackground(at: start)
        let refreshed = FixtureTransport(changes: [], library: [rows[0]])
        if stories.shouldResetOnReturn(at: start.addingTimeInterval(601)) {
            await stories.reloadCurrent(api: refreshed, offline: offline, onExpired: { XCTFail() })
        }
        XCTAssertEqual(stories.entries.map(\.id), ["first", "open"])
        XCTAssertEqual(stories.selection, "open")
        XCTAssertEqual(stories.selected?.read, true)
    }

    @MainActor
    func testConsecutiveOfflinePagesAdvanceThePaginationRow() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let rows = (1...105).reversed().map { entry("story-\($0)", time: Int64($0)) }
        try await rebuild(store, entries: rows)
        let offline = OfflineLibrary(directory: directory)
        await offline.open()
        let unavailable = FixtureTransport(changes: [], library: [], unreachable: true)
        let filter = StoryFilter(stream: .feed("feed"), query: "", readFilter: .unread)
        let stories = StoryListModel()
        await stories.reset(to: filter, api: unavailable, offline: offline, onExpired: { XCTFail() })
        XCTAssertTrue(stories.showingLocal)
        XCTAssertEqual(stories.entries.count, 50)
        let first = stories.continuation
        XCTAssertTrue(stories.hasMore)
        await stories.load(api: unavailable, offline: offline, filter: filter, replacing: false, onExpired: { XCTFail() })
        XCTAssertEqual(stories.entries.count, 100)
        XCTAssertTrue(stories.hasMore)
        XCTAssertNotEqual(stories.continuation, first)
        await stories.load(api: unavailable, offline: offline, filter: filter, replacing: false, onExpired: { XCTFail() })
        XCTAssertEqual(stories.entries.map(\.id), rows.map(\.id))
        XCTAssertFalse(stories.hasMore)
    }

    @MainActor
    func testReceiptStaysOnlyInItsDestinationFilter() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let offline = OfflineLibrary(directory: directory)
        let api = FixtureTransport(changes: [], library: [])
        let stories = StoryListModel()
        let all = StoryFilter(stream: .all, query: "")
        let unread = StoryFilter(stream: .all, query: "", readFilter: .unread)
        let feed = StoryFilter(stream: .feed("feed"), query: "", readFilter: .unread)
        let search = StoryFilter(stream: .feed("feed"), query: "maps", readFilter: .unread)
        let data = Data(#"{"count":1,"undoToken":"undo"}"#.utf8)
        let receipt = try JSONDecoder().decode(PaperAPI.ReadReceipt.self, from: data)
        await stories.reset(to: all, api: api, offline: offline, onExpired: { XCTFail() })
        stories.showReceipt(receipt, in: unread)
        await stories.reset(to: unread, api: api, offline: offline, onExpired: { XCTFail() })
        XCTAssertEqual(stories.receipt?.id, receipt.id)
        for (from, to) in [(unread, all), (all, feed), (feed, search)] {
            stories.showReceipt(receipt, in: from)
            await stories.reset(to: to, api: api, offline: offline, onExpired: { XCTFail() })
            XCTAssertNil(stories.receipt)
        }
    }

    @MainActor
    func testForegroundResetRequiresMoreThanTenMinutes() {
        let stories = StoryListModel()
        let start = Date.now
        XCTAssertFalse(stories.shouldResetOnReturn(at: start))
        stories.didEnterBackground(at: start)
        XCTAssertFalse(stories.shouldResetOnReturn(at: start.addingTimeInterval(600)))
        stories.didEnterBackground(at: start)
        XCTAssertTrue(stories.shouldResetOnReturn(at: start.addingTimeInterval(601)))
        XCTAssertFalse(stories.shouldResetOnReturn(at: start.addingTimeInterval(602)))
    }

    @MainActor
    func testUnreadCursorSurvivesEditsAtPageBoundary() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let rows = ["d", "c", "b", "a"].map { entry($0, time: 10) }
        try await rebuild(store, entries: rows)
        let first = try await store.entries(in: .feed("feed"), limit: 2, readFilter: .unread)
        XCTAssertEqual(first.map(\.id), ["d", "c"])
        let cursor = OfflineStore.ListCursor(try XCTUnwrap(first.last))
        try await store.enqueue(rows[0], operation: .read)
        try await store.enqueue(rows[1], operation: .read)
        let next = try await store.entries(in: .feed("feed"), limit: 2, after: cursor, readFilter: .unread)
        XCTAssertEqual(next.map(\.id), ["b", "a"])
    }

    @MainActor
    func testReadFiltersApplyQueuedChangesBeforePagination() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let first = entry("first", time: 30)
        let second = entry("second", time: 20)
        let third = entry("third", time: 10, read: true)
        try await rebuild(store, entries: [first, second, third])
        try await store.enqueue(first, operation: .read)
        try await store.enqueue(third, operation: .unread)
        let feed = Feed(id: "feed", title: "Test", url: "", unread: 2, iconUrl: "/feed-icons/test.png")
        let folder = Folder(id: "folder", title: "Test", unread: 2, feeds: [feed])
        let snapshot = NavigationSnapshot(unread: 2, starred: 0, folders: [folder], uncategorized: [], savedViews: [])
        try await store.saveNavigation(snapshot)
        assertValue(try await store.entries(in: .all, limit: 1, readFilter: .unread).map(\.id), ["second"])
        assertValue(try await store.entries(in: .category("folder"), limit: 1, after: .init(second), readFilter: .unread).map(\.id), ["third"])
        assertValue(try await store.entries(in: .feed("feed"), limit: 3, readFilter: .read).map(\.id), ["first"])
        assertValue(try await store.entries(in: .all, limit: 3).count, 3)
        assertValue(try await store.counts(for: snapshot), snapshot)
        try await store.enqueue(second, operation: .read)
        let counts = try await store.counts(for: snapshot)
        XCTAssertEqual(counts.unread, 1)
        XCTAssertEqual(counts.folders.first?.unread, 1)
        XCTAssertEqual(counts.folders.first?.feeds.first?.unread, 1)
        XCTAssertEqual(counts.iconsByFeed["feed"], feed.iconUrl)
    }

    func testSidebarCountsEachSourceOnceAndHidesEmptyFolders() {
        let first = Feed(id: "first", title: "First", url: "", unread: 2)
        let second = Feed(id: "second", title: "Second", url: "", unread: 0)
        let folder = Folder(id: "folder", title: "Folder", unread: 2, feeds: [first])
        let library = NavigationSnapshot(unread: 2, starred: 3, folders: [folder],
                                         uncategorized: [first, second], savedViews: [])
        let all = SidebarSources(library, filter: .all, stars: nil)
        XCTAssertEqual(all.feeds, [second])
        XCTAssertEqual(all.folders.first?.feeds, [first])
        let unread = SidebarSources(library, filter: .unread, stars: nil)
        XCTAssertEqual(unread.folders, [folder])
        XCTAssertTrue(unread.feeds.isEmpty)
        let stars = SidebarSources(library, filter: .starred, stars: [.feed("second"): 3])
        XCTAssertTrue(stars.folders.isEmpty)
        XCTAssertEqual(stars.feeds, [second])
        XCTAssertEqual(stars.counts[.feed("second")], 3)
        XCTAssertEqual(SidebarSources(library, filter: .starred, stars: nil).folders, [folder])
    }

    @MainActor
    func testScopedStarsIncludeQueuedEditsAndStarOnlyDownloads() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let first = entry("first", time: 30)
        let second = entry("second", time: 20, read: true, starred: true)
        try await rebuild(store, entries: [first, second])
        try await store.enqueue(first, operation: .star)
        assertValue(try await store.starCounts()[.feed("feed")], 2)
        assertValue(try await store.entries(in: .feed("feed"), limit: 1, readFilter: .starred).map(\.id), ["first"])
        try await store.enqueue(second, operation: .unstar)
        assertValue(try await store.entries(in: .category("folder"), feedIDs: ["feed"], limit: 3,
                                            readFilter: .starred).map(\.id), ["first"])
        assertValue(try await store.starCounts()[.feed("feed")], 1)
    }

    @MainActor
    func testRebuildAppliesDeletionsAndLabelReplacement() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let keep = entry("keep", time: 20)
        let remove = entry("remove", time: 10, starred: true)
        try await rebuild(store, entries: [keep, remove])
        try await store.saveArticle(article(keep), cap: 500)
        try await store.saveArticle(article(remove), cap: 500)

        let changes = try page(time: 125, entries: """
            {"id":"keep","feedId":"feed","linkNumber":20,"read":true,"starred":false,
             "stateRevision":2,"modifiedAtMs":123,"labelIds":[4]}
            """, deleted: #""remove""#, labels: #"{"id":4,"title":"Fieldwork"}"#)
        let beforeChanges = try await checkpoint(store)
        try await store.apply(changes, etag: "one", after: beforeChanges)
        let visible = try await store.entries(in: .all, feedIDs: ["feed"], limit: 10)
        XCTAssertTrue(try XCTUnwrap(visible.first).read)
        assertValue(try await store.entries(in: .label(4), limit: 3, readFilter: .read).map(\.id), ["keep"])
        assertValue(try await store.entries(in: .label(4), limit: 3, readFilter: .unread).isEmpty, true)
        assertValue(try await store.article("keep")?.labels.map(\.title), ["Fieldwork"])
        assertValue(try await store.article("remove") == nil, true)
        assertValue(try await store.entries(in: .starred, feedIDs: [], limit: 10).isEmpty, true)

        let beforeLabelRemoval = try await checkpoint(store)
        try await store.apply(page(time: 130), etag: nil, after: beforeLabelRemoval)
        assertValue(try await store.labels(), [])
        assertValue(try await store.article("keep")?.labels.count, 0)
    }

    @MainActor
    func testSyncResetsAndContinuesFromServerClockWithTiedPagesAnd304() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let stale = entry("stale", time: 10)
        try await rebuild(store, entries: [stale])
        try await store.saveArticle(article(stale), cap: 500)
        try await store.enqueue(stale, operation: .star)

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
        await library.updateNavigation(navigation)
        let synced = await library.refresh(api: transport)
        XCTAssertTrue(synced, library.issue ?? "")
        assertValue(try await store.article("stale") == nil, true)
        assertValue(try await library.entries(in: .all, limit: 10).map(\.id), ["current"])
        assertValue(try await store.checkpoint()?.cursor, SyncCursor(time: 230))
        assertValue(try await store.checkpoint()?.etag, "finished")
        XCTAssertEqual(library.pendingCount, 0)
        let unchanged = await library.refresh(api: transport)
        XCTAssertTrue(unchanged, library.issue ?? "")
        assertValue(try await store.checkpoint()?.cursor, SyncCursor(time: 230))
        assertValue(try await store.checkpoint()?.etag, "finished")
        let requests = await transport.requests
        XCTAssertEqual(requests.map(\.cursor), [
            .init(time: 100), .init(time: 200), .init(time: 210, link: 20), .init(time: 210, link: 21), .init(time: 230)
        ])
        XCTAssertEqual(requests.map(\.etag), [nil, nil, nil, nil, "finished"])
    }

    @MainActor
    func testEvictionKeepsStarsAndNewestUnreadUnderBothLimits() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let starred = entry("star", time: 5, read: true, starred: true)
        let old = entry("old", time: 10)
        let newer = entry("new", time: 15)
        let newest = entry("newest", time: 20)
        try await rebuild(store, entries: [newest, newer, old, starred])
        for item in [starred, old, newer, newest] { try await store.saveArticle(article(item), cap: 3) }
        assertValue(try await store.usage().articles, 3)
        assertValue(try await store.downloaded(old.id), false)
        assertValue(try await store.downloaded(newer.id), true)

        let budget = Int64(try JSONEncoder().encode(article(newest)).count + JSONEncoder().encode(article(starred)).count)
        try await store.prune(cap: 3, byteLimit: budget)
        assertValue(try await store.usage().articles, 2)
        assertValue(try await store.downloaded(starred.id), true)
        assertValue(try await store.downloaded(newest.id), true)
        assertValue(try await store.downloaded(newer.id), false)

        try await store.prune(cap: 0, byteLimit: 1)
        assertValue(try await store.downloaded(starred.id), true)
        assertValue(try await store.usage().articles, 1)

        try await store.enqueue(newest, operation: .star)
        try await store.saveArticle(article(newest), cap: 1)
        assertValue(try await store.downloaded(newest.id), false)
        assertValue(try await store.downloaded(starred.id), true)
    }

    @MainActor
    func testQueuedEditsSurviveRelaunchRetryAndUnrelatedRevisionConflict() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let original = entry("current", time: 20)
        try await rebuild(store, entries: [original])
        try await store.saveNavigation(navigation)
        try await store.enqueue(original, operation: .read)
        try await store.enqueue(original, operation: .star)
        assertValue(try await store.projected(original).read, true)
        assertValue(try await store.projected(original).starred, true)

        let transport = FixtureTransport(
            changes: [.page(try page(time: 101), etag: "finished"), .notModified, .notModified],
            library: [original], states: [original.id: OfflineState(read: false, starred: false, stateRevision: 1)],
            writes: [
                .failure(.server(503, nil)),
                .success(.saved(OfflineState(read: true, starred: false, stateRevision: 2))),
                .success(.conflict(OfflineState(read: false, starred: false, stateRevision: 3))),
                .success(.saved(OfflineState(read: false, starred: true, stateRevision: 4)))
            ])
        let library = OfflineLibrary(directory: directory)
        await library.open()
        XCTAssertEqual(library.pendingCount, 2)
        let first = await library.refresh(api: transport)
        XCTAssertTrue(first, library.issue ?? "")
        assertValue(try await store.queueHeads().first?.retry?.attempts, 1)

        let restored = OfflineLibrary(directory: directory)
        let tooEarly = await restored.refresh(api: transport)
        XCTAssertTrue(tooEarly, restored.issue ?? "")
        XCTAssertEqual(restored.pendingCount, 2)
        let replayed = await restored.refresh(api: transport, expedite: true)
        XCTAssertTrue(replayed, restored.issue ?? "")
        XCTAssertEqual(restored.pendingCount, 0)
        XCTAssertNil(restored.notice)
        assertValue(try await store.projected(original).read, false)
        assertValue(try await store.projected(original).starred, true)
        let writes = await transport.expectedRevisions
        XCTAssertEqual(writes, [1, 1, 2, 3])
    }

    @MainActor
    func testOfflineStarReplaysWhenServerChangedReadStatus() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let original = entry("Test headline", time: 20)
        try await rebuild(store, entries: [original])
        try await store.enqueue(original, operation: .star)

        let transport = FixtureTransport(
            changes: [.notModified], library: [original],
            states: [original.id: OfflineState(read: true, starred: false, stateRevision: 2)],
            writes: [.success(.saved(OfflineState(read: true, starred: true, stateRevision: 3)))])
        let library = OfflineLibrary(directory: directory, window: OfflineWindow(articleRequests: 0))
        let synced = await library.refresh(api: transport)
        XCTAssertTrue(synced, library.issue ?? "")
        XCTAssertNil(library.notice)
        XCTAssertEqual(library.pendingCount, 0)
        assertValue(await transport.expectedRevisions, [2])
        assertValue(try await store.projected(original).read, true)
        assertValue(try await store.projected(original).starred, true)
    }

    @MainActor
    func testConflictsKeepOtherFieldsQueuedAndAccumulateHeadlines() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let first = entry("First headline", time: 20, read: true)
        let second = entry("Second headline", time: 21, starred: true)
        try await rebuild(store, entries: [first, second])
        try await store.enqueue(first, operation: .read)
        try await store.enqueue(first, operation: .star)
        try await store.enqueue(second, operation: .star)
        let transport = FixtureTransport(
            changes: [.notModified], library: [first, second],
            states: [
                first.id: OfflineState(read: false, starred: false, stateRevision: 2),
                second.id: OfflineState(read: false, starred: false, stateRevision: 2)
            ],
            writes: [.success(.saved(OfflineState(read: false, starred: true, stateRevision: 3)))])
        let library = OfflineLibrary(directory: directory, window: OfflineWindow(articleRequests: 0))
        let synced = await library.refresh(api: transport)
        XCTAssertTrue(synced, library.issue ?? "")
        XCTAssertEqual(library.pendingCount, 0)
        assertValue(await transport.expectedRevisions, [2])
        assertValue(try await store.projected(first).read, false)
        assertValue(try await store.projected(first).starred, true)
        assertValue(try await store.projected(second).starred, false)
        let notice = try XCTUnwrap(library.notice)
        XCTAssertTrue(notice.contains(first.headline))
        XCTAssertTrue(notice.contains(second.headline))
        assertValue(try await OfflineStore(directory: directory).notice(), notice)
    }

    @MainActor
    func testNavigationRefreshesAfterChangesAndRevalidatesOnReconnect() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let original = entry("current", time: 20)
        try await rebuild(store, entries: [original])
        let updated = NavigationSnapshot(unread: 24, starred: 3, folders: [],
                                         uncategorized: navigation.uncategorized, savedViews: [])
        let reconnected = NavigationSnapshot(unread: 26, starred: 3, folders: [],
                                             uncategorized: navigation.uncategorized, savedViews: [])
        let transport = FixtureTransport(
            changes: [.page(try page(time: 101, entries: change(original)), etag: "changes"), .notModified],
            library: [original],
            navigationResults: [
                .updated(navigation, etag: "nav-1"), .updated(updated, etag: "nav-2"),
                .updated(reconnected, etag: "nav-3"), .notModified
            ])
        let library = OfflineLibrary(directory: directory, window: OfflineWindow(articleRequests: 0))
        _ = try await library.refreshNavigation(api: transport)
        XCTAssertEqual(library.navigation, navigation)

        let synced = await library.refresh(api: transport)
        XCTAssertTrue(synced, library.issue ?? "")
        XCTAssertEqual(library.navigation, updated)
        let unchanged = await library.refresh(api: transport)
        XCTAssertTrue(unchanged, library.issue ?? "")
        assertValue(await transport.navigationETags, [nil, "nav-1"])

        library.disconnected()
        _ = try await library.refreshNavigation(api: transport)
        XCTAssertTrue(library.isOnline)
        XCTAssertEqual(library.navigation, reconnected)
        _ = try await library.refreshNavigation(api: transport)
        XCTAssertEqual(library.navigation, reconnected)
        assertValue(await transport.navigationETags, [nil, "nav-1", "nav-2", "nav-3"])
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
        await library.updateNavigation(navigation)
        let synced = await library.refresh(api: transport)
        XCTAssertTrue(synced, library.issue ?? "")
        let all = try await library.entries(in: .all, limit: 6_000)
        XCTAssertEqual(all.filter { !$0.read }.count, 5_000)
        XCTAssertEqual(all.filter(\.read).count, 500)
        XCTAssertTrue(all.contains { $0.id == "unread-5200" })
        XCTAssertFalse(all.contains { $0.id == "unread-200" })
        XCTAssertTrue(all.contains { $0.id == "read-650" })
        XCTAssertFalse(all.contains { $0.id == "read-150" })
        let starred = try await library.entries(in: .starred, limit: 3_000)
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
        let store = OfflineStore(directory: directory, window: window)
        let latest = entry("latest", time: 10_000, read: true)
        let next = entry("next", time: 9_000, read: true)
        let newRead = entry("new-read", time: 11_000, read: true)
        try await rebuild(store, entries: [latest, next])

        let pages: [ChangeResult] = try (1...5).map { index in
            let rows = try (1...500).map { row in
                try change(entry("old-\(index)-\(row)", time: Int64(row), read: true))
            }.joined(separator: ",")
            return .page(try page(time: 200, cursor: Int64(100 + index), link: Int64(index),
                                  more: index < 5, entries: rows), etag: nil)
        }
        let transport = FixtureTransport(changes: pages, library: [newRead, latest, next])
        let library = OfflineLibrary(directory: directory, window: window)
        await library.updateNavigation(navigation)
        let synced = await library.refresh(api: transport)
        XCTAssertTrue(synced, library.issue ?? "")
        assertValue(try await library.entries(in: .all, limit: 10).map(\.id), ["new-read", "latest"])
        assertValue(try await store.missingSummaries(limit: 10).isEmpty, true)
        let articleRequests = await transport.articleRequests
        let listRequests = await transport.listRequests
        XCTAssertEqual(articleRequests, [])
        XCTAssertEqual(listRequests, 1)
    }

    @MainActor
    func testWindowPruningKeepsPendingEditsAndStars() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory, window: OfflineWindow(recentRead: 1))
        let newest = entry("newest", time: 50, read: true)
        let stale = entry("stale", time: 20)
        let pending = entry("pending", time: 10)
        let star = entry("star", time: 5, read: true, starred: true)
        try await rebuild(store, entries: [newest, stale, pending, star])
        try await store.saveArticle(article(star), cap: 500)
        try await store.enqueue(pending, operation: .read)

        let rows = [stale, pending].map { original in
            entry(original.id, time: original.timestamp, read: true)
        }
        let changes = try page(time: 125, entries: rows.map(change).joined(separator: ","))
        let beforePrune = try await checkpoint(store)
        try await store.apply(changes, etag: nil, after: beforePrune)
        assertValue(try await store.entries(in: .all, feedIDs: ["feed"], limit: 10).map(\.id), ["newest", "pending"])
        assertValue(try await store.entries(in: .starred, feedIDs: [], limit: 10).map(\.id), ["star"])
        assertValue(try await store.downloaded("star"), true)
        assertValue(try await store.edits().map(\.entryID), ["pending"])
    }

    @MainActor
    func testHydrationBudgetResumesOnNextSync() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let window = OfflineWindow(articleRequests: 3)
        let store = OfflineStore(directory: directory, window: window)
        try await rebuild(store, entries: [])
        let arrivals = (1...7).map { entry("new-\($0)", time: Int64($0)) }
        let update = try page(time: 200, entries: arrivals.map(change).joined(separator: ","))
        let transport = FixtureTransport(changes: [.page(update, etag: "caught-up"), .notModified],
                                         library: arrivals)
        let library = OfflineLibrary(directory: directory, window: window)
        await library.updateNavigation(navigation)
        let first = await library.refresh(api: transport)
        XCTAssertTrue(first, library.issue ?? "")
        let firstRequests = await transport.articleRequests
        XCTAssertEqual(firstRequests.sorted(), ["new-5", "new-6", "new-7"])
        assertValue(try await store.missingSummaries(limit: 10).count, 4)
        let second = await library.refresh(api: transport)
        XCTAssertTrue(second, library.issue ?? "")
        let secondRequests = await transport.articleRequests
        XCTAssertEqual(secondRequests.sorted(), ["new-2", "new-3", "new-4", "new-5", "new-6", "new-7"])
        assertValue(try await store.missingSummaries(limit: 10), ["new-1"])
    }

    @MainActor
    func testLargeSyncLeavesMainActorResponsive() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let items = (1...5_200).map { entry("unread-\($0)", time: Int64($0)) }
        let transport = FixtureTransport(
            changes: [.page(try page(time: 100), etag: nil), .page(try page(time: 101), etag: nil)],
            library: items, bodyBytes: 64 * 1024
        )
        let library = OfflineLibrary(directory: directory, window: OfflineWindow(articleRequests: 60))
        await library.updateNavigation(navigation)

        let synced = await whileCheckingMainActor {
            await library.refresh(api: transport)
        }
        XCTAssertTrue(synced, library.issue ?? "")
        let downloads = await transport.articleRequests
        XCTAssertEqual(downloads.count, 60)
        let first = try await library.entries(in: .all, limit: 50)
        let last = try XCTUnwrap(first.last)
        let second = try await library.entries(in: .all, limit: 50, after: .init(last))
        XCTAssertEqual(first.count, 50)
        XCTAssertEqual(second.count, 50)
        XCTAssertTrue(Set(first.map(\.id)).isDisjoint(with: second.map(\.id)))
    }

    @MainActor
    func testStarredLaunchKeepsMainActorResponsiveAndDoesNotTriggerAnotherRefresh() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let library = OfflineLibrary(directory: directory)
        let items = (1...5_000).map { index in
            var item = entry("star-\(index)", time: Int64(index), starred: true)
            item.labels = [.init(title: "Reading", id: 12)]
            return item
        }
        let transport = FixtureTransport(changes: [], library: items)
        let initialVersion = library.version
        let counts = try await whileCheckingMainActor {
            await library.open()
            return try await SidebarCounts.starred(api: transport, offline: library, total: items.count)
        }
        XCTAssertEqual(counts[.feed("feed")], items.count)
        XCTAssertEqual(counts[.label(12)], items.count)
        assertValue(await transport.listRequests, 20)
        XCTAssertEqual(library.version, initialVersion)
    }

    @MainActor
    private func whileCheckingMainActor<T>(_ operation: @MainActor () async throws -> T) async rethrows -> T {
        let clock = ContinuousClock()
        var lastTick = clock.now
        var longestGap = Duration.zero
        var ticks = 0
        let heartbeat = Task { @MainActor in
            while !Task.isCancelled {
                do { try await clock.sleep(for: .milliseconds(20)) }
                catch { return }
                let now = clock.now
                longestGap = max(longestGap, lastTick.duration(to: now))
                lastTick = now
                ticks += 1
            }
        }
        defer { heartbeat.cancel() }
        let result = try await operation()
        longestGap = max(longestGap, lastTick.duration(to: clock.now))
        heartbeat.cancel()
        await heartbeat.value

        XCTAssertGreaterThan(ticks, 0)
        XCTAssertLessThan(longestGap, .milliseconds(100))
        return result
    }

    @MainActor
    func testBodyBytesMigrationAndChunkedDeletions() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let legacyBody = try JSONEncoder().encode(article(entry("legacy", time: 10)))
        do {
            let db = try OfflineDatabase(url: directory.appending(path: "Library.sqlite"))
            try db.script("""
                CREATE TABLE settings (key TEXT PRIMARY KEY, value BLOB NOT NULL);
                CREATE TABLE entries (
                    id TEXT PRIMARY KEY, feed TEXT NOT NULL, stamp INTEGER NOT NULL DEFAULT 0,
                    link INTEGER NOT NULL DEFAULT 0, visible INTEGER NOT NULL DEFAULT 0,
                    read INTEGER NOT NULL, starred INTEGER NOT NULL, revision INTEGER, modified INTEGER,
                    label_ids BLOB, summary BLOB, body BLOB, full_body INTEGER NOT NULL DEFAULT 0
                );
                CREATE INDEX entry_missing_summary ON entries(id) WHERE summary IS NULL;
                CREATE INDEX entry_downloads ON entries(stamp, link, id) WHERE body IS NOT NULL;
                CREATE TABLE edits (
                    sequence INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL, entry TEXT NOT NULL,
                    read_change INTEGER NOT NULL, desired INTEGER NOT NULL, payload BLOB NOT NULL
                );
                """)
            try db.run("INSERT INTO entries(id, feed, stamp, link, visible, read, starred, body) VALUES (?, ?, ?, ?, ?, ?, ?, ?)",
                       [.text("legacy"), .text("feed"), .int(10), .int(10), .bool(true), .bool(false), .bool(false), .data(legacyBody)])
        }

        let store = OfflineStore(directory: directory)
        assertValue(try await store.usage(), OfflineUsage(articles: 1, bytes: Int64(legacyBody.count)))

        let items = (1...310).map { entry("item-\($0)", time: Int64($0)) }
        try await rebuild(store, entries: items)
        let deleted = (1...300).map { "\"item-\($0)\"" }.joined(separator: ",")
        let before = try await checkpoint(store)
        try await store.apply(try page(time: 120, deleted: deleted), etag: nil, after: before)
        let remaining = try await store.entries(in: .all, feedIDs: ["feed"], limit: 50)
        XCTAssertEqual(remaining.count, 10)
        XCTAssertEqual(remaining.first?.id, "item-310")
    }

    @MainActor
    func testCacheOpenedRespectsDownloadCandidateWindow() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let newest = entry("newest", time: 20)
        let older = entry("older", time: 10)
        let unknown = entry("unknown", time: 30)
        try await rebuild(store, entries: [newest, older])
        try await store.changeCap(1)
        assertValue(try await store.cacheOpened(article(unknown)), false)
        assertValue(try await store.cacheOpened(article(older)), false)
        assertValue(try await store.cacheOpened(article(newest)), true)
        assertValue(try await store.downloaded(newest.id), true)
        assertValue(try await store.downloaded(older.id), false)
    }

    @MainActor
    func testFreshDatabaseEnablesAutoVacuumAndWALAndStarCountsTrackEdits() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = OfflineStore(directory: directory)
        let starred = entry("starred", time: 20, starred: true)
        let plain = entry("plain", time: 10, starred: false)
        try await rebuild(store, entries: [starred, plain])

        do {
            let db = try OfflineDatabase(url: directory.appending(path: "Library.sqlite"))
            let autoVacuum = try db.query("PRAGMA auto_vacuum") { Int($0.int(0)) }.first
            let journalMode = try db.query("PRAGMA journal_mode") { $0.text(0).lowercased() }.first
            XCTAssertEqual(autoVacuum, 1)
            XCTAssertEqual(journalMode, "wal")
        }

        assertValue(try await store.starCounts(), [.all: 1, .feed("feed"): 1])
        try await store.enqueue(plain, operation: .star)
        assertValue(try await store.starCounts(), [.all: 2, .feed("feed"): 2])
        try await store.enqueue(starred, operation: .unstar)
        assertValue(try await store.starCounts(), [.all: 1, .feed("feed"): 1])
    }

    @MainActor
    func testLibraryModelCachesFeedIconsUntilNavigationChanges() async throws {
        let server = try PaperServer("https://icons-\(UUID().uuidString.lowercased()).example.org")
        let api = PaperAPI(server: server)
        let directory = OfflineStore.directory(for: api)
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = LibraryModel(api: api)
        XCTAssertTrue(model.feedIcons.isEmpty)

        let transport = FixtureTransport(changes: [.page(try page(time: 100), etag: nil), .notModified], library: [])
        let refreshed = await model.offline.refresh(api: transport)
        XCTAssertTrue(refreshed)

        let firstNav = NavigationSnapshot(
            unread: 1, starred: 0, folders: [],
            uncategorized: [Feed(id: "f1", title: "Notes", url: "https://notes.example.org",
                                 unread: 1, iconUrl: "/icons/a.png")],
            savedViews: []
        )
        await model.offline.updateNavigation(firstNav)
        XCTAssertEqual(model.feedIcons["f1"], server.iconURL("/icons/a.png"))

        let secondNav = NavigationSnapshot(
            unread: 2, starred: 0, folders: [],
            uncategorized: [Feed(id: "f1", title: "Notes", url: "https://notes.example.org",
                                 unread: 2, iconUrl: "/icons/b.png")],
            savedViews: []
        )
        await model.offline.updateNavigation(secondNav)
        XCTAssertEqual(model.feedIcons["f1"], server.iconURL("/icons/b.png"))
        model.offline.stop()
    }

    private func assertValue<Value: Equatable>(_ actual: Value, _ expected: Value,
                                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(actual, expected, file: file, line: line)
    }

    @MainActor
    private func checkpoint(_ store: OfflineStore) async throws -> OfflineCheckpoint {
        let saved = try await store.checkpoint()
        return try XCTUnwrap(saved)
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
    private func rebuild(_ store: OfflineStore, entries: [Entry]) async throws {
        try await store.startRebuild(page(time: 100))
        let firstPage = EntryPage(items: entries, continuation: "", order: "newest")
        for _ in 0..<3 {
            let current = try await checkpoint(store)
            try await store.rebuild(firstPage, at: current)
        }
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
    private let unreachable: Bool
    private let pageSize: Int
    private var beforePage: (@MainActor @Sendable () async -> Void)?

    func onNextPage(_ action: @escaping @MainActor @Sendable () async -> Void) { beforePage = action }

    private let body: String
    private var states: [String: OfflineState]
    private var writes: [Result<MutationResult, PaperError>]
    private var navigationResults: [PaperAPI.NavigationResult]
    private(set) var requests: [Request] = []
    private(set) var expectedRevisions: [Int64?] = []
    private(set) var navigationETags: [String?] = []
    private(set) var listRequests = 0
    private(set) var articleRequests: [String] = []

    init(changes: [ChangeResult], library: [Entry], states: [String: OfflineState] = [:],
         writes: [Result<MutationResult, PaperError>] = [], order: String = "newest", bodyBytes: Int = 0,
         navigationResults: [PaperAPI.NavigationResult] = [], unreachable: Bool = false, pageSize: Int = 250) {
        self.unreachable = unreachable
        self.pageSize = pageSize
        self.changes = changes
        self.library = library
        self.states = states
        self.writes = writes
        self.order = order
        self.navigationResults = navigationResults
        body = "<p>Example article" + String(repeating: "a", count: bodyBytes) + "</p>"
    }

    func navigation(etag: String?) async throws -> PaperAPI.NavigationResult {
        navigationETags.append(etag)
        return navigationResults.isEmpty ? .notModified : navigationResults.removeFirst()
    }

    func changes(after cursor: SyncCursor?, etag: String?) async throws -> ChangeResult {
        requests.append(Request(cursor: cursor, etag: etag))
        guard !changes.isEmpty else { throw PaperError.invalidResponse }
        return changes.removeFirst()
    }

    func entries(in stream: Paper.Stream, matching search: String, after continuation: String, limit: Int?,
                 unread: Bool, reverse: Bool) async throws -> EntryPage {
        listRequests += 1
        if unreachable { throw PaperError.unreachable }
        let action = beforePage
        beforePage = nil
        await action?()
        let newest = (order == "newest") != reverse
        let entries = library.filter {
            (stream != .starred || $0.starred) && (!unread || !$0.read) && (search != "is:read" || $0.read)
        }.sorted { newest ? $0.timestamp > $1.timestamp : $0.timestamp < $1.timestamp }
        let offset = Int(continuation) ?? 0
        let items = Array(entries.dropFirst(offset).prefix(limit ?? pageSize))
        let next = offset + items.count < entries.count ? String(offset + items.count) : ""
        return EntryPage(items: reverse ? Array(items.reversed()) : items, continuation: reverse ? "" : next,
                         order: order, previousContinuation: reverse ? next : nil)
    }

    func article(_ id: String) async throws -> Article {
        articleRequests.append(id)
        guard let entry = library.first(where: { $0.id == id }) else { throw PaperError.server(404, nil) }
        return Article(summary: entry, author: "", url: "https://notes.example.org", contentHtml: body,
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
