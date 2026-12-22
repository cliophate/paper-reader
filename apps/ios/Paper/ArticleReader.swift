import SafariServices
import SwiftUI
import UIKit

@MainActor
struct ReaderPresentation {
    var showingAppearance = false
    var share: BrowserLink?
}

struct ReaderAppearanceButton: View {
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Binding var isPresented: Bool
    let settings: ReadingSettings
    let api: PaperAPI
    let onExpired: @MainActor () -> Void

    var body: some View {
        Button {
            isPresented = true
            Diagnostics.record(.appearanceOpened)
        } label: {
            Text("Aa").font(.inter(17))
        }
        .accessibilityLabel("Appearance")
        .accessibilityIdentifier("reader-appearance")
        .popover(isPresented: $isPresented, arrowEdge: .bottom) {
            ReaderAppearance(compactSheet: horizontalSizeClass == .compact, settings: settings,
                             api: api, onExpired: onExpired)
                .buttonStyle(.automatic)
                .labelStyle(.automatic)
                .presentationCompactAdaptation(.sheet)
        }
    }
}

@Observable @MainActor
final class ReaderProgress {
    var fraction = 0.0
}

// Observe the scroll fraction here so each scroll doesn't rebuild the reader.
private struct ReaderProgressLine: View {
    @Environment(\.paperTheme) private var theme
    let progress: ReaderProgress

    var body: some View {
        let fraction = progress.fraction
        GeometryReader { proxy in
            theme.accent.frame(width: proxy.size.width * CGFloat(fraction))
        }
        .frame(height: 2)
        .transaction { $0.animation = nil }
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Reading progress")
        .accessibilityValue(Text(verbatim: "\(Int((fraction * 100).rounded()))%"))
        .accessibilityIdentifier("reader-progress")
    }
}

