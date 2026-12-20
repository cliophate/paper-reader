import SwiftUI

enum Destination: Hashable {
    case stream(Stream)
    case briefings
    case pulse
    case highlights
    case recent
}

@Observable @MainActor
final class LibraryFeatureRoutes {
    struct LinkedArticle: Identifiable {
        let id = UUID()
        let link: PaperArticleLink
        var highlight: Int? = nil
        var passage: PassageAnchor? = nil
        var briefing: BriefingSummary? = nil
        var pulseCollectionID: String? = nil
    }

    enum Reader {
        case article(LinkedArticle)
        case briefing(BriefingSummary)
        case pulse(String)
        case recent(Entry)

        var id: String {
            switch self {
            case .article(let target): target.id.uuidString
            case .briefing(let summary): summary.id
            case .pulse(let collectionID): "pulse:\(collectionID)"
            case .recent(let entry): entry.id
            }
        }

        var briefingID: String? {
            switch self {
            case .article(let article): article.briefing?.id
            case .briefing(let summary): summary.id
            case .pulse, .recent: nil
            }
        }

        var pulseCollectionID: String? {
            switch self {
            case .article(let article): article.pulseCollectionID
            case .pulse(let collectionID): collectionID
            case .briefing, .recent: nil
            }
        }

        var highlightID: Int? {
            guard case .article(let article) = self else { return nil }
            return article.highlight
        }
    }

    var destination: Destination? {
        didSet { if oldValue != destination { reader = nil } }
    }
    var reader: Reader? {
        didSet {
            if case .recent = reader { return }
            if recent.stories.selection != nil { recent.stories.selection = nil }
        }
    }
    let briefings = BriefingLibraryModel()
    let pulse = PulseLibraryModel()
    let recent = RecentLibraryModel()

    func openPulse(_ link: PaperPulseLink) {
        pulse.pendingLink = link
        if let filter = link.filter {
            pulse.articleFilter = filter
        }
        destination = .pulse
        if pulse.resolveLink(link) != nil {
            pulse.applyPendingLink(open: { self.reader = .pulse($0) })
        } else if let id = link.collectionID {
            reader = .pulse(id)
        }
    }

    @ViewBuilder
    func list(model: LibraryModel, onExpired: @escaping @MainActor () -> Void,
              onUpdate: @escaping @MainActor () async -> Void) -> some View {
        switch destination {
        case .briefings:
            BriefingLibrary(model: model, library: briefings, selected: reader?.briefingID,
                            open: { self.reader = .briefing($0) }, onExpired: onExpired)
        case .pulse:
            PulseLibrary(
                model: model,
                library: pulse,
                selected: reader?.pulseCollectionID,
                open: { self.reader = .pulse($0) },
                onMissingLinkedCollection: {
                    if case .pulse = self.reader { self.reader = nil }
                },
                onExpired: onExpired,
                onUpdate: onUpdate
            )
        case .recent:
            RecentLibrary(model: model, library: recent, open: { entry in
                self.recent.stories.selection = entry.id
                self.reader = .recent(entry)
            }, onExpired: onExpired, onUpdate: onUpdate)
        case .highlights, .stream, nil:
            HighlightLibrary(model: model, selected: reader?.highlightID, open: { entryID, highlight, anchor in
                self.reader = .article(LinkedArticle(link: .entry(entryID), highlight: highlight, passage: anchor))
            }, onExpired: onExpired)
        }
    }

