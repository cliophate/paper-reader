import SwiftUI
import UIKit

@Observable @MainActor
final class RecentLibraryModel {
    let stories = StoryListModel()
    private(set) var loaded = false
    private(set) var issue: String?
    @ObservationIgnored private var request = UUID()

    func refresh(model: LibraryModel, onExpired: @MainActor () -> Void) async {
        let current = UUID()
        request = current
        if !loaded, let cached: [Entry] = await model.offline.libraryFeature("recent-reading") {
            let projected = await Self.project(cached, offline: model.offline)
            guard !Task.isCancelled, request == current else { return }
            stories.setEntries(projected)
            loaded = true
        }
        do {
            guard model.offline.canRequestServer else { throw PaperError.unreachable }
            let response = try await model.api.recentReading()
            let projected = await Self.project(response, offline: model.offline)
            try Task.checkCancellation()
            guard request == current else { return }
            stories.setEntries(projected)
            loaded = true
            issue = nil
            model.offline.reachedServer()
            await model.offline.saveLibraryFeature(response, as: "recent-reading")
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, request == current else { return }
            if case PaperError.unreachable = error { model.offline.disconnected() }
            issue = !loaded ? "Couldn't refresh recent reading. Pull down to retry."
                : "Couldn't refresh recent reading. Showing saved articles."
        }
    }

    private static func project(_ items: [Entry], offline: OfflineLibrary) async -> [Entry] {
        var projected = await offline.projected(items)
        let positions = await offline.readingPositions(for: projected)
        for index in projected.indices {
            if let position = positions[projected[index].id] {
                projected[index].readingPosition = position
            }
        }
        return projected
    }

    func syncOfflineState(_ offline: OfflineLibrary) async {
        let snapshot = stories.entries
        guard !snapshot.isEmpty else { return }
        let projected = await offline.projected(snapshot)
        let positions = await offline.readingPositions(for: snapshot)
        guard !Task.isCancelled else { return }
        stories.applyOfflineSnapshot(projected, positions: positions)
    }
}

