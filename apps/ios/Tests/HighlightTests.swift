import Foundation
import JavaScriptCore
import XCTest
@testable import Paper

final class HighlightTests: XCTestCase {
    func testPassageAnchorUsesWebJSONAndUTF16Offsets() throws {
        // Emoji and paragraph fixture from tests/annotations.test.ts.
        let json = #"{"body":"full","quote":{"exact":"lue bird.\nTwo\nbird","prefix":"A 🪶 b","suffix":"s."},"position":{"start":6,"end":24}}"#
        let anchor = try JSONDecoder().decode(PassageAnchor.self, from: Data(json.utf8))
        XCTAssertEqual(anchor.body, .full)
        XCTAssertEqual(anchor.position.start, anchor.quote.prefix.utf16.count)
        XCTAssertEqual(anchor.position.end - anchor.position.start, anchor.quote.exact.utf16.count)
        XCTAssertEqual(try JSONDecoder().decode(PassageAnchor.self, from: JSONEncoder().encode(anchor)), anchor)
    }

    @MainActor
    func testNativeScriptUsesWebQuoteContextAndLeavesTiesUnmarked() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ReaderPassage", withExtension: "js"))
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        let result = context.evaluateScript("""
        (() => {
            const { anchorPassage, locatePassage } = paperPassage;
            const anchor = anchorPassage('Red bird. Blue bird.', { start: 15, end: 19 }, 'feed');
            const changed = 'A blue jay and bird. Red bird. Blue bird.';
            const paragraph = 'x'.repeat(64) + 'cat' + 'y'.repeat(64);
            const repeated = paragraph + paragraph;
            const tie = anchorPassage(repeated, { start: 64, end: 67 }, 'feed');
            return locatePassage(changed, 'full', anchor)?.start === changed.lastIndexOf('bird') &&
                locatePassage('Red kite. Blue kite.', 'feed', anchor) === null &&
                locatePassage('new ' + repeated, 'feed', tie) === null;
        })()
        """)
        XCTAssertNil(context.exception?.toString())
        XCTAssertEqual(result?.toBool(), true)
    }

    @MainActor
    func testQueueRetainsCreateAndRetriesWithSameClientIDAfterRelaunch() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let file = directory.appending(path: "queue.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = TestHighlightTransport(failCreate: true)
        let start = HighlightStore(file: file)
        XCTAssertTrue(start.add(anchor, to: "fixture"))
        let local = try XCTUnwrap(start.highlights(for: "fixture").first)
        await start.replay(using: transport)
        XCTAssertTrue(start.hasPending)
        XCTAssertTrue(start.issue(for: "fixture")?.contains("fixture conflict") ?? false)

        let restored = HighlightStore(file: file)
        XCTAssertEqual(restored.highlights(for: "fixture"), [local])
        await restored.replay(using: transport)
        XCTAssertFalse(restored.hasPending)
        XCTAssertEqual(restored.highlights(for: "fixture").first?.id, "42")
        let creates = await transport.creates
        XCTAssertEqual(creates.count, 2)
        XCTAssertEqual(creates.first, creates.last)
        XCTAssertEqual(creates.first?.clientId.uuidString, local.id)
        XCTAssertEqual(creates.first?.anchor, anchor)
        XCTAssertFalse(HighlightStore(file: file).hasPending)
    }

    @MainActor
    func testRemovingUnacknowledgedCreateUsesTheReceiptAndPersistsFailedDelete() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let file = directory.appending(path: "queue.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = TestHighlightTransport(failDelete: true)
        let start = HighlightStore(file: file)
        XCTAssertTrue(start.add(anchor, to: "fixture"))
        let local = try XCTUnwrap(start.highlights(for: "fixture").first)
        XCTAssertTrue(start.remove(local.id, from: "fixture"))
        XCTAssertTrue(start.highlights(for: "fixture").isEmpty)
        await start.replay(using: transport)
        XCTAssertTrue(start.hasPending)
        XCTAssertTrue(start.highlights(for: "fixture").isEmpty)

        let restored = HighlightStore(file: file)
        await restored.replay(using: transport)
        XCTAssertFalse(restored.hasPending)
        let creates = await transport.creates
        let deletes = await transport.deletes
        XCTAssertEqual(creates.count, 1)
        XCTAssertEqual(creates.first?.clientId.uuidString, local.id)
        XCTAssertEqual(deletes, ["42:1", "42:1"])
    }

    private var anchor: PassageAnchor {
        PassageAnchor(body: .feed, quote: .init(exact: "bird", prefix: "Blue ", suffix: "."),
                      position: .init(start: 5, end: 9))
    }
}

private actor TestHighlightTransport: HighlightTransport {
    private var failCreate: Bool
    private var failDelete: Bool
    private(set) var creates: [HighlightCreate] = []
    private(set) var deletes: [String] = []

    init(failCreate: Bool = false, failDelete: Bool = false) {
        self.failCreate = failCreate
        self.failDelete = failDelete
    }

    func createHighlight(_ create: HighlightCreate) async throws -> HighlightReceipt {
        creates.append(create)
        if failCreate {
            failCreate = false
            throw PaperError.server(409, "fixture conflict")
        }
        return HighlightReceipt(id: 42)
    }

    func deleteHighlight(id: Int, revision: Int) async throws {
        deletes.append("\(id):\(revision)")
        if failDelete {
            failDelete = false
            throw PaperError.unreachable
        }
    }
}
