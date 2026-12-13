import SwiftUI

struct ColumnBar<Content: View>: View {
    @Environment(\.paperTheme) private var theme
    var reader = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 0, content: content)
            .frame(maxWidth: .infinity, minHeight: 52)
            .labelStyle(.iconOnly)
            .font(.inter(17, relativeTo: .body))
            .tint(theme.muted)
            .background(reader ? theme.readerBackground : theme.panel)
            .overlay(alignment: .top) { Divider() }
    }
}

struct ColumnButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(configuration.isPressed ? 0.5 : 1)
    }
}
