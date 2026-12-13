import Foundation
import os
import OSLog
import SwiftUI
import UIKit

enum PerformanceTrace {
    @MainActor
    static func measure<T>(_ name: StaticString, _ body: @MainActor () throws -> T) rethrows -> T {
        #if DEBUG
        return try MainActorHeartbeat.shared.measure(name, body)
        #else
        return try body()
        #endif
    }

    @MainActor
    static func measureAsync<T>(_ name: StaticString, _ body: @MainActor () async throws -> T) async rethrows -> T {
        #if DEBUG
        return try await MainActorHeartbeat.shared.measureAsync(name, body)
        #else
        return try await body()
        #endif
    }

    @MainActor
    static func mark(_ name: StaticString) {
        #if DEBUG
        MainActorHeartbeat.shared.mark(name)
        #endif
    }
}

#if DEBUG
private func heartbeatMilliseconds(_ duration: Duration) -> Int {
    let (seconds, attoseconds) = duration.components
    return max(0, Int(seconds * 1_000 + attoseconds / 1_000_000_000_000_000))
}

private func resolveHeartbeatPhase(_ metrics: MainActorHeartbeat.Metrics) -> String {
    if metrics.inFlightStartPhase != "idle" { return metrics.inFlightStartPhase }
    if metrics.inFlightActivePhase != "idle" { return metrics.inFlightActivePhase }
    if metrics.activePhase != "idle" { return metrics.activePhase }
    return "idle(\(metrics.lastPhase))"
}

private func makeHeartbeatTimer(
    queue: DispatchQueue,
    intervalMs: Int,
    sharedState: OSAllocatedUnfairLock<MainActorHeartbeat.Metrics>,
    logger: Logger
) -> any DispatchSourceTimer {
    enum Tick {
        case send
        case waiting
        case stalled(ms: Int, phase: String)
    }

    let source = DispatchSource.makeTimerSource(queue: queue)
    source.schedule(deadline: .now() + .milliseconds(intervalMs),
                    repeating: .milliseconds(intervalMs),
                    leeway: .milliseconds(min(10, max(1, intervalMs / 5))))
    source.setEventHandler {
        let tick: Tick = sharedState.withLock { metrics in
            if let since = metrics.inFlightSince {
                if metrics.inFlightActivePhase == "idle", metrics.activePhase != "idle" {
                    metrics.inFlightActivePhase = metrics.activePhase
                }
                let waited = heartbeatMilliseconds(since.duration(to: .now))
                if waited >= 250, !metrics.loggedStall {
                    metrics.loggedStall = true
                    return .stalled(ms: waited, phase: resolveHeartbeatPhase(metrics))
                }
                return .waiting
            }
            metrics.inFlightSince = .now
            metrics.inFlightStartPhase = metrics.activePhase
            metrics.inFlightActivePhase = metrics.activePhase
            metrics.loggedStall = false
            return .send
        }
        switch tick {
        case .waiting:
            return
        case let .stalled(ms, phase):
            logger.warning("Main actor stalled for \(ms)ms during \(phase, privacy: .public)")
            return
        case .send:
            DispatchQueue.main.async {
                let now = ContinuousClock.now
                let recorded: (ms: Int, phase: String)? = sharedState.withLock { metrics in
                    guard let since = metrics.inFlightSince else { return nil }
                    let phase = resolveHeartbeatPhase(metrics)
                    metrics.inFlightSince = nil
                    metrics.inFlightStartPhase = "idle"
                    metrics.inFlightActivePhase = "idle"
                    metrics.loggedStall = false
                    let ms = heartbeatMilliseconds(since.duration(to: now))
                    metrics.samples += 1
                    metrics.recent.append((ms: ms, phase: phase))
                    if metrics.recent.count > MainActorHeartbeat.recentWindow {
                        metrics.recent.removeFirst(metrics.recent.count - MainActorHeartbeat.recentWindow)
                    }
                    if ms > metrics.maxLatencyMs {
                        metrics.maxLatencyMs = ms
                        metrics.worstPhase = phase
                    }
                    return ms >= 250 ? (ms, phase) : nil
                }
                if let recorded {
                    logger.warning("Main actor heartbeat stall: \(recorded.ms)ms during \(recorded.phase, privacy: .public)")
                }
            }
        }
    }
    return source
}

@MainActor
final class MainActorHeartbeat {
    static let shared = MainActorHeartbeat()
    nonisolated static let recentWindow = 8

    struct Metrics: Sendable {
        var samples = 0
        var maxLatencyMs = 0
        var worstPhase = "none"
        var maxSelfMs = 0
        var slowestSelfPhase = "none"
        var activePhase = "idle"
        var lastPhase = "launch"
        var inFlightStartPhase = "idle"
        var inFlightActivePhase = "idle"
        var inFlightSince: ContinuousClock.Instant?
        var loggedStall = false
        var recent: [(ms: Int, phase: String)] = []
    }

    struct Snapshot: Sendable {
        let samples: Int
        let maxMs: Int
        let phase: String
        let recentMs: Int
        let recentPhase: String
        let selfMaxMs: Int
        let selfPhase: String
    }

