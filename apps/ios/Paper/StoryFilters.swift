import SwiftUI

struct StoryFilters: View {
    @Environment(\.paperTheme) private var theme
    @Binding var readFilter: ReadFilter
    @State private var preview: PaperAPI.ReadPreview?
    @State private var confirming = false

    @Bindable var stories: StoryListModel
    let api: PaperAPI
    let offline: OfflineLibrary
    let filter: StoryFilter
    let title: String
    let unreadCount: Int?
    let navigation: NavigationSnapshot?
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void

    private var disabledReason: String? {
        if !offline.isOnline { return "Connect to mark all as read." }
        if offline.pendingCount > 0 { return "Sync pending changes to mark all as read." }
        return nil
    }

    var body: some View {
        PerformanceTrace.measure("StoryList.filters") {
            VStack(spacing: 0) {
                if stories.isCurrent(filter), let receipt = stories.receipt {
                    HStack {
                        Text(receipt.count == 0 ? "Nothing to mark read" : "Marked \(receipt.count) read")
                        Spacer()
                        if let token = receipt.undoToken, receipt.count > 0 {
                            Button {
                                Task { await undo(token) }
                            } label: {
                                Text("Undo")
                                    .frame(minWidth: 44, minHeight: 44)
                                    .contentShape(Rectangle())
                            }
                            .accessibilityIdentifier("Undo")
                            .tint(theme.signal)
                            .disabled(stories.markingRead || disabledReason != nil)
                        }
                        Button("Dismiss", systemImage: "xmark") { stories.receipt = nil }
                            .labelStyle(.iconOnly)
                    }
                    .font(.inter(13))
                    .padding(.horizontal, 14)
                    .frame(maxWidth: 560, minHeight: 44)
                    .background(theme.panelStrong, in: .rect(cornerRadius: 12))
                    .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(theme.line) }
                    .padding(.horizontal, 8)
                    .padding(.bottom, 6)
                    .modifier(ReceiptTransition())
                    // Start the countdown when the destination list shows the receipt.
                    .task(id: receipt.id) {
                        do { try await Task.sleep(for: .seconds(15)) } catch { return }
                        if stories.receipt?.id == receipt.id { stories.receipt = nil }
                    }
                }
                ColumnBar {
                    markAllButton
                    Spacer(minLength: 0)
                    PaperSegments(selection: $readFilter, values: [.unread, .starred, .all],
                                  title: \.rawValue, label: "Show articles", identifier: "story-filter",
                                  sizeToContent: true)
                        .frame(minWidth: 0, maxWidth: 285)
                        .layoutPriority(1)
                    Spacer(minLength: 0)
                    if stories.searchPresented {
                        StorySearchSession(stories: stories)
                    } else {
                        Button {
                            stories.searchPresented = true
                            Diagnostics.record(.searchUsed)
                        } label: {
                            Image(systemName: "magnifyingglass")
                                .frame(width: 44, height: 44)
                                .contentShape(Rectangle())
                        }
                        .accessibilityLabel("Search")
                        .accessibilityIdentifier("story-search")
                    }
                }
            }
            .background(theme.panel)
            .sensoryFeedback(.selection, trigger: readFilter)
            .onChange(of: filter) {
                confirming = false
                preview = nil
            }
        }
    }

    private var markAllButton: some View {
        Button {
            Task { await askToMarkRead() }
        } label: {
            Image(systemName: "checkmark")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Mark all as read")
        .accessibilityHint(disabledReason ?? "")
        .disabled(stories.markingRead || disabledReason != nil || readFilter == .read || unreadCount == 0)
        .confirmationDialog(confirmationTitle, isPresented: $confirming, titleVisibility: .visible) {
            Button("Mark as read") { Task { await markRead() } }
                .disabled((preview?.count ?? unreadCount) == 0 || disabledReason != nil)
            Button("Cancel", role: .cancel) {}
        }
    }

    private var confirmationTitle: String {
        let count = preview?.count ?? unreadCount ?? 0
        let articles = count == 1 ? "article" : "articles"
        let stream = filter.readFilter == .starred && filter.stream != .all ? "Starred in \(title)" : title
        let scope = filter.query.isEmpty ? stream : "\(stream) matching \"\(filter.query)\""
        return "Mark \(count) \(articles) in \(scope) as read?"
    }

    private func askToMarkRead() async {
        guard stories.isCurrent(filter), !stories.markingRead, disabledReason == nil, readFilter != .read else { return }
        stories.markingRead = true
        defer { stories.markingRead = false }
        do {
            let needsPreview = filter.requiresPreview || unreadCount == nil
            let result = needsPreview ? try await api.previewRead(filter.requestStream, matching: filter.searchQuery) : nil
            guard stories.isCurrent(filter) else { return }
            preview = result
            confirming = true
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { stories.actionIssue = error.localizedDescription }
        }
    }

    private func markRead() async {
        guard stories.isCurrent(filter), !stories.markingRead, disabledReason == nil, readFilter != .read else { return }
        #if DEBUG && targetEnvironment(simulator)
        // The heartbeat keeps the slowest view creation since launch until reset.
        if PaperAPI.hasSimulatorFixtures { MainActorHeartbeat.shared.reset() }
        #endif
        stories.markingRead = true
        defer { stories.markingRead = false }
        do {
            let receipt = try await stories.markAll(in: filter, navigation: navigation, previewCount: preview?.count) {
                if let preview { return try await api.confirmRead(preview) }
                return try await api.markStreamRead(filter.requestStream)
            }
            Diagnostics.record(.markAllRead)
            // Navigation and offline sync can take longer than the write. Show Undo immediately.
            Task {
                await onUpdate()
                stories.finishCountRefresh(receipt.id)
            }
            guard stories.isCurrent(filter) else { return }
            // Only the automatic switch after Mark all carries its Undo to Unread.
            var destination = filter
            if filter.query.isEmpty, readFilter == .all { destination.readFilter = .unread }
            stories.showReceipt(receipt, in: destination)
            if destination != filter {
                readFilter = destination.readFilter
            } else {
                Task {
                    guard stories.isCurrent(filter), stories.receipt?.id == receipt.id else { return }
                    await stories.reloadCurrent(api: api, offline: offline, onExpired: onExpired)
                }
            }
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { stories.actionIssue = error.localizedDescription }
        }
    }

    private func undo(_ token: String) async {
        guard !stories.markingRead, disabledReason == nil, let receipt = stories.receipt,
              receipt.undoToken == token else { return }
        stories.markingRead = true
        defer { stories.markingRead = false }
        do {
            try await api.undoRead(token)
            stories.finishCountRefresh(receipt.id)
            if stories.isCurrent(filter) {
                stories.receipt = nil
                if let ids = receipt.ids { stories.applyRead(false, to: ids) }
            }
            await onUpdate()
            if receipt.ids == nil, stories.isCurrent(filter) {
                await stories.reloadCurrent(api: api, offline: offline, onExpired: onExpired)
            }
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { stories.actionIssue = error.localizedDescription }
        }
    }
}

