import SwiftUI

@Observable @MainActor
final class BriefingLibraryModel {
    private(set) var summaries: [BriefingSummary]?
    private(set) var issue: String?
    private var request = UUID()

    func refresh(model: LibraryModel, onExpired: @MainActor () -> Void) async {
        let current = UUID()
        request = current
        if summaries == nil {
            let cached: [BriefingSummary]? = await model.offline.libraryFeature("briefing-library")
            guard !Task.isCancelled, request == current else { return }
            summaries = cached
        }
        do {
            guard model.offline.canRequestServer else { throw PaperError.unreachable }
            let items = BriefingSummary.newestFirst(try await model.api.briefings())
            try Task.checkCancellation()
            guard request == current else { return }
            summaries = items
            issue = nil
            await model.offline.saveLibraryFeature(items, as: "briefing-library")
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch {
            guard !Task.isCancelled, request == current else { return }
            issue = summaries == nil ? "Couldn't refresh briefings. Pull down to retry."
                : "Couldn't refresh briefings. Showing saved briefings."
        }
    }

    func update(_ summary: BriefingSummary, offline: OfflineLibrary) async {
        guard let summaries, summaries.contains(where: { $0.id == summary.id && $0 != summary }) else { return }
        request = UUID()
        let items = summaries.map { $0.id == summary.id ? summary : $0 }
        self.summaries = items
        await offline.saveLibraryFeature(items, as: "briefing-library")
    }
}

struct BriefingLibrary: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @State private var canGenerate = false
    @State private var starting = false
    @State private var job: BriefingJob?
    @State private var generationIssue: String?
    @State private var checkJob = 0

    let model: LibraryModel
    let library: BriefingLibraryModel
    let selected: String?
    let open: (BriefingSummary) -> Void
    let onExpired: @MainActor () -> Void

    private var online: Bool { model.offline.isOnline }
    private var running: Bool { job?.status == .running }

