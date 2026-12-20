import SwiftUI
import UIKit

struct StoryList: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.timeZone) private var timeZone
    @AppStorage("storyThumbnails") private var showThumbnails = false
    @State private var titleVisible = true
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
    private var caughtUp: Bool { stories.caughtUp(in: filter, online: offline.isOnline) }
    private var unreadCount: Int? { caughtUp ? 0 : stories.unreadCount(for: filter, navigation: navigation) }

    var body: some View {
        PerformanceTrace.measure("StoryList.body") {
            VStack(spacing: 0) {
                GeometryReader { column in
                    articleList(wideColumn: column.size.width > 480)
                }
                StoryFilters(readFilter: $readFilter, stories: stories, api: api, offline: offline,
                             filter: filter, title: title, unreadCount: unreadCount, navigation: navigation,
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
            .task(id: timeZone) {
                while !Task.isCancelled {
                    let now = Date.now
                    stories.refreshDates(now: now, timeZone: timeZone)
                    let delay = 60 - now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
                    do { try await Task.sleep(for: .seconds(delay)) } catch { return }
                }
            }
            .navigationTitle(stories.searchPresented || titleVisible ? "" : title)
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
            Toggle("Show thumbnails", isOn: $showThumbnails)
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
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { stories.actionIssue = error.localizedDescription }
        }
    }

    private var subtitle: Text? {
        if filter.query.isEmpty {
            if readFilter == .unread, let unreadCount { return Text("\(unreadCount) unread") }
            if readFilter == .starred, filter.stream == .all, let navigation {
                return Text("\(navigation.starred) starred")
            }
        }
        guard stories.isCurrent(filter), stories.confirmedPage || stories.showingLocal else { return nil }
        let count = stories.entries.count - (stories.pinnedID == nil ? 0 : 1)
        let suffix = stories.hasMore ? "+" : ""
        switch readFilter {
        case .unread: return Text("\(count)\(suffix) unread")
        case .starred: return Text("\(count)\(suffix) starred")
        case .read: return Text("\(count)\(suffix) read")
        case .all: return count == 1 && !stories.hasMore ? Text("1 article") : Text("\(count)\(suffix) articles")
        }
    }

    private var caughtUpRow: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 20))
                .foregroundStyle(theme.muted)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("All caught up")
                    .font(.inter(16, .semibold))
                    .accessibilityAddTraits(.isHeader)
                if let navigation, let next = navigation.nextUnread(after: filter.stream),
                   let count = navigation.unreadCount(in: next) {
                    Text("Keep reading in another source.")
                        .foregroundStyle(theme.muted)
                    Button("Next: \(navigation.title(for: next)), \(count) unread") { openStream(next) }
                } else {
                    Text("Revisit articles you've read.")
                        .foregroundStyle(theme.muted)
                    Button("Show all") { readFilter = .all }
                }
            }
        }
        .font(.inter(13, relativeTo: .footnote))
        .foregroundStyle(theme.ink)
        .buttonStyle(.borderless)
        .tint(theme.signal)
        .padding(.vertical, 16)
        .listRowInsets(.init(top: 0, leading: 24, bottom: 0, trailing: 14))
        .listRowBackground(theme.panel)
        .listRowSeparator(.hidden)
    }

    private func articleList(wideColumn: Bool) -> some View {
        PerformanceTrace.measure("StoryList.list") {
            let complete = caughtUp
            let threshold = stories.entries.suffix(11).first?.id
            let nextPage = stories.nextPage
            return List(selection: $stories.selection) {
                StoryListHeader(title: title, subtitle: subtitle, visible: $titleVisible)
                ForEach(stories.days) { day in
                    let rows = ForEach(day.rows) { row in
                        let entry = stories.displayed(row)
                        storyLink(entry, icon: feedIcons[entry.feedId], wideColumn: wideColumn)
                            .onAppear {
                                Diagnostics.listVisible()
                                if row.id == threshold { loadNextPage(nextPage) }
                            }
                    }
                    Section {
                        rows
                    } header: {
                        if let heading = day.heading {
                            Text(heading)
                                .font(.inter(13, .semibold, relativeTo: .footnote))
                                .foregroundStyle(theme.ink)
                                .textCase(nil)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 14)
                                .padding(.bottom, 6)
                                .padding(.leading, 24)
                                .background(theme.panel)
                                .accessibilityAddTraits(.isHeader)
                                .listRowInsets(.init())
                        }
                    }
                    .listSectionSeparator(.hidden)
                }
                if complete { caughtUpRow }

                if stories.hasMore {
                    Group {
                        if let issue = stories.issue, !stories.replacing {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(issue).foregroundStyle(theme.signal)
                                Button("Retry") { Task { await load(replacing: false) } }
                            }
                        } else {
                            // The footer can appear while a replacement is still loading.
                            ProgressView("Loading more articles")
                                .onChange(of: nextPage, initial: true) { _, page in loadNextPage(page) }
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
            .onChange(of: stories.loading) { if !stories.loading && stories.entries.isEmpty { Diagnostics.listVisible() } }
            .overlay {
                if stories.hasNoMatches && !stories.hasMore && !complete {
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
                    } else {
                        ContentUnavailableView("No articles", systemImage: "tray")
                    }
                }
            }
            .listStyle(.plain)
            .listSectionSpacing(0)
            .environment(\.defaultMinListHeaderHeight, 0)
            .sensoryFeedback(.success, trigger: complete) { _, finished in finished }
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentSize.height } action: { _, _ in
                if canRestoreScroll { listScroll.restore(hasMore: stories.hasMore) }
            }
            .scrollContentBackground(.hidden)
            .background(theme.panel.ignoresSafeArea())
            .scrollEdgeEffectHidden()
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

    private func storyLink(_ entry: Entry, icon: URL?, wideColumn: Bool) -> some View {
        let selected = stories.selection == entry.id
        let display = StoryRowDisplay(entry: entry, dates: stories.rowDates(for: entry), icon: icon,
                                      selected: selected, showThumbnails: showThumbnails)
        let row = StoryRow(display: display, wideColumn: wideColumn)
            .equatable()
            .padding(.leading, 24)
            .padding(.trailing, standaloneList ? 24 : 14)
            .padding(.vertical, 9)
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
        .listRowBackground(PaperRowBackground(selected: selected))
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
                        .simultaneousGesture(TapGesture().onEnded { Diagnostics.record(.shareUsed) })
                    Button("Open in Safari", systemImage: "safari") { Diagnostics.record(.openedInSafari); openURL(url) }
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
        .disabled(stories.markingAll || stories.updating.contains(entry.id))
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
            Diagnostics.record(direction == .above ? .markAboveRead : .markBelowRead)
            if stories.isCurrent(filter) {
                guard let ids = receipt.ids else { throw PaperError.invalidResponse }
                stories.applyRead(true, to: ids)
                stories.showReceipt(receipt, in: filter)
            }
            if receipt.count > 0 { await onUpdate() }
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { stories.actionIssue = error.localizedDescription }
        }
    }

    private func loadNextPage(_ page: StoryListModel.NextPage?) {
        guard let page else { return }
        Task { await stories.loadNextPage(page, api: api, offline: offline, filter: filter, onExpired: onExpired) }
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
        Diagnostics.changed(operation)
        if swipe { completedSwipe += 1 }
        if offline.supported != true { await onUpdate() }
    }
}

