import AuthenticationServices
import SwiftUI

@main
struct PaperApp: App {
    var body: some Scene {
        WindowGroup {
            PaperRoot()
        }
    }
}

private struct PaperRoot: View {
    @AppStorage("appearance") private var appearance: Appearance = .system
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.webAuthenticationSession) private var webAuthentication
    @State private var address = ""
    @State private var library: LibraryModel?
    @State private var hasSavedSession = false
    @State private var isWorking = true
    @State private var issue: String?
    @State private var showingSettings = false

    private var theme: PaperTheme { appearance.palette(for: colorScheme) }

    var body: some View {
        Group {
            if let library {
                libraryView(model: library, showSettings: { showingSettings = true })
            } else {
                signIn
            }
        }
        .task { await restore() }
        .sheet(isPresented: $showingSettings) {
            NavigationStack {
                Form {
                    Picker("Appearance", selection: $appearance) {
                        ForEach(Appearance.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .listRowBackground(theme.panel)
                    Section {
                        if let library {
                            LabeledContent("Server", value: library.api.server.url.host() ?? address)
                        }
                        signOutButton
                    }
                    .listRowBackground(theme.panel)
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
                    signOutButton
                } else {
                    Button { Task { await signInToServer() } } label: {
                        Text("Connect").foregroundStyle(theme.accentInk)
                    }
                    .buttonStyle(.borderedProminent)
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

    private var signOutButton: some View {
        Button(role: .destructive) { signOut() } label: {
            Text("Sign out")
                .foregroundStyle(theme.signal)
                .frame(minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.bordered)
        .tint(theme.signal)
    }

    @MainActor private func restore() async {
        if library != nil { return }
        isWorking = true
        issue = nil
        defer { isWorking = false }
        do {
            guard let saved = try SessionKeychain.load() else {
                hasSavedSession = false
                return
            }
            hasSavedSession = true
            address = saved.server.absoluteString
            var api = PaperAPI(server: try PaperServer(address), token: saved.token)
            let mode = try await api.signInMode()
            try Task.checkCancellation()
            if mode == .tokenless, api.token != nil {
                api.token = nil
                try SessionKeychain.save(.init(server: api.server.url, token: nil))
            } else if mode == .deviceFlow, api.token == nil {
                throw PaperError.expiredSignIn
            }
            library = LibraryModel(api: api)
        } catch PaperError.expiredSignIn {
            signOut(message: PaperError.expiredSignIn.localizedDescription)
        } catch is CancellationError {
            return
        } catch {
            issue = error.localizedDescription
        }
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
            try SessionKeychain.save(.init(server: server.url, token: api.token))
            hasSavedSession = true
            library = LibraryModel(api: api)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch is CancellationError {
            return
        } catch {
            issue = error.localizedDescription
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
            library = nil
            hasSavedSession = false
            showingSettings = false
            issue = message
        } catch {
            if message != nil {
                library = nil
                showingSettings = false
            }
            issue = error.localizedDescription
        }
    }

    private func libraryView(model: LibraryModel, showSettings: @escaping @MainActor () -> Void) -> some View {
        LibraryScreen(model: model, showSettings: showSettings) {
            if library === model {
                signOut(message: PaperError.expiredSignIn.localizedDescription)
            }
        }
    }
}

@Observable @MainActor
final class LibraryModel {
    let api: PaperAPI
    private(set) var navigation: NavigationSnapshot?
    private(set) var navigationError: String?
    private var etag: String?
    @ObservationIgnored private var refreshID = UUID()

    init(api: PaperAPI) {
        self.api = api
    }

    func refresh(onExpired: @MainActor () -> Void) async {
        let id = UUID()
        refreshID = id
        do {
            let result = try await api.navigation(etag: etag)
            try Task.checkCancellation()
            guard refreshID == id else { return }
            if case let .updated(navigation, etag) = result {
                self.navigation = navigation
                self.etag = etag
            }
            navigationError = nil
        } catch PaperError.expiredSignIn {
            onExpired()
        } catch is CancellationError {
            return
        } catch {
            if refreshID == id { navigationError = error.localizedDescription }
        }
    }
}
