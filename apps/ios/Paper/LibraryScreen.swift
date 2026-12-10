import SwiftUI
import UIKit

struct LibraryScreen: View {
    @Environment(\.paperTheme) private var theme
    @State private var stream: Stream? = .all
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic
    @State private var setInitialColumns = false
    @State private var compactColumn: NavigationSplitViewColumn = .content
    @State private var selectedEntry: String?
    @State private var detail: Entry?

    let model: LibraryModel
    let showSettings: @MainActor () -> Void
    let onExpired: @MainActor () -> Void

    var body: some View {
        GeometryReader { geometry in
            library(width: geometry.size.width)
        }
    }

    private func library(width: CGFloat) -> some View {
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
            .background {
                if width >= 900 {
                    InitialColumnVisibility { splitView in
                        guard !setInitialColumns else { return }
                        setInitialColumns = true
                        columnVisibility = .doubleColumn
                        UIView.performWithoutAnimation { splitView?.hide(.primary) }
                    }
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu {
                        Button("Refresh feeds", systemImage: "arrow.clockwise") { Task { await refresh() } }
                        Button("Settings", systemImage: "gearshape", action: showSettings)
                    } label: {
                        Label("Library options", systemImage: "ellipsis")
                    }
                }
            }
        } detail: {
            detailColumn
                .onGeometryChange(for: Bool.self) { $0.size.width > 0 && width < 900 } action: { hasLayout in
                    guard hasLayout, !setInitialColumns else { return }
                    setInitialColumns = true
                    columnVisibility = .doubleColumn
                }
        }
        .navigationSplitViewStyle(.balanced)
        .background(theme.bg.ignoresSafeArea())
        .onChange(of: stream) {
            selectedEntry = nil
            detail = nil
            compactColumn = .content
            if width < 900 { columnVisibility = .doubleColumn }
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
                            let destination = Stream.category(folder.id)
                            FolderRow(folder: folder, selected: stream == destination) {
                                sidebarLink(folder.title, to: destination, count: folder.unread, showsCount: false) {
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
            .foregroundStyle(theme.faint)
    }

    private func feedRow(_ feed: Feed, nested: Bool = false) -> some View {
        sidebarLink(feed.title, to: .feed(feed.id), count: feed.unread, nested: nested) {
            FeedMark(title: feed.title, url: feed.url)
        }
    }

    private func sidebarLink<Mark: View>(
        _ title: String, to destination: Stream, count: Int?, nested: Bool = false, showsCount: Bool = true,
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
                if showsCount { SidebarCount(count: count) }
            }
            .padding(.leading, nested ? 20 : 0)
            .foregroundStyle(theme.ink)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(title)
        .accessibilityValue(countLabel(count, starred: destination == .starred))
        .listRowBackground(stream == destination ? theme.selected : theme.panel)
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
    @State private var expanded = true
    let folder: Folder
    let selected: Bool
    @ViewBuilder let label: () -> Label
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 4) {
            label()
            if !folder.feeds.isEmpty {
                Button {
                    withAnimation { expanded.toggle() }
                } label: {
                    Image(systemName: expanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.faint)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel(expanded ? "Collapse \(folder.title)" : "Expand \(folder.title)")
            }
            SidebarCount(count: folder.unread)
        }
        .tag(Stream.category(folder.id))
        .listRowBackground(selected ? theme.selected : theme.panel)
        if expanded { content() }
    }
}

private struct SidebarCount: View {
    @Environment(\.paperTheme) private var theme
    let count: Int?

    var body: some View {
        if let count, count > 0 {
            Text(count, format: .number)
                .font(.inter(12, .semibold, relativeTo: .caption))
                .monospacedDigit()
                .foregroundStyle(theme.faint)
                .accessibilityHidden(true)
        }
    }
}

private func countLabel(_ count: Int?, starred: Bool = false) -> String {
    guard let count else { return "" }
    return starred ? "\(count) starred" : "\(count) unread"
}
