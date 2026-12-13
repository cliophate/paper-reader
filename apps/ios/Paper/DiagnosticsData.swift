import Foundation

struct DiagnosticsStatus: Decodable {
    struct Features: Decodable { let diagnostics: Bool? }
    let features: Features?
    var accepting: Bool { features?.diagnostics == true }
}

enum InsightEvent: String, Codable, CaseIterable {
    case articleOpened, articleReadAuto, articleMarkedRead, articleMarkedUnread, starred, unstarred
    case markAllRead, markAboveRead, markBelowRead, filterUnread, filterStarred, filterAll
    case searchUsed, focusEntered, sidebarOpened, fullArticleLoaded, fullArticleFailed, appearanceOpened
    case highlightCreated, highlightCreatedPencil, highlightRemoved, noteEdited, highlightsExported
    case kirbyNoteCreated, discussOpened, briefingOpened, highlightsScreenOpened, pullToNext
    case nextButton, previousButton, shareUsed, openedInSafari, offlineSession, syncFailed, syncSucceeded
    case appLaunched, appForegrounded
}

enum InsightTiming: String, Codable, CaseIterable {
    case launchToList, articleOpen, listLoad, syncDuration, fullArticleFetch
}

struct DiagnosticsClient: Encodable, Sendable {
    let platform = "ipados"
    let appVersion: String
    let build: String
    let os: String
    let model: String
    let installId: UUID

    static func current(defaults: UserDefaults = .standard) -> Self {
        let key = "diagnosticsInstallId"
        let id = defaults.string(forKey: key).flatMap(UUID.init(uuidString:)) ?? UUID()
        defaults.set(id.uuidString, forKey: key)
        var info = utsname()
        uname(&info)
        let model = withUnsafeBytes(of: &info.machine) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return DiagnosticsClient(
            appVersion: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
            build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "",
            os: "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)",
            model: model, installId: id
        )
    }
}

struct TimingSamples: Codable, Equatable {
    static let capacity = 256
    private(set) var count = 0
    private(set) var maxMs = 0.0
    private(set) var samples: [Double] = []

    mutating func add(_ ms: Double) {
        count += 1
        maxMs = max(maxMs, ms)
        // Reservoir sampling gives each observation the same chance of surviving a busy day.
        if samples.count < Self.capacity {
            samples.append(ms)
        } else {
            let index = Int.random(in: 0..<count)
            if index < samples.count { samples[index] = ms }
        }
    }

    struct Summary: Encodable {
        let count: Int
        let p50Ms, p90Ms, maxMs: Double
    }

    var summary: Summary {
        let sorted = samples.sorted()
        func percentile(_ percent: Int) -> Double {
            guard !sorted.isEmpty else { return 0 }
            return sorted[(sorted.count * percent - 1) / 100]
        }
        return Summary(count: count, p50Ms: percentile(50), p90Ms: percentile(90), maxMs: maxMs)
    }
}

struct UsageDay: Codable, Equatable {
    var counts: [InsightEvent: Int] = [:]
    var timings: [InsightTiming: TimingSamples] = [:]

    static func key(_ date: Date, zone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)
    }

    // Only the wire representation can leave this device. Never encode the sample reservoir.
    struct Upload: Encodable {
        let day: String
        let counts: [String: Int]
        let timings: [String: TimingSamples.Summary]
    }

    func upload(day: String) -> Upload {
        Upload(day: day, counts: Dictionary(uniqueKeysWithValues: counts.map { ($0.key.rawValue, $0.value) }),
               timings: Dictionary(uniqueKeysWithValues: timings.map { ($0.key.rawValue, $0.value.summary) }))
    }
}

struct UsageUpload: Encodable {
    let client: DiagnosticsClient
    let days: [UsageDay.Upload]
}

enum MetricKind: String, Sendable {
    case metric, diagnostic
}

// One complete request per file. Keep the receiving build and timestamp even across upgrades.
struct DiagnosticsOutbox {
    let directory: URL
    var limit = 50
    var bytes = 5_000_000

    func files() throws -> [URL] {
        let manager = FileManager.default
        guard manager.fileExists(atPath: directory.path) else { return [] }
        return try manager.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    func append(_ payload: Data, kind: MetricKind, receivedAt: Date, client: DiagnosticsClient) throws {
        guard payload.count < 2_000_000,
              let object = try JSONSerialization.jsonObject(with: payload) as? [String: Any] else { return }
        let report: [String: Any] = ["kind": kind.rawValue, "receivedAt": receivedAt.ISO8601Format(), "payload": object]
        let body = try JSONSerialization.data(withJSONObject: [
            "client": try JSONSerialization.jsonObject(with: JSONEncoder().encode(client)), "reports": [report]
        ])
        guard body.count <= min(bytes, 2_000_000) else { return }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var existing = try files()
        let last = existing.last.flatMap { Int($0.lastPathComponent.prefix(16)) } ?? 0
        let sizes = try existing.map { try $0.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0 }
        var total = sizes.reduce(body.count, +)
        for size in sizes {
            if existing.count < limit, total <= bytes { break }
            try FileManager.default.removeItem(at: existing.removeFirst())
            total -= size
        }
        // MetricKit can deliver several payloads with the same receipt timestamp.
        let name = String(format: "%016ld-%@.json", last + 1, UUID().uuidString)
        try body.write(to: directory.appendingPathComponent(name), options: .atomic)
    }
}
