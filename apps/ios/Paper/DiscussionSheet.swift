import SwiftUI

struct DiscussionTarget: Identifiable {
    let id = UUID()
    let entryId: String
    let fullText: Bool
    let quote: String
}

struct DiscussionSheet: View {
    @Environment(\.paperTheme) private var theme
    @Environment(\.dismiss) private var dismiss
    @State private var discussion: Discussion?
    @State private var provider: Discussion.Provider?
    @State private var source: Discussion.Source.Paragraph?
    @State private var question = ""
    @State private var quote = ""
    @State private var pending: Discussion.Question?
    @State private var sending = false
    @State private var confirmingDelete = false
    @State private var reconnecting = false
    @State private var issue: String?
    @State private var nearBottom = true
    let target: DiscussionTarget
    let api: PaperAPI
    let onExpired: @MainActor () -> Void

    var body: some View {
        NavigationStack {
            conversation
                .navigationTitle("Discuss")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { discussionToolbar }
                .alert("Delete the discussion and its saved article text?", isPresented: $confirmingDelete) {
                    Button("Delete", role: .destructive) { Task { await change(delete: true) } }
                    Button("Cancel", role: .cancel) {}
                }
                .sheet(item: $source) { paragraph in sourceSheet(paragraph) }
                .task { await open() }
        }
        .tint(theme.signal)
    }

    private var conversation: some View {
        VStack(spacing: 12) {
            if let discussion, let provider {
                messages(discussion, provider: provider)
                composer(discussion)
            } else if issue == nil {
                ProgressView("Opening discussion")
            }
            if let issue { Text(issue).foregroundStyle(theme.signal) }
            if reconnecting { Text("Reconnecting to Paper").foregroundStyle(theme.muted) }
        }
        .font(.inter(16))
        .foregroundStyle(theme.ink)
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(theme.bg)
    }

