import SwiftUI

struct LibraryScreen: View {
    @Environment(\.paperTheme) private var theme
    @State private var stream: Stream? = .all
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var compactColumn: NavigationSplitViewColumn = .sidebar
    @State private var selectedEntry: String?
    @State private var detail: Entry?

    let model: LibraryModel
    let showSettings: @MainActor () -> Void
    let onExpired: @MainActor () -> Void

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility, preferredCompactColumn: $compactColumn) {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 300)
        } content: {
            let active = stream ?? .all
            StoryList(
                api: model.api, stream: active,
                title: model.navigation?.title(for: active) ?? "All",
                selection: $selectedEntry, detail: $detail,
                onExpired: onExpired, onUpdate: refresh
            )
            .id(active)
            .navigationSplitViewColumnWidth(min: 300, ideal: 356, max: 430)
        } detail: {
            detailColumn
        }
        .navigationSplitViewStyle(.balanced)
        .background(theme.bg.ignoresSafeArea())
        .onChange(of: stream) {
            selectedEntry = nil
            detail = nil
        }
        .task { await refresh() }
    }

    private var sidebar: some View {
        List(selection: $stream) {
            Section {
                sidebarLink("All", to: .all, count: model.navigation?.unread) {
                    Image(systemName: "tray")
                }
                sidebarLink("Starred", to: .starred, count: model.navigation?.starred) {
                    Image(systemName: "star")
                }
            }
            if let navigation = model.navigation {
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
                            FolderRow(folder: folder) {
                                ForEach(folder.feeds) { feed in feedRow(feed) }
                            }
                            .listRowBackground(theme.bg)
                        }
                        ForEach(navigation.uncategorized) { feed in feedRow(feed) }
                    } header: {
                        sectionTitle("Sources")
                    }
                }
            } else if model.navigationError == nil {
                ProgressView("Loading feeds")
                    .listRowBackground(theme.bg)
            }

            if let error = model.navigationError {
                Section {
                    Text(error)
                        .font(.inter(13, relativeTo: .footnote))
                        .foregroundStyle(theme.signal)
                    Button("Retry") { Task { await refresh() } }
                }
                .listRowBackground(theme.bg)
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .background(theme.bg.ignoresSafeArea())
        .scrollEdgeEffectStyle(.hard, for: .all)
        .navigationTitle("Library")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text("Library").font(.inter(17, .bold, relativeTo: .headline))
                    .accessibilityAddTraits(.isHeader)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Refresh feeds", systemImage: "arrow.clockwise") { Task { await refresh() } }
                    Button("Settings", systemImage: "gearshape", action: showSettings)
                } label: {
                    Label("Library options", systemImage: "ellipsis")
                }
            }
        }
        .refreshable { await refresh() }
    }

    private func sectionTitle(_ title: String) -> some View {
        Text(title)
            .font(.inter(12, .semibold, relativeTo: .caption))
            .foregroundStyle(theme.muted)
    }

    private func feedRow(_ feed: Feed) -> some View {
        sidebarLink(feed.title, to: .feed(feed.id), count: feed.unread) {
            FeedMark(title: feed.title, url: feed.url)
        }
    }

    private func sidebarLink<Mark: View>(
        _ title: String, to destination: Stream, count: Int?, @ViewBuilder mark: () -> Mark
    ) -> some View {
        NavigationLink(value: destination) {
            HStack(spacing: 8) {
                mark()
                    .frame(minWidth: 21)
                    .accessibilityHidden(true)
                Text(title)
                    .font(.inter(14, stream == destination ? .semibold : .regular))
                Spacer(minLength: 4)
                if let count, count > 0 {
                    Text(count, format: .number)
                        .font(.inter(12, .semibold, relativeTo: .caption))
                        .monospacedDigit()
                        .foregroundStyle(theme.muted)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(theme.ink)
        }
        .accessibilityLabel(title)
        .accessibilityValue(countLabel(count, starred: destination == .starred))
        .listRowBackground(stream == destination ? theme.selected : theme.bg)
    }

    private var detailColumn: some View {
        Group {
            if let detail {
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        Text(detail.feedTitle)
                            .font(.inter(13, .semibold, relativeTo: .subheadline))
                            .foregroundStyle(theme.muted)
                        Text(detail.headline)
                            .font(.literata(30))
                            .accessibilityAddTraits(.isHeader)
                        if !detail.excerpt.isEmpty {
                            Text(detail.excerpt)
                                .font(.literata(18, relativeTo: .body))
                        }
                    }
                    .foregroundStyle(theme.ink)
                    .frame(maxWidth: 540, alignment: .leading)
                    .padding(28)
                    .frame(maxWidth: .infinity)
                }
                .scrollEdgeEffectStyle(.hard, for: .all)
            } else {
                ContentUnavailableView("Select an article", systemImage: "doc.text")
                    .font(.inter(16))
                    .foregroundStyle(theme.muted)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.panelStrong.ignoresSafeArea())
        .navigationTitle("Article")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func refresh() async {
        await model.refresh(onExpired: onExpired)
    }
}

private struct FolderRow<Content: View>: View {
    @Environment(\.paperTheme) private var theme
    @State private var expanded = true
    let folder: Folder
    @ViewBuilder let content: () -> Content

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            content()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "folder")
                    .accessibilityHidden(true)
                Text(folder.title)
                    .font(.inter(14, .semibold))
                Spacer(minLength: 4)
                if folder.unread > 0 {
                    Text(folder.unread, format: .number)
                        .font(.inter(12, .semibold, relativeTo: .caption))
                        .monospacedDigit()
                        .foregroundStyle(theme.muted)
                        .accessibilityHidden(true)
                }
            }
            .foregroundStyle(theme.ink)
            .accessibilityLabel(folder.title)
            .accessibilityValue(countLabel(folder.unread))
        }
    }
}

private func countLabel(_ count: Int?, starred: Bool = false) -> String {
    guard let count else { return "" }
    return starred ? "\(count) starred" : "\(count) unread"
}
