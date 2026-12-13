import SwiftUI

struct SidebarToolbar: View {
    @Environment(\.paperTheme) private var theme
    @State private var showingOfflineStatus = false
    let offline: OfflineLibrary
    let showSettings: @MainActor () -> Void
    let refresh: @MainActor () async -> Void

    var body: some View {
        ColumnBar {
            Button("Settings", systemImage: "gearshape", action: showSettings)
                .buttonStyle(ColumnButtonStyle())
                .frame(width: 44)
                .accessibilityIdentifier("library-settings")
            status
                .frame(maxWidth: .infinity)
                .padding(.trailing, 44)
        }
    }

    private var status: some View {
        let label = offline.canRequestServer ? "Can't reach server" : "Offline"
        let pending = offline.pendingCount
        let changes = pending == 1 ? "change" : "changes"
        let pendingLabel = pending == 1 ? "1 article change pending" : "\(pending) article changes pending"
        return Button {
            if offline.isOnline { Task { await refresh() } }
            else { showingOfflineStatus = true }
        } label: {
            Group {
                if !offline.isOnline {
                    Text(pending == 0 ? label : "\(label) · \(pending) \(changes) waiting")
                } else if offline.syncing {
                    Text("Updating…")
                } else if let date = offline.lastUpdated {
                    TimelineView(.periodic(from: date, by: 60)) { context in
                        Text(updated(date, now: context.date))
                    }
                } else {
                    Text("Refresh")
                }
            }
            .multilineTextAlignment(.center)
            .font(.inter(12, relativeTo: .caption))
            .foregroundStyle(theme.muted)
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(pending > 0 ? pendingLabel : "")
        .accessibilityHint(offline.isOnline ? "Refresh articles" : "Shows offline status")
        .accessibilityIdentifier(offline.isOnline ? "library-refresh" : "offline-indicator")
        .popover(isPresented: $showingOfflineStatus) {
            VStack(alignment: .leading, spacing: 8) {
                Text(label).font(.inter(15, .semibold))
                Text(offline.canRequestServer
                     ? "Your device has a network connection. Paper couldn't reach your server."
                     : "Connect to a network to sync with your server.")
                if pending > 0 {
                    Text("\(pendingLabel). Paper will send them when it reconnects.")
                }
            }
            .font(.inter(14, relativeTo: .subheadline))
            .foregroundStyle(theme.ink)
            .frame(idealWidth: 250, maxWidth: 280, alignment: .leading)
            .padding(16)
        }
    }

    private func updated(_ date: Date, now: Date) -> String {
        let minutes = Int(now.timeIntervalSince(date) / 60)
        if minutes < 1 { return "Updated just now" }
        if minutes < 60 { return "Updated \(minutes) min ago" }
        return "Updated \(date.formatted(.relative(presentation: .numeric)))"
    }
}
