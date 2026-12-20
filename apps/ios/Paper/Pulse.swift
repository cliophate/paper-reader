import Foundation

struct PulseSource: Codable, Identifiable, Equatable, Sendable {
    var linkNumber: Int64? = nil
    var stateRevision: Int64? = nil
    let id: String
    let feedId: String
    var read: Bool
    let publication: String
    let domain: String
    let title: String
    let url: String
    let author: String
    let publishedAt: String
    let timestamp: Int64
    let thumbnailUrl: String
    var isNew: Bool
    let sequence: Int
    var development: String? = nil
    let addedAt: String

    var date: Date? {
        if timestamp > 0 { return Date(timeIntervalSince1970: Double(timestamp) / 1000) }
        return paperLibraryDate(publishedAt)
    }

    var originalURL: URL? {
        URL(string: url, encodingInvalidCharacters: false)?.readerLink
    }
}

struct PulseSummaryLine: Codable, Equatable, Sendable {
    let text: String
    let entryIds: [String]
}

struct PulseCatchUp: Codable, Equatable, Sendable {
    let latest: [PulseSummaryLine]
    let background: [PulseSummaryLine]
}

enum StoryChoice: Codable, Equatable, Hashable, Sendable {
    case follow
    case mute
    case snooze(until: Int64)

    private enum CodingKeys: String, CodingKey {
        case kind, until
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch kind {
        case "follow":
            self = .follow
        case "mute":
            self = .mute
        case "snooze":
            let until = try container.decode(Int64.self, forKey: .until)
            self = .snooze(until: until)
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .kind,
                in: container,
                debugDescription: "Unknown story choice kind: \(kind)"
            )
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .follow:
            try container.encode("follow", forKey: .kind)
        case .mute:
            try container.encode("mute", forKey: .kind)
        case .snooze(let until):
            try container.encode("snooze", forKey: .kind)
            try container.encode(until, forKey: .until)
        }
    }

    var kindValue: String {
        switch self {
        case .follow: "follow"
        case .mute: "mute"
        case .snooze: "snooze"
        }
    }

    var isHidden: Bool {
        switch self {
        case .follow: false
        case .mute, .snooze: true
        }
    }

    func displayLabel(locale: Locale = .current) -> String {
        switch self {
        case .follow:
            return "Following"
        case .mute:
            return "Muted"
        case .snooze(let until):
            let date = Date(timeIntervalSince1970: Double(until) / 1000)
            let formatted = date.formatted(
                Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale)
            )
            return "Snoozed until \(formatted)"
        }
    }
}

struct SavedStoryChoice: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let headline: String
    let choice: StoryChoice
}

struct CollectionAlias: Codable, Equatable, Sendable {
    let id: String
    var linkNumber: Int64? = nil
    let targetId: String
}

struct PulseStatus: Codable, Equatable, Sendable {
    let enabled: Bool
    let running: Bool
    let lastCompletedAt: String?
    let failed: Bool
}

struct PulseCollection: Codable, Identifiable, Equatable, Sendable {
    var followed: Bool? = nil
    var closed: Bool? = nil
    var closedAt: String? = nil
    var linkNumber: Int64? = nil
    let id: String
    let headline: String
    let scope: String
    let createdAt: String
    let updatedAt: String
    let revision: Int
    var questionsRevision: String? = nil
    var seenThrough: Int
    var newCount: Int
    var unreadCount: Int
    let publicationCount: Int
    let articleCount: Int
    let latestPublishedAt: String
    let recentArticleCount: Int
    let recentPublicationCount: Int
    let active: Bool
    let archived: Bool
    let quiet: Bool
    var sources: [PulseSource]
    var catchUp: PulseCatchUp? = nil

    var isFollowed: Bool { followed == true }
    var readCount: Int { max(0, articleCount - unreadCount) }
    var latestDate: Date? { paperLibraryDate(latestPublishedAt) }
    var unreadSourceIDs: [String] { sources.filter { !$0.read }.map(\.id) }

    func filteredSources(_ filter: PulseArticleFilter, including includeID: String? = nil) -> [PulseSource] {
        sources
            .filter { source in
                if source.id == includeID { return true }
                switch filter {
                case .all: return true
                case .new: return source.isNew
                case .unread: return !source.read
                case .read: return source.read
                }
            }
            .sorted { $0.timestamp > $1.timestamp }
    }