    @ViewBuilder
    func detail(model: LibraryModel, presentation: Binding<ReaderPresentation>,
                focused: Bool, toggleFocus: @escaping () -> Void,
                onExpired: @escaping @MainActor () -> Void,
                onUpdate: @escaping @MainActor () async -> Void) -> some View {
        switch reader {
        case .article(let article):
            LinkedArticleReader(
                target: article,
                model: model,
                presentation: presentation,
                focused: focused,
                toggleFocus: toggleFocus,
                onExpired: onExpired,
                onUpdate: {
                    await onUpdate()
                    if article.pulseCollectionID != nil {
                        await self.pulse.refresh(model: model, onExpired: onExpired)
                    }
                }
            )
            .id(article.id)
            .toolbar {
                if let briefing = article.briefing {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back to briefing", systemImage: "chevron.left") {
                            self.reader = .briefing(briefing)
                        }
                    }
                } else if let pulseID = article.pulseCollectionID {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Back to Pulse", systemImage: "chevron.left") {
                            self.reader = .pulse(pulseID)
                        }
                    }
                }
            }
        case .briefing(let summary):
            BriefingReader(
                presentation: presentation,
                summary: summary,
                model: model,
                library: briefings,
                openArticle: { link in
                    self.reader = .article(LinkedArticle(link: link, briefing: summary))
                },
                openPulse: { link in
                    self.openPulse(link)
                },
                onExpired: onExpired,
                onUpdate: onUpdate
            )
            .id(summary.id)
        case .pulse(let collectionID):
            PulseDetail(
                collectionID: collectionID,
                model: model,
                library: pulse,
                showToast: focused,
                openEntry: { entryID in
                    let resolvedID = self.pulse.collection(id: collectionID)?.id ?? collectionID
                    self.reader = .article(LinkedArticle(link: .entry(entryID), pulseCollectionID: resolvedID))
                },
                onClose: { closedID in
                    if self.reader?.pulseCollectionID == closedID { self.reader = nil }
                },
                onExpired: onExpired,
                onUpdate: onUpdate
            )
            .id(collectionID)
        case .recent(let fallback):
            let current = recent.stories.selected ?? fallback
            ArticleReader(
                presentation: presentation, entry: current,
                api: model.api, offline: model.offline, stories: recent.stories,
                filter: StoryFilter(stream: .all, query: "", readFilter: .all),
                settings: model.readingSettings, highlights: model.highlights,
                focused: focused, toggleFocus: toggleFocus, onExpired: onExpired, onUpdate: onUpdate,
                feedFolders: model.navigation?.folders(for: current.feedId) ?? [],
                availableLabels: model.navigation?.labels ?? []
            )
            .onChange(of: recent.stories.selection) { _, id in
                if id != nil, let current = self.recent.stories.selected, case .recent = self.reader {
                    self.reader = .recent(current)
                }
            }
        case nil:
            switch destination {
            case .briefings:
                ContentUnavailableView("Select a briefing", systemImage: "newspaper")
            case .pulse:
                ContentUnavailableView("Select a collection", systemImage: "waveform.path.ecg")
            case .recent:
                ContentUnavailableView("Select an article", systemImage: "clock")
            default:
                ContentUnavailableView("Select a highlight", systemImage: "highlighter")
            }
        }
    }
}

struct LibraryFeatureNavigation: ViewModifier {
    let routes: LibraryFeatureRoutes
    let model: LibraryModel
    let onDestination: @MainActor () -> Void
    let onReader: @MainActor () -> Void
    let onExpired: @MainActor () -> Void

    func body(content: Content) -> some View {
        content
            .onChange(of: routes.destination) { old, new in
                if old == .pulse, new != .pulse {
                    Task { await routes.pulse.finishVisit(model: model, onExpired: onExpired) }
                }
                onDestination()
            }
            .onChange(of: routes.reader?.id) {
                if routes.destination != nil { onReader() }
            }
            .onChange(of: routes.reader?.pulseCollectionID) { _, next in
                Task { await routes.pulse.beginVisit(collectionID: next, model: model, onExpired: onExpired) }
            }
            .alert("Article update failed", isPresented: Binding(
                get: { routes.recent.stories.actionIssue != nil },
                set: { if !$0 { routes.recent.stories.actionIssue = nil } }
            )) {
                Button("OK") { routes.recent.stories.actionIssue = nil }
            } message: {
                Text(routes.recent.stories.actionIssue ?? "")
            }
    }
}

struct PortraitFeatureLibrary<Detail: View>: View {
    @Environment(\.paperTheme) private var theme
    let routes: LibraryFeatureRoutes
    let model: LibraryModel
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void
    @ViewBuilder let detail: () -> Detail

