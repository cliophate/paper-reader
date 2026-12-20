import Foundation
import SwiftUI

struct SaveDestination: Decodable, Equatable, Sendable {
    let id: String
    let name: String
}

struct ManualWebhookTarget: Decodable, Equatable, Sendable {
    let feedId: String
    let folderId: String
}

enum ReaderSaveDestination: Equatable, Identifiable, Sendable {
    case readwise
    case destination(SaveDestination)

    var id: String {
        switch self {
        case .readwise: "readwise"
        case let .destination(destination): destination.id
        }
    }
    var name: String {
        switch self {
        case .readwise: "Readwise Reader"
        case let .destination(destination): destination.name
        }
    }
}

enum ArticleReportIssue: String, CaseIterable, Identifiable, Encodable, Sendable {
    case content, media, metadata, social, other
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
}

struct ArticleReportClient: Encodable, Sendable {
    let location: String
    let viewport: String
    let userAgent: String
    let theme: String
    let fullText: Bool
}

struct ArticleSaveBody: Encodable, Sendable {
    let url: String
    let title: String
    let tags: [String]
}
struct ArticleReportBody: Encodable, Sendable {
    let entryId: String
    let issue: ArticleReportIssue
    let note: String
    let client: ArticleReportClient
}
struct WebhookReceipt: Decodable, Sendable {
    let count: Int
    let message: String?
    var description: String {
        let prefix = "Queued for \(count) delivery target\(count == 1 ? "" : "s")."
        guard let message, !message.isEmpty else { return prefix }
        return "\(prefix) \(message)"
    }
}

extension PaperAPI {
    static func destinationPath(_ id: String) throws -> String {
        guard !id.isEmpty, id.utf8.allSatisfy({ (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95 }) else {
            throw PaperError.invalidResponse
        }
        return "/api/save/\(id)"
    }

    @concurrent
    func saveToReadwise(url: String, title: String) async throws {
        _ = try await request("/api/readwise", method: "POST", body: JSONEncoder().encode(["url": url, "title": title]))
    }

    @concurrent
    func saveToDestination(id: String, url: String, title: String, tags: [String]) async throws -> String? {
        struct Receipt: Decodable, Sendable { let note: String? }
        let receipt: Receipt = try await post(Self.destinationPath(id), body: ArticleSaveBody(url: url, title: title, tags: tags))
        return receipt.note
    }

    @concurrent
    func sendToWebhook(entryId: String) async throws -> String {
        let receipt: WebhookReceipt = try await post("/api/entries/send-to-webhook", body: ["id": entryId])
        return receipt.description
    }

    @concurrent
    func reportArticle(entryId: String, issue: ArticleReportIssue, note: String, client: ArticleReportClient) async throws {
        let body = ArticleReportBody(entryId: entryId, issue: issue, note: note, client: client)
        _ = try await request("/api/reports", method: "POST", body: JSONEncoder().encode(body))
    }
}

struct ReportArticleSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @State private var issue: ArticleReportIssue = .content
    @State private var note = ""
    @State private var error: String?
    @State private var busy = false
    let article: Article
    let api: PaperAPI
    let onExpired: @MainActor () -> Void
    let onSaved: @MainActor () -> Void
    let onSubmitting: @MainActor () -> Void
    let onFailure: @MainActor (String) -> Void

    var body: some View {
        GeometryReader { geometry in
            NavigationStack {
                Form {
                    Picker("Issue", selection: $issue) {
                        ForEach(ArticleReportIssue.allCases) { issue in Text(issue.title).tag(issue) }
                    }
                    Section("Note (optional)") {
                        TextEditor(text: $note).frame(minHeight: 120)
                    }
                    if let error { Text(error).foregroundStyle(.red) }
                }
                .navigationTitle("Report an issue")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Submit") {
                            busy = true
                            error = nil
                            onSubmitting()
                            let client = ArticleReportClient(location: "ipad", viewport: "\(Int(geometry.size.width))x\(Int(geometry.size.height))", userAgent: "Paper for iPad", theme: colorScheme == .dark ? "dark" : "light", fullText: article.fullText)
                            Task {
                                do {
                                    try await api.reportArticle(entryId: article.summary.id, issue: issue, note: note.trimmingCharacters(in: .whitespacesAndNewlines), client: client)
                                    onSaved()
                                    dismiss()
                                } catch PaperError.expiredSignIn { onExpired(); busy = false }
                                catch { self.error = error.localizedDescription; onFailure(error.localizedDescription); busy = false }
                            }
                        }.disabled(busy)
                    }
                }
                .interactiveDismissDisabled(busy)
            }
        }
    }
}
