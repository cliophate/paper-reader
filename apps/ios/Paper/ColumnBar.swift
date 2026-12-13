import SwiftUI

struct ColumnBar<Content: View>: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.displayScale) private var displayScale
    @ScaledMetric(relativeTo: .body) private var symbolSize: CGFloat = 17
    var reader = false
    @ViewBuilder let content: () -> Content

    var body: some View {
        HStack(spacing: 0, content: content)
            .frame(maxWidth: 560, minHeight: 52)
            .padding(.horizontal, 6)
            .frame(maxWidth: .infinity)
            .labelStyle(.iconOnly)
            .font(.system(size: symbolSize, weight: .regular))
            .tint(theme.muted)
            .background(reader ? theme.readerBackground : theme.panel)
            .overlay(alignment: .top) { theme.line.frame(height: 1 / displayScale) }
    }
}

struct ColumnButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    var active = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .frame(maxWidth: .infinity, minHeight: 44)
            .contentShape(Rectangle())
            .opacity(isEnabled || active ? (configuration.isPressed ? 0.5 : 1) : 0.4)
    }
}

struct StarBounce: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var bounce = 0
    let filled: Bool

    func body(content: Content) -> some View {
        content.symbolEffect(.bounce, value: bounce)
            .onChange(of: filled) {
                if filled && !reduceMotion { bounce += 1 }
            }
    }
}

struct ReceiptTransition: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content.transition(reduceMotion ? AnyTransition.identity :
            .move(edge: .bottom).combined(with: .opacity).animation(.easeOut(duration: 0.2)))
    }
}
