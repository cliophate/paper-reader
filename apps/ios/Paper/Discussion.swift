import Foundation

struct ReaderServices: Decodable, Equatable, Sendable {
    var kirbyConfigured: Bool?
    var discussionConfigured: Bool?
    var readwiseConfigured: Bool?
    var saveDestinations: [SaveDestination]?
    var manualWebhooks: [ManualWebhookTarget]?

    var allSaveDestinations: [ReaderSaveDestination] {
        var items: [ReaderSaveDestination] = []
        if readwiseConfigured == true { items.append(.readwise) }
        for destination in saveDestinations ?? [] { items.append(.destination(destination)) }
        return items
    }

    func hasManualWebhook(for feedId: String, folderIds: Set<String>) -> Bool {
        (manualWebhooks ?? []).contains { target in
            (target.feedId.isEmpty || target.feedId == feedId) &&
            (target.folderId.isEmpty || folderIds.contains(target.folderId))
        }
    }

    var selectionActions: [PassageAction] { [.highlight, .note] + actions }

    var actions: [PassageAction] {
        var items: [PassageAction] = []
        if kirbyConfigured == true { items.append(.kirby) }
        if discussionConfigured == true { items.append(.discuss) }
        return items
    }
}

struct Discussion: Decodable, Sendable {
    struct Provider: Decodable, Sendable {
        let provider: String
        let model: String

        var name: String { provider == "codex" ? "Codex worker" : "OpenAI-compatible API" }
    }

    struct Source: Decodable, Sendable {
        struct Paragraph: Decodable, Identifiable, Sendable {
            let id: String
            let text: String
        }

        let title: String
        let warning: String
        let kind: String
        let paragraphs: [Paragraph]
    }

    struct Message: Decodable, Identifiable, Equatable, Sendable {
        let id: String
        let role: String
        let quote: String?
        var text: String
        let status: String
        let error: String?
    }

    struct Question: Encodable, Sendable {
        let entryId: String
        let requestId = UUID().uuidString
        let question: String
        let quote: String
    }

    struct Delta: Decodable, Sendable {
        let entryId: String
        let revision: Int
        let messageId: String
        let delta: String
    }

    enum Event: Sendable {
        case snapshot(Discussion?)
        case delta(Delta)

        init(data: Data, isDelta: Bool) throws {
            let decoder = JSONDecoder()
            if isDelta { self = .delta(try decoder.decode(Delta.self, from: data)) }
            else { self = .snapshot(try decoder.decode(Discussion?.self, from: data)) }
        }
    }

    let entryId: String
    var revision: Int
    let source: Source
    var messages: [Message]

    var busy: Bool { messages.contains { $0.status == "running" } }

    mutating func apply(_ event: Delta) {
        guard entryId == event.entryId, event.revision == revision + 1,
              let index = messages.indices.last, messages[index].id == event.messageId,
              messages[index].status == "running" else { return }
        messages[index].text += event.delta
        revision = event.revision
    }
}

extension PaperAPI {
    @concurrent
    func readerServices() async throws -> ReaderServices {
        let (data, _) = try await request("/api/status")
        return try decode(data)
    }

    @concurrent
    func createKirbyNote(title: String, sourceUrl: String, quote: String) async throws -> URL? {
        struct Receipt: Decodable {
            struct Draft: Decodable { let panelUrl: String }
            let result: Draft
        }
        let receipt: Receipt = try await post("/api/notes", body: ["title": title, "sourceUrl": sourceUrl, "quote": quote])
        return URL(string: receipt.result.panelUrl)?.readerLink
    }

    @concurrent
    func openDiscussion(entryId: String, fullText: Bool) async throws -> (Discussion.Provider, Discussion) {
        struct State: Decodable {
            let discussion: Discussion?
            let enabled: Bool
            let provider: Discussion.Provider
        }
        struct Start: Encodable {
            let entryId: String
            let fullText: Bool
        }
        let (data, _) = try await request("/api/discussion", query: [.init(name: "entryId", value: entryId)])
        let state: State = try decode(data)
        guard state.enabled else { throw PaperError.server(503, "Article discussions are off.") }
        let discussion: Discussion
        if let saved = state.discussion { discussion = saved }
        else { discussion = try await post("/api/discussion", body: Start(entryId: entryId, fullText: fullText)) }
        guard discussion.entryId == entryId else { throw PaperError.invalidResponse }
        return (state.provider, discussion)
    }

    @concurrent
    func changeDiscussion(entryId: String, delete: Bool) async throws {
        _ = try await request(delete ? "/api/discussion" : "/api/discussion/stop",
                              method: delete ? "DELETE" : "POST", body: JSONEncoder().encode(["entryId": entryId]))
    }
}
