import SwiftUI
import UIKit

struct PulseDetail: View {
    @Environment(\.paperTheme) private var theme
    @State private var showingStoryChoice = false
    @State private var showingMerge = false
    @State private var browserLink: BrowserLink?

    let collectionID: String
    let model: LibraryModel
    @Bindable var library: PulseLibraryModel
    let showToast: Bool
    let openEntry: (String) -> Void
    let onClose: (String) -> Void
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void

    private var online: Bool { model.offline.isOnline }
    private var collection: PulseCollection? { library.collection(id: collectionID) }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if let collection {
                    collectionContent(collection)
                } else if library.payload == nil && library.issue == nil {
                    ProgressView("Loading collection")
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    ContentUnavailableView {
                        Label("Collection unavailable", systemImage: "waveform.path.ecg")
                    } description: {
                        Text(library.issue ?? "This collection is no longer available.")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .task(id: collectionID) {
                if library.payload == nil && !library.loading {
                    await library.refresh(model: model, onExpired: onExpired)
                }
                if library.payload != nil {
                    await library.beginVisit(collectionID: collectionID, model: model, onExpired: onExpired)
                }
            }

            if showToast, let toast = library.toast {
                PulseToastBar(
                    toast: toast,
                    busy: library.undoing || library.markingRead,
                    online: online,
                    undo: { Task { await library.undoToast(model: model, onExpired: onExpired, onUpdate: onUpdate) } },
                    dismiss: { library.toast = nil }
                )
            }
        }
        .background(theme.readerBackground.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let collection {
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button {
                        showingStoryChoice = true
                    } label: {
                        Label(
                            collection.isFollowed ? "Following" : "Story options",
                            systemImage: collection.isFollowed ? "bell.fill" : "bell"
                        )
                    }
                    .disabled(!online)
                    .accessibilityIdentifier("pulse-story-choice")

                    Menu("More", systemImage: "ellipsis.circle") {
                        Button("Merge into another collection", systemImage: "arrow.triangle.merge") {
                            showingMerge = true
                        }
                        .disabled(!online || library.payload == nil)

                        Button("Flag as not useful", systemImage: "eye.slash", role: .destructive) {
                            Task {
                                let saved = await library.submitFeedback(
                                    action: .notUseful,
                                    clusterID: collection.id,
                                    model: model,
                                    onExpired: onExpired
                                )
                                if saved { onClose(collection.id) }
                            }
                        }
                        .disabled(!online)
                    }
                    .accessibilityIdentifier("pulse-detail-more")
                }
            }
        }
        .sheet(isPresented: $showingStoryChoice) {
            if let collection {
                StoryChoiceSheet(collection: collection, online: online) { choice in
                    try await library.setStoryChoice(
                        collectionID: collection.id,
                        choice: choice,
                        model: model,
                        onExpired: onExpired
                    )
                    if choice?.isHidden == true {
                        onClose(collection.id)
                    }
                }
            }
        }
        .sheet(isPresented: $showingMerge) {
            if let collection, let payload = library.payload {
                PulseMergeSheet(merging: collection, payload: payload, online: online) { targetID in
                    let merged = await library.submitFeedback(
                        action: .merge,
                        clusterID: collection.id,
                        targetClusterID: targetID,
                        model: model,
                        onExpired: onExpired
                    )
                    if merged { onClose(collection.id) }
                    return merged
                }
            }
        }
        .fullScreenCover(item: $browserLink) { link in
            SafariSheet(url: link.url)
                .ignoresSafeArea()
        }
    }

    private func collectionContent(_ collection: PulseCollection) -> some View {
        let summariesEnabled = library.payload?.status.enabled == true
        let catchUp = collection.visibleCatchUp(summariesEnabled: summariesEnabled)
        let filteredSources = collection.filteredSources(library.articleFilter)

        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header(collection)

                if !catchUp.latest.isEmpty || !catchUp.background.isEmpty {
                    PulseCatchUpSection(
                        collection: collection,
                        latest: catchUp.latest,
                        background: catchUp.background,
                        onOpenEntry: openEntry
                    )
                }

                if library.discussionConfigured, online, let revision = collection.questionsRevision, !revision.isEmpty {
                    PulseQuestions(
                        collection: collection,
                        revision: revision,
                        api: model.api,
                        offline: model.offline,
                        onOpenEntry: openEntry,
                        onExpired: onExpired
                    )
                }

                coverageSection(collection, sources: filteredSources)
            }
            .frame(maxWidth: 720, alignment: .leading)
            .padding(.horizontal, 24)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity)
        }
        .refreshable {
            await library.refresh(model: model, onExpired: onExpired)
        }
    }

    private func header(_ collection: PulseCollection) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if collection.isFollowed {
                Text(collection.active ? "Following" : "Following · Quiet")
                    .font(.inter(12, .semibold, relativeTo: .caption))
                    .foregroundStyle(theme.signal)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(theme.soft, in: Capsule())
            }

            Text(collection.headline)
                .font(.inter(24, .semibold, relativeTo: .title2))
                .tracking(-0.3)
                .foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)

            if !collection.scope.isEmpty {
                Text(collection.scope)
                    .font(.inter(15, relativeTo: .subheadline))
                    .foregroundStyle(theme.muted)
            }

            headerStats(collection)

            HStack(spacing: 10) {
                Button {
                    showingStoryChoice = true
                } label: {
                    Label(
                        collection.isFollowed ? "Following" : "Story options",
                        systemImage: collection.isFollowed ? "bell.fill" : "bell"
                    )
                    .font(.inter(13, .semibold, relativeTo: .footnote))
                }
                .buttonStyle(.bordered)
                .tint(collection.isFollowed ? theme.signal : theme.ink)
                .disabled(!online)

                Button {
                    let ids = collection.unreadSourceIDs
                    Task {
                        await library.markRead(ids: ids, model: model, onExpired: onExpired, onUpdate: onUpdate)
                    }
                } label: {
                    Label(
                        library.markingRead ? "Marking read..." : "Mark \(collection.unreadCount) read",
                        systemImage: "checkmark"
                    )
                    .font(.inter(13, .semibold, relativeTo: .footnote))
                }
                .buttonStyle(.bordered)
                .tint(theme.ink)
                .disabled(!online || library.markingRead || collection.unreadCount == 0)
                .accessibilityIdentifier("pulse-mark-collection-read")
            }
            .padding(.top, 2)
        }
    }

    private func headerStats(_ collection: PulseCollection) -> some View {
        var parts = [
            PulseRules.countLabel(collection.publicationCount, singular: "publication"),
            PulseRules.countLabel(collection.articleCount, singular: "article"),
            "\(collection.unreadCount) unread"
        ]
        if collection.newCount > 0 {
            parts.append("\(collection.newCount) new")
        }
        return Text(parts.joined(separator: " · "))
            .font(.inter(13, relativeTo: .footnote))
            .foregroundStyle(theme.faint)
    }

    private func coverageSection(_ collection: PulseCollection, sources: [PulseSource]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Coverage")
                .font(.inter(16, .semibold, relativeTo: .headline))
                .foregroundStyle(theme.ink)
                .accessibilityAddTraits(.isHeader)

            PaperSegments(
                selection: $library.articleFilter,
                values: PulseArticleFilter.allCases,
                title: { filter in
                    switch filter {
                    case .new: "New (\(collection.newCount))"
                    case .unread: "Unread (\(collection.unreadCount))"
                    case .read: "Read (\(collection.readCount))"
                    case .all: "All (\(collection.articleCount))"
                    }
                },
                label: "Filter coverage articles",
                identifier: "pulse-article-filter",
                sizeToContent: true
            )
            .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 8) {
                let countText: String = {
                    if library.articleFilter == .all {
                        return "\(sources.count) of \(PulseRules.countLabel(collection.articleCount, singular: "article")) · \(PulseRules.countLabel(collection.publicationCount, singular: "publication"))"
                    }
                    return "\(sources.count) \(library.articleFilter.rawValue) of \(PulseRules.countLabel(collection.articleCount, singular: "article")) · \(PulseRules.countLabel(collection.publicationCount, singular: "publication"))"
                }()
                Text(countText)
                    .font(.inter(12, relativeTo: .caption))
                    .foregroundStyle(theme.faint)
                if library.articleFilter != .all {
                    Button("Show all") { library.articleFilter = .all }
                        .font(.inter(12, .semibold, relativeTo: .caption))
                        .foregroundStyle(theme.signal)
                        .buttonStyle(.plain)
                }
            }

            if sources.isEmpty {
                Text(emptyCoverageMessage(for: library.articleFilter))
                    .font(.inter(14, relativeTo: .subheadline))
                    .foregroundStyle(theme.muted)
                    .padding(.vertical, 12)
            } else {
                let lastID = sources.last?.id
                LazyVStack(spacing: 0) {
                    ForEach(sources) { source in
                        PulseSourceRow(
                            source: source,
                            online: online,
                            onOpen: { openEntry(source.id) },
                            onNotSame: {
                                Task {
                                    await library.submitFeedback(
                                        action: .notSame,
                                        clusterID: collection.id,
                                        entryID: source.id,
                                        model: model,
                                        onExpired: onExpired
                                    )
                                }
                            },
                            onOpenOriginal: { url in browserLink = BrowserLink(url: url) }
                        )
                        if source.id != lastID {
                            theme.line.frame(height: 1)
                        }
                    }
                }
                .background(theme.panel, in: .rect(cornerRadius: 14))
                .overlay {
                    RoundedRectangle(cornerRadius: 14).strokeBorder(theme.line)
                }
            }
        }
    }

    private func emptyCoverageMessage(for filter: PulseArticleFilter) -> String {
        switch filter {
        case .new: "No new articles since your last visit."
        case .read: "You have not read any articles in this collection yet."
        case .unread: "You have read every article in this collection."
        case .all: "No articles in this collection."
        }
    }
}