    func visibleCatchUp(summariesEnabled: Bool) -> (latest: [PulseSummaryLine], background: [PulseSummaryLine]) {
        guard summariesEnabled, let catchUp else { return ([], []) }
        let newIDs = Set(sources.filter(\.isNew).map(\.id))
        let latest = catchUp.latest.filter { line in
            line.entryIds.allSatisfy { newIDs.contains($0) }
        }
        return (latest, catchUp.background)
    }

    func acknowledgingVisit(through sequence: Int) -> PulseCollection {
        var copy = self
        copy.sources = sources.map { source in
            var updated = source
            updated.isNew = source.isNew && source.sequence > sequence
            return updated
        }
        copy.newCount = copy.sources.count(where: \.isNew)
        copy.seenThrough = max(sequence, seenThrough)
        return copy
    }

    func markingRead(_ ids: Set<String>) -> PulseCollection {
        guard !ids.isEmpty else { return self }
        var copy = self
        copy.sources = sources.map { source in
            guard ids.contains(source.id) else { return source }
            var updated = source
            updated.read = true
            updated.isNew = false
            return updated
        }
        copy.unreadCount = copy.sources.count(where: { !$0.read })
        copy.newCount = copy.sources.count(where: \.isNew)
        return copy
    }
}

struct PulsePayload: Codable, Equatable, Sendable {
    var storyChoices: [SavedStoryChoice]? = nil
    var useStoryChoicesInBriefings: Bool? = nil
    var collections: [PulseCollection]
    var collectionAliases: [CollectionAlias]? = nil
    let revision: String
    let status: PulseStatus

    func resolvedCollection(for link: PaperPulseLink) -> PulseCollection? {
        if let id = link.collectionID {
            if let direct = collections.first(where: { $0.id == id }) { return direct }
            if let targetID = collectionAliases?.first(where: { $0.id == id })?.targetId,
               let target = collections.first(where: { $0.id == targetID }) {
                return target
            }
        }
        if let number = link.linkNumber {
            if let direct = collections.first(where: { $0.linkNumber == number }) { return direct }
            if let targetID = collectionAliases?.first(where: { $0.linkNumber == number })?.targetId,
               let target = collections.first(where: { $0.id == targetID }) {
                return target
            }
        }
        return nil
    }

    func collection(for id: String) -> PulseCollection? {
        if let direct = collections.first(where: { $0.id == id }) { return direct }
        if let targetID = collectionAliases?.first(where: { $0.id == id })?.targetId {
            return collections.first(where: { $0.id == targetID })
        }
        return nil
    }

    func acknowledgingVisit(collectionID: String, sequence: Int) -> PulsePayload {
        var copy = self
        copy.collections = collections.map { collection in
            collection.id == collectionID ? collection.acknowledgingVisit(through: sequence) : collection
        }
        return copy
    }

    func markingRead(_ ids: Set<String>) -> PulsePayload {
        guard !ids.isEmpty else { return self }
        var copy = self
        copy.collections = collections.map { $0.markingRead(ids) }
        return copy
    }

    func applyingReadStates(_ states: [String: Bool]) -> PulsePayload? {
        guard !states.isEmpty else { return nil }
        var changed = false
        let updated = collections.map { collection -> PulseCollection in
            var copy = collection
            var collectionChanged = false
            for index in copy.sources.indices {
                let id = copy.sources[index].id
                if let read = states[id], copy.sources[index].read != read {
                    copy.sources[index].read = read
                    if read { copy.sources[index].isNew = false }
                    collectionChanged = true
                }
            }
            guard collectionChanged else { return collection }
            changed = true
            copy.unreadCount = copy.sources.count(where: { !$0.read })
            copy.newCount = copy.sources.count(where: \.isNew)
            return copy
        }
        guard changed else { return nil }
        var copy = self
        copy.collections = updated
        return copy
    }
}

struct CollectionAnswer: Codable, Equatable, Sendable {
    let text: String
    let entryIds: [String]
}

enum CoverageFeedbackAction: String, Codable, Equatable, Sendable {
    case notSame = "not_same"
    case notUseful = "not_useful"
    case merge = "merge"
}

struct CoverageFeedback: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let action: CoverageFeedbackAction
    let clusterId: String
    let entryId: String
    let targetClusterId: String
    let createdAt: String
}

enum PulseSection: String, CaseIterable, Identifiable, Hashable, Sendable {
    case active
    case unread
    case quiet
    case small
    case archived

    var id: Self { self }

    var title: String {
        switch self {
        case .active: "Active"
        case .unread: "Unread"
        case .quiet: "Quiet"
        case .small: "Small"
        case .archived: "Archived"
        }
    }

