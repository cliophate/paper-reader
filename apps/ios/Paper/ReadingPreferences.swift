import Foundation
import Observation

enum ReaderFont: String, CaseIterable, Identifiable {
    case literata, newsreader, sourceSerif = "source-serif-4", alegreya
    case inter, atkinson, source, opendyslexic

    var id: Self { self }

    var title: String {
        switch self {
        case .literata: "Literata"
        case .newsreader: "Newsreader"
        case .sourceSerif: "Source Serif 4"
        case .alegreya: "Alegreya"
        case .inter: "Inter"
        case .atkinson: "Atkinson Hyperlegible Next"
        case .source: "Source Sans 3"
        case .opendyslexic: "OpenDyslexic"
        }
    }

    var serif: Bool {
        switch self {
        case .literata, .newsreader, .sourceSerif, .alegreya: true
        default: false
        }
    }

    var cssFamily: String {
        switch self {
        case .source, .opendyslexic: "'\(title)', system-ui, sans-serif"
        default: "'\(title) Variable', \(serif ? "Georgia, serif" : "system-ui, sans-serif")"
        }
    }

    var sizeAdjustment: Int { self == .newsreader || self == .alegreya ? 1 : 0 }

    var previewPostScriptName: String {
        switch self {
        case .inter: "Inter-Regular"
        case .literata: "Literata-Regular"
        case .atkinson: "PaperFontPreview-atkinson-hyperlegible-next"
        case .source: "PaperFontPreview-source-sans-3"
        case .opendyslexic: "PaperFontPreview-Accessible"
        default: "PaperFontPreview-\(rawValue)"
        }
    }
}

enum ReaderColumn: String, CaseIterable, Identifiable {
    case small, medium, large, extraLarge = "extra-large"

    var id: Self { self }
    var title: String { self == .extraLarge ? "Extra large" : rawValue.capitalized }
    // Scale inside the gutters before applying the web's maximum line lengths.
    var percent: Int {
        switch self {
        case .small: 76
        case .medium: 84
        case .large: 92
        case .extraLarge: 100
        }
    }

    var pixels: Int {
        switch self {
        case .small: 600
        case .medium: 680
        case .large: 760
        case .extraLarge: 880
        }
    }
}

enum MarkReadMode: String, CaseIterable, Sendable {
    case automatic, manual
}

struct ReadingPreferences: Decodable {
    enum Key: Hashable {
        case font, lineHeight, columnWidth, markRead, fullText(String)

        var rawValue: String {
            switch self {
            case .font: "font"
            case .lineHeight: "lineHeight"
            case .columnWidth: "columnWidth"
            case .markRead: "markRead"
            case .fullText(let feedID): "fullText:\(feedID)"
            }
        }

        var legacy: String {
            switch self {
            case .font, .markRead, .fullText: rawValue
            case .lineHeight: "spacing"
            case .columnWidth: "width"
            }
        }
    }

    struct Setting: Decodable {
        let value: String
        let revision: Int
        let token: String
    }

    var storeId: String?
    var revision = 0
    var generation = 0
    var values: [String: Setting] = [:]
    var appliedTokens: [String: String]?

    func setting(_ key: Key) -> Setting? {
        values[key.rawValue] ?? values[key.legacy]
    }

    func value(_ key: Key) -> String {
        let stored = setting(key)?.value
        switch key {
        case .markRead:
            return stored.flatMap(MarkReadMode.init(rawValue:))?.rawValue ?? MarkReadMode.automatic.rawValue
        case .fullText: return stored.flatMap(FullTextMode.init(rawValue:))?.rawValue ?? FullTextMode.auto.rawValue
        case .font:
            return stored.flatMap(ReaderFont.init(rawValue:))?.rawValue ?? ReaderFont.literata.rawValue
        case .lineHeight:
            switch stored {
            case "compact": return "1.5"
            case "spacious": return "1.9"
            default:
                return (12...22).map(Self.lineHeightValue).first { $0 == stored } ?? "1.7"
            }
        case .columnWidth:
            switch stored {
            case "narrow": return ReaderColumn.medium.rawValue
            case "wide": return ReaderColumn.extraLarge.rawValue
            default: return stored.flatMap(ReaderColumn.init(rawValue:))?.rawValue ?? ReaderColumn.large.rawValue
            }
        }
    }

    static func lineHeightValue(_ tenths: Int) -> String { "\(tenths / 10).\(tenths % 10)" }
}

struct ReadingPreferenceWrite: Encodable {
    let storeId: String?
    let knownRevision: Int
    let device: String
    let writer: String
    let sequence: Int
    let generation: Int
    let base: [String: String]
    let action = "edit"
    let values: [String: String]

    init(snapshot: ReadingPreferences, device: String, writer: String, sequence: Int,
         base: [String: String], values: [String: String]) {
        storeId = snapshot.storeId
        knownRevision = snapshot.revision
        generation = snapshot.generation
        self.device = device
        self.writer = writer
        self.sequence = sequence
        self.base = base
        self.values = values
    }
}

struct ReadingPreferenceConflict: LocalizedError {
    let message: String
    let code: String?
    let snapshot: ReadingPreferences?
    var errorDescription: String? { message }
}

@Observable @MainActor
final class ReadingSettings {
    private static let maxFullTextAttempts = 200
    nonisolated static let cachedMarkReadKey = "readingPreferencesMarkRead"
    private var snapshot = ReadingPreferences()
    private var pending: [ReadingPreferences.Key: String] = [:]
    @ObservationIgnored private var bases: [ReadingPreferences.Key: String] = [:]
    private(set) var loaded = false
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let markReadKey: String
    private var cachedMarkRead: MarkReadMode
    private(set) var loadAttempted = false
    @ObservationIgnored private var fullTextAttempts: Set<String> = []
    @ObservationIgnored private var fullTextAttemptOrder: [String] = []
    @ObservationIgnored private var syncing = false
    @ObservationIgnored private var sequence = 0
    private let writer = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    private(set) var issue: String?

