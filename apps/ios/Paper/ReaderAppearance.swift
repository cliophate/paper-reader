import SwiftUI

struct ReaderAppearance: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.displayScale) private var displayScale
    @State private var contentHeight: CGFloat?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("appearance") private var appearance: Appearance = .system
    @AppStorage("readerTextSize") private var textSize = 19

    let compactSheet: Bool
    let settings: ReadingSettings
    let api: PaperAPI
    let onExpired: @MainActor () -> Void

    var body: some View {
        VStack(spacing: 0) {
            if compactSheet {
                HStack {
                    Text("Appearance")
                        .font(.inter(17, .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button("Done") { dismiss() }
                        .frame(minHeight: 44)
                        .tint(theme.signal)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 6)
            }
            ScrollView {
                controls
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(idealHeight: contentHeight)
            .scrollBounceBehavior(.basedOnSize)
        }
        .frame(idealWidth: 400, maxWidth: 400)
        .background(theme.panelStrong)
        .foregroundStyle(theme.ink)
        .font(.inter(15))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 16) {
            section("Theme") {
                HStack(spacing: 0) {
                    ForEach([Appearance.light, .dark, .black, .system]) { choice in
                        swatch(choice)
                    }
                }
            }

            section("Column") {
                PaperSegments(selection: Binding(
                    get: { settings.column }, set: { change(.columnWidth, to: $0.rawValue) }
                ), values: ReaderColumn.allCases, title: \.title, label: "Column")
            }

            VStack(spacing: 0) {
                Stepper(value: $textSize, in: 14...32) {
                    setting("Size", icon: "textformat.size", value: "\(textSize)")
                }
                .accessibilityIdentifier("reader-text-size")
                Divider()
                Stepper(value: Binding(
                    get: { settings.lineSpacing },
                    set: { change(.lineHeight, to: ReadingPreferences.lineHeightValue($0)) }
                ), in: 12...22) {
                    setting("Line spacing", icon: "arrow.up.and.down",
                            value: ReadingPreferences.lineHeightValue(settings.lineSpacing))
                }
                .accessibilityIdentifier("reader-line-spacing")
            }

            let grid = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 16)) :
                AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            grid {
                fontChoices("Serif", serif: true)
                fontChoices("Sans serif", serif: false)
            }

            Text("Theme and size stay here. Other settings sync.")
                .font(.inter(12, relativeTo: .footnote))
                .foregroundStyle(theme.muted)

            if let issue = settings.issue {
                Text(issue).font(.footnote).foregroundStyle(theme.signal)
                Button("Refresh shared settings") {
                    Task { await settings.sync(api: api, refresh: true, onExpired: onExpired) }
                }
                .tint(theme.signal)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 16)
    }

    private func setting(_ title: String, icon: String, value: String) -> some View {
        LabeledContent {
            Text(value).monospacedDigit().foregroundStyle(theme.muted)
        } label: {
            Label(title, systemImage: icon)
                .font(.inter(13, .semibold, relativeTo: .footnote))
                .foregroundStyle(theme.muted)
        }
        .frame(minHeight: 52)
    }

    private func swatch(_ choice: Appearance) -> some View {
        let selected = appearance == choice
        return Button {
            appearance = choice
        } label: {
            VStack(spacing: 4) {
                HStack(spacing: 0) {
                    choice.palette(for: .light).readerBackground
                    choice.palette(for: .dark).readerBackground
                }
                .frame(width: 40, height: 40)
                .clipShape(Circle())
                .overlay { Circle().strokeBorder(theme.line, lineWidth: 1 / displayScale) }
                .padding(4)
                .overlay {
                    if selected { Circle().strokeBorder(theme.accent, lineWidth: 2) }
                }
                Text(choice.rawValue)
                    .font(.inter(11, relativeTo: .caption2))
                    .foregroundStyle(selected ? theme.ink : theme.muted)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(choice.rawValue)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("reader-theme-\(choice.rawValue)")
    }

    private func heading(_ title: String) -> some View {
        Text(title)
            .font(.inter(13, .semibold, relativeTo: .footnote))
            .foregroundStyle(theme.muted)
            .accessibilityAddTraits(.isHeader)
    }

    private func section(_ title: String, @ViewBuilder picker: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            heading(title)
            picker()
        }
    }

    private func fontChoices(_ title: String, serif: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            heading(title)
            ForEach(ReaderFont.allCases.filter { $0.serif == serif }) { font in
                Button {
                    change(.font, to: font.rawValue)
                } label: {
                    Text(font == .atkinson ? "Atkinson" : font.title)
                        .font(.custom(font.previewPostScriptName, size: 15, relativeTo: .body))
                        .foregroundStyle(settings.font == font ? theme.signal : theme.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .frame(height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(font.title)
                .accessibilityAddTraits(settings.font == font ? .isSelected : [])
                .accessibilityIdentifier("reader-font-\(font.rawValue)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func change(_ key: ReadingPreferences.Key, to value: String) {
        Task { await settings.set(key, to: value, api: api, onExpired: onExpired) }
    }
}
