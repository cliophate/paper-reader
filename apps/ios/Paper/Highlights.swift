import CryptoKit
import Foundation
import Observation

struct PassageAnchor: Codable, Equatable, Sendable {
    enum Body: String, Codable, Sendable { case feed, full }

    struct Quote: Codable, Equatable, Sendable {
        let exact: String
        let prefix: String
        let suffix: String
    }

    struct Position: Codable, Equatable, Sendable {
        let start: Int
        let end: Int
    }

    let body: Body
    let quote: Quote
    let position: Position
}

struct LibraryAnnotation: Codable, Equatable, Sendable {
    var id: Int
    let entryId: String
    var parentId: Int?
    var anchor: PassageAnchor?
    var note: String
    let createdAt: String
    let title: String
    let author: String
    let publishedAt: String
    let url: String?
    // Older saved library pages predate revision tracking.
    var revision: Int? = nil
}

struct LibraryAnnotationPage: Codable, Sendable {
    var items: [LibraryAnnotation]
    var parents: [Int: PassageAnchor]
    var next: Int?

    func includingParents(for rows: [LibraryAnnotation]) -> [LibraryAnnotation] {
        var ids = Set(rows.map(\.id))
        var complete = rows
        for row in rows {
            guard let parent = row.parentId, ids.insert(parent).inserted, let anchor = parents[parent] else { continue }
            var mark = row
            mark.id = parent
            mark.parentId = nil
            mark.note = ""
            mark.anchor = anchor
            mark.revision = nil
            complete.append(mark)
        }
        return complete
    }

    mutating func append(_ page: Self) {
        items.append(contentsOf: page.items)
        parents.merge(page.parents) { _, latest in latest }
        next = page.next
    }
}

struct NoteTarget: Identifiable, Sendable {
    let id = UUID()
    let parent: Int
    let anchor: PassageAnchor
    let source: LibraryAnnotation
    let notes: [LibraryAnnotation]
    var newHighlight: HighlightCreate? = nil
}

struct HighlightCreate: Codable, Equatable, Sendable {
    let entryId: String
    let anchor: PassageAnchor
    let clientId: UUID
}

struct HighlightReceipt: Decodable, Sendable {
    let id: Int
}

protocol HighlightTransport: Sendable {
    func createHighlight(_ create: HighlightCreate) async throws -> HighlightReceipt
    func createNote(entryId: String, parentId: Int, note: String, clientId: UUID) async throws -> HighlightReceipt
    func editNote(entryId: String, id: Int, revision: Int, note: String) async throws
    func deleteHighlight(id: Int, revision: Int) async throws
}

struct ReaderHighlight: Encodable, Identifiable, Equatable, Sendable {
    let id: String
    let anchor: PassageAnchor
    let noteCount: Int
    var hasNotes: Bool { noteCount > 0 }
}

struct HighlightRetry: Codable, Equatable, Sendable {
    let firstFailure: Date
    let lastFailure: Date
    let attempts: Int
    let rejection: String?

    init(after error: any Error, previous: HighlightRetry?, now: Date) {
        firstFailure = previous?.firstFailure ?? now
        lastFailure = now
        attempts = (previous?.attempts ?? 0) + 1
        rejection = Self.isRejection(error) ? error.localizedDescription : nil
    }

    var due: Date? {
        guard rejection == nil else { return nil }
        return lastFailure.addingTimeInterval(min(120, pow(2, Double(min(attempts, 7)))))
    }

    func issue(at now: Date) -> String? {
        if let rejection { return "Couldn't save the highlight change. \(rejection)" }
        if attempts >= 8 || now.timeIntervalSince(firstFailure) >= 300 {
            return "A highlight change is still waiting to sync."
        }
        return nil
    }

    static func isRejection(_ error: any Error) -> Bool {
        guard let error = error as? PaperError, case let .server(status, _) = error else { return false }
        return (400..<500).contains(status) && ![408, 425, 429].contains(status)
    }
}

@Observable @MainActor
final class HighlightStore {
    struct Pending: Codable, Identifiable, Equatable, Sendable {
        enum Action: Codable, Equatable, Sendable {
            case create(HighlightCreate, remove: Bool)
            case delete(id: Int, revision: Int)
            case note(LibraryAnnotation, create: Bool)
        }

