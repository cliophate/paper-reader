import SwiftUI

@Observable @MainActor
final class PulseLibraryModel {
    struct Toast: Identifiable, Equatable {
        enum Kind: Equatable {
            case markRead(count: Int, undoTokens: [String], entryIDs: [String])
            case feedback(id: String, message: String)
        }

        let id = UUID()
        let kind: Kind

        var message: String {
            switch kind {
            case .markRead(let count, _, _):
                count == 0 ? "Nothing to mark read" : "Marked \(count) read"
            case .feedback(_, let message):
                message
            }
        }

        var canUndo: Bool {
            switch kind {
            case .markRead(let count, let tokens, let entryIDs):
                count > 0 && (!tokens.isEmpty || !entryIDs.isEmpty)
            case .feedback: true
            }
        }
    }

    private(set) var payload: PulsePayload? {
        didSet {
            partitioned = PulseRules.partition(payload?.collections ?? [])
        }
    }
    private(set) var partitioned = PulseRules.partition([])
    private var activeRefreshes = 0
    var loading: Bool { activeRefreshes > 0 }
    private(set) var showingCached = false
    private(set) var issue: String?
    var actionIssue: String?
    var linkNotice: String?
    private(set) var discussionConfigured = false
    private(set) var markingRead = false
    private(set) var undoing = false

    var section: PulseSection = .active
    var showAllActive = false
    var articleFilter: PulseArticleFilter = .all
    var toast: Toast?
    var pendingLink: PaperPulseLink?

    @ObservationIgnored private var activeVisit: (id: String, sequence: Int)?
    @ObservationIgnored private var requestID = UUID()

    func collection(id: String) -> PulseCollection? {
        payload?.collection(for: id)
    }

    func resolveLink(_ link: PaperPulseLink) -> PulseCollection? {
        payload?.resolvedCollection(for: link)
    }

    func applyPendingLink(open: (String) -> Void, onMissing: () -> Void = {}) {
        guard let link = pendingLink, let payload else { return }
        pendingLink = nil
        if let target = payload.resolvedCollection(for: link) {
            linkNotice = nil
            let home = PulseRules.collectionSection(target)
            section = home
            if home == .active,
               let index = partitioned.active.firstIndex(where: { $0.id == target.id }),
               index >= PulseRules.activeVisible {
                showAllActive = true
            }
            articleFilter = link.filter ?? .all
            open(target.id)
        } else {
            linkNotice = "This collection is no longer available. Browse the saved collections below."
            onMissing()
        }
    }

    func refresh(model: LibraryModel, onExpired: @MainActor () -> Void) async {
        let current = UUID()
        requestID = current
        activeRefreshes += 1
        defer { activeRefreshes = max(0, activeRefreshes - 1) }

        if payload == nil {
            let cached: PulsePayload? = await model.offline.libraryFeature("pulse-library")
            guard !Task.isCancelled, requestID == current else { return }
            if let cached {
                payload = cached
                showingCached = true
            }
        }

        do {
            guard model.offline.canRequestServer else { throw PaperError.unreachable }
            let api = model.api
            async let pulseRequest = api.pulse()
            async let servicesRequest = try? api.readerServices()
            let loaded = try await pulseRequest
            let services = await servicesRequest
            try Task.checkCancellation()
            guard requestID == current else { return }
            let sourceIDs = Array(Set(loaded.collections.flatMap { $0.sources.map(\.id) }))
            let offlineStates = await model.offline.readStates(for: sourceIDs)
            try Task.checkCancellation()
            guard requestID == current else { return }
            let projected = loaded.applyingReadStates(offlineStates) ?? loaded
            payload = projected
            showingCached = false
            issue = nil
            if let services {
                discussionConfigured = services.discussionConfigured == true
            }
            model.offline.reachedServer()
            await model.offline.savePulse(projected)
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, requestID == current else { return }
            if case PaperError.unreachable = error { model.offline.disconnected() }
            if payload == nil {
                issue = "Couldn't refresh Pulse. Pull down to retry."
            } else {
                showingCached = true
                issue = "Couldn't refresh Pulse. Showing saved collections."
            }
        }
    }