    private let signposter = OSSignposter(subsystem: "io.github.cliophate.paper", category: "MainActor")
    private let logger = Logger(subsystem: "io.github.cliophate.paper", category: "MainActor")
    private let queue = DispatchQueue(label: "io.github.cliophate.paper.heartbeat", qos: .utility)
    private let sharedState = OSAllocatedUnfairLock(initialState: Metrics())
    private var timer: (any DispatchSourceTimer)?
    private var activeIntervalMs = 0
    private var activeClients = 0

    func start(interval: Duration = .milliseconds(150)) {
        activeClients += 1
        let intervalMs = max(10, heartbeatMilliseconds(interval))
        if timer != nil {
            guard intervalMs < activeIntervalMs else { return }
            timer?.cancel()
            timer = nil
        } else {
            reset()
        }
        activeIntervalMs = intervalMs
        let source = makeHeartbeatTimer(queue: queue, intervalMs: intervalMs,
                                        sharedState: sharedState, logger: logger)
        timer = source
        source.resume()
    }

    func stop() {
        activeClients = max(0, activeClients - 1)
        guard activeClients == 0 else { return }
        timer?.cancel()
        timer = nil
        activeIntervalMs = 0
        sharedState.withLock { metrics in
            metrics.inFlightSince = nil
            metrics.inFlightStartPhase = "idle"
            metrics.inFlightActivePhase = "idle"
            metrics.loggedStall = false
        }
    }

    nonisolated func reset() {
        sharedState.withLock { metrics in
            metrics.samples = 0
            metrics.maxLatencyMs = 0
            metrics.worstPhase = "none"
            metrics.maxSelfMs = 0
            metrics.slowestSelfPhase = "none"
            metrics.lastPhase = "launch"
            metrics.inFlightSince = nil
            metrics.inFlightStartPhase = "idle"
            metrics.inFlightActivePhase = "idle"
            metrics.loggedStall = false
            metrics.recent.removeAll(keepingCapacity: true)
        }
    }

    func mark(_ name: StaticString) {
        signposter.emitEvent(name)
        let phase = String(describing: name)
        sharedState.withLock { metrics in
            metrics.lastPhase = phase
            if metrics.inFlightSince != nil, metrics.inFlightActivePhase == "idle" {
                metrics.inFlightActivePhase = phase
            }
        }
    }

    func measure<T>(_ name: StaticString, _ body: @MainActor () throws -> T) rethrows -> T {
        let interval = signposter.beginInterval(name)
        let phase = String(describing: name)
        let started = ContinuousClock.now
        let previous = sharedState.withLock { metrics -> String in
            let prior = metrics.activePhase
            metrics.activePhase = phase
            metrics.lastPhase = phase
            if metrics.inFlightSince != nil, metrics.inFlightActivePhase == "idle" {
                metrics.inFlightActivePhase = phase
            }
            return prior
        }
        defer {
            let elapsedMs = heartbeatMilliseconds(started.duration(to: .now))
            sharedState.withLock { metrics in
                metrics.activePhase = previous
                if elapsedMs > metrics.maxSelfMs {
                    metrics.maxSelfMs = elapsedMs
                    metrics.slowestSelfPhase = phase
                }
            }
            signposter.endInterval(name, interval)
        }
        return try body()
    }

    func measureAsync<T>(_ name: StaticString, _ body: @MainActor () async throws -> T) async rethrows -> T {
        let id = signposter.makeSignpostID()
        let interval = signposter.beginInterval(name, id: id)
        let phase = String(describing: name)
        sharedState.withLock { metrics in
            metrics.lastPhase = "\(phase).begin"
        }
        defer {
            sharedState.withLock { metrics in
                metrics.lastPhase = "\(phase).end"
            }
            signposter.endInterval(name, interval)
        }
        return try await body()
    }

    nonisolated func snapshot() -> Snapshot {
        sharedState.withLock { metrics in
            var maxMs = metrics.maxLatencyMs
            var phase = metrics.worstPhase
            var recentMs = 0
            var recentPhase = "none"
            for sample in metrics.recent where sample.ms >= recentMs {
                recentMs = sample.ms
                recentPhase = sample.phase
            }
            if let since = metrics.inFlightSince {
                let live = heartbeatMilliseconds(since.duration(to: .now))
                let livePhase = resolveHeartbeatPhase(metrics)
                if live > maxMs {
                    maxMs = live
                    phase = livePhase
                }
                if live > recentMs {
                    recentMs = live
                    recentPhase = livePhase
                }
            }
            return Snapshot(
                samples: metrics.samples,
                maxMs: maxMs,
                phase: phase,
                recentMs: recentMs,
                recentPhase: recentPhase,
                selfMaxMs: metrics.maxSelfMs,
                selfPhase: metrics.slowestSelfPhase
            )
        }
    }

    nonisolated func report() -> String {
        let s = snapshot()
        return "samples=\(s.samples) max=\(s.maxMs)ms phase=\(s.phase) recent=\(s.recentMs)ms recentPhase=\(s.recentPhase) selfMax=\(s.selfMaxMs)ms selfPhase=\(s.selfPhase)"
    }
}

#if targetEnvironment(simulator)
struct MainActorHeartbeatProbe: UIViewRepresentable {
    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.backgroundColor = .clear
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = true
        view.accessibilityIdentifier = "main-actor-heartbeat"
        view.accessibilityLabel = "Main actor heartbeat"
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {}

    final class ProbeView: UIView {
        override var accessibilityValue: String? {
            get { MainActorHeartbeat.shared.report() }
            set {}
        }
    }
}
#endif
#endif
