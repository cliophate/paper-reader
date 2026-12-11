import SwiftUI

struct ReaderAppearance: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @AppStorage("appearance") private var appearance: Appearance = .system
    @AppStorage("readerTextSize") private var textSize = 19

    let settings: ReadingSettings
    let api: PaperAPI
    let onExpired: @MainActor () -> Void

    var body: some View {
        NavigationStack {
            Form {
                Picker("Theme", selection: $appearance) {
                    ForEach([Appearance.light, .dark, .black, .system]) { Text($0.rawValue).tag($0) }
                }
                .listRowBackground(theme.panel)

                fontChoices(serif: true)
                fontChoices(serif: false)

                Section {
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
                    Picker("Column", selection: Binding(
                        get: { settings.column }, set: { change(.columnWidth, to: $0.rawValue) }
                    )) {
                        ForEach(ReaderColumn.allCases) { Text($0.title).tag($0) }
                    }
                }
                .listRowBackground(theme.panel)

                if let issue = settings.issue {
                    Section {
                        Text(issue).foregroundStyle(theme.signal)
                        Button("Refresh shared settings") {
                            Task { await settings.sync(api: api, refresh: true, onExpired: onExpired) }
                        }
                    }
                    .listRowBackground(theme.panel)
                }
            }
            .font(.inter(16))
            .scrollContentBackground(.hidden)
            .background(theme.bg.ignoresSafeArea())
            .scrollEdgeEffectStyle(.hard, for: .all)
            .navigationTitle("Appearance")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(theme.bg, for: .navigationBar)
            .toolbarBackgroundVisibility(.visible, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .preferredColorScheme(appearance.preferredColorScheme)
    }

    private func fontChoices(serif: Bool) -> some View {
        Section(serif ? "Reading type · Serif" : "Sans serif") {
            ForEach(ReaderFont.allCases.filter { $0.serif == serif }) { font in
                Button {
                    change(.font, to: font.rawValue)
                } label: {
                    HStack {
                        Text(font.title)
                            .font(.custom(font.previewPostScriptName, size: 17, relativeTo: .body))
                        Spacer()
                        if settings.font == font {
                            Image(systemName: "checkmark").foregroundStyle(theme.signal)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityAddTraits(settings.font == font ? .isSelected : [])
                .accessibilityIdentifier("reader-font-\(font.rawValue)")
            }
        }
        .listRowBackground(theme.panel)
    }

    private func change(_ key: ReadingPreferences.Key, to value: String) {
        Task { await settings.set(key, to: value, api: api, onExpired: onExpired) }
    }
}
