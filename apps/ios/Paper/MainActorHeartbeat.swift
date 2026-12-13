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
}

#if DEBUG
private func heartbeatMilliseconds(_ duration: Duration) -> Int {
    let (seconds, attoseconds) = duration.components
    return max(0, Int(seconds * 1_000 + attoseconds / 1_000_000_000_000_000))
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
                if metrics.activePhase != "idle" { metrics.inFlightPhase = metrics.activePhase }
                let waited = heartbeatMilliseconds(since.duration(to: .now))
                if waited >= 250, !metrics.loggedStall {
                    metrics.loggedStall = true
                    let phase = metrics.inFlightPhase != "idle" ? metrics.inFlightPhase : metrics.activePhase
                    return .stalled(ms: waited, phase: phase)
                }
                return .waiting
            }
            metrics.inFlightSince = .now
            metrics.inFlightPhase = metrics.activePhase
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
                    let phase = metrics.inFlightPhase != "idle" ? metrics.inFlightPhase : metrics.activePhase
                    metrics.inFlightSince = nil
                    metrics.inFlightPhase = "idle"
                    metrics.loggedStall = false
                    let ms = heartbeatMilliseconds(since.duration(to: now))
                    metrics.samples += 1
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

    struct Metrics: Sendable {
        var samples = 0
        var maxLatencyMs = 0
        var worstPhase = "none"
        var activePhase = "idle"
        var inFlightPhase = "idle"
        var inFlightSince: ContinuousClock.Instant?
        var loggedStall = false
    }

    private let signposter = OSSignposter(subsystem: "io.github.cliophate.paper", category: "MainActor")
    private let logger = Logger(subsystem: "io.github.cliophate.paper", category: "MainActor")
    private let queue = DispatchQueue(label: "io.github.cliophate.paper.heartbeat", qos: .utility)
    private let sharedState = OSAllocatedUnfairLock(initialState: Metrics())
    private var timer: (any DispatchSourceTimer)?
    private var activeClients = 0

    func start(interval: Duration = .milliseconds(150)) {
        activeClients += 1
        guard timer == nil else { return }
        reset()
        let intervalMs = max(10, heartbeatMilliseconds(interval))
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
        sharedState.withLock { metrics in
            metrics.inFlightSince = nil
            metrics.inFlightPhase = "idle"
            metrics.loggedStall = false
        }
    }

    nonisolated func reset() {
        sharedState.withLock { metrics in
            metrics.samples = 0
            metrics.maxLatencyMs = 0
            metrics.worstPhase = "none"
            metrics.inFlightSince = nil
            metrics.inFlightPhase = "idle"
            metrics.loggedStall = false
        }
    }

    func measure<T>(_ name: StaticString, _ body: @MainActor () throws -> T) rethrows -> T {
        let interval = signposter.beginInterval(name)
        let phase = String(describing: name)
        let previous = sharedState.withLock { metrics -> String in
            let prior = metrics.activePhase
            metrics.activePhase = phase
            if metrics.inFlightSince != nil, metrics.inFlightPhase == "idle" {
                metrics.inFlightPhase = phase
            }
            return prior
        }
        defer {
            sharedState.withLock { $0.activePhase = previous }
            signposter.endInterval(name, interval)
        }
        return try body()
    }

    func measureAsync<T>(_ name: StaticString, _ body: @MainActor () async throws -> T) async rethrows -> T {
        let id = signposter.makeSignpostID()
        let interval = signposter.beginInterval(name, id: id)
        defer { signposter.endInterval(name, interval) }
        return try await body()
    }

    nonisolated func snapshot() -> (samples: Int, maxMs: Int, phase: String) {
        sharedState.withLock { metrics in
            var maxMs = metrics.maxLatencyMs
            var phase = metrics.worstPhase
            if let since = metrics.inFlightSince {
                let live = heartbeatMilliseconds(since.duration(to: .now))
                if live > maxMs {
                    maxMs = live
                    phase = metrics.inFlightPhase != "idle" ? metrics.inFlightPhase : metrics.activePhase
                }
            }
            return (metrics.samples, maxMs, phase)
        }
    }

    nonisolated func report() -> String {
        let current = snapshot()
        return "samples=\(current.samples) max=\(current.maxMs)ms phase=\(current.phase)"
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
