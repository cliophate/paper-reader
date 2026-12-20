import Foundation

struct ReadingPosition: Codable, Equatable {
    let entryId: String
    let position: Double
    let updatedAt: String
}

struct ReadingEdit: Codable, Equatable {
    let id: String
    let position: Double
    let updatedAt: String
    var base: String?

    enum CodingKeys: CodingKey { case id, position, updatedAt, base }

    func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: CodingKeys.self)
        try fields.encode(id, forKey: .id)
        try fields.encode(position, forKey: .position)
        try fields.encode(updatedAt, forKey: .updatedAt)
        // The server requires an explicit null for an article with no previous visit.
        try fields.encode(base, forKey: .base)
    }
}

struct ReadingReceipt: Decodable {
    enum Status: String, Decodable { case saved, conflict, missing }
    let id: String
    let status: Status
    let position: Double?
    let updatedAt: String?
}

struct ReadingPositions: Codable, Equatable {
    private var recent: [String: ReadingPosition] = [:]
    private(set) var pending: [String: ReadingEdit] = [:]
    // Timestamps can tie during rapid navigation. Preserve edit order across launches.
    private var pendingOrder: [String]?

    mutating func clearCache() {
        recent.removeAll()
    }

    mutating func merge(_ updates: [ReadingPosition], keeping id: String? = nil) {
        for update in updates where update.updatedAt > (recent[update.entryId]?.updatedAt ?? "") {
            recent[update.entryId] = update
        }
        if recent.count > 200 {
            let opened = id.flatMap { recent.removeValue(forKey: $0) }
            let newest = recent.values.sorted { $0.updatedAt > $1.updatedAt }.prefix(opened == nil ? 200 : 199)
            recent = Dictionary(uniqueKeysWithValues: newest.map { ($0.entryId, $0) })
            if let opened { recent[opened.entryId] = opened }
        }
    }

    mutating func open(_ entry: Entry, article: Entry) -> Double {
        for summary in [entry, article] {
            if let value = summary.readingPosition, let date = summary.lastReadAt {
                merge([ReadingPosition(entryId: entry.id, position: value, updatedAt: date)], keeping: entry.id)
            }
        }
        if let edit = pending[entry.id], (edit.base ?? "") >= (recent[entry.id]?.updatedAt ?? "") {
            return edit.position
        }
        return recent[entry.id]?.position ?? entry.readingPosition ?? article.readingPosition ?? 0
    }

    func position(for entry: Entry) -> Double? {
        let serverDate = entry.lastReadAt ?? ""
        let saved = recent[entry.id]
        let latestDate = max(serverDate, saved?.updatedAt ?? "")
        if let edit = pending[entry.id], (edit.base ?? "") >= latestDate {
            return edit.position
        }
        if let saved, saved.updatedAt >= serverDate {
            return saved.position
        }
        return entry.readingPosition
    }

    func base(for id: String) -> String? {
        recent[id]?.updatedAt ?? pending[id]?.base
    }

    mutating func save(_ position: Double, for id: String, base: String? = nil) {
        var order = pendingOrder ?? pending.values.sorted { $0.updatedAt < $1.updatedAt }.map(\.id)
        order.removeAll { $0 == id }
        order.append(id)
        for expired in order.dropLast(200) { pending[expired] = nil }
        pendingOrder = Array(order.suffix(200))
        let date = Date.now.ISO8601Format()
        pending[id] = ReadingEdit(id: id, position: min(1, max(0, position)), updatedAt: date, base: base)
    }

    mutating func reconcile(_ receipt: ReadingReceipt, sent: ReadingEdit) {
        guard var current = pending[sent.id], current.base == sent.base else { return }
        if let date = receipt.updatedAt, let position = receipt.position {
            merge([ReadingPosition(entryId: sent.id, position: position, updatedAt: date)])
        } else {
            recent[sent.id] = nil
        }
        // A scroll during the request belongs on top of our own successful write.
        if current != sent, receipt.status == .saved {
            current.base = receipt.updatedAt
            pending[sent.id] = current
        } else {
            pending[sent.id] = nil
            pendingOrder?.removeAll { $0 == sent.id }
        }
    }
}

@MainActor
final class ReadingVisit {
    let id: String
    private let store: OfflineLibrary
    private var position: Double
    private var changed = false
    private var timer: Task<Void, Never>?

    init(id: String, position: Double, store: OfflineLibrary) {
        self.id = id
        self.position = position
        self.store = store
    }

    func begin() {
        guard timer == nil else { return }
        schedule(after: .milliseconds(1500))
    }

    func scroll(to value: Double) {
        position = value
        changed = true
        schedule(after: .milliseconds(800))
    }

    private func schedule(after delay: Duration) {
        timer?.cancel()
        timer = Task { [weak self] in
            do { try await Task.sleep(for: delay) } catch { return }
            self?.changed = true
            self?.flush()
        }
    }

    func flush() {
        timer?.cancel()
        timer = nil
        guard changed else { return }
        changed = false
        Task { [store, position, id] in await store.savePosition(position, for: id) }
    }
}
