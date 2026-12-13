import SwiftUI

struct LibraryAnnotation: Codable, Equatable, Sendable {
    let id: Int
    let entryId: String
    let parentId: Int?
    let anchor: PassageAnchor?
    let note: String
    let createdAt: String
    let title: String
    let author: String
    let publishedAt: String
    let url: String?
}

struct LibraryAnnotationPage: Codable, Sendable {
    var items: [LibraryAnnotation]
    var parents: [Int: PassageAnchor]
    var next: Int?

    mutating func append(_ page: Self) {
        items.append(contentsOf: page.items)
        parents.merge(page.parents) { _, latest in latest }
        next = page.next
    }
}

struct HighlightGroup: Identifiable, Sendable {
    struct Highlight: Identifiable, Sendable {
        let id: Int
        let anchor: PassageAnchor
        let notes: [LibraryAnnotation]
    }

    let id: String
    let title: String
    let date: Date?
    let url: String?
    let highlights: [Highlight]

    static func grouped(_ page: LibraryAnnotationPage, matching query: String = "") -> [Self] {
        let term = String(query.prefix(200)).lowercased()
        let unique = Dictionary(page.items.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let rows = unique.values.filter { $0.anchor != nil || $0.parentId != nil }
        return Dictionary(grouping: rows, by: \.entryId).compactMap { entryID, articleRows -> Self? in
            let marks = Dictionary(grouping: articleRows) { $0.parentId ?? $0.id }
            let highlights = marks.keys.sorted(by: >).compactMap { id -> Highlight? in
                guard let items = marks[id], let sample = items.first,
                      let anchor = unique[id]?.anchor ?? page.parents[id] else { return nil }
                let notes = items.filter { $0.parentId != nil }.sorted { $0.id > $1.id }
                let fields = [sample.title, sample.author, anchor.quote.exact]
                let match = term.isEmpty || fields.contains { $0.lowercased().contains(term) }
                let visibleNotes = match ? notes : notes.filter { $0.note.lowercased().contains(term) }
                guard match || !visibleNotes.isEmpty else { return nil }
                return Highlight(id: id, anchor: anchor, notes: visibleNotes)
            }
            guard let newest = highlights.first, let sample = marks[newest.id]?.first else { return nil }
            let date = paperLibraryDate(sample.publishedAt) ?? paperLibraryDate(unique[newest.id]?.createdAt ?? sample.createdAt)
            return Self(id: entryID, title: sample.title, date: date, url: sample.url, highlights: highlights)
        }.sorted { $0.highlights[0].id > $1.highlights[0].id }
    }
}

struct PreparedHighlights: Sendable {
    let page: LibraryAnnotationPage
    let groups: [HighlightGroup]

    @concurrent
    static func prepare(_ page: LibraryAnnotationPage, appendingTo previous: LibraryAnnotationPage? = nil,
                        matching query: String = "") async -> Self {
        var merged = previous ?? page
        if previous != nil { merged.append(page) }
        return Self(page: merged, groups: HighlightGroup.grouped(merged, matching: query))
    }

    @MainActor
    static func cached(in offline: OfflineLibrary) async -> Self? {
        guard let page: LibraryAnnotationPage = await offline.libraryFeature("highlight-library") else { return nil }
        return await prepare(page)
    }
}

struct HighlightLibrary: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @State private var snapshot: PreparedHighlights?
    @State private var results: SearchResults?
    @State private var feedTitles: [String: String] = [:]
    @State private var listSelection: Int?
    @State private var search = ""
    @State private var loading = false
    @State private var issue: String?
    @State private var request = UUID()

    let model: LibraryModel
    let selected: Int?
    let open: (String, Int, PassageAnchor) -> Void
    let onExpired: @MainActor () -> Void