    func syncOfflineReadState(_ offline: OfflineLibrary) async {
        guard let current = payload else { return }
        let ids = Array(Set(current.collections.flatMap { $0.sources.map(\.id) }))
        let states = await offline.readStates(for: ids)
        guard !Task.isCancelled, let latest = payload, let updated = latest.applyingReadStates(states) else { return }
        payload = updated
        await offline.savePulse(updated)
    }

    func beginVisit(collectionID: String?, model: LibraryModel, onExpired: @MainActor () -> Void) async {
        let next: (id: String, sequence: Int)?
        if let collectionID {
            guard let resolved = collection(id: collectionID) else { return }
            if activeVisit?.id == resolved.id { return }
            next = (id: resolved.id, sequence: resolved.revision)
        } else {
            next = nil
        }
        let leaving = activeVisit
        // Record the new visit synchronously before awaiting so rapid A -> B -> C
        // navigation never lets B's suspended task overwrite C.
        activeVisit = next
        if let leaving {
            await acknowledgeVisit(leaving, model: model, onExpired: onExpired)
        }
    }

    func finishVisit(model: LibraryModel, onExpired: @MainActor () -> Void) async {
        guard let leaving = activeVisit else { return }
        activeVisit = nil
        await acknowledgeVisit(leaving, model: model, onExpired: onExpired)
    }

