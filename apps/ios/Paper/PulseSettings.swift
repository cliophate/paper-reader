import SwiftUI

struct PulseSettingsSheet: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var error: String?
    @State private var pendingBriefings: Bool?

    let payload: PulsePayload
    let online: Bool
    let onClear: @MainActor (String) async throws -> Void
    let onBriefings: @MainActor (Bool) async throws -> Void

    private var useChoicesInBriefings: Bool {
        pendingBriefings ?? (payload.useStoryChoicesInBriefings == true)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Toggle("Prioritize followed stories and skip muted stories in briefings", isOn: Binding(
                        get: { useChoicesInBriefings },
                        set: { enabled in
                            pendingBriefings = enabled
                            Task { await save { try await onBriefings(enabled) } }
                        }
                    ))
                    .disabled(busy || !online)
                }
                .listRowBackground(theme.panel)

                Section("Story choices") {
                    if let choices = payload.storyChoices, !choices.isEmpty {
                        ForEach(choices) { saved in
                            HStack(alignment: .center, spacing: 12) {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(saved.headline)
                                        .font(.inter(15, .semibold, relativeTo: .subheadline))
                                        .foregroundStyle(theme.ink)
                                    Text(saved.choice.displayLabel())
                                        .font(.inter(12, relativeTo: .caption))
                                        .foregroundStyle(theme.muted)
                                }
                                Spacer(minLength: 8)
                                Button("Clear") {
                                    Task { await save { try await onClear(saved.id) } }
                                }
                                .buttonStyle(.bordered)
                                .tint(theme.signal)
                                .disabled(busy || !online)
                                .accessibilityLabel("Clear choice for \(saved.headline)")
                            }
                            .padding(.vertical, 2)
                        }
                    } else {
                        Text("No saved story choices.")
                            .font(.inter(14, relativeTo: .subheadline))
                            .foregroundStyle(theme.muted)
                    }
                }
                .listRowBackground(theme.panel)

                if let error {
                    Section {
                        Text(error)
                            .font(.inter(13, relativeTo: .footnote))
                            .foregroundStyle(theme.signal)
                    }
                    .listRowBackground(theme.panel)
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.bg.ignoresSafeArea())
            .font(.inter(15))
            .navigationTitle("Pulse settings")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                        .disabled(busy)
                }
            }
            .interactiveDismissDisabled(busy)
        }
        .tint(theme.signal)
    }

    private func save(_ action: @MainActor () async throws -> Void) async {
        busy = true
        defer {
            busy = false
            pendingBriefings = nil
        }
        do {
            try await action()
            error = nil
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct StoryChoiceSheet: View {
    enum Selection: String, CaseIterable, Identifiable {
        case clear
        case follow
        case mute
        case snooze

        var id: Self { self }

        var title: String {
            switch self {
            case .clear: "Default"
            case .follow: "Follow"
            case .mute: "Mute"
            case .snooze: "Snooze"
            }
        }
    }

    @Environment(\.paperTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var selection: Selection
    @State private var snoozePreset: PulseSnoozePreset = .tomorrow
    @State private var customDate: Date
    @State private var busy = false
    @State private var error: String?

    let collection: PulseCollection
    let online: Bool
    let onSave: @MainActor (StoryChoice?) async throws -> Void

    init(collection: PulseCollection, online: Bool, onSave: @escaping @MainActor (StoryChoice?) async throws -> Void) {
        self.collection = collection
        self.online = online
        self.onSave = onSave
        _selection = State(initialValue: collection.isFollowed ? .follow : .clear)
        _customDate = State(initialValue: PulseRules.snoozeDate(for: .tomorrow))
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Text(collection.headline)
                        .font(.inter(15, .semibold, relativeTo: .headline))
                        .foregroundStyle(theme.ink)
                }
                .listRowBackground(theme.panel)

                Section("Show in Pulse") {
                    Picker("Story choice", selection: $selection) {
                        ForEach(Selection.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                    .disabled(busy)

                    if selection == .mute {
                        Text("Articles keep their read status. To clear unread articles first, mark the collection read in Pulse.")
                            .font(.inter(13, relativeTo: .footnote))
                            .foregroundStyle(theme.muted)
                    }
                }
                .listRowBackground(theme.panel)

                if selection == .snooze {
                    Section("Snooze until") {
                        Picker("Snooze preset", selection: $snoozePreset) {
                            ForEach(PulseSnoozePreset.allCases) { preset in
                                Text(preset.title).tag(preset)
                            }
                        }
                        .disabled(busy)

                        if snoozePreset == .custom {
                            DatePicker(
                                "Date and time",
                                selection: $customDate,
                                in: Date.now.addingTimeInterval(60)...,
                                displayedComponents: [.date, .hourAndMinute]
                            )
                            .disabled(busy)
                        }
                    }
                    .listRowBackground(theme.panel)
                }

                if let error {
                    Section {
                        Text(error)
                            .font(.inter(13, relativeTo: .footnote))
                            .foregroundStyle(theme.signal)
                    }
                    .listRowBackground(theme.panel)
                }
            }
            .scrollContentBackground(.hidden)
            .background(theme.bg.ignoresSafeArea())
            .font(.inter(15))
            .navigationTitle("Story options")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { Task { await save() } }
                        .disabled(busy || !online)
                }
            }
            .interactiveDismissDisabled(busy)
        }
        .tint(theme.signal)
    }

    private func save() async {
        let choice: StoryChoice?
        switch selection {
        case .clear:
            choice = nil
        case .follow:
            choice = .follow
        case .mute:
            choice = .mute
        case .snooze:
            let until = PulseRules.snoozeDate(for: snoozePreset, custom: customDate)
            guard until > .now else {
                error = "Choose a future snooze time."
                return
            }
            choice = .snooze(until: Int64((until.timeIntervalSince1970 * 1000).rounded()))
        }

        busy = true
        error = nil
        do {
            try await onSave(choice)
            dismiss()
        } catch is CancellationError {
            busy = false
        } catch {
            self.error = error.localizedDescription
            busy = false
        }
    }
}

