import Foundation

extension OfflineStore {
    func sync(api: any OfflineTransport, cap: Int, expedite: Bool, cleared: Bool,
              metadataReady: @Sendable (OfflineSnapshot) async -> Void) async throws {
        try prepare()
        articleCap = cap
        if cleared {
            _ = try await replay(api, expedite: expedite)
            return
        }

        let previous = try checkpoint()
        let firstDownload = previous == nil || previous?.rebuild != nil
        try await pull(api)
        guard serverSupportsSync == true else { return }
        if firstDownload { await metadataReady(try snapshot()) }

        if try await replay(api, expedite: expedite),
           case let .updated(navigation, _) = try await api.navigation(etag: nil) {
            try Task.checkCancellation()
            try saveNavigation(navigation)
        }
        if try checkpoint()?.recentReadDirty == true { try await refreshRecentRead(api) }
        try await hydrateAndDownload(api)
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

    private func replay(_ api: any OfflineTransport, expedite: Bool) async throws -> Bool {
        var attempted: Set<String> = []
        var resolved = false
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
                resolved = true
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
        return resolved
    }

    private func send(_ edit: OfflineEdit, api: any OfflineTransport) async throws -> MutationResult {
        // FreshRSS and Miniflux ignore expectedRevisions. Check their live state before writing.
        // Standalone still checks the exact revision in its write transaction.
        guard let current = try await api.offlineState(edit.entryID) else { return .missing }
        if current.matches(edit.operation) { return .saved(current) }
        guard current.agrees(with: edit.base) else { return .conflict(current) }
        return try await api.update(edit.entryID, operation: edit.operation, expecting: current)
    }

    private func hydrateAndDownload(_ api: any OfflineTransport) async throws {
        var remaining = window.articleRequests
        let feedIDs = try activeFeedIDs()
        let missing = try missingSummaries(limit: remaining)
        for start in stride(from: 0, to: missing.count, by: 3) {
            let group = missing[start..<min(start + 3, missing.count)]
            remaining -= group.count
            let articles = try await Self.fetch(group, api: api)
            try hydrate(articles, requested: group, feedIDs: feedIDs)
            try saveArticles(articles.filter { !$0.summary.read || $0.summary.starred }, cap: articleCap)
        }

        try boundWindow()
        try prune(cap: articleCap)
        let candidates = try downloadCandidates(cap: articleCap, limit: remaining, missingOnly: true)
        for start in stride(from: 0, to: candidates.count, by: 3) {
            let group = candidates[start..<min(start + 3, candidates.count)]
            let articles = try await Self.fetch(group, api: api)
            if try !saveArticles(articles, cap: articleCap), try usage().bytes > 0 { break }
        }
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
