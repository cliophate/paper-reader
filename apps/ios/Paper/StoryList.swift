import SwiftUI
import UIKit

struct StoryList: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var changingOrder = false
    @State private var listScroll = StoryScroll()
    @State private var completedSwipe = 0
    @Bindable var stories: StoryListModel
    @Binding var readFilter: ReadFilter

    let standaloneList: Bool
    let api: PaperAPI
    let offline: OfflineLibrary
    let filter: StoryFilter
    let navigation: NavigationSnapshot?
    let feedIcons: [String: URL]
    let openStream: (Stream) -> Void
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void

    private var title: String {
        filter.stream == .all ? readFilter.rawValue : navigation?.title(for: filter.stream) ?? "All"
    }
    private var unreadCount: Int? { stories.unreadCount(for: filter, navigation: navigation) }

    var body: some View {
        PerformanceTrace.measure("StoryList.body") {
            VStack(spacing: 0) {
                articleList
                StoryFilters(readFilter: $readFilter, stories: stories, api: api, offline: offline,
                             filter: filter, title: title, unreadCount: unreadCount,
                             onExpired: onExpired, onUpdate: onUpdate)
            }
            .onChange(of: stories.searchPresented) {
                if stories.searchPresented { listScroll.remember() }
                else { stories.search = "" }
            }
            .onChange(of: filter.readFilter) { listScroll.discard() }
            .onChange(of: canRestoreScroll) {
                if canRestoreScroll { listScroll.restore(hasMore: stories.hasMore) }
            }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) { moreMenu }
            }
        }
    }

    private var canRestoreScroll: Bool {
        !stories.searchPresented && filter.query.isEmpty && stories.isCurrent(filter) && !stories.loading
    }

    private var moreMenu: some View {
        Menu("List options", systemImage: "ellipsis") {
            Button("Refresh", systemImage: "arrow.clockwise") {
                Task { await load(replacing: true) }
            }
            .disabled(stories.loading)
            if let order = stories.order, filter.query.isEmpty, stories.confirmedPage {
                Picker("Sort", selection: Binding(get: { order }, set: { value in
                    Task { await setOrder(value) }
                })) {
                    Text("Newest first").tag("newest")
                    Text("Oldest first").tag("oldest")
                }
                .pickerStyle(.inline)
                .disabled(changingOrder || stories.loading || !offline.isOnline)
            }
            Toggle("Show read articles only", isOn: Binding(
                get: { readFilter == .read }, set: { readFilter = $0 ? .read : .all }
            ))
        }
        .accessibilityIdentifier("story-more")
    }

    private func setOrder(_ order: String) async {
        guard stories.isCurrent(filter), !changingOrder, stories.order != order else { return }
        changingOrder = true
        defer { changingOrder = false }
        do {
            try await api.setOrder(order, for: filter.requestStream)
            if stories.isCurrent(filter) { await load(replacing: true) }
        } catch PaperError.expiredSignIn {
            onExpired()
        } catch {
            stories.actionIssue = error.localizedDescription
        }
    }

    private var articleList: some View {
        PerformanceTrace.measure("StoryList.list") {
            let threshold = stories.entries.suffix(11).first?.id
            return List(selection: $stories.selection) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(title)
                        .font(.literata(26).weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    if readFilter == .read {
                        Text("Read articles")
                            .font(.inter(13, relativeTo: .footnote))
                            .foregroundStyle(theme.muted)
                    } else if filter.query.isEmpty, readFilter != .starred, let unreadCount {
                        Text("\(unreadCount.formatted()) unread")
                            .font(.inter(13, relativeTo: .footnote))
                            .foregroundStyle(theme.muted)
                    }
                }
                .listRowBackground(theme.panel)
                .listRowSeparator(.hidden)
                ForEach(stories.entries) { row in
                    let entry = stories.displayed(row)
                    storyLink(entry, icon: feedIcons[entry.feedId])
                        .onAppear {
                            if row.id == threshold { loadNextPage() }
                        }
                }

                if stories.hasMore {
                    Group {
                        if let issue = stories.issue, !stories.replacing {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(issue).foregroundStyle(theme.signal)
                                Button("Retry") { Task { await load(replacing: false) } }
                            }
                        } else {
                            // Also advance short pages, including pages hidden by queued reads.
                            ProgressView("Loading more articles")
                                .id(stories.continuation)
                                .onAppear { loadNextPage() }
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
                if stories.hasNoMatches && !stories.hasMore {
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
                    } else if !filter.query.isEmpty {
                        ContentUnavailableView.search(text: filter.query)
                    } else if stories.caughtUp(in: filter, online: offline.isOnline) {
                        ContentUnavailableView {
                            Label("All caught up", systemImage: "checkmark.circle")
                        } actions: {
                            VStack(spacing: 12) {
                                if let navigation, let next = navigation.nextUnread(after: filter.stream) {
                                    Button("Next: \(navigation.title(for: next))") { openStream(next) }
                                }
                                Button("Show all") { readFilter = .all }
                            }
                            .buttonStyle(.bordered)
                        }
                    } else {
                        ContentUnavailableView("No articles", systemImage: "tray")
                    }
                }
            }
            .listStyle(.plain)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                if canRestoreScroll { listScroll.restore(hasMore: stories.hasMore) }
            }
            .scrollContentBackground(.hidden)
            .background(theme.panel.ignoresSafeArea())
            .scrollEdgeEffectStyle(.hard, for: .all)
            .font(.inter(14))
            .sensoryFeedback(.impact(weight: .light), trigger: completedSwipe)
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
    }

    private func storyLink(_ entry: Entry, icon: URL?) -> some View {
        let selected = stories.selection == entry.id
        let display = StoryRowDisplay(entry: entry, dates: stories.rowDates(for: entry), icon: icon, selected: selected)
        let row = StoryRow(display: display)
            .equatable()
            .padding(.leading, 10)
            .padding(.trailing, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 85)
            .background(StoryCellFocus(scroll: listScroll))
        return Group {
            if standaloneList {
                Button { stories.selection = entry.id } label: { row }
                    .buttonStyle(.plain)
                    .contentShape(Rectangle())
            } else {
                NavigationLink(value: entry.id) { row }
            }
        }
        .focusEffectDisabled()
        .listRowInsets(.init())
        .listRowSeparatorTint(theme.line)
        .listRowBackground(rowBackground(selected: selected))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            readButton(entry, swipe: true).tint(PaperTheme.readAction)
        }
        .swipeActions(allowsFullSwipe: true) {
            starButton(entry, swipe: true).tint(theme.accent).foregroundStyle(theme.accentInk)
        }
        .contextMenu {
            readButton(entry)
            starButton(entry)
            Section {
                Button("Mark above as read", systemImage: "arrow.up.to.line") {
                    Task { await markRelative(entry, .above) }
                }
                Button("Mark below as read", systemImage: "arrow.down.to.line") {
                    Task { await markRelative(entry, .below) }
                }
            }
            .disabled(!offline.isOnline || offline.pendingCount > 0 || stories.markingRead ||
                      !stories.confirmedPage || filter.readFilter == .read || entry.id == stories.pinnedID)
            if let url = entry.originalURL {
                Section {
                    Button("Copy link", systemImage: "link") { UIPasteboard.general.url = url }
                    ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                    Button("Open in Safari", systemImage: "safari") { openURL(url) }
                }
            }
        }
        .accessibilityActions {
            readButton(entry)
            starButton(entry)
        }
    }

    private func readButton(_ entry: Entry, swipe: Bool = false) -> some View {
        Button(entry.readActionTitle, systemImage: entry.readSymbol) {
            Task { await update(entry, operation: entry.read ? .unread : .read, swipe: swipe) }
        }
        .disabled(stories.updating.contains(entry.id))
    }

    private func starButton(_ entry: Entry, swipe: Bool = false) -> some View {
        Button(entry.starred ? "Unstar" : "Star", systemImage: entry.starred ? "star.slash" : "star") {
            Task { await update(entry, operation: entry.starred ? .unstar : .star, swipe: swipe) }
        }
        .disabled(stories.updating.contains(entry.id))
    }

    private func markRelative(_ entry: Entry, _ direction: PaperAPI.RelativeDirection) async {
        guard stories.isCurrent(filter), !stories.markingRead, offline.isOnline, offline.pendingCount == 0 else { return }
        stories.markingRead = true
        defer { stories.markingRead = false }
        do {
            let matches = stories.entries.filter { $0.id != stories.pinnedID }
            let request = try PaperAPI.RelativeRead(filter: filter, order: stories.order, entries: matches,
                                                    anchorId: entry.id, direction: direction)
            let receipt = try await api.markRelativeRead(request)
            if stories.isCurrent(filter) {
                guard let ids = receipt.ids else { throw PaperError.invalidResponse }
                stories.applyRead(true, to: ids)
                stories.showReceipt(receipt, in: filter)
            }
            if receipt.count > 0 { await onUpdate() }
        } catch PaperError.expiredSignIn {
            onExpired()
        } catch {
            stories.actionIssue = error.localizedDescription
        }
    }

    private func rowBackground(selected: Bool) -> some View {
        (selected ? theme.selected : theme.panel)
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(theme.accent).frame(width: 3) }
            }
    }

    private func loadNextPage() {
        guard stories.hasMore, !stories.loading, stories.issue == nil else { return }
        Task { await load(replacing: false) }
    }

    private func load(replacing: Bool) async {
        if replacing {
            await stories.reloadCurrent(api: api, offline: offline, onExpired: onExpired)
            await onUpdate()
        } else {
            await stories.load(api: api, offline: offline, filter: filter, replacing: false, onExpired: onExpired)
        }
    }

    private func update(_ entry: Entry, operation: ArticleOperation, swipe: Bool) async {
        guard await stories.update(entry, operation: operation, api: api, offline: offline, onExpired: onExpired)
        else { return }
        if swipe { completedSwipe += 1 }
        if offline.supported != true { await onUpdate() }
    }
}

