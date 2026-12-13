import SwiftUI

struct NoteEditor: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var note: LibraryAnnotation?
    @State private var text: String
    @State private var failure: String?
    @FocusState private var focused: Bool
    let target: NoteTarget
    let store: HighlightStore

    init(target: NoteTarget, store: HighlightStore) {
        self.target = target
        self.store = store
        _note = State(initialValue: target.notes.first)
        _text = State(initialValue: target.notes.first?.note ?? "")
    }

    private var valid: Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf16.count <= 32_000 &&
            (note == nil || note?.revision != nil) && text != note?.note
    }

    var body: some View {
        NavigationStack {
            editorContent
                .navigationTitle(note == nil ? "Add note" : "Edit note")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save") { save() }
                            .disabled(!valid)
                            .accessibilityIdentifier("save-highlight-note")
                    }
                }
                .onAppear { focused = true }
                .interactiveDismissDisabled(text != (note?.note ?? ""))
        }
        .tint(theme.signal)
    }

    private var editorContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            passage
            if target.notes.count > 1 { notePicker }
            noteField
            validationMessage
        }
        .font(.inter(17))
        .foregroundStyle(theme.ink)
        .padding(20)
        .background(theme.bg)
    }

    private var passage: some View {
        ScrollView {
            Text(target.anchor.quote.exact)
                .font(.literata(19, relativeTo: .body))
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxHeight: 140)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var notePicker: some View {
        Menu("Choose note", systemImage: "note.text") {
            ForEach(target.notes, id: \.id) { item in
                Button(String(item.note.prefix(64))) { note = item; text = item.note }
            }
        }
        .disabled(text != note?.note)
    }

    private var noteField: some View {
        TextEditor(text: $text)
            .scrollContentBackground(.hidden)
            .padding(10)
            .background(theme.panel, in: .rect(cornerRadius: 12))
            .accessibilityLabel("Note")
            .accessibilityIdentifier("highlight-note")
            .focused($focused)
    }

    @ViewBuilder
    private var validationMessage: some View {
        if let failure {
            Text(failure).foregroundStyle(theme.signal)
        } else if note != nil && note?.revision == nil {
            Text("Refresh highlights online before editing this saved note.")
        } else if text.utf16.count > 32_000 {
            Text("Shorten the note to 32,000 characters.")
        }
    }

    private func save() {
        guard store.saveNote(text, target: target, editing: note) else {
            failure = "Paper couldn't save this note on your iPad. Try again."
            return
        }
        if target.newHighlight != nil { Diagnostics.record(.highlightCreated) }
        Diagnostics.record(.noteEdited)
        dismiss()
    }
}
