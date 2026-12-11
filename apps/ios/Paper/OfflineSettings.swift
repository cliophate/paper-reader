import SwiftUI

struct OfflineSettings: View {
    @Environment(\.paperTheme) private var theme
    @AppStorage("offlineArticleCap") private var cap = OfflineLibrary.defaultCap
    @State private var confirmingClear = false
    @State private var downloading = false

    let library: LibraryModel
    let onExpired: @MainActor () -> Void

    var body: some View {
        let offline = library.offline
        Section("Offline reading") {
            if offline.supported == false {
                Text("This server version doesn't support offline reading.")
                    .foregroundStyle(theme.muted)
            } else {
                LabeledContent("Downloaded articles", value: offline.usage.articles.formatted())
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Downloaded articles")
                    .accessibilityValue(offline.usage.articles.formatted())
                    .accessibilityIdentifier("offline-download-count")
                LabeledContent("Article storage", value: ByteCountFormatter.string(
                    fromByteCount: offline.usage.bytes, countStyle: .file
                ))
                Picker("Article limit", selection: $cap) {
                    ForEach(OfflineLibrary.caps, id: \.self) { Text($0.formatted()).tag($0) }
                }
                .onChange(of: cap) { _, value in Task { await offline.setCap(value) } }
                Button {
                    downloading = true
                    Task {
                        defer { downloading = false }
                        await library.refresh(onExpired: onExpired)
                    }
                } label: {
                    if downloading || offline.syncing {
                        ProgressView("Downloading")
                    } else {
                        Text("Download now")
                    }
                }
                .disabled(downloading || offline.syncing || !offline.canRequestServer)
            }
            if offline.pendingCount > 0 {
                LabeledContent("Pending article changes", value: offline.pendingCount.formatted())
                    .accessibilityIdentifier("offline-pending-count")
            }
            if let message = offline.queueIssue {
                Text(message).foregroundStyle(theme.signal)
                Button("Retry pending changes") { offline.retryEdits() }
            }
            if let message = offline.issue {
                Text(message).foregroundStyle(theme.signal)
            }
            Button("Clear offline data", role: .destructive) { confirmingClear = true }
                .disabled(!offline.hasLocalLists && offline.usage.articles == 0)
                .confirmationDialog("Clear offline data?", isPresented: $confirmingClear, titleVisibility: .visible) {
                    Button("Clear offline data", role: .destructive) { Task { await offline.clear() } }
                } message: {
                    Text("This removes downloaded articles and cached lists. Pending changes stay queued.")
                }
        }
    }
}