enum ReadFilter: String, CaseIterable {
    case unread = "Unread", starred = "Starred", all = "All", read = "Read"

    func includes(_ entry: Entry) -> Bool {
        switch self {
        case .unread: !entry.read
        case .starred: entry.starred
        case .all: true
        case .read: entry.read
        }
    }
}

struct StoryFilter: Hashable {
    let stream: Stream
    let query: String
    var readFilter: ReadFilter

    init(stream: Stream, query: String, readFilter: ReadFilter = .all) {
        self.stream = stream == .starred ? .all : stream
        self.readFilter = stream == .starred ? .starred : readFilter
        self.query = query
    }

    // The global Starred endpoint also includes stars from inactive feeds.
    var requestStream: Stream {
        stream == .all && readFilter == .starred ? .starred : stream
    }

    var searchQuery: String {
        switch readFilter {
        case .read: query.isEmpty ? "is:read" : "is:read (\(query))"
        case .starred where stream != .all: query.isEmpty ? "is:starred" : "is:starred (\(query))"
        default: query
        }
    }

    var requiresPreview: Bool {
        switch stream {
        case .view, .label: true
        default: !searchQuery.isEmpty || readFilter == .starred
        }
    }

    var supportsOffline: Bool {
        guard query.isEmpty else { return false }
        if case .view = stream { return false }
        return true
    }
}