    private var term: String { search.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var displayed: PreparedHighlights? {
        if term.isEmpty { return snapshot }
        return results?.term == term ? results?.highlights : nil
    }

    var body: some View {
        let groups = displayed?.groups ?? []
        List(selection: $listSelection) {
            if let issue {
                Text(issue).font(.inter(13, relativeTo: .footnote))
                    .foregroundStyle(theme.muted)
                    .listRowBackground(theme.panel)
            }

            if groups.isEmpty {
                if loading || (snapshot == nil && issue == nil) {
                    ProgressView("Loading highlights")
                        .listRowBackground(theme.bg)
                } else {
                    ContentUnavailableView {
                        Label(term.isEmpty ? "No highlights" : "No matches", systemImage: "highlighter")
                    } description: {
                        if term.isEmpty, snapshot != nil, issue == nil {
                            Text("Select article text and tap Highlight. You can also select text with Apple Pencil.")
                        }
                    }
                    .listRowBackground(theme.bg)
                }
            }

            ForEach(groups) { group in
                Section {
                    ForEach(group.highlights) { item in
                        NavigationLink(value: item.id) {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(item.anchor.quote.exact)
                                    .font(.literata(17, relativeTo: .body))
                                    .foregroundStyle(theme.ink)
                                ForEach(item.notes, id: \.id) { note in
                                    Text(note.note)
                                        .font(.inter(14, relativeTo: .subheadline))
                                        .foregroundStyle(theme.muted)
                                }
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 6)
                            .contentShape(Rectangle())
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityHint("Opens \(group.title) at this passage")
                        .accessibilityAddTraits(selected == item.id ? [.isSelected] : [])
                        .accessibilityIdentifier("library-highlight-\(item.id)")
                        .listRowBackground(selected == item.id ? theme.selected : theme.panel)
                    }
                } header: {
                    HighlightGroupHeader(group: group, feed: feedTitles[group.id])
                }
            }

            if let cursor = displayed?.page.next {
                Button("Load more") { Task { await load(term: term, before: cursor) } }
                    .disabled(loading)
                    .listRowBackground(theme.panel)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(theme.bg.ignoresSafeArea())
        .navigationTitle("Highlights")
        .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search highlights and notes")
        .onChange(of: listSelection) {
            if let id = listSelection { select(id) }
        }
        .onChange(of: selected, initial: true) { listSelection = selected }
        .refreshable { await load(term: term) }
        .task(id: Refresh(query: term, active: scenePhase == .active, online: model.offline.isOnline)) {
            guard scenePhase == .active else { return }
            let query = term
            if snapshot == nil, let cached = await PreparedHighlights.cached(in: model.offline) {
                guard !Task.isCancelled, query == term else { return }
                if snapshot == nil { snapshot = cached }
                await loadFeedTitles(for: cached.groups, searchServer: false)
            }
            if !query.isEmpty {
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
            }
            await load(term: query)
        }
    }

    private func select(_ id: Int) {
        guard id != selected, let groups = displayed?.groups else { return }
        for group in groups {
            if let highlight = group.highlights.first(where: { $0.id == id }) {
                open(group.id, highlight.id, highlight.anchor)
                return
            }
        }
    }

    private struct SearchResults {
        let term: String
        let highlights: PreparedHighlights
    }

    private struct Refresh: Equatable {
        let query: String
        let active: Bool
        let online: Bool
    }

    private func load(term: String, before: Int? = nil) async {
        guard !Task.isCancelled, self.term == term else { return }
        let current = UUID()
        request = current
        loading = true
        defer { if request == current { loading = false } }
        do {
            guard model.offline.canRequestServer else { throw PaperError.unreachable }
            let result = try await model.api.annotationPage(before: before, matching: term)
            let previous = before != nil ? displayed?.page : nil
            let prepared = await PreparedHighlights.prepare(result, appendingTo: previous)
            try Task.checkCancellation()
            guard request == current, self.term == term else { return }
            issue = nil
            if term.isEmpty {
                snapshot = prepared
                await model.offline.saveLibraryFeature(prepared.page, as: "highlight-library")
            } else {
                results = SearchResults(term: term, highlights: prepared)
            }
            guard !Task.isCancelled, request == current else { return }
            model.offline.reachedServer()
            let ids = Set(result.items.map(\.entryId))
            await loadFeedTitles(for: prepared.groups.filter { ids.contains($0.id) }, searchServer: true)
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch {
            guard !Task.isCancelled, request == current, self.term == term else { return }
            if !term.isEmpty, var cached = snapshot?.page {
                cached.next = nil
                let fallback = await PreparedHighlights.prepare(cached, matching: term)
                guard !Task.isCancelled, request == current, self.term == term else { return }
                results = SearchResults(term: term, highlights: fallback)
            }
            issue = snapshot == nil ? "Couldn't refresh highlights. Pull down to retry."
                : "Couldn't refresh highlights. Showing saved highlights."
        }
    }

    private func loadFeedTitles(for groups: [HighlightGroup], searchServer: Bool) async {
        let saved = await model.offline.highlightFeedTitles(for: groups.map(\.id), navigation: model.navigation)
        guard !Task.isCancelled else { return }
        feedTitles.merge(saved) { _, latest in latest }
        guard searchServer else { return }
        let missing = groups.filter { feedTitles[$0.id] == nil }
        var titles = saved
        do {
            let found = try await model.api.highlightFeedTitles(for: missing)
            try Task.checkCancellation()
            feedTitles.merge(found) { _, latest in latest }
            titles.merge(found) { _, latest in latest }
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
            return
        } catch {}
        if !Task.isCancelled { await model.offline.saveHighlightFeedTitles(titles) }
    }
}

private struct HighlightGroupHeader: View {
    @Environment(\.paperTheme) private var theme
    let group: HighlightGroup
    let feed: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(group.title)
                .font(.literata(18, relativeTo: .headline))
                .foregroundStyle(theme.ink)
            if let feed, !feed.isEmpty {
                Text(feed)
            }
            if let date = group.date {
                Text(date, format: .dateTime.month(.abbreviated).day().year())
            }
        }
        .font(.inter(12, relativeTo: .caption))
        .foregroundStyle(theme.muted)
        .textCase(nil)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