    private func acknowledgeVisit(
        _ leaving: (id: String, sequence: Int),
        model: LibraryModel,
        onExpired: @MainActor () -> Void
    ) async {
        guard model.offline.canRequestServer else { return }
        do {
            try await model.api.visitPulse(collectionID: leaving.id, sequence: leaving.sequence)
            guard !Task.isCancelled else { return }
            requestID = UUID()
            if let updated = payload?.acknowledgingVisit(collectionID: leaving.id, sequence: leaving.sequence) {
                payload = updated
                await model.offline.savePulse(updated)
            }
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch PaperError.unreachable {
            model.offline.disconnected()
        } catch {
            if !Task.isCancelled { actionIssue = error.localizedDescription }
        }
    }

    @discardableResult
    func markRead(
        ids: [String],
        model: LibraryModel,
        onExpired: @MainActor () -> Void,
        onUpdate: @MainActor () async -> Void
    ) async -> Bool {
        guard !markingRead else { return false }
        var unreadIDs = Set<String>()
        var unreadRevisions: [String: Int64] = [:]
        for collection in payload?.collections ?? [] {
            for source in collection.sources where !source.read {
                unreadIDs.insert(source.id)
                if let revision = source.stateRevision {
                    unreadRevisions[source.id] = revision
                } else {
                    unreadRevisions.removeValue(forKey: source.id)
                }
            }
        }
        var requested: [String] = []
        var seen = Set<String>()
        for id in ids where unreadIDs.contains(id) && seen.insert(id).inserted {
            requested.append(id)
        }
        guard !requested.isEmpty else { return true }

        let expectedRevisions: [String: Int64]?
        if requested.allSatisfy({ unreadRevisions[$0] != nil }) {
            var map: [String: Int64] = [:]
            for id in requested {
                if let rev = unreadRevisions[id] { map[id] = rev }
            }
            expectedRevisions = map
        } else {
            expectedRevisions = nil
        }

        markingRead = true
        defer { markingRead = false }
        do {
            guard model.offline.canRequestServer else { throw PaperError.unreachable }
            let result = try await model.api.markPulseEntriesRead(ids: requested, expectedRevisions: expectedRevisions)
            guard !Task.isCancelled else { return false }
            requestID = UUID()
            if let updated = payload?.markingRead(Set(requested)) {
                payload = updated
                await model.offline.savePulse(updated)
            }
            let fallbackIDs = result.undoTokens.isEmpty && result.revisions.isEmpty ? requested : []
            toast = Toast(kind: .markRead(count: result.count, undoTokens: result.undoTokens, entryIDs: fallbackIDs))
            await onUpdate()
            return true
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return false
        } catch PaperError.unreachable {
            model.offline.disconnected()
            if !Task.isCancelled { actionIssue = PaperError.unreachable.localizedDescription }
        } catch {
            if !Task.isCancelled { actionIssue = error.localizedDescription }
        }
        return false
    }

    func undoToast(
        model: LibraryModel,
        onExpired: @MainActor () -> Void,
        onUpdate: @MainActor () async -> Void
    ) async {
        guard !undoing, !markingRead, let current = toast, current.canUndo else { return }
        undoing = true
        defer { undoing = false }
        do {
            guard model.offline.canRequestServer else { throw PaperError.unreachable }
            switch current.kind {
            case .markRead(_, let tokens, let entryIDs):
                if !tokens.isEmpty {
                    try await model.api.undoPulseRead(tokens)
                } else if !entryIDs.isEmpty {
                    try await model.api.markPulseEntriesUnread(ids: entryIDs)
                }
                if toast?.id == current.id { toast = nil }
                await refresh(model: model, onExpired: onExpired)
                await onUpdate()
            case .feedback(let id, _):
                try await model.api.removePulseFeedback(id)
                if toast?.id == current.id { toast = nil }
                await refresh(model: model, onExpired: onExpired)
            }
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch PaperError.unreachable {
            model.offline.disconnected()
            if !Task.isCancelled { actionIssue = PaperError.unreachable.localizedDescription }
        } catch {
            if !Task.isCancelled { actionIssue = error.localizedDescription }
        }
    }

    func setStoryChoice(
        collectionID: String,
        choice: StoryChoice?,
        model: LibraryModel,
        onExpired: @MainActor () -> Void
    ) async throws {
        guard model.offline.canRequestServer else { throw PaperError.unreachable }
        do {
            try await model.api.setStoryChoice(collectionID: collectionID, choice: choice)
            await refresh(model: model, onExpired: onExpired)
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
            throw PaperError.expiredSignIn
        }
    }

    func setBriefingSettings(
        enabled: Bool,
        model: LibraryModel,
        onExpired: @MainActor () -> Void
    ) async throws {
        guard model.offline.canRequestServer else { throw PaperError.unreachable }
        do {
            try await model.api.setPulseBriefingSettings(enabled: enabled)
            if var updated = payload {
                updated.useStoryChoicesInBriefings = enabled
                payload = updated
                await model.offline.savePulse(updated)
            }
            await refresh(model: model, onExpired: onExpired)
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
            throw PaperError.expiredSignIn
        }
    }

    @discardableResult
    func submitFeedback(
        action: CoverageFeedbackAction,
        clusterID: String,
        entryID: String = "",
        targetClusterID: String = "",
        model: LibraryModel,
        onExpired: @MainActor () -> Void
    ) async -> Bool {
        do {
            guard model.offline.canRequestServer else { throw PaperError.unreachable }
            if activeVisit?.id == clusterID {
                await finishVisit(model: model, onExpired: onExpired)
            }
            let feedback = try await model.api.pulseFeedback(
                action: action,
                clusterID: clusterID,
                entryID: entryID,
                targetClusterID: targetClusterID
            )
            guard !Task.isCancelled else { return false }
            requestID = UUID()
            await refresh(model: model, onExpired: onExpired)
            let message: String
            switch action {
            case .notSame: message = "Article removed from collection"
            case .notUseful: message = "Collection hidden"
            case .merge: message = "Collections merged"
            }
            toast = Toast(kind: .feedback(id: feedback.id, message: message))
            return true
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return false
        } catch PaperError.unreachable {
            model.offline.disconnected()
            if !Task.isCancelled { actionIssue = PaperError.unreachable.localizedDescription }
        } catch {
            if !Task.isCancelled { actionIssue = error.localizedDescription }
        }
        return false
    }
}

struct PulseLibrary: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.scenePhase) private var scenePhase
    @State private var titleVisible = true
    @State private var showingSettings = false
    @State private var confirmingMarkAll = false

    let model: LibraryModel
    @Bindable var library: PulseLibraryModel
    let selected: String?
    let open: (String) -> Void
    let onMissingLinkedCollection: () -> Void
    let onExpired: @MainActor () -> Void
    let onUpdate: @MainActor () async -> Void

    private var online: Bool { model.offline.isOnline }
    private var partitioned: PulseRules.PartitionedSections { library.partitioned }

