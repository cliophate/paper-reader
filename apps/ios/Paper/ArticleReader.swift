import SafariServices
import SwiftUI

struct ArticleReader: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.openURL) private var openURL
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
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
                ReaderWebView(article: article, settings: settings) { url in
                    link = BrowserLink(url: url)
                } onError: {
                    issue = "Paper could not display this article."
                }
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