struct ArticleReader: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var progress = ReaderProgress()
    @State private var folderNotice: String?
    @Environment(\.paperTheme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("readerTextSize") private var textSize = 19
    @State private var highlightingIssue: String?
    @State private var editor: NoteTarget?
    @State private var export: AnnotationExport.Request?
    @State private var discussion: DiscussionTarget?
    @State private var services = ReaderServices()
    @State private var actionStatus: String?
    @State private var actionRequest: UUID?
    @State private var reportTarget: ReportTarget?
    @State private var kirbyStatus: String?
    @State private var kirbyURL: URL?
    @State private var kirbyRequest: UUID?
    @State private var removeWithNotes: String?
    @State private var confirmingCancel = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var readerTestState = ""
    #endif
    @State private var highlightUndo: HighlightUndo?
    @Binding var presentation: ReaderPresentation
    @State private var article: Article?
    @State private var buffer = ReaderBuffer()
    @State private var showingFeed = false
    @State private var extraction: Extraction?
    @State private var fullTextIssue: String?
    @State private var position = 0.0
    @State private var pull = ReaderPull.idle
    @State private var readerFeedback = 0
    @State private var thresholdFeedback = 0
    @State private var issue: String?
    @State private var retry = 0
    @State private var link: BrowserLink?
    @State private var autoReadHandled: String?
    @State private var showingLabels = false

    let entry: Entry
    let api: PaperAPI
    let offline: OfflineLibrary
    let stories: StoryListModel
    let filter: StoryFilter
    let settings: ReadingSettings
    let highlights: HighlightStore
    let focused: Bool
    let toggleFocus: () -> Void
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void
    var feedFolders: [Folder] = []
    var initialArticle: Article? = nil
    var passage: PassageAnchor? = nil
    var availableLabels: [SyncLabel] = []

    var nextFolder: FolderPage? = nil
    var openFolder: ((FolderPage) -> Void)? = nil

    private var nextEntry: Entry? { stories.neighbor(1) ?? nextFolder?.first }

    private var neighbors: ReaderNeighbors {
        ReaderNeighbors(current: entry.id, previous: stories.neighbor(-1)?.id, next: nextEntry?.id)
    }

    private var displayedArticle: Article? {
        if showingFeed, let feed = article?.feedVersion { return feed }
        return article
    }

    private var fullTextAvailable: Bool {
        article?.summary.id == entry.id && article?.supportsFullText == true
    }

    private var originalURL: URL? { article?.summary.id == entry.id ? article?.originalURL : nil }

    private var updating: Bool { stories.updating.contains(entry.id) }

    var body: some View {
        VStack(spacing: 0) {
            reader
                .overlay(alignment: .top) {
                    if let folderNotice {
                        Text(folderNotice)
                            .font(.inter(13, relativeTo: .footnote))
                            .foregroundStyle(theme.muted)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(theme.readerBackground, in: .capsule)
                            .allowsHitTesting(false)
                            .transition(.opacity)
                            .task(id: entry.id) {
                                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                                withAnimation(reduceMotion ? nil : .easeOut(duration: 0.2)) { self.folderNotice = nil }
                            }
                    }
                }
            articleBar
                .overlay(alignment: .top) { ReaderProgressLine(progress: progress) }
        }
        .sheet(item: $editor) { NoteEditor(target: $0, store: highlights) }
        .sheet(item: $export) { HighlightShareSheet(request: $0, api: api, onExpired: onExpired) }
        .sheet(item: $discussion) { DiscussionSheet(target: $0, api: api, onExpired: onExpired) }
        .sheet(item: $reportTarget) { target in
            ReportArticleSheet(target: target, api: api, onExpired: onExpired, onSaved: {
                if target.article.summary.id == entry.id { actionStatus = "Report submitted" }
            })
        }
        .sheet(isPresented: $showingLabels) {
            ArticleLabelsSheet(entryId: entry.id, assigned: article?.labels ?? [], availableLabels: availableLabels,
                               api: api, onChanged: updateArticleLabels, onExpired: onExpired)
        }
        .task(id: offline.isOnline && scenePhase == .active) {
            guard offline.isOnline, scenePhase == .active else { services = ReaderServices(); return }
            do {
                let configured = try await api.readerServices()
                if !Task.isCancelled { services = configured }
            } catch PaperError.expiredSignIn { onExpired() }
            catch { if !Task.isCancelled { services = ReaderServices() } }
        }
    }

    private var readerContent: some View {
        ZStack {
            if let issue {
                ContentUnavailableView {
                    Label("Could not open article", systemImage: "doc.text")
                } description: {
                    Text(issue)
                } actions: {
                    Button("Retry") { retry += 1 }
                        .buttonStyle(.bordered)
                }
            } else if let article = displayedArticle {
                articleWebView(article)
            } else {
                ProgressView("Loading article")
                    .foregroundStyle(theme.muted)
            }
        }
        .font(.inter(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sensoryFeedback(.impact(weight: .light), trigger: readerFeedback)
    }

    private func articleWebView(_ article: Article) -> some View {
        ReaderWebView(
            article: article, offline: !offline.isOnline, textSize: textSize, font: settings.font,
            lineSpacing: settings.lineSpacing, column: settings.column,
            position: position, progress: progress, store: offline,
            selected: article.summary.id == entry.id, next: nextEntry,
            nextLabel: nextFolder.map { "Next folder · \($0.title)" } ?? "Up next",
            onPull: { state in
                if state == .ready, pull != .ready { thresholdFeedback += 1 }
                pull = state
            },
            advance: { pulled in
                if stories.selection == article.summary.id { move(by: 1, pull: pulled) }
            },
            highlights: highlights.highlights(for: article.summary.id),
            services: offline.isOnline ? services : ReaderServices(),
            passageAction: perform, editNote: { editor = highlights.target($0, in: entry.id) },
            removeHighlight: requestRemoval,
            highlightError: { highlightingIssue = $0 },
            openLink: { link = BrowserLink(url: $0) },
            onError: {
                guard stories.selection == article.summary.id else { return }
                self.article = nil
                issue = "Paper could not display this article."
            },
            passage: passage
        )
        #if DEBUG && targetEnvironment(simulator)
        .onTestState { if readerTestState != $0 { readerTestState = $0 } }
        #endif
        .allowsHitTesting(article.summary.id == entry.id)
        .overlay(alignment: .bottom) {
            if pull != .idle, let next = nextEntry {
                Label(pull == .ready ? "Release for \(next.headline)" : "Pull up for \(next.headline)",
                      systemImage: pull == .ready ? "arrow.up.circle.fill" : "arrow.up")
                    .font(.inter(13, .semibold))
                    .foregroundStyle(pull == .ready ? theme.signal : theme.muted)
                    .lineLimit(2)
                    .offset(y: pull == .ready || reduceMotion ? 0 : 6)
                    .animation(reduceMotion ? nil : .spring(duration: 0.25, bounce: 0.28), value: pull)
                    .padding(12)
                    .background(theme.readerBackground)
                    .allowsHitTesting(false)
            }
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: thresholdFeedback)
    }

    private var readerWithControls: some View {
        readerContent
            .toolbar {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    focusButton
                    moreMenu
                }
            }
            .toolbarBackground(theme.readerBackground, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            .fullScreenCover(item: $link) { link in
                SafariSheet(url: link.url)
                    .ignoresSafeArea()
            }
            .overlay(alignment: .bottom) {
                if let highlightUndo { undoToast(highlightUndo) }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) { readerStatus }
            .overlay(alignment: .bottomTrailing) {
                #if DEBUG && targetEnvironment(simulator)
                if PaperAPI.hasSimulatorFixtures {
                    VStack {
                        Text(readerTestState).accessibilityIdentifier("reader-test-state")
                        if let id = highlights.testLastClientID {
                            Text(id.uuidString).accessibilityIdentifier("reader-test-client-id")
                        }
                    }
                    .font(.system(size: 1))
                    .foregroundStyle(theme.readerBackground)
                    .allowsHitTesting(false)
                }
                #endif
            }
    }

    @ViewBuilder
    private var readerStatus: some View {
        if let fullTextIssue {
            HStack {
                Text(fullTextIssue).foregroundStyle(theme.muted)
                Spacer()
                Button("Retry") { requestFullText(refresh: true) }
                    .disabled(!offline.isOnline || extraction != nil)
                Button("Dismiss", systemImage: "xmark") { self.fullTextIssue = nil }
                    .labelStyle(.iconOnly)
            }
            .font(.inter(13))
            .padding(12)
            .background(theme.panel)
        }
        if let actionStatus {
            HStack {
                Text(actionStatus)
                Spacer()
                Button("Dismiss", systemImage: "xmark") { self.actionStatus = nil }.labelStyle(.iconOnly)
            }
            .font(.inter(14))
            .padding(12)
            .background(theme.panel)
        }
        if let kirbyStatus {
            HStack {
                Text(kirbyStatus)
                Spacer()
                if let kirbyURL { Link("Open Kirby", destination: kirbyURL) }
                Button("Dismiss", systemImage: "xmark") { self.kirbyStatus = nil }.labelStyle(.iconOnly)
            }
            .font(.inter(14))
            .padding(12)
            .background(theme.panel)
        }
        if let message = highlights.issue(for: entry.id) {
            highlightStatus(message)
        }
    }

    private var readerWithAlerts: some View {
        readerWithControls
            .task(id: scenePhase == .active ? entry.id : nil) {
                if scenePhase == .active { await highlights.refresh(entryId: entry.id, api: api, onExpired: onExpired) }
            }
            .alert("Highlight", isPresented: Binding(
                get: { highlightingIssue != nil }, set: { if !$0 { highlightingIssue = nil } }
            )) {
                Button("OK") { highlightingIssue = nil }
            } message: {
                Text(highlightingIssue ?? "")
            }
            .alert("Remove highlight and its notes?", isPresented: Binding(
                get: { removeWithNotes != nil }, set: { if !$0 { removeWithNotes = nil } }
            )) {
                Button("Remove", role: .destructive) {
                    if let id = removeWithNotes { removeHighlight(id) }
                    removeWithNotes = nil
                }
                Button("Cancel", role: .cancel) { removeWithNotes = nil }
            }
            .alert("Discard the pending highlight change?", isPresented: $confirmingCancel) {
                Button("Discard change", role: .destructive) {
                    highlights.cancelFailedChange(for: entry.id)
                    Task { await highlights.refresh(entryId: entry.id, api: api, onExpired: onExpired) }
                }
                Button("Keep change", role: .cancel) {}
            }
    }

    private var reader: some View {
        readerWithAlerts
            .onChange(of: entry.id) {
                editor = nil
                export = nil
                discussion = nil
                actionRequest = nil
                actionStatus = nil
                reportTarget = nil
                showingLabels = false
                kirbyRequest = nil
                kirbyStatus = nil
                kirbyURL = nil
                extraction = nil
                fullTextIssue = nil
                showingFeed = false
                link = nil
                highlightUndo = nil
                removeWithNotes = nil
                highlightingIssue = nil
                confirmingCancel = false
                #if DEBUG && targetEnvironment(simulator)
                readerTestState = ""
                #endif
                pull = .idle
                progress.fraction = 0
                autoReadHandled = nil
            }
            .onDisappear { buffer.retain([]) }
            .task(id: automaticTarget) {
                guard let target = automaticTarget else { return }
                do { try await Task.sleep(for: .milliseconds(120)) } catch { return }
                let learned = target.mode == .auto ? await offline.learnedFullText(for: entry.feedId) : false
                guard !Task.isCancelled, target == automaticTarget, extraction == nil,
                      target.mode.shouldFetch(learned: learned || settings.learnedFullText(for: entry.feedId)),
                      settings.beginAutomaticFullText(for: entry.id) else { return }
                requestFullText(automatic: true)
            }
            .task(id: extraction) {
                if let extraction { await loadFullText(extraction) }
            }
            .task(id: neighbors) {
                let ids = neighbors
                buffer.retain(Set(ids.adjacent + [ids.current]))
                do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
                if ids.next == nil, stories.hasMore, !stories.loading {
                    await stories.load(api: api, offline: offline, filter: filter, replacing: false, onExpired: onExpired)
                }
                for id in ids.adjacent {
                    guard !Task.isCancelled else { return }
                    _ = try? await buffer.load(id, api: api, offline: offline, prefetch: true)
                }
            }
            .task(id: Load(id: entry.id, retry: retry)) {
                issue = nil
                do {
                    if article == nil, let initialArticle { buffer.replace(initialArticle) }
                    var loaded = try await buffer.load(entry.id, api: api, offline: offline)
                    try Task.checkCancellation()
                    // Older downloads predate the kind field. Use the live list when available.
                    if loaded.summary.kind == nil { loaded.summary.kind = entry.kind }
                    let saved = await offline.readingPosition(entry, article: loaded.summary)
                    try Task.checkCancellation()
                    position = saved
                    if passage?.body == .feed { showingFeed = loaded.feedBody != nil }
                    article = loaded
                } catch PaperError.expiredSignIn {
                    if !Task.isCancelled { onExpired() }
                } catch is CancellationError {
                    return
                } catch {
                    guard !Task.isCancelled else { return }
                    if case PaperError.unreachable = error { offline.disconnected() }
                    article = nil
                    issue = error.localizedDescription
                }
            }
            .onChange(of: stories.selected?.read) { wasRead, isRead in
                if wasRead == true, isRead == false, stories.selected?.id == entry.id {
                    autoReadHandled = entry.id
                }
            }
            .task(id: autoReadCheck) {
                guard let check = autoReadCheck else { return }
                autoReadHandled = check.id
                if check.unread && check.automatic {
                    change(.read, automatic: true)
                }
            }
    }

    private struct AutoReadCheck: Equatable {
        let id: String
        let unread: Bool
        let automatic: Bool
    }

    private var autoReadCheck: AutoReadCheck? {
        guard article?.summary.id == entry.id,
              autoReadHandled != entry.id,
              stories.selected?.id == entry.id,
              !stories.updating.contains(entry.id),
              settings.isMarkReadReady || !offline.isOnline else { return nil }
        return AutoReadCheck(id: entry.id, unread: stories.selected?.read == false,
                             automatic: settings.autoMarkRead)
    }

    private struct AutomaticTarget: Equatable {
        let id: String
        let mode: FullTextMode
    }

    private var automaticTarget: AutomaticTarget? {
        guard passage == nil, fullTextAvailable, article?.fullText == false, offline.isOnline, settings.loaded,
              scenePhase == .active else { return nil }
        let mode = settings.fullTextMode(for: entry.feedId)
        return mode == .never ? nil : AutomaticTarget(id: entry.id, mode: mode)
    }

    private struct Extraction: Equatable {
        let token = UUID()
        let id: String
        let refresh: Bool
        let automatic: Bool
    }

    private func requestFullText(refresh: Bool = false, automatic: Bool = false) {
        guard fullTextAvailable, offline.isOnline, extraction == nil, stories.selection == entry.id else { return }
        fullTextIssue = nil
        if article?.fullText == true && !refresh {
            showingFeed = false
        } else {
            extraction = Extraction(id: entry.id, refresh: refresh, automatic: automatic)
        }
    }

    private func loadFullText(_ request: Extraction) async {
        defer { if extraction == request { extraction = nil } }
        guard let source = article, source.summary.id == request.id, !Task.isCancelled else { return }
        do {
            var full = try await Diagnostics.fullFetch { try await api.fullArticle(source, refresh: request.refresh) }
            guard !Task.isCancelled, extraction == request, stories.selection == request.id else { return }
            if let current = article, current.summary.id == request.id {
                full.labels = current.labels
                full.summary.labels = current.summary.labels
            }
            buffer.replace(full)
            article = full
            showingFeed = false
            offline.reachedServer()
            if !request.automatic { await offline.recordManualFullText(full.summary) }
            await offline.recordOpened(full)
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch {
            guard !Task.isCancelled, extraction == request, stories.selection == request.id else { return }
            fullTextIssue = "Couldn't load the full article. \(error.localizedDescription)"
        }
    }

    private var articleBar: some View {
        ColumnBar(reader: true) {
            markRead
            Button(entry.starred ? "Unstar" : "Star", systemImage: entry.starred ? "star.fill" : "star") {
                change(entry.starred ? .unstar : .star)
            }
            .modifier(StarBounce(filled: entry.starred))
            .id(entry.id)
            .foregroundStyle(entry.starred ? theme.accent : theme.muted)
            .keyboardShortcut(shortcut("s"))
            .disabled(updating)
            fullArticleButton
            ReaderAppearanceButton(isPresented: $presentation.showingAppearance, settings: settings,
                                   api: api, onExpired: onExpired)
            Button("Previous article", systemImage: "chevron.up") { move(by: -1) }
                .keyboardShortcut(shortcut("k"))
                .disabled(!stories.hasPrevious)
            Button("Next article", systemImage: "chevron.down") { move(by: 1) }
                .keyboardShortcut(shortcut("j"))
                .disabled((!stories.hasNext && nextFolder == nil) || stories.loading)
            shareButton
        }
        .buttonStyle(ColumnButtonStyle())
        .foregroundStyle(theme.muted)
    }

    private var fullArticleButton: some View {
        let active = displayedArticle?.fullText == true
        let title = extraction != nil ? "Fetching full article" : active ? "Showing full article" : "Full article"
        return Button {
            requestFullText()
        } label: {
            if extraction != nil {
                ProgressView()
            } else {
                Image(systemName: "doc.plaintext")
            }
        }
        .accessibilityLabel(title)
        .accessibilityHint(offline.isOnline ? "" : "Connect to load the full article.")
        .accessibilityIdentifier("reader-full-article")
        .foregroundStyle(active ? theme.signal : theme.muted)
        .buttonStyle(ColumnButtonStyle(active: active))
        .disabled(!fullTextAvailable || active || !offline.isOnline || extraction != nil)
    }

    private var moreMenu: some View {
        Menu("More", systemImage: "ellipsis") {
            safariButton
            exportHighlightsButton
            Button("Labels…", systemImage: "tag") { showingLabels = true }
                .disabled(!offline.isOnline || article?.summary.id != entry.id)
            if offline.isOnline, let article = displayedArticle, article.summary.id == entry.id {
                if article.originalURL != nil {
                    let destinations = services.allSaveDestinations
                    if destinations.count == 1, let destination = destinations.first {
                        Button("Save to \(destination.name)", systemImage: "bookmark") { save(article, to: destination) }
                            .disabled(actionRequest != nil)
                    } else if destinations.count > 1 {
                        Menu("Save to", systemImage: "bookmark") {
                            ForEach(destinations) { destination in
                                Button(destination.name) { save(article, to: destination) }
                            }
                        }.disabled(actionRequest != nil)
                    }
                }
                if services.hasManualWebhook(for: entry.feedId, folderIds: Set(feedFolders.map(\.id))) {
                    Button("Send to webhook", systemImage: "paperplane") { sendWebhook() }
                        .disabled(actionRequest != nil)
                }
                Button("Report a problem…", systemImage: "exclamationmark.bubble") {
                    reportTarget = ReportTarget(article: article)
                }
            }
            if fullTextAvailable { fullTextMenu }
            Button("Copy link", systemImage: "link") {
                if let originalURL { UIPasteboard.general.url = originalURL }
            }
            .disabled(originalURL == nil)
        }
        .accessibilityIdentifier("reader-more")
    }

    private func save(_ article: Article, to destination: ReaderSaveDestination) {
        guard actionRequest == nil else { return }
        let request = UUID()
        let tags = feedFolders.map(\.title)
        actionRequest = request
        actionStatus = "Saving to \(destination.name)…"
        Task {
            defer { if actionRequest == request { actionRequest = nil } }
            do {
                var note: String?
                switch destination {
                case .readwise:
                    try await api.saveToReadwise(url: article.url, title: article.summary.title)
                case let .destination(target):
                    note = try await api.saveToDestination(id: target.id, url: article.url, title: article.summary.title, tags: tags)
                }
                guard actionRequest == request else { return }
                if let note, !note.isEmpty {
                    actionStatus = "Saved to \(destination.name). \(note)"
                } else {
                    actionStatus = "Saved to \(destination.name)"
                }
            } catch PaperError.expiredSignIn {
                if actionRequest == request { actionStatus = nil; onExpired() }
            } catch {
                if actionRequest == request { actionStatus = "Could not save. " + error.localizedDescription }
            }
        }
    }

    private func sendWebhook() {
        guard actionRequest == nil else { return }
        let request = UUID()
        let entryID = entry.id
        actionRequest = request
        actionStatus = "Sending to webhook…"
        Task {
            defer { if actionRequest == request { actionRequest = nil } }
            do {
                let message = try await api.sendToWebhook(entryId: entryID)
                if actionRequest == request { actionStatus = message }
            } catch PaperError.expiredSignIn {
                if actionRequest == request { actionStatus = nil; onExpired() }
            } catch {
                if actionRequest == request { actionStatus = "Could not send to webhook. " + error.localizedDescription }
            }
        }
    }

    private func updateArticleLabels(_ targetEntryId: String, _ labels: [Article.Label]) {
        guard let current = article, current.summary.id == targetEntryId else { return }
        let updated = LabelManagement.applying(labels, to: current)
        article = updated
        buffer.replace(updated)
        Task {
            await offline.updateLabels(labels, for: targetEntryId)
            await onUpdate()
        }
    }

    private var exportHighlightsButton: some View {
        Button("Export highlights", systemImage: "square.and.arrow.up") {
            let rows = highlights.rows(for: entry.id)
            let page = LibraryAnnotationPage(items: rows, parents: [:], next: nil)
            export = AnnotationExport.Request(articleID: entry.id, cached: page, online: false,
                                              changes: HighlightStore.Changes(edits: []))
        }
        .disabled(highlights.rows(for: entry.id).isEmpty)
    }

    private var fullTextMenu: some View {
        Section {
            if displayedArticle?.fullText == true, article?.feedBody != nil {
                Button("Show feed version", systemImage: "doc.plaintext") {
                    fullTextIssue = nil
                    showingFeed = true
                }
                .disabled(!offline.isOnline || extraction != nil)
            }
            Button("Refresh full article", systemImage: "arrow.clockwise") {
                requestFullText(refresh: true)
            }
            .disabled(!offline.isOnline || extraction != nil)
            if !offline.isOnline { Text("Connect to load the full article.") }
            Picker("Full text for this feed", selection: Binding(
                get: { settings.fullTextMode(for: entry.feedId) },
                set: { mode in
                    Task {
                        await settings.set(.fullText(entry.feedId), to: mode.rawValue,
                                           api: api, onExpired: onExpired)
                    }
                }
            )) {
                ForEach(FullTextMode.allCases, id: \.self) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .pickerStyle(.menu)
        }
    }

    private struct Load: Equatable {
        let id: String
        let retry: Int
    }

    private func highlightStatus(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(message).foregroundStyle(theme.muted)
            HStack {
                Button("Retry") {
                    highlights.retryChange(for: entry.id)
                    Task { await highlights.refresh(entryId: entry.id, api: api, onExpired: onExpired) }
                }
                if highlights.hasFailedChange(for: entry.id) {
                    Button("Discard change") { confirmingCancel = true }
                }
            }
            .buttonStyle(.borderless)
            .foregroundStyle(theme.signal)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.panel)
    }

    private func perform(_ action: PassageAction, anchor: PassageAnchor) {
        guard let article = displayedArticle, article.summary.id == entry.id, stories.selection == entry.id else { return }
        switch action {
        case .highlight, .pencil:
            let client = UUID()
            guard highlights.add(anchor, to: entry.id, article: article, clientId: client) else { return }
            Diagnostics.record(action == .pencil ? .highlightCreatedPencil : .highlightCreated)
            if action == .pencil {
                highlightUndo = HighlightUndo(highlightID: client.uuidString, anchor: anchor, added: true)
            }
        case .note:
            editor = highlights.noteTarget(for: anchor, in: article)
        case .discuss:
            guard offline.isOnline, services.discussionConfigured == true else { return }
            discussion = DiscussionTarget(entryId: entry.id, fullText: article.fullText, quote: anchor.quote.exact)
            Diagnostics.record(.discussOpened)
        case .kirby:
            guard offline.isOnline, services.kirbyConfigured == true, kirbyRequest == nil else { return }
            let request = UUID()
            kirbyRequest = request
            kirbyStatus = "Creating Kirby draft"
            kirbyURL = nil
            Task {
                defer { if kirbyRequest == request { kirbyRequest = nil } }
                do {
                    let url = try await api.createKirbyNote(title: article.summary.title, sourceUrl: article.url,
                                                          quote: anchor.quote.exact)
                    guard kirbyRequest == request else { return }
                    Diagnostics.record(.kirbyNoteCreated)
                    kirbyURL = url
                    kirbyStatus = "Kirby note draft created"
                } catch PaperError.expiredSignIn {
                    if !Task.isCancelled, kirbyRequest == request { onExpired() }
                } catch is CancellationError {
                    return
                } catch {
                    if !Task.isCancelled, kirbyRequest == request {
                        kirbyStatus = "Couldn't create Kirby note. " + error.localizedDescription
                    }
                }
            }
        }
    }

    private func requestRemoval(_ id: String) {
        guard article?.summary.id == entry.id, stories.selection == entry.id else { return }
        if highlights.hasNotes(highlight: id, in: entry.id) { removeWithNotes = id }
        else { removeHighlight(id, offerUndo: true) }
    }

    private func removeHighlight(_ id: String, offerUndo: Bool = false) {
        let anchor = highlights.highlights(for: entry.id).first { $0.id == id }?.anchor
        guard highlights.remove(id, from: entry.id) else { return }
        Diagnostics.record(.highlightRemoved)
        if offerUndo, let anchor {
            highlightUndo = HighlightUndo(highlightID: id, anchor: anchor)
        }
    }

    private func undoToast(_ removal: HighlightUndo) -> some View {
        HStack(spacing: 12) {
            Text(removal.added ? "Highlighted" : "Highlight removed")
            Button {
                if removal.added {
                    requestRemoval(removal.highlightID)
                    highlightUndo = nil
                } else if highlights.undoRemoval(removal.highlightID, anchor: removal.anchor, in: entry.id) {
                    highlightUndo = nil
                }
            } label: {
                Text("Undo")
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .foregroundStyle(theme.signal)
            .accessibilityIdentifier("reader-undo-highlight")
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
        .background(theme.panel, in: .capsule)
        .overlay { Capsule().strokeBorder(theme.line) }
        .padding(.bottom, 12)
        .modifier(ReceiptTransition())
        .task(id: removal.id) {
            do { try await Task.sleep(for: .seconds(15)) }
            catch { return }
            if highlightUndo?.id == removal.id { highlightUndo = nil }
        }
    }

    private var focusButton: some View {
        Button(focused ? "Exit Focus" : "Focus",
               systemImage: focused ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
            toggleFocus()
        }
        .keyboardShortcut(shortcut("f"))
        .accessibilityIdentifier("reader-focus")
    }

    private var shareButton: some View {
        Button("Share article", systemImage: "square.and.arrow.up") {
            Diagnostics.record(.shareUsed)
            if let original = originalURL { presentation.share = BrowserLink(url: original) }
        }
        .disabled(originalURL == nil)
    }

    private var safariButton: some View {
        Button("Open in Safari", systemImage: "safari") {
            Diagnostics.record(.openedInSafari)
            if let original = originalURL { openURL(original) }
        }
        .keyboardShortcut(shortcut("o"))
        .disabled(originalURL == nil)
    }

    private var markRead: some View {
        let current = stories.selected ?? entry
        return Button(current.readActionTitle, systemImage: current.readSymbol) {
            change(current.read ? .unread : .read)
        }
        .id(current.read)
        .keyboardShortcut(shortcut("m"))
        .disabled(updating || stories.markingAll)
    }

    private func shortcut(_ key: KeyEquivalent) -> KeyboardShortcut? {
        stories.searchPresented ? nil : KeyboardShortcut(key, modifiers: [])
    }

    private func move(by step: Int, pull: Bool = false) {
        Diagnostics.record(pull ? .pullToNext : step > 0 ? .nextButton : .previousButton)
        if step > 0, let nextFolder, let openFolder {
            openFolder(nextFolder)
            folderNotice = nextFolder.title
            return
        }
        folderNotice = nil
        Task { await stories.move(by: step, api: api, offline: offline, filter: filter, onExpired: onExpired) }
    }

    private func change(_ operation: ArticleOperation, automatic: Bool = false) {
        guard let entry = stories.selected, entry.id == self.entry.id else { return }
        if !automatic, operation == .unread { autoReadHandled = entry.id }
        Task {
            guard await stories.update(entry, operation: operation, api: api, offline: offline, onExpired: onExpired)
            else { return }
            Diagnostics.changed(operation, automatic: automatic)
            if !automatic { readerFeedback += 1 }
            if offline.supported != true { await onUpdate() }
        }
    }
}

private struct HighlightUndo: Identifiable {
    let id = UUID()
    let highlightID: String
    let anchor: PassageAnchor
    var added = false
}

struct BrowserLink: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ActivitySheet: UIViewControllerRepresentable {
    let url: URL
    var text: String? = nil
    var onComplete: (@MainActor @Sendable () -> Void)? = nil

    func makeUIViewController(context: Context) -> UIActivityViewController {
        var items: [Any] = [url]
        if let text { items.append(text) }
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let onComplete {
            controller.completionWithItemsHandler = { _, completed, _, error in
                guard completed, error == nil else { return }
                Task { @MainActor in onComplete() }
            }
        }
        return controller
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

struct SafariSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