        let id: UUID
        let entryId: String
        var action: Action
        var retry: HighlightRetry?
        var source: LibraryAnnotation?

        // Keep UUIDs for idempotent POSTs. SQLite assigns only positive IDs.
        var localID: Int {
            HighlightStore.localID(id)
        }

        func apply(to rows: inout [LibraryAnnotation], receipt: Int? = nil) {
            switch action {
            case let .create(create, remove):
                guard !remove || receipt != nil else { return }
                let id = receipt ?? localID
                guard !rows.contains(where: { $0.id == id }) else { return }
                var item = source ?? LibraryAnnotation(id: id, entryId: entryId, parentId: nil, anchor: nil, note: "",
                    createdAt: "", title: "", author: "", publishedAt: "", url: nil)
                item.id = id
                item.anchor = create.anchor
                item.revision = 1
                rows.insert(item, at: 0)
            case let .delete(id, _):
                rows.removeAll { $0.id == id || $0.parentId == id }
            case let .note(note, create):
                // The parent can be outside the cached library page, or the
                // reader might be reopening this edit without a connection.
                if let source, source.id == note.parentId, !rows.contains(where: { $0.id == source.id }) {
                    rows.append(source)
                }
                var item = note
                if create { item.id = receipt ?? localID }
                if let index = rows.firstIndex(where: { $0.id == item.id }) {
                    let saved = rows[index]
                    if saved.revision == item.revision, saved.note == item.note { return }
                    if receipt != nil, (saved.revision ?? 0) >= (item.revision ?? 0) { return }
                    rows[index] = item
                } else {
                    rows.insert(item, at: 0)
                }
                if let index = rows.firstIndex(where: { $0.id == item.parentId }) {
                    rows[index].revision = rows[index].revision.map { $0 + 1 }
                }
            }
        }
    }

    struct Changes: Sendable {
        let edits: [Pending]

        func applying(to items: [LibraryAnnotation]) -> [LibraryAnnotation] {
            var rows = items
            for edit in edits { edit.apply(to: &rows) }
            return rows
        }
    }

    private enum QueueLoadResult: Sendable {
        case loaded([Pending])
        case missing
        case failed
    }

    private enum Wake: Sendable {
        case changed, foreground, network(Bool), retry(String)
    }

    private static let annotationCacheLimit = 100

    private let file: URL
    @ObservationIgnored private let encoder = JSONEncoder()
    @ObservationIgnored private let decoder = JSONDecoder()
    @ObservationIgnored private var directoryCreated = false
    private var pending: [Pending] = []
    private var annotations: [String: [LibraryAnnotation]] = [:]
    @ObservationIgnored private var receipts: [Int: Int] = [:]
    @ObservationIgnored private weak var offline: OfflineLibrary?
    private(set) var version = 0

    var changes: Changes { Changes(edits: pending) }
    @ObservationIgnored private var annotationOrder: [String] = []
    @ObservationIgnored private var refreshTokens: [String: UUID] = [:]
    private var loadIssues: [String: String] = [:]
    private var storageIssue: String?
    @ObservationIgnored private var loaded = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var replaying = false
    @ObservationIgnored private var inFlight: UUID?
    @ObservationIgnored private var worker: UUID?
    @ObservationIgnored private var wake: AsyncStream<Wake>.Continuation?
    #if DEBUG && targetEnvironment(simulator)
    private(set) var testLastClientID: UUID?
    #endif