    private var visibleSlice: (visible: [PulseCollection], hiddenCount: Int) {
        partitioned.visibleCollections(in: library.section, showAllActive: library.showAllActive, selectedID: selected)
    }

    private var pinned: [PulseCollection] {
        partitioned.pinned(in: library.section)
    }

    private var hasVisibleUnread: Bool {
        (pinned + visibleSlice.visible).contains { $0.unreadCount > 0 }
    }

    private var visibleUnreadSummary: (ids: [String], collectionCount: Int) {
        let displayed = pinned + visibleSlice.visible
        let unreadCollections = displayed.filter { $0.unreadCount > 0 }
        var ids: [String] = []
        var seen = Set<String>()
        for collection in unreadCollections {
            for source in collection.sources where !source.read && seen.insert(source.id).inserted {
                ids.append(source.id)
            }
        }
        return (ids, unreadCollections.count)
    }

    private var subtitle: Text? {
        guard library.payload != nil else { return nil }
        let count = partitioned.totalCount(in: library.section)
        return Text(PulseRules.countLabel(count, singular: "collection"))
    }

    var body: some View {
        VStack(spacing: 0) {
            collectionList
            if let toast = library.toast {
                PulseToastBar(
                    toast: toast,
                    busy: library.undoing || library.markingRead,
                    online: online,
                    undo: { Task { await library.undoToast(model: model, onExpired: onExpired, onUpdate: onUpdate) } },
                    dismiss: { library.toast = nil }
                )
            }
            ColumnBar {
                Button("Refresh Pulse", systemImage: "arrow.clockwise") {
                    Task { await library.refresh(model: model, onExpired: onExpired) }
                }
                .frame(width: 44, height: 44)
                .disabled(!model.offline.canRequestServer || library.loading)
                .accessibilityIdentifier("pulse-refresh")

                Spacer(minLength: 0)

                Button("Mark visible unread as read", systemImage: "checkmark") {
                    confirmingMarkAll = true
                }
                .frame(width: 44, height: 44)
                .disabled(!online || library.markingRead || !hasVisibleUnread)
                .accessibilityIdentifier("pulse-mark-visible-read")

                Spacer(minLength: 0)

                Button("Pulse settings", systemImage: "slider.horizontal.3") {
                    showingSettings = true
                }
                .frame(width: 44, height: 44)
                .disabled(library.payload == nil)
                .accessibilityIdentifier("pulse-settings")
            }
            .buttonStyle(ColumnButtonStyle())
            .foregroundStyle(theme.muted)
        }
        .background(theme.panel.ignoresSafeArea())
        .navigationTitle(titleVisible ? "" : "Pulse")
        .navigationBarTitleDisplayMode(.inline)
        .confirmationDialog(
            confirmingMarkAll ? markAllConfirmationTitle : "",
            isPresented: $confirmingMarkAll,
            titleVisibility: .visible
        ) {
            let ids = confirmingMarkAll ? visibleUnreadSummary.ids : []
            Button("Mark as read") {
                Task {
                    await library.markRead(ids: ids, model: model, onExpired: onExpired, onUpdate: onUpdate)
                }
            }
            .disabled(!online || library.markingRead || ids.isEmpty)
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: $showingSettings) {
            if let payload = library.payload {
                PulseSettingsSheet(
                    payload: payload,
                    online: online,
                    onClear: { id in
                        try await library.setStoryChoice(collectionID: id, choice: nil, model: model, onExpired: onExpired)
                    },
                    onBriefings: { enabled in
                        try await library.setBriefingSettings(enabled: enabled, model: model, onExpired: onExpired)
                    }
                )
            }
        }
        .alert("Pulse update failed", isPresented: Binding(
            get: { library.actionIssue != nil },
            set: { if !$0 { library.actionIssue = nil } }
        )) {
            Button("OK") { library.actionIssue = nil }
        } message: {
            Text(library.actionIssue ?? "")
        }
        .task(id: scenePhase == .active ? online : nil) {
            guard scenePhase == .active else { return }
            await library.refresh(model: model, onExpired: onExpired)
            library.applyPendingLink(open: open, onMissing: onMissingLinkedCollection)
        }
        .task(id: model.offline.version) {
            await library.syncOfflineReadState(model.offline)
        }
        .onChange(of: library.pendingLink) {
            if library.payload != nil {
                library.applyPendingLink(open: open, onMissing: onMissingLinkedCollection)
            }
        }
        .onChange(of: library.payload?.revision) {
            if let selected {
                Task { await library.beginVisit(collectionID: selected, model: model, onExpired: onExpired) }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background {
                Task { await library.finishVisit(model: model, onExpired: onExpired) }
            }
        }
        .onChange(of: library.section) {
            library.showAllActive = false
        }
    }

    private var markAllConfirmationTitle: String {
        let summary = visibleUnreadSummary
        let articles = PulseRules.countLabel(summary.ids.count, singular: "article")
        let collections = PulseRules.countLabel(summary.collectionCount, singular: "collection")
        return "Mark \(articles) in \(collections) as read?"
    }

    private var collectionList: some View {
        let slice = visibleSlice
        let pinnedItems = pinned
        return List {
            StoryListHeader(title: "Pulse", subtitle: subtitle, visible: $titleVisible)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(PulseSection.allCases, id: \.self) { item in
                        let active = library.section == item
                        Button {
                            library.section = item
                        } label: {
                            Text(item.title)
                                .font(.inter(13, active ? .semibold : .regular, relativeTo: .footnote))
                                .foregroundStyle(active ? theme.ink : theme.muted)
                                .padding(.horizontal, 12)
                                .frame(minHeight: 36)
                                .background(active ? theme.panelStrong : theme.soft, in: .capsule)
                                .overlay {
                                    if active { Capsule().strokeBorder(theme.line) }
                                }
                                .contentShape(Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(active ? .isSelected : [])
                        .accessibilityIdentifier("pulse-section-\(item.rawValue)")
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 4)
            }
            .accessibilityIdentifier("pulse-section-picker")
            .listRowInsets(.init(top: 4, leading: 0, bottom: 8, trailing: 0))
            .listRowBackground(theme.panel)
            .listRowSeparator(.hidden)

            statusBanners

            if library.payload != nil {
                if pinnedItems.isEmpty && slice.visible.isEmpty {
                    ContentUnavailableView {
                        Label(library.section.emptyHeading, systemImage: "waveform.path.ecg")
                    } description: {
                        Text(library.section.description)
                    }
                    .listRowBackground(theme.panel)
                    .listRowSeparator(.hidden)
                } else {
                    if !pinnedItems.isEmpty {
                        Section {
                            ForEach(pinnedItems) { collection in
                                collectionRow(collection)
                            }
                        } header: {
                            sectionHeader("Following")
                        }
                        .listSectionSeparator(.hidden)
                    }

                    if !slice.visible.isEmpty {
                        if !pinnedItems.isEmpty {
                            Section {
                                ForEach(slice.visible) { collection in
                                    collectionRow(collection)
                                }
                            } header: {
                                sectionHeader("Active")
                            }
                            .listSectionSeparator(.hidden)
                        } else {
                            ForEach(slice.visible) { collection in
                                collectionRow(collection)
                            }
                        }
                    }

                    if slice.hiddenCount > 0 {
                        Button {
                            library.showAllActive = true
                        } label: {
                            Text("Show all (\(slice.hiddenCount) more)")
                                .font(.inter(14, .semibold, relativeTo: .subheadline))
                                .foregroundStyle(theme.signal)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("pulse-show-all-active")
                        .listRowBackground(theme.panel)
                        .listRowSeparator(.hidden)
                    }
                }
            } else if library.issue == nil {
                ProgressView("Loading Pulse")
                    .listRowBackground(theme.panel)
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(0)
        .scrollContentBackground(.hidden)
        .background(theme.panel.ignoresSafeArea())
        .refreshable {
            await library.refresh(model: model, onExpired: onExpired)
            library.applyPendingLink(open: open, onMissing: onMissingLinkedCollection)
        }
    }

    @ViewBuilder
    private var statusBanners: some View {
        if let notice = library.linkNotice {
            bannerRow(notice, tint: theme.signal) {
                Button("Dismiss", systemImage: "xmark") { library.linkNotice = nil }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
                    .foregroundStyle(theme.muted)
            }
        }
        if !online, library.payload != nil {
            bannerRow("Offline. Showing saved Pulse collections.", tint: theme.muted)
        } else if let issue = library.issue {
            bannerRow(issue, tint: theme.signal)
        } else if library.showingCached, library.payload != nil {
            bannerRow("Showing saved Pulse collections.", tint: theme.muted)
        }
        if let status = library.payload?.status {
            if status.running {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Finding related articles...")
                        .font(.inter(13, relativeTo: .footnote))
                        .foregroundStyle(theme.muted)
                }
                .listRowBackground(theme.panel)
                .listRowSeparator(.hidden)
            }
            if status.failed {
                bannerRow("Grouping is delayed. Saved collections are still available; Paper will retry automatically.", tint: theme.signal)
            }
            if !status.enabled {
                bannerRow("Automatic grouping is paused. Saved collections are still available.", tint: theme.muted)
            }
        }
    }

    private func bannerRow<Accessory: View>(
        _ text: String,
        tint: Color,
        @ViewBuilder accessory: () -> Accessory = { EmptyView() }
    ) -> some View {
        HStack(spacing: 8) {
            Text(text)
                .font(.inter(13, relativeTo: .footnote))
                .foregroundStyle(tint)
            Spacer(minLength: 4)
            accessory()
        }
        .padding(.vertical, 4)
        .listRowBackground(theme.panel)
        .listRowSeparator(.hidden)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .font(.inter(13, .semibold, relativeTo: .footnote))
            .foregroundStyle(theme.muted)
            .textCase(nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 10)
            .padding(.bottom, 4)
            .padding(.horizontal, 16)
            .background(theme.panel)
            .accessibilityAddTraits(.isHeader)
            .listRowInsets(.init())
    }

    private func collectionRow(_ collection: PulseCollection) -> some View {
        let isSelected = selected == collection.id
        return Button {
            if selected != collection.id {
                library.articleFilter = library.section == .unread ? .unread : .all
            }
            open(collection.id)
        } label: {
            PulseCollectionRow(collection: collection)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isSelected] : [])
        .accessibilityIdentifier("pulse-collection-\(collection.id)")
        .listRowInsets(.init(top: 5, leading: 10, bottom: 5, trailing: 14))
        .listRowSeparator(.hidden)
        .listRowBackground(PaperRowBackground(selected: isSelected))
    }
}

private struct PulseCollectionRow: View {
    @Environment(\.paperTheme) private var theme
    let collection: PulseCollection

    private var dotColor: Color {
        if collection.newCount > 0 { return theme.accent }
        if collection.unreadCount > 0 { return theme.ink.opacity(0.55) }
        return .clear
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: "circle.fill")
                .font(.system(size: 6))
                .foregroundStyle(dotColor)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                if collection.isFollowed {
                    Text(collection.active ? "Following" : "Following · Quiet")
                        .font(.inter(11, .semibold, relativeTo: .caption2))
                        .foregroundStyle(theme.signal)
                }

                Text(collection.headline)
                    .font(.inter(15, collection.unreadCount > 0 ? .semibold : .regular, relativeTo: .headline))
                    .foregroundStyle(collection.unreadCount > 0 ? theme.ink : theme.muted)
                    .lineLimit(3)

                if !collection.scope.isEmpty {
                    Text(collection.scope)
                        .font(.inter(13, relativeTo: .subheadline))
                        .foregroundStyle(theme.muted)
                        .lineLimit(2)
                }

                metadataLine
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }

    private var metadataLine: some View {
        var parts: [String] = [
            PulseRules.countLabel(collection.publicationCount, singular: "pub"),
            PulseRules.countLabel(collection.articleCount, singular: "article")
        ]
        if collection.newCount > 0 {
            parts.append("\(collection.newCount) new")
        } else if collection.unreadCount > 0 {
            parts.append("\(collection.unreadCount) unread")
        }
        let age = PulseRules.relativeTime(from: collection.latestDate)
        if !age.isEmpty { parts.append(age) }

        return Text(parts.joined(separator: " · "))
            .font(.inter(12, relativeTo: .caption))
            .foregroundStyle(theme.faint)
    }
}