    init(server: URL? = nil, defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let key = server.map { "\(Self.cachedMarkReadKey):\($0.absoluteString)" } ?? Self.cachedMarkReadKey
        markReadKey = key
        cachedMarkRead = defaults.string(forKey: key)
            .flatMap(MarkReadMode.init(rawValue:)) ?? .automatic
    }

    private static let device: String = {
        let key = "readingPreferencesDevice"
        if let stored = UserDefaults.standard.string(forKey: key) { return stored }
        let id = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        UserDefaults.standard.set(id, forKey: key)
        return id
    }()

    var font: ReaderFont { ReaderFont(rawValue: value(.font)) ?? .literata }
    var lineSpacing: Int { Int(value(.lineHeight).replacingOccurrences(of: ".", with: "")) ?? 17 }
    var column: ReaderColumn { ReaderColumn(rawValue: value(.columnWidth)) ?? .large }
    var autoMarkRead: Bool { value(.markRead) != MarkReadMode.manual.rawValue }
    var isMarkReadReady: Bool { loaded || loadAttempted || pending[.markRead] != nil }

    func shouldAutoMarkRead(offline: Bool) -> Bool {
        (isMarkReadReady || offline) && autoMarkRead
    }

    func fullTextMode(for feedID: String) -> FullTextMode {
        FullTextMode(rawValue: value(.fullText(feedID))) ?? .auto
    }

    func learnedFullText(for feedID: String) -> Bool {
        snapshot.values["learned:\(feedID)"]?.value == "on"
    }

    func beginAutomaticFullText(for id: String) -> Bool {
        guard fullTextAttempts.insert(id).inserted else { return false }
        fullTextAttemptOrder.append(id)
        if fullTextAttemptOrder.count > Self.maxFullTextAttempts {
            let evicted = fullTextAttemptOrder.removeFirst()
            fullTextAttempts.remove(evicted)
        }
        return true
    }

    private func value(_ key: ReadingPreferences.Key) -> String {
        if let pending = pending[key] { return pending }
        if key == .markRead, !loaded { return cachedMarkRead.rawValue }
        return snapshot.value(key)
    }

    private func cacheMarkRead() {
        let mode = MarkReadMode(rawValue: snapshot.value(.markRead)) ?? .automatic
        cachedMarkRead = mode
        defaults.set(mode.rawValue, forKey: markReadKey)
    }

    func set(_ key: ReadingPreferences.Key, to value: String, api: PaperAPI, onExpired: @MainActor () -> Void) async {
        guard self.value(key) != value else { return }
        if pending[key] == nil { bases[key] = snapshot.setting(key)?.token ?? "none" }
        pending[key] = value
        issue = nil
        await sync(api: api, onExpired: onExpired)
    }

    func sync(api: PaperAPI, refresh: Bool = false, onExpired: @MainActor () -> Void) async {
        guard !syncing else { return }
        await PerformanceTrace.measureAsync("ReadingSettings.sync") {
            syncing = true
            if !pending.isEmpty { issue = nil }
            defer { syncing = false }

            do {
                if !loaded || (refresh && pending.isEmpty) {
                    let initial = !loaded
                    snapshot = try await api.readingPreferences()
                    loaded = true
                    cacheMarkRead()
                    if initial {
                        for key in pending.keys { bases[key] = snapshot.setting(key)?.token ?? "none" }
                    }
                }

                while !pending.isEmpty {
                    let attempted = pending
                    sequence += 1
                    let base = Dictionary(uniqueKeysWithValues: attempted.keys.map { ($0.rawValue, bases[$0] ?? "none") })
                    let values = Dictionary(uniqueKeysWithValues: attempted.map { ($0.key.rawValue, $0.value) })
                    let write = ReadingPreferenceWrite(snapshot: snapshot, device: Self.device, writer: writer,
                                                       sequence: sequence, base: base, values: values)
                    do {
                        let result = try await api.writeReadingPreferences(write)
                        if result.storeId != snapshot.storeId || result.generation != snapshot.generation {
                            pending.removeAll()
                            bases.removeAll()
                            issue = "Shared reading preferences changed. Paper loaded the current settings."
                        } else {
                            for (key, value) in attempted {
                                if pending[key] == value {
                                    pending[key] = nil
                                    bases[key] = nil
                                } else if let token = result.appliedTokens?[key.rawValue] {
                                    bases[key] = token
                                }
                            }
                        }
                        snapshot = result
                        cacheMarkRead()
                    } catch let conflict as ReadingPreferenceConflict {
                        let current: ReadingPreferences
                        if let supplied = conflict.snapshot { current = supplied }
                        else { current = try await api.readingPreferences() }
                        let reset = conflict.code == "reading-restored" || current.storeId != snapshot.storeId ||
                            current.generation != snapshot.generation || current.revision < snapshot.revision
                        for key in pending.keys where reset || (current.setting(key)?.token ?? "none") != bases[key] {
                            pending[key] = nil
                            bases[key] = nil
                        }
                        // Older servers can return a 409 without a matching conflict token.
                        if pending == attempted {
                            pending.removeAll()
                            bases.removeAll()
                        }
                        snapshot = current
                        cacheMarkRead()
                        issue = conflict.message
                    }
                }
            } catch PaperError.expiredSignIn {
                if !Task.isCancelled { onExpired() }
            } catch is CancellationError {
                return
            } catch {
                loadAttempted = true
                if !pending.isEmpty { issue = "Couldn't save reader settings. \(error.localizedDescription)" }
            }
        }
    }
}
