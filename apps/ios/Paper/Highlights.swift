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

struct ReaderHighlight: Encodable, Identifiable, Equatable {
    let id: String
    let anchor: PassageAnchor
}

@Observable @MainActor
final class HighlightStore {
    private struct Pending: Codable, Identifiable, Equatable {
        enum Action: Codable, Equatable {
            case create(HighlightCreate, remove: Bool)
            case delete(id: Int, revision: Int)
        }

        let id: UUID
        let entryId: String
        var action: Action
    }

    private struct Failure {
        let operation: UUID
        let message: String
    }

    private let file: URL
    private var pending: [Pending] = []
    private var annotations: [String: [Annotation]] = [:]
    private var refreshTokens: [String: UUID] = [:]
    private var loadIssues: [String: String] = [:]
    private var failures: [String: Failure] = [:]
    private var storageIssue: String?
    private var loaded = false
    private var replaying = false

    convenience init(server: PaperServer) {
        let directory = URL.applicationSupportDirectory.appending(path: "Paper/Highlight queue", directoryHint: .isDirectory)
        #if DEBUG && targetEnvironment(simulator)
        let root = Self.simulatorQueueDirectory ?? directory
        #else
        let root = directory
        #endif
        let digest = SHA256.hash(data: Data(server.url.absoluteString.utf8))
            .map { String(format: "%02x", $0) }.joined()
        self.init(file: root.appending(path: "\(digest).json"))
    }

    #if DEBUG && targetEnvironment(simulator)
    static var simulatorQueueDirectory: URL? {
        guard PaperAPI.simulatorFixtures != nil else { return nil }
        let run = ProcessInfo.processInfo.environment["PAPER_UI_FIXTURE_RUN"].flatMap(UUID.init(uuidString:))
        return URL.temporaryDirectory.appending(path: "Paper simulator \(run?.uuidString ?? "fixtures")")
    }
    #endif

    init(file: URL) {
        self.file = file
        do {
            pending = try JSONDecoder().decode([Pending].self, from: Data(contentsOf: file))
            loaded = true
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            loaded = true
        } catch {
            storageIssue = "Paper couldn't read the local highlight queue."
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
        storageIssue ?? failures[entryId]?.message ?? loadIssues[entryId]
    }

    func hasFailedChange(for entryId: String) -> Bool { failures[entryId] != nil }

    func hasNotes(highlight id: String, in entryId: String) -> Bool {
        guard let id = Int(id) else { return false }
        return annotations[entryId]?.contains { $0.parentId == id } ?? false
    }

    @discardableResult
    func add(_ anchor: PassageAnchor, to entryId: String) -> Bool {
        let clientId = UUID()
        let create = HighlightCreate(entryId: entryId, anchor: anchor, clientId: clientId)
        return save(pending + [Pending(id: clientId, entryId: entryId, action: .create(create, remove: false))])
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
                  let item = annotations[entryId]?.first(where: { $0.id == id && $0.anchor != nil }),
                  highlights(for: entryId).contains(where: { $0.id == String(id) }) {
            next.append(Pending(id: UUID(), entryId: entryId, action: .delete(id: id, revision: item.revision)))
        } else {
            return false
        }
        return save(next)
    }

    func cancelFailedChange(for entryId: String) {
        guard !replaying, let failure = failures[entryId] else { return }
        if save(pending.filter { $0.id != failure.operation }) { failures[entryId] = nil }
    }

    func refresh(entryId: String, api: PaperAPI, onExpired: @MainActor () -> Void) async {
        let token = UUID()
        refreshTokens[entryId] = token
        do {
            let items = try await api.annotations(entryId)
            try Task.checkCancellation()
            guard refreshTokens[entryId] == token else { return }
            annotations[entryId] = items
            loadIssues[entryId] = nil
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch {
            if refreshTokens[entryId] == token {
                loadIssues[entryId] = "Couldn't load highlights. \(error.localizedDescription)"
            }
        }
    }

    @discardableResult
    func replay(using api: any HighlightTransport, onExpired: @MainActor () -> Void = {}) async -> Set<String> {
        guard loaded, !replaying else { return [] }
        replaying = true
        defer { replaying = false }
        var blocked: Set<String> = []
        var updated: Set<String> = []

        while !Task.isCancelled, let edit = pending.first(where: { !blocked.contains($0.entryId) }) {
            var created: (Int, PassageAnchor)?
            var deleted: Int?
            do {
                switch edit.action {
                case let .create(create, _):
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
                failures[edit.entryId] = Failure(operation: edit.id, message: "Highlight change pending. \(error.localizedDescription)")
                blocked.insert(edit.entryId)
                continue
            }

            var next = pending
            guard let index = next.firstIndex(where: { $0.id == edit.id }) else { continue }
            if let (id, _) = created, case .create(_, remove: true) = next[index].action {
                next[index].action = .delete(id: id, revision: 1)
            } else {
                next.remove(at: index)
            }
            guard save(next) else { return updated }

            // Ignore any list response started before this mutation committed.
            refreshTokens[edit.entryId] = nil
            let current = annotations[edit.entryId] ?? []
            if let (id, anchor) = created, !current.contains(where: { $0.id == id }) {
                annotations[edit.entryId] = [Annotation(id: id, entryId: edit.entryId, parentId: nil,
                                                       revision: 1, anchor: anchor)] + current
            }
            if let deleted { annotations[edit.entryId] = current.filter { $0.id != deleted && $0.parentId != deleted } }
            failures[edit.entryId] = nil
            updated.insert(edit.entryId)
        }
        return updated
    }

    func sync(api: PaperAPI, onExpired: @MainActor () -> Void) async {
        for entryId in await replay(using: api, onExpired: onExpired) {
            await refresh(entryId: entryId, api: api, onExpired: onExpired)
        }
    }

    private func save(_ changes: [Pending]) -> Bool {
        guard loaded else { return false }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try JSONEncoder().encode(changes).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            pending = changes
            storageIssue = nil
            return true
        } catch {
            storageIssue = "Paper couldn't write the local highlight queue. Try again."
            return false
        }
    }
}
