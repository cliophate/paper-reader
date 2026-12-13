import SwiftUI

enum AnnotationExport {
    private static func literal(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
            .components(separatedBy: "\n").map { line in
                var escaped = ""
                var leading = true
                var spaces = 0
                for scalar in line.unicodeScalars {
                    if scalar == " " { spaces += 1; continue }
                    if spaces > 0 {
                        escaped += String(repeating: leading ? "&#32;" : " ", count: spaces)
                        spaces = 0
                    }
                    if leading && scalar == "\t" { escaped += "&#9;"; continue }
                    leading = false
                    switch scalar.value {
                    case 33...47, 58...64, 91...96, 123...126: escaped += "\\"
                    default: break
                    }
                    escaped.unicodeScalars.append(scalar)
                }
                if spaces == 1 { escaped += leading ? "&#32;" : " " }
                return escaped
            }.joined(separator: "\n")
    }

    private static func sourceLink(_ raw: String?) -> String {
        guard let raw, var parts = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = parts.scheme?.lowercased(), ["https", "http"].contains(scheme),
              let host = parts.host, !host.isEmpty else { return "" }
        parts.scheme = scheme
        parts.host = host.lowercased()
        if parts.port == (scheme == "https" ? 443 : 80) { parts.port = nil }
        if parts.path.isEmpty { parts.path = "/" }
        guard let url = parts.url else { return "" }
        return "<" + url.absoluteString + ">"
    }

    static func annotationMarkdown(_ items: [LibraryAnnotation]) -> String {
        var seen = Set<String>()
        let articles = Dictionary(grouping: items, by: \.entryId)
        var sections = [String]()
        for article in items where seen.insert(article.entryId).inserted {
            let rows = articles[article.entryId] ?? []
            let title = article.title.replacingOccurrences(of: #"[\r\n]+"#, with: " ", options: .regularExpression)
            let metadata = [literal(article.author), literal(article.publishedAt), sourceLink(article.url)]
                .filter { !$0.isEmpty }.joined(separator: "\n\n")
            var parts = ["# " + literal(title), metadata]
            let groups = Dictionary(grouping: rows) { $0.parentId ?? $0.id }
            var included = Set<Int>()
            for row in rows {
                let key = row.parentId ?? row.id
                guard included.insert(key).inserted, let group = groups[key] else { continue }
                if let quote = group.first(where: { $0.anchor != nil })?.anchor?.quote.exact, !quote.isEmpty {
                    parts.append(literal(quote).components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n"))
                }
                for item in group where !item.note.isEmpty { parts.append(literal(item.note)) }
            }
            sections.append(parts.filter { !$0.isEmpty }.joined(separator: "\n\n"))
        }
        return sections.joined(separator: "\n\n---\n\n") + "\n"
    }

    struct Request: Identifiable, Sendable {
        let id = UUID()
        var articleID: String? = nil
        var search = ""
        var cached: LibraryAnnotationPage
        var online: Bool
        var changes: HighlightStore.Changes
    }

    struct Document: Sendable {
        let text: String
        let file: URL
    }

    @concurrent
    static func prepare(_ request: Request, api: PaperAPI) async throws -> Document {
        var page = request.cached
        if request.online {
            if let article = request.articleID {
                page = LibraryAnnotationPage(items: try await api.annotations(article), parents: [:], next: nil)
            } else {
                page = try await api.annotationPage(before: nil, matching: request.search)
                while let cursor = page.next {
                    try Task.checkCancellation()
                    page.append(try await api.annotationPage(before: cursor, matching: request.search))
                }
            }
        }
        try Task.checkCancellation()
        var rows = request.changes.applying(to: page.items)
        if let id = request.articleID { rows.removeAll { $0.entryId != id } }
        page.items = rows
        if !request.search.isEmpty {
            let groups = HighlightGroup.grouped(page, matching: request.search)
            let ids = Set(groups.flatMap { group in
                group.highlights.flatMap { [$0.id] + $0.notes.map(\.id) }
            })
            rows.removeAll { !ids.contains($0.id) }
        }
        rows = page.includingParents(for: rows)
        if request.articleID == nil && request.search.isEmpty {
            rows.sort { $0.entryId < $1.entryId }
        }
        guard !rows.isEmpty else { throw PaperError.server(404, "No highlights to export.") }
        let text = annotationMarkdown(rows)
        try Task.checkCancellation()
        let directory = URL.temporaryDirectory.appending(path: request.id.uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let file = directory.appending(path: "paper-highlights.md")
        do {
            try Data(text.utf8).write(to: file, options: [.atomic, .completeFileProtection])
            return Document(text: text, file: file)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }
}

struct HighlightShareSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var document: AnnotationExport.Document?
    @State private var errorText: String?
    let request: AnnotationExport.Request
    let api: PaperAPI
    let onExpired: @MainActor () -> Void

    var body: some View {
        ZStack {
            if let document {
                ActivitySheet(url: document.file, text: document.text) {
                    Diagnostics.record(.highlightsExported)
                }
                #if DEBUG && targetEnvironment(simulator)
                if PaperAPI.hasSimulatorFixtures {
                    Text(String(document.text.prefix(80)))
                        .font(.system(size: 1))
                        .foregroundStyle(.clear)
                        .accessibilityIdentifier(document.file.lastPathComponent)
                        .allowsHitTesting(false)
                }
                #endif
            } else {
                VStack(spacing: 16) {
                    if let errorText { Text(errorText) }
                    else { ProgressView("Preparing Markdown") }
                    Button("Close") { dismiss() }
                }
                .padding()
            }
        }
        .task {
            do {
                let prepared = try await AnnotationExport.prepare(request, api: api)
                if Task.isCancelled { try? FileManager.default.removeItem(at: prepared.file.deletingLastPathComponent()) }
                else { document = prepared }
            } catch PaperError.expiredSignIn { onExpired() }
            catch { errorText = error.localizedDescription }
        }
        .onDisappear {
            if let document { try? FileManager.default.removeItem(at: document.file.deletingLastPathComponent()) }
        }
    }
}
