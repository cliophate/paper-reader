import Foundation

extension OfflineStore {
    func sync(api: any OfflineTransport, cap: Int, expedite: Bool, cleared: Bool,
              metadataReady: @Sendable (OfflineSnapshot) async -> Void,
              downloadProgress: @Sendable (OfflineProgress) async -> Void) async throws {
        try prepare()
        articleCap = cap
        if cleared {
            try await replay(api, expedite: expedite)
            return
        }

        let previous = try checkpoint()
        let firstDownload = previous == nil || previous?.rebuild != nil
        try await pull(api)
        guard serverSupportsSync == true else { return }
        if firstDownload { await metadataReady(try snapshot()) }

        try await replay(api, expedite: expedite)
        if try navigationNeedsRefresh() {
            _ = try await refreshNavigation(api)
            await metadataReady(try snapshot())
        }
        if try checkpoint()?.recentReadDirty == true { try await refreshRecentRead(api) }
        try await hydrateAndDownload(api, progress: downloadProgress)
    }

    private func pull(_ api: any OfflineTransport) async throws {
        var checkpoint = try self.checkpoint()
        if serverSupportsSync == nil, checkpoint != nil { serverSupportsSync = true }
        if checkpoint == nil || serverSupportsSync != true {
            let result = try await api.changes(after: nil, etag: nil)
            try Task.checkCancellation()
            switch result {
            case .unsupported:
                serverSupportsSync = false
                return
            case .notModified:
                throw PaperError.invalidResponse
            case .page(let page, _):
                serverSupportsSync = true
                if checkpoint == nil { try startRebuild(page) }
                checkpoint = try self.checkpoint()
            }
        }

        var resetSeen = false
        while let current = checkpoint {
            try Task.checkCancellation()
            if let stage = current.rebuild {
                if stage == .all {
                    try restartLegacyRebuild(current)
                } else {
                    let result = try await windowPage(api, stage: stage, after: current.continuation,
                                                      count: current.rebuildCount ?? 0, reverse: current.reverse ?? false)
                    try rebuild(result.page, at: current, reversed: result.reverse)
                }
            } else {
                let result = try await api.changes(after: current.cursor, etag: current.etag)
                try Task.checkCancellation()
                switch result {
                case .unsupported:
                    serverSupportsSync = false
                    return
                case .notModified:
                    return
                case let .page(page, etag):
                    if page.reset {
                        guard !resetSeen else { throw PaperError.invalidResponse }
                        resetSeen = true
                        try startRebuild(page)
                    } else {
                        try apply(page, etag: etag, after: current)
                        if !page.hasMore { return }
                    }
                }
            }
            checkpoint = try self.checkpoint()
        }
    }

    private func windowPage(_ api: any OfflineTransport, stage: OfflineCheckpoint.Rebuild,
                            after continuation: String, count: Int, reverse: Bool) async throws
        -> (page: EntryPage, reverse: Bool) {
        let stream: Stream = stage == .starred ? .starred : .all
        let unread = stage == .unread
        let limit = min(250, max(1, window.limit(for: stage) - count))
        func fetch(reverse: Bool) async throws -> EntryPage {
            // The server can't page backward through a search. On an oldest-first
            // server, read entries come from a bounded scan of the newest mixed pages.
            let query = stage == .recentRead && !reverse ? "is:read" : ""
            let page = try await api.entries(in: stream, matching: query, after: continuation,
                                             limit: limit, unread: unread, reverse: reverse)
            try Task.checkCancellation()
            return page
        }
        let page = try await fetch(reverse: reverse)
        if !reverse, continuation.isEmpty, page.order == "oldest" {
            return (try await fetch(reverse: true), true)
        }
        return (page, reverse)
    }

    private func refreshRecentRead(_ api: any OfflineTransport) async throws {
        var items: [Entry] = []
        var continuation = ""
        var reverse = false
        var pages = 0
        repeat {
            let result = try await windowPage(api, stage: .recentRead, after: continuation,
                                              count: items.count, reverse: reverse)
            reverse = result.reverse
            items += result.page.items.filter(\.read).prefix(window.recentRead - items.count)
            let next = reverse ? result.page.previousContinuation ?? "" : result.page.continuation
            guard next.isEmpty || next != continuation else { throw PaperError.invalidResponse }
            continuation = next
            pages += 1
        } while !continuation.isEmpty && items.count < window.recentRead && pages < (reverse ? 4 : (window.recentRead + 249) / 250)
        try self.refreshRecentRead(items)
    }