    @ToolbarContentBuilder
    private var discussionToolbar: some ToolbarContent {
        ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } }
        ToolbarItem(placement: .topBarTrailing) {
            Button(role: .destructive) { confirmingDelete = true } label: {
                Label("Delete discussion", systemImage: "trash")
            }
            .disabled(discussion == nil || discussion?.busy == true || sending)
        }
    }

    private func sourceSheet(_ paragraph: Discussion.Source.Paragraph) -> some View {
        NavigationStack {
            ScrollView { Text(paragraph.text).font(.literata(18, relativeTo: .body)).padding() }
                .navigationTitle("Source paragraph " + paragraph.id)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { Button("Close") { source = nil } }
        }
    }

    private func messages(_ discussion: Discussion, provider: Discussion.Provider) -> some View {
        let paragraphIDs = Set(discussion.source.paragraphs.map(\.id))
        return ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    discussionHeader(discussion, provider: provider)
                    ForEach(discussion.messages) { message in
                        DiscussionMessageRow(message: message, paragraphIDs: paragraphIDs)
                            .equatable()
                    }
                    Color.clear.frame(height: 1).id("end")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .environment(\.openURL, OpenURLAction { url in
                source = discussion.source.paragraphs.first { $0.id == url.lastPathComponent }
                return .handled
            })
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentSize.height - geometry.visibleRect.maxY < 80
            } action: { _, close in nearBottom = close }
            .onAppear { proxy.scrollTo("end", anchor: .bottom) }
            .onChange(of: discussion.revision) {
                if nearBottom { proxy.scrollTo("end", anchor: .bottom) }
            }
        }
    }

    @ViewBuilder
    private func discussionHeader(_ discussion: Discussion, provider: Discussion.Provider) -> some View {
        Text(discussion.source.title).font(.literata(20, relativeTo: .headline))
        Text(provider.name + " · " + provider.model).font(.inter(13, .semibold))
        if !discussion.source.warning.isEmpty { Text(discussion.source.warning) }
        if discussion.source.kind != (target.fullText ? "fulltext" : "feed") {
            Text("This discussion uses a different article version. Delete it to use the current one.")
        }
        if discussion.messages.isEmpty {
            Text("Sending shares the article and this conversation with your " + provider.name + ".")
                .foregroundStyle(theme.muted)
        }
    }

    private var tooLong: Bool { question.utf16.count > 4_000 || quote.utf16.count > 6_000 }

    private var sendDisabled: Bool {
        sending || tooLong || question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func composer(_ discussion: Discussion) -> some View {
        VStack(spacing: 10) {
            if !quote.isEmpty {
                HStack {
                    Text(quote).font(.literata(16, relativeTo: .body)).lineLimit(3)
                    Spacer()
                    Button("Remove passage", systemImage: "xmark.circle") { quote = "" }.labelStyle(.iconOnly)
                }
                .disabled(sending)
            }
            HStack {
                TextField("Ask about this article", text: $question, axis: .vertical)
                    .lineLimit(1...5)
                    .textFieldStyle(.roundedBorder)
                    .disabled(sending)
                if discussion.busy {
                    Button("Stop") { Task { await change(delete: false) } }
                } else {
                    Button("Send") { Task { await send() } }
                        .disabled(sendDisabled)
                }
            }
            if tooLong {
                Text("Use up to 4,000 characters for your question and 6,000 for the passage.")
            }
        }
    }

    private func open() async {
        quote = target.quote
        do {
            let (provider, saved) = try await api.openDiscussion(entryId: target.entryId, fullText: target.fullText)
            self.provider = provider
            discussion = saved
        } catch { report(error); return }
        while !Task.isCancelled, discussion != nil {
            do {
                try await api.discussionEvents(entryId: target.entryId) { event in
                    reconnecting = false
                    switch event {
                    case .snapshot(nil):
                        discussion = nil
                        issue = "This discussion was deleted. Reopen it to start again."
                    case .snapshot(let value?): accept(value)
                    case .delta(let delta): discussion?.apply(delta)
                    }
                }
                return
            } catch PaperError.expiredSignIn {
                if !Task.isCancelled { onExpired() }
                return
            }
            catch {
                guard !Task.isCancelled, discussion != nil else { return }
                reconnecting = true
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
            }
        }
    }

    private func accept(_ next: Discussion) {
        guard next.entryId == target.entryId, let current = discussion, current.revision <= next.revision else { return }
        discussion = next
    }

    private func send() async {
        guard !sending, discussion?.busy == false else { return }
        sending = true
        defer { sending = false }
        issue = nil
        if pending?.question != question || pending?.quote != quote {
            pending = Discussion.Question(entryId: target.entryId, question: question, quote: quote)
        }
        guard let pending else { return }
        do {
            let next: Discussion = try await api.post("/api/discussion/message", body: pending)
            nearBottom = true
            accept(next)
            question = ""
            quote = ""
            self.pending = nil
        } catch { report(error) }
    }

    private func change(delete: Bool) async {
        if delete {
            guard !sending else { return }
            sending = true
        }
        defer { if delete { sending = false } }
        do {
            try await api.changeDiscussion(entryId: target.entryId, delete: delete)
            if delete { dismiss() }
        } catch { report(error) }
    }

    private func report(_ error: any Error) {
        guard !Task.isCancelled else { return }
        if case PaperError.expiredSignIn = error { onExpired() }
        else if !(error is CancellationError) { issue = error.localizedDescription }
    }
}

private struct DiscussionMessageRow: View, Equatable {
    @Environment(\.paperTheme) private var theme
    let message: Discussion.Message
    let paragraphIDs: Set<String>

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.message == rhs.message && lhs.paragraphIDs == rhs.paragraphIDs
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(message.role == "user" ? "You" : "Paper").font(.inter(14, .semibold))
            if let passage = message.quote, !passage.isEmpty {
                Text(passage).font(.literata(16, relativeTo: .body)).foregroundStyle(theme.muted)
            }
            Text(citations(message.text)).textSelection(.enabled)
            if message.status == "running" { ProgressView() }
            if let error = message.error { Text(error).foregroundStyle(theme.signal) }
        }
    }

    private func citations(_ text: String) -> AttributedString {
        var result = AttributedString()
        var start = text.startIndex
        for match in text.matches(of: /\[(P[0-9]+)\]/) {
            let id = String(match.1)
            guard paragraphIDs.contains(id) else { continue }
            result += AttributedString(String(text[start..<match.range.lowerBound]))
            var link = AttributedString(String(match.0))
            link.link = URL(string: "paper-source:/" + id)
            result += link
            start = match.range.upperBound
        }
        result += AttributedString(String(text[start...]))
        return result
    }
}