    var description: String {
        switch self {
        case .active: "At least two publications covered the story in the last 72 hours."
        case .unread: "Active and quiet collections with articles you have yet to read."
        case .quiet: "These collections have coverage from the last seven days, with fewer than two publications covering the story in the last 72 hours."
        case .small: "Collections with fewer than three articles or fewer than two publications."
        case .archived: "The newest article in each collection is more than seven days old."
        }
    }

    var emptyHeading: String {
        switch self {
        case .active: "No active collections yet"
        case .unread: "No unread collections"
        case .quiet: "No quiet collections yet"
        case .small: "No small collections"
        case .archived: "No archived collections"
        }
    }
}

enum PulseArticleFilter: String, CaseIterable, Identifiable, Hashable, Sendable {
    case new
    case unread
    case read
    case all

    var id: Self { self }

    var title: String {
        switch self {
        case .new: "New"
        case .unread: "Unread"
        case .read: "Read"
        case .all: "All"
        }
    }
}

enum PulseSnoozePreset: String, CaseIterable, Identifiable, Hashable, Sendable {
    case tomorrow
    case week
    case custom

    var id: Self { self }

    var title: String {
        switch self {
        case .tomorrow: "Tomorrow at 8 am"
        case .week: "Next week at 8 am"
        case .custom: "Custom time"
        }
    }
}

struct PulseMarkReadResult: Equatable, Sendable {
    let count: Int
    let revisions: [String: Int64]
    let undoTokens: [String]
}

enum PulseRules {
    static let activeVisible = 25
    static let newMinArticles = 3
    static let newMinPublications = 2

    struct PartitionedSections: Equatable, Sendable {
        let following: [PulseCollection]
        let active: [PulseCollection]
        let unread: [PulseCollection]
        let quiet: [PulseCollection]
        let small: [PulseCollection]
        let archived: [PulseCollection]

        func collections(in section: PulseSection) -> [PulseCollection] {
            switch section {
            case .active: active
            case .unread: unread
            case .quiet: quiet
            case .small: small
            case .archived: archived
            }
        }

        func pinned(in section: PulseSection) -> [PulseCollection] {
            section == .active ? following : []
        }

        func visibleCollections(
            in section: PulseSection,
            showAllActive: Bool,
            selectedID: String? = nil
        ) -> (visible: [PulseCollection], hiddenCount: Int) {
            let list = collections(in: section)
            guard section == .active, !showAllActive else { return (list, 0) }
            let selectedIndex = selectedID.flatMap { id in list.firstIndex { $0.id == id } }
            let limit = max(PulseRules.activeVisible, (selectedIndex ?? -1) + 1)
            guard list.count > limit else { return (list, 0) }
            return (Array(list.prefix(limit)), list.count - limit)
        }

        func totalCount(in section: PulseSection) -> Int {
            pinned(in: section).count + collections(in: section).count
        }
    }

    static func collectionSection(_ collection: PulseCollection) -> PulseSection {
        if collection.isFollowed { return .active }
        if collection.archived { return .archived }
        if collection.articleCount < newMinArticles || collection.publicationCount < newMinPublications {
            return .small
        }
        return collection.active ? .active : .quiet
    }

    static func partition(_ collections: [PulseCollection]) -> PartitionedSections {
        var following: [PulseCollection] = []
        var active: [PulseCollection] = []
        var unread: [PulseCollection] = []
        var quiet: [PulseCollection] = []
        var small: [PulseCollection] = []
        var archived: [PulseCollection] = []

        for collection in collections {
            let home = collectionSection(collection)
            if collection.isFollowed {
                following.append(collection)
            } else {
                switch home {
                case .active: active.append(collection)
                case .quiet: quiet.append(collection)
                case .small: small.append(collection)
                case .archived: archived.append(collection)
                case .unread: break
                }
            }
            if (home == .active || home == .quiet) && collection.unreadCount > 0 {
                unread.append(collection)
            }
        }

        return PartitionedSections(
            following: following,
            active: active,
            unread: unread,
            quiet: quiet,
            small: small,
            archived: archived
        )
    }

    static func snoozeDate(
        for preset: PulseSnoozePreset,
        custom: Date = .now,
        now: Date = .now,
        calendar: Calendar = .current
    ) -> Date {
        switch preset {
        case .custom:
            return custom
        case .tomorrow, .week:
            let days = preset == .tomorrow ? 1 : 7
            let shifted = calendar.date(byAdding: .day, value: days, to: now) ?? now
            return calendar.date(bySettingHour: 8, minute: 0, second: 0, of: shifted) ?? shifted
        }
    }

