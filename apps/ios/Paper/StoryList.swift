import SwiftUI
import UIKit

struct StoryList: View {
    @Environment(\.paperTheme) private var theme
    @State private var showingOfflineStatus = false
    @Bindable var stories: StoryListModel
    @Binding var readFilter: ReadFilter

    let api: PaperAPI
    let offline: OfflineLibrary
    let filter: StoryFilter
    let icons: [String: String]
    let title: String
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void

    var body: some View {
        List(selection: $stories.selection) {
            ForEach(stories.entries) { row in
                let entry = stories.displayed(row)
                NavigationLink(value: entry.id) {
                    StoryRow(entry: entry, icon: api.server.iconURL(icons[entry.feedId]),
                             selected: stories.selection == entry.id)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                        .background(StoryCellFocus())
                }
                .focusEffectDisabled()
                .listRowInsets(.init())
                .listRowSeparatorTint(theme.line)
                .listRowBackground(rowBackground(selected: stories.selection == entry.id))
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    Button(entry.readActionTitle, systemImage: entry.readSymbol) {
                        Task { await update(entry, operation: entry.read ? .unread : .read) }
                    }
                    .tint(PaperTheme.readAction)
                    .disabled(stories.updating.contains(entry.id))
                }
                .swipeActions(allowsFullSwipe: false) {
                    Button(entry.starred ? "Unstar" : "Star", systemImage: entry.starred ? "star.slash" : "star") {
                        Task { await update(entry, operation: entry.starred ? .unstar : .star) }
                    }
                    .tint(theme.accent)
                    .foregroundStyle(theme.accentInk)
                    .disabled(stories.updating.contains(entry.id))
                }
            }

            if stories.hasMore {
                Group {
                    if stories.loading && !stories.replacing {
                        ProgressView("Loading more articles")
                    } else if let issue = stories.issue, !stories.replacing {
                        VStack(alignment: .leading, spacing: 10) {
                            Text(issue).foregroundStyle(theme.signal)
                            Button("Retry") { Task { await load(replacing: false) } }
                        }
                    } else {
                        Button("Load more") { Task { await load(replacing: false) } }
                            .disabled(stories.loading)
                    }
                }
                .listRowBackground(theme.panel)
            } else if stories.showingLocal && !offline.isOnline && !stories.entries.isEmpty {
                Text("Older articles are available when online")
                    .font(.inter(12, relativeTo: .footnote))
                    .foregroundStyle(theme.muted)
                    .listRowBackground(theme.panel)
            }
        }
        .overlay {
            if stories.entries.isEmpty && !stories.hasMore {
                if stories.loading {
                    ProgressView("Loading articles")
                        .foregroundStyle(theme.muted)
                } else if !offline.isOnline {
                    if filter.supportsOffline && offline.supported != false {
                        ContentUnavailableView("No offline articles", systemImage: "tray")
                    } else {
                        ContentUnavailableView("Available when online", systemImage: "wifi.slash")
                    }
                } else if let issue = stories.issue {
                    ContentUnavailableView {
                        Label("Could not load articles", systemImage: "tray")
                    } description: {
                        Text(issue)
                    } actions: {
                        Button("Retry") { Task { await load(replacing: true) } }
                            .buttonStyle(.bordered)
                    }
                } else if filter.query.isEmpty {
                    ContentUnavailableView("No articles", systemImage: "tray")
                } else {
                    ContentUnavailableView.search(text: filter.query)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(theme.panel.ignoresSafeArea())
        .scrollEdgeEffectStyle(.hard, for: .all)
        .font(.inter(14))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 7) {
                    Text(title)
                        .font(.inter(17, .bold, relativeTo: .headline))
                        .lineLimit(1)
                        .accessibilityAddTraits(.isHeader)
                    if !offline.isOnline {
                        offlineBadge
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh articles", systemImage: "arrow.clockwise") {
                    Task { await load(replacing: true) }
                }
                .disabled(stories.loading)
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            StoryFilters(readFilter: $readFilter, stories: stories, api: api, offline: offline,
                         filter: filter, title: title, onExpired: onExpired, onUpdate: onUpdate)
        }
        .searchable(
            text: $stories.search, isPresented: $stories.searchPresented,
            placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search articles"
        )
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let message = offline.queueIssue {
                HStack {
                    Text(message).foregroundStyle(theme.muted)
                    Spacer()
                    Button("Retry") { offline.retryEdits() }
                }
                .font(.inter(13))
                .padding(12)
                .background(theme.panel)
            }
        }
        .alert("Could not refresh articles", isPresented: Binding(
            get: { stories.replacing && !stories.entries.isEmpty && stories.issue != nil },
            set: { if !$0 { stories.dismissIssue() } }
        )) {
            Button("Retry") { Task { await load(replacing: true) } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(stories.issue ?? "")
        }
        .refreshable { await load(replacing: true) }
    }

    private var offlineBadge: some View {
        let label = offline.canRequestServer ? "Can't reach server" : "Offline"
        let pending = offline.pendingCount
        let pendingLabel = pending == 1 ? "1 article change pending" : "\(pending) article changes pending"
        return Button {
            showingOfflineStatus = true
        } label: {
            HStack(spacing: 5) {
                Text(label)
                if pending > 0 { Text(pending, format: .number).monospacedDigit() }
            }
            .font(.inter(12, .semibold, relativeTo: .caption))
            .foregroundStyle(theme.accentInk)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(theme.accent, in: .capsule)
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityValue(pending > 0 ? pendingLabel : "")
        .accessibilityHint("Shows offline status")
        .accessibilityIdentifier("offline-indicator")
        .popover(isPresented: $showingOfflineStatus) {
            VStack(alignment: .leading, spacing: 8) {
                Text(label).font(.inter(15, .semibold))
                Text(offline.canRequestServer
                     ? "Your device has a network connection. Paper couldn't reach your server."
                     : "Connect to a network to sync with your server.")
                if pending > 0 {
                    Text("\(pendingLabel). Paper will send them when it reconnects.")
                }
            }
            .font(.inter(14, relativeTo: .subheadline))
            .foregroundStyle(theme.ink)
            .frame(idealWidth: 250, maxWidth: 280, alignment: .leading)
            .padding(16)
        }
    }

    private func rowBackground(selected: Bool) -> some View {
        (selected ? theme.selected : theme.panel)
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(theme.accent).frame(width: 3) }
            }
    }