    var body: some View {
        let showReader = Binding<Bool>(
            get: { routes.reader != nil },
            set: { if !$0 { routes.reader = nil } }
        )
        NavigationStack {
            routes.list(model: model, onExpired: onExpired, onUpdate: onUpdate)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) {
                        Button("Sources", systemImage: "sidebar.left") { routes.destination = nil }
                            .accessibilityLabel("Back to sources")
                    }
                }
                .navigationDestination(isPresented: showReader, destination: detail)
        }
        .environment(model.offline)
        .background(theme.bg.ignoresSafeArea())
    }
}

private struct LinkedArticleReader: View {
    @Binding var presentation: ReaderPresentation
    @State private var article: Article?
    @State private var stories: StoryListModel?
    @State private var issue: String?
    @State private var passageIssue: String?
    @State private var retry = 0

    let target: LibraryFeatureRoutes.LinkedArticle
    let model: LibraryModel
    let focused: Bool
    let toggleFocus: () -> Void
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void

    init(target: LibraryFeatureRoutes.LinkedArticle, model: LibraryModel, presentation: Binding<ReaderPresentation>,
         focused: Bool, toggleFocus: @escaping () -> Void, onExpired: @escaping @MainActor () -> Void,
         onUpdate: @escaping @MainActor () async -> Void) {
        self.target = target
        self.model = model
        _presentation = presentation
        self.focused = focused
        self.toggleFocus = toggleFocus
        self.onExpired = onExpired
        self.onUpdate = onUpdate
    }

    var body: some View {
        Group {
            if let article, let stories {
                ArticleReader(
                    presentation: $presentation, entry: stories.selected ?? article.summary,
                    api: model.api, offline: model.offline, stories: stories,
                    filter: StoryFilter(stream: .all, query: "", readFilter: .all),
                    settings: model.readingSettings, highlights: model.highlights,
                    focused: focused, toggleFocus: toggleFocus, onExpired: onExpired, onUpdate: onUpdate,
                    feedFolders: model.navigation?.folders(for: (stories.selected ?? article.summary).feedId) ?? [],
                    initialArticle: article, passage: target.passage,
                    availableLabels: model.navigation?.labels ?? []
                )
            } else if let issue {
                ContentUnavailableView {
                    Label("Could not open article", systemImage: "doc.text")
                } description: {
                    Text(issue)
                } actions: {
                    Button("Retry") { retry += 1 }
                        .buttonStyle(.bordered)
                }
            } else {
                ProgressView("Loading article")
            }
        }
        .task(id: retry) { await load() }
        .alert("Article update failed", isPresented: Binding(
            get: { stories?.actionIssue != nil },
            set: { if !$0 { stories?.actionIssue = nil } }
        )) {
            Button("OK") { stories?.actionIssue = nil }
        } message: {
            Text(stories?.actionIssue ?? "")
        }
        .alert("Highlight", isPresented: Binding(
            get: { passageIssue != nil }, set: { if !$0 { passageIssue = nil } }
        )) {
            Button("OK") { passageIssue = nil }
        } message: {
            Text(passageIssue ?? "")
        }
    }

    private func load() async {
        issue = nil
        do {
            var loaded: Article
            switch target.link {
            case .entry(let id):
                loaded = try await ReaderBuffer().load(id, api: model.api, offline: model.offline)
            case .number(let number):
                loaded = try await model.api.article(number: number)
                try Task.checkCancellation()
                model.offline.reachedServer()
                await model.offline.recordOpened(loaded)
            }
            if target.passage?.body == .full, !loaded.fullText {
                do {
                    guard model.offline.canRequestServer else { throw PaperError.unreachable }
                    loaded = try await Diagnostics.fullFetch { try await model.api.fullArticle(loaded, refresh: false) }
                    try Task.checkCancellation()
                    await model.offline.recordOpened(loaded)
                } catch PaperError.expiredSignIn {
                    throw PaperError.expiredSignIn
                } catch {
                    passageIssue = "Couldn't load the full article containing this highlight."
                }
            }
            try Task.checkCancellation()
            loaded.summary = await model.offline.projected([loaded.summary])[0]
            try Task.checkCancellation()
            Diagnostics.resolvedLink(target.id, to: loaded.summary.id)
            stories = StoryListModel(article: loaded.summary)
            article = loaded
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }
}
