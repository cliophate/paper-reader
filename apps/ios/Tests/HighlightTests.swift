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
    func testHeaderAndExcerptSelectionsBlockPullWithoutOfferingHighlight() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ReaderHighlights", withExtension: "js"))
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        globalThis.paperPassage = {};
        let changed, message;
        const window = { webkit: { messageHandlers: { readerHighlights: { postMessage(value) { message = value; } } } } };
        const selection = { rangeCount: 1, isCollapsed: false, getRangeAt: () => ({}) };
        function getSelection() { return selection; }
        let inside = false;
        const document = {
            querySelector() { return { dataset: { passageBody: "feed" }, contains: () => inside }; },
            addEventListener(name, callback) { if (name === "selectionchange") changed = callback; }
        };
        """)
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(context.evaluateScript("changed(); message.selected && !message.available")?.toBool(), true)
        XCTAssertEqual(context.evaluateScript("inside = true; changed(); message.selected && message.available")?.toBool(), true)
        XCTAssertEqual(context.evaluateScript("selection.isCollapsed = true; changed(); message.selected")?.toBool(), false)
        // The fallback excerpt has no passage body, even when selected inside the article.
        context.evaluateScript("document.querySelector = () => ({ dataset: {}, contains: () => true }); selection.isCollapsed = false")
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(context.evaluateScript("changed(); message.selected && !message.available")?.toBool(), true)
        XCTAssertNil(context.exception?.toString())
    }

    @MainActor
    func testSelectionChangeDeduplicatesAndEmptyRenderSkipsDOMWalk() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ReaderHighlights", withExtension: "js"))
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        let passageCalls = 0;
        globalThis.paperPassage = {
            passageText() { passageCalls += 1; return { text: "", selection: () => null, range: () => null }; },
            passageIndex() { return { text: "", offsets: [] }; },
            locatePassage() { return null; },
            anchorPassage() { return null; }
        };
        const cssHighlights = new Map();
        globalThis.CSS = { highlights: cssHighlights };
        globalThis.Highlight = class { constructor(...ranges) { this.size = ranges.length; } };
        let changed;
        const messages = [];
        const window = { webkit: { messageHandlers: { readerHighlights: { postMessage(value) { messages.push(value); } } } } };
        const selection = { rangeCount: 1, isCollapsed: false, getRangeAt: () => ({}) };
        function getSelection() { return selection; }
        let inside = false;
        const document = {
            querySelector() { return { dataset: { passageBody: "feed" }, contains: () => inside }; },
            addEventListener(name, callback) { if (name === "selectionchange") changed = callback; }
        };
        """)
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(context.evaluateScript("changed(); changed(); changed(); messages.length")?.toInt32(), 1)
        XCTAssertEqual(context.evaluateScript("inside = true; changed(); changed(); messages.length")?.toInt32(), 2)
        XCTAssertEqual(context.evaluateScript("paperHighlights.render([])")?.toInt32(), 0)
        XCTAssertEqual(context.evaluateScript("passageCalls")?.toInt32(), 0)
        XCTAssertNil(context.exception?.toString())
    }

    @MainActor
    func testHighlightChipFollowsEditsAndUsesPassageOrder() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ReaderHighlights", withExtension: "js"))
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        let tap, message;
        const chip = { parentElement: {}, addEventListener(name, callback) { tap = callback; } };
        const document = {
            querySelector(selector) { return selector.includes("button") ? chip : { dataset: { passageBody: "feed" } }; },
            addEventListener() {}
        };
        const window = { webkit: { messageHandlers: { readerHighlights: { postMessage(value) { message = value; } } } } };
        globalThis.paperPassage = {
            passageText() { return { text: "chart", range: position => position }; },
            passageIndex: text => text, locatePassage: (index, body, anchor) => anchor
        };
        globalThis.CSS = { highlights: new Map() };
        globalThis.Highlight = class { constructor(...ranges) { this.size = ranges.length; } };
        const first = { id: "a", anchor: { start: 1 } }, last = { id: "b", anchor: { start: 3 } };
        """)
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        context.evaluateScript("paperHighlights.render([last, first]); tap({ isTrusted: false })")
        XCTAssertTrue(context.evaluateScript("!message && !chip.parentElement.hidden")?.toBool() == true)
        XCTAssertEqual(context.evaluateScript("chip.textContent")?.toString(), "2 highlights")
        XCTAssertEqual(context.evaluateScript("tap({ isTrusted: true }); message.id")?.toString(), "a")
        XCTAssertEqual(context.evaluateScript("paperHighlights.render([last]); chip.textContent")?.toString(), "1 highlight")
        XCTAssertEqual(context.evaluateScript("paperHighlights.render([]); chip.parentElement.hidden")?.toBool(), true)
        XCTAssertNil(context.exception?.toString())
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
        let transport = TestHighlightTransport(createError: .server(503, nil))
        let now = Date.now
        let start = HighlightStore(file: file)
        XCTAssertTrue(start.add(anchor, to: "fixture"))
        let local = try XCTUnwrap(start.highlights(for: "fixture").first)
        await start.replay(using: transport, now: { now })
        XCTAssertTrue(start.hasPending)
        XCTAssertNil(start.issue(for: "fixture"))

        let restored = HighlightStore(file: file)
        XCTAssertEqual(restored.highlights(for: "fixture"), [local])
        await restored.replay(using: transport, now: { now })
        XCTAssertTrue(restored.hasPending, "A relaunch should retain the scheduled retry")
        await restored.replay(using: transport, expedite: true, now: { now })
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
        await restored.replay(using: transport, expedite: true)
        XCTAssertFalse(restored.hasPending)
        let creates = await transport.creates
        let deletes = await transport.deletes
        XCTAssertEqual(creates.count, 1)
        XCTAssertEqual(creates.first?.clientId.uuidString, local.id)
        XCTAssertEqual(deletes, ["42:1", "42:1"])
    }

    func testRetryBackoffAndRejectionClassification() {
        let start = Date(timeIntervalSince1970: 100)
        let first = HighlightRetry(after: PaperError.unreachable, previous: nil, now: start)
        let second = HighlightRetry(after: PaperError.server(503, nil), previous: first, now: start + 2)
        XCTAssertEqual(first.due, start + 2)
        XCTAssertEqual(second.due, start + 6)
        XCTAssertNil(second.issue(at: start + 299))
        XCTAssertNotNil(second.issue(at: start + 300))
        let repeated = (3...8).reduce(second) { retry, _ in
            HighlightRetry(after: PaperError.unreachable, previous: retry, now: start + 10)
        }
        XCTAssertEqual(repeated.due, start + 130)
        XCTAssertNotNil(repeated.issue(at: start + 10))

        for status in [400, 404, 409] {
            let retry = HighlightRetry(after: PaperError.server(status, "fixture"), previous: nil, now: start)
            XCTAssertNil(retry.due)
            XCTAssertTrue(retry.issue(at: start)?.contains("fixture") == true)
        }
        for status in [408, 425, 429, 500, 503] {
            XCTAssertFalse(HighlightRetry.isRejection(PaperError.server(status, "fixture")))
        }
    }

    @MainActor
    func testRejectedChangeWaitsForManualRetryAndDoesNotBlockAnotherArticle() async {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = TestHighlightTransport(createError: .server(409, "fixture conflict"))
        let store = HighlightStore(file: directory.appending(path: "queue.json"))
        store.add(anchor, to: "fixture")
        store.add(anchor, to: "other")
        let updated = await store.replay(using: transport)
        XCTAssertEqual(updated, ["other"])
        XCTAssertTrue(store.issue(for: "fixture")?.contains("fixture conflict") == true)
        let reconnect = await store.replay(using: transport, expedite: true)
        XCTAssertTrue(reconnect.isEmpty)
        let manualRetry = await store.replay(using: transport, retryEntry: "fixture")
        XCTAssertEqual(manualRetry, ["fixture"])
        XCTAssertNil(store.issue(for: "fixture"))
    }

    @MainActor
    func testUndoCancelsAnUnsentDeleteAndRecreatesAnAcknowledgedDelete() async {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = TestHighlightTransport()
        let store = HighlightStore(file: directory.appending(path: "queue.json"))
        store.add(anchor, to: "fixture")
        await store.replay(using: transport)
        XCTAssertTrue(store.remove("42", from: "fixture"))
        XCTAssertTrue(store.undoRemoval("42", anchor: anchor, in: "fixture"))
        XCTAssertFalse(store.hasPending)
        XCTAssertEqual(store.highlights(for: "fixture").first?.id, "42")

        XCTAssertTrue(store.remove("42", from: "fixture"))
        await store.replay(using: transport)
        XCTAssertTrue(store.highlights(for: "fixture").isEmpty)
        XCTAssertTrue(store.undoRemoval("42", anchor: anchor, in: "fixture"))
        await store.replay(using: transport)
        let creates = await transport.creates
        let deletes = await transport.deletes
        XCTAssertEqual(deletes, ["42:1"])
        XCTAssertEqual(creates.map(\.anchor), [anchor, anchor])
        XCTAssertNotEqual(creates.first?.clientId, creates.last?.clientId)
    }

    @MainActor
    func testDeferredLoadReadsQueueOffMainActor() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let file = directory.appending(path: "queue.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let writer = HighlightStore(file: file)
        XCTAssertTrue(writer.add(anchor, to: "fixture"))
        let saved = try XCTUnwrap(writer.highlights(for: "fixture").first)

        let deferred = HighlightStore(file: file, loadImmediately: false)
        XCTAssertFalse(deferred.hasPending)
        await deferred.loadIfNeeded()
        XCTAssertTrue(deferred.hasPending)
        XCTAssertEqual(deferred.highlights(for: "fixture"), [saved])
    }

    private var anchor: PassageAnchor {
        PassageAnchor(body: .feed, quote: .init(exact: "bird", prefix: "Blue ", suffix: "."),
                      position: .init(start: 5, end: 9))
    }
}

private actor TestHighlightTransport: HighlightTransport {
    private var createError: PaperError?
    private var failDelete: Bool
    private(set) var creates: [HighlightCreate] = []
    private(set) var deletes: [String] = []

    init(createError: PaperError? = nil, failDelete: Bool = false) {
        self.createError = createError
        self.failDelete = failDelete
    }

    func createHighlight(_ create: HighlightCreate) async throws -> HighlightReceipt {
        creates.append(create)
        if let createError {
            self.createError = nil
            throw createError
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
