import CryptoKit
import Foundation
import SQLite3

struct SyncCursor: Codable, Equatable {
    let time: Int64
    var link: Int64? = nil
}

struct SyncLabel: Codable, Equatable {
    let id: Int
    let title: String
}

struct OfflineState: Codable, Equatable {
    var read: Bool
    var starred: Bool
    var stateRevision: Int64?
    var modifiedAtMs: Int64?

    func matches(_ operation: ArticleOperation) -> Bool {
        (operation.isReadChange ? read : starred) == operation.value
    }

    // Some remote backends can't supply a revision until Paper imports their state.
    func agrees(with other: Self) -> Bool {
        read == other.read && starred == other.starred &&
            (stateRevision == nil || other.stateRevision == nil || stateRevision == other.stateRevision)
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
}

struct OfflineUsage: Equatable {
    var articles = 0
    var bytes: Int64 = 0
}

@MainActor
final class OfflineStore {
    static let byteLimit: Int64 = 200 * 1024 * 1024

    private let database: OfflineDatabase
    private let window: OfflineWindow

    static func directory(for api: PaperAPI) -> URL {
        #if DEBUG && targetEnvironment(simulator)
        if let root = HighlightStore.simulatorQueueDirectory {
            return root.appending(path: "Offline library")
        }
        #endif
        let scope = api.server.url.absoluteString + (api.token == nil ? " no login" : " owner")
        let digest = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
        return .applicationSupportDirectory.appending(path: "Paper/Offline library/\(digest)", directoryHint: .isDirectory)
    }

