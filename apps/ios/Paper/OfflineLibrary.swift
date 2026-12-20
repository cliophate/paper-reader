import Foundation
import Network
import Observation
import os

final class NetworkPathWatcher: @unchecked Sendable {
    private struct State {
        var monitor: NWPathMonitor?
        var cancelled = false
    }

    private let queue: DispatchQueue
    private let state = OSAllocatedUnfairLock(initialState: State())

    init(label: String, onUpdate: @escaping @Sendable (Bool) -> Void) {
        let queue = DispatchQueue(label: label, qos: .utility)
        self.queue = queue
        let state = self.state
        queue.async {
            let alreadyCancelled = state.withLock { $0.cancelled }
            guard !alreadyCancelled else { return }
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                onUpdate(path.status == .satisfied)
            }
            let shouldCancel = state.withLock { current -> Bool in
                if current.cancelled { return true }
                current.monitor = monitor
                return false
            }
            if shouldCancel {
                monitor.cancel()
            } else {
                monitor.start(queue: queue)
            }
        }
    }

    func cancel() {
        let monitor = state.withLock { current -> NWPathMonitor? in
            current.cancelled = true
            let existing = current.monitor
            current.monitor = nil
            return existing
        }
        if let monitor {
            queue.async { monitor.cancel() }
        }
    }
}

protocol OfflineTransport: Sendable {
    func navigation(etag: String?) async throws -> PaperAPI.NavigationResult
    func changes(after cursor: SyncCursor?, etag: String?) async throws -> ChangeResult
    func entries(in stream: Stream, matching search: String, after continuation: String, limit: Int?,
                 unread: Bool, reverse: Bool) async throws -> EntryPage
    func article(_ id: String) async throws -> Article
    func offlineState(_ id: String) async throws -> OfflineState?
    func update(_ id: String, operation: ArticleOperation, expecting base: OfflineState) async throws -> MutationResult
}

struct OfflineSnapshot: Sendable {
    let sequence: Int
    let supported: Bool?
    let hasLocalLists: Bool
    let navigation: NavigationSnapshot?
    let usage: OfflineUsage
    let pendingCount: Int
    let notice: String?
    let queueIssue: String?
}

struct OfflineProgress: Sendable {
    let sequence: Int
    let usage: OfflineUsage
}

@Observable @MainActor
final class OfflineLibrary {
    static let defaultCap = 500
    static let caps = [100, 500, 1_000]

    private(set) var isOnline = true
    private(set) var hasLocalLists = false
    private(set) var navigation: NavigationSnapshot?
    private(set) var version = 0
    private(set) var progressVersion = 0
    private(set) var usage = OfflineUsage()
    private(set) var pendingCount = 0
    private(set) var notice: String?
    private(set) var queueIssue: String?
    private(set) var issue: String?
    private(set) var syncing = false
    private(set) var lastUpdated: Date?
    private(set) var supported: Bool?

    @ObservationIgnored private let store: OfflineStore
    @ObservationIgnored private var appliedSequence = 0
    @ObservationIgnored private var usageSequence = 0
    @ObservationIgnored private(set) var navigationRevision = 0
    private var pathAvailable = true
    @ObservationIgnored private var activeWork: Task<Bool, Never>?
    @ObservationIgnored private var activeWorkID: UUID?
    @ObservationIgnored private var activeWorkExpedited = false
    @ObservationIgnored private var listRefresh: Task<Void, Never>?
    @ObservationIgnored private var events: AsyncStream<Wake>.Continuation?
    @ObservationIgnored private var networkWorker: UUID?
    @ObservationIgnored private var paused = false
    @ObservationIgnored private var cleared = false
    @ObservationIgnored private var pendingExpedite = false
    @ObservationIgnored private var pendingResumeDownloads = false

    private enum Wake: Sendable { case reconnected, edited, retry, timer, progress }

    convenience init(api: PaperAPI) {
        self.init(directory: OfflineStore.directory(for: api))
    }

    init(directory: URL, window: OfflineWindow = OfflineWindow()) {
        store = OfflineStore(directory: directory, window: window)
        #if DEBUG && targetEnvironment(simulator)
        if PaperAPI.hasSimulatorFixtures, ProcessInfo.processInfo.arguments.contains("--simulate-offline") {
            pathAvailable = false
            isOnline = false
        }
        #endif
    }

    var hasSavedLibrary: Bool { hasLocalLists && navigation != nil }
    var canRequestServer: Bool { pathAvailable }