struct PulseMergeSheet: View {
    struct Target: Identifiable {
        let id: String
        let title: String
    }

    @Environment(\.paperTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var selectedTargetID: String?
    @State private var busy = false

    let merging: PulseCollection
    let payload: PulsePayload
    let online: Bool
    let onMerge: @MainActor (String) async -> Bool

    private var targets: [Target] {
        var items = payload.collections
            .filter { $0.id != merging.id }
            .map { Target(id: $0.id, title: $0.headline) }
        let existing = Set(items.map(\.id))
        for saved in payload.storyChoices ?? [] where saved.choice.isHidden && saved.id != merging.id && !existing.contains(saved.id) {
            let status = saved.choice == .mute ? "muted" : "snoozed"
            items.append(Target(id: saved.id, title: "\(saved.headline) (\(status))"))
        }
        return items
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Merge \"\(merging.headline)\" into another collection. Undo restores the original choice for the story you merge. The destination keeps its current choice.")
                        .font(.inter(13, relativeTo: .footnote))
                        .foregroundStyle(theme.muted)
                }
                .listRowBackground(theme.panel)

                Section("Destination") {
                    if targets.isEmpty {
                        Text("No other collections are available.")
                            .font(.inter(14, relativeTo: .subheadline))
                            .foregroundStyle(theme.muted)
                    } else {
                        ForEach(targets) { target in
                            Button {
                                selectedTargetID = target.id
                            } label: {
                                HStack {
                                    Text(target.title)
                                        .font(.inter(15, relativeTo: .body))
                                        .foregroundStyle(theme.ink)
                                    Spacer(minLength: 8)
                                    if selectedTargetID == target.id {
                                        Image(systemName: "checkmark")
                                            .foregroundStyle(theme.signal)
                                    }
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(busy)
                        }
                    }
                }
                .listRowBackground(theme.panel)
            }
            .scrollContentBackground(.hidden)
            .background(theme.bg.ignoresSafeArea())
            .navigationTitle("Merge collection")
            .navigationBarTitleDisplayMode(.inline)
            .interactiveDismissDisabled(busy)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                        .disabled(busy)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Merge") {
                        guard let targetID = selectedTargetID else { return }
                        Task {
                            busy = true
                            let merged = await onMerge(targetID)
                            busy = false
                            if merged { dismiss() }
                        }
                    }
                    .disabled(busy || !online || selectedTargetID == nil)
                }
            }
        }
        .tint(theme.signal)
    }
}
