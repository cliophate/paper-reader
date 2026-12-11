import SafariServices
import SwiftUI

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
    @State private var showingAppearance = false
    @State private var narrowReader = true
    @State private var article: Article?
    @State private var issue: String?
    @State private var retry = 0
    @State private var link: BrowserLink?

    let entry: Entry
    let api: PaperAPI
    let stories: StoryListModel
    let filter: StoryFilter
    let settings: ReadingSettings
    let highlights: HighlightStore
    let narrowWindow: Bool
    let focused: Bool
    let toggleFocus: () -> Void
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void

    private var updating: Bool { stories.updating.contains(entry.id) }

    var body: some View {
        Group {
            if let issue {
                ContentUnavailableView {
                    Label("Could not open article", systemImage: "doc.text")
                } description: {
                    Text(issue)
                } actions: {
                    Button("Retry") { retry += 1 }
                        .buttonStyle(.bordered)
                }
            } else if let article {
                ReaderWebView(
                    article: article, textSize: textSize, font: settings.font,
                    lineSpacing: settings.lineSpacing, column: settings.column,
                    highlights: highlights.highlights(for: entry.id),
                    addHighlight: addHighlight, removeHighlight: requestRemoval,
                    highlightError: { highlightingIssue = $0 }, onTestState: { readerTestState = $0 },
                    openLink: { link = BrowserLink(url: $0) },
                    onError: { issue = "Paper could not display this article." }
                )
                .id(retry)
            } else {
                ProgressView("Loading article")
                    .foregroundStyle(theme.muted)
            }
        }
        .font(.inter(14))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: Bool.self) { $0.size.width < 550 } action: { narrowReader = $0 }
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Previous article", systemImage: "chevron.up") { move(by: -1) }
                    .keyboardShortcut(shortcut("k"))
                    .disabled(!stories.hasPrevious)
                Button("Next article", systemImage: "chevron.down") { move(by: 1) }
                    .keyboardShortcut(shortcut("j"))
                    .disabled(!stories.hasNext || stories.loading)
            }
            ToolbarSpacer(.fixed, placement: .topBarTrailing)
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Appearance", systemImage: "textformat.size") { showingAppearance = true }
                    .accessibilityIdentifier("reader-appearance")
                Button(focused ? "Exit Focus" : "Focus",
                       systemImage: focused ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                    toggleFocus()
                }
                .keyboardShortcut(shortcut("f"))
                .accessibilityIdentifier("reader-focus")
                Button(entry.starred ? "Unstar" : "Star", systemImage: entry.starred ? "star.fill" : "star") {
                    change(entry.starred ? .unstar : .star)
                }
                .keyboardShortcut(shortcut("s"))
                .disabled(updating)
                if narrowReader || horizontalSizeClass == .compact {
                    Menu("More", systemImage: "ellipsis.circle") { articleActions }
                } else {
                    articleActions
                }
            }
        }
        .toolbarBackground(theme.readerBackground, for: .navigationBar)
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        .sheet(isPresented: $showingAppearance) {
            ReaderAppearance(settings: settings, api: api, onExpired: onExpired)
        }
        .sheet(item: $link) { link in
            SafariSheet(url: link.url)
                .ignoresSafeArea()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let message = highlights.issue(for: entry.id) {
                highlightStatus(message)
            }
        }
        .overlay(alignment: .bottomTrailing) {
            #if DEBUG && targetEnvironment(simulator)
            if PaperAPI.simulatorFixtures != nil {
                Text(readerTestState)
                    .font(.system(size: 1))
                    .foregroundStyle(theme.readerBackground)
                    .accessibilityIdentifier("reader-test-state")
                    .allowsHitTesting(false)
            }
            #endif
        }
        .task(id: scenePhase) {
            if scenePhase == .active { await refreshHighlights() }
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
                Task { await refreshHighlights() }
            }
            Button("Keep change", role: .cancel) {}
        }
        .task(id: retry) {
            issue = nil
            article = nil
            do {
                let loaded = try await api.article(entry.id)
                try Task.checkCancellation()
                article = loaded
                if stories.selected?.id == entry.id, stories.selected?.read == false {
                    change(.read)
                }
            } catch PaperError.expiredSignIn {
                if !Task.isCancelled { onExpired() }
            } catch is CancellationError {
                return
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func highlightStatus(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(message).foregroundStyle(theme.muted)
            HStack {
                Button("Retry") { Task { await refreshHighlights() } }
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

    private func refreshHighlights() async {
        await highlights.sync(api: api, onExpired: onExpired)
        if !Task.isCancelled {
            await highlights.refresh(entryId: entry.id, api: api, onExpired: onExpired)
        }
    }

    private func addHighlight(_ anchor: PassageAnchor) {
        if highlights.add(anchor, to: entry.id) {
            Task { await highlights.sync(api: api, onExpired: onExpired) }
        }
    }

    private func requestRemoval(_ id: String) {
        if highlights.hasNotes(highlight: id, in: entry.id) { removeWithNotes = id }
        else { removeHighlight(id) }
    }

    private func removeHighlight(_ id: String) {
        if highlights.remove(id, from: entry.id) {
            Task { await highlights.sync(api: api, onExpired: onExpired) }
        }
    }

    @ViewBuilder
    private var articleActions: some View {
        let original = article?.originalURL
        Button(entry.read ? "Mark unread" : "Mark read", systemImage: entry.read ? "envelope.badge" : "envelope.open") {
            change(entry.read ? .unread : .read)
        }
        .keyboardShortcut(shortcut("m"))
        .disabled(updating)
        Button("Open original in Safari", systemImage: "safari") {
            if let original { openURL(original) }
        }
        .keyboardShortcut(shortcut("o"))
        .disabled(original == nil)
        ShareLink(items: original.map { [$0] } ?? [], subject: Text(entry.headline)) {
            Label("Share article", systemImage: "square.and.arrow.up")
        }
        .disabled(original == nil)
    }

    private func shortcut(_ key: KeyEquivalent) -> KeyboardShortcut? {
        stories.searchPresented ? nil : KeyboardShortcut(key, modifiers: [])
    }

    private func move(by step: Int) {
        Task { await stories.move(by: step, api: api, filter: filter, onExpired: onExpired) }
    }

    private func change(_ operation: ArticleOperation) {
        Task {
            if await stories.update(entry.id, operation: operation, api: api, onExpired: onExpired) {
                await onUpdate()
            }
        }
    }
}

private struct BrowserLink: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct SafariSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> SFSafariViewController {
        SFSafariViewController(url: url)
    }

    func updateUIViewController(_ controller: SFSafariViewController, context: Context) {}
}