struct RecentLibrary: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.openURL) private var openURL
    @Environment(\.timeZone) private var timeZone
    @AppStorage("storyThumbnails") private var showThumbnails = false
    @State private var titleVisible = true
    @State private var completedSwipe = 0
    @State private var now = Date.now

    let model: LibraryModel
    let library: RecentLibraryModel
    let open: (Entry) -> Void
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void

    private var online: Bool { model.offline.isOnline }

    private var subtitle: Text? {
        guard library.loaded, !library.stories.entries.isEmpty else { return nil }
        let count = library.stories.entries.count
        return count == 1 ? Text("1 article") : Text("\(count) articles")
    }

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { column in
                recentList(wideColumn: column.size.width > 480)
            }
            ColumnBar {
                Button("Refresh recent reading", systemImage: "arrow.clockwise") {
                    Task { await library.refresh(model: model, onExpired: onExpired) }
                }
                .frame(width: 44, height: 44)
                .disabled(!model.offline.canRequestServer)
                Spacer(minLength: 0)
            }
            .buttonStyle(ColumnButtonStyle())
            .foregroundStyle(theme.muted)
        }
        .navigationTitle(titleVisible ? "" : "Recent")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase == .active ? online : nil) {
            if scenePhase == .active { await library.refresh(model: model, onExpired: onExpired) }
        }
        .task(id: OfflineSyncKey(version: model.offline.version, progress: model.offline.progressVersion)) {
            await library.syncOfflineState(model.offline)
        }
        .task(id: timeZone) {
            while !Task.isCancelled {
                now = Date.now
                let delay = 60 - now.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 60)
                do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            }
        }
    }

    private func recentList(wideColumn: Bool) -> some View {
        List {
            StoryListHeader(title: "Recent", subtitle: subtitle, visible: $titleVisible)
            if let issue = library.issue {
                Text(issue)
                    .font(.inter(13, relativeTo: .footnote))
                    .foregroundStyle(theme.muted)
                    .listRowBackground(theme.panel)
            }
            if library.loaded {
                if library.stories.entries.isEmpty, library.issue == nil {
                    ContentUnavailableView {
                        Label("No recent reading yet", systemImage: "clock")
                    } description: {
                        Text("Articles you open will appear here with their reading position.")
                    }
                    .listRowBackground(theme.panel)
                }
                ForEach(library.stories.entries) { row in
                    let entry = library.stories.displayed(row)
                    recentRow(entry, icon: model.feedIcons[entry.feedId], wideColumn: wideColumn)
                }
            } else if library.issue == nil {
                ProgressView("Loading recent reading")
                    .listRowBackground(theme.panel)
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(theme.panel.ignoresSafeArea())
        .sensoryFeedback(.impact(weight: .light), trigger: completedSwipe)
        .refreshable { await library.refresh(model: model, onExpired: onExpired) }
    }

    private func recentRow(_ entry: Entry, icon: URL?, wideColumn: Bool) -> some View {
        let selected = library.stories.selection == entry.id
        let dates = StoryRowFormatters.dates(for: entry, now: now, grouped: false, timeZone: timeZone)
        let display = StoryRowDisplay(
            entry: entry, dates: dates, icon: icon, selected: selected,
            showThumbnails: showThumbnails, progressPercent: Self.progressPercent(for: entry)
        )
        return Button {
            open(entry)
        } label: {
            StoryRow(display: display, wideColumn: wideColumn)
                .equatable()
                .padding(.leading, 24)
                .padding(.trailing, 14)
                .padding(.vertical, 9)
                .background(StoryCellFocus())
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .focusEffectDisabled()
        .accessibilityIdentifier("library-recent-\(entry.id)")
        .listRowInsets(.init())
        .listRowSeparatorTint(theme.line)
        .listRowBackground(PaperRowBackground(selected: selected))
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            readButton(entry, swipe: true).tint(PaperTheme.readAction)
        }
        .swipeActions(allowsFullSwipe: true) {
            starButton(entry, swipe: true).tint(theme.accent).foregroundStyle(theme.accentInk)
        }
        .contextMenu {
            readButton(entry)
            starButton(entry)
            if let url = entry.originalURL {
                Section {
                    Button("Copy link", systemImage: "link") { UIPasteboard.general.url = url }
                    ShareLink(item: url) { Label("Share", systemImage: "square.and.arrow.up") }
                        .simultaneousGesture(TapGesture().onEnded { Diagnostics.record(.shareUsed) })
                    Button("Open in Safari", systemImage: "safari") { Diagnostics.record(.openedInSafari); openURL(url) }
                }
            }
        }
        .accessibilityActions {
            readButton(entry)
            starButton(entry)
        }
    }

    private func readButton(_ entry: Entry, swipe: Bool = false) -> some View {
        Button(entry.readActionTitle, systemImage: entry.readSymbol) {
            Task { await update(entry, operation: entry.read ? .unread : .read, swipe: swipe) }
        }
        .disabled(library.stories.updating.contains(entry.id))
    }

    private func starButton(_ entry: Entry, swipe: Bool = false) -> some View {
        Button(entry.starred ? "Unstar" : "Star", systemImage: entry.starred ? "star.slash" : "star") {
            Task { await update(entry, operation: entry.starred ? .unstar : .star, swipe: swipe) }
        }
        .disabled(library.stories.updating.contains(entry.id))
    }

    private func update(_ entry: Entry, operation: ArticleOperation, swipe: Bool) async {
        guard await library.stories.update(entry, operation: operation, api: model.api,
                                           offline: model.offline, onExpired: onExpired) else { return }
        Diagnostics.changed(operation)
        if swipe { completedSwipe += 1 }
        if model.offline.supported != true { await onUpdate() }
    }

    private struct OfflineSyncKey: Equatable {
        let version: Int
        let progress: Int
    }

    nonisolated static func progressPercent(for entry: Entry) -> Int? {
        guard let position = entry.readingPosition, position.isFinite else { return nil }
        return Int((min(1, max(0, position)) * 100).rounded())
    }
}
