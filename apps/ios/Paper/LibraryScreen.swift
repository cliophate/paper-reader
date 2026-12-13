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
}

struct LibraryScreen: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage("storyReadFilter") private var readFilter: ReadFilter = .unread
    @AppStorage("starredReadFilter") private var starredReadFilter: ReadFilter = .all
    @State private var stream: Stream? = .all
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var setInitialColumns = false
    @State private var compactColumn: NavigationSplitViewColumn = .content
    @State private var stories = StoryListModel()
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
            library(width: geometry.size.width)
                .onChange(of: geometry.size.height > geometry.size.width, initial: true) {
                    portrait = geometry.size.height > geometry.size.width
                    if setInitialColumns { restoreColumns() }
                }
        }
    }

    private func library(width: CGFloat) -> some View {
        let active = stream ?? .all
        let activeReadFilter = active == .starred ? $starredReadFilter : $readFilter
        let filter = StoryFilter(stream: active, query: stories.search.trimmingCharacters(in: .whitespacesAndNewlines),
                                 readFilter: activeReadFilter.wrappedValue)
        let columns = libraryColumns(active: active, filter: filter, readFilter: activeReadFilter, width: width)
        let navigation = columns.modifier(LibraryFeatureNavigation(
            routes: features,
            onDestination: {
                if portrait, features.destination == nil {
                    compactColumn = .sidebar
                    columnVisibility = .all
                } else {
                    compactColumn = .content
                    restoreColumns()
                }
            },
            onReader: {
                reader.showingAppearance = false
                reader.share = nil
                if !portrait, features.reader != nil {
                    restoreColumns()
                    compactColumn = .detail
                }
            }
        ))
        .onChange(of: stream) {
            stories.search = ""
            stories.searchPresented = false
            stories.selection = nil
            compactColumn = .content
            if width < 900 { columnVisibility = .doubleColumn }
        }
        .onChange(of: stories.selection) { old, new in
            guard features.destination == nil else { return }
            reader.showingAppearance = false
            reader.share = nil
            if old == nil || new == nil { restoreColumns() }
            if new != nil { compactColumn = .detail }
        }
        let lists = navigation.task(id: filter) {
            await stories.reset(to: filter, api: model.api, offline: model.offline, onExpired: onExpired)
        }
        .task(id: model.offline.version) { await stories.reloadLocal(model.offline, filter: filter) }
        .onChange(of: model.offline.hasLocalLists) { _, available in
            if !available {
                Task {
                    await stories.reset(to: filter, api: model.api, offline: model.offline, onExpired: onExpired)
                }
            }
        }
        .onChange(of: model.offline.isOnline) { _, online in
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
            if scenePhase == .active { await model.readingSettings.sync(api: model.api, refresh: true, onExpired: onExpired) }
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

    @ViewBuilder
    private func libraryColumns(active: Stream, filter: StoryFilter, readFilter: Binding<ReadFilter>,
                                width: CGFloat) -> some View {
        if portrait, features.destination != nil {
            PortraitFeatureLibrary(routes: features, model: model, onExpired: onExpired) {
                detailColumn(filter: filter, standaloneFeature: true)
            }
        } else {
            splitView(active: active, filter: filter, readFilter: readFilter, width: width)
        }
    }

    private func splitView(active: Stream, filter: StoryFilter, readFilter activeReadFilter: Binding<ReadFilter>,
                           width: CGFloat) -> some View {
        let visibility = Binding<NavigationSplitViewVisibility>(get: { columnVisibility }, set: { value in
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
        return NavigationSplitView(columnVisibility: visibility, preferredCompactColumn: $compactColumn) {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300)
        } content: {
            if features.destination != nil {
                features.list(model: model, onExpired: onExpired)
                    .navigationSplitViewColumnWidth(min: 300, ideal: 356, max: 430)
            } else {
                storyColumn(active: active, filter: filter, readFilter: activeReadFilter, width: width)
            }
        } detail: {
            detailColumn(filter: filter)
                .onGeometryChange(for: Bool.self) { $0.size.width > 0 && width < 900 } action: { hasLayout in
                    guard hasLayout, !setInitialColumns else { return }
                    setInitialColumns = true
                    restoreColumns()
                }
        }
        .navigationSplitViewStyle(.balanced)
        .environment(model.offline)
        .background(theme.bg.ignoresSafeArea())
    }

    private func storyColumn(active: Stream, filter: StoryFilter, readFilter activeReadFilter: Binding<ReadFilter>,
                             width: CGFloat) -> some View {
        ScrollViewReader { proxy in
            StoryList(
                stories: stories, readFilter: activeReadFilter, api: model.api, offline: model.offline, filter: filter,
                navigation: stories.sidebar(model.navigation), openStream: { destination in
                    readFilter = .unread
                    stream = destination
                },
                onExpired: onExpired, onUpdate: refresh
            )
            .id(active)
            .onChange(of: stories.selection, initial: true) {
                if columnVisibility != .detailOnly, let id = stories.selection { proxy.scrollTo(id) }
            }
            .onChange(of: columnVisibility) {
                if columnVisibility != .detailOnly, let id = stories.selection { proxy.scrollTo(id) }
            }
        }
        .navigationSplitViewColumnWidth(min: 300, ideal: 356, max: 430)
        .background {
            if width >= 900 {
                InitialColumnVisibility { splitView in
                    guard !setInitialColumns else { return }
                    setInitialColumns = true
                    restoreColumns()
                    if columnVisibility == .doubleColumn {
                        UIView.performWithoutAnimation { splitView?.hide(.primary) }
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Settings", systemImage: "gearshape", action: showSettings)
                    .accessibilityIdentifier("library-settings")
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
        let navigation = stories.sidebar(model.navigation)
        return List(selection: destination) {
            Section {
                sidebarLink("All", to: .all, count: navigation?.unread) {
                    Image(systemName: "tray")
                }
                sidebarLink("Starred", to: .starred, count: navigation?.starred) {
                    Image(systemName: "star")
                }
            }
            #if DEBUG && targetEnvironment(simulator)
            if PaperAPI.simulatorFixtures?["/api/briefings"] != nil {
                Section {
                    featureLink("Briefings", symbol: "newspaper", to: .briefings)
                    featureLink("Highlights", symbol: "highlighter", to: .highlights)
                }
            }
            #endif
            if let navigation {
                if !navigation.savedViews.isEmpty {
                    Section {
                        ForEach(navigation.savedViews) { view in
                            sidebarLink(view.title, to: .view(view.id), count: nil) {
                                Image(systemName: "line.3.horizontal.decrease")
                            }
                        }
                    } header: {
                        sectionTitle("Saved views")
                    }
                }
                if !navigation.folders.isEmpty || !navigation.uncategorized.isEmpty {
                    Section {
                        ForEach(navigation.folders) { folder in
                            let destination = Stream.category(folder.id)
                            FolderRow(folder: folder) {
                                sidebarLink(folder.title, to: destination, count: folder.unread,
                                            indent: 28) {
                                    Image(systemName: "folder")
                                }
                            } content: {
                                ForEach(folder.feeds) { feed in feedRow(feed, nested: true) }
                            }
                        }
                        ForEach(navigation.uncategorized) { feed in feedRow(feed) }
                    } header: {
                        sectionTitle("Sources")
                    }
                }
            } else if model.navigationError == nil {
                ProgressView("Loading feeds")
                    .listRowBackground(theme.panel)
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
        .scrollContentBackground(.hidden)
        .background(theme.panel.ignoresSafeArea())
        .scrollEdgeEffectStyle(.hard, for: .all)
        .navigationTitle("Paper")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Paper").font(.literata(21, relativeTo: .headline))
                    .foregroundStyle(theme.ink)
                    .accessibilityAddTraits(.isHeader)
            }
        }
        .refreshable { await refresh() }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.inter(10, .semibold, relativeTo: .caption))
            .textCase(.uppercase)
            .tracking(0.7)
            .foregroundStyle(theme.muted)
    }

    private func feedRow(_ feed: Feed, nested: Bool = false) -> some View {
        sidebarLink(feed.title, to: .feed(feed.id), count: feed.unread, indent: nested ? 48 : 0) {
            FeedMark(title: feed.title, url: feed.url, icon: model.api.server.iconURL(feed.iconUrl))
        }
    }

    private func sidebarLink<Mark: View>(
        _ title: String, to destination: Stream, count: Int?, indent: CGFloat = 0,
        @ViewBuilder mark: () -> Mark
    ) -> some View {
        NavigationLink(value: Destination.stream(destination)) {
            HStack(spacing: 8) {
                mark()
                    .frame(minWidth: 21)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.inter(14, self.destination.wrappedValue == .stream(destination) ? .semibold : .regular))
                Spacer(minLength: 4)
                SidebarCount(count: count)
            }
            .padding(.leading, indent)
            .foregroundStyle(self.destination.wrappedValue == .stream(destination) ? theme.signal : theme.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(countLabel(count, starred: destination == .starred))
        .listRowBackground(self.destination.wrappedValue == .stream(destination) ? theme.selected : theme.panel)
    }

    private func featureLink(_ title: String, symbol: String, to destination: Destination) -> some View {
        let selected = features.destination == destination
        return NavigationLink(value: destination) {
            Label(title, systemImage: symbol)
                .font(.inter(14, selected ? .semibold : .regular))
                .foregroundStyle(selected ? theme.signal : theme.muted)
        }
        .accessibilityIdentifier("sidebar-\(title.lowercased())")
        .listRowBackground(selected ? theme.selected : theme.panel)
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
                ArticleReader(
                    presentation: $reader, entry: entry, api: model.api, offline: model.offline,
                    stories: stories, filter: filter,
                    settings: model.readingSettings, highlights: model.highlights,
                    focused: columnVisibility == .detailOnly, toggleFocus: toggleFocus,
                    onExpired: onExpired, onUpdate: refresh
                )
            } else {
                ContentUnavailableView("Select an article", systemImage: "doc.text")
                    .font(.inter(16))
                    .foregroundStyle(theme.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.readerBackground.ignoresSafeArea())
        // The presenter outlives the toolbar and the selected article.
        .background(AppearanceMarker(views: reader.appearanceViews, location: .detail))
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { reader.readerWidth = $0 }
        .popover(isPresented: $reader.showingAppearance, attachmentAnchor: .point(reader.appearanceAnchor), arrowEdge: .top) {
            // The popover itself can be narrow even when the window is regular.
            ReaderAppearance(compactSheet: sizeClass == .compact, settings: model.readingSettings,
                             api: model.api, onExpired: onExpired)
            .presentationCompactAdaptation(.sheet)
        }
        .sheet(item: $reader.share) { item in
            ActivitySheet(url: item.url)
                .presentationDragIndicator(.visible)
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private func restoreColumns() {
        let level = portrait ? portraitLevel : landscapeLevel
        columnVisibility = level.visible(hasSelection: hasSelection)
    }

    private func choose(_ level: ReaderLevel) {
        if portrait { portraitLevel = level }
        else { landscapeLevel = level }
        columnVisibility = level.visible(hasSelection: hasSelection)
    }

    private func toggleFocus() {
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
    // Collapsed folders survive hiding the sidebar and relaunching the app.
    @AppStorage("collapsedFolders") private var collapsedFolders = ""
    let folder: Folder
    @ViewBuilder let label: () -> Label
    @ViewBuilder let content: () -> Content

    var body: some View {
        label()
            .overlay(alignment: .leading) {
                if !folder.feeds.isEmpty {
                    Button {
                        withAnimation { setExpanded(!expanded) }
                    } label: {
                        Image(systemName: expanded ? "chevron.down" : "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(theme.faint)
                            .padding(.leading, 16)
                            .frame(width: 44, height: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .padding(.leading, -16)
                    .accessibilityLabel(expanded ? "Collapse \(folder.title)" : "Expand \(folder.title)")
                }
            }
        if expanded { content() }
    }

    private var collapsed: Set<String> {
        Set(collapsedFolders.split(separator: "\n").map(String.init))
    }

    private var expanded: Bool { !collapsed.contains(folder.id) }

    private func setExpanded(_ expand: Bool) {
        var ids = collapsed
        if expand { ids.remove(folder.id) } else { ids.insert(folder.id) }
        collapsedFolders = ids.sorted().joined(separator: "\n")
    }
}

private struct SidebarCount: View {
    let count: Int?

    var body: some View {
        if let count, count > 0 {
            Text(count, format: .number)
                .font(.inter(12, .semibold, relativeTo: .caption))
                .monospacedDigit()
                .accessibilityHidden(true)
        }
    }
}

private func countLabel(_ count: Int?, starred: Bool = false) -> String {
    guard let count else { return "" }
    return starred ? "\(count) starred" : "\(count) unread"
}