@Observable @MainActor
final class StoryListModel {
    init(article: Entry? = nil) {
        if let article {
            entries = [article]
            selection = article.id
            loading = false
            replacing = false
            rebuildIndex()
        }
    }

    var search = ""
    var searchPresented = false
    var selection: String? {
        didSet {
            guard oldValue != selection else { return }
            if let pinnedID {
                entries.removeAll { $0.id == pinnedID }
                self.pinnedID = nil
                mutationVersion += 1
            }
            guard let state = filter?.readFilter, state == .read || state == .starred else { return }
            let current = selection
            entries.removeAll { $0.id != current && !state.includes($0) }
            mutationVersion += 1
        }
    }
    var actionIssue: String?
    var receipt: PaperAPI.ReadReceipt?
    private var receiptFilter: StoryFilter?
    var markingRead = false
    private(set) var order: String?
    private var backgroundedAt: Date?
    struct RowDates: Equatable, Sendable {
        let timestamp: Int64
        let readingMinutes: Int
        let age: String
        let relativeAge: String
        let readingMinutesLabel: String
    }

    private(set) var confirmedPage = false
    private(set) var entries: [Entry] = [] {
        didSet { rebuildIndex() }
    }
    @ObservationIgnored private var indexByID: [String: Int] = [:]
    @ObservationIgnored private var rowDatesByID: [String: RowDates] = [:]
    private(set) var pinnedID: String?
    var hasNoMatches: Bool { entries.isEmpty || (entries.count == 1 && entries.first?.id == pinnedID) }
    private(set) var loading = true
    private(set) var replacing = true
    private(set) var issue: String?
    private(set) var updating: Set<String> = []
    private(set) var continuation = ""
    private let localPageSize = 50
    private var localCursor: OfflineStore.ListCursor?
    private(set) var showingLocal = false
    private var filter: StoryFilter?
    private var loadID = UUID()
    private var mutationVersion = 0
    private var changesDuringLoad: [String: [ArticleOperation]] = [:]

