import CryptoKit
import Foundation
import SQLite3

struct SyncCursor: Codable, Equatable {
    let time: Int64
    var link: Int64? = nil
}

struct SyncLabel: Codable, Equatable, Identifiable {
    let id: Int
    let title: String
    var count: Int? = nil
    var unreadCount: Int? = nil
}

struct OfflineState: Codable, Equatable {
    var read: Bool
    var starred: Bool
    var stateRevision: Int64?
    var modifiedAtMs: Int64?

    func matches(_ operation: ArticleOperation) -> Bool {
        value(for: operation) == operation.value
    }

    func value(for operation: ArticleOperation) -> Bool {
        operation.isReadChange ? read : starred
    }

    mutating func apply(_ operation: ArticleOperation) {
        if operation.isReadChange { read = operation.value }
        else { starred = operation.value }
    }
}

struct ChangePage: Decodable {
    struct Entry: Decodable {
        let id: String
        let feedId: String
        let linkNumber: Int64
        let labelIds: [Int]
        let state: OfflineState

        init(from decoder: Decoder) throws {
            let fields = try decoder.container(keyedBy: CodingKeys.self)
            id = try fields.decode(String.self, forKey: .id)
            feedId = try fields.decode(String.self, forKey: .feedId)
            linkNumber = try fields.decode(Int64.self, forKey: .linkNumber)
            labelIds = try fields.decode([Int].self, forKey: .labelIds)
            state = try OfflineState(from: decoder)
            guard state.stateRevision != nil, state.modifiedAtMs != nil else { throw PaperError.invalidResponse }
        }

        private enum CodingKeys: String, CodingKey { case id, feedId, linkNumber, labelIds }
    }

    let entries: [Entry]
    let deletedEntryIds: [String]
    var readingProgress: [ReadingPosition]? = nil
    let labels: [SyncLabel]
    let reset: Bool
    let serverTimeMs: Int64
    let cursor: Int64
    let cursorLinkNumber: Int64
    let hasMore: Bool

    func next(after previous: SyncCursor) throws -> SyncCursor {
        guard cursor >= previous.time, cursor <= serverTimeMs, cursorLinkNumber >= 0,
              !hasMore || (cursor, cursorLinkNumber) > (previous.time, previous.link ?? 0) else {
            throw PaperError.invalidResponse
        }
        return SyncCursor(time: cursor, link: hasMore ? cursorLinkNumber : nil)
    }
}

enum ChangeResult {
    case page(ChangePage, etag: String?)
    case notModified, unsupported
}

enum MutationResult {
    case saved(OfflineState), conflict(OfflineState), missing
}

struct OfflineCheckpoint: Codable {
    enum Rebuild: String, Codable { case all, unread, starred, recentRead }

    var cursor: SyncCursor
    var etag: String?
    var rebuild: Rebuild?
    var continuation = ""
    var rebuildCount: Int?
    var rebuildPages: Int?
    var reverse: Bool?
    var recentReadDirty: Bool?
}

struct OfflineWindow {
    var unread = 5_000
    var starred = 2_000
    var recentRead = 500
    var articleRequests = 300

    func limit(for stage: OfflineCheckpoint.Rebuild) -> Int {
        switch stage {
        case .all, .unread: unread
        case .starred: starred
        case .recentRead: recentRead
        }
    }
}

struct OfflineEdit: Codable {
    let id: UUID
    let entryID: String
    let operation: ArticleOperation
    var base: OfflineState
    var retry: HighlightRetry?
    var headline: String?
}

private struct OfflineNotices: Codable {
    var messages: [String] = []
    var count = 0

    mutating func append(_ message: String) {
        count += 1
        if messages.count < 3 { messages.append(message) }
    }

    var text: String? {
        guard !messages.isEmpty else { return nil }
        let more = count - messages.count
        let lines = more > 0 ? messages + ["\(more) more article changes need attention."] : messages
        return lines.joined(separator: "\n\n")
    }
}

struct OfflineUsage: Equatable {
    var articles = 0
    var bytes: Int64 = 0
}

struct OfflineEntryChange: Sendable {
    let index: Int
    let read: Bool
    let starred: Bool

    func apply(to entry: inout Entry) {
        entry.read = read
        entry.starred = starred
    }
}

