import SwiftUI

struct ReaderAppearance: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize
    @AppStorage("appearance") private var appearance: Appearance = .system
    @AppStorage("readerTextSize") private var textSize = 19

    let settings: ReadingSettings
    let api: PaperAPI
    let onExpired: @MainActor () -> Void

    var body: some View {
        Group {
            if typeSize.isAccessibilitySize {
                ScrollView { controls }
            } else {
                controls.fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(idealWidth: 390, maxWidth: 390)
        .background(theme.panel)
        .foregroundStyle(theme.ink)
        .font(.inter(15))
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Appearance")
                    .font(.inter(17, .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }
                    .frame(minHeight: 44)
                    .tint(theme.signal)
            }

            segmented("Theme") {
                Picker("Theme", selection: $appearance) {
                    ForEach([Appearance.light, .dark, .black, .system]) { Text($0.rawValue).tag($0) }
                }
            }

            segmented("Column") {
                Picker("Column", selection: Binding(
                    get: { settings.column }, set: { change(.columnWidth, to: $0.rawValue) }
                )) {
                    ForEach(ReaderColumn.allCases) { Text($0.title).tag($0) }
                }
            }

            Stepper(value: $textSize, in: 14...32) {
                LabeledContent("Size", value: "\(textSize) px")
            }
            .accessibilityIdentifier("reader-text-size")

            Stepper(value: Binding(
                get: { settings.lineSpacing },
                set: { change(.lineHeight, to: ReadingPreferences.lineHeightValue($0)) }
            ), in: 12...22) {
                LabeledContent("Line spacing", value: ReadingPreferences.lineHeightValue(settings.lineSpacing))
            }
            .accessibilityIdentifier("reader-line-spacing")

            Divider()

            HStack(alignment: .top, spacing: 12) {
                fontChoices("Serif", serif: true)
                fontChoices("Sans serif", serif: false)
            }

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
        .padding(.horizontal, 16)
        .padding(.top, 4)
        .padding(.bottom, 16)
    }

    private func segmented(_ title: String, @ViewBuilder picker: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).accessibilityHidden(true)
            picker()
                .labelsHidden()
                .pickerStyle(.segmented)
                .accessibilityLabel(title)
        }
    }

    private func fontChoices(_ title: String, serif: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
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