    private func load(replacing: Bool) async {
        if replacing, let selected = stories.selected, !filter.readFilter.includes(selected) {
            stories.selection = nil
        }
        await stories.load(api: api, offline: offline, filter: filter, replacing: replacing, onExpired: onExpired)
        if replacing { await onUpdate() }
    }

    private func update(_ entry: Entry, operation: ArticleOperation) async {
        if await stories.update(entry, operation: operation, api: api, offline: offline, onExpired: onExpired),
           offline.supported != true {
            await onUpdate()
        }
    }
}

enum ReadFilter: String, CaseIterable {
    case unread = "Unread", all = "All", read = "Read"

    func includes(_ entry: Entry) -> Bool {
        self == .all || entry.read == (self == .read)
    }
}

struct StoryFilter: Hashable {
    let stream: Stream
    let query: String
    var readFilter: ReadFilter = .all

    var searchQuery: String {
        switch readFilter {
        case .read: query.isEmpty ? "is:read" : "is:read (\(query))"
        // The server returns every starred entry unless a search is active.
        case .unread where stream == .starred && query.isEmpty: "is:unread"
        default: query
        }
    }

    var requiresPreview: Bool {
        if case .view = stream { return true }
        return !query.isEmpty
    }

    var supportsOffline: Bool {
        guard query.isEmpty else { return false }
        if case .view = stream { return false }
        return true
    }
}

@Observable @MainActor
final class StoryListModel {
    var search = ""
    var searchPresented = false
    var selection: String? {
        didSet {
            guard oldValue != selection, let filter, filter.readFilter != .all else { return }
            // Keep the open story and any swiped rows in place until navigation.
            let current = selection
            entries.removeAll { $0.id != current && !filter.readFilter.includes($0) }
            mutationVersion += 1
        }
    }
    var actionIssue: String?
    private(set) var entries: [Entry] = []
    private(set) var loading = true
    private(set) var replacing = true
    private(set) var issue: String?
    private(set) var updating: Set<String> = []
    private var continuation = ""
    private let localPageSize = 50
    private var localCursor: OfflineStore.ListCursor?
    private(set) var showingLocal = false
    private var filter: StoryFilter?
    private var loadID = UUID()
    private var mutationVersion = 0
    private var changesDuringLoad: [String: [ArticleOperation]] = [:]

