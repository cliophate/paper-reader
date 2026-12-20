import Foundation
import SwiftUI

enum LabelManagement {
    private static let unreserved = CharacterSet(
        charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~"
    )

    static func entryPathSegment(_ id: String) -> String {
        id.addingPercentEncoding(withAllowedCharacters: unreserved) ?? id
    }

    static func available(_ labels: [SyncLabel], assigned: [Article.Label]) -> [SyncLabel] {
        let ids = Set(assigned.compactMap(\.id))
        let unindexedTitles = Set(assigned.filter { $0.id == nil }.map { $0.title.lowercased() })
        return labels.filter { label in
            !ids.contains(label.id) && !unindexedTitles.contains(label.title.lowercased())
        }
    }

    static func applying(_ labels: [Article.Label], to article: Article) -> Article {
        var result = article
        result.labels = labels
        result.summary.labels = labels
        return result
    }
}

enum LabelEdit: Identifiable {
    case create
    case rename(SyncLabel)

    var id: String {
        switch self {
        case .create: "create"
        case let .rename(label): "rename-\(label.id)"
        }
    }

    var navigationTitle: String {
        switch self {
        case .create: "New label"
        case .rename: "Rename label"
        }
    }

    var initialTitle: String {
        switch self {
        case .create: ""
        case let .rename(label): label.title
        }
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

struct LabelEditorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.paperTheme) private var theme
    @State private var title: String
    @State private var error: String?
    @State private var busy = false

    let edit: LabelEdit
    let api: PaperAPI
    let onSaved: @MainActor () async -> Void
    let onExpired: @MainActor () -> Void

    init(edit: LabelEdit, api: PaperAPI, onSaved: @escaping @MainActor () async -> Void,
         onExpired: @escaping @MainActor () -> Void) {
        self.edit = edit
        self.api = api
        self.onSaved = onSaved
        self.onExpired = onExpired
        _title = State(initialValue: edit.initialTitle)
    }

    private var trimmed: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Label name", text: $title)
                    .onChange(of: title) { _, value in
                        if value.count > 120 { title = String(value.prefix(120)) }
                    }
                    .disabled(busy)
                if let error {
                    Text(error).foregroundStyle(theme.signal)
                }
            }
            .navigationTitle(edit.navigationTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }.disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(busy || trimmed.isEmpty)
                }
            }
            .interactiveDismissDisabled(busy)
        }
    }

    private func save() {
        let value = trimmed
        guard !busy, !value.isEmpty else { return }
        busy = true
        error = nil
        Task {
            do {
                switch edit {
                case .create: _ = try await api.createLabel(title: value)
                case let .rename(label): _ = try await api.renameLabel(id: label.id, title: value)
                }
                await onSaved()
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
    }
}

struct ArticleLabelsSheet: View {
    let entryId: String
    let assigned: [Article.Label]
    let availableLabels: [SyncLabel]
    let api: PaperAPI
    let onChanged: @MainActor (String, [Article.Label]) -> Void
    let onExpired: @MainActor () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.paperTheme) private var theme
    @State private var title = ""
    @State private var error: String?
    @State private var busy = false

    private var available: [SyncLabel] { LabelManagement.available(availableLabels, assigned: assigned) }
    private var trimmed: String { title.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            List {
                if !assigned.isEmpty {
                    Section("On this article") {
                        ForEach(Array(assigned.enumerated()), id: \.offset) { _, label in
                            HStack {
                                Label(label.title, systemImage: "tag")
                                Spacer()
                                if let id = label.id {
                                    Button("Remove", role: .destructive) {
                                        change { try await api.detachLabel(entryId: entryId, labelId: id) }
                                    }
                                    .disabled(busy)
                                }
                            }
                        }
                    }
                }
                if !available.isEmpty {
                    Section("Available labels") {
                        ForEach(available) { label in
                            Button(label.title) {
                                change { try await api.attachLabel(entryId: entryId, labelId: label.id) }
                            }
                            .disabled(busy)
                        }
                    }
                }
                Section("New label") {
                    TextField("Label name", text: $title)
                        .onChange(of: title) { _, value in
                            if value.count > 120 { title = String(value.prefix(120)) }
                        }
                        .disabled(busy)
                    Button("Add") {
                        let value = trimmed
                        guard !value.isEmpty else { return }
                        change(clearTitleOnSuccess: true) {
                            try await api.attachNewLabel(entryId: entryId, title: value)
                        }
                    }
                    .disabled(busy || trimmed.isEmpty)
                }
                if let error { Text(error).foregroundStyle(theme.signal) }
                if busy { ProgressView() }
            }
            .navigationTitle("Article labels")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }

    private func change(clearTitleOnSuccess: Bool = false, _ action: @escaping @MainActor () async throws -> [Article.Label]) {
        guard !busy else { return }
        let targetEntryId = entryId
        busy = true
        error = nil
        Task {
            do {
                let updated = try await action()
                if clearTitleOnSuccess { title = "" }
                onChanged(targetEntryId, updated)
            } catch PaperError.expiredSignIn {
                dismiss()
                onExpired()
            } catch {
                self.error = error.localizedDescription
            }
            busy = false
        }
    }
}
