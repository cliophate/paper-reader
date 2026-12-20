import SwiftUI
import UIKit

enum ReaderLevel: String {
    case sidebar, list, article

    var visibility: NavigationSplitViewVisibility {
        switch self {
        case .sidebar: .all
        case .list: .doubleColumn
        case .article: .detailOnly
        }
    }

    init?(visibility: NavigationSplitViewVisibility) {
        switch visibility {
        case .all: self = .sidebar
        case .doubleColumn: self = .list
        case .detailOnly: self = .article
        default: return nil
        }
    }

    func visible(hasSelection: Bool) -> NavigationSplitViewVisibility {
        !hasSelection && self == .article ? .doubleColumn : visibility
    }

    /// The level to save after a column change, or nil to keep the saved one.
    /// In portrait the sidebar overlays the list, so opening it is not a layout to restore.
    func remembered(portrait: Bool) -> ReaderLevel? {
        portrait && self == .sidebar ? nil : self
    }
}

struct LibraryScreen: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage("storyReadFilter") private var readFilter: ReadFilter = .unread
    @State private var portraitListVisibility: NavigationSplitViewVisibility = .detailOnly
    @State private var sidebarState = SidebarState()
    @State private var stream: Stream? = .all
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var setInitialColumns = false
    @State private var compactColumn: NavigationSplitViewColumn = .content
    @State private var stories = StoryListModel()
    @State private var nextFolder: FolderPage?
    @State private var reader = ReaderPresentation()
    @State private var features = LibraryFeatureRoutes()
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("readerPortraitLevel") private var portraitLevel: ReaderLevel = .article
    @AppStorage("readerLandscapeLevel") private var landscapeLevel: ReaderLevel = .list
    @State private var portrait = false

    let model: LibraryModel
    let showSettings: @MainActor () -> Void
    let onExpired: @MainActor () -> Void

    var body: some View {
        GeometryReader { geometry in
            let isPortrait = geometry.size.height > geometry.size.width
            PerformanceTrace.measure("LibraryScreen.body") {
                library(width: geometry.size.width, portrait: isPortrait)
            }
            .onChange(of: isPortrait, initial: true) { previous, current in
                portrait = current
                // Earlier builds could save the portrait sidebar overlay as the reading layout.
                if portraitLevel == .sidebar { portraitLevel = .article }
                if previous != current || setInitialColumns { restoreColumns(portrait: current) }
            }
            .onAppear {
                #if DEBUG
                MainActorHeartbeat.shared.start()
                #endif
            }
            .onDisappear {
                #if DEBUG
                MainActorHeartbeat.shared.stop()
                #endif
            }
            .overlay(alignment: .topTrailing) {
                #if DEBUG && targetEnvironment(simulator)
                if PaperAPI.hasSimulatorFixtures {
                    MainActorHeartbeatProbe()
                        .frame(width: 1, height: 1)
                        .allowsHitTesting(false)
                }
                #endif
            }
        }
    }

    private func library(width: CGFloat, portrait: Bool) -> some View {
        let active = stream ?? .all
        let filter = StoryFilter(stream: active, query: stories.search.trimmingCharacters(in: .whitespacesAndNewlines),
                                 readFilter: readFilter)
        let columns = libraryColumns(filter: filter, width: width, portrait: portrait)
        let navigation = columns.modifier(LibraryFeatureNavigation(
            routes: features,
            onDestination: {
                if features.destination == .highlights { Diagnostics.record(.highlightsScreenOpened) }
                reader.showingAppearance = false
                reader.share = nil
                if portrait, features.destination == nil {
                    portraitListVisibility = .all
                    compactColumn = .sidebar
                    columnVisibility = .all
                } else {
                    portraitListVisibility = .detailOnly
                    compactColumn = .content
                    restoreColumns()
                }
            },
            onReader: {
                if case .briefing = features.reader { Diagnostics.record(.briefingOpened) }
                if case .article(let target) = features.reader { Diagnostics.select(target.id.uuidString) }
                reader.showingAppearance = false
                reader.share = nil
                if !portrait, features.reader != nil {
                    restoreColumns()
                    compactColumn = .detail
                }
            }
        ))
        .onChange(of: columnVisibility == .all || portraitListVisibility == .all) { if $1 { Diagnostics.record(.sidebarOpened) } }
        .onChange(of: readFilter) { Diagnostics.filter(readFilter) }
        .onChange(of: stream) {
            // A reader jump installs a loaded page and its selection together.
            if stories.isCurrent(filter), stories.selection != nil { return }
            stories.search = ""
            stories.searchPresented = false
            stories.selection = nil
            compactColumn = .content
            portraitListVisibility = .detailOnly
            if width < 900 { columnVisibility = portraitLevel == .article && portrait ? .detailOnly : .doubleColumn }
        }
        .onChange(of: stories.selection) { old, new in
            guard features.destination == nil else { return }
            reader.showingAppearance = false
            reader.share = nil
            if old == nil || new == nil { restoreColumns() }
            if new != nil { compactColumn = .detail }
        }
        let lists = navigation.task(id: filter) {
            if stories.isCurrent(filter), !stories.loading { return }
            await stories.reset(to: filter, api: model.api, offline: model.offline, onExpired: onExpired)
        }
        #if DEBUG && targetEnvironment(simulator)
        .overlay(alignment: .bottomTrailing) {
            if PaperAPI.hasSimulatorFixtures, stories.isCurrent(filter),
               stories.confirmedPage || (stories.showingLocal && !stories.loading && !model.offline.isOnline) {
                Text(stories.confirmedPage ? "Live stories ready" : "Offline stories ready")
                    .accessibilityIdentifier("story-list-test-source")
                    .frame(width: 1, height: 1)
                    .allowsHitTesting(false)
            }
        }
        #endif
        .task(id: model.offline.version) { await stories.reloadLocal(model.offline, filter: filter) }
        .onChange(of: model.offline.hasLocalLists) { _, available in
            if !available {
                Task {
                    await stories.reset(to: filter, api: model.api, offline: model.offline, onExpired: onExpired)
                }
            }
        }
        .onChange(of: model.offline.isOnline) { _, online in
            Diagnostics.connect(model)
            if online {
                Task { await model.readingSettings.sync(api: model.api, refresh: true, onExpired: onExpired) }
            }
            if online, !stories.loading, stories.showingLocal || stories.entries.isEmpty {
                Task {
                    await stories.load(api: model.api, offline: model.offline, filter: filter,
                                       replacing: true, onExpired: onExpired)
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { stories.didEnterBackground() }
            if phase == .active, stories.shouldResetOnReturn() {
                Task { await stories.reloadCurrent(api: model.api, offline: model.offline, onExpired: onExpired) }
            }
        }
        let sync = lists.task(id: scenePhase) {
            if scenePhase == .active { await refresh() }
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await model.offline.syncWhileActive(api: model.api, onExpired: onExpired) }
        }
        .task(id: scenePhase) {
            if scenePhase == .active {
                await Task.yield()
                guard !Task.isCancelled else { return }
                await model.readingSettings.sync(api: model.api, refresh: true, onExpired: onExpired)
            }
        }
        .task(id: scenePhase) {
            if scenePhase == .active {
                await model.highlights.syncWhileActive(api: model.api, onExpired: onExpired)
            }
        }
        return sync.alert("Article update failed", isPresented: Binding<Bool>(
            get: { stories.actionIssue != nil },
            set: { if !$0 { stories.actionIssue = nil } }
        )) {
            Button("OK") { stories.actionIssue = nil }
        } message: {
            Text(stories.actionIssue ?? "")
        }
        .alert("Article sync", isPresented: Binding<Bool>(
            get: { model.offline.notice != nil },
            set: { if !$0 { model.offline.dismissNotice() } }
        )) {
            Button("OK") { model.offline.dismissNotice() }
        } message: {
            Text(model.offline.notice ?? "")
        }
    }

    private func libraryColumns(filter: StoryFilter, width: CGFloat, portrait: Bool) -> some View {
        let effectiveVisibility = (!portrait && !hasSelection && columnVisibility == .detailOnly)
            ? landscapeLevel.visible(hasSelection: false)
            : columnVisibility
        let visibility = Binding<NavigationSplitViewVisibility>(get: { effectiveVisibility }, set: { value in
            // During restoration the split view can report an empty detail
            // column as fullscreen. Preserve the user's saved layout.
            if value == .detailOnly, !hasSelection { return }
            guard value != columnVisibility else { return }
            if setInitialColumns, sizeClass != .compact, let level = ReaderLevel(visibility: value) {
                choose(level)
            } else {
                columnVisibility = value
            }
        })
        return Group {
            if portrait, features.destination != nil {
                PortraitFeatureLibrary(routes: features, model: model, onExpired: onExpired) {
                    detailColumn(filter: filter, standaloneFeature: true)
                }
                .onAppear { setInitialColumns = false }
            } else if portrait && portraitLevel == .article && !hasSelection && sizeClass != .compact {
                NavigationSplitView(columnVisibility: $portraitListVisibility) {
                    sidebar
                        .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300)
                } detail: {
                    storyColumn(filter: filter, standalone: true)
                }
                .onAppear {
                    // The three-column split still needs its own UIKit restoration when it mounts.
                    setInitialColumns = false
                    columnVisibility = .detailOnly
                }
            } else {
                splitColumns(visibility: visibility, filter: filter, width: width)
            }
        }
        .navigationSplitViewStyle(.balanced)
        .environment(model.offline)
        .background(theme.bg.ignoresSafeArea())
    }

    private func splitColumns(visibility: Binding<NavigationSplitViewVisibility>, filter: StoryFilter,
                              width: CGFloat) -> some View {
        NavigationSplitView(columnVisibility: visibility, preferredCompactColumn: $compactColumn) {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300)
        } content: {
            Group {
                if features.destination != nil {
                    features.list(model: model, onExpired: onExpired)
                } else {
                    storyColumn(filter: filter, standalone: false)
                }
            }
            .navigationSplitViewColumnWidth(min: 300, ideal: 356, max: 430)
            .background {
                if width >= 900 {
                    InitialColumnVisibility { splitView in
                        PerformanceTrace.measure("InitialColumnVisibility.apply") {
                            setInitialColumns = true
                            restoreColumns()
                            if columnVisibility == .doubleColumn {
                                UIView.performWithoutAnimation { splitView?.hide(.primary) }
                            }
                        }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        } detail: {
            detailColumn(filter: filter)
                .onGeometryChange(for: Bool.self) { $0.size.width > 0 && width < 900 } action: { hasLayout in
                    guard hasLayout, !setInitialColumns else { return }
                    setInitialColumns = true
                    restoreColumns()
                }
        }
    }

    private func storyColumn(filter: StoryFilter, standalone: Bool) -> some View {
        ScrollViewReader { proxy in
            StoryList(
                stories: stories, readFilter: $readFilter, standaloneList: standalone,
                api: model.api, offline: model.offline, filter: filter,
                navigation: stories.sidebar(model.navigation), feedIcons: model.feedIcons,
                openStream: { destination in
                    readFilter = .unread
                    stream = destination
                },
                onExpired: onExpired, onUpdate: refresh
            )
            .id(filter.stream)
            .onChange(of: stories.selection, initial: true) {
                if columnVisibility != .detailOnly, let id = stories.selection { proxy.scrollTo(id) }
            }
            .onChange(of: columnVisibility) {
                if columnVisibility != .detailOnly, let id = stories.selection { proxy.scrollTo(id) }
            }
        }
    }

    private var destination: Binding<Destination?> {
        Binding(get: { features.destination ?? stream.map(Destination.stream) }, set: { value in
            // Removing the split view in portrait can clear its sidebar selection.
            if value == nil, portrait, features.destination != nil { return }
            if case .stream(let selected) = value {
                if features.destination != nil { features.destination = nil }
                if stream != selected { stream = selected }
            } else {
                if features.destination != value { features.destination = value }
                if value == nil, stream != nil { stream = nil }
            }
        })
    }

    private var hasSelection: Bool {
        features.destination != nil ? features.reader != nil : stories.selection != nil
    }

    private var sidebar: some View {
        LibrarySidebar(
            model: model, stories: stories, state: sidebarState,
            readFilter: $readFilter, destination: destination,
            showSettings: {
                portraitListVisibility = .detailOnly
                showSettings()
            },
            refresh: refresh, refreshLibrary: refreshLibrary, onExpired: onExpired
        )
    }

    private func refreshLibrary() async {
        await stories.reloadCurrent(api: model.api, offline: model.offline, onExpired: onExpired)
        await refresh()
    }

    private func detailColumn(filter: StoryFilter, standaloneFeature: Bool = false) -> some View {
        ZStack {
            if features.destination != nil {
                features.detail(model: model, presentation: $reader,
                                focused: standaloneFeature || columnVisibility == .detailOnly,
                                toggleFocus: {
                                    if standaloneFeature { features.reader = nil } else { toggleFocus() }
                                }, onExpired: onExpired, onUpdate: refresh)
            } else if let entry = stories.selected {
                let request = folderRequest(after: entry, filter: filter)
                ArticleReader(
                    presentation: $reader, entry: entry, api: model.api, offline: model.offline,
                    stories: stories, filter: filter,
                    settings: model.readingSettings, highlights: model.highlights,
                    focused: columnVisibility == .detailOnly, toggleFocus: toggleFocus,
                    onExpired: onExpired, onUpdate: refresh,
                    availableLabels: model.navigation?.labels ?? [],
                    nextFolder: nextFolder?.request == request ? nextFolder : nil,
                    openFolder: { page in
                        guard stories.selection == page.request.current, stories.isCurrent(page.request.filter),
                              !stories.hasNext, !stories.loading else { return }
                        page.stories.selection = page.first.id
                        stories = page.stories
                        stream = page.filter.stream
                    }
                )
                .task(id: request) {
                    nextFolder = nil
                    guard let request else { return }
                    let page = await request.load(api: model.api, offline: model.offline, onExpired: onExpired)
                    if !Task.isCancelled { nextFolder = page }
                }
            } else {
                Text("Select an article")
                    .font(.inter(14))
                    .foregroundStyle(theme.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.readerBackground.ignoresSafeArea())
        .sheet(item: $reader.share) { item in
            ActivitySheet(url: item.url)
                .presentationDragIndicator(.visible)
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func folderRequest(after entry: Entry, filter: StoryFilter) -> FolderRequest? {
        guard !stories.hasNext, !stories.loading, !stories.markingRead, stories.issue == nil,
              stories.isCurrent(filter), let navigation = model.navigation else { return nil }
        return FolderRequest(current: entry.id, filter: filter, navigation: navigation,
                             stars: filter.readFilter == .starred ? sidebarState.counts.stars : nil,
                             online: model.offline.isOnline)
    }

    private func restoreColumns(portrait: Bool? = nil) {
        let isPortrait = portrait ?? self.portrait
        let level = isPortrait ? portraitLevel : landscapeLevel
        let target = level.visible(hasSelection: hasSelection)
        if columnVisibility != target { columnVisibility = target }
    }

    private func choose(_ level: ReaderLevel) {
        if let saved = level.remembered(portrait: portrait) {
            if portrait { portraitLevel = saved } else { landscapeLevel = saved }
        }
        columnVisibility = level.visible(hasSelection: hasSelection)
    }

    private func toggleFocus() {
        if columnVisibility != .detailOnly { Diagnostics.record(.focusEntered) }
        choose(columnVisibility == .detailOnly ? .list : .article)
    }

    private func refresh() async {
        await model.refresh(onExpired: onExpired)
    }
}

// UIKit restores the split view's display mode before its content appears.
private struct InitialColumnVisibility: UIViewControllerRepresentable {
    let applyVisibility: @MainActor (UISplitViewController?) -> Void

    func makeUIViewController(context: Context) -> Controller {
        let controller = Controller()
        controller.applyVisibility = applyVisibility
        return controller
    }

    func updateUIViewController(_ controller: Controller, context: Context) {}

    final class Controller: UIViewController {
        var applyVisibility: (@MainActor (UISplitViewController?) -> Void)?

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard let applyVisibility else { return }
            self.applyVisibility = nil
            applyVisibility(splitViewController)
        }
    }
}

private struct FolderRow<Label: View, Content: View>: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let folder: Folder
    let expanded: Bool
    let toggle: () -> Void
    @ViewBuilder let label: () -> Label
    @ViewBuilder let content: () -> Content

    var body: some View {
        label()
            .overlay(alignment: .leading) {
                if !folder.feeds.isEmpty {
                    Button(action: toggle) {
                        Image(systemName: "chevron.right")
                            .rotationEffect(.degrees(expanded ? 90 : 0))
                            .animation(reduceMotion ? nil : .easeInOut(duration: 0.18), value: expanded)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.faint)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .padding(.leading, -16)
                    .accessibilityLabel(expanded ? "Collapse \(folder.title)" : "Expand \(folder.title)")
                }
            }
        if expanded { content() }
    }
}

private struct SidebarCount: View {
    let count: Int?
    let capped: Bool

    var body: some View {
        if let count, count > 0 {
            Text(count.formatted() + (capped ? "+" : ""))
                .font(.inter(12, .semibold, relativeTo: .caption))
                .monospacedDigit()
                .accessibilityHidden(true)
        }
    }
}

@Observable @MainActor
private final class SidebarState {
    struct StarScope: Equatable {
        let total: Int
        let online: Bool
    }

    struct ViewScope: Equatable {
        let filter: ReadFilter
        let views: [SavedView]?
        let online: Bool
        let expanded: Bool
    }

    var counts = SidebarCounts()
    var savedViewsExpanded = true
    var labelsExpanded = false
    @ObservationIgnored var lastStarScope: StarScope?
    @ObservationIgnored var lastViewScope: ViewScope?
}

// Keep sidebar count fetches and folder expansion out of LibraryScreen.body
// so updates here don't re-evaluate the story list or reader.
private struct LibrarySidebar: View {
    @Environment(\.paperTheme) private var theme
    // Collapsed folders survive hiding the sidebar and relaunching the app.
    @AppStorage("collapsedFolders") private var collapsedFolders = ""
    @State private var collapsedFolderIDs: Set<String> = []
    @State private var labelEditor: LabelEdit?
    @State private var pendingDelete: SyncLabel?
    @State private var labelTitle = ""
    @State private var labelError: String?
    @State private var labelBusy = false

    private enum LabelEdit: Identifiable {
        case create, rename(SyncLabel)
        var id: String { switch self { case .create: "create"; case let .rename(label): "rename-\(label.id)" } }
    }

    let model: LibraryModel
    let stories: StoryListModel
    @Bindable var state: SidebarState
    @Binding var readFilter: ReadFilter
    @Binding var destination: Destination?
    let showSettings: @MainActor () -> Void
    let refresh: @MainActor () async -> Void
    let refreshLibrary: @MainActor () async -> Void
    let onExpired: @MainActor () -> Void

    private struct StarRequest: Equatable {
        let scope: SidebarState.StarScope
        let version: Int
    }

    private struct ViewRequest: Equatable {
        let scope: SidebarState.ViewScope
        let version: Int
    }

    var body: some View {
        PerformanceTrace.measure("LibraryScreen.sidebar") {
            let navigation = stories.sidebar(model.navigation)
            let stars = readFilter == .starred ? model.navigation.map {
                StarRequest(scope: .init(total: $0.starred, online: model.offline.isOnline),
                            version: model.offline.version)
            } : nil
            let viewRequest = ViewRequest(
                scope: .init(filter: readFilter, views: model.navigation?.savedViews,
                             online: model.offline.isOnline, expanded: state.savedViewsExpanded),
                version: model.offline.version
            )
            return VStack(spacing: 0) {
                List(selection: $destination) {
                    Text("Paper")
                        .font(.inter(24, .semibold, relativeTo: .title))
                        .foregroundStyle(theme.ink)
                        .accessibilityAddTraits(.isHeader)
                        .listRowBackground(theme.panel)
                    sidebarLink(readFilter.rawValue, to: .all, count: streamCount(navigation)) {
                        Image(systemName: readFilter == .starred ? "star" : "tray")
                    }
                    .accessibilityIdentifier("library-stream")
                    featureLink("Briefings", symbol: "newspaper", to: .briefings)
                    // Pulse belongs here when available.
                    featureLink("Highlights", symbol: "highlighter", to: .highlights)
                    if let navigation {
                        savedViews(navigation)
                        sources(navigation)
                        if let labels = navigation.labels, model.offline.isOnline || !labels.isEmpty {
                            Section(isExpanded: $state.labelsExpanded) {
                                ForEach(labels) { label in
                                    sidebarLink(label.title, to: .label(label.id), count: labelCount(label)) {
                                        Image(systemName: "tag")
                                    }
                                    .contextMenu {
                                        if model.offline.isOnline {
                                            Button("Rename label…") {
                                                labelTitle = label.title; labelEditor = .rename(label)
                                            }
                                            Button("Delete label…", role: .destructive) { pendingDelete = label }
                                        }
                                    }
                                }
                            } header: {
                                HStack {
                                    Text("Labels")
                                    Spacer()
                                    Button { labelEditor = .create } label: { Image(systemName: "plus") }
                                        .buttonStyle(.plain)
                                        .accessibilityLabel("Create label")
                                        .disabled(!model.offline.isOnline)
                                }
                            }
                        }
                    } else if model.navigationError == nil {
                        ProgressView("Loading feeds").listRowBackground(theme.panel)
                    }
                    if let error = model.navigationError {
                        Section {
                            Text(error)
                                .font(.inter(13, relativeTo: .footnote))
                                .foregroundStyle(theme.signal)
                            Button("Retry") { Task { await refresh() } }
                        }
                        .listRowBackground(theme.panel)
                    }
                }
                .listStyle(.sidebar)
                .environment(\.defaultMinListRowHeight, 40)
                .scrollContentBackground(.hidden)
                .scrollEdgeEffectStyle(.hard, for: .all)
                .refreshable { await refresh() }
                SidebarToolbar(offline: model.offline, showSettings: showSettings, refresh: refreshLibrary)
            }
            .background(theme.panel.ignoresSafeArea())
            .sheet(item: $labelEditor) { edit in
                NavigationStack {
                    Form {
                        TextField("Label name", text: $labelTitle)
                            .onChange(of: labelTitle) { _, value in if value.count > 120 { labelTitle = String(value.prefix(120)) } }
                        if let labelError { Text(labelError).foregroundStyle(.red) }
                    }
                    .navigationTitle(editTitle(edit))
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Cancel") { labelEditor = nil } }
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Save") { Task { await saveLabel(edit) } }
                                .disabled(labelBusy || labelTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                        }
                    }
                }
            }
            .confirmationDialog(deleteMessage, isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
                Button("Delete label", role: .destructive) { Task { await deleteLabel() } }
            }
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: collapsedFolders, initial: true) { _, raw in
                let parsed = Set(raw.split(separator: "\n").map(String.init))
                if collapsedFolderIDs != parsed { collapsedFolderIDs = parsed }
            }
            .task(id: stars) {
                await loadStars(stars)
            }
            .task(id: viewRequest) {
                await loadViewCounts(viewRequest)
            }
        }
    }

    private var deleteMessage: String { pendingDelete.map { "Delete \"\($0.title)\" from all articles?" } ?? "Delete label?" }

    private func editTitle(_ edit: LabelEdit) -> String {
        if case .create = edit { return "New label" }
        return "Rename label"
    }

    private func saveLabel(_ edit: LabelEdit) async {
        let title = labelTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        labelBusy = true; labelError = nil
        do {
            if case let .rename(label) = edit { _ = try await model.api.renameLabel(id: label.id, title: title) }
            else { _ = try await model.api.createLabel(title: title) }
            labelEditor = nil
            await refresh()
        } catch PaperError.expiredSignIn { onExpired() }
        catch { labelError = error.localizedDescription }
        labelBusy = false
    }

    private func deleteLabel() async {
        guard let label = pendingDelete else { return }
        do {
            try await model.api.deleteLabel(id: label.id)
            if destination == .stream(.label(label.id)) { destination = .stream(.all) }
            pendingDelete = nil
            await refresh()
        } catch PaperError.expiredSignIn { onExpired() }
        catch { labelError = error.localizedDescription }
    }

    private func loadStars(_ request: StarRequest?) async {
        await PerformanceTrace.measureAsync("LibraryScreen.loadStars") {
            guard let request else {
                state.lastStarScope = nil
                if state.counts.stars != nil { state.counts.stars = nil }
                return
            }
            if state.lastStarScope == request.scope, state.counts.stars != nil {
                do { try await Task.sleep(for: .milliseconds(150)) }
                catch { return }
            }
            do {
                let counts = try await SidebarCounts.starred(api: model.api, offline: model.offline,
                                                             total: request.scope.total)
                try Task.checkCancellation()
                state.lastStarScope = request.scope
                if state.counts.stars != counts { state.counts.stars = counts }
            } catch PaperError.expiredSignIn {
                if !Task.isCancelled { onExpired() }
            } catch {
                if !Task.isCancelled { state.counts.stars = nil }
            }
        }
    }

    private func loadViewCounts(_ request: ViewRequest) async {
        await PerformanceTrace.measureAsync("LibraryScreen.loadViewCounts") {
            let scope = request.scope
            guard scope.expanded, let views = scope.views, !views.isEmpty, scope.online else {
                state.lastViewScope = nil
                if !state.counts.views.isEmpty { state.counts.views = [:] }
                return
            }
            let versionOnly = state.lastViewScope == scope
            if versionOnly {
                do { try await Task.sleep(for: .milliseconds(300)) }
                catch { return }
            }
            do {
                let next: [String: PaperAPI.ViewCount]
                if scope.filter == .unread {
                    next = try await model.api.unreadViewCounts()
                    try Task.checkCancellation()
                } else {
                    // The counts endpoint covers Unread only. Bound other views to one slim page each.
                    var counts: [String: PaperAPI.ViewCount] = [:]
                    for view in views {
                        let filter = StoryFilter(stream: .view(view.id), query: "", readFilter: scope.filter)
                        let page: EntryPage
                        do {
                            page = try await model.api.entries(in: filter.stream, matching: filter.searchQuery, limit: 250)
                        } catch PaperError.server {
                            // One stale saved view shouldn't prevent later views from showing counts.
                            continue
                        }
                        let entries = await model.offline.projected(page.items)
                        try Task.checkCancellation()
                        counts[view.id] = .init(count: entries.count(where: scope.filter.includes),
                                                capped: !page.continuation.isEmpty)
                    }
                    next = counts
                }
                state.lastViewScope = scope
                if state.counts.views != next { state.counts.views = next }
            } catch PaperError.expiredSignIn {
                if !Task.isCancelled { onExpired() }
            } catch {
                // Counts are optional when the server is unreachable.
                if !Task.isCancelled, !versionOnly, !state.counts.views.isEmpty {
                    state.counts.views = [:]
                }
            }
        }
    }

    private func streamCount(_ navigation: NavigationSnapshot?) -> Int? {
        switch readFilter {
        case .unread: navigation?.unread
        case .starred: navigation?.starred
        case .all, .read: nil
        }
    }

    private func labelCount(_ label: SyncLabel) -> Int? {
        switch readFilter {
        case .unread: label.unreadCount
        case .starred: state.counts.stars.map { $0[.label(label.id), default: 0] }
        case .all: label.count
        case .read: label.count.flatMap { total in label.unreadCount.map { max(0, total - $0) } }
        }
    }

    @ViewBuilder private func savedViews(_ navigation: NavigationSnapshot) -> some View {
        if !navigation.savedViews.isEmpty {
            Section(isExpanded: $state.savedViewsExpanded) {
                ForEach(navigation.savedViews) { view in
                    let count = readFilter == .unread && stories.clearingView(view.id) ? nil : state.counts.views[view.id]
                    sidebarLink(view.title, to: .view(view.id), count: count?.count, capped: count?.capped == true) {
                        Image(systemName: "line.3.horizontal.decrease")
                    }
                }
            } header: {
                sectionTitle("Saved views")
            }
        }
    }

    @ViewBuilder private func sources(_ navigation: NavigationSnapshot) -> some View {
        let tree = SidebarSources(navigation, filter: readFilter, stars: state.counts.stars)
        let icons = model.feedIcons
        if readFilter == .unread || readFilter == .starred || !navigation.folders.isEmpty || !navigation.uncategorized.isEmpty {
            Section {
                ForEach(tree.folders) { folder in
                    let destination = Stream.category(folder.id)
                    let expanded = !collapsedFolderIDs.contains(folder.id)
                    FolderRow(folder: folder, expanded: expanded, toggle: { toggleFolder(folder.id) }) {
                        sidebarLink(folder.title, to: destination, count: tree.counts[destination], indent: 18) {
                            Image(systemName: "folder")
                        }
                    } content: {
                        ForEach(folder.feeds) { feed in
                            feedRow(feed, icon: icons[feed.id], count: tree.counts[.feed(feed.id)], nested: true)
                        }
                    }
                }
                ForEach(tree.feeds) { feed in feedRow(feed, icon: icons[feed.id], count: tree.counts[.feed(feed.id)]) }
                if tree.folders.isEmpty && tree.feeds.isEmpty {
                    Text("0 \(readFilter.rawValue.lowercased())")
                        .font(.inter(13, relativeTo: .footnote))
                        .foregroundStyle(theme.muted)
                        .accessibilityIdentifier("library-empty-sources")
                        .listRowBackground(theme.panel)
                }
            } header: {
                sectionTitle("Sources")
            }
        }
    }

    private func toggleFolder(_ id: String) {
        var ids = collapsedFolderIDs
        if ids.contains(id) { ids.remove(id) } else { ids.insert(id) }
        collapsedFolderIDs = ids
        collapsedFolders = ids.sorted().joined(separator: "\n")
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.inter(13, .semibold, relativeTo: .footnote))
            .textCase(nil)
            .foregroundStyle(theme.muted)
    }

    private func feedRow(_ feed: Feed, icon: URL?, count: Int?, nested: Bool = false) -> some View {
        sidebarLink(feed.title, to: .feed(feed.id), count: count, indent: nested ? 32 : 0) {
            FeedMark(title: feed.title, icon: icon)
        }
    }

    private func sidebarLink<Mark: View>(
        _ title: String, to destination: Stream, count: Int?, capped: Bool = false, indent: CGFloat = 0,
        @ViewBuilder mark: () -> Mark
    ) -> some View {
        let selected = self.destination == .stream(destination)
        let isFeed: Bool = if case .feed = destination { true } else { false }
        return NavigationLink(value: Destination.stream(destination)) {
            HStack(spacing: 8) {
                mark()
                    .frame(minWidth: 21)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.inter(14, selected ? .semibold : .regular))
                    .foregroundStyle(theme.ink.opacity(isFeed ? 0.88 : 1))
                Spacer(minLength: 4)
                SidebarCount(count: count, capped: capped)
            }
            .padding(.leading, indent)
            .foregroundStyle(theme.faint)
            .background(StoryCellFocus())
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(countLabel(count, capped: capped))
        .accessibilityAddTraits(selected ? .isSelected : [])
        .focusEffectDisabled()
        .listRowInsets(.init(top: 0, leading: 12, bottom: 0, trailing: 12))
        .listRowBackground(PaperRowBackground(selected: selected))
    }

    private func countLabel(_ count: Int?, capped: Bool) -> String {
        guard let count else { return "" }
        let unit = readFilter == .all ? "articles" : readFilter.rawValue.lowercased()
        return "\(count)\(capped ? "+" : "") \(unit)"
    }

    private func featureLink(_ title: String, symbol: String, to destination: Destination) -> some View {
        let selected = self.destination == destination
        return NavigationLink(value: destination) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .foregroundStyle(theme.faint)
                    .frame(minWidth: 21)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.inter(14, selected ? .semibold : .regular))
                    .foregroundStyle(theme.ink)
            }
            .background(StoryCellFocus())
        }
        .accessibilityIdentifier("sidebar-\(title.lowercased())")
        .focusEffectDisabled()
        .listRowInsets(.init(top: 0, leading: 12, bottom: 0, trailing: 12))
        .listRowBackground(PaperRowBackground(selected: selected))
    }
}