private struct PulseCatchUpSection: View {
    @Environment(\.paperTheme) private var theme
    @State private var latestExpanded = true
    @State private var backgroundExpanded = true
    @State private var showingInfo = false

    let collection: PulseCollection
    let latest: [PulseSummaryLine]
    let background: [PulseSummaryLine]
    let onOpenEntry: (String) -> Void

    private var citationOrder: [String] {
        var ids: [String] = []
        var seen = Set<String>()
        for line in latest + background {
            for id in line.entryIds where seen.insert(id).inserted {
                ids.append(id)
            }
        }
        return ids
    }

    private var articlesByID: [String: PulseSource] {
        Dictionary(collection.sources.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        let order = citationOrder
        let articles = articlesByID

        VStack(alignment: .leading, spacing: 14) {
            if !latest.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    sectionToggle("Latest", expanded: $latestExpanded)
                    if showingInfo { infoNote }
                    if latestExpanded {
                        VStack(alignment: .leading, spacing: 8) {
                            ForEach(Array(latest.enumerated()), id: \.offset) { _, line in
                                HStack(alignment: .firstTextBaseline, spacing: 8) {
                                    RoundedRectangle(cornerRadius: 1)
                                        .fill(theme.accent)
                                        .frame(width: 5, height: 5)
                                        .offset(y: -2)
                                        .accessibilityHidden(true)
                                    Text(attributedLine(line, order: order, articles: articles))
                                        .font(.inter(15, relativeTo: .body))
                                        .foregroundStyle(theme.ink)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }
            }

            if !latest.isEmpty && !background.isEmpty {
                theme.line.frame(height: 1)
            }

            if !background.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    sectionToggle("Background", expanded: $backgroundExpanded)
                    if latest.isEmpty && showingInfo { infoNote }
                    if backgroundExpanded {
                        Text(attributedParagraph(background, order: order, articles: articles))
                            .font(.inter(15, relativeTo: .body))
                            .foregroundStyle(theme.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(16)
        .background(theme.panel, in: .rect(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14).strokeBorder(theme.line)
        }
        .environment(\.openURL, OpenURLAction { url in
            guard url.scheme == "paper-pulse-entry",
                  let entryID = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first(where: { $0.name == "id" })?.value,
                  !entryID.isEmpty else {
                return .systemAction
            }
            onOpenEntry(entryID)
            return .handled
        })
    }

    private func sectionToggle(_ title: String, expanded: Binding<Bool>) -> some View {
        HStack(spacing: 8) {
            Button {
                expanded.wrappedValue.toggle()
            } label: {
                HStack(spacing: 6) {
                    Text(title)
                        .font(.inter(15, .semibold, relativeTo: .headline))
                        .foregroundStyle(theme.ink)
                    Image(systemName: expanded.wrappedValue ? "chevron.down" : "chevron.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(theme.muted)
                }
            }
            .buttonStyle(.plain)

            Spacer(minLength: 8)

            Button {
                showingInfo.toggle()
            } label: {
                Image(systemName: "info.circle")
                    .font(.system(size: 14))
                    .foregroundStyle(theme.muted)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("About \(title)")
        }
    }

    private var infoNote: some View {
        Text("AI wrote this summary using the linked articles.")
            .font(.inter(12, relativeTo: .caption))
            .foregroundStyle(theme.muted)
    }

    private func attributedLine(
        _ line: PulseSummaryLine,
        order: [String],
        articles: [String: PulseSource]
    ) -> AttributedString {
        var result = AttributedString(line.text)
        let validIDs = line.entryIds.filter { articles[$0] != nil }
        for id in validIDs {
            guard let index = order.firstIndex(of: id),
                  let linkURL = citationURL(for: id) else { continue }
            result += AttributedString(" ")
            var citation = AttributedString("[\(index + 1)]")
            citation.link = linkURL
            citation.foregroundColor = theme.signal
            result += citation
        }
        return result
    }

    private func attributedParagraph(
        _ lines: [PulseSummaryLine],
        order: [String],
        articles: [String: PulseSource]
    ) -> AttributedString {
        var result = AttributedString()
        for (index, line) in lines.enumerated() {
            if index > 0 { result += AttributedString(" ") }
            result += attributedLine(line, order: order, articles: articles)
        }
        return result
    }

    private func citationURL(for entryID: String) -> URL? {
        var components = URLComponents()
        components.scheme = "paper-pulse-entry"
        components.host = "open"
        components.queryItems = [URLQueryItem(name: "id", value: entryID)]
        return components.url
    }
}

private struct PulseSourceRow: View {
    @Environment(\.paperTheme) private var theme
    let source: PulseSource
    let online: Bool
    let onOpen: () -> Void
    let onNotSame: () -> Void
    let onOpenOriginal: (URL) -> Void

    private var dotColor: Color {
        if source.isNew { return theme.accent }
        if !source.read { return theme.ink.opacity(0.55) }
        return .clear
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 6))
                    .foregroundStyle(dotColor)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 6) {
                        Text(source.publication)
                            .font(.inter(12, .semibold, relativeTo: .caption))
                            .foregroundStyle(theme.muted)
                        let age = PulseRules.relativeTime(from: source.date)
                        if !age.isEmpty {
                            Text("· \(age)")
                                .font(.inter(12, relativeTo: .caption))
                                .foregroundStyle(theme.faint)
                        }
                        if source.isNew {
                            Text("New")
                                .font(.inter(11, .semibold, relativeTo: .caption2))
                                .foregroundStyle(theme.signal)
                        }
                    }

                    Text(source.title)
                        .font(.inter(15, source.read ? .regular : .semibold, relativeTo: .body))
                        .foregroundStyle(source.read ? theme.muted : theme.ink)
                        .multilineTextAlignment(.leading)

                    if source.isNew, let development = source.development, !development.isEmpty {
                        Text(development)
                            .font(.inter(13, relativeTo: .footnote))
                            .foregroundStyle(theme.muted)
                            .padding(.leading, 8)
                            .overlay(alignment: .leading) {
                                Capsule().fill(theme.accent.opacity(0.7)).frame(width: 2)
                            }
                            .padding(.top, 2)
                    }
                }

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pulse-source-\(source.id)")
        .contextMenu {
            Button("Open article", systemImage: "doc.text", action: onOpen)
            Button("Not this story", systemImage: "minus.circle", role: .destructive, action: onNotSame)
                .disabled(!online)
            if let url = source.originalURL {
                Section {
                    Button("Copy link", systemImage: "link") { UIPasteboard.general.url = url }
                    Button("Open in Safari", systemImage: "safari") { onOpenOriginal(url) }
                }
            }
        }
    }
}

struct PulseToastBar: View {
    @Environment(\.paperTheme) private var theme
    let toast: PulseLibraryModel.Toast
    let busy: Bool
    let online: Bool
    let undo: () -> Void
    let dismiss: () -> Void

    var body: some View {
        HStack {
            Text(toast.message)
                .foregroundStyle(theme.ink)
            Spacer()
            if toast.canUndo {
                Button(action: undo) {
                    Text("Undo")
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityIdentifier("pulse-toast-undo")
                .tint(theme.signal)
                .disabled(busy || !online)
            }
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .foregroundStyle(theme.muted)
        }
        .font(.inter(13))
        .padding(.horizontal, 14)
        .frame(maxWidth: 560, minHeight: 44)
        .background(theme.panelStrong, in: .rect(cornerRadius: 12))
        .overlay { RoundedRectangle(cornerRadius: 12).strokeBorder(theme.line) }
        .padding(.horizontal, 8)
        .padding(.bottom, 6)
        .modifier(ReceiptTransition())
        .task(id: toast.id) {
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            dismiss()
        }
    }
}
