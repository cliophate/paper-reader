import Foundation

struct SidebarSources {
    let folders: [Folder]
    let feeds: [Feed]
    let counts: [Stream: Int]

    init(_ navigation: NavigationSnapshot, filter: ReadFilter, stars: [Stream: Int]?) {
        var seen = Set<String>()
        var totals = [Stream: Int]()
        func visibleFeeds(_ feeds: [Feed]) -> [Feed] {
            feeds.filter { feed in
                guard seen.insert(feed.id).inserted else { return false }
                let key = Stream.feed(feed.id)
                let count: Int? = switch filter {
                case .unread: feed.unread
                case .starred: stars.map { $0[key, default: 0] }
                case .all, .read: nil
                }
                totals[key] = count
                return count != 0
            }
        }

        var folderSeen = Set<String>()
        folders = navigation.folders.compactMap { folder in
            let members = visibleFeeds(folder.feeds)
            let key = Stream.category(folder.id)
            switch filter {
            case .unread: totals[key] = folder.unread
            case .starred:
                totals[key] = stars.map { counts in
                    folderSeen.removeAll(keepingCapacity: true)
                    var sum = 0
                    for feed in folder.feeds where folderSeen.insert(feed.id).inserted {
                        sum += counts[.feed(feed.id), default: 0]
                    }
                    return sum
                }
            case .all, .read: break
            }
            guard totals[key] != 0 else { return nil }
            return Folder(id: folder.id, title: folder.title, unread: folder.unread, feeds: members)
        }
        feeds = visibleFeeds(navigation.uncategorized)
        counts = totals
    }
}

struct SidebarCounts {
    var stars: [Stream: Int]?
    var views: [String: PaperAPI.ViewCount] = [:]

    @concurrent static func starred(api: any OfflineTransport, offline: OfflineLibrary, total: Int) async throws -> [Stream: Int] {
        if total == 0 { return [:] }
        let cached = await offline.starCounts()
        if cached[.all] == total { return cached }
        guard await offline.isOnline else { return cached }

        // A large library can have more stars than the offline window. Don't hide
        // a source on the strength of a partial page.
        var counts: [Stream: Int] = [:]
        var cursor = ""
        var seen = Set<String>()
        var cursors = Set<String>()
        repeat {
            try Task.checkCancellation()
            let page = try await api.entries(in: .starred, matching: "", after: cursor, limit: 250,
                                             unread: false, reverse: false)
            try Task.checkCancellation()
            for entry in await offline.projected(page.items) where entry.starred && seen.insert(entry.id).inserted {
                counts[.feed(entry.feedId), default: 0] += 1
                for label in entry.labels ?? [] {
                    if let id = label.id { counts[.label(id), default: 0] += 1 }
                }
            }
            guard cursors.insert(page.continuation).inserted else { throw PaperError.invalidResponse }
            cursor = page.continuation
        } while !cursor.isEmpty
        return counts
    }
}

struct FolderRequest: Equatable {
    struct Candidate: Equatable {
        let id: String
        let title: String
    }

    let current: String
    let filter: StoryFilter
    let candidates: [Candidate]
    let online: Bool

    init?(current: String, filter: StoryFilter, navigation: NavigationSnapshot,
          stars: [Stream: Int]?, online: Bool) {
        guard filter.query.isEmpty else { return nil }
        let folders = navigation.folders
        let start: Int
        switch filter.stream {
        case .category(let id):
            guard let index = folders.firstIndex(where: { $0.id == id }) else { return nil }
            start = index + 1
        case .feed(let id):
            // A feed can belong to several folders. The sidebar shows it under the first.
            start = folders.firstIndex { $0.feeds.contains { $0.id == id } }.map { $0 + 1 } ?? 0
        case .label, .view: start = 0
        case .all, .starred: return nil
        }
        let remaining = folders.dropFirst(start).compactMap { folder -> Candidate? in
            if filter.readFilter == .unread, folder.unread == 0 { return nil }
            if filter.readFilter == .starred, let stars,
               !folder.feeds.contains(where: { stars[.feed($0.id), default: 0] > 0 }) { return nil }
            return Candidate(id: folder.id, title: folder.title)
        }
        guard !remaining.isEmpty else { return nil }
        self.current = current
        self.filter = filter
        self.online = online
        candidates = remaining
    }

    @MainActor
    func load(api: any OfflineTransport, offline: OfflineLibrary, onExpired: @MainActor () -> Void) async -> FolderPage? {
        for folder in candidates {
            let destination = StoryFilter(stream: .category(folder.id), query: "", readFilter: filter.readFilter)
            let page = StoryListModel()
            await page.reset(to: destination, api: api, offline: offline, onExpired: onExpired)
            // Projection can remove every match on a page. A label or view can also
            // end on the same article that starts the folder.
            while !Task.isCancelled {
                guard page.issue == nil, page.confirmedPage || page.showingLocal else { return nil }
                if let first = page.entries.first(where: { $0.id != current }) {
                    return FolderPage(request: self, title: folder.title, filter: destination, stories: page, first: first)
                }
                guard let next = page.nextPage else { break }
                await page.loadNextPage(next, api: api, offline: offline, filter: destination, onExpired: onExpired)
            }
            if Task.isCancelled { return nil }
        }
        return nil
    }
}

struct FolderPage {
    let request: FolderRequest
    let title: String
    let filter: StoryFilter
    let stories: StoryListModel
    let first: Entry
}
