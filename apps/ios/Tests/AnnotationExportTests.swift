import Foundation
import XCTest
@testable import Paper

final class AnnotationExportTests: XCTestCase {
    // Same strings and expected Markdown as tests/annotations.test.ts.
    private func article(_ exact: String = "One\nTwo", title: String = "A journal", author: String = "Fixture author",
                         published: String = "2026-01-02", url: String = "https://example.test/story") -> LibraryAnnotation {
        let anchor = PassageAnchor(body: .feed, quote: .init(exact: exact, prefix: "", suffix: ""),
                                   position: .init(start: 0, end: exact.utf16.count))
        return LibraryAnnotation(id: 1, entryId: "fixture", parentId: nil, anchor: anchor, note: "", createdAt: "",
                                 title: title, author: author, publishedAt: published, url: url, revision: 1)
    }

    private func note(_ text: String, on article: LibraryAnnotation) -> LibraryAnnotation {
        var row = article
        row.id = 2
        row.parentId = article.id
        row.anchor = nil
        row.note = text
        return row
    }

    func testNoteBeforeParent() {
        let row = article()
        let expected = "# A journal\n\nFixture author\n\n2026\\-01\\-02\n\n<https://example.test/story>\n\n> One\n> Two\n\nField note\\.\n"
        XCTAssertEqual(AnnotationExport.annotationMarkdown([note("Field note.", on: row), row]), expected)
    }

    func testLiteralFieldsAndSourceSchemes() {
        let line = "# `code` *bold* _em_ [link](url) + - 1. ! | <b> ~ \\"
        let literal = ##"\# \`code\` \*bold\* \_em\_ \[link\]\(url\) \+ \- 1\. \! \| \<b\> \~ \\"##
        let text = line + "\n> quote\n===\n    indented\n\tlist\n&amp;"
        let escaped = literal + "\n\\> quote\n\\=\\=\\=\n&#32;&#32;&#32;&#32;indented\n&#9;list\n\\&amp\\;"
        let row = article(text, title: line, author: text, published: "", url: "https://example.test/a (b)")
        let quote = escaped.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
        let expected = ["# " + literal, escaped, "<https://example.test/a%20(b)>", quote, escaped]
        XCTAssertEqual(AnnotationExport.annotationMarkdown([row, note(text, on: row)]),
                       expected.joined(separator: "\n\n") + "\n")
        for url in ["javascript:alert(1)", "data:text/html,fixture", "/relative"] {
            XCTAssertFalse(AnnotationExport.annotationMarkdown([article(url: url)]).contains(url))
        }
    }

    func testHardBreaks() {
        let row = article("One  \nTwo")
        let output = AnnotationExport.annotationMarkdown([row, note("Three   \r\nFour", on: row)])
        XCTAssertTrue(output.contains("> One\n> Two\n\nThree\nFour\n"))
    }

    @MainActor
    func testSearchHitIncludesParentAndSharesMatchingTextAndFile() async throws {
        let row = article()
        let page = LibraryAnnotationPage(items: [note("Field note.", on: row)], parents: [1: try XCTUnwrap(row.anchor)], next: nil)
        let request = AnnotationExport.Request(search: "field", cached: page, online: false, changes: .init(edits: []))
        let file = try await AnnotationExport.prepare(request, api: PaperAPI(server: try PaperServer("https://example.test")))
        defer { try? FileManager.default.removeItem(at: file.file.deletingLastPathComponent()) }
        XCTAssertEqual(file.file.lastPathComponent, "paper-highlights.md")
        XCTAssertEqual(try String(contentsOf: file.file, encoding: .utf8), file.text)
        XCTAssertEqual(file.text, AnnotationExport.annotationMarkdown([row, note("Field note.", on: row)]))
    }

    func testDiscussionDeltaRequiresNextRevisionAndRunningReply() throws {
        let json = #"{"entryId":"fixture","revision":4,"messages":[{"id":"answer","role":"assistant","text":"A","status":"running"}],"source":{"title":"Title","kind":"feed","warning":"","paragraphs":[]}}"#
        var discussion = try JSONDecoder().decode(Discussion.self, from: Data(json.utf8))
        discussion.apply(.init(entryId: "fixture", revision: 6, messageId: "answer", delta: "skip"))
        discussion.apply(.init(entryId: "fixture", revision: 5, messageId: "wrong", delta: "skip"))
        let delta = Data(#"{"entryId":"fixture","revision":5,"messageId":"answer","delta":"B"}"#.utf8)
        guard case let .delta(update) = try Discussion.Event(data: delta, isDelta: true) else { return XCTFail() }
        discussion.apply(update)
        discussion.apply(update)
        XCTAssertEqual(discussion.messages.last?.text, "AB")
        XCTAssertEqual(discussion.revision, 5)
    }
}
