import SwiftUI

struct StoryList: View {
    @Environment(\.paperTheme) private var theme
    @State private var search = ""
    @State private var entries: [Entry] = []
    @State private var continuation = ""
    @State private var loading = true
    @State private var loadID = UUID()
    @State private var issue: String?
    @State private var actionIssue: String?
    @State private var updating = false

    let api: PaperAPI
    let stream: Stream
    let title: String
    @Binding var selection: String?
    @Binding var detail: Entry?
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void

    private var query: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        List(selection: $selection) {
            ForEach(entries) { entry in
                NavigationLink(value: entry.id) {
                    StoryRow(entry: entry)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 12)
                }
                .listRowInsets(.init())
                .listRowSeparatorTint(theme.line)
                .listRowBackground(rowBackground(selected: selection == entry.id))
                .swipeActions(edge: .leading, allowsFullSwipe: false) {
                    Button(entry.read ? "Mark unread" : "Mark read", systemImage: entry.read ? "circle.fill" : "checkmark") {
                        Task { await update(entry, operation: entry.read ? .unread : .read) }
                    }
                    .tint(PaperTheme.readAction)
                    .disabled(updating)
                }
                .swipeActions(allowsFullSwipe: false) {
                    Button(entry.starred ? "Unstar" : "Star", systemImage: entry.starred ? "star.slash" : "star") {
                        Task { await update(entry, operation: entry.starred ? .unstar : .star) }
                    }
                    .tint(theme.signal)
                    .disabled(updating)
                }
            }

            if loading {
                ProgressView("Loading articles")
                    .listRowBackground(theme.panel)
            } else if let issue {
                VStack(alignment: .leading, spacing: 10) {
                    Text(issue).foregroundStyle(theme.signal)
                    Button("Retry") { Task { await load(replacing: true) } }
                }
                .listRowBackground(theme.panel)
            } else if !continuation.isEmpty {
                Button("Load more") { Task { await load(replacing: false) } }
                    .disabled(updating)
                    .listRowBackground(theme.panel)
            }
        }
        .overlay {
            if entries.isEmpty && !loading && issue == nil {
                if query.isEmpty {
                    ContentUnavailableView("No articles", systemImage: "tray")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(theme.panel.ignoresSafeArea())
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if api.token == nil {
                Text("This server has no login. Anyone who can reach it can read it.")
                    .font(.inter(12, relativeTo: .footnote))
                    .foregroundStyle(theme.faint)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
                    .background(theme.panelStrong)
            }
        }
        .scrollEdgeEffectStyle(.hard, for: .all)
        .font(.inter(14))
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                Text(title)
                    .font(.inter(17, .bold, relativeTo: .headline))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Button("Refresh articles", systemImage: "arrow.clockwise") {
                    Task { await load(replacing: true) }
                }
                .disabled(loading || updating)
            }
        }
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Search articles")
        .onChange(of: selection) {
            detail = entries.first { $0.id == selection }
        }
        .task(id: query) {
            entries = []
            continuation = ""
            selection = nil
            await load(replacing: true, debounce: !query.isEmpty)
        }
        .refreshable { await load(replacing: true) }
        .alert("Article update failed", isPresented: Binding(
            get: { actionIssue != nil },
            set: { if !$0 { actionIssue = nil } }
        )) {
            Button("OK") { actionIssue = nil }
        } message: {
            Text(actionIssue ?? "")
        }
    }

    private func rowBackground(selected: Bool) -> some View {
        (selected ? theme.selected : theme.panel)
            .overlay(alignment: .leading) {
                if selected { Rectangle().fill(theme.ink).frame(width: 3) }
            }
    }

    private func load(replacing: Bool, debounce: Bool = false) async {
        if !replacing && (loading || continuation.isEmpty) { return }
        let id = UUID()
        let currentQuery = query
        loadID = id
        issue = nil
        loading = true
        defer { if loadID == id { loading = false } }

        do {
            if debounce { try await Task.sleep(for: .milliseconds(250)) }
            let page = try await api.entries(in: stream, matching: currentQuery, after: replacing ? "" : continuation)
            try Task.checkCancellation()
            guard loadID == id, query == currentQuery else { return }
            if replacing { entries = [] }
            var known = Set(entries.map(\.id))
            entries += page.items.filter { known.insert($0.id).inserted }
            continuation = page.continuation
            if let selection {
                detail = entries.first { $0.id == selection }
                if detail == nil { self.selection = nil }
            }
        } catch PaperError.expiredSignIn {
            onExpired()
        } catch is CancellationError {
            return
        } catch {
            if loadID == id { issue = error.localizedDescription }
        }
    }

    private func update(_ entry: Entry, operation: ArticleOperation) async {
        guard !updating else { return }
        updating = true
        defer { updating = false }
        do {
            try await api.update(entry.id, operation: operation)
            await load(replacing: true)
            await onUpdate()
        } catch PaperError.expiredSignIn {
            onExpired()
        } catch is CancellationError {
            return
        } catch {
            actionIssue = error.localizedDescription
        }
    }
}

private struct StoryRow: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.dynamicTypeSize) private var typeSize
    let entry: Entry

    private var age: String {
        let minutes = Int(max(0, Date.now.timeIntervalSince(entry.date)) / 60)
        return switch minutes {
        case ..<60: "\(minutes)m"
        case ..<1_440: "\(minutes / 60)h"
        case ..<10_080: "\(minutes / 1_440)d"
        default: entry.date.formatted(.dateTime.month(.abbreviated).day())
        }
    }

    private var accessibilitySummary: String {
        let age = entry.date.formatted(.relative(presentation: .numeric, unitsStyle: .wide))
        let state = entry.read ? "Read" : "Unread"
        let time = Duration.seconds(entry.readingMinutes * 60).formatted(.units(allowed: [.minutes], width: .wide))
        let summary = "\(entry.headline), \(entry.feedTitle), \(age), \(state), \(time) to read"
        return entry.starred ? "\(summary), Starred" : summary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4)) :
                AnyLayout(HStackLayout(spacing: 8))
            layout {
                HStack(spacing: 6) {
                    if !entry.read {
                        Circle()
                            .fill(theme.signal)
                            .frame(width: 7, height: 7)
                    }
                    FeedMark(title: entry.feedTitle, url: entry.feedUrl)
                    Text(entry.feedTitle)
                        .font(.inter(11, .bold, relativeTo: .caption))
                        .textCase(.uppercase)
                        .tracking(0.35)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                }
                if !typeSize.isAccessibilitySize { Spacer(minLength: 0) }
                Text(age)
                    .font(.inter(11, relativeTo: .caption))
            }
            .foregroundStyle(theme.faint)

            Text(entry.headline)
                .font(.inter(15, entry.read ? .semibold : .bold, relativeTo: .headline))
                .foregroundStyle(theme.ink)
                .lineLimit(typeSize.isAccessibilitySize ? nil : 2)

            if !entry.excerpt.isEmpty {
                Text(entry.excerpt)
                    .font(.inter(13, relativeTo: .subheadline))
                    .foregroundStyle(theme.muted)
                    .lineLimit(typeSize.isAccessibilitySize ? nil : 2)
            }

            HStack(spacing: 8) {
                Text("\(entry.readingMinutes) min")
                if entry.starred {
                    Image(systemName: "star.fill")
                }
            }
            .font(.inter(11, relativeTo: .caption))
            .foregroundStyle(theme.faint)
            .padding(.top, 3)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(accessibilitySummary)
    }
}