    init(directory: URL, window: OfflineWindow = OfflineWindow()) throws {
        self.window = window
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
        var directory = directory
        var resources = URLResourceValues()
        resources.isExcludedFromBackup = true
        try directory.setResourceValues(resources)
        let file = directory.appending(path: "Library.sqlite")
        database = try OfflineDatabase(url: file)
        try database.script("""
            PRAGMA auto_vacuum = FULL;
            CREATE TABLE IF NOT EXISTS settings (key TEXT PRIMARY KEY, value BLOB NOT NULL);
            CREATE TABLE IF NOT EXISTS entries (
                id TEXT PRIMARY KEY, feed TEXT NOT NULL, stamp INTEGER NOT NULL DEFAULT 0,
                link INTEGER NOT NULL DEFAULT 0, visible INTEGER NOT NULL DEFAULT 0,
                read INTEGER NOT NULL, starred INTEGER NOT NULL, revision INTEGER, modified INTEGER,
                label_ids BLOB, summary BLOB, body BLOB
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
            CREATE VIEW IF NOT EXISTS local_entries AS
            SELECT entries.*,
                coalesce((SELECT desired FROM edits WHERE entry = entries.id AND read_change = 1
                          ORDER BY sequence DESC LIMIT 1), read) AS local_read,
                coalesce((SELECT desired FROM edits WHERE entry = entries.id AND read_change = 0
                          ORDER BY sequence DESC LIMIT 1), starred) AS local_starred
            FROM entries;
            """)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication],
                                               ofItemAtPath: file.path(percentEncoded: false))
    }

    func checkpoint() throws -> OfflineCheckpoint? { try setting("checkpoint") }
    func labels() throws -> [SyncLabel] { try setting("labels") ?? [] }
    func navigation() throws -> NavigationSnapshot? { try setting("navigation") }
    func saveNavigation(_ navigation: NavigationSnapshot) throws { try set("navigation", navigation) }
    func notice() throws -> String? { try setting("notice") }
    func dismissNotice() throws { try database.run("DELETE FROM settings WHERE key = 'notice'") }

    func startRebuild(_ page: ChangePage) throws {
        guard page.serverTimeMs > 0 else { throw PaperError.invalidResponse }
        try database.transaction {
            try database.run("DELETE FROM entries")
            try database.run("DELETE FROM settings WHERE key IN ('order-all', 'order-starred')")
            try set("labels", page.labels)
            try set("checkpoint", OfflineCheckpoint(cursor: .init(time: page.serverTimeMs), rebuild: .unread))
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
            var recentReadDirty = checkpoint.recentReadDirty == true
            for id in page.deletedEntryIds {
                try database.run("DELETE FROM entries WHERE id = ?", [.text(id)])
                try resolveMissingEdits(for: id)
            }
            for entry in page.entries {
                let state = entry.state
                if state.read && !state.starred, try self.state(for: entry.id) == nil {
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

    func entries(in stream: Stream, feedIDs: Set<String>, limit: Int) throws -> [Entry] {
        let scope: String
        let arguments: [OfflineDatabase.Value]
        let order: String?
        switch stream {
        case .all:
            // Navigation can change independently of entry state.
            guard !feedIDs.isEmpty else { return [] }
            scope = "visible = 1 AND feed IN (\(Self.placeholders(feedIDs.count)))"
            arguments = feedIDs.map(OfflineDatabase.Value.text)
            order = try setting("order-all")
        case .starred:
            scope = "local_starred = 1"
            arguments = []
            order = try setting("order-starred")
        case .feed(let feed):
            scope = "visible = 1 AND feed = ?"
            arguments = [.text(feed)]
            order = nil
        case .category:
            guard !feedIDs.isEmpty else { return [] }
            scope = "visible = 1 AND feed IN (\(Self.placeholders(feedIDs.count)))"
            arguments = feedIDs.map(OfflineDatabase.Value.text)
            order = nil
        case .view:
            return []
        }
        let direction = order == "oldest" ? "ASC" : "DESC"
        return try database.query("""
            SELECT summary, local_read, local_starred FROM local_entries WHERE summary IS NOT NULL AND \(scope)
            ORDER BY stamp \(direction), link \(direction), id \(direction) LIMIT ?
            """, arguments + [.int(Int64(limit))], map: decodeEntry)
    }

    func projected(_ entry: Entry) throws -> Entry {
        var entry = entry
        if let flags = try database.query("SELECT local_read, local_starred FROM local_entries WHERE id = ?",
                                          [.text(entry.id)], map: { ($0.int(0) != 0, $0.int(1) != 0) }).first {
            (entry.read, entry.starred) = flags
        }
        return entry
    }

    func counts(for navigation: NavigationSnapshot) throws -> NavigationSnapshot {
        let deltas = try database.query("""
            SELECT feed, sum(read - local_read) FROM local_entries
            WHERE visible = 1 AND read != local_read GROUP BY feed
            """) { ($0.text(0), Int($0.int(1))) }
        let byFeed = Dictionary(uniqueKeysWithValues: deltas)
        func count(_ feed: Feed) -> Feed {
            Feed(id: feed.id, title: feed.title, url: feed.url, unread: max(0, feed.unread + (byFeed[feed.id] ?? 0)))
        }
        let feeds = navigation.folders.flatMap(\.feeds) + navigation.uncategorized
        let unread = Set(feeds.map(\.id)).reduce(navigation.unread) { $0 + (byFeed[$1] ?? 0) }
        let starredDelta = try database.query("SELECT coalesce(sum(local_starred - starred), 0) FROM local_entries") {
            Int($0.int(0))
        }.first ?? 0
        return NavigationSnapshot(unread: max(0, unread), starred: max(0, navigation.starred + starredDelta),
                                  folders: navigation.folders.map { folder in
            let feeds = folder.feeds.map(count)
            return Folder(id: folder.id, title: folder.title, unread: feeds.reduce(0) { $0 + $1.unread }, feeds: feeds)
        }, uncategorized: navigation.uncategorized.map(count), savedViews: navigation.savedViews)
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

    func discardMissingSummary(_ id: String) throws {
        try database.run("""
            DELETE FROM entries WHERE id = ? AND summary IS NULL
            AND NOT EXISTS (SELECT 1 FROM edits WHERE entry = entries.id)
            """, [.text(id)])
    }

    func article(_ id: String) throws -> Article? {
        let row = try database.query("""
            SELECT body, label_ids FROM entries WHERE id = ? AND body IS NOT NULL
            """, [.text(id)]) { ($0.data(0), $0.optionalData(1)) }.first
        guard let (body, labelIDs) = row else { return nil }
        let article = try JSONDecoder().decode(Article.self, from: body)
        guard let labelIDs else { return article }
        let ids = Set(try JSONDecoder().decode([Int].self, from: labelIDs))
        let titles = try labels().filter { ids.contains($0.id) }.map { Article.Label(title: $0.title) }
        return Article(summary: article.summary, author: article.author, url: article.url,
                       contentHtml: article.contentHtml, fullText: article.fullText, labels: titles)
    }

    func hydrate(_ article: Article, visible: Bool) throws {
        try saveSummary(article.summary, visible: visible, existingOnly: true)
    }

    func downloadCandidates(cap: Int) throws -> [String] {
        let pinned = try database.query("""
            SELECT id FROM local_entries WHERE body IS NOT NULL AND local_starred = 1
            """) { $0.text(0) }
        let stars = try database.query("""
            SELECT id FROM local_entries WHERE summary IS NOT NULL AND local_starred = 1 AND body IS NULL
            ORDER BY stamp DESC, link DESC, id DESC LIMIT ?
            """, [.int(Int64(max(0, cap - pinned.count)))]) { $0.text(0) }
        let unread = try database.query("""
            SELECT id FROM local_entries WHERE summary IS NOT NULL AND visible = 1 AND local_starred = 0 AND local_read = 0
            ORDER BY stamp DESC, link DESC, id DESC LIMIT ?
            """, [.int(Int64(max(0, cap - pinned.count - stars.count)))]) { $0.text(0) }
        return pinned + stars + unread
    }

    func downloaded(_ id: String) throws -> Bool {
        try database.query("SELECT 1 FROM entries WHERE id = ? AND body IS NOT NULL", [.text(id)]) { _ in true }.first ?? false
    }

    func saveArticle(_ article: Article, cap: Int, byteLimit: Int64 = OfflineStore.byteLimit) throws {
        let id = OfflineDatabase.Value.text(article.summary.id)
        let body = try JSONEncoder().encode(article)
        try database.transaction {
            let pinned = try database.query("""
                SELECT count(*), coalesce(sum(length(body)), 0) FROM local_entries
                WHERE body IS NOT NULL AND local_starred = 1 AND id != ?
                """, [id]) { OfflineUsage(articles: Int($0.int(0)), bytes: $0.int(1)) }.first ?? OfflineUsage()
            guard pinned.articles < cap, pinned.bytes + Int64(body.count) <= byteLimit else { return }
            try database.run("UPDATE entries SET body = ? WHERE id = ?",
                             [.data(body), id])
            try trim(cap: cap, byteLimit: byteLimit)
        }
    }

    func prune(cap: Int, byteLimit: Int64 = OfflineStore.byteLimit) throws {
        try database.transaction { try trim(cap: cap, byteLimit: byteLimit) }
    }

    private func trim(cap: Int, byteLimit: Int64) throws {
        try database.run("""
            UPDATE entries SET body = NULL WHERE id IN (
                SELECT id FROM local_entries WHERE body IS NOT NULL AND local_starred = 0 AND (local_read = 1 OR visible = 0)
            )
            """)
        var usage = try usage()
        guard usage.articles > cap || usage.bytes > byteLimit else { return }
        let removable = try database.query("""
            SELECT id, length(body) FROM local_entries WHERE body IS NOT NULL AND local_starred = 0
            ORDER BY stamp, link, id
            """) { ($0.text(0), $0.int(1)) }
        for (id, bytes) in removable {
            try database.run("UPDATE entries SET body = NULL WHERE id = ?", [.text(id)])
            usage.articles -= 1
            usage.bytes -= bytes
            if usage.articles <= cap, usage.bytes <= byteLimit { break }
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
            let edit = OfflineEdit(id: UUID(), entryID: entry.id, operation: operation, base: base)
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
            switch result {
            case .saved(let state):
                try updateState(state, for: edit.entryID)
                try database.run("DELETE FROM edits WHERE id = ?", [.text(edit.id.uuidString)])
                if var next = try database.query("SELECT payload FROM edits WHERE entry = ? ORDER BY sequence LIMIT 1",
                    [.text(edit.entryID)], map: { try JSONDecoder().decode(OfflineEdit.self, from: $0.data(0)) }).first {
                    next.base = state
                    try retry(next)
                }
            case .conflict(let state):
                try updateState(state, for: edit.entryID)
                try database.run("DELETE FROM edits WHERE entry = ?", [.text(edit.entryID)])
                try set("notice", "Paper kept the server's version of an article changed on another device. Its pending changes were dropped.")
            case .missing:
                try database.run("DELETE FROM entries WHERE id = ?", [.text(edit.entryID)])
                try resolveMissingEdits(for: edit.entryID)
            }
        }
    }

    func clear() throws {
        try database.transaction {
            try database.run("DELETE FROM entries")
            try database.run("DELETE FROM settings WHERE key != 'notice'")
        }
    }

    private func resolveMissingEdits(for id: String) throws {
        if try database.query("SELECT 1 FROM edits WHERE entry = ? LIMIT 1", [.text(id)], map: { _ in true }).first == true {
            try database.run("DELETE FROM edits WHERE entry = ?", [.text(id)])
            try set("notice", "An article with pending changes was removed from the server.")
        }
    }

    private func state(for id: String) throws -> OfflineState? {
        try database.query("SELECT read, starred, revision, modified FROM entries WHERE id = ?", [.text(id)]) {
            OfflineState(read: $0.int(0) != 0, starred: $0.int(1) != 0,
                         stateRevision: $0.optionalInt(2), modifiedAtMs: $0.optionalInt(3))
        }.first
    }

    private func updateState(_ state: OfflineState, for id: String) throws {
        try database.run("""
            UPDATE entries SET read = ?, starred = ?, revision = coalesce(?, revision), modified = coalesce(?, modified)
            WHERE id = ?
            """, [.bool(state.read), .bool(state.starred), .int(state.stateRevision),
                  .int(state.modifiedAtMs), .text(id)])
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
        if updateState, let current = try state(for: entry.id),
           (current.modifiedAtMs ?? 0) <= (entry.modifiedAtMs ?? Int64.max) {
            try self.updateState(OfflineState(read: entry.read, starred: entry.starred,
                                              stateRevision: entry.stateRevision, modifiedAtMs: entry.modifiedAtMs),
                                 for: entry.id)
        }
    }

    private func decodeEntry(_ row: OfflineDatabase.Row) throws -> Entry {
        var entry = try JSONDecoder().decode(Entry.self, from: row.data(0))
        entry.read = row.int(1) != 0
        entry.starred = row.int(2) != 0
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
