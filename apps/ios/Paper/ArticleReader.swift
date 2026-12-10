import SafariServices
import SwiftUI

struct ArticleReader: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.openURL) private var openURL
    @State private var article: Article?
    @State private var issue: String?
    @State private var retry = 0
    @State private var link: BrowserLink?

    let entry: Entry
    let api: PaperAPI
    let stories: StoryListModel
    let filter: StoryFilter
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
                ReaderWebView(article: article) { url in
                    link = BrowserLink(url: url)
                } onError: {
                    issue = "Paper could not display this article."
                }
                .id(retry)
            } else {
                ProgressView("Loading article")
            }
        }
        .font(.inter(14))
        .foregroundStyle(theme.muted)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button("Previous article", systemImage: "chevron.up") { move(by: -1) }
                    .keyboardShortcut("k", modifiers: [])
                    .disabled(!stories.hasPrevious)
                Button("Next article", systemImage: "chevron.down") { move(by: 1) }
                    .keyboardShortcut("j", modifiers: [])
                    .disabled(!stories.hasNext || stories.loading)
                Button(focused ? "Exit Focus" : "Focus", systemImage: focused ? "rectangle.split.2x1" : "rectangle") {
                    toggleFocus()
                }
                .keyboardShortcut("f", modifiers: [])
                .accessibilityIdentifier("reader-focus")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button(entry.starred ? "Unstar" : "Star", systemImage: entry.starred ? "star.fill" : "star") {
                    change(entry.starred ? .unstar : .star)
                }
                .keyboardShortcut("s", modifiers: [])
                .disabled(updating)
                Button(entry.read ? "Mark unread" : "Mark read", systemImage: entry.read ? "circle.fill" : "circle") {
                    change(entry.read ? .unread : .read)
                }
                .keyboardShortcut("m", modifiers: [])
                .disabled(updating)
                if let original = article?.originalURL {
                    Button("Open original in Safari", systemImage: "safari") { openURL(original) }
                        .keyboardShortcut("o", modifiers: [])
                    ShareLink(item: original, subject: Text(entry.headline)) {
                        Label("Share article", systemImage: "square.and.arrow.up")
                    }
                }
            }
        }
        .toolbarBackground(theme.panelStrong, for: .navigationBar)
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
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
