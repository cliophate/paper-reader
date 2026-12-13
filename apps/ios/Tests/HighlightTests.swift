import Foundation
import JavaScriptCore
import XCTest
@testable import Paper

final class HighlightTests: XCTestCase {
    func testSelectionMenuOrdersPaperActionsAndFiltersServices() {
        let both = ReaderServices(kirbyConfigured: true, discussionConfigured: true)
        XCTAssertEqual(both.selectionActions.map(\.title), ["Highlight", "Note", "Create Kirby note", "Discuss"])
        XCTAssertEqual(ReaderServices(kirbyConfigured: true).selectionActions, [.highlight, .note, .kirby])
        XCTAssertEqual(ReaderServices(discussionConfigured: true).selectionActions, [.highlight, .note, .discuss])
        XCTAssertEqual(ReaderServices().selectionActions, [.highlight, .note])
    }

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
        // UIKit can request the menu before WebKit posts selectionchange.
        XCTAssertEqual(context.evaluateScript("inside = true; paperHighlights.selectionState().available")?.toBool(), true)
        XCTAssertEqual(context.evaluateScript("changed(); message.selected && message.available")?.toBool(), true)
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
        const innerWidth = 744, scrollY = 0;
        const article = { dataset: { passageBody: "feed" }, getBoundingClientRect: () => ({ right: 660 }) };
        const markers = new Set();
        const document = {
            querySelector(selector) { return selector.includes("button") ? chip : article; },
            createElement() { return { style: {}, setAttribute() {}, addEventListener() {}, remove() { markers.delete(this); } }; },
            body: { append(marker) { markers.add(marker); } },
            addEventListener() {}
        };
        const window = { webkit: { messageHandlers: { readerHighlights: { postMessage(value) { message = value; } } } } };
        globalThis.paperPassage = {
            passageText() { return { text: "chart", range: () => ({ getClientRects: () => [{ top: 10, height: 20 }] }) }; },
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
        context.evaluateScript("last.noteCount = 1; paperHighlights.render([last, first])")
        XCTAssertEqual(context.evaluateScript("chip.textContent")?.toString(), "2 highlights, 1 note")
        XCTAssertEqual(context.evaluateScript("tap({ isTrusted: true }); message.id")?.toString(), "a")
        context.evaluateScript("last.noteCount = 2; paperHighlights.render([last])")
        XCTAssertEqual(context.evaluateScript("chip.textContent")?.toString(), "1 highlight, 2 notes")
        XCTAssertEqual(context.evaluateScript("markers.size")?.toInt32(), 1)
        context.evaluateScript("last.noteCount = 0")
        XCTAssertEqual(context.evaluateScript("paperHighlights.render([last]); chip.textContent")?.toString(), "1 highlight")
        XCTAssertEqual(context.evaluateScript("markers.size")?.toInt32(), 0)
        XCTAssertEqual(context.evaluateScript("paperHighlights.render([]); chip.parentElement.hidden")?.toBool(), true)
        XCTAssertNil(context.exception?.toString())
    }

