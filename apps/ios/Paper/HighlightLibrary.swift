import SwiftUI

struct HighlightGroup: Identifiable, Sendable {
    struct Highlight: Identifiable, Sendable {
        let id: Int
        let anchor: PassageAnchor
        let notes: [LibraryAnnotation]
        let source: LibraryAnnotation

        var target: NoteTarget {
            NoteTarget(parent: id, anchor: anchor, source: source, notes: notes)
        }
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
                return Highlight(id: id, anchor: anchor, notes: visibleNotes, source: unique[id] ?? sample)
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
                        matching query: String = "", changes: HighlightStore.Changes? = nil) async -> Self {
        var merged = previous ?? page
        if previous != nil { merged.append(page) }
        var visible = merged
        if let changes { visible.items = changes.applying(to: merged.items) }
        return Self(page: merged, groups: HighlightGroup.grouped(visible, matching: query))
    }

    @MainActor
    static func cached(in offline: OfflineLibrary, changes: HighlightStore.Changes? = nil) async -> Self? {
        guard let page: LibraryAnnotationPage = await offline.libraryFeature("highlight-library") else { return nil }
        return await prepare(page, changes: changes)
    }
}

struct HighlightLibrary: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @State private var snapshot: PreparedHighlights?
    @State private var results: SearchResults?
    @State private var feedTitles: [String: String] = [:]
    @State private var search = ""
    @State private var titleVisible = true
    @State private var editor: NoteTarget?
    @State private var export: AnnotationExport.Request?
    @State private var appliedVersion = 0
    @State private var loadedPages = 1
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
        let groups: [HighlightGroup] = displayed?.groups ?? []
        let refresh = Refresh(query: term, active: scenePhase == .active, online: model.offline.isOnline,
                              version: model.highlights.version)
        VStack(spacing: 0) {
            highlightList(groups)
                .refreshable { await load(term: term) }
            ColumnBar {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").accessibilityHidden(true)
                    TextField("Search highlights and notes", text: $search)
                        .font(.inter(15))
                        .foregroundStyle(theme.ink)
                        .frame(minHeight: 44)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("highlight-search")
                    if !search.isEmpty {
                        Button("Clear search", systemImage: "xmark.circle.fill") { search = "" }
                            .frame(width: 44, height: 44)
                    }
                }
                .padding(.leading, 14)
                .frame(minHeight: 44)
                exportButton
                    .frame(width: 44, height: 44)
                    .disabled(groups.isEmpty)
            }
            .buttonStyle(ColumnButtonStyle())
            .foregroundStyle(theme.muted)
        }
        .navigationTitle(titleVisible ? "" : "Highlights")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editor) { NoteEditor(target: $0, store: model.highlights) }
        .sheet(item: $export) { HighlightShareSheet(request: $0, api: model.api, onExpired: onExpired) }
        .onChange(of: term) { loadedPages = 1 }
        .task(id: refresh) { await refreshHighlights() }
    }

    private var exportButton: some View {
        let title: String = term.isEmpty ? "Export highlights" : "Export search results"
        return Button(title, systemImage: "square.and.arrow.up") { share() }
            .accessibilityIdentifier("export-highlights")
    }

    private func highlightList(_ groups: [HighlightGroup]) -> some View {
        List {
            StoryListHeader(title: "Highlights", subtitle: nil, visible: $titleVisible)
            if let issue {
                Text(issue).font(.inter(13, relativeTo: .footnote))
                    .foregroundStyle(theme.muted)
                    .listRowBackground(theme.panel)
            }
            if groups.isEmpty { emptyState }
            ForEach(groups) { group in
                highlightSection(group)
            }
            if let cursor = displayed?.page.next {
                Button("Load more") { Task { await load(term: term, before: cursor) } }
                    .disabled(loading)
                    .listRowBackground(theme.panel)
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .background(theme.panel.ignoresSafeArea())
    }

    @ViewBuilder
    private var emptyState: some View {
        if loading || (snapshot == nil && issue == nil) {
            ProgressView("Loading highlights")
                .listRowBackground(theme.panel)
        } else {
            ContentUnavailableView {
                Label(term.isEmpty ? "No highlights" : "No matches", systemImage: "highlighter")
            } description: {
                if term.isEmpty, snapshot != nil, issue == nil {
                    Text("Select article text and tap Highlight. You can also select text with Apple Pencil.")
                }
            }
            .listRowBackground(theme.panel)
        }
    }

    private func highlightSection(_ group: HighlightGroup) -> some View {
        Section {
            ForEach(group.highlights) { item in
                HighlightRow(item: item, title: group.title, selected: selected == item.id,
                             open: { open(group.id, item.id, item.anchor) },
                             edit: { editor = item.target },
                             export: { share(article: group.id) })
            }
        } header: {
            HighlightGroupHeader(group: group, feed: feedTitles[group.id])
                .listRowInsets(.init())
        }
        .listSectionSeparator(.hidden)
    }

    private func refreshHighlights() async {
        guard scenePhase == .active else { return }
        let query = term
        if snapshot == nil, let cached = await PreparedHighlights.cached(in: model.offline, changes: model.highlights.changes) {
            guard !Task.isCancelled, query == term else { return }
            if snapshot == nil { snapshot = cached }
            await loadFeedTitles(for: cached.groups, searchServer: false)
        }
        let version = model.highlights.version
        if appliedVersion != version || (snapshot == nil && model.highlights.hasPending) {
            let changes = model.highlights.changes
            let page = snapshot?.page ?? LibraryAnnotationPage(items: [], parents: [:], next: nil)
            let updated = await PreparedHighlights.prepare(page, changes: changes)
            guard !Task.isCancelled else { return }
            snapshot = updated
            if let existing = results, existing.term == query {
                let updatedResults = await PreparedHighlights.prepare(existing.highlights.page, matching: query,
                                                                      changes: changes)
                guard !Task.isCancelled else { return }
                results = SearchResults(term: query, highlights: updatedResults)
            }
            appliedVersion = version
        }
        if !query.isEmpty {
            do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
        }
        await load(term: query)
    }

    private struct SearchResults {
        let term: String
        let highlights: PreparedHighlights
    }

    private struct Refresh: Equatable {
        let query: String
        let active: Bool
        let online: Bool
        let version: Int
    }

    private func share(article: String? = nil) {
        guard let page = article == nil ? displayed?.page : (snapshot?.page ?? displayed?.page) else { return }
        export = .init(articleID: article, search: article == nil ? term : "", cached: page,
                       online: model.offline.isOnline, changes: model.highlights.changes)
    }

    private func load(term: String, before: Int? = nil) async {
        guard !Task.isCancelled, self.term == term else { return }
        let current = UUID()
        request = current
        loading = true
        defer { if request == current { loading = false } }
        do {
            guard model.offline.canRequestServer else { throw PaperError.unreachable }
            var result = try await model.api.annotationPage(before: before, matching: term)
            // A note edit should not take the reader back to the first page.
            var pageCount = before == nil ? 1 : loadedPages + 1
            while before == nil, pageCount < loadedPages, let cursor = result.next {
                try Task.checkCancellation()
                result.append(try await model.api.annotationPage(before: cursor, matching: term))
                pageCount += 1
            }
            let previous = before != nil ? displayed?.page : nil
            let prepared = await PreparedHighlights.prepare(result, appendingTo: previous, matching: term,
                                                            changes: model.highlights.changes)
            try Task.checkCancellation()
            guard request == current, self.term == term else { return }
            issue = nil
            loadedPages = pageCount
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
                let fallback = await PreparedHighlights.prepare(cached, matching: term, changes: model.highlights.changes)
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
        if !Task.isCancelled, !titles.isEmpty { await model.offline.saveHighlightFeedTitles(titles) }
    }
}

private struct HighlightRow: View {
    @Environment(\.paperTheme) private var theme
    let item: HighlightGroup.Highlight
    let title: String
    let selected: Bool
    let open: () -> Void
    let edit: () -> Void
    let export: () -> Void

    var body: some View {
        let traits: AccessibilityTraits = selected ? .isSelected : []
        Button(action: open) { passage }
            .buttonStyle(.plain)
            .contextMenu { actions }
            .accessibilityLabel(Text(verbatim: spokenText))
            .accessibilityHint("Opens \(title) at this passage")
            .accessibilityAddTraits(traits)
            .accessibilityIdentifier("library-highlight-\(item.id)")
            .listRowInsets(.init(top: 6, leading: 24, bottom: 6, trailing: 24))
            .listRowBackground(PaperRowBackground(selected: selected))
            .listRowSeparator(.hidden)
    }

    private var spokenText: String {
        let lines: [String] = [item.anchor.quote.exact] + item.notes.map(\.note)
        return lines.joined(separator: ", ")
    }

    private var passage: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.anchor.quote.exact)
                .font(.literata(17, relativeTo: .body))
                .foregroundStyle(theme.ink)
                .padding(.leading, 12)
                .overlay(alignment: .leading) { theme.highlightRule.frame(width: 2.5) }
            ForEach(item.notes, id: \.id) { note in
                Text(note.note)
                    .font(.inter(14, relativeTo: .subheadline))
                    .foregroundStyle(theme.muted)
                    .padding(.leading, 12)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var actions: some View {
        let noteTitle: String = item.notes.isEmpty ? "Add note" : "Edit note"
        Button(noteTitle, systemImage: "note.text", action: edit)
        Button("Export article highlights", systemImage: "square.and.arrow.up", action: export)
    }
}

private struct HighlightGroupHeader: View {
    @Environment(\.paperTheme) private var theme
    let group: HighlightGroup
    let feed: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(group.title)
                .font(.inter(15, .semibold, relativeTo: .headline))
                .foregroundStyle(theme.ink)
            HStack(spacing: 10) {
                if let feed, !feed.isEmpty { Text(feed) }
                if let date = group.date {
                    Text(date, format: .dateTime.month(.abbreviated).day().year())
                        .monospacedDigit()
                }
            }
        }
        .font(.inter(12, relativeTo: .caption))
        .foregroundStyle(theme.muted)
        .textCase(nil)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 24)
        .padding(.top, 16)
        .padding(.bottom, 6)
        .background(theme.panel)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