    private func replay(_ api: any OfflineTransport, expedite: Bool) async throws {
        var attempted: Set<String> = []
        while let edit = try queueHeads().first(where: {
            guard !attempted.contains($0.entryID) else { return false }
            guard let retry = $0.retry else { return true }
            guard let due = retry.due else { return false }
            return expedite || due <= .now
        }) {
            try Task.checkCancellation()
            do {
                let result = try await send(edit, api: api)
                try Task.checkCancellation()
                try resolve(edit, with: result)
            } catch PaperError.expiredSignIn {
                throw PaperError.expiredSignIn
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                var failed = edit
                failed.retry = HighlightRetry(after: error, previous: edit.retry, now: .now)
                try retry(failed)
                attempted.insert(edit.entryID)
                if case PaperError.unreachable = error { throw error }
            }
        }
    }

    private func send(_ edit: OfflineEdit, api: any OfflineTransport) async throws -> MutationResult {
        // FreshRSS and Miniflux ignore expectedRevisions. Check their live state before writing.
        // Standalone still checks the exact revision in its write transaction.
        guard var current = try await api.offlineState(edit.entryID) else { return .missing }
        let base = edit.base.value(for: edit.operation)
        for attempt in 0...3 {
            try Task.checkCancellation()
            if current.matches(edit.operation) { return .saved(current) }
            if current.value(for: edit.operation) != base { return .conflict(current) }
            if attempt == 3 { break }
            let result = try await api.update(edit.entryID, operation: edit.operation, expecting: current)
            // Compare the edited field again if another device won the revision check.
            guard case let .conflict(latest) = result else { return result }
            current = latest
        }
        throw PaperError.server(503, "This article is still changing. Paper will try again.")
    }

    private func hydrateAndDownload(_ api: any OfflineTransport,
                                    progress: @Sendable (OfflineProgress) async -> Void) async throws {
        var remaining = window.articleRequests
        var nextProgress = ContinuousClock.now
        if remaining > 0 {
            let feedIDs = try activeFeedIDs()
            let missing = try missingSummaries(limit: remaining)
            for start in stride(from: 0, to: missing.count, by: 3) {
                let group = missing[start..<min(start + 3, missing.count)]
                remaining -= group.count
                let articles = try await Self.fetch(group, api: api)
                try hydrate(articles, requested: group, feedIDs: feedIDs)
                try saveArticles(articles.filter { !$0.summary.read || $0.summary.starred }, cap: articleCap)
                nextProgress = try await reportProgress(after: nextProgress, publish: progress)
            }
        }

        try boundWindow()
        try prune(cap: articleCap)
        guard remaining > 0 else { return }
        let candidates = try downloadCandidates(cap: articleCap, limit: remaining, missingOnly: true)
        for start in stride(from: 0, to: candidates.count, by: 3) {
            let group = candidates[start..<min(start + 3, candidates.count)]
            let articles = try await Self.fetch(group, api: api)
            let saved = try saveArticles(articles, cap: articleCap)
            nextProgress = try await reportProgress(after: nextProgress, publish: progress)
            if !saved, try usage().bytes > 0 { break }
        }
    }

    private func reportProgress(after deadline: ContinuousClock.Instant,
                                publish: @Sendable (OfflineProgress) async -> Void) async throws -> ContinuousClock.Instant {
        let now = ContinuousClock.now
        guard now >= deadline else { return deadline }
        await publish(try progressSnapshot())
        return now + .milliseconds(350)
    }

    private nonisolated static func fetch(_ ids: ArraySlice<String>, api: any OfflineTransport) async throws -> [Article] {
        var results: [String: Article] = [:]
        try await withThrowingTaskGroup(of: Article?.self) { group in
            for id in ids {
                group.addTask {
                    do { return try await api.article(id) }
                    catch let PaperError.server(status, _) where status == 404 || status == 410 { return nil }
                }
            }
            for try await article in group {
                if let article { results[article.summary.id] = article }
            }
        }
        try Task.checkCancellation()
        return ids.compactMap { results[$0] }
    }

}
