import Foundation
import JavaScriptCore
import SwiftUI
import XCTest
import UIKit
@testable import Paper

final class PaperTests: XCTestCase {
    func testStatusWithLoginOffUsesNoToken() throws {
        XCTAssertEqual(try status(enabled: false).signInMode(), .tokenless)
        XCTAssertEqual(try status(enabled: false, bearer: false, pkce: false).signInMode(), .tokenless)
    }

    func testStatusWithLoginOnAndPKCEUsesDeviceFlow() throws {
        XCTAssertEqual(try status(enabled: true).signInMode(), .deviceFlow)
    }

    func testStatusWithLoginOnRequiresPKCEAndBearerTokens() throws {
        for server in [status(enabled: true, pkce: false), status(enabled: true, pkce: nil), status(enabled: true, bearer: false)] {
            XCTAssertThrowsError(try server.signInMode()) { error in
                guard case PaperError.incompatibleServer = error else { return XCTFail("Unexpected error: \(error)") }
            }
        }
    }

    func testStatusRejectsOtherAPIVersions() throws {
        XCTAssertThrowsError(try status(version: 2, enabled: false).signInMode()) { error in
            guard case PaperError.incompatibleServer = error else { return XCTFail("Unexpected error: \(error)") }
        }
    }

    func testPKCEChallengeFromRFC7636() throws {
        let verifier = "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk"
        XCTAssertEqual(DeviceSignIn.challenge(for: verifier), "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let generated = try DeviceSignIn.randomString()
        XCTAssertEqual(generated.count, 43)
        XCTAssertNotNil(generated.wholeMatch(of: /[A-Za-z0-9_-]+/))
        XCTAssertNotEqual(generated, try DeviceSignIn.randomString())
    }

    func testAuthorizationURLStaysOnServerOrigin() throws {
        let server = try PaperServer("  https://paper.example.org:8443  ")
        let expected = "https://paper.example.org:8443/authorize?request=a%2Bb"
        XCTAssertEqual(try server.authorizationURL("/authorize?request=a%2Bb").absoluteString, expected)
        XCTAssertEqual(try server.authorizationURL("authorize?request=a%2Bb").absoluteString, expected)
        XCTAssertThrowsError(try server.authorizationURL("//elsewhere.example.org/authorize"))
        XCTAssertThrowsError(try server.authorizationURL("https://elsewhere.example.org/authorize"))
        XCTAssertThrowsError(try server.authorizationURL("/login?returnTo=%2Fauthorize"))
        XCTAssertThrowsError(try PaperServer("https://paper.example.org/settings"))
        XCTAssertThrowsError(try PaperServer("https://owner@paper.example.org"))
    }

    func testEmptyMarkReadReceiptsRestartTheDismissalTimer() throws {
        let response = Data(#"{"count":0}"#.utf8)
        let first = try JSONDecoder().decode(PaperAPI.ReadReceipt.self, from: response)
        let second = try JSONDecoder().decode(PaperAPI.ReadReceipt.self, from: response)
        XCTAssertNil(first.undoToken)
        XCTAssertNotEqual(first.id, second.id)
    }

    func testStreamReadRequests() {
        XCTAssertEqual(Stream.category("design").requestBody, ["kind": "category", "id": "design"])
        XCTAssertEqual(Stream.feed("feed/a+b").requestBody, ["kind": "feed", "id": "feed/a+b"])
        XCTAssertFalse(StoryFilter(stream: .all, query: "").requiresPreview)
        XCTAssertTrue(StoryFilter(stream: .view("view"), query: "").requiresPreview)
        let search = StoryFilter(stream: .all, query: "maps OR tides", readFilter: .read)
        XCTAssertTrue(search.requiresPreview)
        XCTAssertEqual(search.searchQuery, "is:read (maps OR tides)")
        let stars = StoryFilter(stream: .all, query: "", readFilter: .starred)
        XCTAssertEqual(StoryFilter(stream: .starred, query: "", readFilter: .unread), stars)
        XCTAssertEqual(stars.requestStream, .starred)
        XCTAssertEqual(stars.searchQuery, "")
        let scoped = StoryFilter(stream: .category("design"), query: "maps OR tides", readFilter: .starred)
        XCTAssertEqual(scoped.requestStream, .category("design"))
        XCTAssertEqual(scoped.searchQuery, "is:starred (maps OR tides)")
        XCTAssertTrue(scoped.requiresPreview)
        let label = StoryFilter(stream: .label(2), query: "", readFilter: .starred)
        XCTAssertEqual(label.requestStream.requestBody, ["kind": "label", "id": "2"])
        XCTAssertTrue(label.supportsOffline)
        XCTAssertEqual(label.searchQuery, "is:starred")
        XCTAssertTrue(label.requiresPreview)
    }

    func testEntryQueryPreservesPlusCharacters() throws {
        let server = try PaperServer("https://paper.example.org")
        let url = try server.endpoint("/api/entries", query: Stream.feed("feed/a+b").query)
        XCTAssertTrue(url.absoluteString.contains("id=feed/a%2Bb"))
    }

    func testCallbackRequiresMatchingStateAndDestination() throws {
        let code = String(repeating: "a", count: 43)
        let callback = try XCTUnwrap(URL(string: "\(DeviceSignIn.redirectURI)?code=\(code)&state=fixture"))
        XCTAssertEqual(try DeviceSignIn.code(from: callback, state: "fixture"), code)
        XCTAssertThrowsError(try DeviceSignIn.code(from: callback, state: "other"))
        let duplicate = try XCTUnwrap(URL(string: callback.absoluteString + "&state=fixture"))
        XCTAssertThrowsError(try DeviceSignIn.code(from: duplicate, state: "fixture"))
        let wrongHost = try XCTUnwrap(URL(string: "\(DeviceSignIn.scheme)://other/callback?code=\(code)&state=fixture"))
        XCTAssertThrowsError(try DeviceSignIn.code(from: wrongHost, state: "fixture"))
    }

    func testDecodeNavigation() throws {
        let navigation: NavigationSnapshot = try fixture("navigation")
        let server = try PaperServer("https://paper.example.org")
        let path = "/feed-icons/" + String(repeating: "a", count: 64) + ".png"
        XCTAssertEqual(server.iconURL(navigation.iconsByFeed["local:feed:7"]), server.iconURL(path))
        XCTAssertNil(server.iconURL(navigation.iconsByFeed["local:feed:9"]))
        XCTAssertNil(server.iconURL("http://notes.example.org/favicon.ico"))
        XCTAssertNil(server.iconURL("https://owner@notes.example.org/favicon.ico"))
        XCTAssertEqual(navigation.unread, 8)
        XCTAssertEqual(navigation.starred, 2)
        XCTAssertEqual(navigation.folders.first?.unread, 5)
        XCTAssertEqual(navigation.folders.first?.feeds.first?.unread, 5)
        XCTAssertEqual(navigation.uncategorized.first?.unread, 3)
        XCTAssertEqual(navigation.savedViews.first?.query, "minminutes:8")
        let folder = try XCTUnwrap(navigation.folders.first)
        let category = Stream.category(folder.id)
        XCTAssertEqual(navigation.title(for: category), "Design")
        XCTAssertEqual(category.query, [
            URLQueryItem(name: "kind", value: "category"),
            URLQueryItem(name: "id", value: "local:folder:1")
        ])
        XCTAssertEqual(navigation.title(for: .feed("local:feed:7")), "Field Notes")
        XCTAssertEqual(navigation.title(for: .view("11")), "Long reads")
        XCTAssertEqual(navigation.title(for: .label(2)), "Coastal surveys")
        XCTAssertEqual(navigation.unreadCount(in: .label(2)), 1)
    }

    func testInboxCountsAndNextUnreadUseAdjustedNavigation() throws {
        let navigation: NavigationSnapshot = try fixture("navigation")
        let feed = Stream.feed("local:feed:7")
        let other = Stream.feed("local:feed:9")
        let folder = Stream.category("local:folder:1")
        let adjusted = navigation.adjustingCounts(unreadByFeed: ["local:feed:7": -5])
        XCTAssertEqual(adjusted.unreadCount(in: .all), 3)
        XCTAssertEqual(adjusted.unreadCount(in: folder), 0)
        XCTAssertEqual(adjusted.unreadCount(in: feed), 0)
        XCTAssertNil(adjusted.unreadCount(in: .starred))
        XCTAssertNil(adjusted.unreadCount(in: .view("11")))
        XCTAssertEqual(adjusted.nextUnread(after: folder), other)
        XCTAssertEqual(adjusted.nextUnread(after: feed), other)
        XCTAssertNil(adjusted.nextUnread(after: other))
        XCTAssertNil(adjusted.nextUnread(after: .all))
        XCTAssertEqual(navigation.nextUnread(after: other), feed)
    }

    func testFollowingFoldersUseSidebarOrderWithoutWrapping() {
        let a = Feed(id: "a", title: "A", url: "", unread: 1)
        let b = Feed(id: "b", title: "B", url: "", unread: 0)
        let c = Feed(id: "c", title: "C", url: "", unread: 1)
        let folders = [a, b, c].map { Folder(id: $0.id, title: $0.title, unread: $0.unread, feeds: [$0]) }
        let navigation = NavigationSnapshot(unread: 2, starred: 1, folders: folders, uncategorized: [], savedViews: [])
        func candidates(_ stream: Paper.Stream, _ state: ReadFilter, query: String = "") -> [String] {
            let filter = StoryFilter(stream: stream, query: query, readFilter: state)
            return FolderRequest(current: "last", filter: filter, navigation: navigation,
                                 stars: [.feed("b"): 1], online: true)?.candidates.map(\.id) ?? []
        }
        XCTAssertEqual(candidates(.category("a"), .all), ["b", "c"])
        XCTAssertEqual(candidates(.category("a"), .unread), ["c"])
        XCTAssertEqual(candidates(.feed("a"), .starred), ["b"])
        XCTAssertEqual(candidates(.feed("c"), .all), [])
        XCTAssertEqual(candidates(.label(1), .unread), ["a", "c"])
        XCTAssertEqual(candidates(.view("saved"), .all), ["a", "b", "c"])
        XCTAssertEqual(candidates(.category("c"), .all), [])
        XCTAssertEqual(candidates(.all, .unread), [])
        XCTAssertEqual(candidates(.category("a"), .all, query: "coast"), [])
    }

    func testRelativeReadUsesStreamOrderAndTheDisplayedSearchSnapshot() throws {
        let page: EntryPage = try fixture("entries")
        var rows = page.items
        let id = rows[0].id
        let filter = StoryFilter(stream: .category("design"), query: "", readFilter: .unread)
        let request = try PaperAPI.RelativeRead(filter: filter, order: page.order, entries: rows, anchorId: id,
                                                direction: .below)
        XCTAssertEqual(request.stream, ["kind": "category", "id": "design"])
        XCTAssertTrue(request.unreadOnly)
        XCTAssertEqual(request.order, "newest")
        XCTAssertNil(request.snapshot)
        XCTAssertNil(request.displayedIds)

        let search = StoryFilter(stream: .feed("feed"), query: "tides")
        func above(_ entries: [Entry]) throws -> PaperAPI.RelativeRead {
            try PaperAPI.RelativeRead(filter: search, order: "oldest", entries: entries, anchorId: id, direction: .above)
        }
        XCTAssertThrowsError(try above(rows))
        rows[0].searchSnapshot = "page"
        let results = try above(rows)
        XCTAssertEqual(results.query, "tides")
        XCTAssertEqual(results.snapshot, "page")
        XCTAssertEqual(results.displayedIds, rows.map(\.id))
        XCTAssertFalse(results.unreadOnly)
        XCTAssertThrowsError(try above([rows[1]]))
        XCTAssertThrowsError(try above(Array(repeating: rows[0], count: 4097)))
        let data = Data(#"{"count":1,"undoToken":"undo","ids":["story"]}"#.utf8)
        let receipt = try JSONDecoder().decode(PaperAPI.ReadReceipt.self, from: data)
        XCTAssertEqual(receipt.ids, ["story"])
        XCTAssertEqual(receipt.undoToken, "undo")
    }

    func testDecodeSlimEntries() throws {
        let page: EntryPage = try fixture("entries")
        let entry = try XCTUnwrap(page.items.first)
        XCTAssertEqual(page.continuation, "newest|fixture-cursor")
        XCTAssertEqual(entry.headline, "A map of the harbor")
        XCTAssertEqual(entry.feedTitle, "Field Notes")
        XCTAssertEqual(entry.readingMinutes, 8)
        XCTAssertEqual(entry.originalURL?.absoluteString, "https://notes.example.org/harbor")
        var invalid = entry
        invalid.url = "javascript:alert(1)"
        XCTAssertNil(invalid.originalURL)
        XCTAssertEqual(entry.date.timeIntervalSince1970, 1_789_041_600)
        XCTAssertFalse(entry.read)
        XCTAssertTrue(entry.starred)
    }

    func testPendingReadingPositionsKeepTheLastTwoHundredDistinctArticles() throws {
        var positions = ReadingPositions()
        for index in 0..<200 { positions.save(0.1, for: String(index)) }
        positions.save(0.9, for: "0")
        positions = try JSONDecoder().decode(ReadingPositions.self, from: JSONEncoder().encode(positions))
        positions.save(0.5, for: "new")
        XCTAssertEqual(positions.pending.count, 200)
        XCTAssertNil(positions.pending["1"])
        XCTAssertEqual(positions.pending["0"]?.position, 0.9)
        XCTAssertEqual(positions.pending["new"]?.position, 0.5)
    }

    func testOpeningAnOlderArticleKeepsItsProgressRevision() throws {
        let page: EntryPage = try fixture("entries")
        var story = try XCTUnwrap(page.items.first)
        story.readingPosition = 0.6
        story.lastReadAt = "2026-01-01"
        var positions = ReadingPositions()
        positions.merge((0..<200).map {
            ReadingPosition(entryId: String($0), position: 0.1, updatedAt: "2026-02-01")
        })
        XCTAssertEqual(positions.open(story, article: story), 0.6)
        XCTAssertEqual(positions.base(for: story.id), story.lastReadAt)
    }

    func testReadingEditsUseLastServerDateAndHandleRacingScroll() throws {
        let page: EntryPage = try fixture("entries")
        let story = try XCTUnwrap(page.items.first)
        var positions = ReadingPositions()
        positions.save(0.25, for: story.id)
        let first = try XCTUnwrap(positions.pending[story.id])
        let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(first)) as? [String: Any]
        XCTAssertTrue(json?["base"] is NSNull)
        positions.save(0.4, for: story.id)
        positions.reconcile(.init(id: story.id, status: .saved, position: 0.25, updatedAt: "2026-01-02"), sent: first)
        let second = try XCTUnwrap(positions.pending[story.id])
        XCTAssertEqual(second.base, "2026-01-02")
        XCTAssertEqual(positions.open(story, article: story), 0.4)
        positions.reconcile(.init(id: story.id, status: .conflict, position: 0.8, updatedAt: "2026-01-03"), sent: second)
        XCTAssertNil(positions.pending[story.id])
        XCTAssertEqual(positions.open(story, article: story), 0.8)
        XCTAssertEqual(positions.open(page.items[1], article: page.items[1]), 0)
    }

    @MainActor
    func testPullAdvancesOnceOnReleaseEvenIfWebKitAlreadyBouncedBack() {
        var pull = ReaderPullGesture()
        XCTAssertFalse(pull.update(.began, allowed: true, overscroll: -100))
        XCTAssertFalse(pull.update(.changed, allowed: true, overscroll: 83))
        XCTAssertEqual(pull.phase, .ready)
        XCTAssertTrue(pull.update(.ended, allowed: true, overscroll: 0))
        XCTAssertEqual(pull.phase, .idle)
        XCTAssertFalse(pull.update(.ended, allowed: true, overscroll: 83))

        // A fast pull may cross the threshold on the release sample.
        XCTAssertFalse(pull.update(.began, allowed: true, overscroll: 0))
        XCTAssertTrue(pull.update(.ended, allowed: true, overscroll: 64))
    }

    @MainActor
    func testPullCanBeWithdrawnCancelledOrInterruptedBySelection() {
        var pull = ReaderPullGesture()
        XCTAssertFalse(pull.update(.began, allowed: true, overscroll: 80))
        XCTAssertFalse(pull.update(.changed, allowed: true, overscroll: 25))
        XCTAssertFalse(pull.update(.ended, allowed: true, overscroll: 20))
        XCTAssertFalse(pull.update(.began, allowed: true, overscroll: 80))
        XCTAssertFalse(pull.update(.cancelled, allowed: true, overscroll: 80))
        XCTAssertFalse(pull.update(.began, allowed: true, overscroll: 0))
        XCTAssertFalse(pull.update(.changed, allowed: false, overscroll: 80))
        XCTAssertFalse(pull.update(.ended, allowed: true, overscroll: 80))
        XCTAssertFalse(pull.update(.began, allowed: false, overscroll: 0))
        XCTAssertFalse(pull.update(.ended, allowed: true, overscroll: 80))
    }

    @MainActor
    func testLevelsAndEndOfArticle() throws {
        XCTAssertEqual(ReaderLevel.article.visible(hasSelection: false), .doubleColumn)
        XCTAssertEqual(ReaderLevel.article.visible(hasSelection: true), .detailOnly)
        XCTAssertEqual(ReaderLevel(visibility: .all), .sidebar)
        XCTAssertNil(ReaderLevel.sidebar.remembered(portrait: true))
        XCTAssertEqual(ReaderLevel.sidebar.remembered(portrait: false), .sidebar)
        XCTAssertEqual(ReaderLevel.list.remembered(portrait: true), .list)
        XCTAssertEqual(ReaderPull(overscroll: -100), .idle)
        XCTAssertEqual(ReaderPull(overscroll: 40), .pulling)
        XCTAssertEqual(ReaderPull(overscroll: 64), .ready)
        struct Item: Decodable { let entry: Article }
        let item: Item = try fixture("article-harbor")
        let style = ReaderTemplate.Style(theme: .black, fontSize: 19, font: .literata, lineSpacing: 17, column: .large)
        let html = ReaderTemplate.render(item.entry, style: style, position: 0.25, next: "<River> & sea")
        XCTAssertTrue(html.contains(#"<footer><button type="button"><span>Up next</span>"#))
        XCTAssertTrue(html.contains("<strong>&lt;River&gt; &amp; sea</strong></button></footer>"))
        XCTAssertTrue(ReaderTemplate.render(item.entry, style: style).contains("<footer hidden>"))
        XCTAssertTrue(html.contains(#"data-position="0.25""#))
        let folder = ReaderTemplate.render(item.entry, style: style, next: "Delta", nextLabel: "Next folder · Arts & Tech")
        XCTAssertTrue(folder.contains("<span>Next folder · Arts &amp; Tech</span>"))
    }

    @MainActor
    func testReaderEscapesMetadataAndKeepsArticleMarkup() throws {
        let data = Data("""
        {
          "id": "test", "feedId": "test", "feedTitle": "A < B",
          "feedUrl": "https://example.org/feed",
          "title": "A & B < C", "excerpt": "",
          "author": "Alex's & Jo", "url": "https://example.org/?a=1&b=2",
          "timestamp": 1789041600000, "read": false, "starred": false,
          "readingMinutes": 8, "contentHtml": "<p>Synthetic article</p>",
          "labels": [{"title": "<Charts>"}]
        }
        """.utf8)
        let article = try JSONDecoder().decode(Article.self, from: data)
        let html = ReaderTemplate.render(article, theme: .light)

        XCTAssertTrue(html.contains("<h1>A &amp; B &lt; C</h1>"))
        XCTAssertTrue(html.contains(#"role="button" aria-label="Open original article" href="https://example.org/?a=1&amp;b=2""#))
        XCTAssertTrue(html.contains("A &lt; B"))
        XCTAssertTrue(html.contains("Alex&#39;s &amp; Jo"))
        XCTAssertTrue(html.contains("?a=1&amp;b=2"))
        XCTAssertTrue(html.contains("<li>&lt;Charts&gt;</li>"))
        XCTAssertTrue(html.contains("<article data-passage-body=\"feed\"><p>Synthetic article</p></article>"))
    }

    @MainActor
    func testReaderTemplateReplacesFramesWithSafeLinksInsideTheColumn() throws {
        struct Item: Decodable { let entry: Article }
        let item: Item = try fixture("article-harbor")
        let markup = """
        <p>Before</p><iframe width="1280" src="https://www.youtube-nocookie.com/embed/a_1-x?rel=0"></iframe>
        <iframe src='//youtube.com/embed/second'></iframe>
        <iframe src="/charts?a=1&amp;b=2" width="1000">Fallback</iframe>
        <iframe src="javascript:alert(1)"></iframe><iframe src="https://user@example.com/"></iframe>
        <p>After</p>
        """
        let article = Article(summary: item.entry.summary, author: "", url: "https://notes.example.org/story",
                              contentHtml: markup, fullText: false, labels: [])
        let html = ReaderTemplate.render(article, theme: .black)
        XCTAssertFalse(html.contains("<iframe"))
        XCTAssertFalse(html.contains("Fallback"))
        XCTAssertFalse(html.contains("javascript:"))
        XCTAssertFalse(html.contains("user@example"))
        XCTAssertTrue(html.contains(#"href="https://www.youtube.com/watch?v=a_1-x" aria-label="Open video, youtube.com""#))
        XCTAssertTrue(html.contains(#"href="https://www.youtube.com/watch?v=second""#))
        XCTAssertTrue(html.contains(#"href="https://notes.example.org/charts?a=1&amp;b=2" aria-label="Open embed, notes.example.org""#))
        XCTAssertTrue(html.contains("embed, object { max-width: 100%"))
        XCTAssertTrue(html.contains("default-src 'none'; script-src 'none'"))
        XCTAssertFalse(html.contains("frame-src"))
        XCTAssertTrue(ReaderTemplate.body(article).hasSuffix("<p>After</p>"))
    }

    @MainActor
    func testReaderLeadUsesEscapedHTTPSAndStaysOffline() throws {
        struct Item: Decodable { var entry: Article }
        var item: Item = try fixture("article-harbor")
        item.entry.summary.thumbnailUrl = "/map.png?scale=2&color=red"
        let style = ReaderTemplate.Style(theme: .light, fontSize: 19, font: .literata, lineSpacing: 17, column: .large)
        let html = ReaderTemplate.render(item.entry, style: style)
        XCTAssertTrue(html.contains(#"data-src="https://notes.example.org/map.png?scale=2&amp;color=red""#))
        XCTAssertTrue(html.contains(#"<li hidden><button type="button" data-highlights>"#))
        XCTAssertFalse(html.contains("Summarize"))
        let offline = ReaderTemplate.render(item.entry, style: style, offline: true)
        XCTAssertFalse(offline.contains("data-src="))
        XCTAssertTrue(offline.contains("img-src 'none'"))
        for invalid in ["", "http://example.org/a", "https://user@example.org/a", "javascript:alert(1)", "data:image/png,"] {
            item.entry.summary.thumbnailUrl = invalid
            XCTAssertNil(item.entry.summary.imageURL)
        }
    }

    @MainActor
    func testSelectedLabelContrast() {
        func luminance(_ color: Color) -> CGFloat {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, alpha: CGFloat = 0
            XCTAssertTrue(UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &alpha))
            func linear(_ channel: CGFloat) -> CGFloat {
                channel <= 0.04045 ? channel / 12.92 : pow((channel + 0.055) / 1.055, 2.4)
            }
            return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
        }

        for theme in [PaperTheme.light, .dark, .black] {
            let text = luminance(theme.signal)
            let background = luminance(theme.selected)
            let ratio = (max(text, background) + 0.05) / (min(text, background) + 0.05)
            XCTAssertGreaterThanOrEqual(ratio, 4.5)
        }
    }

    @MainActor
    func testReaderContentPolicyAndThemeVariables() throws {
        struct Item: Decodable { let entry: Article }
        let article: Item = try fixture("article-harbor")
        for (theme, paper, ink, fill, highlightInk) in [
            (PaperTheme.light, "#fffaf5", "#2d2d2d", "#edd182", "#232019"),
            (.dark, "#202020", "#f0f0eb", "#4a3717", "#f5ebd1"),
            (.black, "#000000", "#f0f0eb", "#5c4116", "#fff3d6")
        ] {
            let html = ReaderTemplate.render(article.entry, theme: theme)
            XCTAssertTrue(html.contains("http-equiv=\"Content-Security-Policy\""))
            XCTAssertTrue(html.contains("default-src 'none'; script-src 'none'"))
            XCTAssertTrue(html.contains("style-src 'nonce-"))
            XCTAssertTrue(html.contains("<style nonce=\""))
            XCTAssertTrue(html.contains("img-src https:; media-src https:; font-src paper-reader:"))
            XCTAssertTrue(html.contains("form-action 'none'"))
            XCTAssertTrue(html.contains("--paper: \(paper);"))
            XCTAssertTrue(html.contains("--ink: \(ink);"))
            XCTAssertTrue(html.contains("--accent: #fe852e;"))
            XCTAssertTrue(html.contains("--accent-ink: #2d2d2d;"))
            XCTAssertTrue(html.contains("--signal: \(theme.isDark ? "#fe852e" : "#9e4709");"))
            XCTAssertTrue(html.contains("--highlight-fill: \(fill);"))
            XCTAssertTrue(html.contains("--highlight-ink: \(highlightInk);"))
            if paper == "#000000" {
                XCTAssertTrue(html.contains("--highlight-rule: #b88435;"))
                XCTAssertTrue(html.contains("--highlight-decoration: underline 1.5px solid var(--highlight-rule);"))
                XCTAssertTrue(html.contains("--note-marker: var(--highlight-rule);"))
            } else {
                XCTAssertTrue(html.contains("--highlight-decoration: none;"))
            }
        }
    }

    func testColumnWidthsInSplitAndFocus() {
        for pane in [320, 388, 540, 744, 777, 1133, 1366] {
            let widths = ReaderColumn.allCases.map { min($0.pixels, (pane - 40) * $0.percent / 100) }
            XCTAssertGreaterThanOrEqual(widths[0], min(600, (pane - 40) * 3 / 4))
            for (left, right) in zip(widths, widths.dropFirst()) {
                XCTAssertGreaterThanOrEqual(right - left, 20, "Pane width \(pane)")
            }
            XCTAssertLessThanOrEqual(widths[3], pane - 40)
        }
    }

    @MainActor
    func testReaderTypographyScalesAndUsesSharedPreferences() throws {
        struct Item: Decodable { let entry: Article }
        let article: Item = try fixture("article-harbor")
        let standard = ReaderTemplate.fontSize(for: 19, typeSize: .large)
        let larger = ReaderTemplate.fontSize(for: 19, typeSize: .accessibility2)
        XCTAssertEqual(standard, 19, accuracy: 0.01)
        XCTAssertGreaterThan(larger, standard)
        XCTAssertEqual(ReaderColumn.allCases.map(\.pixels), [600, 680, 760, 880])

        let html = ReaderTemplate.render(article.entry, theme: .black, fontSize: larger, font: .alegreya,
                                         lineSpacing: 19, column: .extraLarge)
        XCTAssertTrue(html.contains("--reader-size: \(larger + 1)px;"))
        XCTAssertTrue(html.contains("--reader-font: 'Alegreya Variable', Georgia, serif;"))
        XCTAssertTrue(html.contains("--reader-line: 1.9;"))
        XCTAssertTrue(html.contains("--reader-numerals: lining-nums;"))
        XCTAssertTrue(html.contains("--reader-width: 880px;"))
        XCTAssertTrue(html.contains("--reader-gutters: 40px;"))
        XCTAssertTrue(html.contains("font-synthesis: none;"))
        XCTAssertTrue(html.contains("header h1 { font-size: clamp(1.47rem"))
        XCTAssertTrue(html.contains("article :is(h1, h2) { font-size: 1.25em; }"))
        XCTAssertTrue(html.contains("article h3 { font-size: 1.1em; }"))
        XCTAssertTrue(html.contains("article :is(h4, h5, h6) { font-size: 1em; }"))
    }

    @MainActor
    func testReaderAppearanceSetsRootAndMainVariablesAndRestoresTheVisibleParagraph() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ReaderAppearance", withExtension: "js"))
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        let scrollY = 250;
        const innerHeight = 600;
        const root = new Map();
        const main = new Map();
        const paragraph = {
            getBoundingClientRect() {
                const top = (main.has("--reader-line") ? 300 : 230) - scrollY;
                return { top, bottom: top + 120, height: 120 };
            }
        };
        const window = { webkit: { messageHandlers: { readerHighlights: { postMessage() {} } } } };
        const handlers = {};
        function addEventListener(name, callback) { handlers[name] = callback; }
        function requestAnimationFrame(callback) { callback(); }
        let resize;
        class ResizeObserver {
            constructor(callback) { resize = callback; }
            observe() {}
            disconnect() {}
        }
        function scrollTo({ top }) { scrollY = top; }
        const document = {
            documentElement: { style: root, scrollHeight: 1600 },
            querySelector() { return { dataset: { position: "0.25" }, style: main, querySelectorAll: () => [paragraph] }; },
            fonts: { ready: Promise.resolve() }
        };
        root.setProperty = root.set.bind(root);
        main.setProperty = main.set.bind(main);
        function scrollBy({ top }) { scrollY += top; }
        """)
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(context.evaluateScript("scrollY")?.toDouble(), 250)
        XCTAssertEqual(context.evaluateScript("document.documentElement.scrollHeight = 2600; resize(); scrollY")?.toDouble(), 500)
        XCTAssertEqual(context.evaluateScript("handlers.pointerdown(); scrollY = 250; resize(); scrollY")?.toDouble(), 250)
        let style = ReaderTemplate.Style(theme: .black, fontSize: 20, font: .newsreader, lineSpacing: 18, column: .small)
        context.objectForKeyedSubscript("paperAppearance")?.invokeMethod("apply", withArguments: [style.root, style.main])
        let applied = context.evaluateScript("""
        root.get("--paper") === "#000000" && root.get("--reader-size") === "21.0px" &&
        main.get("--reader-line") === "1.8" && main.get("--reader-width") === "600px" &&
        main.get("--reader-font").includes("Newsreader") && paragraph.getBoundingClientRect().top === -20;
        """)
        XCTAssertNil(context.exception?.toString())
        XCTAssertEqual(applied?.toBool(), true)
    }

    @MainActor
    func testSwitchingReaderBodiesKeepsTheVisibleParagraphOrTheTop() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ReaderAppearance", withExtension: "js"))
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        let scrollY = 0;
        const innerHeight = 600;
        const messages = [];
        const window = { webkit: { messageHandlers: { readerHighlights: { postMessage(m) { messages.push(m); } } } } };
        let tap;
        const next = {
            parentElement: { hidden: false },
            querySelector: () => ({ textContent: "Tides" }),
            addEventListener(name, callback) { tap = callback; }
        };
        function addEventListener() {}
        function requestAnimationFrame(callback) { callback(); }
        class ResizeObserver { observe() {} disconnect() {} }
        function scrollTo({ top }) { scrollY = top; }
        function scrollBy({ top }) { scrollY += top; }
        function getSelection() { return null; }
        class URL { constructor(pathname) { this.host = "notes.example.org"; this.pathname = pathname; } }
        const lead = { dataset: { src: "/chart.png" }, tagName: "IMG", hasAttribute() { return !!this.src; },
                       addEventListener() {} };
        const body = {
            dataset: { passageBody: "feed" },
            querySelectorAll() {
                if (this.innerHTML === "full article") return [];
                return [{ getAttribute(name) { return name === "src" ? "/chart-640x480.png" : ""; } }];
            }
        };
        const metadata = {};
        const main = {
            dataset: {},
            querySelector(selector) {
                if (selector.includes(".lead")) return lead;
                if (selector.includes("footer")) return next;
                return selector.includes("article") ? body : metadata;
            },
            querySelectorAll() {
                const y = body.dataset.passageBody === "feed" ? 150 : 350;
                return [{ textContent: "At the pier", getBoundingClientRect() {
                    return { top: y - scrollY, bottom: y + 100 - scrollY, height: 100 };
                } }];
            }
        };
        const document = { documentElement: { scrollHeight: 1600 }, fonts: { ready: Promise.resolve() },
                           querySelector() { return main; } };
        """)
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        XCTAssertEqual(context.evaluateScript("lead.hidden && !lead.src")?.toBool(), true)
        XCTAssertEqual(context.evaluateScript("tap({ isTrusted: false }); messages.some(m => m.kind === 'advance')")?.toBool(), false)
        XCTAssertEqual(context.evaluateScript("tap({ isTrusted: true }); messages.at(-1).title")?.toString(), "Tides")
        context.evaluateScript("paperAppearance.replaceBody('full article', 'full', 'author')")
        XCTAssertEqual(context.evaluateScript("!lead.hidden && lead.src === '/chart.png'")?.toBool(), true)
        XCTAssertEqual(context.evaluateScript("scrollY")?.toDouble(), 0)
        XCTAssertEqual(context.evaluateScript("body.dataset.passageBody")?.toString(), "full")
        context.evaluateScript("scrollY = 370; paperAppearance.replaceBody('feed version', 'feed', 'feed author')")
        XCTAssertEqual(context.evaluateScript("lead.hidden")?.toBool(), true)
        XCTAssertEqual(context.evaluateScript("scrollY")?.toDouble(), 170)
        XCTAssertEqual(context.evaluateScript("messages.filter(m => m.kind === 'progress').at(-1).value")?.toDouble(), 0.17)
        XCTAssertFalse(context.evaluateScript("messages.some(m => m.kind === 'position')")?.toBool() == true)
        XCTAssertEqual(context.evaluateScript("body.dataset.passageBody")?.toString(), "feed")
        XCTAssertNil(context.exception?.toString())
    }

    @MainActor
    func testReaderAppearanceThrottlesScrollAndFlushesOnScrollEnd() throws {
        let url = try XCTUnwrap(Bundle.main.url(forResource: "ReaderAppearance", withExtension: "js"))
        let context = try XCTUnwrap(JSContext())
        context.evaluateScript("""
        let scrollY = 0;
        const innerHeight = 600;
        let observed = 0;
        const posted = [];
        let cleared = 0;
        let nextTimer = 1;
        const window = { webkit: { messageHandlers: { readerHighlights: { postMessage(value) { posted.push(value); } } } } };
        const handlers = {};
        function addEventListener(name, callback) { handlers[name] = callback; }
        function setTimeout() { return nextTimer++; }
        function clearTimeout() { cleared += 1; }
        function requestAnimationFrame(callback) { callback(); }
        class ResizeObserver { observe() { observed += 1; } disconnect() {} }
        function scrollTo({ top }) { scrollY = top; }
        const document = {
            documentElement: { scrollHeight: 1600 },
            querySelector() {
                return {
                    dataset: { position: "0" },
                    querySelector: selector => selector.includes("footer") ? { addEventListener() {} } : null,
                    querySelectorAll: () => []
                };
            },
            fonts: { ready: Promise.resolve() }
        };
        """)
        context.evaluateScript(try String(contentsOf: url, encoding: .utf8))
        // One layout observer for progress and no restoration observer at the top.
        XCTAssertEqual(context.evaluateScript("observed")?.toInt32(), 1)
        let throttled = context.evaluateScript("""
        posted.length = 0;
        for (let i = 1; i <= 10; i++) { scrollY = i * 50; handlers.scroll(); }
        const before = posted.filter(m => m.kind === "position");
        handlers.scrollend();
        const after = posted.filter(m => m.kind === "position");
        before.length === 1 && before[0].value === 0.05 && after.length === 2 && after[1].value === 0.5 &&
            cleared === 1 && !posted.some(m => m.kind === "progress");
        """)
        XCTAssertNil(context.exception?.toString())
        XCTAssertEqual(throttled?.toBool(), true)
    }

    @MainActor
    func testFullTextLearningAndAutomaticAttempts() throws {
        var learning = FullTextLearning()
        for id in ["one", "one", "two"] { learning.record(feedID: "news", articleID: id) }
        XCTAssertFalse(learning.learned("news"))
        learning.record(feedID: "news", articleID: "three")
        let restored = try JSONDecoder().decode(FullTextLearning.self, from: JSONEncoder().encode(learning))
        XCTAssertTrue(restored.learned("news"))
        XCTAssertFalse(restored.learned("another"))
        XCTAssertTrue(FullTextMode.always.shouldFetch(learned: false))
        XCTAssertFalse(FullTextMode.never.shouldFetch(learned: true))
        XCTAssertTrue(FullTextMode.auto.shouldFetch(learned: true))
        XCTAssertFalse(FullTextMode.auto.shouldFetch(learned: false))
        let settings = ReadingSettings()
        XCTAssertTrue(settings.beginAutomaticFullText(for: "story"))
        XCTAssertFalse(settings.beginAutomaticFullText(for: "story"))
        XCTAssertTrue(settings.beginAutomaticFullText(for: "other"))
        for index in 0..<200 {
            XCTAssertTrue(settings.beginAutomaticFullText(for: "bounded-\(index)"))
        }
        XCTAssertFalse(settings.beginAutomaticFullText(for: "bounded-199"))
        XCTAssertTrue(settings.beginAutomaticFullText(for: "story"))
    }

    func testFullTextModeUsesTheFeedPreferenceAndToken() throws {
        let data = Data("""
        {"revision":2,"generation":0,"values":{
          "fullText:local:feed:7":{"value":"always","revision":1,"token":"one"},
          "fullText:news":{"value":"never","revision":2,"token":"two"}
        }}
        """.utf8)
        let prefs = try JSONDecoder().decode(ReadingPreferences.self, from: data)
        let key = ReadingPreferences.Key.fullText("local:feed:7")
        XCTAssertEqual(key.rawValue, "fullText:local:feed:7")
        XCTAssertEqual(prefs.setting(key)?.token, "one")
        XCTAssertEqual(prefs.value(key), "always")
        XCTAssertEqual(prefs.value(.fullText("news")), "never")
        XCTAssertEqual(prefs.value(.fullText("another")), "auto")
    }

    @MainActor
    func testFullTextKeepsFeedMetadataAndChangesPassageSource() throws {
        struct Item: Decodable { let entry: Article }
        let item: Item = try fixture("article-harbor")
        let feed = item.entry
        XCTAssertTrue(feed.supportsFullText)
        let extracted = FullArticle(contentHtml: "<p>Extracted</p>", byline: "Author", excerpt: "New", readingMinutes: 12)
        let full = feed.replacingContent(with: extracted)
        XCTAssertEqual(full.summary.readingMinutes, 12)
        XCTAssertEqual(full.author, feed.author)
        XCTAssertEqual(ReaderTemplate.passageSource(full), "full")
        XCTAssertEqual(ReaderTemplate.passageSource(feed), "feed")
        XCTAssertEqual(full.replacingContent(with: extracted).feedVersion?.content, feed.content)
        var video = feed
        video.summary.kind = "video"
        XCTAssertFalse(video.supportsFullText)
    }

    func testReadingPreferenceMappingAndWrite() throws {
        let data = Data("""
        {"storeId":"0123456789abcdef0123456789abcdef","revision":5,"generation":2,"values":{
          "spacing":{"value":"spacious","revision":1,"token":"old-spacing"},
          "width":{"value":"narrow","revision":2,"token":"old-width"},
          "columnWidth":{"value":"small","revision":2,"token":"old-width"},
          "font":{"value":"source","revision":5,"token":"old-font"}
        }}
        """.utf8)
        let preferences = try JSONDecoder().decode(ReadingPreferences.self, from: data)
        XCTAssertEqual(preferences.value(.lineHeight), "1.9")
        XCTAssertEqual(preferences.value(.columnWidth), "small")
        XCTAssertEqual(preferences.value(.font), "source")
        XCTAssertEqual(ReadingPreferences().value(.lineHeight), "1.7")
        XCTAssertEqual(ReadingPreferences().value(.columnWidth), "large")
        XCTAssertEqual(ReadingPreferences().value(.font), "literata")
        XCTAssertEqual(ReadingPreferences.lineHeightValue(20), "2.0")

        let token = try XCTUnwrap(preferences.setting(.lineHeight)?.token)
        let edit = ReadingPreferenceWrite(snapshot: preferences, device: "device", writer: "writer",
                                          sequence: 3, base: ["lineHeight": token], values: ["lineHeight": "2.0"])
        let body = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(edit)) as? [String: Any])
        XCTAssertEqual(body["storeId"] as? String, preferences.storeId)
        XCTAssertEqual(body["knownRevision"] as? Int, 5)
        XCTAssertEqual(body["generation"] as? Int, 2)
        XCTAssertEqual(body["sequence"] as? Int, 3)
        XCTAssertEqual(body["action"] as? String, "edit")
        XCTAssertEqual(body["base"] as? [String: String], ["lineHeight": "old-spacing"])
        XCTAssertEqual(body["values"] as? [String: String], ["lineHeight": "2.0"])
    }

    @MainActor
    func testReaderFontFacesAndBundleResources() {
        let css = ReaderTemplate.fontFaces
        for font in ReaderFont.allCases {
            let family = String(font.cssFamily.split(separator: ",")[0])
            let faces = css.components(separatedBy: "@font-face").filter { $0.contains("font-family: \(family);") }
            XCTAssertTrue(faces.contains { $0.contains("font-style: normal") }, font.title)
            XCTAssertTrue(faces.contains { $0.contains("font-style: italic") }, font.title)
            XCTAssertNotNil(UIFont(name: font.previewPostScriptName, size: 17), font.title)
        }
        XCTAssertFalse(ReaderTemplate.fontFiles.isEmpty)
        for file in ReaderTemplate.fontFiles {
            XCTAssertNotNil(Bundle.main.url(forResource: file, withExtension: nil), file)
        }
        XCTAssertFalse(css.contains("cyrillic"))
        XCTAssertTrue(css.contains("InterVariable-Italic-latin-ext.woff2"))
        XCTAssertTrue(css.contains("literata-latin-ext-wght-italic.woff2"))
    }

    @MainActor
    func testStoryListModelIndexTracksSelectionAndNeighbors() {
        let first = Entry(id: "e1", feedId: "f1", feedTitle: "Notes", feedUrl: "", title: "First",
                          displayTitle: nil, excerpt: "", timestamp: 30, read: false, starred: false,
                          readingMinutes: 2, linkNumber: 3, stateRevision: 1, modifiedAtMs: 30)
        let model = StoryListModel(article: first)
        XCTAssertEqual(model.selected?.id, "e1")
        XCTAssertFalse(model.hasPrevious)
        XCTAssertFalse(model.hasNext)
        XCTAssertNil(model.neighbor(-1))
        XCTAssertNil(model.neighbor(1))

        model.applyRead(true, to: ["e1"])
        XCTAssertEqual(model.selected?.read, true)
        let firstDates = model.rowDates(for: first)
        XCTAssertFalse(firstDates.details.isEmpty)
        XCTAssertEqual(model.rowDates(for: first), firstDates)
    }

    #if DEBUG
    @MainActor
    func testMainActorHeartbeatRecordsSamplesAndStallPhase() async throws {
        MainActorHeartbeat.shared.start(interval: .milliseconds(25))
        defer { MainActorHeartbeat.shared.stop() }

        // CI simulators can delay the first timer tick; wait for a sample instead of a fixed time.
        var baseline = MainActorHeartbeat.shared.snapshot()
        let deadline = ContinuousClock.now + .seconds(3)
        while baseline.samples < 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
            baseline = MainActorHeartbeat.shared.snapshot()
        }
        XCTAssertGreaterThanOrEqual(baseline.samples, 1)

        MainActorHeartbeat.shared.reset()
        PerformanceTrace.measure("test.stallStart") {
            Thread.sleep(forTimeInterval: 0.08)
        }
        PerformanceTrace.measure("test.stallFollowup") {
            Thread.sleep(forTimeInterval: 0.04)
        }
        let after = try await Self.heartbeatSample()
        XCTAssertGreaterThanOrEqual(after.samples, 1)
        XCTAssertGreaterThanOrEqual(after.maxMs, 40)
        XCTAssertEqual(after.phase, "test.stallStart")
        XCTAssertGreaterThanOrEqual(after.selfMaxMs, 70)
        XCTAssertEqual(after.selfPhase, "test.stallStart")

        MainActorHeartbeat.shared.reset()
        PerformanceTrace.mark("test.beforeIdleStall")
        // Block the main actor synchronously; `Thread.sleep` is unavailable directly in async contexts.
        Self.blockCurrentThread(for: 0.08)
        let idleStall = try await Self.heartbeatSample()
        XCTAssertGreaterThanOrEqual(idleStall.samples, 1)
        // A sample already in flight when mark runs records the mark as active.
        XCTAssertTrue(["test.beforeIdleStall", "idle(test.beforeIdleStall)"].contains(idleStall.phase),
                      "Unexpected stall phase: \(idleStall.phase)")
    }
    #endif

    #if DEBUG
    @MainActor
    private static func heartbeatSample() async throws -> MainActorHeartbeat.Snapshot {
        var snapshot = MainActorHeartbeat.shared.snapshot()
        let deadline = ContinuousClock.now + .seconds(3)
        while snapshot.samples < 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
            snapshot = MainActorHeartbeat.shared.snapshot()
        }
        return snapshot
    }
    #endif

    private static func blockCurrentThread(for seconds: TimeInterval) {
        Thread.sleep(forTimeInterval: seconds)
    }

    private func fixture<T: Decodable>(_ name: String) throws -> T {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        return try JSONDecoder().decode(T.self, from: Data(contentsOf: url))
    }

    private func status(version: Int = 1, enabled: Bool, bearer: Bool? = true, pkce: Bool? = true) -> ServerStatus {
        ServerStatus(apiVersion: version, auth: .init(enabled: enabled, bearerTokens: bearer, pkceDeviceFlow: pkce))
    }
}
