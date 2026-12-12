import SwiftUI

struct StoryFilters: View {
    @Environment(\.paperTheme) private var theme
    @Binding var readFilter: ReadFilter
    @State private var preview: PaperAPI.ReadPreview?
    @State private var receipt: PaperAPI.ReadReceipt?
    @State private var busy = false

    let stories: StoryListModel
    let api: PaperAPI
    let offline: OfflineLibrary
    let filter: StoryFilter
    let title: String
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void

    private var disabledReason: String? {
        if !offline.isOnline { return "Connect to mark all as read." }
        if offline.pendingCount > 0 { return "Sync pending changes to mark all as read." }
        return nil
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Picker("Show articles", selection: $readFilter) {
                    ForEach(ReadFilter.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("story-filter")
                Menu {
                    Button("Mark all as read", systemImage: "checkmark.circle") {
                        Task { await markRead() }
                    }
                    .disabled(busy || disabledReason != nil || readFilter == .read)
                    if let disabledReason { Text(disabledReason) }
                } label: {
                    Image(systemName: "checkmark.circle")
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("Article actions")
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            if let receipt {
                HStack {
                    Text(receipt.count == 0 ? "Nothing to mark read" : "Marked \(receipt.count) read")
                    Spacer()
                    if let token = receipt.undoToken, receipt.count > 0 {
                        Button("Undo") { Task { await undo(token) } }
                            .disabled(busy || disabledReason != nil)
                    }
                    Button("Dismiss", systemImage: "xmark") { self.receipt = nil }
                        .labelStyle(.iconOnly)
                }
                .font(.inter(13))
                .padding(.horizontal, 14)
                .frame(minHeight: 44)
            }
            Divider()
        }
        .background(theme.panel)
        .onChange(of: filter) { preview = nil }
        .task(id: receipt?.id) {
            guard receipt != nil else { return }
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            receipt = nil
        }
        .alert(confirmationTitle, isPresented: Binding(
            get: { preview != nil }, set: { if !$0 { preview = nil } }
        ), presenting: preview) { preview in
            Button("Mark \(preview.count) read") { Task { await markRead(confirming: preview) } }
                .disabled(preview.count == 0 || disabledReason != nil)
            Button("Cancel", role: .cancel) {}
        } message: { preview in
            if !filter.query.isEmpty {
                Text("\(preview.count) unread articles in \(title) match this search.")
            }
        }
    }

    private var confirmationTitle: String {
        guard filter.query.isEmpty, case .view = filter.stream, let preview else {
            return "Mark search results read?"
        }
        let articles = preview.count == 1 ? "article" : "articles"
        return "Mark \(preview.count) \(articles) in \(title) read?"
    }

    private func markRead(confirming preview: PaperAPI.ReadPreview? = nil) async {
        guard !busy, disabledReason == nil, readFilter != .read else { return }
        busy = true
        defer { busy = false }
        do {
            if let preview {
                receipt = try await api.confirmRead(preview)
            } else if filter.requiresPreview {
                let result = try await api.previewRead(filter.stream, matching: filter.query)
                if stories.isCurrent(filter) { self.preview = result }
                return
            } else {
                receipt = try await api.markStreamRead(filter.stream)
            }
            if stories.isCurrent(filter) { stories.selection = nil }
            await refresh()
        } catch PaperError.expiredSignIn {
            onExpired()
        } catch {
            stories.actionIssue = error.localizedDescription
        }
    }

    private func undo(_ token: String) async {
        guard !busy, disabledReason == nil, receipt?.undoToken == token else { return }
        busy = true
        defer { busy = false }
        do {
            try await api.undoRead(token)
            receipt = nil
            await refresh()
        } catch PaperError.expiredSignIn {
            onExpired()
        } catch {
            stories.actionIssue = error.localizedDescription
        }
    }

    private func refresh() async {
        await onUpdate()
        await stories.reloadCurrent(api: api, offline: offline, onExpired: onExpired)
    }
}
