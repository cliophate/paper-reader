import Foundation
import SwiftUI

enum LabelManagement {
    static func entryPathSegment(_ id: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: "/?#%")
        return id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
    }

    static func available(_ labels: [SyncLabel], assigned: [Article.Label]) -> [SyncLabel] {
        let ids = Set(assigned.compactMap(\.id))
        return labels.filter { !ids.contains($0.id) }
    }

    static func applying(_ labels: [Article.Label], to article: Article) -> Article {
        var result = article
        result.labels = labels
        result.summary.labels = labels
        return result
    }
}

extension PaperAPI {
    @concurrent func createLabel(title: String) async throws -> SyncLabel {
        struct Payload: Encodable, Sendable { let title: String }
        let (data, _) = try await request("/api/labels", method: "POST", body: try JSONEncoder().encode(Payload(title: title)))
        return try decode(data)
    }

    @concurrent func renameLabel(id: Int, title: String) async throws -> SyncLabel {
        struct Payload: Encodable, Sendable { let title: String }
        let (data, _) = try await request("/api/labels/\(id)", method: "PATCH", body: try JSONEncoder().encode(Payload(title: title)))
        return try decode(data)
    }

    @concurrent func deleteLabel(id: Int) async throws {
        _ = try await request("/api/labels/\(id)", method: "DELETE")
    }

    @concurrent func attachLabel(entryId: String, labelId: Int) async throws -> [Article.Label] {
        struct Payload: Encodable, Sendable { let labelId: Int }
        let path = "/api/entries/\(LabelManagement.entryPathSegment(entryId))/labels"
        let (data, _) = try await request(path, method: "POST", body: try JSONEncoder().encode(Payload(labelId: labelId)))
        struct Result: Decodable, Sendable { let labels: [Article.Label] }
        let result: Result = try decode(data)
        return result.labels
    }

    @concurrent func attachNewLabel(entryId: String, title: String) async throws -> [Article.Label] {
        struct Payload: Encodable, Sendable { let title: String }
        let path = "/api/entries/\(LabelManagement.entryPathSegment(entryId))/labels"
        let (data, _) = try await request(path, method: "POST", body: try JSONEncoder().encode(Payload(title: title)))
        struct Result: Decodable, Sendable { let labels: [Article.Label] }
        let result: Result = try decode(data)
        return result.labels
    }

    @concurrent func detachLabel(entryId: String, labelId: Int) async throws -> [Article.Label] {
        let path = "/api/entries/\(LabelManagement.entryPathSegment(entryId))/labels/\(labelId)"
        let (data, _) = try await request(path, method: "DELETE")
        struct Result: Decodable, Sendable { let labels: [Article.Label] }
        let result: Result = try decode(data)
        return result.labels
    }
}

struct ArticleLabelsSheet: View {
    let entryId: String
    let assigned: [Article.Label]
    let availableLabels: [SyncLabel]
    let api: PaperAPI
    let onChanged: @MainActor ([Article.Label]) -> Void
    let onExpired: @MainActor () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var error: String?
    @State private var busy = false

    var body: some View {
        NavigationStack {
            List {
                if !assigned.isEmpty {
                    Section("On this article") {
                        ForEach(assigned, id: \.id) { label in
                            HStack {
                                Label(label.title, systemImage: "tag")
                                Spacer()
                                Button("Remove", role: .destructive) { change { try await api.detachLabel(entryId: entryId, labelId: label.id ?? 0) } }
                                    .disabled(busy || label.id == nil)
                            }
                        }
                    }
                }
                Section("Available labels") {
                    ForEach(LabelManagement.available(availableLabels, assigned: assigned)) { label in
                        Button(label.title) { change { try await api.attachLabel(entryId: entryId, labelId: label.id) } }
                            .disabled(busy)
                    }
                }
                Section("New label") {
                    TextField("Label name", text: $title).onChange(of: title) { _, value in if value.count > 120 { title = String(value.prefix(120)) } }
                    Button("Add") { let value = title.trimmingCharacters(in: .whitespacesAndNewlines); change { try await api.attachNewLabel(entryId: entryId, title: value) }; title = "" }
                        .disabled(busy || title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                if let error { Text(error).foregroundStyle(.red) }
                if busy { ProgressView() }
            }
            .navigationTitle("Article labels")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func change(_ action: () async throws -> [Article.Label]) {
        guard !busy else { return }
        busy = true; error = nil
        Task {
            do { onChanged(try await action()) }
            catch PaperError.expiredSignIn { onExpired() }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}
