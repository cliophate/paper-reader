import AuthenticationServices
import BackgroundTasks
import Foundation
import SwiftUI

@main
struct PaperApp: App {
    @State private var library: LibraryModel?

    init() {
        #if DEBUG
        if NSClassFromString("XCTestCase") == nil {
            MainActorHeartbeat.shared.start()
        }
        #endif
        Diagnostics.launch()
    }

    var body: some Scene {
        WindowGroup {
            PaperRoot(library: $library)
        }
        .backgroundTask(.appRefresh(PaperBackground.identifier)) {
            await refreshInBackground()
        }
    }

    @MainActor private func refreshInBackground() async {
        guard let session = try? await SessionKeychain.loadAsync(),
              let server = try? PaperServer(session.server.absoluteString) else { return }
        PaperBackground.schedule()
        let model = library ?? LibraryModel(api: PaperAPI(server: server, token: session.token))
        await model.refresh(onExpired: {})
    }
}

private struct PaperRoot: View {
    @AppStorage("pencilHighlights") private var pencilHighlights = true
    @AppStorage("appearance") private var appearance: Appearance = .system
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.webAuthenticationSession) private var webAuthentication
    @State private var address = ""
    @Binding var library: LibraryModel?
    @State private var hasSavedSession = false
    @State private var savedSessionHasToken = false
    @State private var wasBackgrounded = false
    @State private var foregroundCheck: UUID?
    @State private var isWorking = true
    @State private var issue: String?
    @State private var showingSettings = false
    @State private var showingNoLoginNote = false

    private let noLoginNote = "This server has no login. Anyone who can reach it can read and change your library."

    private var theme: PaperTheme { appearance.palette(for: colorScheme) }

    var body: some View {
        Group {
            if let library {
                libraryView(model: library, showSettings: { showingSettings = true })
            } else {
                signIn.tint(theme.signal)
            }
        }
        .task { await restore() }
        .onChange(of: library.map(ObjectIdentifier.init)) { Diagnostics.connect(library) }
        .onChange(of: scenePhase) {
            switch scenePhase {
            case .background:
                Diagnostics.background()
                wasBackgrounded = true
                foregroundCheck = nil
                if library != nil { PaperBackground.schedule() }
            case .active where wasBackgrounded:
                Diagnostics.record(.appForegrounded)
                Diagnostics.connect(library)
                wasBackgrounded = false
                if library != nil { foregroundCheck = UUID() }
            default:
                break
            }
        }
        .task(id: foregroundCheck) {
            if foregroundCheck != nil { await recheckSignInMode() }
        }
        .alert("No login required", isPresented: $showingNoLoginNote) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(noLoginNote)
        }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                Form {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .listRowBackground(theme.panel)
                    if let library {
                        OfflineSettings(library: library) {
                            if self.library === library { signOut(message: PaperError.expiredSignIn.localizedDescription) }
                        }
                        .listRowBackground(theme.panel)
                    }
                    Section {
                        if let library {
                            LabeledContent("Server", value: library.api.server.url.host() ?? address)
                            if library.api.token == nil {
                                Text(noLoginNote)
                                    .font(.inter(13, relativeTo: .footnote))
                                    .foregroundStyle(theme.muted)
                            }
                        }
                        disconnectButton
                    }
                    .listRowBackground(theme.panel)
                    DiagnosticsSettings().listRowBackground(theme.panel)
                    if let library {
                        Section {
                            Toggle("Mark read automatically", isOn: Binding(
                                get: { library.readingSettings.autoMarkRead },
                                set: { automatic in
                                    let value = automatic ? MarkReadMode.automatic.rawValue : MarkReadMode.manual.rawValue
                                    Task {
                                        await library.readingSettings.set(.markRead, to: value, api: library.api) {
                                            if self.library === library {
                                                signOut(message: PaperError.expiredSignIn.localizedDescription)
                                            }
                                        }
                                    }
                                }
                            ))
                            .disabled(!library.offline.isOnline)
                            .accessibilityIdentifier("settings-auto-mark-read")
                            Toggle("Pencil highlights text", isOn: $pencilHighlights)
                        } header: {
                            Text("Reading")
                        } footer: {
                            if let issue = library.readingSettings.issue {
                                Text(issue).foregroundStyle(theme.signal)
                            } else if !library.offline.isOnline {
                                Text("Connect to change shared reading settings.")
                            } else {
                                Text("Mark read automatically syncs across your devices.")
                            }
                        }
                        .listRowBackground(theme.panel)
                    } else {
                        Toggle("Pencil highlights text", isOn: $pencilHighlights)
                            .listRowBackground(theme.panel)
                    }
                    if let issue {
                        Text(issue)
                            .foregroundStyle(theme.signal)
                            .listRowBackground(theme.panel)
                    }
                }
                .scrollContentBackground(.hidden)
                .background(theme.bg.ignoresSafeArea())
                .scrollEdgeEffectStyle(.hard, for: .all)
                .font(.inter(16))
                .navigationTitle("Settings")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { showingSettings = false }
                    }
                }
            }
            .preferredColorScheme(appearance.preferredColorScheme)
            .tint(theme.signal)
        }
        .environment(\.paperTheme, theme)
        .preferredColorScheme(appearance.preferredColorScheme)
        .tint(theme.ink)
    }

    private var signIn: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                Text("Paper")
                    .font(.inter(38, .bold, relativeTo: .largeTitle))
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Server address")
                        .font(.inter(14, .semibold, relativeTo: .subheadline))
                    TextField("https://paper.example.org", text: $address)
                        .accessibilityLabel("Server address")
                        .font(.inter(16))
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .onSubmit { if !isWorking && !hasSavedSession { Task { await signInToServer() } } }
                        .padding(12)
                        .background(theme.panelStrong, in: .rect(cornerRadius: 10))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10).strokeBorder(theme.line)
                                .allowsHitTesting(false)
                        }
                        .disabled(isWorking || hasSavedSession)
                }
                if let issue {
                    Text(issue)
                        .font(.inter(14, relativeTo: .subheadline))
                        .foregroundStyle(theme.signal)
                        .accessibilityAddTraits(.updatesFrequently)
                }
                if isWorking {
                    ProgressView("Connecting")
                        .font(.inter(14, relativeTo: .subheadline))
                } else if hasSavedSession {
                    Button { Task { await restore() } } label: {
                        Text("Reconnect").foregroundStyle(theme.accentInk)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent)
                    disconnectButton
                        .buttonStyle(.bordered)
                        .tint(theme.signal)
                } else {
                    Button { Task { await signInToServer() } } label: {
                        Text("Connect").foregroundStyle(theme.accentInk)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(theme.accent)
                }
            }
            .font(.inter(16, .semibold))
            .foregroundStyle(theme.ink)
            .frame(maxWidth: 380)
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 24)
            .padding(.vertical, 64)
        }
        .background(theme.bg.ignoresSafeArea())
    }

    private var disconnectButton: some View {
        let hasToken = library.map { $0.api.token != nil } ?? savedSessionHasToken
        return Button(role: .destructive) { signOut() } label: {
            Text(hasToken ? "Sign out" : "Disconnect")
                .foregroundStyle(theme.signal)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    @concurrent
    private nonisolated static func removeDirectoryIfExists(_ directory: URL) async throws {
        if FileManager.default.fileExists(atPath: directory.path(percentEncoded: false)) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    @concurrent
    private nonisolated static func resetSimulatorDefaults(startTestSession: Bool) async {
        let defaults = UserDefaults.standard
        if let name = ProcessInfo.processInfo.environment["PAPER_UI_APPEARANCE"],
           let initial = Appearance(rawValue: name) {
            defaults.set(initial.rawValue, forKey: "appearance")
        }
        defaults.removeObject(forKey: "storyThumbnails")
        defaults.removeObject(forKey: "readerPortraitLevel")
        defaults.removeObject(forKey: "readerLandscapeLevel")
        defaults.removeObject(forKey: "readerTextSize")
        defaults.removeObject(forKey: "offlineArticleCap")
        defaults.removeObject(forKey: ReadingSettings.cachedMarkReadKey)
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("\(ReadingSettings.cachedMarkReadKey):") {
            defaults.removeObject(forKey: key)
        }
        if startTestSession {
            defaults.set(ReadFilter.all.rawValue, forKey: "storyReadFilter")
        } else {
            defaults.removeObject(forKey: "storyReadFilter")
        }
    }
    #endif

    @MainActor private func restore() async {
        if library != nil { return }
        await PerformanceTrace.measureAsync("PaperRoot.restore") {
            isWorking = true
            issue = nil
            defer { isWorking = false }
            do {
                #if DEBUG && targetEnvironment(simulator)
                let startTestSession = ProcessInfo.processInfo.arguments.contains("--start-test-session")
                if PaperAPI.hasSimulatorFixtures,
                   startTestSession || ProcessInfo.processInfo.arguments.contains("--clear-test-session") {
                    try await SessionKeychain.removeAsync()
                    await Self.resetSimulatorDefaults(startTestSession: startTestSession)
                    if let directory = HighlightStore.simulatorQueueDirectory {
                        try await Self.removeDirectoryIfExists(directory)
                    }
                    if startTestSession {
                        let server = try PaperServer("https://paper.example.org")
                        try await SessionKeychain.saveAsync(.init(server: server.url, token: nil))
                    }
                }
                #endif
                PerformanceTrace.mark("PaperRoot.restore.keychain")
                guard let saved = try await SessionKeychain.loadAsync() else {
                    hasSavedSession = false
                    return
                }
                hasSavedSession = true
                savedSessionHasToken = saved.token != nil
                address = saved.server.absoluteString
                var api = PaperAPI(server: try PaperServer(address), token: saved.token)
                let savedLibrary = PerformanceTrace.measure("PaperRoot.libraryInit") {
                    LibraryModel(api: api)
                }
                async let openOffline: Void = savedLibrary.offline.open()
                async let loadHighlights: Void = savedLibrary.highlights.loadIfNeeded()
                _ = await (openOffline, loadHighlights)
                try Task.checkCancellation()
                if savedLibrary.offline.hasSavedLibrary {
                    library = savedLibrary
                    PaperBackground.schedule()
                    await recheckSignInMode()
                    return
                }
                PerformanceTrace.mark("PaperRoot.restore.signInMode")
                let mode = try await api.signInMode()
                try Task.checkCancellation()
                if mode == .tokenless, api.token != nil {
                    api.token = nil
                    try await SessionKeychain.saveAsync(.init(server: api.server.url, token: nil))
                    savedSessionHasToken = false
                    showingNoLoginNote = true
                } else if mode == .deviceFlow, api.token == nil {
                    throw PaperError.expiredSignIn
                }
                if api.token == saved.token {
                    library = savedLibrary
                } else {
                    library = try await preparedLibrary(api: api)
                }
                PaperBackground.schedule()
            } catch PaperError.expiredSignIn {
                signOut(message: PaperError.expiredSignIn.localizedDescription)
            } catch is CancellationError {
                return
            } catch {
                issue = error.localizedDescription
            }
        }
    }

    // The reader can enqueue a Pencil stroke as soon as the library appears.
    @MainActor private func preparedLibrary(api: PaperAPI) async throws -> LibraryModel {
        let model = LibraryModel(api: api)
        await model.highlights.loadIfNeeded()
        try Task.checkCancellation()
        return model
    }

    @MainActor private func signInToServer() async {
        guard !isWorking, !hasSavedSession else { return }
        issue = nil
        isWorking = true
        defer { isWorking = false }

        do {
            let server = try PaperServer(address)
            var api = PaperAPI(server: server)
            let mode: ServerStatus.SignInMode
            do {
                mode = try await api.signInMode()
            } catch PaperError.expiredSignIn {
                // Login-enabled servers can require a session for /api/status.
                // Check their capabilities with the app token after device sign-in.
                mode = .deviceFlow
            }
            if mode == .deviceFlow {
                api.token = try await deviceToken(using: api)
                if try await api.signInMode() == .tokenless { api.token = nil }
            }
            try Task.checkCancellation()
            let connected = try await preparedLibrary(api: api)
            try await SessionKeychain.saveAsync(.init(server: server.url, token: api.token))
            hasSavedSession = true
            savedSessionHasToken = api.token != nil
            library = connected
            PaperBackground.schedule()
            showingNoLoginNote = api.token == nil
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch is CancellationError {
            return
        } catch {
            issue = error.localizedDescription
        }
    }

    @MainActor private func recheckSignInMode() async {
        guard let library else { return }
        let api = library.api
        do {
            let mode = try await api.signInMode()
            try Task.checkCancellation()
            guard self.library === library else { return }
            if mode == .tokenless {
                if savedSessionHasToken {
                    try await SessionKeychain.saveAsync(.init(server: api.server.url, token: nil))
                    let replacement = try await preparedLibrary(api: PaperAPI(server: api.server))
                    guard self.library === library else { return }
                    library.offline.stop()
                    self.library = replacement
                    savedSessionHasToken = false
                    issue = nil
                    showingNoLoginNote = true
                }
            } else if api.token == nil {
                signOut(message: PaperError.expiredSignIn.localizedDescription)
            }
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled, self.library === library {
                signOut(message: PaperError.expiredSignIn.localizedDescription)
            }
        } catch let error as KeychainError {
            issue = error.localizedDescription
        } catch {
            // Keep the session if the server is temporarily unreachable.
        }
    }

    private func deviceToken(using api: PaperAPI) async throws -> String {
        let verifier = try DeviceSignIn.randomString()
        let state = try DeviceSignIn.randomString()
        let request = try await api.startSignIn(challenge: DeviceSignIn.challenge(for: verifier), state: state)
        guard request.expiresAt > Int64(Date().timeIntervalSince1970 * 1000) else { throw PaperError.expiredRequest }

        let url = try api.server.authorizationURL(request.authorizeUrl)
        let callback = try await webAuthentication.authenticate(
            using: url, callback: .customScheme(DeviceSignIn.scheme), additionalHeaderFields: [:]
        )
        let code = try DeviceSignIn.code(from: callback, state: state)
        return try await api.exchange(code: code, verifier: verifier).token
    }

    private func signOut(message: String? = nil) {
        do {
            try SessionKeychain.remove()
            library?.offline.stop()
            Diagnostics.disconnect()
            library = nil
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: PaperBackground.identifier)
            hasSavedSession = false
            savedSessionHasToken = false
            showingNoLoginNote = false
            showingSettings = false
            issue = message
        } catch {
            if message != nil {
                library?.offline.stop()
                Diagnostics.disconnect()
                library = nil
                showingSettings = false
            }
            issue = error.localizedDescription
        }
    }

    private func libraryView(model: LibraryModel, showSettings: @escaping @MainActor () -> Void) -> some View {
        let token = model.api.token
        return LibraryScreen(model: model, showSettings: showSettings) {
            if library === model, model.api.token == token {
                signOut(message: PaperError.expiredSignIn.localizedDescription)
            }
        }.id(ObjectIdentifier(model))
    }
}

@Observable @MainActor
final class LibraryModel {
    var api: PaperAPI
    let readingSettings: ReadingSettings
    let highlights: HighlightStore
    let offline: OfflineLibrary
    var navigation: NavigationSnapshot? { offline.navigation ?? onlineNavigation }
    private var onlineNavigation: NavigationSnapshot?
    private(set) var navigationError: String?
    private(set) var unreadBriefings = 0

    func setUnreadBriefings(_ count: Int) {
        let value = max(0, count)
        if unreadBriefings != value { unreadBriefings = value }
    }
    private struct IconCacheKey: Equatable {
        let offline: Int
        let online: Int
        let server: URL
    }

    @ObservationIgnored private var refreshID = UUID()
    @ObservationIgnored private var onlineNavigationRevision = 0
    @ObservationIgnored private var cachedIconsKey: IconCacheKey?
    @ObservationIgnored private var cachedFeedIcons: [String: URL] = [:]

    var feedIcons: [String: URL] {
        guard let navigation else { return [:] }
        let key = IconCacheKey(offline: offline.navigationRevision, online: onlineNavigationRevision, server: api.server.url)
        if cachedIconsKey == key { return cachedFeedIcons }
        return PerformanceTrace.measure("LibraryModel.feedIcons") {
            var urls: [String: URL] = [:]
            for folder in navigation.folders {
                for feed in folder.feeds {
                    if let icon = api.server.iconURL(feed.iconUrl) { urls[feed.id] = icon }
                }
            }
            for feed in navigation.uncategorized {
                if let icon = api.server.iconURL(feed.iconUrl) { urls[feed.id] = icon }
            }
            cachedIconsKey = key
            cachedFeedIcons = urls
            return urls
        }
    }

    init(api: PaperAPI) {
        self.api = api
        readingSettings = ReadingSettings(server: api.server.url)
        offline = OfflineLibrary(api: api)
        highlights = HighlightStore(server: api.server, offline: offline)
    }

    func refresh(onExpired: @escaping @MainActor () -> Void) async {
        await PerformanceTrace.measureAsync("LibraryModel.refresh") {
            let id = UUID()
            let api = self.api
            refreshID = id
            await withTaskGroup(of: Void.self) { group in
                if offline.canRequestServer {
                    group.addTask { @MainActor in
                        do {
                            let count = try await api.unreadBriefingsCount()
                            try Task.checkCancellation()
                            if self.refreshID == id { self.setUnreadBriefings(count) }
                        } catch PaperError.expiredSignIn {
                            if !Task.isCancelled, self.api.token == api.token { onExpired() }
                        } catch {}
                    }
                }
                group.addTask { @MainActor in
                    do {
                        let navigation = try await self.offline.refreshNavigation(api: api)
                        try Task.checkCancellation()
                        guard self.refreshID == id else { return }
                        if let navigation, self.onlineNavigation != navigation {
                            self.onlineNavigation = navigation
                            self.onlineNavigationRevision += 1
                        }
                        self.navigationError = nil
                    } catch PaperError.expiredSignIn {
                        if !Task.isCancelled, self.api.token == api.token { onExpired() }
                        return
                    } catch PaperError.unreachable {
                        self.offline.disconnected()
                        if self.navigation == nil, self.refreshID == id {
                            self.navigationError = PaperError.unreachable.localizedDescription
                        }
                    } catch is CancellationError {
                        return
                    } catch {
                        if self.refreshID == id { self.navigationError = error.localizedDescription }
                    }
                    guard !Task.isCancelled, self.refreshID == id else { return }
                    await self.offline.refresh(api: api, expedite: true, onExpired: onExpired)
                }
            }
        }
    }
}

private enum PaperBackground {
    static var identifier: String {
        (Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String])?.first
            ?? "io.github.cliophate.paper.refresh"
    }

    @MainActor static func schedule() {
        #if DEBUG && targetEnvironment(simulator)
        if PaperAPI.hasSimulatorFixtures { return }
        #endif
        let request = BGAppRefreshTaskRequest(identifier: identifier)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 30 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}