struct StoryListHeader: View {
    @Environment(\.paperTheme) private var theme
    let title: String
    let subtitle: Text?
    @Binding var visible: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.inter(26, .semibold, relativeTo: .largeTitle))
                .tracking(-0.4)
                .foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("story-list-title")
                .onScrollVisibilityChange(threshold: 0.2) { visible = $0 }
            if let subtitle {
                subtitle
                    .font(.inter(13, relativeTo: .footnote))
                    .foregroundStyle(theme.muted)
            }
        }
        .listRowInsets(.init(top: 6, leading: 24, bottom: 6, trailing: 14))
        .listRowBackground(theme.panel)
        .listRowSeparator(.hidden)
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
            Diagnostics.select(selection)
            let state = filter?.readFilter
            let pruneFilter = state == .read || state == .starred
            let oldPinned = pinnedID
            if oldPinned != nil { self.pinnedID = nil }
            guard oldPinned != nil || pruneFilter else { return }
            let current = selection
            let filtered = entries.filter { entry in
                if let oldPinned, entry.id == oldPinned { return false }
                if pruneFilter, let state, entry.id != current, !state.includes(entry) { return false }
                return true
            }
            if filtered.count != entries.count {
                entries = filtered
                mutationVersion += 1
            }
        }
    }
    var actionIssue: String?
    var receipt: PaperAPI.ReadReceipt?
    @ObservationIgnored private var receiptFilter: StoryFilter?
    var markingRead = false
    private var bulkRead: BulkRead?
    private var refreshingCounts: (id: UUID, before: NavigationSnapshot, after: NavigationSnapshot)?
    var markingAll: Bool { bulkRead.map { isCurrent($0.filter) } ?? false }

    func finishCountRefresh(_ id: UUID) {
        if refreshingCounts?.id == id { refreshingCounts = nil }
    }

    // The underlying rows and offline store stay untouched until the server confirms.
    // Dropping the projection also rolls back rows replaced by a concurrent refresh.
    func markAll(
        in filter: StoryFilter, navigation: NavigationSnapshot?, previewCount: Int? = nil,
        persist: @MainActor () async throws -> PaperAPI.ReadReceipt
    ) async throws -> PaperAPI.ReadReceipt {
        bulkRead = PerformanceTrace.measure("StoryListModel.markAll.project") {
            BulkRead(filter: filter, entries: entries, pinnedID: pinnedID, previewCount: previewCount)
        }
        defer { bulkRead = nil }
        let receipt = try await PerformanceTrace.measureAsync("StoryListModel.markAll.request", persist)
        if let bulkRead, receipt.count > 0 {
            PerformanceTrace.measure("StoryListModel.markAll.commit") {
                if let navigation {
                    // Hold the optimistic counts only while the pre-write snapshot is still on screen.
                    refreshingCounts = (receipt.id, navigation, bulkRead.sidebar(navigation))
                }
                if isCurrent(filter) {
                    let pinned = pinnedID
                    applyRead(true, to: entries.compactMap { bulkRead.includes($0, pinnedID: pinned) ? $0.id : nil })
                }
            }
        }
        return receipt
    }

    func clearingView(_ id: String) -> Bool {
        guard let bulkRead else { return false }
        return bulkRead.wholeStream && (bulkRead.filter.stream == .all || bulkRead.filter.stream == .view(id))
    }

    private(set) var order: String?
    @ObservationIgnored private var backgroundedAt: Date?
    struct RowDates: Equatable, Sendable {
        let timestamp: Int64
        let details: String
        let refreshAt: Date
        let relativeAge: String
        let thumbnailSource: String?
        let originalSource: String?
        let imageURL: URL?
    }

    private(set) var confirmedPage = false
    private(set) var entries: [Entry] = [] {
        didSet { rebuildIndex() }
    }
    @ObservationIgnored private var indexByID: [String: Int] = [:]
    private var rowDatesByID: [String: RowDates] = [:]
    private(set) var days: [StoryDay] = []
    private var unreadRows = 0
    @ObservationIgnored private var calendar = StoryDay.calendar(in: .current)
    @ObservationIgnored private var lastRefresh = Date.now
    private var chronological: Bool { filter?.query.isEmpty ?? true }
    private(set) var pinnedID: String?
    var hasNoMatches: Bool { entries.isEmpty || (entries.count == 1 && entries.first?.id == pinnedID) }
    private(set) var loading = true
    private(set) var replacing = true
    private(set) var issue: String?
    private(set) var updating: Set<String> = []
    private(set) var continuation = ""
    private let localPageSize = 50
    @ObservationIgnored private var localCursor: OfflineStore.ListCursor?
    private(set) var showingLocal = false
    private var filter: StoryFilter?
    private var loadID = UUID()
    @ObservationIgnored private var mutationVersion = 0
    @ObservationIgnored private var changesDuringLoad: [String: [ArticleOperation]] = [:]

    private var pendingReads: [String: (feed: String, labels: [Int], read: Bool)] = [:]

    var selected: Entry? { selectedIndex.map { displayed(entries[$0]) } }

    func rowDates(for entry: Entry) -> RowDates {
        if let cached = rowDatesByID[entry.id],
           cached.timestamp == entry.timestamp,
           cached.thumbnailSource == entry.thumbnailUrl,
           cached.originalSource == entry.url {
            return cached
        }
        // SwiftUI can briefly retain a disappearing row from the previous page.
        return StoryRowFormatters.dates(for: entry, now: lastRefresh, grouped: chronological, timeZone: calendar.timeZone)
    }

    private func rebuildIndex() {
        indexByID.removeAll(keepingCapacity: true)
        indexByID.reserveCapacity(entries.count)
        var unread = 0
        for (index, entry) in entries.enumerated() {
            indexByID[entry.id] = index
            if !entry.read { unread += 1 }
        }
        unreadRows = unread
        refreshDates(now: .now, timeZone: calendar.timeZone, entriesChanged: true)
    }

    func refreshDates(now: Date, timeZone: TimeZone, entriesChanged: Bool = false) {
        let zoneChanged = calendar.timeZone != timeZone
        if zoneChanged { calendar = StoryDay.calendar(in: timeZone) }
        let dayChanged = !calendar.isDate(lastRefresh, inSameDayAs: now)
        let reset = zoneChanged || now < lastRefresh
        lastRefresh = now
        let grouped = chronological
        if entriesChanged || dayChanged || reset {
            days = StoryDay.groups(entries, chronological: grouped, calendar: calendar, now: now)
        }
        // Refresh only rows whose age changed. Publish the cache once per batch.
        var dates = reset ? [:] : rowDatesByID
        var datesChanged = reset
        for entry in entries {
            if let existing = dates[entry.id], existing.timestamp == entry.timestamp,
               existing.thumbnailSource == entry.thumbnailUrl,
               existing.originalSource == entry.url,
               existing.refreshAt > now { continue }
            dates[entry.id] = StoryRowFormatters.dates(for: entry, now: now, grouped: grouped, timeZone: timeZone)
            datesChanged = true
        }
        if dates.count > entries.count + 64 {
            dates = dates.filter { indexByID[$0.key] != nil }
            datesChanged = true
        }
        if datesChanged { rowDatesByID = dates }
    }

    // Keep an in-flight read visible even when a page replaces the original row.
    func displayed(_ entry: Entry) -> Entry {
        if let bulkRead, isCurrent(bulkRead.filter), bulkRead.includes(entry, pinnedID: pinnedID) {
            var result = entry
            result.read = true
            return result
        }
        guard let pending = pendingReads[entry.id] else { return entry }
        var result = entry
        result.read = pending.read
        return result
    }

    func sidebar(_ navigation: NavigationSnapshot?) -> NavigationSnapshot? {
        guard var navigation else { return nil }
        if let refreshingCounts, refreshingCounts.before == navigation { navigation = refreshingCounts.after }
        if let bulkRead { navigation = bulkRead.sidebar(navigation) }
        guard !pendingReads.isEmpty else { return navigation }
        var deltas = UnreadDeltas()
        for change in pendingReads.values {
            deltas.add(change.read ? -1 : 1, feed: change.feed, labels: change.labels)
        }
        return navigation.adjustingCounts(unreadByFeed: deltas.feeds, unreadByLabel: deltas.labels)
    }

    func didEnterBackground(at date: Date = .now) { backgroundedAt = date }

    func shouldResetOnReturn(at date: Date = .now) -> Bool {
        defer { backgroundedAt = nil }
        guard let backgroundedAt else { return false }
        return date.timeIntervalSince(backgroundedAt) > 600
    }

    func unreadCount(for filter: StoryFilter, navigation: NavigationSnapshot?) -> Int? {
        if bulkRead?.filter == filter { return 0 }
        if filter.readFilter != .starred, filter.query.isEmpty,
           let count = navigation?.unreadCount(in: filter.stream) { return count }
        // Starred totals include read articles. Searches and saved views have no navigation count.
        guard isCurrent(filter), confirmedPage, !hasMore, filter.readFilter != .read else { return nil }
        return matchingUnreadCount
    }

    // Retained read rows stay navigable. Count only matches, including optimistic edits.
    private var matchingUnreadCount: Int {
        if let bulkRead, isCurrent(bulkRead.filter) { return 0 }
        var count = unreadRows
        if let pinnedID, let index = indexByID[pinnedID], !entries[index].read { count -= 1 }
        for (id, change) in pendingReads where id != pinnedID {
            guard let index = indexByID[id], entries[index].read != change.read else { continue }
            count += change.read ? -1 : 1
        }
        return count
    }

    func caughtUp(in filter: StoryFilter, online: Bool) -> Bool {
        isCurrent(filter) && filter.readFilter == .unread && filter.query.isEmpty &&
            online && confirmedPage && !showingLocal && !loading && issue == nil && !hasMore && matchingUnreadCount == 0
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
    struct NextPage: Equatable {
        fileprivate let loadID: UUID
        fileprivate let continuation: String
    }

    var nextPage: NextPage? {
        guard hasMore, !loading, issue == nil else { return nil }
        return NextPage(loadID: loadID, continuation: continuation)
    }

    func loadNextPage(_ page: NextPage, api: any OfflineTransport, offline: OfflineLibrary, filter: StoryFilter,
                      onExpired: @MainActor () -> Void) async {
        guard page == nextPage else { return }
        await load(api: api, offline: offline, filter: filter, replacing: false, onExpired: onExpired)
    }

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
        guard let filter, !Task.isCancelled else { return }
        entries = entries.filter { $0.id == selection || filter.readFilter.includes(displayed($0)) }
        confirmedPage = false
        await load(api: api, offline: offline, filter: filter, replacing: true, onExpired: onExpired)
    }

    func setEntries(_ items: [Entry]) {
        loading = false
        replacing = false
        continuation = ""
        entries = Self.preservingSelection(selection, from: entries, in: items)
    }

    func applyOfflineSnapshot(_ projected: [Entry], positions: [String: Double]) {
        guard !entries.isEmpty else { return }
        let byID = Dictionary(projected.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var refreshed = entries
        var changed = false
        for index in refreshed.indices {
            let id = refreshed[index].id
            if let match = byID[id] {
                if refreshed[index].read != match.read { refreshed[index].read = match.read; changed = true }
                if refreshed[index].starred != match.starred { refreshed[index].starred = match.starred; changed = true }
                if refreshed[index].stateRevision != match.stateRevision { refreshed[index].stateRevision = match.stateRevision; changed = true }
                if refreshed[index].modifiedAtMs != match.modifiedAtMs { refreshed[index].modifiedAtMs = match.modifiedAtMs; changed = true }
            }
            if let position = positions[id], refreshed[index].readingPosition != position {
                refreshed[index].readingPosition = position
                changed = true
            }
        }
        if changed { entries = refreshed }
    }

    func dismissIssue() { issue = nil }

    func reset(to filter: StoryFilter, api: any OfflineTransport, offline: OfflineLibrary,
               onExpired: @MainActor () -> Void) async {
        guard !Task.isCancelled else { return }
        await PerformanceTrace.measureAsync("StoryListModel.reset", timing: .listLoad) {
            if isCurrent(filter) {
                await reloadCurrent(api: api, offline: offline, onExpired: onExpired)
                return
            }
            if receiptFilter != filter { receipt = nil }
            if self.filter?.stream != filter.stream { selection = nil }
            // Keep the raw row mounted while the new filter loads. displayed(_:) still
            // projects any pending read and can roll it back if the write fails.
            if chronological != filter.query.isEmpty { rowDatesByID.removeAll(keepingCapacity: true) }
            self.filter = filter
            entries = entries.filter { $0.id == selection }
            pinnedID = entries.first?.id
            confirmedPage = false
            order = nil
            localCursor = nil
            continuation = ""
            showingLocal = false
            await load(api: api, offline: offline, filter: filter, replacing: true, onExpired: onExpired)
        }
    }

    func load(
        api: any OfflineTransport, offline: OfflineLibrary, filter: StoryFilter, replacing: Bool,
        onExpired: @MainActor () -> Void
    ) async {
        guard self.filter == filter, !Task.isCancelled, replacing || (!loading && hasMore) else { return }
        let loadTimer = PerformanceTrace.begin("StoryListModel.load", timing: .listLoad)
        defer { loadTimer?.finish() }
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

        let preview = replacing && hasNoMatches
        if offline.canList(filter), preview || !offline.canRequestServer || (!replacing && showingLocal && !offline.isOnline) {
            await loadLocal(offline, filter: filter, replacing: replacing || !showingLocal, id: id)
            guard loadID == id, !Task.isCancelled else { return }
            if !offline.canRequestServer || (!replacing && !offline.isOnline) { return }
            issue = nil
        }
        // The live first page starts its own pagination, after the cached preview.
        let replacing = replacing || showingLocal
        self.replacing = replacing

        do {
            guard offline.canRequestServer else { throw PaperError.unreachable }
            let cursor = replacing ? "" : continuation
            let page = try await api.entries(in: filter.requestStream, matching: filter.searchQuery,
                                             after: cursor, limit: nil,
                                             unread: filter.readFilter == .unread, reverse: false)
            let projected = await offline.projected(page.items)
            try Task.checkCancellation()
            guard loadID == id else { return }
            try PerformanceTrace.measure("StoryListModel.applyPage") {
                guard cursor.isEmpty || cursor != page.continuation else { throw PaperError.invalidResponse }
                offline.reachedServer()
                var result: [Entry] = replacing ? [] : entries
                var known = Set(result.map(\.id))
                for var entry in projected {
                    for operation in changesDuringLoad[entry.id, default: []] { entry.apply(operation) }
                    let matches = filter.readFilter.includes(entry)
                    if entry.id == pinnedID && matches { pinnedID = nil }
                    if (entry.id == selection || matches), known.insert(entry.id).inserted { result.append(entry) }
                }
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
            if loadID == id, !Task.isCancelled {
                offline.disconnected()
                if offline.canList(filter), hasNoMatches {
                    await loadLocal(offline, filter: filter, replacing: true, id: id)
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

    private func loadLocal(_ offline: OfflineLibrary, filter: StoryFilter, replacing: Bool, id: UUID) async {
        showingLocal = true
        confirmedPage = false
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
        if operation.isReadChange && markingAll { return false }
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
                var rows = entries
                rows[index].apply(operation)
                // A fast Next can win the race with the automatic read write.
                if selection != id, let state = filter?.readFilter,
                   (state == .read && wasSelected || state == .starred), !state.includes(rows[index]) {
                    rows.remove(at: index)
                }
                entries = rows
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
struct StoryCellFocus: UIViewRepresentable {
    fileprivate var scroll: StoryScroll?

    init() {}
    fileprivate init(scroll: StoryScroll) { self.scroll = scroll }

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
        fileprivate weak var scroll: StoryScroll?
        private weak var configuredCell: UIView?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            if window != nil { configureIfNeeded(force: false) }
        }

        func configureIfNeeded(force: Bool) {
            if !force, let cell = configuredCell, cell.window != nil, scroll == nil || scroll?.view != nil {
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
enum StoryRowFormatters {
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

    private static var hourMinuteZone: TimeZone?
    private static var hourMinute = Date.FormatStyle().hour().minute()

    static func age(_ date: Date, now: Date, grouped: Bool, timeZone: TimeZone) -> String {
        let minutes = Int(max(0, now.timeIntervalSince(date)) / 60)
        if minutes < 60 { return "\(minutes)m" }
        if grouped {
            if hourMinuteZone != timeZone {
                hourMinute = Date.FormatStyle(timeZone: timeZone).hour().minute()
                hourMinuteZone = timeZone
            }
            return date.formatted(hourMinute)
        }
        if minutes < 1_440 { return "\(minutes / 60)h" }
        if minutes < 10_080 { return "\(minutes / 1_440)d" }
        if monthDay.timeZone != timeZone { monthDay.timeZone = timeZone }
        return monthDay.string(from: date)
    }

    static func details(_ entry: Entry, now: Date, grouped: Bool, timeZone: TimeZone) -> String {
        age(entry.date, now: now, grouped: grouped, timeZone: timeZone)
    }

    static func relativeDate(_ date: Date, now: Date) -> String {
        relative.localizedString(for: date, relativeTo: now)
    }

    static func dates(for entry: Entry, now: Date, grouped: Bool, timeZone: TimeZone) -> StoryListModel.RowDates {
        let elapsed = max(0, now.timeIntervalSince(entry.date))
        let unit: TimeInterval = elapsed < 3600 ? 60 : (elapsed < 86400 ? 3600 : 86400)
        let refreshAt = entry.date.addingTimeInterval((floor(elapsed / unit) + 1) * unit)
        return StoryListModel.RowDates(
            timestamp: entry.timestamp,
            details: details(entry, now: now, grouped: grouped, timeZone: timeZone),
            refreshAt: refreshAt,
            relativeAge: relativeDate(entry.date, now: now),
            thumbnailSource: entry.thumbnailUrl,
            originalSource: entry.url,
            imageURL: entry.imageURL
        )
    }
}

struct StoryRowDisplay: Equatable, Sendable {
    let id: String
    let headline: String
    let feedTitle: String
    let feedInitial: String
    let excerpt: String
    let read: Bool
    let starred: Bool
    let details: String
    let thumbnailURL: URL?
    let accessibilitySummary: String
    let icon: URL?
    let selected: Bool

    init(entry: Entry, dates: StoryListModel.RowDates, icon: URL?, selected: Bool, showThumbnails: Bool,
         progressPercent: Int? = nil) {
        id = entry.id
        headline = entry.headline
        feedTitle = entry.feedTitle
        feedInitial = FeedMark.initial(for: entry.feedTitle)
        excerpt = entry.excerpt
        read = entry.read
        starred = entry.starred
        details = progressPercent.map { "\($0)% · \(dates.details)" } ?? dates.details
        thumbnailURL = showThumbnails ? dates.imageURL : nil
        let state = entry.read ? "Read" : "Unread"
        var summary = "\(entry.headline), \(entry.feedTitle), \(state), \(dates.relativeAge)"
        if let progressPercent { summary += ", \(progressPercent)% read" }
        accessibilitySummary = entry.starred ? "\(summary), Starred" : summary
        self.icon = icon
        self.selected = selected
    }
}

struct StoryRow: View, Equatable {
    @Environment(OfflineLibrary.self) private var offline
    @State private var thumbnail: (url: URL, image: UIImage)? = nil
    private struct ThumbnailRequest: Equatable {
        let url: URL
        let online: Bool
    }

    @Environment(\.paperTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .headline) private var dotInset: CGFloat = 6
    let display: StoryRowDisplay
    let wideColumn: Bool

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.display == rhs.display && lhs.wideColumn == rhs.wideColumn
    }

    var body: some View {
        PerformanceTrace.measure("StoryRow.body") {
            let cached = display.thumbnailURL.flatMap { FeedIconCache.shared.cachedImage(at: $0) }
            let image = cached ?? (thumbnail?.url == display.thumbnailURL ? thumbnail?.image : nil)
            let request = image == nil ? display.thumbnailURL.map { ThumbnailRequest(url: $0, online: offline.isOnline) } : nil
            return VStack(alignment: .leading, spacing: 2) {
                metadata
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(display.headline)
                            .font(.inter(15, display.read ? .regular : .semibold, relativeTo: .headline))
                            .foregroundStyle(display.read ? theme.muted : theme.ink)
                            .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
                            .overlay(alignment: .topLeading) {
                                if !display.read {
                                    Circle()
                                        .fill(theme.ink.opacity(0.55))
                                        .frame(width: 6, height: 6)
                                        .offset(x: -14, y: dotInset)
                                }
                            }
                        if !display.excerpt.isEmpty {
                            Text(display.excerpt)
                                .font(.inter(13, relativeTo: .subheadline))
                                .foregroundStyle(theme.muted)
                                .lineLimit(typeSize.isAccessibilitySize ? nil : (wideColumn ? 2 : 1))
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if let image {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                            .frame(width: 56, height: 56)
                            .clipShape(.rect(cornerRadius: 7, style: .continuous))
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(display.accessibilitySummary)
            .accessibilityAddTraits(display.selected ? .isSelected : [])
            .accessibilityIdentifier(image == nil ? "story-row" : "story-row-with-thumbnail")
            .task(id: request) {
                guard let url = request?.url else {
                    if display.thumbnailURL == nil, thumbnail != nil { thumbnail = nil }
                    return
                }
                guard let fetched = await FeedIconCache.shared.image(at: url, online: { offline.isOnline }),
                      !Task.isCancelled else { return }
                thumbnail = (url, fetched)
            }
        }
    }

    private var metadata: some View {
        HStack(spacing: 5) {
            FeedMark(title: display.feedTitle, icon: display.icon, maximumSize: 16,
                     precomputedInitial: display.feedInitial)
            Text(display.feedTitle)
                .font(.inter(12, .semibold, relativeTo: .caption))
                .foregroundStyle(theme.muted)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
            Spacer(minLength: 0)
            Image(systemName: "star.fill")
                .font(.system(size: 11))
                .foregroundStyle(theme.accent)
                .opacity(display.starred ? 1 : 0)
                .frame(width: display.starred ? nil : 0)
                .modifier(StarBounce(filled: display.starred))
            Text(display.details)
                .font(.inter(11.5, relativeTo: .caption))
                .monospacedDigit()
                .foregroundStyle(theme.faint)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                .layoutPriority(1)
        }
    }
}
