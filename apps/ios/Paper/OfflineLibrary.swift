import Foundation
import Network
import Observation

protocol OfflineTransport: Sendable {
    func navigation(etag: String?) async throws -> PaperAPI.NavigationResult
    func changes(after cursor: SyncCursor?, etag: String?) async throws -> ChangeResult
    func entries(in stream: Stream, matching search: String, after continuation: String, limit: Int?,
                 unread: Bool, reverse: Bool) async throws -> EntryPage
    func article(_ id: String) async throws -> Article
    func offlineState(_ id: String) async throws -> OfflineState?
    func update(_ id: String, operation: ArticleOperation, expecting base: OfflineState) async throws -> MutationResult
}

@Observable @MainActor
final class OfflineLibrary {
    static let defaultCap = 500
    static let caps = [100, 500, 1_000]

    private(set) var isOnline = true
    private(set) var hasLocalLists = false
    private(set) var navigation: NavigationSnapshot?
    private(set) var version = 0
    private(set) var usage = OfflineUsage()
    private(set) var pendingCount = 0
    private(set) var notice: String?
    private(set) var queueIssue: String?
    private(set) var issue: String?
    private(set) var syncing = false
    private(set) var supported: Bool?

    @ObservationIgnored private var store: OfflineStore?
    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let window: OfflineWindow
    @ObservationIgnored private var savedNavigation: NavigationSnapshot?
    @ObservationIgnored private var pathAvailable = true
    @ObservationIgnored private var activeWork: Task<Bool, Never>?
    @ObservationIgnored private var events: AsyncStream<Wake>.Continuation?
    @ObservationIgnored private var networkWorker: UUID?
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var cleared = false
    @ObservationIgnored private var countsDirty = false

    private enum Wake: Sendable { case reconnected, edited, retry, timer }

    convenience init(api: PaperAPI) {
        self.init(directory: OfflineStore.directory(for: api))
    }

    init(directory: URL, window: OfflineWindow = OfflineWindow()) {
        self.directory = directory
        self.window = window
        #if DEBUG && targetEnvironment(simulator)
        if PaperAPI.simulatorFixtures != nil, ProcessInfo.processInfo.arguments.contains("--simulate-offline") {
            pathAvailable = false
            isOnline = false
        }
        #endif
        open()
    }

    var hasSavedLibrary: Bool { supported == true && savedNavigation != nil }
    var canRequestServer: Bool { pathAvailable }

    var cap: Int {
        let value = UserDefaults.standard.integer(forKey: "offlineArticleCap")
        return Self.caps.contains(value) ? value : Self.defaultCap
    }

    private func open() {
        guard store == nil else { return }
        do {
            let store = try OfflineStore(directory: directory, window: window)
            try store.boundWindow()
            savedNavigation = try store.navigation()
            supported = try store.checkpoint() == nil ? nil : true
            self.store = store
            try publish(contentChanged: true)
        } catch {
            issue = error.localizedDescription
        }
    }

    func setCap(_ cap: Int) {
        UserDefaults.standard.set(cap, forKey: "offlineArticleCap")
        do {
            try store?.prune(cap: cap)
            try publish()
        } catch {
            issue = error.localizedDescription
        }
    }

    func clear() async {
        paused = true
        cleared = true
        let work = activeWork
        work?.cancel()
        _ = await work?.value
        defer { paused = false }
        do {
            try store?.clear()
            savedNavigation = nil
            try publish(contentChanged: true)
            issue = nil
        } catch {
            issue = error.localizedDescription
        }
    }

    func stop() { activeWork?.cancel() }

    func dismissNotice() {
        do {
            try store?.dismissNotice()
            notice = nil
        } catch {
            issue = error.localizedDescription
        }
    }

    func retryEdits() { events?.yield(.retry) }

    func updateNavigation(_ snapshot: NavigationSnapshot) {
        savedNavigation = snapshot
        countsDirty = true
        do {
            if supported == true { try store?.saveNavigation(snapshot) }
            try publish(contentChanged: true)
        } catch {
            issue = error.localizedDescription
        }
    }

    func canList(_ filter: StoryFilter) -> Bool {
        guard filter.query.isEmpty, hasLocalLists else { return false }
        switch filter.stream {
        case .view: return false
        case .feed, .category:
            return !isOnline || (try? entries(in: filter.stream, limit: 1).isEmpty) == false
        case .all, .starred: return true
        }
    }

