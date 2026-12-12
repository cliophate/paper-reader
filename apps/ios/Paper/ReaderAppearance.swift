import SwiftUI

struct ReaderAppearance: View {
    @Environment(\.paperTheme) private var theme
    @State private var contentHeight: CGFloat?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("appearance") private var appearance: Appearance = .system
    @AppStorage("readerTextSize") private var textSize = 19

    let compactSheet: Bool
    let settings: ReadingSettings
    let api: PaperAPI
    let onExpired: @MainActor () -> Void
    @FocusState private var panelFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            if compactSheet {
                HStack {
                    Text("Appearance")
                        .font(.inter(17, .semibold))
                        .accessibilityAddTraits(.isHeader)
                    Spacer()
                    closeButton("Done")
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
        .background(theme.panel)
        .background {
            // SwiftUI can expose a shortcut's title even for a hidden button.
            // Reserve Done for the compact sheet's header.
            if !compactSheet {
                closeButton("Close Appearance")
                    .opacity(0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .foregroundStyle(theme.ink)
        .font(.inter(15))
        .focusable()
        .focusEffectDisabled()
        .focused($panelFocused)
        .onAppear { panelFocused = true }
        .onKeyPress(.escape) {
            #if DEBUG && targetEnvironment(simulator)
            ReaderEscapeTrace.record("Appearance.onKeyPress Escape dismiss")
            #endif
            dismiss()
            return .handled
        }
    }

    private func closeButton(_ title: LocalizedStringKey) -> some View {
        Button(title) {
            #if DEBUG && targetEnvironment(simulator)
            ReaderEscapeTrace.record("Appearance close compactSheet=\(compactSheet)")
            #endif
            dismiss()
        }
        .keyboardShortcut(".", modifiers: .command)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 20) {
            segmented("Theme") {
                PaperSegments(selection: $appearance, values: [.light, .dark, .black, .system],
                              title: \.rawValue, label: "Theme", identifier: "reader-theme")
            }

            segmented("Column") {
                PaperSegments(selection: Binding(
                    get: { settings.column }, set: { change(.columnWidth, to: $0.rawValue) }
                ), values: ReaderColumn.allCases, title: \.title, label: "Column")
            }

            VStack(spacing: 0) {
                Stepper(value: $textSize, in: 14...32) {
                    setting("Size", icon: "textformat.size", value: "\(textSize) px")
                }
                .accessibilityIdentifier("reader-text-size")
                Divider()
                Stepper(value: Binding(
                    get: { settings.lineSpacing },
                    set: { change(.lineHeight, to: ReadingPreferences.lineHeightValue($0)) }
                ), in: 12...22) {
                    setting("Line spacing", icon: "line.3.horizontal",
                            value: ReadingPreferences.lineHeightValue(settings.lineSpacing))
                }
                .accessibilityIdentifier("reader-line-spacing")
            }
            .padding(.horizontal, 14)
            .background(theme.panelStrong, in: .rect(cornerRadius: 14))

            let grid = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(spacing: 16)) :
                AnyLayout(HStackLayout(alignment: .top, spacing: 12))
            grid {
                fontChoices("Serif", serif: true)
                fontChoices("Sans serif", serif: false)
            }
            .padding(12)
            .background(theme.panelStrong, in: .rect(cornerRadius: 14))

            Text("Theme and text size stay on this device. Font, spacing and column sync.")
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
        .padding(.top, 4)
        .padding(.bottom, 16)
    }

    private func setting(_ title: String, icon: String, value: String) -> some View {
        LabeledContent {
            Text(value).monospacedDigit().foregroundStyle(theme.muted)
        } label: {
            Label(title, systemImage: icon)
        }
        .frame(minHeight: 52)
    }

    private func segmented(_ title: String, @ViewBuilder picker: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).accessibilityHidden(true)
            picker()
        }
    }

    private func fontChoices(_ title: String, serif: Bool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.inter(12, .semibold, relativeTo: .footnote))
                .foregroundStyle(theme.muted)
                .accessibilityAddTraits(.isHeader)
            ForEach(ReaderFont.allCases.filter { $0.serif == serif }) { font in
                Button {
                    change(.font, to: font.rawValue)
                } label: {
                    HStack(spacing: 4) {
                        Text(font.title)
                            .font(.custom(font.previewPostScriptName, size: 15, relativeTo: .body))
                            .foregroundStyle(settings.font == font ? theme.signal : theme.ink)
                            .multilineTextAlignment(.leading)
                            .lineLimit(font == .opendyslexic ? 1 : nil)
                            .minimumScaleFactor(font == .opendyslexic ? 0.75 : 1)
                        Spacer(minLength: 0)
                        Image(systemName: "checkmark")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(theme.signal)
                            .opacity(settings.font == font ? 1 : 0)
                            .accessibilityHidden(true)
                    }
                    .padding(.horizontal, 6)
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    .background(settings.font == font ? theme.selected : Color.clear, in: .rect(cornerRadius: 8))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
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
