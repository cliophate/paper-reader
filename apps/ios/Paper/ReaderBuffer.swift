import Foundation

// Only keep the current story and its immediate neighbors. Speculative reads
// must not pin articles in the offline store or mark them as opened.
@MainActor
final class ReaderBuffer {
    private struct Body {
        let article: Article
        let downloaded: Bool
    }

    private var bodies: [String: Task<Body, Error>] = [:]

    func replace(_ article: Article) {
        bodies[article.summary.id]?.cancel()
        bodies[article.summary.id] = Task { Body(article: article, downloaded: false) }
    }

    func retain(_ ids: Set<String>) {
        for (id, task) in bodies where !ids.contains(id) {
            task.cancel()
            bodies[id] = nil
        }
    }

    func load(_ id: String, api: PaperAPI, offline: OfflineLibrary, prefetch: Bool = false) async throws -> Article {
        let task: Task<Body, Error>
        if let existing = bodies[id] {
            task = existing
        } else {
            task = Task {
                if let stored = try? await offline.article(id) { return Body(article: stored, downloaded: false) }
                try Task.checkCancellation()
                guard offline.canRequestServer, !prefetch || offline.isOnline else { throw ReaderOfflineError() }
                return Body(article: try await api.article(id), downloaded: true)
            }
            bodies[id] = task
        }
        do {
            let body = try await task.value
            if !prefetch, body.downloaded, !Task.isCancelled {
                replace(body.article)
                offline.reachedServer()
                Task { await offline.recordOpened(body.article) }
            }
            return body.article
        } catch {
            if bodies[id] == task { bodies[id] = nil }
            throw error
        }
    }

    private struct ReaderOfflineError: LocalizedError {
        var errorDescription: String? { "This article hasn't been downloaded. Connect to your server to open it." }
    }
}

struct ReaderNeighbors: Equatable {
    let current: String
    let previous: String?
    let next: String?

    var adjacent: [String] { [next, previous].compactMap { $0 } }
}