    func entries(in stream: Stream, limit: Int) throws -> [Entry] {
        let feedIDs: Set<String>
        if case let .category(id) = stream {
            feedIDs = Set(savedNavigation?.folders.first { $0.id == id }?.feeds.map(\.id) ?? [])
        } else {
            feedIDs = activeFeedIDs
        }
        return try store?.entries(in: stream, feedIDs: feedIDs, limit: limit) ?? []
    }

    func projected(_ entry: Entry) -> Entry { (try? store?.projected(entry)) ?? entry }

    func article(_ id: String) throws -> Article? { try store?.article(id) }

    func recordOpened(_ article: Article) {
        guard let store, supported == true, !paused else { return }
        do {
            guard try store.downloadCandidates(cap: cap).contains(article.summary.id) else { return }
            try store.saveArticle(article, cap: cap)
            try publish()
        } catch {
            issue = error.localizedDescription
        }
    }

    func enqueue(_ entry: Entry, operation: ArticleOperation) throws {
        guard let store else { throw OfflineDatabase.StorageError() }
        try store.enqueue(entry, operation: operation)
        try publish(contentChanged: true)
        events?.yield(.edited)
    }

    func disconnected() { isOnline = false }
    func reachedServer() {
        if pathAvailable { isOnline = true }
    }

    @discardableResult
    func refresh(api: any OfflineTransport, expedite: Bool = false, resumeDownloads: Bool = true,
                 onExpired: @escaping @MainActor () -> Void = {}) async -> Bool {
        guard pathAvailable, !paused else { return false }
        if resumeDownloads { cleared = false }
        if let activeWork { return await activeWork.value }
        let work = Task {
            await sync(api: api, expedite: expedite, onExpired: onExpired)
        }
        activeWork = work
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        activeWork = nil
        return result
    }

    func syncWhileActive(api: PaperAPI, onExpired: @escaping @MainActor () -> Void) async {
        let worker = UUID()
        let (stream, continuation) = AsyncStream<Wake>.makeStream()
        networkWorker = worker
        events = continuation
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let available = path.status == .satisfied
            Task { @MainActor in
                guard let self, self.networkWorker == worker else { return }
                #if DEBUG && targetEnvironment(simulator)
                if PaperAPI.simulatorFixtures != nil { return }
                #endif
                let restored = available && !self.pathAvailable
                self.pathAvailable = available
                if !available {
                    self.disconnected()
                    self.activeWork?.cancel()
                } else if restored {
                    self.isOnline = true
                    continuation.yield(.reconnected)
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "Paper offline connectivity"))
        var timer: Task<Void, Never>?
        var delay = 2.0
        defer {
            monitor.cancel()
            timer?.cancel()
            continuation.finish()
            if networkWorker == worker {
                networkWorker = nil
                events = nil
            }
        }

        // Edits can already be waiting before the view starts its worker.
        continuation.yield(.edited)
        for await event in stream {
            guard !Task.isCancelled else { return }
            var expedite = false
            if case .reconnected = event { expedite = true }
            if case .retry = event {
                do {
                    if let store {
                        for var edit in try store.queueHeads() {
                            edit.retry = nil
                            try store.retry(edit)
                        }
                    }
                } catch {
                    issue = error.localizedDescription
                }
                expedite = true
            }
            guard pathAvailable, !paused, supported == true else { continue }
            timer?.cancel()
            if expedite || pendingCount > 0 {
                let refreshed = await refresh(api: api, expedite: expedite, resumeDownloads: false, onExpired: onExpired)
                // A failed change pull can prevent replay from reaching the queue.
                delay = refreshed ? 2 : min(120, delay * 2)
            }
            if let heads = try? store?.queueHeads(), let due = heads.compactMap(nextAttempt).min() {
                let wait = max(delay, due.timeIntervalSinceNow)
                timer = Task {
                    do { try await Task.sleep(for: .seconds(wait)) }
                    catch { return }
                    continuation.yield(.timer)
                }
            }
        }
    }

    private func nextAttempt(_ edit: OfflineEdit) -> Date? {
        if let retry = edit.retry { return retry.due }
        return .now
    }