    private var pendingReads: [String: (feed: String, labels: [Int], read: Bool)] = [:]

    var selected: Entry? { selectedIndex.map { displayed(entries[$0]) } }

    func rowDates(for entry: Entry) -> RowDates {
        if let cached = rowDatesByID[entry.id],
           cached.timestamp == entry.timestamp, cached.readingMinutes == entry.readingMinutes {
            return cached
        }
        let formatted = StoryRowFormatters.dates(for: entry, now: .now)
        rowDatesByID[entry.id] = formatted
        return formatted
    }

    private func rebuildIndex() {
        indexByID.removeAll(keepingCapacity: true)
        indexByID.reserveCapacity(entries.count)
        let now = Date.now
        for (index, entry) in entries.enumerated() {
            indexByID[entry.id] = index
            if let existing = rowDatesByID[entry.id],
               existing.timestamp == entry.timestamp, existing.readingMinutes == entry.readingMinutes {
                continue
            }
            rowDatesByID[entry.id] = StoryRowFormatters.dates(for: entry, now: now)
        }
        if rowDatesByID.count > entries.count + 64 {
            rowDatesByID = rowDatesByID.filter { indexByID[$0.key] != nil }
        }
    }

    // Keep an in-flight read visible even when a page replaces the original row.
    func displayed(_ entry: Entry) -> Entry {
        guard let pending = pendingReads[entry.id] else { return entry }
        var result = entry
        result.read = pending.read
        return result
    }

    func sidebar(_ navigation: NavigationSnapshot?) -> NavigationSnapshot? {
        guard !pendingReads.isEmpty else { return navigation }
        var deltas = UnreadDeltas()
        for change in pendingReads.values {
            deltas.add(change.read ? -1 : 1, feed: change.feed, labels: change.labels)
        }
        return navigation?.adjustingCounts(unreadByFeed: deltas.feeds, unreadByLabel: deltas.labels)
    }

    func didEnterBackground(at date: Date = .now) { backgroundedAt = date }

    func shouldResetOnReturn(at date: Date = .now) -> Bool {
        defer { backgroundedAt = nil }
        guard let backgroundedAt else { return false }
        return date.timeIntervalSince(backgroundedAt) > 600
    }

    func unreadCount(for filter: StoryFilter, navigation: NavigationSnapshot?) -> Int? {
        if filter.readFilter != .starred, filter.query.isEmpty,
           let count = navigation?.unreadCount(in: filter.stream) { return count }
        // Starred totals include read articles. Searches and saved views have no navigation count.
        guard isCurrent(filter), confirmedPage, !hasMore, filter.readFilter != .read else { return nil }
        return entries.count { $0.id != pinnedID && !displayed($0).read }
    }

    func caughtUp(in filter: StoryFilter, online: Bool) -> Bool {
        isCurrent(filter) && filter.readFilter == .unread && filter.query.isEmpty &&
            online && confirmedPage && !showingLocal && !loading && issue == nil && hasNoMatches && !hasMore
    }

    func applyRead(_ read: Bool, to ids: [String]) {
        let changed = Set(ids)
        guard !changed.isEmpty else { return }
        var rows = entries
        for index in rows.indices where changed.contains(rows[index].id) { rows[index].read = read }
        entries = rows
        mutationVersion += 1
        if loading {
            for id in changed { changesDuringLoad[id, default: []].append(read ? .read : .unread) }
        }
    }

    var hasMore: Bool { !continuation.isEmpty }
    var hasPrevious: Bool { selectedIndex.map { $0 > 0 } ?? false }
    var hasNext: Bool { selectedIndex.map { $0 + 1 < entries.count || hasMore } ?? false }

    func neighbor(_ distance: Int) -> Entry? {
        guard let index = selectedIndex, entries.indices.contains(index + distance) else { return nil }
        return entries[index + distance]
    }

    private var selectedIndex: Int? { selection.flatMap { indexByID[$0] } }