    private var pendingReads: [String: (feed: String, read: Bool)] = [:]

    var selected: Entry? { entries.first { $0.id == selection }.map(displayed) }

    // Keep an in-flight read visible even when a page replaces the original row.
    func displayed(_ entry: Entry) -> Entry {
        guard let pending = pendingReads[entry.id] else { return entry }
        var result = entry
        result.read = pending.read
        return result
    }

    func sidebar(_ navigation: NavigationSnapshot?) -> NavigationSnapshot? {
        guard !pendingReads.isEmpty else { return navigation }
        var deltas: [String: Int] = [:]
        for change in pendingReads.values { deltas[change.feed, default: 0] += change.read ? -1 : 1 }
        return navigation?.adjustingCounts(unreadByFeed: deltas)
    }

    var hasMore: Bool { !continuation.isEmpty }
    var hasPrevious: Bool { selectedIndex.map { $0 > 0 } ?? false }
    var hasNext: Bool { selectedIndex.map { $0 + 1 < entries.count || hasMore } ?? false }

    private var selectedIndex: Int? { entries.firstIndex { $0.id == selection } }

    func isCurrent(_ value: StoryFilter) -> Bool { filter == value }

    func reloadCurrent(api: PaperAPI, offline: OfflineLibrary, onExpired: @MainActor () -> Void) async {
        guard let filter else { return }
        await load(api: api, offline: offline, filter: filter, replacing: true, onExpired: onExpired)
    }

    func dismissIssue() { issue = nil }

    func reset(to filter: StoryFilter, api: any OfflineTransport, offline: OfflineLibrary,
               onExpired: @MainActor () -> Void) async {
        self.filter = filter
        localCursor = nil
        entries = []
        continuation = ""
        showingLocal = false
        selection = nil
        await load(api: api, offline: offline, filter: filter, replacing: true,
                   debounce: !filter.query.isEmpty, onExpired: onExpired)
    }