    static func relativeTime(from date: Date?, now: Date = .now, calendar: Calendar = .current) -> String {
        guard let date else { return "" }
        let minutes = Int(floor(now.timeIntervalSince(date) / 60))
        if minutes < 0 || minutes >= 7 * 1440 {
            let sameYear = calendar.component(.year, from: date) == calendar.component(.year, from: now)
            if sameYear {
                return date.formatted(.dateTime.month(.abbreviated).day())
            }
            return date.formatted(.dateTime.month(.abbreviated).day().year())
        }
        if minutes == 0 { return "Now" }
        if minutes < 60 { return "\(minutes) min" }
        if minutes < 1440 { return "\(minutes / 60) h" }
        return date.formatted(.dateTime.weekday(.abbreviated))
    }

    static func countLabel(_ count: Int, singular: String, plural: String? = nil) -> String {
        let word = count == 1 ? singular : (plural ?? singular + "s")
        return "\(count.formatted()) \(word)"
    }
}

extension PaperAPI {
    @concurrent
    func pulse() async throws -> PulsePayload {
        let (data, _) = try await request("/api/pulse")
        return try decode(data)
    }

    @concurrent
    func setStoryChoice(collectionID: String, choice: StoryChoice?) async throws {
        struct Body: Encodable, Sendable {
            let collectionId: String
            let kind: String
            let until: Int64?
        }
        struct Response: Decodable, Sendable {
            let ok: Bool
        }
        let body: Body
        switch choice {
        case .follow:
            body = Body(collectionId: collectionID, kind: "follow", until: nil)
        case .mute:
            body = Body(collectionId: collectionID, kind: "mute", until: nil)
        case .snooze(let until):
            body = Body(collectionId: collectionID, kind: "snooze", until: until)
        case nil:
            body = Body(collectionId: collectionID, kind: "clear", until: nil)
        }
        let response: Response = try await post("/api/pulse/choice", body: body)
        guard response.ok else { throw PaperError.invalidResponse }
    }

    @concurrent
    func setPulseBriefingSettings(enabled: Bool) async throws {
        struct Body: Encodable, Sendable {
            let enabled: Bool
        }
        struct Response: Decodable, Sendable {
            let ok: Bool
        }
        let response: Response = try await post("/api/pulse/briefing-settings", body: Body(enabled: enabled))
        guard response.ok else { throw PaperError.invalidResponse }
    }

    @concurrent
    func visitPulse(collectionID: String, sequence: Int) async throws {
        struct Body: Encodable, Sendable {
            let collectionId: String
            let sequence: Int
        }
        struct Response: Decodable, Sendable {
            let ok: Bool
        }
        let response: Response = try await post("/api/pulse/visit", body: Body(collectionId: collectionID, sequence: sequence))
        guard response.ok else { throw PaperError.invalidResponse }
    }

    @concurrent
    func pulseFeedback(
        action: CoverageFeedbackAction,
        clusterID: String,
        entryID: String = "",
        targetClusterID: String = ""
    ) async throws -> CoverageFeedback {
        struct Body: Encodable, Sendable {
            let action: CoverageFeedbackAction
            let clusterId: String
            let entryId: String
            let targetClusterId: String
        }
        return try await post(
            "/api/pulse/feedback",
            body: Body(action: action, clusterId: clusterID, entryId: entryID, targetClusterId: targetClusterID)
        )
    }

    @concurrent
    func removePulseFeedback(_ id: String) async throws {
        struct Response: Decodable, Sendable {
            let ok: Bool
        }
        let segment = try Self.pulsePathSegment(id)
        let (data, _) = try await request("/api/pulse/feedback/\(segment)", method: "DELETE")
        let response: Response = try decode(data)
        guard response.ok else { throw PaperError.invalidResponse }
    }

    @concurrent
    func collectionSuggestions(collectionID: String, revision: String, refresh: Bool) async throws -> [String] {
        struct Body: Encodable, Sendable {
            let revision: String
            let refresh: Bool
        }
        struct Response: Decodable, Sendable {
            let questions: [String]
        }
        let segment = try Self.pulsePathSegment(collectionID)
        let response: Response = try await post(
            "/api/discussion/collection/\(segment)/suggestions",
            body: Body(revision: revision, refresh: refresh),
            timeout: 90
        )
        return response.questions
    }

