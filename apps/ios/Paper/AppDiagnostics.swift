import Foundation
import MetricKit
import os
import OSLog
import SwiftUI
import UIKit

extension PaperAPI: DiagnosticsTransport {
    @concurrent
    func acceptsDiagnostics() async throws -> Bool {
        let (data, _) = try await request("/api/status")
        let status: DiagnosticsStatus = try decode(data)
        return status.accepting
    }

    @concurrent
    func postDiagnostics(_ path: String, body: Data) async throws -> Int {
        let (_, response) = try await request(path, method: "POST", body: body)
        return response.statusCode
    }
}

private final class MetricSubscriber: NSObject, MXMetricManagerSubscriber, Sendable {
    func didReceive(_ payloads: [MXMetricPayload]) {
        let received = Date()
        for payload in payloads {
            let data = payload.jsonRepresentation()
            Task { await Diagnostics.store.value.receive(data, kind: .metric, at: received) }
        }
    }

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        let received = Date()
        for payload in payloads {
            let data = payload.jsonRepresentation()
            Task { await Diagnostics.store.value.receive(data, kind: .diagnostic, at: received) }
        }
    }
}

@MainActor
enum Diagnostics {
    nonisolated static let preference = "sendDiagnostics"
    private static let subscriber = MetricSubscriber()
    private(set) static var enabled = false
    private static var launchTimer: PerformanceTrace.Interval?
    private static var articleTimer: PerformanceTrace.Interval?
    private static var selected: String?
    private static var backgroundID = UIBackgroundTaskIdentifier.invalid
    private static var pending: Task<Void, Never>?

    fileprivate static let store = Task.detached(priority: .utility) {
        var directory = URL.applicationSupportDirectory.appendingPathComponent("Diagnostics")
        #if DEBUG && targetEnvironment(simulator)
        if let run = ProcessInfo.processInfo.environment["PAPER_UI_FIXTURE_RUN"], let id = UUID(uuidString: run) {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("Diagnostics-\(id)")
        }
        #endif
        let enabled = UserDefaults.standard.object(forKey: preference) as? Bool ?? true
        return Insights(directory: directory, enabled: enabled)
    }

    // Preserve UI event order across suspension, especially when clearing the queue. Network
    // requests run independently so an opt-out never waits for a response.
    private static func submit(_ work: @escaping @Sendable (Insights) async -> Void) {
        let previous = pending
        pending = Task {
            await previous?.value
            await work(store.value)
        }
    }

    static func launch() {
        #if DEBUG && targetEnvironment(simulator)
        if PaperAPI.hasSimulatorFixtures, ProcessInfo.processInfo.arguments.contains("--start-test-session") {
            UserDefaults.standard.removeObject(forKey: preference)
        }
        #endif
        enabled = UserDefaults.standard.object(forKey: preference) as? Bool ?? true
        _ = store
        guard enabled else {
            PerformanceTrace.mark("PaperApp.init")
            return
        }
        launchTimer = PerformanceTrace.begin("PaperApp.init", timing: .launchToList)
        MXMetricManager.shared.add(subscriber)
        record(.appLaunched)
    }

