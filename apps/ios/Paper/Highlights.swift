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

struct Annotation: Decodable, Sendable {
    let id: Int
    let entryId: String
    let parentId: Int?
    let revision: Int
    let anchor: PassageAnchor?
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
    func deleteHighlight(id: Int, revision: Int) async throws
}

struct ReaderHighlight: Encodable, Identifiable, Equatable, Sendable {
    let id: String
    let anchor: PassageAnchor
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
    private struct Pending: Codable, Identifiable, Equatable, Sendable {
        enum Action: Codable, Equatable, Sendable {
            case create(HighlightCreate, remove: Bool)
            case delete(id: Int, revision: Int)
        }

        let id: UUID
        let entryId: String
        var action: Action
        var retry: HighlightRetry?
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
    private var annotations: [String: [Annotation]] = [:]
    @ObservationIgnored private var annotationOrder: [String] = []
    private var refreshTokens: [String: UUID] = [:]
    private var loadIssues: [String: String] = [:]
    private var storageIssue: String?
    private var loaded = false
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    private var replaying = false
    private var inFlight: UUID?
    @ObservationIgnored private var worker: UUID?
    @ObservationIgnored private var wake: AsyncStream<Wake>.Continuation?
    #if DEBUG && targetEnvironment(simulator)
    private(set) var testLastClientID: UUID?
    #endif

    convenience init(server: PaperServer) {
        let directory = URL.applicationSupportDirectory.appending(path: "Paper/Highlight queue", directoryHint: .isDirectory)
        #if DEBUG && targetEnvironment(simulator)
        let root = Self.simulatorQueueDirectory ?? directory
        #else
        let root = directory
        #endif
        let digest = SHA256.hash(data: Data(server.url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        self.init(file: root.appending(path: "\(digest).json"), loadImmediately: false)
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

    func highlights(for entryId: String) -> [ReaderHighlight] {
        let edits = pending.filter { $0.entryId == entryId }
        let removed = Set(edits.compactMap { edit -> Int? in
            if case let .delete(id, _) = edit.action { return id }
            return nil
        })
        let local = edits.reversed().compactMap { edit -> ReaderHighlight? in
            guard case let .create(create, remove) = edit.action, !remove else { return nil }
            return ReaderHighlight(id: edit.id.uuidString, anchor: create.anchor)
        }
        let remote = (annotations[entryId] ?? []).compactMap { item -> ReaderHighlight? in
            guard let anchor = item.anchor, item.parentId == nil, !removed.contains(item.id) else { return nil }
            return ReaderHighlight(id: String(item.id), anchor: anchor)
        }
        return local + remote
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
        guard let id = Int(id) else { return false }
        return annotations[entryId]?.contains { $0.parentId == id } ?? false
    }

    @discardableResult
    func add(_ anchor: PassageAnchor, to entryId: String) -> Bool {
        let clientId = UUID()
        let create = HighlightCreate(entryId: entryId, anchor: anchor, clientId: clientId)
        return enqueue(pending + [Pending(id: clientId, entryId: entryId, action: .create(create, remove: false))])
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
        } else if let id = Int(id),
                  let item = annotations[entryId]?.first(where: { $0.id == id && $0.anchor != nil && $0.parentId == nil }),
                  !next.contains(where: { edit in
                      guard edit.entryId == entryId, case let .delete(target, _) = edit.action else { return false }
                      return target == id
                  }) {
            next.append(Pending(id: UUID(), entryId: entryId, action: .delete(id: id, revision: item.revision)))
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
        if let remote = Int(id), let edit = pending.first(where: { edit in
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
        _ = enqueue(pending.filter { $0.id != edit.id })
    }

    func refresh(entryId: String, api: PaperAPI, onExpired: @MainActor () -> Void) async {
        await loadIfNeeded()
        let token = UUID()
        refreshTokens[entryId] = token
        defer {
            if refreshTokens[entryId] == token { refreshTokens[entryId] = nil }
        }
        do {
            let items = try await api.annotations(entryId)
            try Task.checkCancellation()
            guard refreshTokens[entryId] == token else { return }
            cacheAnnotations(items, for: entryId)
            loadIssues[entryId] = nil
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

    private func cacheAnnotations(_ items: [Annotation], for entryId: String) {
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
            var created: (Int, PassageAnchor)?
            var deleted: Int?
            do {
                switch edit.action {
                case let .create(create, _):
                    #if DEBUG && targetEnvironment(simulator)
                    if PaperAPI.hasSimulatorFixtures { testLastClientID = create.clientId }
                    #endif
                    let receipt = try await api.createHighlight(create)
                    created = (receipt.id, create.anchor)
                case let .delete(id, revision):
                    try await api.deleteHighlight(id: id, revision: revision)
                    deleted = id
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
            if let (id, _) = created, case .create(_, remove: true) = next[index].action {
                next[index].action = .delete(id: id, revision: 1)
                next[index].retry = nil
            } else {
                next.remove(at: index)
            }
            guard save(next) else { return updated }

            // Ignore any list response started before this mutation committed.
            refreshTokens[edit.entryId] = nil
            let current = annotations[edit.entryId] ?? []
            if let (id, anchor) = created, !current.contains(where: { $0.id == id }) {
                cacheAnnotations([Annotation(id: id, entryId: edit.entryId, parentId: nil,
                                             revision: 1, anchor: anchor)] + current, for: edit.entryId)
            }
            if let deleted {
                cacheAnnotations(current.filter { $0.id != deleted && $0.parentId != deleted }, for: edit.entryId)
            }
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
        #if DEBUG && targetEnvironment(simulator)
        let shouldMonitorPath = !PaperAPI.hasSimulatorFixtures
        #else
        let shouldMonitorPath = true
        #endif
        var timer: Task<Void, Never>?
        var wasReachable: Bool?
        worker = id
        wake = continuation
        continuation.yield(.foreground)
        let watcher = shouldMonitorPath ? NetworkPathWatcher(label: "Paper highlight connectivity") { reachable in
            continuation.yield(.network(reachable))
        } : nil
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
