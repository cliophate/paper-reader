import Foundation
import SwiftUI
import UIKit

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
    var title: String {
        switch self {
        case .content: "Missing or broken content"
        case .media: "Image or video problem"
        case .metadata: "Title, author, or feed metadata"
        case .social: "Social post rendering"
        case .other: "Something else"
        }
    }

    static func defaultIssue(for kind: String?) -> Self {
        (kind == nil || kind == "article") ? .content : .social
    }
}

struct ReportTarget: Identifiable {
    let id = UUID()
    let article: Article
}

extension NavigationSnapshot {
    func folders(for feedId: String) -> [Folder] {
        folders.filter { $0.feeds.contains { $0.id == feedId } }
    }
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
    @Environment(\.paperTheme) private var theme
    @State private var issue: ArticleReportIssue
    @State private var note = ""
    @State private var error: String?
    @State private var busy = false
    let target: ReportTarget
    let api: PaperAPI
    let onExpired: @MainActor () -> Void
    let onSaved: @MainActor () -> Void

    init(target: ReportTarget, api: PaperAPI, onExpired: @escaping @MainActor () -> Void,
         onSaved: @escaping @MainActor () -> Void) {
        self.target = target
        self.api = api
        self.onExpired = onExpired
        self.onSaved = onSaved
        _issue = State(initialValue: ArticleReportIssue.defaultIssue(for: target.article.summary.kind))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(target.article.summary.headline)
                        .font(.inter(15, .semibold))
                        .foregroundStyle(theme.ink)
                    Picker("What is wrong?", selection: $issue) {
                        ForEach(ArticleReportIssue.allCases) { issue in Text(issue.title).tag(issue) }
                    }
                }
                Section("Note") {
                    TextEditor(text: $note).frame(minHeight: 120)
                }
                if let error { Text(error).foregroundStyle(theme.signal) }
            }
            .navigationTitle("Report a problem")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Submit") {
                        guard !busy else { return }
                        busy = true
                        error = nil
                        let client = ArticleReportClient(
                            location: "ipad",
                            viewport: Self.viewportLabel(),
                            userAgent: "Paper for iPad",
                            theme: theme.isBlack ? "black" : theme.isDark ? "dark" : "light",
                            fullText: target.article.fullText
                        )
                        let entryId = target.article.summary.id
                        let selectedIssue = issue
                        let trimmed = note.trimmingCharacters(in: .whitespacesAndNewlines)
                        Task {
                            do {
                                try await api.reportArticle(entryId: entryId, issue: selectedIssue, note: trimmed, client: client)
                                onSaved()
                                dismiss()
                            } catch PaperError.expiredSignIn {
                                busy = false
                                dismiss()
                                onExpired()
                            } catch {
                                self.error = error.localizedDescription
                                busy = false
                            }
                        }
                    }.disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy)
        }
    }

    @MainActor
    private static func viewportLabel() -> String {
        let size = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive }?
            .screen.bounds.size
        guard let size else { return "" }
        return "\(Int(size.width))x\(Int(size.height))"
    }
}
