import SwiftUI
import UIKit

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
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(ReaderCommandState.self) private var commands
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
                    #if DEBUG && targetEnvironment(simulator)
                    ReaderEscapeTrace.record("orientation portrait=\(portrait) initialized=\(setInitialColumns)")
                    #endif
                    if setInitialColumns { restoreColumns() }
                }
        }
        #if DEBUG && targetEnvironment(simulator)
        .overlay(alignment: .bottomTrailing) {
            if PaperAPI.simulatorFixtures != nil {
                ReaderEscapeTrace().frame(width: 1, height: 1).allowsHitTesting(false)
            }
        }
        .onChange(of: escapeState, initial: true) { _, state in
            ReaderEscapeTrace.record("state \(state)")
        }
        #endif
    }

    #if DEBUG && targetEnvironment(simulator)
    private var escapeState: String {
        guard PaperAPI.simulatorFixtures != nil else { return "" }
        let compact = compactColumn == .detail ? "detail" : compactColumn == .content ? "content" : "sidebar"
        let size = sizeClass == .compact ? "compact" : sizeClass == .regular ? "regular" : "nil"
        let responder = ReaderEscapeTrace.firstResponder(in: reader.controls.webView?.window)
        return "columnVisibility=\(ReaderEscapeTrace.visibility(columnVisibility)) compactColumn=\(compact) " +
            "sizeClass=\(size) portrait=\(portrait) saved=\((portrait ? portraitLevel : landscapeLevel).rawValue) " +
            "blocked=\(commands.blocked) searchPresented=\(stories.searchPresented) " +
            "allowsNavigation=\(reader.controls.allowsNavigation) selection=\(reader.controls.hasSelection) " +
            "editMenu=\(reader.controls.showingEditMenu) readerFocused=\(responder is ReaderEscapeShortcut.Marker) " +
            "responder=\(responder.map { String(describing: type(of: $0)) } ?? "none")"
    }
    #endif

    private func library(width: CGFloat) -> some View {
        let active = stream ?? .all
        let activeReadFilter = active == .starred ? $starredReadFilter : $readFilter
        let filter = StoryFilter(stream: active, query: stories.search.trimmingCharacters(in: .whitespacesAndNewlines),
                                 readFilter: activeReadFilter.wrappedValue)
        let shortcuts = actions(filter: filter, readFilter: activeReadFilter)
        let visibility = Binding(get: { columnVisibility }, set: { value in
            // During restoration the split view can report an empty detail
            // column as fullscreen. Preserve the user's saved layout.
            if value == .detailOnly, stories.selection == nil {
                #if DEBUG && targetEnvironment(simulator)
                ReaderEscapeTrace.record("visibility binding ignored detailOnly without a selection")
                #endif
                return
            }
            #if DEBUG && targetEnvironment(simulator)
            let route = value == columnVisibility ? "unchanged" :
                setInitialColumns && sizeClass != .compact && ReaderLevel(visibility: value) != nil ? "choose" : "assign"
            ReaderEscapeTrace.record("visibility binding \(ReaderEscapeTrace.visibility(columnVisibility)) -> " +
                                     "\(ReaderEscapeTrace.visibility(value)) route=\(route)")
            #endif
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
                        #if DEBUG && targetEnvironment(simulator)
                        ReaderEscapeTrace.record("initial wide layout")
                        #endif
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
        } detail: {
            detailColumn(filter: filter)
                .onGeometryChange(for: Bool.self) { $0.size.width > 0 && width < 900 } action: { hasLayout in
                    guard hasLayout, !setInitialColumns else { return }
                    setInitialColumns = true
                    #if DEBUG && targetEnvironment(simulator)
                    ReaderEscapeTrace.record("initial narrow layout")
                    #endif
                    restoreColumns()
                }
        }
        .navigationSplitViewStyle(.balanced)
        .focusedSceneValue(\.readerActions, shortcuts)
        .background {
            let articleOnly = sizeClass == .compact ? compactColumn == .detail : columnVisibility == .detailOnly
            ReaderEscapeShortcut(actions: reader.controls.allowsNavigation ? shortcuts : nil,
                                 articleOnly: articleOnly && stories.selection != nil)
                .frame(width: 1, height: 1)
                .accessibilityHidden(true)
        }
        .readerPresentation(reader.showingAppearance || reader.share != nil ||
                            stories.actionIssue != nil || model.offline.notice != nil)
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidBeginEditingNotification)) {
            commands.editing($0, began: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextField.textDidEndEditingNotification)) {
            commands.editing($0, began: false)
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) {
            commands.editing($0, began: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidEndEditingNotification)) {
            commands.editing($0, began: false)
        }
        .sensoryFeedback(.impact(weight: .light), trigger: stories.readerFeedback)
        .environment(model.offline)
        .background(theme.bg.ignoresSafeArea())
        .onChange(of: stream) {
            #if DEBUG && targetEnvironment(simulator)
            ReaderEscapeTrace.record("stream changed resetToList=\(width < 900)")
            #endif
            stories.search = ""
            stories.searchPresented = false
            stories.selection = nil
            compactColumn = .content
            if width < 900 { columnVisibility = .doubleColumn }
        }
        .onChange(of: stories.selection) { old, new in
            #if DEBUG && targetEnvironment(simulator)
            ReaderEscapeTrace.record("stories.selection \(old ?? "nil") -> \(new ?? "nil")")
            #endif
            reader.showingAppearance = false
            reader.share = nil
            if old == nil || new == nil { restoreColumns() }
            if new != nil { compactColumn = .detail }
        }
        .task(id: filter) {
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
        .task(id: scenePhase) {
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
        .alert("Article update failed", isPresented: Binding(
            get: { stories.actionIssue != nil },
            set: { if !$0 { stories.actionIssue = nil } }
        )) {
            Button("OK") { stories.actionIssue = nil }
        } message: {
            Text(stories.actionIssue ?? "")
        }
        .alert("Article sync", isPresented: Binding(
            get: { model.offline.notice != nil },
            set: { if !$0 { model.offline.dismissNotice() } }
        )) {
            Button("OK") { model.offline.dismissNotice() }
        } message: {
            Text(model.offline.notice ?? "")
        }
    }

    private var sidebar: some View {
        let navigation = stories.sidebar(model.navigation)
        return List(selection: $stream) {
            Section {
                sidebarLink("All", to: .all, count: navigation?.unread) {
                    Image(systemName: "tray")
                }
                sidebarLink("Starred", to: .starred, count: navigation?.starred) {
                    Image(systemName: "star")
                }
            }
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
        NavigationLink(value: destination) {
            HStack(spacing: 8) {
                mark()
                    .frame(minWidth: 21)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.inter(14, stream == destination ? .semibold : .regular))
                Spacer(minLength: 4)
                SidebarCount(count: count)
            }
            .padding(.leading, indent)
            .foregroundStyle(stream == destination ? theme.signal : theme.muted)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(countLabel(count, starred: destination == .starred))
        .listRowBackground(stream == destination ? theme.selected : theme.panel)
    }

    private func detailColumn(filter: StoryFilter) -> some View {
        ZStack {
            if let entry = stories.selected {
                ArticleReader(
                    presentation: $reader, entry: entry, api: model.api, offline: model.offline,
                    stories: stories, filter: filter,
                    settings: model.readingSettings, highlights: model.highlights,
                    focused: columnVisibility == .detailOnly, toggleFocus: toggleFocus,
                    stepBack: stepBack,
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
        .onKeyPress(.escape) {
            #if DEBUG && targetEnvironment(simulator)
            ReaderEscapeTrace.record("reader.onKeyPress Escape")
            #endif
            return stepBack() ? .handled : .ignored
        }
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
        #if DEBUG && targetEnvironment(simulator)
        ReaderEscapeTrace.record("restoreColumns saved=\(level.rawValue) hasArticle=\(stories.selection != nil)")
        #endif
        columnVisibility = level.visible(hasSelection: stories.selection != nil)
    }

    private func choose(_ level: ReaderLevel) {
        #if DEBUG && targetEnvironment(simulator)
        ReaderEscapeTrace.record("choose \(level.rawValue) portrait=\(portrait) hasArticle=\(stories.selection != nil)")
        #endif
        if portrait { portraitLevel = level }
        else { landscapeLevel = level }
        columnVisibility = level.visible(hasSelection: stories.selection != nil)
    }

    private func toggleFocus() {
        #if DEBUG && targetEnvironment(simulator)
        ReaderEscapeTrace.record("toggleFocus")
        #endif
        choose(columnVisibility == .detailOnly ? .list : .article)
    }

    // Back is temporary. Only explicit layout choices change the stored level.
    @discardableResult
    private func stepBack() -> Bool {
        #if DEBUG && targetEnvironment(simulator)
        ReaderEscapeTrace.record("stepBack before \(escapeState)")
        var handled = false
        defer { ReaderEscapeTrace.record("stepBack after handled=\(handled) \(escapeState)") }
        #endif
        guard !commands.blocked, !stories.searchPresented, reader.controls.allowsNavigation else { return false }
        if sizeClass == .compact {
            guard compactColumn != .sidebar else { return false }
            compactColumn = compactColumn == .detail ? .content : .sidebar
        } else if columnVisibility == .detailOnly {
            columnVisibility = .doubleColumn
        } else if columnVisibility == .doubleColumn {
            columnVisibility = .all
        } else {
            return false
        }
        #if DEBUG && targetEnvironment(simulator)
        handled = true
        #endif
        return true
    }

    private func actions(filter: StoryFilter, readFilter: Binding<ReadFilter>) -> ReaderActions? {
        guard !commands.blocked, !stories.searchPresented else { return nil }
        return ReaderActions { command in
            #if DEBUG && targetEnvironment(simulator)
            ReaderEscapeTrace.record("scene command \(command) \(escapeState)")
            #endif
            guard !commands.blocked, !stories.searchPresented else { return }
            func move(_ step: Int) {
                Task {
                    await stories.move(by: step, api: model.api, offline: model.offline, filter: filter, onExpired: onExpired)
                }
            }
            switch command {
            case .next: move(1)
            case .previous: move(-1)
            case .pageDown, .pageUp:
                let forward = command == .pageDown
                if stories.selection == nil {
                    move(forward ? 1 : -1)
                } else if reader.controls.articleID == stories.selection {
                    reader.controls.page(forward: forward) { move(1) }
                }
            case .star, .read:
                guard let entry = stories.selected else { return }
                let operation: ArticleOperation = command == .star
                    ? (entry.starred ? .unstar : .star) : (entry.read ? .unread : .read)
                Task {
                    guard await stories.update(entry, operation: operation, api: model.api,
                                               offline: model.offline, onExpired: onExpired) else { return }
                    stories.readerFeedback += 1
                    if model.offline.supported != true { await refresh() }
                }
            case .safari:
                if reader.controls.articleID == stories.selection, let url = reader.controls.originalURL { openURL(url) }
            case .focus:
                if stories.selection == nil { move(1) }
                toggleFocus()
            case .sidebar:
                choose(columnVisibility == .all ? .list : .sidebar)
            case .back:
                stepBack()
            case .refresh:
                Task {
                    await stories.reloadCurrent(api: model.api, offline: model.offline, onExpired: onExpired)
                    await refresh()
                }
            case .filter(let value):
                readFilter.wrappedValue = value
            case .markAll, .search:
                if columnVisibility == .detailOnly { columnVisibility = .doubleColumn }
                if sizeClass == .compact { compactColumn = .content }
                if command == .search { stories.searchPresented = true }
                else { stories.requestMarkAll = true }
            }
        }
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