    func load(
        api: any OfflineTransport, offline: OfflineLibrary, filter: StoryFilter, replacing: Bool, debounce: Bool = false,
        onExpired: @MainActor () -> Void
    ) async {
        guard self.filter == filter, replacing || (!loading && hasMore) else { return }
        if offline.canList(filter), entries.isEmpty || !offline.canRequestServer || (!replacing && showingLocal && !offline.isOnline) {
            let replaceLocal = replacing || !showingLocal
            await loadLocal(offline, filter: filter, replacing: replaceLocal)
            guard self.filter == filter, !Task.isCancelled else { return }
            if !offline.canRequestServer || (!replacing && !offline.isOnline) { return }
        }
        // The live first page starts its own pagination, after the cached preview.
        let replacing = replacing || showingLocal
        let id = UUID()
        loadID = id
        changesDuringLoad = [:]
        issue = nil
        self.replacing = replacing
        loading = true
        defer {
            if loadID == id {
                loading = false
                changesDuringLoad = [:]
            }
        }

        do {
            if debounce { try await Task.sleep(for: .milliseconds(250)) }
            guard offline.canRequestServer else { throw PaperError.unreachable }
            let page = try await api.entries(in: filter.stream, matching: filter.searchQuery,
                                             after: replacing ? "" : continuation, limit: nil,
                                             unread: filter.readFilter == .unread, reverse: false)
            let projected = await offline.projected(page.items)
            try Task.checkCancellation()
            guard loadID == id else { return }
            offline.reachedServer()
            var result: [Entry] = replacing ? [] : entries
            var known = Set(result.map(\.id))
            for var entry in projected where known.insert(entry.id).inserted {
                for operation in changesDuringLoad[entry.id, default: []] { entry.apply(operation) }
                if entry.id == selection || filter.readFilter.includes(entry) { result.append(entry) }
            }
            entries = Self.preservingSelection(selection, from: entries, in: result)
            localCursor = nil
            continuation = page.continuation
            showingLocal = false
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch PaperError.unreachable {
            if loadID == id {
                offline.disconnected()
                if offline.canList(filter), entries.isEmpty {
                    await loadLocal(offline, filter: filter, replacing: true)
                } else if !showingLocal {
                    issue = "Available when online."
                }
            }
        } catch {
            if loadID == id { issue = error.localizedDescription }
        }
    }

    // A replacement page may omit the open article even when it still matches the filter.
    static func preservingSelection(_ selection: String?, from previous: [Entry], in page: [Entry]) -> [Entry] {
        guard let selection, !page.contains(where: { $0.id == selection }),
              let index = previous.firstIndex(where: { $0.id == selection }) else { return page }
        var result = page
        result.insert(previous[index], at: min(index, page.count))
        return result
    }

    private func localPage(_ page: [Entry]) -> [Entry] {
        let rows = Array(page.prefix(localPageSize))
        localCursor = rows.last.map(OfflineStore.ListCursor.init)
        continuation = page.count > localPageSize ? "local" : ""
        return rows
    }

    func reloadLocal(_ offline: OfflineLibrary, filter: StoryFilter) async {
        guard self.filter == filter, !loading else { return }
        let id = loadID
        let mutationVersion = self.mutationVersion
        if showingLocal, filter.readFilter == .all, entries.count <= localPageSize, offline.canList(filter) {
            guard let page = try? await offline.entries(in: filter.stream, limit: localPageSize + 1),
                  loadID == id, self.mutationVersion == mutationVersion, !Task.isCancelled else { return }
            let refreshed = Self.preservingSelection(selection, from: entries, in: localPage(page))
            if refreshed != entries { entries = refreshed }
        } else {
            let changes = await offline.entryChanges(entries)
            guard !changes.isEmpty, loadID == id, self.mutationVersion == mutationVersion, !Task.isCancelled else { return }
            var refreshed = entries
            for change in changes { change.apply(to: &refreshed[change.index]) }
            entries = refreshed
        }
    }

    private func loadLocal(_ offline: OfflineLibrary, filter: StoryFilter, replacing: Bool) async {
        let id = UUID()
        loadID = id
        loading = true
        self.replacing = replacing
        issue = nil
        showingLocal = true
        changesDuringLoad = [:]
        defer {
            if loadID == id {
                loading = false
                changesDuringLoad = [:]
            }
        }
        do {
            let page = try await offline.entries(in: filter.stream, limit: localPageSize + 1,
                                                 after: replacing ? nil : localCursor, readFilter: filter.readFilter)
            guard loadID == id, !Task.isCancelled else { return }
            var rows = localPage(page)
            for index in rows.indices {
                for operation in changesDuringLoad[rows[index].id, default: []] { rows[index].apply(operation) }
            }
            if replacing {
                entries = Self.preservingSelection(selection, from: entries, in: rows)
            } else {
                var known = Set(entries.map(\.id))
                entries += rows.filter { known.insert($0.id).inserted }
            }
        } catch {
            if loadID == id { issue = error.localizedDescription }
        }
    }

    func move(
        by step: Int, api: PaperAPI, offline: OfflineLibrary, filter: StoryFilter, onExpired: @MainActor () -> Void
    ) async {
        guard let selection, let index = selectedIndex else { return }
        if step > 0, index + step == entries.count, hasMore {
            await load(api: api, offline: offline, filter: filter, replacing: false, onExpired: onExpired)
        }
        guard self.selection == selection, let index = selectedIndex, entries.indices.contains(index + step) else { return }
        self.selection = entries[index + step].id
    }

    func update(
        _ entry: Entry, operation: ArticleOperation, api: PaperAPI, offline: OfflineLibrary,
        onExpired: @MainActor () -> Void
    ) async -> Bool {
        await update(entry, operation: operation, onExpired: onExpired) {
            if offline.supported == true {
                try await offline.enqueue(entry, operation: operation)
            } else {
                try await api.update(entry.id, operation: operation)
            }
        }
    }

    func update(
        _ entry: Entry, operation: ArticleOperation, onExpired: @MainActor () -> Void,
        persist: @MainActor () async throws -> Void
    ) async -> Bool {
        let id = entry.id
        let wasSelected = selection == id
        guard updating.insert(id).inserted else { return false }
        if operation.isReadChange, entry.read != operation.value {
            pendingReads[id] = (entry.feedId, operation.value)
        }
        defer {
            pendingReads[id] = nil
            updating.remove(id)
        }
        do {
            try await persist()
            if let index = entries.firstIndex(where: { $0.id == id }) {
                entries[index].apply(operation)
                // A fast Next can win the race with the automatic read write.
                if wasSelected, selection != id, let filter, !filter.readFilter.includes(entries[index]) {
                    entries.remove(at: index)
                }
                mutationVersion += 1
            }
            if loading { changesDuringLoad[id, default: []].append(operation) }
            return true
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return false
        } catch {
            actionIssue = error.localizedDescription
        }
        return false
    }
}

extension Entry {
    var readSymbol: String { read ? "circle" : "circle.fill" }
    var readActionTitle: String { read ? "Mark unread" : "Mark read" }