    @concurrent
    func collectionAnswer(
        collectionID: String,
        revision: String,
        question: String,
        previousAnswer: String? = nil
    ) async throws -> CollectionAnswer {
        struct Body: Encodable, Sendable {
            let revision: String
            let question: String
            let previousAnswer: String?
        }
        let segment = try Self.pulsePathSegment(collectionID)
        return try await post(
            "/api/discussion/collection/\(segment)/answer",
            body: Body(revision: revision, question: question, previousAnswer: previousAnswer),
            timeout: 90
        )
    }

    @concurrent
    func markPulseEntriesRead(
        ids: [String],
        expectedRevisions: [String: Int64]? = nil
    ) async throws -> PulseMarkReadResult {
        struct Body: Encodable, Sendable {
            let ids: [String]
            let operation = "read"
            let origin = "pulse"
            let expectedRevisions: [String: Int64]?
            let undo = true
        }
        struct Response: Decodable, Sendable {
            let ok: Bool
            let revisions: [String: Int64]?
            let undoToken: String?
        }

        var uniqueIDs: [String] = []
        var seen = Set<String>()
        for id in ids where seen.insert(id).inserted {
            uniqueIDs.append(id)
        }
        guard !uniqueIDs.isEmpty else {
            return PulseMarkReadResult(count: 0, revisions: [:], undoTokens: [])
        }

        var revisions: [String: Int64] = [:]
        var undoTokens: [String] = []
        var completed = 0
        var canUndo = true

        do {
            for offset in stride(from: 0, to: uniqueIDs.count, by: 1_000) {
                let batch = Array(uniqueIDs[offset..<min(offset + 1_000, uniqueIDs.count)])
                let batchRevisions: [String: Int64]?
                if let expectedRevisions {
                    var filtered: [String: Int64] = [:]
                    for id in batch {
                        if let rev = expectedRevisions[id] { filtered[id] = rev }
                    }
                    batchRevisions = filtered
                } else {
                    batchRevisions = nil
                }
                let result: Response = try await post(
                    "/api/entries/state",
                    body: Body(ids: batch, expectedRevisions: batchRevisions)
                )
                guard result.ok else { throw PaperError.invalidResponse }
                canUndo = canUndo && result.revisions != nil
                if let returned = result.revisions {
                    revisions.merge(returned) { _, latest in latest }
                }
                if let token = result.undoToken, !token.isEmpty {
                    undoTokens.append(token)
                }
                completed += batch.count
            }
        } catch {
            if !undoTokens.isEmpty {
                do {
                    try await undoPulseRead(undoTokens)
                } catch {
                    throw PaperError.server(
                        409,
                        "Some articles changed, and Paper could not undo every completed batch. Refresh the list before retrying."
                    )
                }
            } else if completed > 0, !canUndo {
                throw PaperError.server(
                    409,
                    "\(completed) articles were updated before the request failed. Refresh the list before retrying."
                )
            }
            throw error
        }

        return PulseMarkReadResult(count: uniqueIDs.count, revisions: revisions, undoTokens: undoTokens)
    }

    @concurrent
    func markPulseEntriesUnread(ids: [String]) async throws {
        struct Body: Encodable, Sendable {
            let ids: [String]
            let operation = "unread"
            let origin = "pulse"
        }
        struct Response: Decodable, Sendable {
            let ok: Bool
        }
        for offset in stride(from: 0, to: ids.count, by: 1_000) {
            let batch = Array(ids[offset..<min(offset + 1_000, ids.count)])
            let result: Response = try await post("/api/entries/state", body: Body(ids: batch))
            guard result.ok else { throw PaperError.invalidResponse }
        }
    }

    @concurrent
    func undoPulseRead(_ tokens: [String]) async throws {
        var failed = false
        for token in tokens.reversed() {
            do {
                try await undoRead(token)
            } catch {
                if tokens.count == 1 { throw error }
                failed = true
            }
        }
        if failed {
            throw PaperError.server(
                409,
                "Paper could not undo every batch. Some articles may have changed elsewhere. Refresh the list."
            )
        }
    }

    private static func pulsePathSegment(_ id: String) throws -> String {
        guard !id.isEmpty, id.utf8.allSatisfy({
            (48...57).contains($0) || (65...90).contains($0) || (97...122).contains($0) || $0 == 45 || $0 == 95
        }) else { throw PaperError.invalidResponse }
        return id
    }
}