    func isCurrent(_ value: StoryFilter) -> Bool { filter == value }

    func showReceipt(_ receipt: PaperAPI.ReadReceipt, in filter: StoryFilter) {
        receiptFilter = filter
        self.receipt = receipt
    }

    func reloadCurrent(api: any OfflineTransport, offline: OfflineLibrary, onExpired: @MainActor () -> Void) async {
        guard let filter else { return }
        entries = entries.filter { $0.id == selection || filter.readFilter.includes(displayed($0)) }
        confirmedPage = false
        await load(api: api, offline: offline, filter: filter, replacing: true, onExpired: onExpired)
    }

    func dismissIssue() { issue = nil }

    func reset(to filter: StoryFilter, api: any OfflineTransport, offline: OfflineLibrary,
               onExpired: @MainActor () -> Void) async {
        await PerformanceTrace.measureAsync("StoryListModel.reset") {
            if isCurrent(filter) {
                await reloadCurrent(api: api, offline: offline, onExpired: onExpired)
                return
            }
            if receiptFilter != filter { receipt = nil }
            if self.filter?.stream != filter.stream { selection = nil }
            // Keep the raw row mounted while the new filter loads. displayed(_:) still
            // projects any pending read and can roll it back if the write fails.
            entries = entries.filter { $0.id == selection }
            pinnedID = entries.first?.id
            self.filter = filter
            confirmedPage = false
            order = nil
            localCursor = nil
            continuation = ""
            showingLocal = false
            await load(api: api, offline: offline, filter: filter, replacing: true,
                       debounce: !filter.query.isEmpty, onExpired: onExpired)
        }
    }

