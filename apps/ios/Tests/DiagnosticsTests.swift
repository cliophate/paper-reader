import Foundation
import XCTest
@testable import Paper

private actor DiagnosticsServer: DiagnosticsTransport {
    let accepting: Bool
    let response: Int
    var requests: [(String, Data)] = []
    var checks = 0
    let duringFirstPost: @Sendable () async -> Void

    init(accepting: Bool = true, response: Int = 202, duringFirstPost: @Sendable @escaping () async -> Void = {}) {
        self.duringFirstPost = duringFirstPost
        self.accepting = accepting
        self.response = response
    }

    func acceptsDiagnostics() -> Bool {
        checks += 1
        return accepting
    }

    func postDiagnostics(_ path: String, body: Data) async -> Int {
        requests.append((path, body))
        if requests.count == 1 { await duringFirstPost() }
        return response
    }
}

final class DiagnosticsTests: XCTestCase {
    private let client = DiagnosticsClient(appVersion: "1.2.3", build: "10502", os: "26.2",
                                           model: "iPad16,1", installId: UUID())
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    private let metric = Data(#"{"applicationLaunchMetrics":{"histogrammedTimeToFirstDraw":{"histogramNumBuckets":1}}}"#.utf8)
    private let diagnostic = Data(#"{"crashDiagnostics":[{"callStackTree":{"callStacks":[]}}]}"#.utf8)

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    func testOnlyExplicitStatusFeatureEnablesUploads() throws {
        func accepts(_ response: String) throws -> Bool {
            try JSONDecoder().decode(DiagnosticsStatus.self, from: Data(response.utf8)).accepting
        }
        XCTAssertTrue(try accepts(#"{"apiVersion":1,"features":{"retention":true,"diagnostics":true}}"#))
        XCTAssertFalse(try accepts(#"{"features":{"diagnostics":false}}"#))
        XCTAssertFalse(try accepts(#"{"features":{"retention":true}}"#))
        XCTAssertFalse(try accepts(#"{"diagnostics":true}"#))
    }

    func testLocalDayAndBoundedNearestRankPercentiles() throws {
        let instant = try Date("2026-01-01T01:00:00Z", strategy: .iso8601)
        XCTAssertEqual(UsageDay.key(instant, zone: try XCTUnwrap(TimeZone(secondsFromGMT: -28800))), "2025-12-31")
        XCTAssertEqual(UsageDay.key(instant, zone: try XCTUnwrap(TimeZone(secondsFromGMT: 3600))), "2026-01-01")
        var timing = TimingSamples()
        for value in (1...10).reversed() { timing.add(Double(value)) }
        XCTAssertEqual(timing.summary.p50Ms, 5)
        XCTAssertEqual(timing.summary.p90Ms, 9)
        for value in 11...1000 { timing.add(Double(value)) }
        XCTAssertEqual(timing.samples.count, TimingSamples.capacity)
        XCTAssertEqual(timing.summary.count, 1000)
        XCTAssertEqual(timing.summary.maxMs, 1000)
    }

    func testInstallIDIsStableInDefaults() throws {
        let suite = UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = DiagnosticsClient.current(defaults: defaults).installId
        XCTAssertEqual(DiagnosticsClient.current(defaults: defaults).installId, first)
        defaults.removePersistentDomain(forName: suite)
        XCTAssertNotEqual(DiagnosticsClient.current(defaults: defaults).installId, first)
    }

    @MainActor
    func testUsageOnlyContainsAllowedKeysAndNumbers() async throws {
        let store = Insights(directory: directory, client: client)
        let server = DiagnosticsServer()
        let date = Date()
        for event in InsightEvent.allCases { await store.record(event, at: date) }
        for name in InsightTiming.allCases { await store.time(name, ms: 14.5, at: date) }
        await store.time(.articleOpen, ms: .infinity, at: date)
        await store.connect(server)
        await store.flush()
        let requests = await server.requests
        XCTAssertEqual(requests.map(\.0), ["/api/diagnostics/usage"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: requests[0].1) as? [String: Any])
        XCTAssertEqual(Set(body.keys), ["client", "days"])
        let metadata = try XCTUnwrap(body["client"] as? [String: String])
        XCTAssertEqual(metadata, ["platform": "ipados", "appVersion": "1.2.3", "build": "10502",
                                  "os": "26.2", "model": "iPad16,1", "installId": client.installId.uuidString])
        let days = try XCTUnwrap(body["days"] as? [[String: Any]])
        XCTAssertEqual(days.count, 1)
        let day = try XCTUnwrap(days.first)
        XCTAssertEqual(Set(day.keys), ["day", "counts", "timings"])
        XCTAssertEqual(day["day"] as? String, UsageDay.key(date))
        let counts = try XCTUnwrap(day["counts"] as? [String: Int])
        XCTAssertEqual(Set(counts.keys), [
            "articleOpened", "articleReadAuto", "articleMarkedRead", "articleMarkedUnread", "starred", "unstarred",
            "markAllRead", "markAboveRead", "markBelowRead", "filterUnread", "filterStarred", "filterAll",
            "searchUsed", "focusEntered", "sidebarOpened", "fullArticleLoaded", "fullArticleFailed", "appearanceOpened",
            "highlightCreated", "highlightCreatedPencil", "highlightRemoved", "noteEdited", "highlightsExported",
            "kirbyNoteCreated", "discussOpened", "briefingOpened", "highlightsScreenOpened", "pullToNext", "nextButton",
            "previousButton", "shareUsed", "openedInSafari", "offlineSession", "syncFailed", "syncSucceeded",
            "appLaunched", "appForegrounded"
        ])
        XCTAssertTrue(counts.values.allSatisfy { $0 == 1 })
        let timings = try XCTUnwrap(day["timings"] as? [String: [String: Double]])
        XCTAssertEqual(Set(timings.keys), ["launchToList", "articleOpen", "listLoad", "syncDuration", "fullArticleFetch"])
        for summary in timings.values {
            XCTAssertEqual(summary, ["count": 1, "p50Ms": 14.5, "p90Ms": 14.5, "maxMs": 14.5])
        }
    }

    @MainActor
    func testCumulativeDaysSurviveRestartAndRepeatedBackgroundUpload() async throws {
        let today = Date()
        let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: today))
        let store = Insights(directory: directory, client: client)
        let server = DiagnosticsServer()
        await store.record(.starred, at: yesterday)
        await store.record(.starred, at: today)
        await store.time(.articleOpen, ms: 10, at: today)
        await store.connect(server)
        await store.flush()
        await store.connect(nil)
        let reopened = Insights(directory: directory, client: client)
        await reopened.record(.starred, at: today)
        await reopened.time(.articleOpen, ms: 20, at: today)
        await reopened.connect(server)
        let beforeBackground = await server.requests
        XCTAssertEqual(beforeBackground.count, 1)
        await reopened.flush()
        await reopened.flush()
        let requests = await server.requests
        XCTAssertEqual(requests.count, 2)
        var totals: [String: Int] = [:]
        for (_, data) in requests {
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let days = try XCTUnwrap(body["days"] as? [[String: Any]])
            for day in days {
                let key = try XCTUnwrap(day["day"] as? String)
                totals[key] = (day["counts"] as? [String: Int])?["starred"]
                if key == UsageDay.key(today) {
                    let timings = try XCTUnwrap(day["timings"] as? [String: [String: Double]])
                    XCTAssertEqual(timings["articleOpen"]?["count"], totals[key].map(Double.init))
                }
            }
        }
        XCTAssertEqual(totals, [UsageDay.key(yesterday): 1, UsageDay.key(today): 2])
    }

    @MainActor
    func testRetryReplacesTheSameDayWithoutDoubleCounting() async throws {
        let server = DiagnosticsServer(response: 503)
        let store = Insights(directory: directory, client: client)
        await store.record(.filterAll)
        await store.receive(metric, kind: .metric)
        await store.connect(server)
        await store.flush()
        await store.connect(nil)
        let retry = Insights(directory: directory, client: client, now: { Date(timeIntervalSinceNow: 120) })
        let recovered = DiagnosticsServer()
        await retry.connect(recovered)
        await retry.flush()
        let attempts = await server.requests
        let sent = await recovered.requests
        XCTAssertEqual(sent.map(\.0), ["/api/diagnostics/usage", "/api/diagnostics/reports"])
        let original = try JSONSerialization.jsonObject(with: XCTUnwrap(attempts.first).1) as? NSDictionary
        let repeated = try JSONSerialization.jsonObject(with: XCTUnwrap(sent.first).1) as? NSDictionary
        XCTAssertEqual(original, repeated)
        XCTAssertTrue(try DiagnosticsOutbox(directory: directory.appendingPathComponent("reports")).files().isEmpty)
    }

    @MainActor
    func testEventsDuringUploadStayPending() async throws {
        let store = Insights(directory: directory, client: client)
        let date = Date()
        let server = DiagnosticsServer { await store.record(.articleOpened, at: date) }
        await store.record(.articleOpened, at: date)
        await store.connect(server)
        await store.flush()
        let requests = await server.requests
        XCTAssertEqual(requests.count, 2)
        let body = try JSONSerialization.jsonObject(with: XCTUnwrap(requests.last).1) as? [String: Any]
        let day = (body?["days"] as? [[String: Any]])?.first
        XCTAssertEqual(day?["counts"] as? [String: Int], ["articleOpened": 2])
    }

    @MainActor
    func testDisablingDuringUploadCancelsRemainingReportsWithoutRecreatingFiles() async throws {
        let store = Insights(directory: directory, client: client)
        let server = DiagnosticsServer { await store.setEnabled(false) }
        await store.receive(metric, kind: .metric)
        await store.receive(diagnostic, kind: .diagnostic)
        await store.connect(server)
        await store.flush()
        let requests = await server.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
    }

    func testReportBoundsEvictOldest() throws {
        var queue = DiagnosticsOutbox(directory: directory, limit: 2)
        let date = Date()
        try queue.append(metric, kind: .metric, receivedAt: date, client: client)
        let oldest = try XCTUnwrap(queue.files().first)
        try queue.append(metric, kind: .metric, receivedAt: date, client: client)
        try queue.append(metric, kind: .metric, receivedAt: date, client: client)
        XCTAssertEqual(try queue.files().count, 2)
        XCTAssertFalse(FileManager.default.fileExists(atPath: oldest.path))
        queue.bytes = try Data(contentsOf: XCTUnwrap(queue.files().first)).count
        try queue.append(metric, kind: .metric, receivedAt: date.addingTimeInterval(3), client: client)
        XCTAssertEqual(try queue.files().count, 1)
        try queue.append(Data(repeating: 0, count: 2_000_001), kind: .metric, receivedAt: date, client: client)
        XCTAssertEqual(try queue.files().count, 1)
    }

    @MainActor
    func testMetricKitFixturesAreRawObjectsAndAcknowledgementsDrainDisk() async throws {
        let store = Insights(directory: directory, client: client)
        let date = Date()
        await store.receive(metric, kind: .metric, at: date)
        await store.receive(diagnostic, kind: .diagnostic, at: date.addingTimeInterval(1))
        let reopened = Insights(directory: directory, client: client)
        let server = DiagnosticsServer(response: 204)
        await reopened.connect(server)
        await reopened.flush()
        let requests = await server.requests
        XCTAssertEqual(requests.count, 2)
        for (index, request) in requests.enumerated() {
            XCTAssertEqual(request.0, "/api/diagnostics/reports")
            let body = try XCTUnwrap(JSONSerialization.jsonObject(with: request.1) as? [String: Any])
            XCTAssertEqual(Set(body.keys), ["client", "reports"])
            let report = try XCTUnwrap((body["reports"] as? [[String: Any]])?.first)
            XCTAssertEqual(Set(report.keys), ["kind", "receivedAt", "payload"])
            XCTAssertEqual(report["kind"] as? String, index == 0 ? "metric" : "diagnostic")
            XCTAssertEqual(report["receivedAt"] as? String, date.addingTimeInterval(Double(index)).ISO8601Format())
            let fixture = try JSONSerialization.jsonObject(with: index == 0 ? metric : diagnostic) as? NSDictionary
            XCTAssertEqual(report["payload"] as? NSDictionary, fixture)
        }
        XCTAssertTrue(try DiagnosticsOutbox(directory: directory.appendingPathComponent("reports")).files().isEmpty)
    }

    @MainActor
    func testCapabilityBackoffAndOptOut() async throws {
        let store = Insights(directory: directory, client: client)
        let server = DiagnosticsServer(accepting: false)
        await store.record(.searchUsed)
        await store.receive(metric, kind: .metric)
        await store.connect(server)
        await store.flush()
        let requests = await server.requests
        XCTAssertTrue(requests.isEmpty)
        let checks = await server.checks
        XCTAssertEqual(checks, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: directory.path))
        await store.setEnabled(false)
        await store.record(.articleOpened)
        await store.time(.articleOpen, ms: 20)
        await store.receive(diagnostic, kind: .diagnostic)
        await store.flush()
        XCTAssertFalse(FileManager.default.fileExists(atPath: directory.path))
        await store.setEnabled(true)
        await store.connect(server)
        let after = await server.checks
        XCTAssertEqual(after, checks)
    }

    @MainActor
    func testUnacknowledgedReportsBackOffAcrossLaunches() async throws {
        let server = DiagnosticsServer(response: 200)
        for attempt in 1...2 {
            let store = Insights(directory: directory, client: client)
            if attempt == 1 { await store.receive(diagnostic, kind: .diagnostic) }
            await store.connect(server)
            await store.flush()
            await store.connect(nil)
        }
        let requests = await server.requests
        XCTAssertEqual(requests.count, 1)
        XCTAssertEqual(try DiagnosticsOutbox(directory: directory.appendingPathComponent("reports")).files().count, 1)
    }
}