    var cap: Int {
        let value = UserDefaults.standard.integer(forKey: "offlineArticleCap")
        return Self.caps.contains(value) ? value : Self.defaultCap
    }

    func open() async {
        await PerformanceTrace.measureAsync("OfflineLibrary.open") {
            do {
                try await store.prepare()
                try await publish()
                if supported == true, pendingCount > 0 { events?.yield(.edited) }
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    func setCap(_ cap: Int) async {
        UserDefaults.standard.set(cap, forKey: "offlineArticleCap")
        do {
            try await store.changeCap(cap)
            try await publish()
        } catch {
            issue = error.localizedDescription
        }
    }

    func clear() async {
        paused = true
        cleared = true
        pendingExpedite = false
        pendingResumeDownloads = false
        let work = activeWork
        work?.cancel()
        _ = await work?.value
        defer { paused = false }
        do {
            try await store.clear()
            try await publish(contentChanged: true)
            issue = nil
        } catch {
            issue = error.localizedDescription
        }
    }

    func stop() {
        pendingExpedite = false
        pendingResumeDownloads = false
        activeWorkID = nil
        activeWorkExpedited = false
        activeWork?.cancel()
        activeWork = nil
        listRefresh?.cancel()
        listRefresh = nil
        events?.finish()
        events = nil
    }

    func dismissNotice() {
        guard notice != nil else { return }
        notice = nil
        Task {
            do {
                try await store.dismissNotice()
                try await publish()
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    func retryEdits() { events?.yield(.retry) }

    func updateNavigation(_ snapshot: NavigationSnapshot) async {
        do {
            try await store.saveNavigation(snapshot)
            try await publish(contentChanged: true)
        } catch {
            issue = error.localizedDescription
        }
    }

    func refreshNavigation(api: any OfflineTransport) async throws -> NavigationSnapshot? {
        let navigation = try await store.refreshNavigation(api)
        try await publish(contentChanged: true)
        reachedServer()
        lastUpdated = .now
        return navigation
    }

    func canList(_ filter: StoryFilter) -> Bool {
        filter.supportsOffline && hasLocalLists
    }

    func entries(in stream: Stream, limit: Int, after cursor: OfflineStore.ListCursor? = nil,
                 readFilter: ReadFilter = .all) async throws -> [Entry] {
        try await store.entries(in: stream, limit: limit, after: cursor, readFilter: readFilter)
    }

    func starCounts() async -> [Stream: Int] {
        (try? await store.starCounts()) ?? [:]
    }

    func projected(_ entries: [Entry]) async -> [Entry] {
        guard supported == true else { return entries }
        return (try? await store.projected(entries)) ?? entries
    }

    func entryChanges(_ entries: [Entry]) async -> [OfflineEntryChange] {
        guard supported == true else { return [] }
        return (try? await store.entryChanges(entries)) ?? []
    }

    func readStates(for ids: [String]) async -> [String: Bool] {
        guard supported == true, !ids.isEmpty else { return [:] }
        return (try? await store.readStates(for: ids)) ?? [:]
    }

    func article(_ id: String) async throws -> Article? { try await store.article(id) }

    func highlightFeedTitles(for ids: [String], navigation: NavigationSnapshot?) async -> [String: String] {
        let feeds = (navigation?.folders.flatMap(\.feeds) ?? []) + (navigation?.uncategorized ?? [])
        let names = Dictionary(feeds.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        return (try? await store.highlightFeedTitles(for: ids, navigation: names)) ?? [:]
    }

    func saveHighlightFeedTitles(_ titles: [String: String]) async {
        guard !paused, !cleared else { return }
        try? await store.saveHighlightFeedTitles(titles)
    }

    func saveBriefingSummaries(_ summaries: [BriefingSummary]) async {
        guard !paused, !cleared else { return }
        try? await store.saveBriefingSummaries(summaries)
    }

    func saveBriefing(_ detail: BriefingDetail) async {
        guard !paused, !cleared else { return }
        try? await store.saveBriefing(detail)
    }

    func savePulse(_ payload: PulsePayload) async {
        guard !paused, !cleared else { return }
        try? await store.saveLibraryFeature(payload, as: "pulse-library")
    }

    func savedAnnotations(_ entryId: String) async -> [LibraryAnnotation]? {
        try? await store.savedAnnotations(entryId)
    }

    func libraryFeature<Value: Codable & Sendable>(_ key: String) async -> Value? {
        try? await store.libraryFeature(key)
    }

    func saveLibraryFeature<Value: Codable & Sendable>(_ value: Value, as key: String) async {
        guard !paused, !cleared else { return }
        try? await store.saveLibraryFeature(value, as: key)
    }

    func readingPosition(_ entry: Entry, article: Entry) async -> Double {
        (try? await store.readingPosition(entry, article: article)) ?? entry.readingPosition ?? article.readingPosition ?? 0
    }

    func readingPositions(for entries: [Entry]) async -> [String: Double] {
        (try? await store.readingPositions(for: entries)) ?? [:]
    }

    func savePosition(_ value: Double, for id: String) async {
        do {
            try await store.savePosition(value, for: id)
            progressVersion += 1
            events?.yield(.progress)
        } catch {
            issue = error.localizedDescription
        }
    }

    func learnedFullText(for feedID: String) async -> Bool {
        (try? await store.learnedFullText(for: feedID)) == true
    }

    func recordManualFullText(_ entry: Entry) async {
        do { try await store.recordManualFullText(entry) }
        catch { issue = error.localizedDescription }
    }

    func updateLabels(_ labels: [Article.Label], for entryID: String) async {
        guard supported == true, !paused else { return }
        do {
            if try await store.updateLabels(labels, for: entryID) { try await publish() }
        } catch {
            issue = error.localizedDescription
        }
    }

    func recordOpened(_ article: Article) async {
        guard supported == true, !paused else { return }
        do {
            if try await store.cacheOpened(article) { try await publish() }
        } catch {
            issue = error.localizedDescription
        }
    }

    func enqueue(_ entry: Entry, operation: ArticleOperation) async throws {
        try await store.enqueue(entry, operation: operation)
        try await publish(contentChanged: true)
        events?.yield(.edited)
    }

    func disconnected() {
        if isOnline { isOnline = false }
    }
    func reachedServer() {
        if pathAvailable, !isOnline { isOnline = true }
    }

    @discardableResult
    func refresh(api: any OfflineTransport, expedite: Bool = false, resumeDownloads: Bool = true,
                 onExpired: @escaping @MainActor () -> Void = {}) async -> Bool {
        guard pathAvailable, !paused else { return false }
        let resumingFromClear = resumeDownloads && cleared
        if resumeDownloads { cleared = false }
        if let activeWork {
            if expedite, !activeWorkExpedited { pendingExpedite = true }
            if resumingFromClear { pendingResumeDownloads = true }
            let result = await activeWork.value
            guard !Task.isCancelled, pathAvailable, !paused,
                  pendingExpedite || pendingResumeDownloads else { return result }
            let followExpedite = pendingExpedite
            let followResume = pendingResumeDownloads
            pendingExpedite = false
            pendingResumeDownloads = false
            return await refresh(api: api, expedite: followExpedite, resumeDownloads: followResume, onExpired: onExpired)
        }
        let workID = UUID()
        let work = Task {
            let result = await sync(api: api, expedite: expedite, onExpired: onExpired)
            if activeWorkID == workID {
                activeWork = nil
                activeWorkID = nil
                activeWorkExpedited = false
            }
            return result
        }
        activeWork = work
        activeWorkID = workID
        activeWorkExpedited = expedite
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        if activeWorkID == workID {
            activeWork = nil
            activeWorkID = nil
            activeWorkExpedited = false
        }
        return result
    }

    func syncWhileActive(api: PaperAPI, onExpired: @escaping @MainActor () -> Void) async {
        PerformanceTrace.mark("OfflineLibrary.syncWhileActive")
        let worker = UUID()
        let (stream, continuation) = AsyncStream<Wake>.makeStream()
        networkWorker = worker
        events = continuation
        await Task.yield()
        guard !Task.isCancelled, networkWorker == worker else {
            continuation.finish()
            return
        }
        let makeWatcher = {
            NetworkPathWatcher(label: "Paper offline connectivity") { [weak self] available in
                Task { @MainActor in
                    guard let self, self.networkWorker == worker else { return }
                    let restored = available && (!self.pathAvailable || !self.isOnline)
                    self.pathAvailable = available
                    if !available {
                        self.disconnected()
                        self.activeWork?.cancel()
                    } else if restored {
                        continuation.yield(.reconnected)
                    }
                }
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        let watcher: NetworkPathWatcher? = PaperAPI.hasSimulatorFixtures ? nil : makeWatcher()
        #else
        let watcher: NetworkPathWatcher? = makeWatcher()
        #endif
        var timer: Task<Void, Never>?
        var delay = 2.0
        defer {
            watcher?.cancel()
            timer?.cancel()
            continuation.finish()
            if networkWorker == worker {
                networkWorker = nil
                events = nil
            }
        }

        continuation.yield(.progress)
        continuation.yield(.edited)
        var progressRetry: Task<Void, Never>?
        defer { progressRetry?.cancel() }
        for await event in stream {
            guard !Task.isCancelled else { return }
            var expedite = false
            if case .reconnected = event, pathAvailable, !paused {
                do {
                    _ = try await refreshNavigation(api: api)
                } catch PaperError.expiredSignIn {
                    if !Task.isCancelled { onExpired() }
                    return
                } catch PaperError.unreachable {
                    disconnected()
                } catch is CancellationError {
                    return
                } catch {
                    issue = error.localizedDescription
                }
                expedite = true
            }
            if pathAvailable, !paused, event == .progress || event == .reconnected {
                progressRetry?.cancel()
                do {
                    try await store.replayPositions(api)
                } catch PaperError.expiredSignIn {
                    if !Task.isCancelled { onExpired() }
                    return
                } catch is CancellationError {
                    return
                } catch {
                    progressRetry = Task {
                        do { try await Task.sleep(for: .seconds(60)) } catch { return }
                        continuation.yield(.progress)
                    }
                }
            }
            if case .progress = event { continue }
            if case .retry = event {
                do { try await store.retryFailedEdits() }
                catch { issue = error.localizedDescription }
                expedite = true
            }
            guard pathAvailable, !paused, supported == true else { continue }
            timer?.cancel()
            if expedite || pendingCount > 0 {
                let refreshed = await refresh(api: api, expedite: expedite, resumeDownloads: false, onExpired: onExpired)
                delay = refreshed ? 2 : min(120, delay * 2)
            }
            if let due = try? await store.nextAttempt() {
                let wait = max(delay, due.timeIntervalSinceNow)
                timer = Task {
                    do { try await Task.sleep(for: .seconds(wait)) }
                    catch { return }
                    continuation.yield(.timer)
                }
            }
        }
    }

    private func sync(api: any OfflineTransport, expedite: Bool, onExpired: @MainActor () -> Void) async -> Bool {
        syncing = true
        issue = nil
        let syncTimer = PerformanceTrace.begin("syncDuration", timing: .syncDuration)
        defer { syncTimer?.finish(.syncFailed) }
        defer { syncing = false }
        do {
            try await store.sync(api: api, cap: cap, expedite: expedite, cleared: cleared) { [weak self] snapshot in
                await self?.apply(snapshot, contentChanged: true)
            } downloadProgress: { [weak self] progress in
                await self?.applyUsage(progress.usage, sequence: progress.sequence)
            }
            try Task.checkCancellation()
            try await publish(contentChanged: true)
            reachedServer()
            lastUpdated = .now
            syncTimer?.finish(.syncSucceeded)
            return true
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch PaperError.unreachable {
            disconnected()
            if !hasLocalLists { issue = PaperError.unreachable.localizedDescription }
        } catch is CancellationError {
            // The next refresh resumes from the saved checkpoint.
        } catch {
            issue = error.localizedDescription
        }
        try? await publish(contentChanged: true)
        return false
    }

    private func publish(contentChanged: Bool = false) async throws {
        apply(try await store.snapshot(), contentChanged: contentChanged)
    }

    private func apply(_ snapshot: OfflineSnapshot, contentChanged: Bool) {
        PerformanceTrace.measure("OfflineLibrary.apply") {
            if snapshot.sequence > appliedSequence {
                appliedSequence = snapshot.sequence
                if supported != snapshot.supported { supported = snapshot.supported }
                if hasLocalLists != snapshot.hasLocalLists { hasLocalLists = snapshot.hasLocalLists }
                if navigation != snapshot.navigation {
                    navigation = snapshot.navigation
                    navigationRevision += 1
                }
                applyUsage(snapshot.usage, sequence: snapshot.sequence)
                if pendingCount != snapshot.pendingCount { pendingCount = snapshot.pendingCount }
                if notice != snapshot.notice { notice = snapshot.notice }
                if queueIssue != snapshot.queueIssue { queueIssue = snapshot.queueIssue }
            }

            guard contentChanged, listRefresh == nil else { return }
            listRefresh = Task { [weak self] in
                do { try await Task.sleep(for: .milliseconds(150)) }
                catch { return }
                self?.listRefresh = nil
                self?.version += 1
            }
        }
    }

    private func applyUsage(_ usage: OfflineUsage, sequence: Int) {
        guard sequence > usageSequence else { return }
        usageSequence = sequence
        if self.usage != usage { self.usage = usage }
    }
}