    @MainActor
    func testPencilSnapsForwardAndReverseStrokesToWholeWords() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ReaderHighlights", withExtension: "js"))
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        globalThis.paperPassage = {};
        const window = { webkit: { messageHandlers: {} } };
        const document = { querySelector: () => ({}), addEventListener() {} };
        """)
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        let result = context.evaluateScript("""
        (() => {
            const text = "🪶 Red, blue bird. Café!";
            const snap = paperHighlights.snapWords;
            const extract = (a,b) => { const r = snap(text,a,b); return text.slice(r.start,r.end); };
            return extract(4,10) === "Red, blue" && extract(14,9) === "blue bird" &&
                extract(20,21) === "Café" && snap(text,6,8) === null && snap(text,2,2) === null;
        })()
        """)
        XCTAssertNil(context.exception?.toString())
        XCTAssertEqual(result?.toBool(), true)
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

    @MainActor
    func testQueuedNoteAndEditsFollowReceiptsAcrossRetryAndRelaunch() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        let file = directory.appending(path: "notes.json")
        defer { try? FileManager.default.removeItem(at: directory) }
        let transport = TestHighlightTransport()
        let start = HighlightStore(file: file)
        let client = UUID()
        XCTAssertTrue(start.add(anchor, to: "fixture", clientId: client))
        let parent = try XCTUnwrap(start.target(client.uuidString, in: "fixture"))
        XCTAssertFalse(start.saveNote("   ", target: parent, editing: nil))
        XCTAssertTrue(start.saveNote("One", target: parent, editing: nil))
        let noted = try XCTUnwrap(start.target(client.uuidString, in: "fixture"))
        XCTAssertTrue(start.saveNote("Two", target: noted, editing: try XCTUnwrap(noted.notes.first)))
        let now = Date.now
        await start.replay(using: transport, now: { now })
        let restored = HighlightStore(file: file, loadImmediately: false)
        await restored.loadIfNeeded()
        let saved = try XCTUnwrap(restored.target("42", in: "fixture"))
        XCTAssertEqual(saved.anchor, anchor)
        XCTAssertEqual(saved.notes.map(\.note), ["Two"])
        XCTAssertTrue(restored.hasNotes(highlight: "42", in: "fixture"))
        await restored.replay(using: transport, now: { now })
        let before = await transport.notes
        XCTAssertEqual(before.count, 1)
        await restored.replay(using: transport, expedite: true)
        XCTAssertFalse(restored.hasPending)
        let notes = await transport.notes
        XCTAssertEqual(notes.count, 2)
        XCTAssertEqual(notes.first, notes.last)
        XCTAssertTrue(notes[0].hasPrefix("42:One:"))
        let revisions = await transport.edits
        XCTAssertEqual(revisions, ["75:1:Two"])
        XCTAssertEqual(restored.rows(for: "fixture").first?.note, "Two")
        XCTAssertTrue(restored.remove("42", from: "fixture"))
        await restored.replay(using: transport)
        let deletes = await transport.deletes
        XCTAssertEqual(deletes, ["42:3"], "Adding and editing a note each bump the parent revision")
    }

    @MainActor
    func testNoteMarkerInvalidatesReaderPaintAndSurvivesDeferredLoad() async throws {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "queue.json")
        let store = HighlightStore(file: file, loadImmediately: false)
        await store.loadIfNeeded()
        XCTAssertTrue(store.add(anchor, to: "fixture"))
        let plain = try XCTUnwrap(store.highlights(for: "fixture").first)
        let target = try XCTUnwrap(store.target(plain.id, in: "fixture"))
        XCTAssertTrue(store.saveNote("Remember this", target: target, editing: nil))
        let marked = try XCTUnwrap(store.highlights(for: "fixture").first)
        XCTAssertEqual(plain.id, marked.id)
        XCTAssertEqual(plain.anchor, marked.anchor)
        XCTAssertNotEqual(plain, marked)
        XCTAssertTrue(marked.hasNotes)
        XCTAssertEqual(marked.noteCount, 1)
        XCTAssertTrue(store.saveNote("Second note", target: target, editing: nil))
        let updated = try XCTUnwrap(store.highlights(for: "fixture").first)
        XCTAssertNotEqual(marked, updated)
        XCTAssertEqual(updated.noteCount, 2)

        let restored = HighlightStore(file: file, loadImmediately: false)
        await restored.loadIfNeeded()
        XCTAssertEqual(restored.highlights(for: "fixture"), [updated])
    }

    @MainActor
    func testSelectionNoteOnlyCreatesItsHighlightOnSaveAndReusesItAfterReplay() async throws {
        struct Item: Decodable { let entry: Article }
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "article-harbor", withExtension: "json"))
        let article = try JSONDecoder().decode(Item.self, from: Data(contentsOf: url)).entry
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appending(path: "queue.json")
        let store = HighlightStore(file: file)
        let draft = store.noteTarget(for: anchor, in: article)
        XCTAssertNotNil(draft.newHighlight)
        XCTAssertFalse(store.hasPending)
        XCTAssertFalse(store.saveNote(" ", target: draft, editing: nil))
        XCTAssertFalse(store.hasPending)
        XCTAssertTrue(store.saveNote("Check chart", target: draft, editing: nil))

        let restored = HighlightStore(file: file, loadImmediately: false)
        await restored.loadIfNeeded()
        let entryId = article.summary.id
        XCTAssertEqual(restored.highlights(for: entryId).map(\.noteCount), [1])
        XCTAssertNil(restored.noteTarget(for: anchor, in: article).newHighlight)
        let transport = TestHighlightTransport()
        await restored.replay(using: transport)
        await restored.replay(using: transport, expedite: true)
        XCTAssertFalse(restored.hasPending)
        let creates = await transport.creates
        XCTAssertEqual(creates, [try XCTUnwrap(draft.newHighlight)])
        let existing = restored.noteTarget(for: anchor, in: article)
        XCTAssertNil(existing.newHighlight)
        XCTAssertEqual(existing.parent, 42)
        XCTAssertEqual(existing.notes.map(\.note), ["Check chart"])
    }

    @MainActor
    func testPencilUndoUsesAcknowledgedID() async {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = HighlightStore(file: directory.appending(path: "queue.json"), loadImmediately: false)
        await store.loadIfNeeded()
        let transport = TestHighlightTransport()
        let id = UUID()
        store.add(anchor, to: "fixture", clientId: id)
        await store.replay(using: transport)
        XCTAssertTrue(store.remove(id.uuidString, from: "fixture"))
        await store.replay(using: transport)
        let deletes = await transport.deletes
        XCTAssertEqual(deletes, ["42:1"])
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

    private(set) var notes: [String] = []
    private(set) var edits: [String] = []

    func createNote(entryId: String, parentId: Int, note: String, clientId: UUID) async throws -> HighlightReceipt {
        notes.append("\(parentId):\(note):\(clientId)")
        if notes.count == 1 { throw PaperError.unreachable }
        return HighlightReceipt(id: 75)
    }

    func editNote(entryId: String, id: Int, revision: Int, note: String) async throws {
        edits.append("\(id):\(revision):\(note)")
    }

    func deleteHighlight(id: Int, revision: Int) async throws {
        deletes.append("\(id):\(revision)")
        if failDelete {
            failDelete = false
            throw PaperError.unreachable
        }
    }
}
