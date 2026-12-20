import Foundation

protocol DiagnosticsTransport: Sendable {
    func acceptsDiagnostics() async throws -> Bool
    func postDiagnostics(_ path: String, body: Data) async throws -> Int
}

actor Insights {
    private struct State: Codable {
        var days: [String: UsageDay] = [:]
        var pending: Set<String> = []
        var lastUpload: Date?
        var retryAfter: Date?
        var retryDelay: TimeInterval = 60
    }

    private let directory: URL
    private let providedClient: DiagnosticsClient?
    private lazy var client = providedClient ?? DiagnosticsClient.current()
    private let now: @Sendable () -> Date
    private let outbox: DiagnosticsOutbox
    private var state: State
    private var enabled: Bool
    private var transport: (any DiagnosticsTransport)?
    private var worker: Task<Void, Never>?
    private var wakeup: Task<Void, Never>?
    private var pendingSave: Task<Void, Never>?
    private var dirty = false
    private let interval: TimeInterval = 4 * 60 * 60
    private var stateFile: URL { directory.appendingPathComponent("usage.plist") }

    init(directory: URL, client: DiagnosticsClient? = nil, enabled: Bool = true,
         now: @escaping @Sendable () -> Date = { Date() }) {
        self.directory = directory
        providedClient = client
        self.now = now
        self.enabled = enabled
        outbox = DiagnosticsOutbox(directory: directory.appendingPathComponent("reports"))
        if !enabled {
            try? FileManager.default.removeItem(at: directory)
            state = State()
        } else if let data = try? Data(contentsOf: directory.appendingPathComponent("usage.plist")),
                  let saved = try? PropertyListDecoder().decode(State.self, from: data) {
            state = saved
        } else {
            state = State()
        }
    }

    func setEnabled(_ value: Bool) {
        enabled = value
        if !enabled { clear() }
    }

    func clear() {
        cancel()
        state = State()
        try? FileManager.default.removeItem(at: directory)
    }

    private func cancel() {
        worker?.cancel()
        worker = nil
        wakeup?.cancel()
        wakeup = nil
        pendingSave?.cancel()
        pendingSave = nil
        dirty = false
    }

    func connect(_ server: (any DiagnosticsTransport)?) {
        cancel()
        transport = server
        schedule()
    }

    func record(_ event: InsightEvent, at date: Date = .now) {
        guard enabled else { return }
        let day = UsageDay.key(date)
        state.days[day, default: UsageDay()].counts[event, default: 0] += 1
        changed(day)
    }

    func time(_ name: InsightTiming, ms: Double, at date: Date = .now) {
        guard enabled, ms.isFinite, ms >= 0 else { return }
        let day = UsageDay.key(date)
        state.days[day, default: UsageDay()].timings[name, default: TimingSamples()].add(ms)
        changed(day)
    }

    private func changed(_ day: String) {
        state.pending.insert(day)
        if state.days.count > 90, let oldest = state.days.keys.min() {
            state.days[oldest] = nil
            state.pending.remove(oldest)
        }
        scheduleSave()
        schedule()
    }

    private func scheduleSave() {
        dirty = true
        guard pendingSave == nil else { return }
        pendingSave = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(5)) } catch { return }
            await self?.commitPendingSave()
        }
    }

    private func commitPendingSave() {
        pendingSave = nil
        guard dirty else { return }
        save()
    }

    func receive(_ data: Data, kind: MetricKind, at date: Date = .now) {
        guard enabled else { return }
        try? outbox.append(data, kind: kind, receivedAt: date, client: client)
        schedule()
    }

    private func save() {
        pendingSave?.cancel()
        pendingSave = nil
        dirty = false
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let encoder = PropertyListEncoder()
            encoder.outputFormat = .binary
            try encoder.encode(state).write(to: stateFile, options: .atomic)
        } catch {
            // Diagnostics must never interrupt reading. Retry persistence on the next change.
        }
    }

    private func schedule(background: Bool = false) {
        guard enabled, let transport, worker == nil else { return }
        let reports = (try? outbox.files()) ?? []
        guard !reports.isEmpty || !state.pending.isEmpty else { return }
        let now = now()
        let nextUsage = state.lastUpload?.addingTimeInterval(interval) ?? now
        let usageDue = !state.pending.isEmpty && (background || now >= nextUsage)
        let due = max(state.retryAfter ?? now, reports.isEmpty && !usageDue ? nextUsage : now)
        wakeup?.cancel()
        if due > now {
            wakeup = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(due.timeIntervalSince(now))) } catch { return }
                await self?.schedule()
            }
            return
        }
        worker = Task {
            await send(to: transport, usageDue: usageDue, reports: reports)
            guard !Task.isCancelled else { return }
            worker = nil
            schedule()
        }
    }

    // The scene's short background task waits for any in-flight snapshot before sending newer changes.
    func flush() async {
        if dirty { save() }
        await worker?.value
        guard !Task.isCancelled else { return }
        schedule(background: true)
        await worker?.value
    }

    private func send(to server: any DiagnosticsTransport, usageDue: Bool, reports: [URL]) async {
        do {
            try Task.checkCancellation()
            let accepting = try await server.acceptsDiagnostics()
            try Task.checkCancellation()
            guard accepting else {
                state.retryAfter = now().addingTimeInterval(interval)
                save()
                return
            }
            if usageDue {
                let snapshot = state.days.filter { state.pending.contains($0.key) }
                let days = snapshot.keys.sorted().compactMap { snapshot[$0]?.upload(day: $0) }
                let body = try JSONEncoder().encode(UsageUpload(client: client, days: days))
                let status = try await server.postDiagnostics("/api/diagnostics/usage", body: body)
                try Task.checkCancellation()
                guard status == 202 || status == 204 else { throw URLError(.badServerResponse) }
                // A new event may have arrived while the request was in flight.
                for (day, sent) in snapshot where state.days[day] == sent {
                    state.pending.remove(day)
                }
                // Keep recently acknowledged days for cumulative updates across time-zone changes.
                let cutoff = UsageDay.key(now().addingTimeInterval(-2 * 86400))
                state.days = state.days.filter { $0.key >= cutoff || state.pending.contains($0.key) }
                state.lastUpload = now()
                save()
            }
            for file in reports {
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                let status = try await server.postDiagnostics("/api/diagnostics/reports", body: Data(contentsOf: file))
                try Task.checkCancellation()
                guard status == 202 || status == 204 else { throw URLError(.badServerResponse) }
                if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
            }
            state.retryDelay = 60
            state.retryAfter = nil
        } catch {
            guard !Task.isCancelled else { return }
            state.retryAfter = now().addingTimeInterval(state.retryDelay)
            state.retryDelay = min(interval, state.retryDelay * 2)
        }
        save()
    }
}