    var body: some View {
        List {
            if let issue = library.issue {
                status(issue)
            }
            if starting || running {
                ProgressView(job?.kind.map { "Generating \($0.rawValue) briefing" } ?? "Starting briefing")
                    .listRowBackground(theme.panel)
            }
            if let generationIssue {
                status(generationIssue)
            } else if job?.status == .failed {
                status(job?.error ?? "Couldn't generate the briefing.")
            }

            if let items = library.summaries {
                if items.isEmpty, library.issue == nil {
                    ContentUnavailableView("No briefings", systemImage: "newspaper")
                        .listRowBackground(theme.bg)
                }
                ForEach(items) { briefing in briefingRow(briefing) }
            } else if library.issue == nil {
                ProgressView("Loading briefings")
                    .listRowBackground(theme.bg)
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(theme.bg.ignoresSafeArea())
        .navigationTitle("Briefings")
        .toolbar {
            if online && canGenerate {
                ToolbarItem(placement: .topBarTrailing) {
                    Menu("New briefing", systemImage: "plus") {
                        ForEach(BriefingKind.allCases, id: \.self) { kind in
                            Button(kind.title) { Task { await generate(kind) } }
                        }
                    }
                    .disabled(starting || running)
                }
            }
        }
        .refreshable { await library.refresh(model: model, onExpired: onExpired) }
        .task(id: scenePhase == .active ? online : nil) {
            if scenePhase == .active { await library.refresh(model: model, onExpired: onExpired) }
        }
        .task(id: scenePhase == .active && online ? checkJob : nil) {
            if scenePhase == .active, online { await trackGeneration() }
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
                    .foregroundStyle(briefing.isRead ? Color.clear : theme.signal)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 5) {
                    Text(briefing.headline)
                        .font(.literata(18, relativeTo: .headline))
                        .foregroundStyle(theme.ink)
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
        .listRowBackground(selected == briefing.id ? theme.selected : theme.panel)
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
            onExpired()
        } catch PaperError.server(409, _) {
            checkJob += 1
        } catch {
            generationIssue = error.localizedDescription
        }
    }

    private func trackGeneration() async {
        do {
            canGenerate = try await model.api.canGenerateBriefings()
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
            return
        } catch {
            return
        }
        guard !Task.isCancelled, canGenerate else { return }
        repeat {
            do {
                let latest = try await model.api.briefingGeneration()
                try Task.checkCancellation()
                let previous = job
                job = latest
                generationIssue = nil
                if latest.status == .completed, previous?.status == .running || previous?.jobId != latest.jobId {
                    await library.refresh(model: model, onExpired: onExpired)
                }
            } catch PaperError.expiredSignIn {
                if !Task.isCancelled { onExpired() }
                return
            } catch {
                guard !Task.isCancelled else { return }
                generationIssue = "Couldn't check briefing generation."
            }
            guard running else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
        } while !Task.isCancelled
    }
}

struct BriefingReader: View {
    @Environment(\.paperTheme) private var theme
    @Binding var presentation: ReaderPresentation
    @State private var detail: BriefingDetail?
    @State private var issue: String?
    @State private var webError = false
    @State private var link: BrowserLink?
    @State private var confirmingRead = false
    @State private var markingRead = false
    @State private var retry = 0
    @State private var request = UUID()

    let summary: BriefingSummary
    let model: LibraryModel
    let library: BriefingLibraryModel
    let openArticle: (PaperArticleLink) -> Void
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void

    private var cacheKey: String { "briefing:\(summary.id)" }

    var body: some View {
        Group {
            if let detail, !webError {
                BriefingWebView(document: detail.document(server: model.api.server),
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
        .background(theme.readerBackground.ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(theme.readerBackground, for: .navigationBar)
        .toolbarBackgroundVisibility(.visible, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Appearance", systemImage: "textformat") {
                    presentation.appearanceAnchor = presentation.appearanceViews.anchor ?? .top
                    presentation.showingAppearance = true
                }
                .background(AppearanceMarker(views: presentation.appearanceViews, location: .button))
                .accessibilityIdentifier("reader-appearance")
            }
            if let detail {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(detail.summary.isRead ? "Briefing read" : "Mark briefing read",
                           systemImage: detail.summary.isRead ? "checkmark" : "archivebox") {
                        confirmingRead = true
                    }
                    .disabled(detail.summary.isRead || !model.offline.isOnline || markingRead)
                }
            }
        }
        .confirmationDialog("Mark briefing read?", isPresented: $confirmingRead, titleVisibility: .visible) {
            Button("Mark briefing and stories read") { Task { await markRead() } }
        } message: {
            Text("This also marks the available source stories as read.")
        }
        .sheet(item: $link) { link in
            SafariSheet(url: link.url)
                .ignoresSafeArea()
        }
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
        .task(id: retry) { await load() }
        .refreshable { await load() }
    }

    private func openLink(_ url: URL) {
        if let article = PaperArticleLink(url, server: model.api.server) {
            openArticle(article)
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
            detail = cached
        }
        do {
            guard model.offline.canRequestServer else { throw PaperError.unreachable }
            let loaded = try await model.api.briefing(summary.id)
            try Task.checkCancellation()
            guard request == current, !markingRead else { return }
            detail = loaded
            await model.offline.saveLibraryFeature(loaded, as: cacheKey)
            await library.update(loaded.summary, offline: model.offline)
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch {
            guard !Task.isCancelled, request == current, !markingRead else { return }
            issue = detail == nil ? error.localizedDescription : "Couldn't refresh this briefing. Showing the saved copy."
        }
    }

    private func markRead() async {
        guard !markingRead else { return }
        request = UUID()
        markingRead = true
        defer { markingRead = false }
        do {
            let marked = try await model.api.markBriefingRead(summary.id)
            detail = marked
            issue = nil
            await model.offline.saveLibraryFeature(marked, as: cacheKey)
            await library.update(marked.summary, offline: model.offline)
            await onUpdate()
        } catch PaperError.expiredSignIn {
            onExpired()
        } catch {
            issue = error.localizedDescription
        }
    }
}