    func load(
        api: any OfflineTransport, offline: OfflineLibrary, filter: StoryFilter, replacing: Bool, debounce: Bool = false,
        onExpired: @MainActor () -> Void
    ) async {
        guard self.filter == filter, replacing || (!loading && hasMore) else { return }
        let preview = replacing && hasNoMatches
        if offline.canList(filter), preview || !offline.canRequestServer || (!replacing && showingLocal && !offline.isOnline) {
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
            let cursor = replacing ? "" : continuation
            let page = try await api.entries(in: filter.requestStream, matching: filter.searchQuery,
                                             after: cursor, limit: nil,
                                             unread: filter.readFilter == .unread, reverse: false)
            let projected = await offline.projected(page.items)
            try Task.checkCancellation()
            guard loadID == id else { return }
            try PerformanceTrace.measure("StoryListModel.applyPage") {
                offline.reachedServer()
                var result: [Entry] = replacing ? [] : entries
                var known = Set(result.map(\.id))
                for var entry in projected {
                    for operation in changesDuringLoad[entry.id, default: []] { entry.apply(operation) }
                    let matches = filter.readFilter.includes(entry)
                    if entry.id == pinnedID && matches { pinnedID = nil }
                    if (entry.id == selection || matches), known.insert(entry.id).inserted { result.append(entry) }
                }
                guard cursor.isEmpty || cursor != page.continuation else { throw PaperError.invalidResponse }
                entries = replacing ? retainingOpenRows(in: result, filter: filter) : result
                localCursor = nil
                continuation = page.continuation
                if replacing { order = page.order }
                confirmedPage = true
                showingLocal = false
            }
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch PaperError.unreachable {
            if loadID == id {
                offline.disconnected()
                if offline.canList(filter), hasNoMatches {
                    await loadLocal(offline, filter: filter, replacing: true)
                } else if !showingLocal {
                    issue = "Available when online."
                }
            }
        } catch {
            if loadID == id { issue = error.localizedDescription }
        }
    }

    // A live page can replace a cached preview after a read, or arrive during a write.
    // Keep only rows the user could already see. Old projected edits stay filtered out.
    private func retainingOpenRows(in page: [Entry], filter: StoryFilter) -> [Entry] {
        guard filter.readFilter == .unread else {
            return Self.preservingSelection(selection, from: entries, in: page)
        }
        let visible = Set(page.map(\.id))
        var result = page
        for (index, row) in entries.enumerated() where !visible.contains(row.id) &&
            (displayed(row).read || row.id == selection) {
            result.insert(row, at: min(index, result.endIndex))
        }
        return result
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
        // A new cursor gives the visible pagination row a fresh onAppear.
        if page.count > localPageSize, let localCursor {
            continuation = "local:\(localCursor.id)"
        } else {
            continuation = ""
        }
        return rows
    }

    func reloadLocal(_ offline: OfflineLibrary, filter: StoryFilter) async {
        guard self.filter == filter, !loading else { return }
        let id = loadID
        let mutationVersion = self.mutationVersion
        if showingLocal, filter.readFilter == .all, entries.count <= localPageSize, offline.canList(filter) {
            guard let page = try? await offline.entries(in: filter.requestStream, limit: localPageSize + 1),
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
        confirmedPage = false
        changesDuringLoad = [:]
        defer {
            if loadID == id {
                loading = false
                changesDuringLoad = [:]
            }
        }
        do {
            let page = try await offline.entries(in: filter.requestStream, limit: localPageSize + 1,
                                                 after: replacing ? nil : localCursor, readFilter: filter.readFilter)
            guard loadID == id, !Task.isCancelled else { return }
            var rows = localPage(page)
            for index in rows.indices {
                for operation in changesDuringLoad[rows[index].id, default: []] { rows[index].apply(operation) }
            }
            if let pinnedID, rows.contains(where: { $0.id == pinnedID && filter.readFilter.includes($0) }) {
                self.pinnedID = nil
            }
            if replacing {
                entries = retainingOpenRows(in: rows, filter: filter)
            } else {
                var known = Set(entries.map(\.id))
                entries += rows.filter { known.insert($0.id).inserted }
            }
        } catch {
            if loadID == id { issue = error.localizedDescription }
        }
    }

    func move(
        by step: Int, api: any OfflineTransport, offline: OfflineLibrary, filter: StoryFilter, onExpired: @MainActor () -> Void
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
            pendingReads[id] = (entry.feedId, entry.labels?.compactMap(\.id) ?? [], operation.value)
        }
        defer {
            pendingReads[id] = nil
            updating.remove(id)
        }
        do {
            try await persist()
            if let index = indexByID[id] {
                entries[index].apply(operation)
                // A fast Next can win the race with the automatic read write.
                if selection != id, let state = filter?.readFilter,
                   (state == .read && wasSelected || state == .starred), !state.includes(entries[index]) {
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

// A typed query replaces the rows even though the same List stays mounted.
// Restore the offset as the original pages return, including after pagination.
@MainActor
private final class StoryScroll {
    weak var view: UIScrollView?
    private var offset: CGFloat?

    func remember() {
        guard let view else { return }
        offset = view.contentOffset.y + view.adjustedContentInset.top
    }

    func discard() { offset = nil }

    func restore(hasMore: Bool) {
        guard let offset, let view, view.contentSize.height > 0 else { return }
        let top = view.adjustedContentInset.top
        let end = max(-top, view.contentSize.height - view.bounds.height + view.adjustedContentInset.bottom)
        let target = max(-top, offset - top)
        if target <= end || !hasMore { discard() }
        view.setContentOffset(CGPoint(x: view.contentOffset.x, y: min(target, end)), animated: false)
    }
}

// A List row gets its keyboard halo from the UIKit cell outside the SwiftUI
// link. Leave the cell focusable and let the row draw its own selection.
private struct StoryCellFocus: UIViewRepresentable {
    let scroll: StoryScroll

    func makeUIView(context: Context) -> Marker {
        let marker = Marker()
        marker.isUserInteractionEnabled = false
        marker.scroll = scroll
        return marker
    }

    func updateUIView(_ marker: Marker, context: Context) {
        if marker.scroll !== scroll {
            marker.scroll = scroll
            marker.configureIfNeeded(force: true)
        } else {
            marker.configureIfNeeded(force: false)
        }
    }

    final class Marker: UIView {
        weak var scroll: StoryScroll?
        private weak var configuredCell: UIView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { configureIfNeeded(force: false) }
        }

        func configureIfNeeded(force: Bool) {
            if !force, let cell = configuredCell, cell.window != nil, scroll?.view != nil {
                return
            }
            var ancestor = superview
            while let view = ancestor {
                if view is UICollectionViewCell || view is UITableViewCell {
                    view.focusEffect = nil
                    configuredCell = view
                } else if view is UICollectionView || view is UITableView {
                    scroll?.view = view as? UIScrollView
                    return
                }
                ancestor = view.superview
            }
        }
    }
}

@MainActor
private enum StoryRowFormatters {
    private static let monthDay: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("MMMd")
        return formatter
    }()

    private static let relative: RelativeDateTimeFormatter = {
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = .full
        formatter.dateTimeStyle = .numeric
        return formatter
    }()

    private static let minutes: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.minute]
        formatter.unitsStyle = .full
        return formatter
    }()

    private static var minuteStrings: [Int: String] = [:]

    static func shortDate(_ date: Date) -> String {
        monthDay.string(from: date)
    }

    static func relativeDate(_ date: Date, now: Date) -> String {
        relative.localizedString(for: date, relativeTo: now)
    }

    static func readingMinutes(_ value: Int) -> String {
        if let cached = minuteStrings[value] { return cached }
        let formatted = minutes.string(from: TimeInterval(value * 60)) ?? "\(value) minutes"
        if minuteStrings.count < 256 { minuteStrings[value] = formatted }
        return formatted
    }

    static func dates(for entry: Entry, now: Date) -> StoryListModel.RowDates {
        let minutes = Int(max(0, now.timeIntervalSince(entry.date)) / 60)
        let age = switch minutes {
        case ..<60: "\(minutes)m"
        case ..<1_440: "\(minutes / 60)h"
        case ..<10_080: "\(minutes / 1_440)d"
        default: shortDate(entry.date)
        }
        return StoryListModel.RowDates(
            timestamp: entry.timestamp,
            readingMinutes: entry.readingMinutes,
            age: age,
            relativeAge: relativeDate(entry.date, now: now),
            readingMinutesLabel: readingMinutes(entry.readingMinutes)
        )
    }
}

private struct StoryRowDisplay: Equatable, Sendable {
    let id: String
    let headline: String
    let feedTitle: String
    let feedUrl: String
    let excerpt: String
    let read: Bool
    let starred: Bool
    let age: String
    let readingMinutes: Int
    let accessibilitySummary: String
    let icon: URL?
    let selected: Bool

    init(entry: Entry, dates: StoryListModel.RowDates, icon: URL?, selected: Bool) {
        id = entry.id
        headline = entry.headline
        feedTitle = entry.feedTitle
        feedUrl = entry.feedUrl
        excerpt = entry.excerpt
        read = entry.read
        starred = entry.starred
        age = dates.age
        readingMinutes = entry.readingMinutes
        let state = entry.read ? "Read" : "Unread"
        let summary = "\(entry.headline), \(entry.feedTitle), \(dates.relativeAge), \(state), \(dates.readingMinutesLabel) to read"
        accessibilitySummary = entry.starred ? "\(summary), Starred" : summary
        self.icon = icon
        self.selected = selected
    }
}

private struct StoryRow: View, Equatable {
    @Environment(\.paperTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let display: StoryRowDisplay

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.display == rhs.display
    }

    var body: some View {
        PerformanceTrace.measure("StoryRow.body") {
            HStack(alignment: .top, spacing: 8) {
                Circle()
                    .fill(theme.ink.opacity(display.read ? 0 : 0.55))
                    .frame(width: 6, height: 6)
                    .padding(.top, 6)

                VStack(alignment: .leading, spacing: 2) {
                    metadata
                    Text(display.headline)
                        .font(.inter(15, display.read ? .regular : .semibold, relativeTo: .headline))
                        .foregroundStyle(display.read && !display.selected ? theme.muted : theme.ink)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 2)

                    if !display.excerpt.isEmpty {
                        Text(display.excerpt)
                            .font(.inter(13, relativeTo: .subheadline))
                            .foregroundStyle(theme.muted)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: display.read)
            .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: display.starred)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(display.accessibilitySummary)
        }
    }

    private var metadata: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) :
            AnyLayout(HStackLayout(spacing: 6))
        return layout {
            HStack(spacing: 5) {
                FeedMark(title: display.feedTitle, url: display.feedUrl, icon: display.icon, maximumSize: 16)
                Text(display.feedTitle)
                    .font(.inter(11, .semibold, relativeTo: .caption))
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            }
            if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
            HStack(spacing: 7) {
                Text(display.age)
                Text("\(display.readingMinutes) min")
                if display.starred { Image(systemName: "star.fill") }
            }
            .font(.inter(11, relativeTo: .caption))
            .layoutPriority(1)
        }
        .foregroundStyle(theme.muted)
    }
}
