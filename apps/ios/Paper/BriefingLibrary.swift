import SwiftUI

@Observable @MainActor
final class BriefingLibraryModel {
    private(set) var summaries: [BriefingSummary]?
    private(set) var issue: String?
    @ObservationIgnored private var request = UUID()
    @ObservationIgnored private var updatesDuringRefresh: [String: BriefingSummary]?

    private static let serverPageCap = 50

    var completeUnreadCount: Int? {
        guard let summaries, summaries.count < Self.serverPageCap else { return nil }
        return summaries.count(where: { $0.acknowledgedAt == nil })
    }

    func refresh(model: LibraryModel, onExpired: @MainActor () -> Void) async {
        let current = UUID()
        request = current
        updatesDuringRefresh = [:]
        defer { if request == current { updatesDuringRefresh = nil } }
        if summaries == nil {
            let cached: [BriefingSummary]? = await model.offline.libraryFeature("briefing-library")
            guard !Task.isCancelled, request == current else { return }
            summaries = cached
            if let cached, model.unreadBriefings == 0 {
                model.setUnreadBriefings(cached.count(where: { $0.acknowledgedAt == nil }))
            }
        }
        do {
            guard model.offline.canRequestServer else { throw PaperError.unreachable }
            let response = try await model.api.briefings()
            try Task.checkCancellation()
            guard request == current else { return }
            let items = BriefingSummary.newestFirst(response.map { updatesDuringRefresh?[$0.id] ?? $0 })
            summaries = items
            issue = nil
            if let count = completeUnreadCount {
                model.setUnreadBriefings(count)
            }
            model.offline.reachedServer()
            await model.offline.saveBriefingSummaries(items)
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch {
            guard !Task.isCancelled, request == current else { return }
            if case PaperError.unreachable = error { model.offline.disconnected() }
            issue = summaries == nil ? "Couldn't refresh briefings. Pull down to retry."
                : "Couldn't refresh briefings. Showing saved briefings."
        }
    }

    func update(_ summary: BriefingSummary, offline: OfflineLibrary) async {
        updatesDuringRefresh?[summary.id] = summary
        guard let summaries, summaries.contains(where: { $0.id == summary.id && $0 != summary }) else { return }
        let items = summaries.map { $0.id == summary.id ? summary : $0 }
        self.summaries = items
        await offline.saveBriefingSummaries(items)
    }
}

struct BriefingLibrary: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @State private var titleVisible = true
    @State private var canGenerate = false
    @State private var starting = false
    @State private var job: BriefingJob?
    @State private var generationIssue: String?
    @State private var pollingPaused = false
    @State private var checkJob = 0

    let model: LibraryModel
    let library: BriefingLibraryModel
    let selected: String?
    let open: (BriefingSummary) -> Void
    let onExpired: @MainActor () -> Void

    private var online: Bool { model.offline.isOnline }
    private var running: Bool { job?.status == .running }

