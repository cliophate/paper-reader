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
                        Button("Sign out", role: .destructive) { signOut() }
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
                    ProgressView(hasSavedSession ? "Connecting" : "Signing in")
                        .font(.inter(14, relativeTo: .subheadline))
                } else if hasSavedSession {
                    Button("Reconnect") { Task { await restore() } }
                        .buttonStyle(.borderedProminent)
                    Button("Sign out", role: .destructive) { signOut() }
                } else {
                    Button("Sign in") { Task { await signInToServer() } }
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
            let api = PaperAPI(server: try PaperServer(address), token: saved.token)
            let status = try await api.status()
            library = LibraryModel(api: api, status: status)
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
            let verifier = try DeviceSignIn.randomString()
            let state = try DeviceSignIn.randomString()
            let request = try await api.startSignIn(challenge: DeviceSignIn.challenge(for: verifier), state: state)
            guard request.expiresAt > Int64(Date().timeIntervalSince1970 * 1000) else { throw PaperError.expiredRequest }

            let url = try server.authorizationURL(request.authorizeUrl)
            let callback = try await webAuthentication.authenticate(
                using: url, callback: .customScheme(DeviceSignIn.scheme), additionalHeaderFields: [:]
            )
            let code = try DeviceSignIn.code(from: callback, state: state)
            let credential = try await api.exchange(code: code, verifier: verifier)
            api.token = credential.token
            let status = try await api.status()
            try Task.checkCancellation()
            try SessionKeychain.save(.init(server: server.url, token: credential.token))
            hasSavedSession = true
            library = LibraryModel(api: api, status: status)
        } catch let error as ASWebAuthenticationSessionError where error.code == .canceledLogin {
            return
        } catch is CancellationError {
            return
        } catch {
            issue = error.localizedDescription
        }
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
    let status: ServerStatus
    private(set) var navigation: NavigationSnapshot?
    private(set) var navigationError: String?
    private var etag: String?
    @ObservationIgnored private var refreshID = UUID()

    init(api: PaperAPI, status: ServerStatus) {
        self.api = api
        self.status = status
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
