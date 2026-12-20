import SwiftUI

struct PulseQuestions: View {
    private struct Reply: Identifiable {
        let id = UUID()
        let question: String
        let answer: CollectionAnswer
        let isMore: Bool
    }

    @Environment(\.paperTheme) private var theme
    @State private var suggestions: [String] = []
    @State private var loadingSuggestions = false
    @State private var suggestionsError: String?
    @State private var replies: [Reply] = []
    @State private var question = ""
    @State private var asking = false
    @State private var answerError: String?
    @State private var expandedSources: Set<UUID> = []
    @State private var suggestionsRequestID = UUID()
    @State private var answerRequestID = UUID()
    @State private var suggestionsTask: Task<Void, Never>?
    @State private var answerTask: Task<Void, Never>?

    let collection: PulseCollection
    let revision: String
    let api: PaperAPI
    let offline: OfflineLibrary
    let onOpenEntry: (String) -> Void
    let onExpired: @MainActor () -> Void

    private var trimmedQuestion: String {
        question.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var tooLong: Bool {
        question.utf16.count > 4_000
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .firstTextBaseline) {
                Text("Go deeper")
                    .font(.inter(16, .semibold, relativeTo: .headline))
                    .foregroundStyle(theme.ink)
                    .accessibilityAddTraits(.isHeader)
                Spacer(minLength: 8)
                Button("New suggestions") {
                    startSuggestions(refresh: true)
                }
                .font(.inter(13, .semibold, relativeTo: .footnote))
                .foregroundStyle(theme.signal)
                .buttonStyle(.plain)
                .disabled(loadingSuggestions || !offline.isOnline)
            }

            if !suggestions.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(suggestions, id: \.self) { suggestion in
                        Button {
                            startAsk(suggestion, previousAnswer: nil, isCustom: false)
                        } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 12))
                                    .foregroundStyle(theme.signal)
                                    .accessibilityHidden(true)
                                Text(suggestion)
                                    .font(.inter(14, relativeTo: .subheadline))
                                    .foregroundStyle(theme.ink)
                                    .multilineTextAlignment(.leading)
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(theme.soft, in: .rect(cornerRadius: 10))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10).strokeBorder(theme.line)
                            }
                        }
                        .buttonStyle(.plain)
                        .disabled(asking || !offline.isOnline)
                    }
                }
            }

            if loadingSuggestions {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Getting suggested questions...")
                        .font(.inter(13, relativeTo: .footnote))
                        .foregroundStyle(theme.muted)
                }
            } else if let suggestionsError {
                Text(suggestionsError)
                    .font(.inter(13, relativeTo: .footnote))
                    .foregroundStyle(theme.signal)
            } else if suggestions.isEmpty {
                Text("No suggested questions for this collection.")
                    .font(.inter(13, relativeTo: .footnote))
                    .foregroundStyle(theme.muted)
            }

            HStack(spacing: 8) {
                TextField("Ask your own question", text: $question)
                    .font(.inter(14))
                    .foregroundStyle(theme.ink)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(theme.panelStrong, in: .rect(cornerRadius: 10))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10).strokeBorder(theme.line)
                    }
                    .submitLabel(.send)
                    .onSubmit {
                        if !asking && !trimmedQuestion.isEmpty && !tooLong && offline.isOnline {
                            startAsk(question, previousAnswer: nil, isCustom: true)
                        }
                    }
                    .disabled(asking || !offline.isOnline)
                    .accessibilityIdentifier("pulse-custom-question")

                Button {
                    startAsk(question, previousAnswer: nil, isCustom: true)
                } label: {
                    Text("Ask")
                        .font(.inter(14, .semibold))
                        .foregroundStyle(theme.accentInk)
                }
                .buttonStyle(.borderedProminent)
                .tint(theme.accent)
                .disabled(asking || trimmedQuestion.isEmpty || tooLong || !offline.isOnline)
            }

            if tooLong {
                Text("Use up to 4,000 characters for your question.")
                    .font(.inter(12, relativeTo: .caption))
                    .foregroundStyle(theme.signal)
            }

            if asking {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text("Reading the collection...")
                        .font(.inter(13, relativeTo: .footnote))
                        .foregroundStyle(theme.muted)
                }
            }

            if let answerError {
                Text(answerError)
                    .font(.inter(13, relativeTo: .footnote))
                    .foregroundStyle(theme.signal)
            }

            if !replies.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    ForEach(replies) { reply in
                        replyView(reply)
                    }
                }
            }
        }
        .padding(16)
        .background(theme.panel, in: .rect(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14).strokeBorder(theme.line)
        }
        .task(id: "\(collection.id):\(revision)") {
            cancelPending()
            suggestions = []
            suggestionsError = nil
            replies = []
            answerError = nil
            expandedSources = []
            question = ""
            await loadSuggestions(refresh: false)
        }
        .onDisappear {
            cancelPending()
        }
    }

    private func cancelPending() {
        suggestionsTask?.cancel()
        suggestionsTask = nil
        answerTask?.cancel()
        answerTask = nil
        suggestionsRequestID = UUID()
        answerRequestID = UUID()
        loadingSuggestions = false
        asking = false
    }

    private func startSuggestions(refresh: Bool) {
        suggestionsTask?.cancel()
        suggestionsTask = Task { await loadSuggestions(refresh: refresh) }
    }

    private func startAsk(_ rawQuestion: String, previousAnswer: String?, isCustom: Bool) {
        answerTask?.cancel()
        answerTask = Task { await ask(rawQuestion, previousAnswer: previousAnswer, isCustom: isCustom) }
    }

    private func replyView(_ reply: Reply) -> some View {
        let showingSources = expandedSources.contains(reply.id)
        return VStack(alignment: .leading, spacing: 8) {
            Text(reply.isMore ? "More on \"\(reply.question)\"" : reply.question)
                .font(.inter(14, .semibold, relativeTo: .subheadline))
                .foregroundStyle(theme.ink)

            Text(reply.answer.text)
                .font(.inter(14, relativeTo: .body))
                .foregroundStyle(theme.ink)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)

            HStack(spacing: 16) {
                Button("Tell me more") {
                    let previous = reply.answer.entryIds.isEmpty ? "" : reply.answer.text
                    startAsk(reply.question, previousAnswer: previous, isCustom: false)
                }
                .font(.inter(13, .semibold, relativeTo: .footnote))
                .foregroundStyle(theme.signal)
                .buttonStyle(.plain)
                .disabled(asking || !offline.isOnline)

                Button(showingSources ? "Hide sources" : "Show sources") {
                    if showingSources {
                        expandedSources.remove(reply.id)
                    } else {
                        expandedSources.insert(reply.id)
                    }
                }
                .font(.inter(13, .semibold, relativeTo: .footnote))
                .foregroundStyle(theme.muted)
                .buttonStyle(.plain)
            }

            if showingSources {
                let citedSources = reply.answer.entryIds.compactMap { id in
                    collection.sources.first { $0.id == id }
                }
                if citedSources.isEmpty {
                    Text("No articles were cited.")
                        .font(.inter(12, relativeTo: .caption))
                        .foregroundStyle(theme.muted)
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(citedSources) { source in
                            Button {
                                onOpenEntry(source.id)
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(source.title)
                                        .font(.inter(13, .semibold, relativeTo: .footnote))
                                        .foregroundStyle(theme.signal)
                                        .multilineTextAlignment(.leading)
                                    Text(source.publication)
                                        .font(.inter(12, relativeTo: .caption))
                                        .foregroundStyle(theme.muted)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 4)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.top, 2)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(theme.soft, in: .rect(cornerRadius: 10))
    }

    private func loadSuggestions(refresh: Bool) async {
        guard offline.isOnline else { return }
        let current = UUID()
        suggestionsRequestID = current
        loadingSuggestions = true
        suggestionsError = nil
        defer { if suggestionsRequestID == current { loadingSuggestions = false } }
        do {
            let questions = try await api.collectionSuggestions(
                collectionID: collection.id,
                revision: revision,
                refresh: refresh
            )
            try Task.checkCancellation()
            guard suggestionsRequestID == current else { return }
            suggestions = questions
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, suggestionsRequestID == current else { return }
            suggestionsError = error.localizedDescription
        }
    }

    private func ask(_ rawQuestion: String, previousAnswer: String?, isCustom: Bool) async {
        let text = rawQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !asking, offline.isOnline else { return }
        let current = UUID()
        answerRequestID = current
        asking = true
        answerError = nil
        defer { if answerRequestID == current { asking = false } }
        do {
            let answer = try await api.collectionAnswer(
                collectionID: collection.id,
                revision: revision,
                question: text,
                previousAnswer: previousAnswer
            )
            try Task.checkCancellation()
            guard answerRequestID == current else { return }
            let reply = Reply(question: text, answer: answer, isMore: previousAnswer != nil)
            replies = Array(replies.suffix(19)) + [reply]
            if isCustom, question.trimmingCharacters(in: .whitespacesAndNewlines) == text {
                question = ""
            }
        } catch PaperError.expiredSignIn {
            if !Task.isCancelled { onExpired() }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, answerRequestID == current else { return }
            answerError = error.localizedDescription
        }
    }
}
