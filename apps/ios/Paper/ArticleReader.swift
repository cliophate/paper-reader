import SafariServices
import SwiftUI
import UIKit

@MainActor
struct ReaderPresentation {
    var showingAppearance = false
    var share: BrowserLink?
    var readerWidth: CGFloat = 0
    var appearanceAnchor = UnitPoint.top
    let appearanceViews = AppearanceViews()
}

// The navigation bar and detail column have separate SwiftUI coordinate spaces.
// Convert the current button at tap time, after any toolbar or split view layout.
@MainActor
final class AppearanceViews {
    weak var button: UIView?
    weak var detail: UIView?

    var anchor: UnitPoint? {
        guard let button, let detail, detail.bounds.width > 0 else { return nil }
        let rect = button.convert(button.bounds, to: detail)
        return UnitPoint(x: rect.midX / detail.bounds.width, y: 0)
    }
}

struct AppearanceMarker: UIViewRepresentable {
    enum Location { case button, detail }

    let views: AppearanceViews
    let location: Location

    func makeUIView(context: Context) -> UIView {
        let marker = UIView()
        marker.isUserInteractionEnabled = false
        return marker
    }

    func updateUIView(_ marker: UIView, context: Context) {
        switch location {
        case .button: views.button = marker
        case .detail: views.detail = marker
        }
    }
}