    static func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        submit { await $0.setEnabled(value) }
        if value {
            MXMetricManager.shared.add(subscriber)
        } else {
            MXMetricManager.shared.remove(subscriber)
            launchTimer?.cancel()
            articleTimer?.cancel()
            launchTimer = nil
            articleTimer = nil
            selected = nil
        }
    }

    static func connect(_ library: LibraryModel?) {
        let api = library?.offline.isOnline == true ? library?.api : nil
        submit { await $0.connect(api) }
        if library != nil, api == nil { record(.offlineSession) }
    }

    static func disconnect() {
        submit { store in
            await store.connect(nil)
            await store.clear()
        }
        articleTimer?.cancel()
        articleTimer = nil
        selected = nil
    }

    static func background() {
        guard enabled, backgroundID == .invalid else { return }
        backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Send diagnostics") {
            Task { @MainActor in
                submit { await $0.connect(nil) }
                endBackgroundTask()
            }
        }
        guard backgroundID != .invalid else { return }
        let id = backgroundID
        let writes = pending
        Task {
            await writes?.value
            await store.value.flush()
            if backgroundID == id { endBackgroundTask() }
        }
    }

    private static func endBackgroundTask() {
        guard backgroundID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundID)
        backgroundID = .invalid
    }

    static func record(_ event: InsightEvent) {
        guard enabled else { return }
        let date = Date()
        submit { await $0.record(event, at: date) }
    }

    static func changed(_ operation: ArticleOperation, automatic: Bool = false) {
        switch operation {
        case .read: record(automatic ? .articleReadAuto : .articleMarkedRead)
        case .unread: record(.articleMarkedUnread)
        case .star: record(.starred)
        case .unstar: record(.unstarred)
        }
    }

    static func filter(_ filter: ReadFilter) {
        switch filter {
        case .unread: record(.filterUnread)
        case .starred: record(.filterStarred)
        case .all: record(.filterAll)
        case .read: break
        }
    }

    static func listVisible() {
        launchTimer?.finish()
        launchTimer = nil
    }

    // Match WebKit readiness to the current tap. The selection stays in memory on the UI side.
    static func select(_ id: String?) {
        guard enabled else { return }
        articleTimer?.cancel()
        selected = id
        articleTimer = id == nil ? nil : PerformanceTrace.begin("articleOpen", timing: .articleOpen)
        if id != nil { record(.articleOpened) }
    }

    static func resolvedLink(_ link: UUID, to id: String) {
        if selected == link.uuidString { selected = id }
    }

    static func visible(_ id: String?) {
        guard id == selected else { return }
        articleTimer?.finish()
        articleTimer = nil
        selected = nil
    }

    static func fullFetch(_ fetch: () async throws -> Article) async rethrows -> Article {
        let interval = PerformanceTrace.begin("fullArticleFetch", timing: .fullArticleFetch)
        do {
            let result = try await fetch()
            interval?.finish(.fullArticleLoaded)
            return result
        } catch {
            interval?.finish(.fullArticleFailed)
            throw error
        }
    }

    static func time(_ timing: InsightTiming, elapsed: Duration) {
        guard enabled, !Task.isCancelled else { return }
        let (seconds, attoseconds) = elapsed.components
        let ms = Double(seconds) * 1000 + Double(attoseconds) / 1e15
        let date = Date()
        submit { await $0.time(timing, ms: ms, at: date) }
    }
}

extension PerformanceTrace {
    // A reset includes a page load. Count that interval once, while still measuring standalone pages.
    @TaskLocal static var activeTiming: InsightTiming?

    @MainActor
    static func begin(_ name: StaticString, timing: InsightTiming?) -> Interval? {
        if let timing, timing == activeTiming { return nil }
        if let timing, Diagnostics.enabled {
            return Interval(name, signposter: Interval.metrics, timing: timing)
        }
        #if DEBUG
        return Interval(name, signposter: MainActorHeartbeat.shared.signposter, timing: nil)
        #else
        return nil
        #endif
    }

    @MainActor
    final class Interval {
        static let metrics = OSSignposter(logHandle: MXMetricManager.makeLogHandle(category: "Reading"))
        private let started = ContinuousClock.now
        private let name: StaticString
        private let timing: InsightTiming?
        private let signposter: OSSignposter
        private var state: OSSignpostIntervalState?

        init(_ name: StaticString, signposter: OSSignposter, timing: InsightTiming?) {
            self.name = name
            self.timing = timing
            self.signposter = signposter
            state = signposter.beginInterval(name, id: signposter.makeSignpostID())
            #if DEBUG
            MainActorHeartbeat.shared.asyncPhase(name, started: true)
            #endif
        }

        func cancel() {
            guard let state else { return }
            self.state = nil
            #if DEBUG
            MainActorHeartbeat.shared.asyncPhase(name, started: false)
            #endif
            signposter.endInterval(name, state)
        }

        func finish(_ event: InsightEvent? = nil) {
            guard state != nil else { return }
            let elapsed = started.duration(to: .now)
            cancel()
            guard let timing, !Task.isCancelled else { return }
            Diagnostics.time(timing, elapsed: elapsed)
            if let event { Diagnostics.record(event) }
        }
    }
}

struct DiagnosticsSettings: View {
    @AppStorage(Diagnostics.preference) private var enabled = true

    var body: some View {
        Section {
            Toggle("Send diagnostics to your Paper server", isOn: Binding(get: { enabled }, set: {
                enabled = $0
                Diagnostics.setEnabled($0)
            }))
            .accessibilityIdentifier("send-diagnostics")
        } header: {
            Text("Diagnostics")
        } footer: {
            Text("Crash reports, performance, device details and usage counts. Only to your own server.")
        }
    }
}