    private var briefingList: some View {
        List {
            StoryListHeader(title: "Briefings", subtitle: nil, visible: $titleVisible)
            if let issue = library.issue {
                status(issue)
            }
            if starting || (running && !pollingPaused) {
                ProgressView(job?.kind.map { "Generating \($0.rawValue) briefing" } ?? "Starting briefing")
                    .listRowBackground(theme.panel)
            }
            if let generationIssue {
                status(generationIssue)
                if pollingPaused {
                    Button("Retry") { checkJob += 1 }
                        .disabled(!model.offline.canRequestServer)
                        .accessibilityHint("Checks briefing generation again")
                        .listRowBackground(theme.panel)
                }
            } else if job?.status == .failed {
                status(job?.error ?? "Couldn't generate the briefing.")
            }

            if let items = library.summaries {
                if items.isEmpty, library.issue == nil {
                    ContentUnavailableView("No briefings", systemImage: "newspaper")
                        .listRowBackground(theme.panel)
                }
                ForEach(items) { briefing in briefingRow(briefing) }
            } else if library.issue == nil {
                ProgressView("Loading briefings")
                    .listRowBackground(theme.panel)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(theme.panel.ignoresSafeArea())
        .refreshable { await library.refresh(model: model, onExpired: onExpired) }
    }

    var body: some View {
        VStack(spacing: 0) {
            briefingList
            ColumnBar {
                Button("Refresh briefings", systemImage: "arrow.clockwise") {
                    Task { await library.refresh(model: model, onExpired: onExpired) }
                }
                .frame(width: 44, height: 44)
                .disabled(!model.offline.canRequestServer)
                Spacer(minLength: 0)
                if online && canGenerate {
                    Menu("New briefing", systemImage: "plus") {
                        ForEach(BriefingKind.allCases, id: \.self) { kind in
                            Button(kind.title) { Task { await generate(kind) } }
                        }
                    }
                    .frame(width: 44, height: 44)
                    .disabled(starting || running)
                }
            }
            .buttonStyle(ColumnButtonStyle())
            .foregroundStyle(theme.muted)
        }
        .navigationTitle(titleVisible ? "" : "Briefings")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase == .active ? online : nil) {
            if scenePhase == .active { await library.refresh(model: model, onExpired: onExpired) }
        }
        .task(id: scenePhase == .active && model.offline.canRequestServer ? checkJob : nil) {
            if scenePhase == .active, model.offline.canRequestServer { await trackGeneration() }
        }
    }

    private func status(_ text: String) -> some View {
        Text(text)
            .font(.inter(13, relativeTo: .footnote))
            .foregroundStyle(theme.muted)
            .listRowBackground(theme.panel)
    }

    private func briefingRow(_ briefing: BriefingSummary) -> some View {
        Button {
            open(briefing)
        } label: {
            HStack(alignment: .firstTextBaseline, spacing: 9) {
                Image(systemName: "circle.fill")
                    .font(.system(size: 6))
                    .foregroundStyle(briefing.isRead ? Color.clear : theme.ink.opacity(0.55))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(briefing.headline)
                        .font(.inter(15, briefing.isRead ? .regular : .semibold, relativeTo: .headline))
                        .foregroundStyle(briefing.isRead ? theme.muted : theme.ink)
                    if let date = briefing.date {
                        Text(date, format: .dateTime.month(.abbreviated).day().year().hour().minute())
                    }
                    Text("\(briefing.kind.title) · \(briefing.readStatus)")
                }
                .font(.inter(12, relativeTo: .caption))
                .foregroundStyle(theme.muted)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(selected == briefing.id ? [.isSelected] : [])
        .accessibilityIdentifier("library-briefing-\(briefing.id)")
        .listRowInsets(.init(top: 5, leading: 10, bottom: 5, trailing: 14))
        .listRowSeparator(.hidden)
        .listRowBackground(PaperRowBackground(selected: selected == briefing.id))
    }

    private func generate(_ kind: BriefingKind) async {
        guard !starting, !running else { return }
        starting = true
        generationIssue = nil
        defer { starting = false }
        do {
            job = try await model.api.generateBriefing(kind)
            checkJob += 1
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch PaperError.server(409, _) {
            checkJob += 1
        } catch PaperError.unreachable {
            model.offline.disconnected()
            generationIssue = PaperError.unreachable.localizedDescription
            checkJob += 1
        } catch {
            if !Task.isCancelled { generationIssue = error.localizedDescription }
        }
    }

    private func trackGeneration() async {
        pollingPaused = false
        var checkedConfiguration = false
        var failures = 0
        var delay = 2
        while !Task.isCancelled {
            do {
                if !checkedConfiguration {
                    let configured = try await model.api.canGenerateBriefings()
                    try Task.checkCancellation()
                    model.offline.reachedServer()
                    canGenerate = configured
                    checkedConfiguration = true
                    guard configured else {
                        job = nil
                        generationIssue = nil
                        return
                    }
                }
                let latest = try await model.api.briefingGeneration()
                try Task.checkCancellation()
                model.offline.reachedServer()
                let previous = job
                job = latest
                generationIssue = nil
                failures = 0
                delay = 2
                if latest.status == .completed,
                   previous?.status == .running || (previous != nil && previous?.jobId != latest.jobId) {
                    await library.refresh(model: model, onExpired: onExpired)
                }
                guard latest.status == .running else { return }
            } catch PaperError.expiredSignIn {
                if !Task.isCancelled { onExpired() }
                return
            } catch {
                guard !Task.isCancelled else { return }
                if case PaperError.unreachable = error { model.offline.disconnected() }
                generationIssue = "Couldn't check briefing generation."
                failures += 1
                if failures >= 6 {
                    pollingPaused = true
                    return
                }
            }
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            if failures > 0 { delay = min(delay * 2, 30) }
        }
    }
}

struct BriefingReader: View {
    @Environment(\.paperTheme) private var theme
    @Binding var presentation: ReaderPresentation
    @State private var detail: BriefingDetail?
    @State private var renderedDocument: BriefingDocument?
    @State private var issue: String?
    @State private var webError = false
    @State private var link: BrowserLink?
    @State private var confirmingRead = false
    @State private var markingRead = false
    @State private var savingFeedback = false
    @State private var retry = 0
    @State private var request = UUID()

    let summary: BriefingSummary
    let model: LibraryModel
    let library: BriefingLibraryModel
    let openArticle: (PaperArticleLink) -> Void
    let openPulse: (PaperPulseLink) -> Void
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void

    private var cacheKey: String { "briefing:\(summary.id)" }

    private var document: some View {
        Group {
            if let renderedDocument, !webError {
                BriefingWebView(document: renderedDocument,
                                settings: model.readingSettings, offline: !model.offline.isOnline,
                                openLink: openLink, onError: { webError = true })
            } else if webError || issue != nil {
                ContentUnavailableView {
                    Label("Could not open briefing", systemImage: "newspaper")
                } description: {
                    Text(issue ?? "Paper couldn't display this briefing.")
                } actions: {
                    Button("Retry") { retry += 1 }
                        .buttonStyle(.bordered)
                }
            } else {
                ProgressView("Loading briefing")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if detail != nil, let issue, !webError {
                HStack {
                    Text(issue)
                    Spacer()
                    Button("Dismiss", systemImage: "xmark") { self.issue = nil }
                        .labelStyle(.iconOnly)
                }
                .font(.inter(13, relativeTo: .footnote))
                .foregroundStyle(theme.muted)
                .padding(12)
                .background(theme.panel)
            }
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            document
            ColumnBar(reader: true) {
                if let detail {
                    Button(detail.summary.isRead ? "Briefing read" : "Mark briefing read",
                           systemImage: detail.summary.isRead ? "circle" : "circle.fill") {
                        confirmingRead = true
                    }
                    .disabled(detail.summary.isRead || !model.offline.isOnline || markingRead || savingFeedback)
                } else {
                    emptySlot
                }
                // Reserve Star and Full article so Aa stays in the fourth slot.
                emptySlot
                emptySlot
                ReaderAppearanceButton(isPresented: $presentation.showingAppearance, settings: model.readingSettings,
                                       api: model.api, onExpired: onExpired)
                // Reserve Previous and Next, and put Feedback in the final slot.
                emptySlot
                emptySlot
                if let detail {
                    feedbackMenu(for: detail)
                } else {
                    emptySlot
                }
            }
            .buttonStyle(ColumnButtonStyle())
            .foregroundStyle(theme.muted)
        }
        .background(theme.readerBackground.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(theme.readerBackground, for: .navigationBar)
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        .confirmationDialog("Mark briefing read?", isPresented: $confirmingRead, titleVisibility: .visible) {
            Button("Mark briefing and stories read") { Task { await markRead() } }
        } message: {
            Text("This also marks the available source stories as read.")
        }
        .fullScreenCover(item: $link) { link in
            SafariSheet(url: link.url)
                .ignoresSafeArea()
        }
        .task(id: retry) { await load() }
        .refreshable { await load() }
    }

    private var emptySlot: some View {
        Color.clear.frame(height: 44).accessibilityHidden(true)
    }

    private func feedbackMenu(for detail: BriefingDetail) -> some View {
        let selected = detail.summary.feedback
        let symbol: String = switch selected {
        case .useful: "hand.thumbsup.fill"
        case .tooBroad, .missed: "hand.thumbsdown.fill"
        case nil: "hand.thumbsup"
        }
        let tint = selected != nil ? theme.signal : theme.muted
        return Menu {
            Section("Briefing feedback") {
                ForEach(BriefingFeedback.allCases) { choice in
                    Button {
                        Task { await submitFeedback(choice) }
                    } label: {
                        if selected == choice {
                            Label(choice.title, systemImage: "checkmark")
                        } else {
                            Text(choice.title)
                        }
                    }
                    .disabled(savingFeedback || markingRead || !model.offline.isOnline)
                }
            }
            .labelStyle(.automatic)
        } label: {
            Image(systemName: symbol)
                .foregroundStyle(tint)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .frame(maxWidth: .infinity, minHeight: 44)
        .tint(tint)
        .opacity(!model.offline.isOnline || savingFeedback || markingRead ? 0.4 : 1)
        .disabled(!model.offline.isOnline || savingFeedback || markingRead)
        .accessibilityLabel(selected.map { "Briefing feedback, \($0.title)" } ?? "Briefing feedback")
        .accessibilityIdentifier("briefing-feedback")
    }

    private func applyDetail(_ value: BriefingDetail?) {
        detail = value
        renderedDocument = value?.document(server: model.api.server)
    }

    private func openLink(_ url: URL) {
        if let article = PaperArticleLink(url, server: model.api.server) {
            openArticle(article)
        } else if let pulse = PaperPulseLink(url, server: model.api.server) {
            openPulse(pulse)
        } else {
            link = BrowserLink(url: url)
        }
    }

    private func load() async {
        let current = UUID()
        request = current
        issue = nil
        webError = false
        if detail == nil {
            let cached: BriefingDetail? = await model.offline.libraryFeature(cacheKey)
            guard !Task.isCancelled, request == current else { return }
            applyDetail(cached)
        }
        do {
            guard model.offline.canRequestServer else { throw PaperError.unreachable }
            let loaded = try await model.api.briefing(summary.id)
            try Task.checkCancellation()
            guard request == current, !markingRead, !savingFeedback else { return }
            applyDetail(loaded)
            await model.offline.saveBriefing(loaded)
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch {
            guard !Task.isCancelled, request == current, !markingRead, !savingFeedback else { return }
            issue = detail == nil ? error.localizedDescription : "Couldn't refresh this briefing. Showing the saved copy."
        }
    }

    private func submitFeedback(_ feedback: BriefingFeedback) async {
        guard !savingFeedback, !markingRead, model.offline.isOnline, let current = detail,
              current.summary.feedback != feedback else { return }
        request = UUID()
        savingFeedback = true
        defer { savingFeedback = false }
        do {
            try await model.api.sendBriefingFeedback(summary.id, feedback: feedback)
            guard !Task.isCancelled else { return }
            model.offline.reachedServer()
            var updated = detail ?? current
            updated.summary.feedback = feedback
            detail = updated
            issue = nil
            await library.update(updated.summary, offline: model.offline)
            await model.offline.saveBriefing(updated)
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if case PaperError.unreachable = error { model.offline.disconnected() }
            issue = error.localizedDescription
        }
    }

    private func markRead() async {
        guard !markingRead, !savingFeedback else { return }
        let wasUnread = (detail?.summary ?? summary).acknowledgedAt == nil
        request = UUID()
        markingRead = true
        defer { markingRead = false }
        do {
            let marked = try await model.api.markBriefingRead(summary.id)
            applyDetail(marked)
            issue = nil
            await library.update(marked.summary, offline: model.offline)
            if let count = library.completeUnreadCount {
                model.setUnreadBriefings(count)
            } else if wasUnread, marked.summary.acknowledgedAt != nil {
                model.setUnreadBriefings(model.unreadBriefings - 1)
            }
            await model.offline.saveBriefing(marked)
            await onUpdate()
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }
}