// Keep keystrokes local. Publishing a query replaces the list's sections and updates
// the navigation bar that hosts the search field.
private struct StorySearchSession: View {
    @Bindable var stories: StoryListModel
    @State private var draft: String

    init(stories: StoryListModel) {
        self.stories = stories
        _draft = State(initialValue: stories.search)
    }

    var body: some View {
        CancelSearchButton(isPresented: $stories.searchPresented)
            .searchable(text: $draft, isPresented: $stories.searchPresented,
                        placement: .navigationBarDrawer(displayMode: .always), prompt: "Search articles")
            .task(id: draft) { [draft] in
                guard draft != stories.search else { return }
                if !draft.isEmpty {
                    do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                }
                guard !Task.isCancelled, stories.searchPresented else { return }
                stories.search = draft
            }
    }
}

private struct CancelSearchButton: View {
    @Environment(\.dismissSearch) private var dismissSearch
    @Binding var isPresented: Bool

    var body: some View {
        Button {
            dismissSearch()
            isPresented = false
        } label: {
            Image(systemName: "xmark")
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .accessibilityLabel("Cancel")
        .accessibilityIdentifier("story-cancel-search")
    }
}

extension NavigationSnapshot {
    func unreadCount(in stream: Stream) -> Int? {
        switch stream {
        case .all: unread
        case let .category(id): folders.first { $0.id == id }?.unread
        case let .feed(id):
            (folders.lazy.flatMap(\.feeds).first { $0.id == id } ?? uncategorized.first { $0.id == id })?.unread
        case let .label(id): labels?.first { $0.id == id }?.unreadCount
        case .starred, .view: nil
        }
    }

    func nextUnread(after stream: Stream) -> Stream? {
        guard stream != .all else { return nil }
        let sources: [(Stream, Int)]
        if case .category = stream {
            sources = folders.map { (.category($0.id), $0.unread) } + uncategorized.map { (.feed($0.id), $0.unread) }
        } else {
            sources = (folders.flatMap(\.feeds) + uncategorized).map { (.feed($0.id), $0.unread) }
        }
        let start = sources.firstIndex { $0.0 == stream }.map { $0 + 1 } ?? 0
        return (sources.dropFirst(start) + sources.prefix(start)).first { $0.0 != stream && $0.1 > 0 }?.0
    }
}

struct BulkRead {
    let filter: StoryFilter
    private var visible = UnreadDeltas()
    private let previewCount: Int?

    var wholeStream: Bool { filter.query.isEmpty && filter.readFilter != .starred }

    init(filter: StoryFilter, entries: [Entry], pinnedID: String?, previewCount: Int?) {
        self.previewCount = previewCount
        self.filter = filter
        for row in entries where includes(row, pinnedID: pinnedID) {
            visible.add(-1, feed: row.feedId, labels: row.labels?.compactMap(\.id) ?? [])
        }
    }

    func includes(_ entry: Entry, pinnedID: String?) -> Bool {
        entry.id != pinnedID && !entry.read && filter.readFilter.includes(entry)
    }

    func sidebar(_ navigation: NavigationSnapshot) -> NavigationSnapshot {
        var feeds = visible.feeds
        var labels = visible.labels
        // Search, view and starred previews give a total, not a breakdown by feed.
        // For whole feeds and folders we can also clear counts beyond the loaded page.
        if wholeStream {
            switch filter.stream {
            case .all:
                for folder in navigation.folders {
                    for feed in folder.feeds { feeds[feed.id] = -feed.unread }
                }
                for feed in navigation.uncategorized { feeds[feed.id] = -feed.unread }
                for label in navigation.labels ?? [] { labels[label.id] = -(label.unreadCount ?? 0) }
            case .category(let id):
                for feed in navigation.folders.first(where: { $0.id == id })?.feeds ?? [] {
                    feeds[feed.id] = -feed.unread
                }
            case .feed(let id):
                if let count = navigation.unreadCount(in: filter.stream) { feeds[id] = -count }
            case .label(let id):
                if let count = navigation.unreadCount(in: filter.stream) { labels[id] = -count }
            case .starred, .view: break
            }
        }
        let total = wholeStream && filter.stream == .all ? 0 : previewCount.map { max(0, navigation.unread - $0) }
        return navigation.adjustingCounts(unreadByFeed: feeds, unreadByLabel: labels, unreadTotal: total)
    }
}