    convenience init(server: PaperServer, offline: OfflineLibrary) {
        let directory = URL.applicationSupportDirectory.appending(path: "Paper/Highlight queue", directoryHint: .isDirectory)
        #if DEBUG && targetEnvironment(simulator)
        let root = Self.simulatorQueueDirectory ?? directory
        #else
        let root = directory
        #endif
        let digest = SHA256.hash(data: Data(server.url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        self.init(file: root.appending(path: "\(digest).json"), loadImmediately: false)
        self.offline = offline
    }

    #if DEBUG && targetEnvironment(simulator)
    static var simulatorQueueDirectory: URL? {
        guard PaperAPI.hasSimulatorFixtures else { return nil }
        let run = ProcessInfo.processInfo.environment["PAPER_UI_FIXTURE_RUN"].flatMap(UUID.init(uuidString:))
        return URL.temporaryDirectory.appending(path: "Paper simulator \(run?.uuidString ?? "fixtures")")
    }
    #endif

    init(file: URL, loadImmediately: Bool = true) {
        self.file = file
        guard loadImmediately else { return }
        PerformanceTrace.measure("HighlightStore.init") {
            do {
                pending = try decoder.decode([Pending].self, from: Data(contentsOf: file))
                loaded = true
            } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
                loaded = true
            } catch {
                storageIssue = "Paper couldn't read the local highlight queue."
            }
        }
    }

    func loadIfNeeded() async {
        guard !loaded, storageIssue == nil else { return }
        if let loadTask {
            await loadTask.value
            return
        }
        let file = self.file
        let task = Task {
            await PerformanceTrace.measureAsync("HighlightStore.loadIfNeeded") {
                let result = await Self.readPendingFile(at: file)
                switch result {
                case let .loaded(items):
                    if pending.isEmpty {
                        pending = items
                    } else {
                        let existing = Set(pending.map(\.id))
                        pending = items.filter { !existing.contains($0.id) } + pending
                    }
                    loaded = true
                case .missing:
                    loaded = true
                case .failed:
                    storageIssue = "Paper couldn't read the local highlight queue."
                }
            }
        }
        loadTask = task
        await task.value
        loadTask = nil
    }

    @concurrent
    private nonisolated static func readPendingFile(at file: URL) async -> QueueLoadResult {
        do {
            let data = try Data(contentsOf: file)
            return .loaded(try JSONDecoder().decode([Pending].self, from: data))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return .missing
        } catch {
            return .failed
        }
    }

    var hasPending: Bool { !pending.isEmpty }

    func rows(for entryId: String) -> [LibraryAnnotation] {
        Changes(edits: pending.filter { $0.entryId == entryId }).applying(to: annotations[entryId] ?? [])
    }

    func highlights(for entryId: String) -> [ReaderHighlight] {
        let items = rows(for: entryId)
        var noteCounts: [Int: Int] = [:]
        for item in items {
            if let parent = item.parentId { noteCounts[parent, default: 0] += 1 }
        }
        var localIDs = [Int: String]()
        for edit in pending where edit.entryId == entryId {
            if case .create = edit.action { localIDs[edit.localID] = edit.id.uuidString }
        }
        return items.compactMap { item in
            guard let anchor = item.anchor, item.parentId == nil else { return nil }
            return ReaderHighlight(id: localIDs[item.id] ?? String(item.id), anchor: anchor,
                                   noteCount: noteCounts[item.id, default: 0])
        }
    }

    private func resolvedID(_ id: String) -> Int? {
        if let number = Int(id) { return receipts[number] ?? number }
        guard let uuid = UUID(uuidString: id) else { return nil }
        let local = Self.localID(uuid)
        return receipts[local] ?? local
    }

    nonisolated static func localID(_ id: UUID) -> Int {
        -Int(id.uuidString.replacingOccurrences(of: "-", with: "").prefix(15), radix: 16)! - 1
    }

    func target(_ id: String, in entryId: String) -> NoteTarget? {
        guard let parent = resolvedID(id) else { return nil }
        let items = rows(for: entryId)
        guard let row = items.first(where: { $0.id == parent }), let anchor = row.anchor else { return nil }
        return NoteTarget(parent: parent, anchor: anchor, source: row, notes: items.filter { $0.parentId == parent })
    }

    func noteTarget(for anchor: PassageAnchor, in article: Article) -> NoteTarget {
        let entryId = article.summary.id
        let items = rows(for: entryId)
        if let row = items.first(where: { $0.parentId == nil && $0.anchor == anchor }) {
            return NoteTarget(parent: row.id, anchor: anchor, source: row, notes: items.filter { $0.parentId == row.id })
        }
        let create = HighlightCreate(entryId: entryId, anchor: anchor, clientId: UUID())
        var row = source(for: article)
        row.id = Self.localID(create.clientId)
        row.anchor = anchor
        row.revision = 1
        return NoteTarget(parent: row.id, anchor: anchor, source: row, notes: [], newHighlight: create)
    }

    func saveNote(_ text: String, target: NoteTarget, editing note: LibraryAnnotation?) -> Bool {
        let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty, text.utf16.count <= 32_000 else { return false }
        let entryId = target.source.entryId
        var item = note ?? target.source
        item.parentId = receipts[target.parent] ?? target.parent
        item.anchor = nil
        item.note = value
        if let note {
            guard let revision = note.revision else { return false }
            item.id = receipts[note.id] ?? note.id
            item.revision = revision + 1
        } else {
            item.revision = 1
        }
        var parent = target.source
        if parent.anchor == nil {
            parent.anchor = target.anchor
            parent.parentId = nil
            parent.note = ""
            parent.revision = nil
        }
        parent.id = receipts[target.parent] ?? target.parent
        let edit = Pending(id: UUID(), entryId: entryId, action: .note(item, create: note == nil), source: parent)
        // A selection becomes a highlight only when the note is saved. Persist
        // both together so cancelling the editor never leaves an empty highlight.
        if let create = target.newHighlight {
            let mark = Pending(id: create.clientId, entryId: entryId, action: .create(create, remove: false), source: parent)
            return enqueue(pending + [mark, edit])
        }
        return enqueue(pending + [edit])
    }

    func issue(for entryId: String) -> String? {
        storageIssue ?? pending.first { $0.entryId == entryId }?.retry?.issue(at: .now) ?? loadIssues[entryId]
    }

    func hasFailedChange(for entryId: String) -> Bool {
        pending.first { $0.entryId == entryId }?.retry?.issue(at: .now) != nil
    }

    func retryChange(for entryId: String) {
        wake?.yield(.retry(entryId))
    }

    func hasNotes(highlight id: String, in entryId: String) -> Bool {
        target(id, in: entryId)?.notes.isEmpty == false
    }

    private func source(for article: Article) -> LibraryAnnotation {
        LibraryAnnotation(id: 0, entryId: article.summary.id, parentId: nil, anchor: nil, note: "",
                          createdAt: Date.now.ISO8601Format(), title: article.summary.title, author: article.author,
                          publishedAt: article.summary.date.ISO8601Format(), url: article.url)
    }

    @discardableResult
    func add(_ anchor: PassageAnchor, to entryId: String, article: Article? = nil, clientId: UUID = UUID()) -> Bool {
        let create = HighlightCreate(entryId: entryId, anchor: anchor, clientId: clientId)
        let source = article.map { self.source(for: $0) }
        return enqueue(pending + [Pending(id: clientId, entryId: entryId, action: .create(create, remove: false), source: source)])
    }

    @discardableResult
    func remove(_ id: String, from entryId: String) -> Bool {
        var next = pending
        if let local = UUID(uuidString: id),
           let index = next.firstIndex(where: { $0.id == local && $0.entryId == entryId }),
           case let .create(create, _) = next[index].action {
            // The server might already have accepted the create. Keep its UUID
            // until the receipt supplies the ID the delete needs.
            next[index].action = .create(create, remove: true)
            let parent = next[index].localID
            next.removeAll {
                guard case let .note(row, _) = $0.action else { return false }
                return row.parentId == parent
            }
        } else if let id = resolvedID(id),
                  let item = rows(for: entryId).first(where: { $0.id == id && $0.anchor != nil && $0.parentId == nil }),
                  let revision = item.revision,
                  !next.contains(where: { edit in
                      guard edit.entryId == entryId, case let .delete(target, _) = edit.action else { return false }
                      return target == id
                  }) {
            next.append(Pending(id: UUID(), entryId: entryId, action: .delete(id: id, revision: revision)))
        } else {
            return false
        }
        return enqueue(next)
    }

    func undoRemoval(_ id: String, anchor: PassageAnchor, in entryId: String) -> Bool {
        if let local = UUID(uuidString: id),
           let index = pending.firstIndex(where: { $0.entryId == entryId && $0.id == local }),
           case let .create(create, remove: true) = pending[index].action {
            var next = pending
            next[index].action = .create(create, remove: false)
            return enqueue(next)
        }
        if let remote = resolvedID(id), let edit = pending.first(where: { edit in
            guard edit.entryId == entryId, edit.retry == nil, edit.id != inFlight,
                  case let .delete(target, _) = edit.action else { return false }
            return target == remote
        }) {
            return enqueue(pending.filter { $0.id != edit.id })
        }
        return add(anchor, to: entryId)
    }

    func cancelFailedChange(for entryId: String) {
        guard let edit = pending.first(where: { $0.entryId == entryId }),
              edit.id != inFlight, edit.retry?.issue(at: .now) != nil else { return }
        _ = enqueue(pending.filter { other in
            if other.id == edit.id { return false }
            if case let .note(row, _) = other.action {
                return row.parentId != edit.localID && row.id != edit.localID
            }
            return true
        })
    }

    func refresh(entryId: String, api: PaperAPI, onExpired: @MainActor () -> Void) async {
        await loadIfNeeded()
        let token = UUID()
        refreshTokens[entryId] = token
        defer {
            if refreshTokens[entryId] == token { refreshTokens[entryId] = nil }
        }
        if annotations[entryId] == nil, let offline {
            let saved = await offline.savedAnnotations(entryId)
            if let saved, refreshTokens[entryId] == token { cacheAnnotations(saved, for: entryId) }
        }
        do {
            let items = try await api.annotations(entryId)
            try Task.checkCancellation()
            guard refreshTokens[entryId] == token else { return }
            cacheAnnotations(items, for: entryId)
            loadIssues[entryId] = nil
            await offline?.saveLibraryFeature(items, as: "annotations:" + entryId)
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch {
            if refreshTokens[entryId] == token {
                loadIssues[entryId] = HighlightRetry.isRejection(error)
                    ? "Couldn't load highlights. \(error.localizedDescription)" : nil
            }
        }
    }

    private func cacheAnnotations(_ items: [LibraryAnnotation], for entryId: String) {
        annotations[entryId] = items
        annotationOrder.removeAll { $0 == entryId }
        annotationOrder.append(entryId)
        guard annotations.count > Self.annotationCacheLimit else { return }
        let pinned = Set(pending.map(\.entryId)).union(refreshTokens.keys)
        var kept: [String] = []
        kept.reserveCapacity(annotationOrder.count)
        for id in annotationOrder {
            if annotations.count > Self.annotationCacheLimit, id != entryId, !pinned.contains(id) {
                annotations[id] = nil
                loadIssues[id] = nil
            } else {
                kept.append(id)
            }
        }
        annotationOrder = kept
    }

    private var queueHeads: [Pending] {
        var entries: Set<String> = []
        return pending.filter { entries.insert($0.entryId).inserted }
    }

    @discardableResult
    func replay(
        using api: any HighlightTransport, expedite: Bool = false, retryEntry: String? = nil,
        now: () -> Date = { .now }, onExpired: @MainActor () -> Void = {}
    ) async -> Set<String> {
        await loadIfNeeded()
        guard loaded, !replaying else { return [] }
        replaying = true
        defer {
            replaying = false
            inFlight = nil
        }
        var blocked: Set<String> = []
        var updated: Set<String> = []

        while !Task.isCancelled, let edit = queueHeads.first(where: {
            guard !blocked.contains($0.entryId) else { return false }
            if $0.entryId == retryEntry || $0.retry == nil { return true }
            guard let due = $0.retry?.due else { return false }
            return expedite || due <= now()
        }) {
            inFlight = edit.id
            var created: Int?
            do {
                switch edit.action {
                case let .create(create, _):
                    #if DEBUG && targetEnvironment(simulator)
                    if PaperAPI.hasSimulatorFixtures { testLastClientID = create.clientId }
                    #endif
                    let receipt = try await api.createHighlight(create)
                    created = receipt.id
                case let .note(row, create):
                    guard let parent = row.parentId, parent > 0 else { throw PaperError.invalidResponse }
                    if create {
                        created = try await api.createNote(entryId: edit.entryId, parentId: parent,
                                                          note: row.note, clientId: edit.id).id
                    } else {
                        guard row.id > 0, let revision = row.revision else { throw PaperError.invalidResponse }
                        try await api.editNote(entryId: edit.entryId, id: row.id, revision: revision - 1, note: row.note)
                    }
                case let .delete(id, revision):
                    try await api.deleteHighlight(id: id, revision: revision)
                }
            } catch PaperError.expiredSignIn {
                onExpired()
                return updated
            } catch is CancellationError {
                return updated
            } catch {
                if Task.isCancelled { return updated }
                var next = pending
                if let index = next.firstIndex(where: { $0.id == edit.id }) {
                    next[index].retry = HighlightRetry(after: error, previous: edit.retry, now: now())
                    guard save(next) else { return updated }
                }
                blocked.insert(edit.entryId)
                continue
            }

            var next = pending
            guard let index = next.firstIndex(where: { $0.id == edit.id }) else { continue }
            // Commit the receipt and every dependent queue reference atomically.
            if let created {
                for i in next.indices where next[i].entryId == edit.entryId {
                    guard case let .note(item, create) = next[i].action else { continue }
                    var row = item
                    if row.parentId == edit.localID {
                        row.parentId = created
                        next[i].source?.id = created
                    }
                    if row.id == edit.localID { row.id = created }
                    next[i].action = .note(row, create: create)
                }
            }
            if let id = created, case .create(_, remove: true) = next[index].action {
                next[index].action = .delete(id: id, revision: 1)
                next[index].retry = nil
            } else {
                next.remove(at: index)
            }
            guard save(next) else { return updated }

            // Ignore any list response started before this mutation committed.
            refreshTokens[edit.entryId] = nil
            if let created { receipts[edit.localID] = created }
            var current = annotations[edit.entryId] ?? []
            edit.apply(to: &current, receipt: created)
            cacheAnnotations(current, for: edit.entryId)
            version += 1
            updated.insert(edit.entryId)
        }
        return updated
    }

    func syncWhileActive(api: PaperAPI, onExpired: @MainActor () -> Void) async {
        PerformanceTrace.mark("HighlightStore.syncWhileActive")
        await loadIfNeeded()
        await Task.yield()
        guard !Task.isCancelled else { return }
        let id = UUID()
        let (events, continuation) = AsyncStream<Wake>.makeStream()
        var timer: Task<Void, Never>?
        var wasReachable: Bool?
        worker = id
        wake = continuation
        continuation.yield(.foreground)
        let makeWatcher = {
            NetworkPathWatcher(label: "Paper highlight connectivity") { reachable in
                continuation.yield(.network(reachable))
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        let watcher: NetworkPathWatcher? = PaperAPI.hasSimulatorFixtures ? nil : makeWatcher()
        #else
        let watcher: NetworkPathWatcher? = makeWatcher()
        #endif
        defer {
            timer?.cancel()
            watcher?.cancel()
            continuation.finish()
            if worker == id {
                worker = nil
                wake = nil
            }
        }

        for await event in events {
            guard !Task.isCancelled else { return }
            var expedite = false
            var retryEntry: String?
            switch event {
            case .changed: break
            case .foreground: expedite = true
            case let .retry(entryId): retryEntry = entryId
            case let .network(reachable):
                let reconnected = wasReachable == false && reachable
                wasReachable = reachable
                guard reconnected else { continue }
                expedite = true
            }
            timer?.cancel()
            var expired = false
            let updated = await replay(using: api, expedite: expedite, retryEntry: retryEntry, onExpired: {
                expired = true
                onExpired()
            })
            if expired { return }
            for entryId in updated {
                guard !Task.isCancelled else { return }
                await refresh(entryId: entryId, api: api, onExpired: onExpired)
            }
            if storageIssue == nil, let due = queueHeads.compactMap(nextAttempt).min() {
                timer = Task {
                    do { try await Task.sleep(for: .seconds(max(1, due.timeIntervalSinceNow))) }
                    catch { return }
                    continuation.yield(.changed)
                }
            }
        }
    }

    private func nextAttempt(_ edit: Pending) -> Date? {
        if let retry = edit.retry { return retry.due }
        return .now
    }

    private func enqueue(_ changes: [Pending]) -> Bool {
        guard save(changes) else { return false }
        version += 1
        wake?.yield(.changed)
        return true
    }

    private func save(_ changes: [Pending]) -> Bool {
        guard loaded else { return false }
        do {
            if !directoryCreated {
                try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
                directoryCreated = true
            }
            try encoder.encode(changes).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            pending = changes
            storageIssue = nil
            return true
        } catch {
            directoryCreated = false
            storageIssue = "Paper couldn't write the local highlight queue. Try again."
            return false
        }
    }
}