struct ArticleReader: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("readerTextSize") private var textSize = 19
    @State private var highlightingIssue: String?
    @State private var removeWithNotes: String?
    @State private var confirmingCancel = false
    @State private var readerTestState = ""
    @State private var removedHighlight: RemovedHighlight?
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
    var initialArticle: Article? = nil
    var passage: PassageAnchor? = nil

    private var neighbors: ReaderNeighbors {
        ReaderNeighbors(current: entry.id, previous: stories.neighbor(-1)?.id, next: stories.neighbor(1)?.id)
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

    private var narrow: Bool {
        let width = presentation.readerWidth
        return (width > 0 && width < 550) || horizontalSizeClass == .compact
    }

    var body: some View {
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
                ReaderWebView(
                    article: article, offline: !offline.isOnline, textSize: textSize, font: settings.font,
                    lineSpacing: settings.lineSpacing, column: settings.column,
                    position: position, store: offline,
                    selected: article.summary.id == entry.id, next: stories.neighbor(1),
                    onPull: { state in
                        if state == .ready, pull != .ready { thresholdFeedback += 1 }
                        pull = state
                    },
                    advance: { if stories.selection == article.summary.id { move(by: 1) } },
                    highlights: highlights.highlights(for: article.summary.id),
                    addHighlight: addHighlight, removeHighlight: requestRemoval,
                    highlightError: { highlightingIssue = $0 },
                    onTestState: { if readerTestState != $0 { readerTestState = $0 } },
                    openLink: { link = BrowserLink(url: $0) },
                    onError: {
                        guard stories.selection == article.summary.id else { return }
                        self.article = nil
                        issue = "Paper could not display this article."
                    },
                    passage: passage
                )
                .allowsHitTesting(article.summary.id == entry.id)
                .overlay(alignment: .bottom) {
                    if pull != .idle, let next = stories.neighbor(1) {
                        Label(pull == .ready ? "Release for \(next.headline)" : "Pull up for \(next.headline)",
                              systemImage: pull == .ready ? "arrow.up.circle.fill" : "arrow.up")
                            .font(.inter(13, .semibold))
                            .foregroundStyle(theme.muted)
                            .lineLimit(2)
                            .padding(12)
                            .background(theme.readerBackground)
                            .allowsHitTesting(false)
                    }
                }
                .sensoryFeedback(.impact(weight: .light), trigger: thresholdFeedback)
            } else {
                ProgressView("Loading article")
                    .foregroundStyle(theme.muted)
            }
        }
        .font(.inter(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sensoryFeedback(.impact(weight: .light), trigger: readerFeedback)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Previous article", systemImage: "chevron.up") { move(by: -1) }
                    .keyboardShortcut(shortcut("k"))
                    .disabled(!stories.hasPrevious)
                Button("Next article", systemImage: "chevron.down") { move(by: 1) }
                    .keyboardShortcut(shortcut("j"))
                    .disabled(!stories.hasNext || stories.loading)
                appearanceButton
                Button(entry.starred ? "Unstar" : "Star", systemImage: entry.starred ? "star.fill" : "star") {
                    change(entry.starred ? .unstar : .star)
                }
                .tint(entry.starred ? theme.signal : theme.ink)
                .keyboardShortcut(shortcut("s"))
                .disabled(updating)
                markRead
                if !compactActions { focusButton }
                if !narrow {
                    if fullTextAvailable { fullArticleButton }
                    shareButton
                    safariButton
                }
                if narrow || fullTextAvailable { moreMenu }
            }
        }
        .toolbarBackground(theme.readerBackground, for: .navigationBar)
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        .sheet(item: $link) { link in
            SafariSheet(url: link.url)
                .ignoresSafeArea()
        }
        .overlay(alignment: .bottom) {
            if let removedHighlight { undoToast(removedHighlight) }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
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
            if let message = highlights.issue(for: entry.id) {
                highlightStatus(message)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            #if DEBUG && targetEnvironment(simulator)
            if PaperAPI.simulatorFixtures != nil {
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
        .onChange(of: entry.id) {
            extraction = nil
            fullTextIssue = nil
            showingFeed = false
            link = nil
            removedHighlight = nil
            removeWithNotes = nil
            highlightingIssue = nil
            confirmingCancel = false
            readerTestState = ""
            pull = .idle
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
                if stories.selected?.id == entry.id, stories.selected?.read == false {
                    change(.read, automatic: true)
                }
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
            let full = try await api.fullArticle(source, refresh: request.refresh)
            guard !Task.isCancelled, extraction == request, stories.selection == request.id else { return }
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

    private var fullArticleButton: some View {
        let active = displayedArticle?.fullText == true
        let title = extraction != nil ? "Fetching full article" : active ? "Showing full article" : "Full article"
        return Button {
            requestFullText()
        } label: {
            if extraction != nil && !narrow {
                ProgressView().accessibilityLabel(title)
            } else {
                Label(title, systemImage: extraction != nil ? "hourglass" : active ? "doc.richtext.fill" : "doc.richtext")
            }
        }
        .accessibilityLabel(title)
        .accessibilityHint(offline.isOnline ? "" : "Connect to load the full article.")
        .accessibilityIdentifier("reader-full-article")
        .tint(active ? theme.signal : theme.ink)
        .disabled(active || !offline.isOnline || extraction != nil)
    }

    private var moreMenu: some View {
        let busy = narrow && extraction != nil
        return Menu(busy ? "Fetching full article" : "More", systemImage: busy ? "hourglass" : "ellipsis") {
            if compactActions { focusButton }
            if narrow {
                if fullTextAvailable { fullArticleButton }
                shareButton
                safariButton
            }
            if fullTextAvailable {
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
        }
        .accessibilityIdentifier("reader-more")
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

    private func addHighlight(_ anchor: PassageAnchor) {
        guard article?.summary.id == entry.id, stories.selection == entry.id else { return }
        highlights.add(anchor, to: entry.id)
    }

    private func requestRemoval(_ id: String) {
        guard article?.summary.id == entry.id, stories.selection == entry.id else { return }
        if highlights.hasNotes(highlight: id, in: entry.id) { removeWithNotes = id }
        else { removeHighlight(id, offerUndo: true) }
    }

    private func removeHighlight(_ id: String, offerUndo: Bool = false) {
        let anchor = highlights.highlights(for: entry.id).first { $0.id == id }?.anchor
        if highlights.remove(id, from: entry.id), offerUndo, let anchor {
            removedHighlight = RemovedHighlight(highlightID: id, anchor: anchor)
        }
    }

    private func undoToast(_ removal: RemovedHighlight) -> some View {
        HStack(spacing: 12) {
            Text("Highlight removed")
            Button {
                if highlights.undoRemoval(removal.highlightID, anchor: removal.anchor, in: entry.id) {
                    removedHighlight = nil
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
        .task(id: removal.id) {
            do { try await Task.sleep(for: .seconds(15)) }
            catch { return }
            if removedHighlight?.id == removal.id { removedHighlight = nil }
        }
    }

    private var compactActions: Bool {
        presentation.readerWidth > 0 && presentation.readerWidth < 410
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
            if let original = originalURL { presentation.share = BrowserLink(url: original) }
        }
        .disabled(originalURL == nil)
    }

    private var safariButton: some View {
        Button("Open original in Safari", systemImage: "safari") {
            if let original = originalURL { openURL(original) }
        }
        .keyboardShortcut(shortcut("o"))
        .disabled(originalURL == nil)
    }

    private var appearanceButton: some View {
        Button {
            guard let anchor = presentation.appearanceViews.anchor else { return }
            presentation.appearanceAnchor = anchor
            presentation.showingAppearance = true
        } label: {
            Image(systemName: "textformat.size")
                .background(AppearanceMarker(views: presentation.appearanceViews, location: .button))
        }
        .accessibilityLabel("Appearance")
        .accessibilityIdentifier("reader-appearance")
    }

    private var markRead: some View {
        let current = stories.selected ?? entry
        return Button(current.readActionTitle, systemImage: current.readSymbol) {
            change(current.read ? .unread : .read)
        }
        .id(current.read)
        .keyboardShortcut(shortcut("m"))
        .disabled(updating)
    }

    private func shortcut(_ key: KeyEquivalent) -> KeyboardShortcut? {
        stories.searchPresented ? nil : KeyboardShortcut(key, modifiers: [])
    }

    private func move(by step: Int) {
        Task { await stories.move(by: step, api: api, offline: offline, filter: filter, onExpired: onExpired) }
    }

    private func change(_ operation: ArticleOperation, automatic: Bool = false) {
        guard let entry = stories.selected, entry.id == self.entry.id else { return }
        Task {
            guard await stories.update(entry, operation: operation, api: api, offline: offline, onExpired: onExpired)
            else { return }
            if !automatic { readerFeedback += 1 }
            if offline.supported != true { await onUpdate() }
        }
    }
}

private struct RemovedHighlight: Identifiable {
    let id = UUID()
    let highlightID: String
    let anchor: PassageAnchor
}

struct BrowserLink: Identifiable {
    let url: URL
    var id: URL { url }
}

struct ActivitySheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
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