    fileprivate mutating func apply(_ operation: ArticleOperation) {
        switch operation {
        case .read: read = true
        case .unread: read = false
        case .star: starred = true
        case .unstar: starred = false
        }
    }
}

// A List row gets its keyboard halo from the UIKit cell outside the SwiftUI
// link. Leave the cell focusable and let the row draw its own selection.
private struct StoryCellFocus: UIViewRepresentable {
    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        marker.disableHalo()
    }

    final class Marker: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            disableHalo()
        }

        func disableHalo() {
            var ancestor = superview
            while let view = ancestor {
                if view is UICollectionViewCell || view is UITableViewCell {
                    view.focusEffect = nil
                    return
                }
                ancestor = view.superview
            }
        }
    }
}

private struct StoryRow: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: Entry
    let icon: URL?
    let selected: Bool

    private var age: String {
        let minutes = Int(max(0, Date.now.timeIntervalSince(entry.date)) / 60)
        return switch minutes {
        case ..<60: "\(minutes)m"
        case ..<1_440: "\(minutes / 60)h"
        case ..<10_080: "\(minutes / 1_440)d"
        default: entry.date.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    private var accessibilitySummary: String {
        let age = entry.date.formatted(.relative(presentation: .numeric, unitsStyle: .wide))
        let state = entry.read ? "Read" : "Unread"
        let time = Duration.seconds(entry.readingMinutes * 60).formatted(.units(allowed: [.minutes], width: .wide))
        let summary = "\(entry.headline), \(entry.feedTitle), \(age), \(state), \(time) to read"
        return entry.starred ? "\(summary), Starred" : summary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) :
                AnyLayout(HStackLayout(spacing: 8))
            layout {
                HStack(spacing: 6) {
                    if !entry.read {
                        Image(systemName: "circle.fill")
                            .resizable()
                            .foregroundStyle(theme.accent)
                            .frame(width: 7, height: 7)
                    }
                    FeedMark(title: entry.feedTitle, url: entry.feedUrl, icon: icon)
                    Text(entry.feedTitle)
                        .font(.inter(11, .semibold, relativeTo: .caption))
                        .textCase(.uppercase)
                        .tracking(0.35)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Text(age)
                    .font(.inter(11, relativeTo: .caption))
            }
            .foregroundStyle(theme.muted)

            Text(entry.headline)
                .font(.inter(15, selected ? .semibold : (entry.read ? .regular : .bold), relativeTo: .headline))
                .foregroundStyle(selected ? theme.signal : (entry.read ? theme.muted : theme.ink))
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)

            if !entry.excerpt.isEmpty {
                Text(entry.excerpt)
                    .font(.inter(13, relativeTo: .subheadline))
                    .foregroundStyle(theme.muted)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            }

            HStack(spacing: 8) {
                Text("\(entry.readingMinutes) min")
                if entry.starred {
                    Image(systemName: "star.fill")
                }
            }
            .font(.inter(11, relativeTo: .caption))
            .foregroundStyle(theme.faint)
            .padding(.top, 3)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }
}