actor OfflineStore {
    static let byteLimit: Int64 = 200 * 1024 * 1024

    private let directory: URL
    private var connection: OfflineDatabase?
    private var prepared = false
    let window: OfflineWindow
    var serverSupportsSync: Bool?
    var articleCap = 500
    private var snapshotSequence = 0
    private var navigationRequest = UUID()
    private var navigationGeneration = 0
    // Keep the revision the reader actually opened, even if a background
    // sync receives a newer position before the visit is flushed.
    private var readingBases: [String: String] = [:]

    @MainActor static func directory(for api: PaperAPI) -> URL {
        #if DEBUG && targetEnvironment(simulator)
        if let root = HighlightStore.simulatorQueueDirectory {
            return root.appending(path: "Offline library")
        }
        #endif
        let scope = api.server.url.absoluteString + (api.token == nil ? " no login" : " owner")
        let digest = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        return .applicationSupportDirectory.appending(path: "Paper/Offline library/\(digest)", directoryHint: .isDirectory)
    }

    init(directory: URL, window: OfflineWindow = OfflineWindow()) {
        self.directory = directory
        self.window = window
    }

    private var database: OfflineDatabase {
        get throws {
            if let connection { return connection }
            let connection = try openDatabase()
            self.connection = connection
            return connection
        }
    }

    private func openDatabase() throws -> OfflineDatabase {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var directory = self.directory
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try directory.setResourceValues(resources)
        let file = directory.appending(path: "Library.sqlite")
        let database = try OfflineDatabase(url: file)
        try database.script("""
            PRAGMA auto_vacuum = FULL;
            CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS entries (
                id TEXT PRIMARY KEY, feed TEXT NOT NULL, stamp INTEGER NOT NULL DEFAULT 0,
                link INTEGER NOT NULL DEFAULT 0, visible INTEGER NOT NULL DEFAULT 0,
                read INTEGER NOT NULL, starred INTEGER NOT NULL, revision INTEGER, modified INTEGER,
                label_ids BLOB, summary BLOB, body BLOB, full_body INTEGER NOT NULL DEFAULT 0
            );
            CREATE INDEX IF NOT EXISTS entry_order ON entries(stamp, link, id);
            CREATE INDEX IF NOT EXISTS entry_feed ON entries(feed, stamp, link, id);
            CREATE INDEX IF NOT EXISTS entry_missing_summary ON entries(id) WHERE summary IS NULL;
            CREATE INDEX IF NOT EXISTS entry_downloads ON entries(stamp, link, id) WHERE body IS NOT NULL;
            CREATE INDEX IF NOT EXISTS entry_window ON entries(read, starred, stamp, link, id);
            CREATE TABLE IF NOT EXISTS edits (
                sequence INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL, entry TEXT NOT NULL,
                read_change INTEGER NOT NULL, desired INTEGER NOT NULL, payload BLOB NOT NULL
            );
            CREATE INDEX IF NOT EXISTS edits_entry ON edits(entry, read_change, sequence);
            CREATE INDEX IF NOT EXISTS edits_sequence ON edits(entry, sequence);
            CREATE VIEW IF NOT EXISTS local_entries AS
            SELECT entries.*,
                coalesce((SELECT desired FROM edits WHERE entry = entries.id AND read_change = 1
                          ORDER BY sequence DESC LIMIT 1), read) AS local_read,
                coalesce((SELECT desired FROM edits WHERE entry = entries.id AND read_change = 0
                          ORDER BY sequence DESC LIMIT 1), starred) AS local_starred
            FROM entries;
            """)
        let columns = try database.query("PRAGMA table_info(entries)") { $0.text(1) }
        if !columns.contains("full_body") {
            try database.run("ALTER TABLE entries ADD COLUMN full_body INTEGER NOT NULL DEFAULT 0")
        }
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                               ofItemAtPath: file.path(percentEncoded: false))
        return database
    }

    func prepare() throws {
        guard !prepared else { return }
        try boundWindow()
        if try checkpoint() != nil { serverSupportsSync = true }
        prepared = true
    }

    func changeCap(_ cap: Int) throws {
        articleCap = cap
        try prune(cap: cap)
    }

    func learnedFullText(for feedID: String) throws -> Bool {
        let learning: FullTextLearning? = try setting("full-text-learning")
        return learning?.learned(feedID) == true
    }

    func recordManualFullText(_ entry: Entry) throws {
        var learning: FullTextLearning = try setting("full-text-learning") ?? FullTextLearning()
        learning.record(feedID: entry.feedId, articleID: entry.id)
        try set("full-text-learning", learning)
    }

    func cacheOpened(_ article: Article) throws -> Bool {
        // Auto-read may have moved this story into the recent read window.
        // saveArticle only updates existing rows and enforces both caps.
        if article.fullText { return try saveArticle(article, cap: articleCap) }
        let candidates = try downloadCandidates(cap: articleCap, limit: Int.max, missingOnly: false)
        guard candidates.contains(article.summary.id) else { return false }
        return try saveArticle(article, cap: articleCap)
    }

    func retryFailedEdits() throws {
        for var edit in try queueHeads() where edit.retry != nil {
            edit.retry = nil
            try retry(edit)
        }
    }

    func nextAttempt() throws -> Date? {
        try queueHeads().compactMap { edit in
            if let retry = edit.retry { return retry.due }
            return Date.now
        }.min()
    }

    func snapshot() throws -> OfflineSnapshot {
        let checkpoint = try checkpoint()
        let supported = serverSupportsSync ?? (checkpoint == nil ? nil : true)
        let hasLocalLists = supported == true && checkpoint != nil
        let saved = try navigation()
        let navigation = try saved.map { checkpoint?.rebuild == nil ? try counts(for: $0) : $0 }
        let heads = try queueHeads()
        let queueIssue = heads.lazy.compactMap { edit -> String? in
            guard let retry = edit.retry else { return nil }
            if let rejection = retry.rejection { return rejection }
            if retry.issue(at: .now) != nil { return "An article change is still waiting to sync." }
            return nil
        }.first
        let pendingCount = try database.query("SELECT count(*) FROM edits") { Int($0.int(0)) }.first ?? 0
        let progress = try progressSnapshot()
        return OfflineSnapshot(sequence: progress.sequence, supported: supported, hasLocalLists: hasLocalLists,
                               navigation: hasLocalLists ? navigation : nil, usage: progress.usage,
                               pendingCount: pendingCount, notice: try notice(), queueIssue: queueIssue)
    }

    func progressSnapshot() throws -> OfflineProgress {
        let usage = try usage()
        snapshotSequence += 1
        return OfflineProgress(sequence: snapshotSequence, usage: usage)
    }

    func checkpoint() throws -> OfflineCheckpoint? { try setting("checkpoint") }
    func labels() throws -> [SyncLabel] { try setting("labels") ?? [] }
    func navigation() throws -> NavigationSnapshot? { try setting("navigation") }
    func saveNavigation(_ navigation: NavigationSnapshot) throws { try set("navigation", navigation) }
    func navigationNeedsRefresh() throws -> Bool { try setting("navigation-dirty") ?? false }

    private func markNavigationDirty() throws {
        try set("navigation-dirty", true)
        navigationGeneration += 1
    }

    func refreshNavigation(_ api: any OfflineTransport) async throws -> NavigationSnapshot? {
        let request = UUID()
        navigationRequest = request
        let etag: String? = try setting("navigation-etag")
        let generation = navigationGeneration
        let response = try await api.navigation(etag: etag)
        try Task.checkCancellation()
        guard navigationRequest == request else { return try navigation() }
        try database.transaction {
            if case let .updated(navigation, newETag) = response {
                try saveNavigation(navigation)
                if let newETag { try set("navigation-etag", newETag) }
                else { try database.run("DELETE FROM settings WHERE key = 'navigation-etag'") }
            }
            if navigationGeneration == generation {
                try database.run("DELETE FROM settings WHERE key = 'navigation-dirty'")
            }
        }
        return try navigation()
    }

    func notice() throws -> String? { try notices().text }
    func dismissNotice() throws { try database.run("DELETE FROM settings WHERE key IN ('notice', 'notices')") }

    private func notices() throws -> OfflineNotices {
        if let notices: OfflineNotices = try setting("notices") { return notices }
        if let legacy: String = try setting("notice") { return OfflineNotices(messages: [legacy], count: 1) }
        return OfflineNotices()
    }

    private func addNotice(_ message: String) throws {
        var notices = try notices()
        notices.append(message)
        try set("notices", notices)
    }

    func startRebuild(_ page: ChangePage) throws {
        guard page.serverTimeMs > 0 else { throw PaperError.invalidResponse }
        try database.transaction {
            try database.run("DELETE FROM entries")
            try database.run("DELETE FROM settings WHERE key IN ('order-all', 'order-starred')")
            try mergeReading(page)
            try set("labels", page.labels)
            try set("checkpoint", OfflineCheckpoint(cursor: .init(time: page.serverTimeMs), rebuild: .unread))
            try markNavigationDirty()
        }
    }

    func rebuild(_ page: EntryPage, at checkpoint: OfflineCheckpoint, reversed: Bool = false) throws {
        guard let stage = checkpoint.rebuild,
              stage != .all else {
            throw PaperError.invalidResponse
        }
        let continuation = reversed ? page.previousContinuation ?? "" : page.continuation
        guard continuation.isEmpty || continuation != checkpoint.continuation else { throw PaperError.invalidResponse }
        let previousCount = checkpoint.rebuildCount ?? 0
        let matching = page.items.filter {
            switch stage {
            case .unread: !$0.read
            case .starred: $0.starred
            case .recentRead: $0.read
            case .all: false
            }
        }
        let items = matching.prefix(max(0, window.limit(for: stage) - previousCount))
        var next = checkpoint
        next.rebuildCount = previousCount + items.count
        let pages = (checkpoint.rebuildPages ?? 0) + 1
        next.rebuildPages = pages
        next.continuation = continuation
        next.reverse = reversed
        let pageLimit = stage == .recentRead && reversed ? 4 : (window.limit(for: stage) + 249) / 250
        if continuation.isEmpty || next.rebuildCount == window.limit(for: stage) || pages >= pageLimit {
            switch stage {
            case .unread: next.rebuild = .starred
            case .starred: next.rebuild = .recentRead
            case .recentRead: next.rebuild = nil
            case .all: break
            }
            next.rebuildCount = nil
            next.rebuildPages = nil
            next.continuation = ""
            next.reverse = nil
        }
        try database.transaction {
            if stage != .recentRead {
                try set(stage == .unread ? "order-all" : "order-starred", page.order ?? "newest")
            }
            for entry in items { try saveSummary(entry, visible: stage != .starred) }
            try set("checkpoint", next)
        }
    }

    func restartLegacyRebuild(_ checkpoint: OfflineCheckpoint) throws {
        var next = checkpoint
        next.rebuild = .unread
        next.continuation = ""
        try database.transaction {
            try pruneWindow()
            try set("checkpoint", next)
        }
    }

    func apply(_ page: ChangePage, etag: String?, after checkpoint: OfflineCheckpoint) throws {
        let cursor = try page.next(after: checkpoint.cursor)
        try database.transaction {
            try mergeReading(page)
            var recentReadDirty = checkpoint.recentReadDirty == true
            let deleted = page.deletedEntryIds.map(OfflineDatabase.Value.text)
            if !deleted.isEmpty {
                let placeholders = Self.placeholders(deleted.count)
                try database.run("DELETE FROM entries WHERE id IN (\(placeholders))", deleted)
                try resolveMissingEdits(deleted)
            }
            let readIDs = page.entries.filter { $0.state.read && !$0.state.starred }.map { OfflineDatabase.Value.text($0.id) }
            let knownRead = try readIDs.isEmpty ? [] : Set(database.query("""
                SELECT id FROM entries WHERE id IN (\(Self.placeholders(readIDs.count)))
                """, readIDs) { $0.text(0) })
            for entry in page.entries {
                let state = entry.state
                if state.read && !state.starred, !knownRead.contains(entry.id) {
                    // This API has a modification date, but no publication date.
                    recentReadDirty = true
                    continue
                }
                try database.run("""
                    INSERT INTO entries(id, feed, link, read, starred, revision, modified, label_ids)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                    ON CONFLICT(id) DO UPDATE SET feed = excluded.feed, link = excluded.link,
                        read = excluded.read, starred = excluded.starred, revision = excluded.revision,
                        modified = excluded.modified, label_ids = excluded.label_ids
                    WHERE entries.modified IS NULL OR entries.modified <= excluded.modified
                    """, [.text(entry.id), .text(entry.feedId), .int(entry.linkNumber), .bool(state.read),
                          .bool(state.starred), .int(state.stateRevision), .int(state.modifiedAtMs),
                          .data(try JSONEncoder().encode(entry.labelIds))])
            }
            try set("labels", page.labels)
            try pruneWindow()
            try set("checkpoint", OfflineCheckpoint(cursor: cursor, etag: page.hasMore ? nil : etag,
                                                    recentReadDirty: recentReadDirty))
            try markNavigationDirty()
        }
    }

    func refreshRecentRead(_ items: [Entry]) throws {
        guard var checkpoint = try checkpoint() else { return }
        try database.transaction {
            for entry in items { try saveSummary(entry, visible: true, updateState: true) }
            try pruneWindow()
            checkpoint.recentReadDirty = false
            try set("checkpoint", checkpoint)
        }
    }

    func boundWindow() throws {
        try database.transaction { try pruneWindow() }
    }

    private func pruneWindow() throws {
        // Keep pending edits outside the caps. Cached stars also survive pruning.
        for (read, limit) in [(true, window.recentRead), (false, window.unread)] {
            try database.run("""
                DELETE FROM entries WHERE id IN (
                    SELECT id FROM entries WHERE read = ? AND starred = 0 AND summary IS NOT NULL
                    ORDER BY stamp DESC, link DESC, id DESC LIMIT -1 OFFSET ?
                ) AND NOT EXISTS (SELECT 1 FROM edits WHERE entry = entries.id)
                """, [.bool(read), .int(Int64(limit))])
        }
        for (starred, limit) in [(true, window.starred), (false, window.unread)] {
            try database.run("""
                DELETE FROM entries WHERE id IN (
                    SELECT id FROM entries WHERE starred = ? AND summary IS NULL
                    ORDER BY link DESC, id DESC LIMIT -1 OFFSET ?
                ) AND NOT EXISTS (SELECT 1 FROM edits WHERE entry = entries.id)
                """, [.bool(starred), .int(Int64(limit))])
        }
        try database.run("""
            DELETE FROM entries WHERE summary IS NULL AND read = 1 AND starred = 0
            AND NOT EXISTS (SELECT 1 FROM edits WHERE entry = entries.id)
            """)
    }

    struct ListCursor: Sendable {
        let stamp: Int64
        let link: Int64
        let id: String

        init(_ entry: Entry) {
            stamp = entry.timestamp
            link = entry.linkNumber ?? 0
            id = entry.id
        }
    }

    func entries(in stream: Stream, feedIDs: Set<String>? = nil, limit: Int, after cursor: ListCursor? = nil,
                 readFilter: ReadFilter = .all) throws -> [Entry] {
        let scope: String
        var arguments: [OfflineDatabase.Value]
        let order: String?
        let visibility = readFilter == .starred ? "" : "visible = 1 AND "
        switch stream {
        case .all:
            // Navigation can change independently of entry state.
            let feedIDs = try feedIDs ?? activeFeedIDs()
            guard !feedIDs.isEmpty else { return [] }
            scope = visibility + "feed IN (\(Self.placeholders(feedIDs.count)))"
            arguments = feedIDs.map(OfflineDatabase.Value.text)
            order = try setting("order-all")
        case .starred:
            scope = "local_starred = 1"
            arguments = []
            order = try setting("order-starred")
        case .feed(let feed):
            scope = visibility + "feed = ?"
            arguments = [.text(feed)]
            order = nil
        case .category(let id):
            let feedIDs = try feedIDs ?? Set(navigation()?.folders.first { $0.id == id }?.feeds.map(\.id) ?? [])
            guard !feedIDs.isEmpty else { return [] }
            scope = visibility + "feed IN (\(Self.placeholders(feedIDs.count)))"
            arguments = feedIDs.map(OfflineDatabase.Value.text)
            order = nil
        case .label(let id):
            scope = "EXISTS (SELECT 1 FROM json_each(CAST(label_ids AS TEXT)) WHERE value = ?)"
            arguments = [.int(Int64(id))]
            order = nil
        case .view:
            return []
        }
        let state = switch readFilter {
        case .unread: " AND local_read = 0"
        case .starred: " AND local_starred = 1"
        case .read: " AND local_read = 1"
        case .all: ""
        }
        let direction = order == "oldest" ? "ASC" : "DESC"
        // A read edit can remove the boundary row without changing its sort key.
        var boundary = ""
        if let cursor {
            let comparison = order == "oldest" ? ">" : "<"
            boundary = " AND (stamp, link, id) \(comparison) (?, ?, ?)"
            arguments += [.int(cursor.stamp), .int(cursor.link), .text(cursor.id)]
        }
        return try database.query("""
            SELECT summary, local_read, local_starred, link FROM local_entries
            WHERE summary IS NOT NULL AND \(scope)\(state)\(boundary)
            ORDER BY stamp \(direction), link \(direction), id \(direction) LIMIT ?
            """, arguments + [.int(Int64(limit))], map: decodeEntry)
    }

    func projected(_ entry: Entry) throws -> Entry {
        try projected([entry])[0]
    }

    func projected(_ entries: [Entry]) throws -> [Entry] {
        var entries = entries
        for change in try entryChanges(entries) { change.apply(to: &entries[change.index]) }
        return entries
    }

    func entryChanges(_ entries: [Entry]) throws -> [OfflineEntryChange] {
        guard !entries.isEmpty else { return [] }
        let database = try self.database
        var matches: [String: (Bool, Bool)] = [:]
        for start in stride(from: 0, to: entries.count, by: 250) {
            let ids = entries[start..<min(start + 250, entries.count)].map { OfflineDatabase.Value.text($0.id) }
            let flags = try database.query("""
                SELECT id, local_read, local_starred FROM local_entries
                WHERE id IN (\(Self.placeholders(ids.count)))
                """, ids) { ($0.text(0), $0.int(1) != 0, $0.int(2) != 0) }
            for (id, read, starred) in flags { matches[id] = (read, starred) }
        }
        return entries.enumerated().compactMap { index, entry in
            guard let (read, starred) = matches[entry.id],
                  entry.read != read || entry.starred != starred else { return nil }
            return OfflineEntryChange(index: index, read: read, starred: starred)
        }
    }

    func activeFeedIDs() throws -> Set<String> {
        let saved = try navigation()
        let feeds = (saved?.folders.flatMap(\.feeds) ?? []) + (saved?.uncategorized ?? [])
        return Set(feeds.map(\.id))
    }

    func starCounts() throws -> [Stream: Int] {
        let rows = try database.query("""
            SELECT feed, label_ids FROM local_entries WHERE local_starred = 1
            """) { ($0.text(0), $0.optionalData(1)) }
        var counts: [Stream: Int] = [.all: rows.count]
        let decoder = JSONDecoder()
        for (feed, labels) in rows {
            counts[.feed(feed), default: 0] += 1
            guard let labels else { continue }
            for id in try decoder.decode([Int].self, from: labels) { counts[.label(id), default: 0] += 1 }
        }
        return counts
    }

    func counts(for navigation: NavigationSnapshot) throws -> NavigationSnapshot {
        let changes = try database.query("""
            SELECT feed, label_ids, read - local_read FROM local_entries
            WHERE id IN (SELECT entry FROM edits WHERE read_change = 1) AND read != local_read
            """) { ($0.text(0), $0.optionalData(1), Int($0.int(2))) }
        var deltas = UnreadDeltas()
        let decoder = JSONDecoder()
        for (feed, data, delta) in changes {
            let ids = try data.map { try decoder.decode([Int].self, from: $0) } ?? []
            deltas.add(delta, feed: feed, labels: ids)
        }
        let starredDelta = try database.query("""
            SELECT coalesce(sum(local_starred - starred), 0) FROM local_entries
            WHERE id IN (SELECT entry FROM edits WHERE read_change = 0)
            """) {
            Int($0.int(0))
        }.first ?? 0
        return navigation.adjustingCounts(unreadByFeed: deltas.feeds, unreadByLabel: deltas.labels,
                                          starredDelta: starredDelta)
    }

    func missingSummaries(limit: Int) throws -> [String] {
        let knownStars = try database.query("SELECT count(*) FROM entries WHERE starred = 1 AND summary IS NOT NULL") {
            Int($0.int(0))
        }.first ?? 0
        let stars = try database.query("""
            SELECT id FROM entries WHERE summary IS NULL AND starred = 1 ORDER BY link DESC, id DESC LIMIT ?
            """, [.int(Int64(min(limit, max(0, window.starred - knownStars))))]) { $0.text(0) }
        let unread = try database.query("""
            SELECT id FROM entries WHERE summary IS NULL AND starred = 0 AND read = 0
            ORDER BY link DESC, id DESC LIMIT ?
            """, [.int(Int64(limit - stars.count))]) { $0.text(0) }
        return stars + unread
    }

    func article(_ id: String) throws -> Article? {
        let row = try database.query("""
            SELECT body, label_ids FROM entries WHERE id = ? AND body IS NOT NULL
            """, [.text(id)]) { ($0.data(0), $0.optionalData(1)) }.first
        guard let (body, labelIDs) = row else { return nil }
        var article = try JSONDecoder().decode(Article.self, from: body)
        guard let labelIDs else { return article }
        let ids = Set(try JSONDecoder().decode([Int].self, from: labelIDs))
        article.labels = try labels().filter { ids.contains($0.id) }.map { Article.Label(title: $0.title) }
        return article
    }

    func highlightFeedTitles(for ids: [String], navigation: [String: String]) throws -> [String: String] {
        var titles: [String: String] = [:]
        for start in stride(from: 0, to: ids.count, by: 250) {
            let batch = ids[start..<min(start + 250, ids.count)].map(OfflineDatabase.Value.text)
            let values = Array(repeating: "(?)", count: batch.count).joined(separator: ", ")
            let rows = try database.query("""
                WITH wanted(id) AS (VALUES \(values))
                SELECT wanted.id, coalesce(entry.feed, ''), entry.summary, cache.value FROM wanted
                LEFT JOIN entries entry ON entry.id = wanted.id
                LEFT JOIN settings cache ON cache.key = 'feature:highlight-feed:' || wanted.id
                """, batch) { row in
                let id = row.text(0)
                let title = navigation[row.text(1)]
                    ?? row.optionalData(2).flatMap { try? JSONDecoder().decode(Entry.self, from: $0).feedTitle }
                    ?? row.optionalData(3).flatMap { try? JSONDecoder().decode(String.self, from: $0) }
                return (id, title)
            }
            for (id, title) in rows { titles[id] = title }
        }
        return titles
    }

    func saveHighlightFeedTitles(_ titles: [String: String]) throws {
        try Task.checkCancellation()
        try database.transaction {
            for (id, title) in titles { try set("feature:highlight-feed:\(id)", title) }
            try database.run("""
                DELETE FROM settings WHERE rowid IN (
                    SELECT rowid FROM settings WHERE key GLOB 'feature:highlight-feed:*'
                    ORDER BY rowid DESC LIMIT -1 OFFSET 500
                )
                """)
        }
    }

    func saveBriefingSummaries(_ summaries: [BriefingSummary]) throws {
        try Task.checkCancellation()
        let keys = summaries.map { OfflineDatabase.Value.text("feature:briefing:\($0.id)") }
        let keep = keys.isEmpty ? "" : " AND key NOT IN (\(Self.placeholders(keys.count)))"
        try database.transaction {
            try set("feature:briefing-library", summaries)
            try database.run("DELETE FROM settings WHERE key GLOB 'feature:briefing:*'\(keep)", keys)
        }
    }

    func saveBriefing(_ detail: BriefingDetail) throws {
        try Task.checkCancellation()
        let summaries: [BriefingSummary]? = try setting("feature:briefing-library")
        guard summaries?.contains(where: { $0.id == detail.summary.id }) == true else { return }
        try set("feature:briefing:\(detail.summary.id)", detail)
    }

    func libraryFeature<Value: Codable & Sendable>(_ key: String) throws -> Value? {
        try setting("feature:\(key)")
    }

    func saveLibraryFeature<Value: Codable & Sendable>(_ value: Value, as key: String) throws {
        try Task.checkCancellation()
        try set("feature:\(key)", value)
    }

    func hydrate(_ articles: [Article], requested: ArraySlice<String>, feedIDs: Set<String>) throws {
        let found = Set(articles.map(\.summary.id))
        let missing = requested.filter { !found.contains($0) }.map(OfflineDatabase.Value.text)
        try database.transaction {
            if !missing.isEmpty {
                try database.run("""
                    DELETE FROM entries WHERE id IN (\(Self.placeholders(missing.count))) AND summary IS NULL
                    AND NOT EXISTS (SELECT 1 FROM edits WHERE entry = entries.id)
                    """, missing)
            }
            for article in articles {
                try saveSummary(article.summary, visible: feedIDs.contains(article.summary.feedId), existingOnly: true)
            }
        }
    }

    func downloadCandidates(cap: Int, limit: Int, missingOnly: Bool) throws -> [String] {
        try database.query("""
            WITH pinned AS (
                SELECT id FROM local_entries WHERE body IS NOT NULL AND local_starred = 1
            ), stars AS (
                SELECT id, body IS NULL AS missing FROM local_entries
                WHERE summary IS NOT NULL AND local_starred = 1 AND body IS NULL
                ORDER BY stamp DESC, link DESC, id DESC
                LIMIT max(0, ?1 - (SELECT count(*) FROM pinned))
            ), unread AS (
                SELECT id, body IS NULL AS missing FROM local_entries
                WHERE summary IS NOT NULL AND visible = 1 AND local_starred = 0 AND local_read = 0
                ORDER BY stamp DESC, link DESC, id DESC
                LIMIT max(0, ?1 - (SELECT count(*) FROM pinned) - (SELECT count(*) FROM stars))
            )
            SELECT id FROM (
                SELECT id, 0 AS missing FROM pinned
                UNION ALL SELECT id, missing FROM stars
                UNION ALL SELECT id, missing FROM unread
            ) WHERE ?2 = 0 OR missing = 1 LIMIT ?3
            """, [.int(Int64(cap)), .bool(missingOnly), .int(Int64(limit))]) { $0.text(0) }
    }

    func downloaded(_ id: String) throws -> Bool {
        try database.query("SELECT 1 FROM entries WHERE id = ? AND body IS NOT NULL", [.text(id)]) { _ in true }.first ?? false
    }

    @discardableResult
    func saveArticle(_ article: Article, cap: Int, byteLimit: Int64 = OfflineStore.byteLimit) throws -> Bool {
        try saveArticles([article], cap: cap, byteLimit: byteLimit)
    }

    @discardableResult
    func saveArticles(_ articles: [Article], cap: Int, byteLimit: Int64 = OfflineStore.byteLimit) throws -> Bool {
        guard !articles.isEmpty else { return true }
        let ids = articles.map { OfflineDatabase.Value.text($0.summary.id) }
        return try database.transaction {
            let states = try database.query("""
                SELECT id, local_starred, length(body), full_body FROM local_entries
                WHERE id IN (\(Self.placeholders(ids.count)))
                """, ids) { ($0.text(0), ($0.int(1) != 0, $0.optionalInt(2), $0.int(3) != 0)) }
            let byID = Dictionary(uniqueKeysWithValues: states)
            var pinned = try database.query("""
                SELECT count(*), coalesce(sum(length(body)), 0) FROM local_entries
                WHERE body IS NOT NULL AND local_starred = 1
                """) { OfflineUsage(articles: Int($0.int(0)), bytes: $0.int(1)) }.first ?? OfflineUsage()
            let encoder = JSONEncoder()
            var skipped = false
            for article in articles {
                let id = article.summary.id
                guard let (starred, previousSize, full) = byID[id] else { skipped = true; continue }
                // A background feed download may finish after a manual extraction.
                if full, previousSize != nil, !article.fullText { continue }
                let body = try encoder.encode(article)
                let replacingStar = starred && previousSize != nil
                let otherPinned = pinned.articles - (replacingStar ? 1 : 0)
                let addedBytes = Int64(body.count) - (replacingStar ? previousSize ?? 0 : 0)
                guard otherPinned < cap, pinned.bytes + addedBytes <= byteLimit else { skipped = true; continue }
                try database.run("UPDATE entries SET body = ?, full_body = ? WHERE id = ?",
                                 [.data(body), .bool(article.fullText), .text(id)])
                if starred {
                    if !replacingStar { pinned.articles += 1 }
                    pinned.bytes += addedBytes
                }
            }
            try trim(cap: cap, byteLimit: byteLimit)
            if skipped { return false }
            let saved = try database.query("""
                SELECT count(*) FROM entries WHERE body IS NOT NULL AND id IN (\(Self.placeholders(ids.count)))
                """, ids) { Int($0.int(0)) }.first ?? 0
            return saved == ids.count
        }
    }

    func prune(cap: Int, byteLimit: Int64 = OfflineStore.byteLimit) throws {
        try database.transaction { try trim(cap: cap, byteLimit: byteLimit) }
    }

    private func trim(cap: Int, byteLimit: Int64) throws {
        try database.run("""
            UPDATE entries SET body = NULL, full_body = 0 WHERE id IN (
                SELECT id FROM local_entries WHERE body IS NOT NULL AND local_starred = 0
                AND (visible = 0 OR (local_read = 1 AND full_body = 0))
            )
            """)
        var usage = try usage()
        guard usage.articles > cap || usage.bytes > byteLimit else { return }
        let removable = try database.query("""
            SELECT id, length(body) FROM local_entries WHERE body IS NOT NULL AND local_starred = 0
            ORDER BY local_read DESC, stamp, link, id
            """) { ($0.text(0), $0.int(1)) }
        var evicted: [OfflineDatabase.Value] = []
        for (id, bytes) in removable {
            evicted.append(.text(id))
            usage.articles -= 1
            usage.bytes -= bytes
            if usage.articles <= cap, usage.bytes <= byteLimit { break }
        }
        for start in stride(from: 0, to: evicted.count, by: 250) {
            let ids = Array(evicted[start..<min(start + 250, evicted.count)])
            try database.run("UPDATE entries SET body = NULL, full_body = 0 WHERE id IN (\(Self.placeholders(ids.count)))", ids)
        }
    }

    func usage() throws -> OfflineUsage {
        try database.query("SELECT count(*), coalesce(sum(length(body)), 0) FROM entries WHERE body IS NOT NULL") {
            OfflineUsage(articles: Int($0.int(0)), bytes: $0.int(1))
        }.first ?? OfflineUsage()
    }

    func enqueue(_ entry: Entry, operation: ArticleOperation) throws {
        try database.transaction {
            if try state(for: entry.id) == nil { try saveSummary(entry, visible: false) }
            guard let base = try state(for: entry.id) else { throw PaperError.invalidResponse }
            let edit = OfflineEdit(id: UUID(), entryID: entry.id, operation: operation, base: base,
                                   headline: entry.headline)
            try database.run("INSERT INTO edits(id, entry, read_change, desired, payload) VALUES (?, ?, ?, ?, ?)",
                             [.text(edit.id.uuidString), .text(entry.id), .bool(operation.isReadChange),
                              .bool(operation.value), .data(try JSONEncoder().encode(edit))])
        }
    }

    func edits() throws -> [OfflineEdit] {
        try database.query("SELECT payload FROM edits ORDER BY sequence") {
            try JSONDecoder().decode(OfflineEdit.self, from: $0.data(0))
        }
    }

    func queueHeads() throws -> [OfflineEdit] {
        try database.query("SELECT payload FROM edits WHERE sequence IN (SELECT min(sequence) FROM edits GROUP BY entry) ORDER BY sequence") {
            try JSONDecoder().decode(OfflineEdit.self, from: $0.data(0))
        }
    }

    func retry(_ edit: OfflineEdit) throws {
        try database.run("UPDATE edits SET payload = ? WHERE id = ?",
                         [.data(try JSONEncoder().encode(edit)), .text(edit.id.uuidString)])
    }

    func resolve(_ edit: OfflineEdit, with result: MutationResult) throws {
        try database.transaction {
            let field = OfflineDatabase.Value.bool(edit.operation.isReadChange)
            switch result {
            case .saved(let state):
                try updateState(state, for: edit.entryID)
                try database.run("DELETE FROM edits WHERE id = ?", [.text(edit.id.uuidString)])
                if var next = try database.query("""
                    SELECT payload FROM edits WHERE entry = ? AND read_change = ? ORDER BY sequence LIMIT 1
                    """, [.text(edit.entryID), field], map: { try JSONDecoder().decode(OfflineEdit.self, from: $0.data(0)) }).first {
                    if edit.operation.isReadChange { next.base.read = state.read }
                    else { next.base.starred = state.starred }
                    try retry(next)
                }
            case .conflict(let state):
                try updateState(state, for: edit.entryID)
                try database.run("DELETE FROM edits WHERE entry = ? AND read_change = ?", [.text(edit.entryID), field])
                let headline = try edit.headline ?? entryHeadline(edit.entryID)
                let subject = headline.map { "\"\($0)\"" } ?? "an article"
                let fieldName = edit.operation.isReadChange ? "read status" : "star"
                try addNotice("Paper kept the server's \(fieldName) for \(subject) after it changed on another device.")
            case .missing:
                try database.run("DELETE FROM entries WHERE id = ?", [.text(edit.entryID)])
                try resolveMissingEdits([.text(edit.entryID)])
            }
            try markNavigationDirty()
        }
    }

    private func readingPositions() throws -> ReadingPositions {
        try setting("reading") ?? ReadingPositions()
    }

    private func mergeReading(_ page: ChangePage) throws {
        guard let updates = page.readingProgress, !updates.isEmpty else { return }
        var positions = try readingPositions()
        positions.merge(updates)
        try set("reading", positions)
    }

    func readingPosition(_ entry: Entry, article: Entry) throws -> Double {
        var positions = try readingPositions()
        let value = positions.open(entry, article: article)
        readingBases[entry.id] = positions.base(for: entry.id)
        try set("reading", positions)
        return value
    }

    func savePosition(_ position: Double, for id: String) throws {
        var positions = try readingPositions()
        positions.save(position, for: id, base: readingBases[id])
        try set("reading", positions)
    }

    func replayPositions(_ api: PaperAPI) async throws {
        while true {
            try Task.checkCancellation()
            var positions = try readingPositions()
            let edits = Array(positions.pending.values.prefix(200))
            guard !edits.isEmpty else { return }
            let receipts = try await api.saveReading(edits)
            positions = try readingPositions()
            for (edit, receipt) in zip(edits, receipts) {
                positions.reconcile(receipt, sent: edit)
                if receipt.status == .saved, readingBases[edit.id] == edit.base {
                    readingBases[edit.id] = receipt.updatedAt
                }
            }
            try set("reading", positions)
        }
    }

    func clear() throws {
        navigationRequest = UUID()
        try database.transaction {
            try database.run("DELETE FROM entries")
            var positions = try readingPositions()
            try database.run("DELETE FROM settings WHERE key NOT IN ('notice', 'notices')")
            positions.clearCache()
            readingBases.removeAll()
            if !positions.pending.isEmpty { try set("reading", positions) }
        }
    }

    private func resolveMissingEdits(_ ids: [OfflineDatabase.Value]) throws {
        let scope = "entry IN (\(Self.placeholders(ids.count)))"
        if try database.query("SELECT 1 FROM edits WHERE \(scope) LIMIT 1", ids, map: { _ in true }).first == true {
            try database.run("DELETE FROM edits WHERE \(scope)", ids)
            try addNotice("An article with pending changes was removed from the server.")
        }
    }

    private func entryHeadline(_ id: String) throws -> String? {
        try database.query("SELECT summary FROM entries WHERE id = ? AND summary IS NOT NULL", [.text(id)]) {
            try JSONDecoder().decode(Entry.self, from: $0.data(0)).headline
        }.first
    }

    private func state(for id: String) throws -> OfflineState? {
        try database.query("SELECT read, starred, revision, modified FROM entries WHERE id = ?", [.text(id)]) {
            OfflineState(read: $0.int(0) != 0, starred: $0.int(1) != 0,
                         stateRevision: $0.optionalInt(2), modifiedAtMs: $0.optionalInt(3))
        }.first
    }

    private func updateState(_ state: OfflineState, for id: String, ifOlder: Bool = false) throws {
        try database.run("""
            UPDATE entries SET read = ?, starred = ?, revision = coalesce(?, revision), modified = coalesce(?, modified)
            WHERE id = ? AND (? = 0 OR modified IS NULL OR modified <= ?)
            """, [.bool(state.read), .bool(state.starred), .int(state.stateRevision),
                  .int(state.modifiedAtMs), .text(id), .bool(ifOlder), .int(state.modifiedAtMs ?? Int64.max)])
    }

    private func saveSummary(_ entry: Entry, visible: Bool, existingOnly: Bool = false, updateState: Bool = false) throws {
        let summary = try JSONEncoder().encode(entry)
        let labelIDs = try entry.labels.map { try JSONEncoder().encode($0.compactMap(\.id)) }
            .map(OfflineDatabase.Value.data) ?? .int(nil)
        if existingOnly {
            try database.run("UPDATE entries SET summary = ?, stamp = ?, visible = max(visible, ?) WHERE id = ?",
                             [.data(summary), .int(entry.timestamp), .bool(visible), .text(entry.id)])
        } else {
            try database.run("""
                INSERT INTO entries(id, feed, stamp, link, visible, read, starred, revision, modified, summary, label_ids)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
                ON CONFLICT(id) DO UPDATE SET stamp = excluded.stamp, visible = max(entries.visible, excluded.visible),
                    summary = excluded.summary, label_ids = coalesce(entries.label_ids, excluded.label_ids)
                """, [.text(entry.id), .text(entry.feedId), .int(entry.timestamp), .int(entry.linkNumber ?? 0),
                      .bool(visible), .bool(entry.read), .bool(entry.starred), .int(entry.stateRevision),
                      .int(entry.modifiedAtMs), .data(summary), labelIDs])
        }
        if updateState {
            try self.updateState(OfflineState(read: entry.read, starred: entry.starred,
                                              stateRevision: entry.stateRevision, modifiedAtMs: entry.modifiedAtMs),
                                 for: entry.id, ifOlder: true)
        }
    }

    private func decodeEntry(_ row: OfflineDatabase.Row) throws -> Entry {
        var entry = try JSONDecoder().decode(Entry.self, from: row.data(0))
        entry.read = row.int(1) != 0
        entry.starred = row.int(2) != 0
        entry.linkNumber = row.int(3)
        return entry
    }

    private func setting<T: Decodable>(_ key: String) throws -> T? {
        try database.query("SELECT value FROM settings WHERE key = ?", [.text(key)]) {
            try JSONDecoder().decode(T.self, from: $0.data(0))
        }.first
    }

    private func set<T: Encodable>(_ key: String, _ value: T) throws {
        try database.run("INSERT OR REPLACE INTO settings(key, value) VALUES (?, ?)",
                         [.text(key), .data(try JSONEncoder().encode(value))])
    }

    private static func placeholders(_ count: Int) -> String {
        Array(repeating: "?", count: count).joined(separator: ", ")
    }
}
