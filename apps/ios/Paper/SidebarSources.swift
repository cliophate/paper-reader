import Foundation

struct SidebarSources {
    let folders: [Folder]
    let feeds: [Feed]
    let hidden: Int
    let counts: [Stream: Int]

    init(_ navigation: NavigationSnapshot, filter: ReadFilter, stars: [Stream: Int]?) {
        var seen = Set<String>()
        var hiddenCount = 0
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
                if count == 0 { hiddenCount += 1 }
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
            guard totals[key] != 0 else {
                if folder.feeds.isEmpty { hiddenCount += 1 }
                return nil
            }
            return Folder(id: folder.id, title: folder.title, unread: folder.unread, feeds: members)
        }
        feeds = visibleFeeds(navigation.uncategorized)
        hidden = hiddenCount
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