    private func sync(api: any OfflineTransport, expedite: Bool, onExpired: @MainActor () -> Void) async -> Bool {
        open()
        guard let store else { return false }
        syncing = true
        issue = nil
        defer { syncing = false }
        do {
            if cleared {
                _ = try await replay(api, store: store, expedite: expedite)
                return true
            }
            if let savedNavigation { try store.saveNavigation(savedNavigation) }
            try await pull(api, store: store)
            isOnline = true
            guard supported == true else { return true }
            if try await replay(api, store: store, expedite: expedite),
               case let .updated(navigation, _) = try await api.navigation(etag: nil) {
                try Task.checkCancellation()
                updateNavigation(navigation)
            }
            if try store.checkpoint()?.recentReadDirty == true {
                try await refreshRecentRead(api, store: store)
            }
            try await hydrateAndDownload(api, store: store)
            isOnline = true
            return true
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch PaperError.unreachable {
            disconnected()
            if !hasLocalLists { issue = PaperError.unreachable.localizedDescription }
        } catch is CancellationError {
            return false
        } catch {
            issue = error.localizedDescription
        }
        return false
    }

    private func pull(_ api: any OfflineTransport, store: OfflineStore) async throws {
        var checkpoint = try store.checkpoint()
        if checkpoint == nil || supported != true {
            let result = try await api.changes(after: nil, etag: nil)
            try Task.checkCancellation()
            switch result {
            case .unsupported:
                supported = false
                try publish(contentChanged: true)
                return
            case .notModified:
                throw PaperError.invalidResponse
            case .page(let page, _):
                supported = true
                if checkpoint == nil { try store.startRebuild(page) }
                checkpoint = try store.checkpoint()
            }
        }

        var resetSeen = false
        while let current = checkpoint {
            try Task.checkCancellation()
            if let stage = current.rebuild {
                if stage == .all {
                    try store.restartLegacyRebuild(current)
                } else {
                    let result = try await windowPage(api, stage: stage, after: current.continuation,
                                                      count: current.rebuildCount ?? 0, reverse: current.reverse ?? false)
                    try store.rebuild(result.page, at: current, reversed: result.reverse)
                }
                try publish(contentChanged: true)
            } else {
                let result = try await api.changes(after: current.cursor, etag: current.etag)
                try Task.checkCancellation()
                switch result {
                case .unsupported:
                    supported = false
                    try publish(contentChanged: true)
                    return
                case .notModified:
                    return
                case let .page(page, etag):
                    if page.reset {
                        guard !resetSeen else { throw PaperError.invalidResponse }
                        resetSeen = true
                        try store.startRebuild(page)
                        try publish(contentChanged: true)
                    } else {
                        try store.apply(page, etag: etag, after: current)
                        // Publish once at the end of a change scan. Each page is already on disk.
                        if !page.hasMore {
                            try publish(contentChanged: true)
                            return
                        }
                    }
                }
            }
            checkpoint = try store.checkpoint()
        }
    }

    private func windowPage(_ api: any OfflineTransport, stage: OfflineCheckpoint.Rebuild,
                            after continuation: String, count: Int, reverse: Bool) async throws
        -> (page: EntryPage, reverse: Bool) {
        let stream: Stream = stage == .starred ? .starred : .all
        let unread = stage == .unread
        let limit = min(250, max(1, window.limit(for: stage) - count))
        func fetch(reverse: Bool) async throws -> EntryPage {
            // The server can't page backward through a search. On an oldest-first
            // server, read entries come from a bounded scan of the newest mixed pages.
            let query = stage == .recentRead && !reverse ? "is:read" : ""
            let page = try await api.entries(in: stream, matching: query, after: continuation,
                                             limit: limit, unread: unread, reverse: reverse)
            try Task.checkCancellation()
            return page
        }
        let page = try await fetch(reverse: reverse)
        if !reverse, continuation.isEmpty, page.order == "oldest" {
            return (try await fetch(reverse: true), true)
        }
        return (page, reverse)
    }

    private func refreshRecentRead(_ api: any OfflineTransport, store: OfflineStore) async throws {
        var items: [Entry] = []
        var continuation = ""
        var reverse = false
        var pages = 0
        repeat {
            let result = try await windowPage(api, stage: .recentRead, after: continuation,
                                              count: items.count, reverse: reverse)
            reverse = result.reverse
            items += result.page.items.filter(\.read).prefix(window.recentRead - items.count)
            let next = reverse ? result.page.previousContinuation ?? "" : result.page.continuation
            guard next.isEmpty || next != continuation else { throw PaperError.invalidResponse }
            continuation = next
            pages += 1
        } while !continuation.isEmpty && items.count < window.recentRead && pages < (reverse ? 4 : (window.recentRead + 249) / 250)
        try store.refreshRecentRead(items)
        try publish(contentChanged: true)
    }

    private func replay(_ api: any OfflineTransport, store: OfflineStore, expedite: Bool) async throws -> Bool {
        var attempted: Set<String> = []
        var resolved = false
        while let edit = try store.queueHeads().first(where: {
            guard !attempted.contains($0.entryID) else { return false }
            guard let retry = $0.retry else { return true }
            guard let due = retry.due else { return false }
            return expedite || due <= .now
        }) {
            try Task.checkCancellation()
            do {
                let result = try await send(edit, api: api)
                try Task.checkCancellation()
                try store.resolve(edit, with: result)
                resolved = true
                try publish(contentChanged: true)
            } catch PaperError.expiredSignIn {
                throw PaperError.expiredSignIn
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                var failed = edit
                failed.retry = HighlightRetry(after: error, previous: edit.retry, now: .now)
                try store.retry(failed)
                try publish()
                attempted.insert(edit.entryID)
                if case PaperError.unreachable = error { throw error }
            }
        }
        return resolved
    }

    private func send(_ edit: OfflineEdit, api: any OfflineTransport) async throws -> MutationResult {
        // FreshRSS and Miniflux ignore expectedRevisions. Check their live state before writing.
        // Standalone still checks the exact revision in its write transaction.
        guard let current = try await api.offlineState(edit.entryID) else { return .missing }
        if current.matches(edit.operation) { return .saved(current) }
        guard current.agrees(with: edit.base) else { return .conflict(current) }
        return try await api.update(edit.entryID, operation: edit.operation, expecting: current)
    }

    private func hydrateAndDownload(_ api: any OfflineTransport, store: OfflineStore) async throws {
        var remaining = window.articleRequests
        let missing = try store.missingSummaries(limit: remaining)
        for start in stride(from: 0, to: missing.count, by: 3) {
            let group = missing[start..<min(start + 3, missing.count)]
            remaining -= group.count
            let articles = try await Self.fetch(group, api: api)
            let found = Set(articles.map(\.summary.id))
            for id in group where !found.contains(id) { try store.discardMissingSummary(id) }
            for article in articles {
                try store.hydrate(article, visible: activeFeedIDs.contains(article.summary.feedId))
                if !article.summary.read || article.summary.starred { try store.saveArticle(article, cap: cap) }
            }
        }

        try store.boundWindow()
        try store.prune(cap: cap)
        let candidates = try store.downloadCandidates(cap: cap).filter { try !store.downloaded($0) }.prefix(remaining)
        for start in stride(from: 0, to: candidates.count, by: 3) {
            let group = candidates[start..<min(start + 3, candidates.count)]
            var capReached = false
            for article in try await Self.fetch(group, api: api) {
                try store.saveArticle(article, cap: cap)
                if try !store.downloaded(article.summary.id) { capReached = true }
            }
            try publish()
            if capReached, usage.bytes > 0 { break }
        }
        try publish(contentChanged: true)
    }

    private nonisolated static func fetch(_ ids: ArraySlice<String>, api: any OfflineTransport) async throws -> [Article] {
        var results: [String: Article] = [:]
        try await withThrowingTaskGroup(of: Article?.self) { group in
            for id in ids {
                group.addTask {
                    do { return try await api.article(id) }
                    catch let PaperError.server(status, _) where status == 404 || status == 410 { return nil }
                }
            }
            for try await article in group {
                if let article { results[article.summary.id] = article }
            }
        }
        try Task.checkCancellation()
        return ids.compactMap { results[$0] }
    }

    private var activeFeedIDs: Set<String> {
        let ids = (savedNavigation?.folders.flatMap(\.feeds) ?? []) + (savedNavigation?.uncategorized ?? [])
        return Set(ids.map(\.id))
    }

    private func publish(contentChanged: Bool = false) throws {
        guard let store else { return }
        let checkpoint = try store.checkpoint()
        hasLocalLists = supported == true && checkpoint != nil
        if let savedNavigation, hasLocalLists, checkpoint?.rebuild == nil {
            if contentChanged || countsDirty || navigation == nil {
                navigation = try store.counts(for: savedNavigation)
                countsDirty = false
            }
        } else {
            navigation = hasLocalLists ? savedNavigation : nil
        }
        usage = try store.usage()
        let edits = try store.edits()
        pendingCount = edits.count
        notice = try store.notice()
        queueIssue = edits.compactMap { edit -> String? in
            guard let retry = edit.retry else { return nil }
            if let rejection = retry.rejection { return rejection }
            if retry.issue(at: .now) != nil { return "An article change is still waiting to sync." }
            return nil
        }.first
        if contentChanged { version += 1 }
    }
}
