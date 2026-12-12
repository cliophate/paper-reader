import UIKit
import XCTest

final class LibraryLayoutTests: XCTestCase {
    @MainActor
    func testBlackPortraitAndLightLandscapeLaunch() async throws {
        continueAfterFailure = false
        let entries = try fixture("entries")
        let icon = try XCTUnwrap(UIImage(systemName: "map.fill")?.withTintColor(.systemTeal, renderingMode: .alwaysOriginal).pngData())
        var fixtures = [
            "/feed-icons/" + String(repeating: "a", count: 64) + ".png": icon.base64EncodedString(),
            "/api/status": #"{"apiVersion":1,"auth":{"enabled":false,"bearerTokens":true,"pkceDeviceFlow":true}}"#,
            "/api/navigation": try fixture("navigation"),
            "/api/settings/reading": #"{"revision":1,"generation":0,"values":{"font":{"value":"literata","revision":1,"token":"00000000000000000000000000000001"}}}"#,
            "PATCH /api/settings/reading": #"{"revision":2,"generation":0,"values":{"font":{"value":"newsreader","revision":2,"token":"00000000000000000000000000000002"}},"appliedTokens":{"font":"00000000000000000000000000000002"}}"#,
            "PATCH /api/settings/reading:lineHeight": #"{"revision":3,"generation":0,"values":{"font":{"value":"newsreader","revision":2,"token":"00000000000000000000000000000002"},"lineHeight":{"value":"1.8","revision":3,"token":"00000000000000000000000000000003"}},"appliedTokens":{"lineHeight":"00000000000000000000000000000003"}}"#,
            "/api/annotations:synthetic-entry-12": try fixture("annotations-harbor"),
            "/api/annotations:synthetic-entry-11": #"{"items":[],"parents":{},"next":null}"#,
            "POST /api/annotations status": "503",
            "POST /api/annotations": #"{"error":"Fixture server unavailable."}"#,
            "POST /api/fulltext": #"{"contentHtml":"<p>New soundings at West Pier</p><p>The survey covers the inner harbor and both channels.</p>","readingMinutes":2,"byline":"Alex Example","excerpt":"New soundings at West Pier","cached":false}"#,
            "/api/entries": entries,
            "/api/entries:next": entries
                .replacingOccurrences(of: "newest|fixture-cursor", with: "")
                .replacingOccurrences(of: "synthetic-entry-12", with: "synthetic-entry-10")
                .replacingOccurrences(of: "synthetic-entry-11", with: "synthetic-entry-9")
                .replacingOccurrences(of: "A map of the harbor", with: "A new crossing for the south channel")
                .replacingOccurrences(of: "Tide tables for the harbor", with: "Soundings along the western shore"),
            "POST /api/streams/mark-relative-read": #"{"count":1,"ids":["synthetic-entry-13"],"undoToken":"relative"}"#,
            "POST /api/streams/mark-read": #"{"count":8,"undoToken":"stream"}"#,
            "POST /api/undo": #"{"ok":true,"count":1}"#,
            "/api/entries:bootstrap": entries.replacingOccurrences(of: "newest|fixture-cursor", with: ""),
            "/api/entries/item:synthetic-entry-12": try fixture("article-harbor"),
            "/api/entries/item:synthetic-entry-11": try fixture("article-tides"),
            "/api/sync/changes": try fixture("changes-offline"),
            "/api/sync/changes etag": #""offline-fixture""#,
            "POST /api/entries/offline-state": #"{"states":{"synthetic-entry-13":{"read":false,"starred":false,"stateRevision":1},"synthetic-entry-14":{"read":false,"starred":false,"stateRevision":1},"synthetic-entry-12":{"read":false,"starred":true,"stateRevision":1}}}"#,
            "POST /api/entries/state": #"{"ok":true,"revisions":{"synthetic-entry-12":2,"synthetic-entry-13":2,"synthetic-entry-14":2},"modifiedAtMs":102}"#,
        ]
        for (index, column) in ["small", "medium", "large", "extra-large"].enumerated() {
            let revision = index + 4
            let token = String(repeating: "0", count: 31) + String(revision)
            fixtures["PATCH /api/settings/reading:columnWidth:\(column)"] =
                #"{"revision":\#(revision),"generation":0,"values":{"columnWidth":{"value":"\#(column)","revision":\#(revision),"token":"\#(token)"}},"appliedTokens":{"columnWidth":"\#(token)"}}"#
        }
        let unread = entries.replacingOccurrences(of: "synthetic-entry-12", with: "synthetic-entry-14")
            .replacingOccurrences(of: "synthetic-entry-11", with: "synthetic-entry-13")
            .replacingOccurrences(of: "A map of the harbor", with: "Mapping the northern inlet")
            .replacingOccurrences(of: "Tide tables for the harbor", with: "Tides at the inlet")
            .replacingOccurrences(of: #""read": true"#, with: #""read": false"#)
            .replacingOccurrences(of: "newest|fixture-cursor", with: "")
        fixtures["/api/entries:unread"] = unread
        for (id, title) in [("14", "Mapping the northern inlet"), ("13", "Tides at the inlet")] {
            fixtures["/api/entries/item:synthetic-entry-\(id)"] = try fixture("article-tides")
                .replacingOccurrences(of: "synthetic-entry-11", with: "synthetic-entry-\(id)")
                .replacingOccurrences(of: "Tide tables for the harbor", with: title)
                .replacingOccurrences(of: #""read": true"#, with: #""read": false"#)
            fixtures["/api/annotations:synthetic-entry-\(id)"] = #"{"items":[],"parents":{},"next":null}"#
        }
        let fixtureJSON = String(decoding: try JSONEncoder().encode(fixtures), as: UTF8.self)
        let run = UUID().uuidString
        let app = XCUIApplication()
        app.launchEnvironment["PAPER_UI_FIXTURES"] = fixtureJSON
        app.launchEnvironment["PAPER_UI_FIXTURE_RUN"] = run
        app.launchArguments = ["-appearance", "Black", "--clear-test-session"]
        addTeardownBlock { () async throws in
            await MainActor.run {
                let cleanupApp = XCUIApplication()
                cleanupApp.terminate()
                XCUIDevice.shared.orientation = .portrait
                cleanupApp.launchEnvironment["PAPER_UI_FIXTURES"] = fixtureJSON
                cleanupApp.launchEnvironment["PAPER_UI_FIXTURE_RUN"] = run
                cleanupApp.launchArguments = ["--clear-test-session"]
                cleanupApp.launch()
                defer { cleanupApp.terminate() }
                XCTAssertTrue(cleanupApp.buttons["Connect"].waitForExistence(timeout: 10), "Expected test session to be cleared")
            }
        }

        XCUIDevice.shared.orientation = .portrait
        app.launch()
        let connect = app.buttons["Connect"]
        XCTAssertTrue(connect.waitForExistence(timeout: 10))
        let address = app.textFields["Server address"]
        address.tap()
        address.typeText("https://paper.example.org")
        connect.tap()

        let note = app.alerts["No login required"]
        let message = "This server has no login. Anyone who can reach it can read and change your library."
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        XCTAssertTrue(note.staticTexts[message].exists)
        note.buttons["OK"].tap()
        let all = app.segmentedControls["story-filter"].buttons["All"]
        XCTAssertTrue(all.waitForExistence(timeout: 15))
        all.tap()

        try await verifyColumns(in: app, width: 744, orientation: "Portrait", appearance: "Black")
        openSettings(in: app)
        XCTAssertTrue(app.staticTexts[message].exists)
        XCTAssertTrue(app.buttons["Disconnect"].exists)
        let downloaded = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND value == %@", "offline-download-count", "1"
        )).firstMatch
        XCTAssertTrue(downloaded.waitForExistence(timeout: 30), "Expected one downloaded article")
        app.buttons["Done"].tap()
        try await verifyReader(in: app, orientation: "Portrait", appearance: "Black")
        try await verifyLinkInsideHighlight(in: app)
        let queuedClientID = try await verifyAppearanceAndCreateHighlight(in: app)
        attachScreenshot(in: app, name: "iPad mini Portrait Black highlights")

        verifyOfflineRead(in: app)
        app.terminate()
        app.launchArguments = ["-appearance", "Light"]
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        try await verifyColumns(in: app, width: 1133, orientation: "Landscape", appearance: "Light")
        XCTAssertFalse(note.exists)
        openSettings(in: app)
        XCTAssertTrue(app.descendants(matching: .any)["offline-pending-count"].firstMatch.waitForNonExistence(timeout: 30))
        app.buttons["Done"].tap()
        XCTAssertTrue(harborStory(in: app, containing: ", Read,").exists)
        try await verifyReader(in: app, orientation: "Landscape", appearance: "Light")
        _ = try await waitForReader(in: app, size: "20px", font: "Literata Variable", highlights: 2)
        let replayed = app.staticTexts["reader-test-client-id"]
        XCTAssertTrue(replayed.waitForExistence(timeout: 15))
        XCTAssertEqual(replayed.label, queuedClientID, "Expected replay with the same clientId")
        try await verifyRemoveAndUndo(in: app)
        openAppearance(in: app)
        attachScreenshot(in: app, name: "iPad mini Landscape Light Appearance")
        closeAppearance(in: app)
        attachScreenshot(in: app, name: "iPad mini Landscape Light highlights")
        try await verifyWidths(in: app)
        try await verifyFullArticle(in: app)
        try await verifyContinueReading(in: app)
        verifyUnreadFilter(in: app)
        verifySearchTyping(in: app)
    }

    @MainActor
    private func verifyPresentations(in app: XCUIApplication, narrow: Bool, screenshot: String) {
        let button = app.buttons["reader-appearance"]
        let barY = button.frame.midY
        XCTAssertLessThan(barY, 100)
        let compact = app.webViews.firstMatch.frame.width < 410
        let actions = ["Previous article", "Next article", "Unstar", "Mark unread"] + (compact ? [] : ["reader-focus"])
        for name in actions {
            let action = app.buttons[name]
            XCTAssertTrue(action.exists, "Missing toolbar action: \(name)")
            XCTAssertEqual(action.frame.midY, barY, accuracy: 3, name)
        }
        let more = app.buttons["reader-more"]
        XCTAssertTrue(more.exists)
        XCTAssertEqual(app.buttons["reader-full-article"].exists, !narrow)
        if narrow { XCTAssertFalse(app.buttons["Share article"].exists) }
        for pass in 0..<2 {
            openAppearance(in: app)
            if pass == 0 { attachScreenshot(in: app, name: screenshot) }
            closeAppearance(in: app)
            if pass == 1 { break }
            if narrow {
                more.tap()
                XCTAssertTrue(app.descendants(matching: .any)["Open original in Safari"].firstMatch.waitForExistence(timeout: 10))
                XCTAssertTrue(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Full article")).firstMatch.exists)
            }
            let share = app.descendants(matching: .any)["Share article"].firstMatch
            XCTAssertTrue(share.wait(for: \.isHittable, toEqual: true, timeout: 10))
            share.tap()
            let copy = app.descendants(matching: .any).matching(NSPredicate(
                format: "label == %@ OR identifier == %@", "Copy", "com.apple.UIKit.activity.CopyToPasteboard"
            )).firstMatch
            // The share sheet can take well over 15 seconds to expose its actions on a cold simulator.
            XCTAssertTrue(copy.waitForExistence(timeout: 60), app.debugDescription)
            let close = app.buttons.matching(NSPredicate(format: "label == %@", "Close")).firstMatch
            if close.isHittable { close.tap() } else { copy.tap() }
            XCTAssertTrue(copy.waitForNonExistence(timeout: 15))
        }
    }

    @MainActor
    private func verifyWidths(in app: XCUIApplication) async throws {
        let appearance = app.buttons["reader-appearance"]
        let diagnostic = app.staticTexts["reader-test-state"]
        var previous = 0.0
        for (title, percent) in [("Small", "76"), ("Medium", "84"), ("Large", "92"), ("Extra large", "100")] {
            appearance.tap()
            let segment = app.segmentedControls.buttons[title]
            XCTAssertTrue(segment.waitForExistence(timeout: 10))
            segment.tap()
            closeAppearance(in: app)
            for _ in 0..<40 where !diagnostic.label.hasSuffix(" | " + percent) {
                try await Task.sleep(for: .milliseconds(250))
            }
            let values = diagnostic.label.components(separatedBy: " | ")
            XCTAssertEqual(values.last, percent)
            let width = try XCTUnwrap(Double(values[13].replacingOccurrences(of: "px", with: "")))
            XCTAssertGreaterThan(width - previous, 20)
            XCTAssertLessThanOrEqual(width, Double(app.webViews.firstMatch.frame.width) - 39)
            previous = width
            attachScreenshot(in: app, name: "iPad mini Landscape Light column \(title)")
        }
    }

    @MainActor
    private func verifyFullArticle(in app: XCUIApplication) async throws {
        let web = app.webViews.firstMatch
        let full = app.buttons["reader-full-article"]
        let original = try await waitForReader(in: app, size: "20px", font: "Literata Variable", highlights: 2)
        XCTAssertTrue(full.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        full.tap()
        let text = web.staticTexts["New soundings at West Pier"]
        XCTAssertTrue(text.waitForExistence(timeout: 20))
        XCTAssertTrue(full.wait(for: \.label, toEqual: "Showing full article", timeout: 10))
        let loaded = try await waitForReader(in: app, size: "20px", font: "Literata Variable", highlights: 0)
        XCTAssertEqual(loaded[6], original[6])
        attachScreenshot(in: app, name: "iPad mini Landscape Light full article")
        app.buttons["reader-more"].tap()
        let feed = app.descendants(matching: .any)["Show feed version"].firstMatch
        XCTAssertTrue(feed.waitForExistence(timeout: 10))
        feed.tap()
        XCTAssertTrue(text.waitForNonExistence(timeout: 10))
        let restored = try await waitForReader(in: app, size: "20px", font: "Literata Variable", highlights: 2)
        XCTAssertEqual(restored[6], original[6])
    }

    @MainActor
    private func verifyContinueReading(in app: XCUIApplication) async throws {
        let web = app.webViews.firstMatch
        let footer = web.staticTexts["Next: Tide tables for the harbor"]
        for _ in 0..<10 {
            if footer.isHittable { break }
            app.typeKey(" ", modifierFlags: [])
            try await Task.sleep(for: .milliseconds(600))
        }
        XCTAssertTrue(footer.isHittable)
        attachScreenshot(in: app, name: "iPad mini Landscape Light next article")
        let start = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        let end = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.2)
        XCTAssertTrue(web.staticTexts["Tide tables for the harbor"].waitForExistence(timeout: 20))
    }

    @MainActor
    private func verifyUnreadFilter(in app: XCUIApplication) {
        let filter = app.segmentedControls["story-filter"]
        filter.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Unread ")).firstMatch.tap()
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Mapping the northern inlet")).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 15))
        first.press(forDuration: 1)
        let below = app.descendants(matching: .any)["Mark below as read"].firstMatch
        XCTAssertTrue(below.waitForExistence(timeout: 10))
        attachScreenshot(in: app, name: "iPad mini Landscape Light story menu")
        below.tap()
        let marked = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND label CONTAINS %@", "Tides at the inlet", ", Read,"
        )).firstMatch
        XCTAssertTrue(marked.waitForExistence(timeout: 10))
        let undo = app.buttons["Undo"].firstMatch
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        undo.tap()
        XCTAssertTrue(marked.waitForNonExistence(timeout: 10))
        first.tap()
        let read = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND label CONTAINS %@", "Mapping the northern inlet", ", Read,"
        )).firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 15))
        verifyReadButton(in: app)
        app.buttons["Next article"].tap()
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Tides at the inlet"].waitForExistence(timeout: 30))
        XCTAssertTrue(read.exists)
        XCTAssertTrue(marked.waitForExistence(timeout: 15))
        attachScreenshot(in: app, name: "iPad mini Landscape Light retained read stories")
        app.buttons["Previous article"].tap()
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Mapping the northern inlet"].waitForExistence(timeout: 30))
        app.buttons["Refresh articles"].tap()
        XCTAssertTrue(marked.waitForNonExistence(timeout: 10))
        XCTAssertTrue(read.exists)
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Mapping the northern inlet"].exists)
        filter.buttons["All"].tap()
        XCTAssertTrue(harborStory(in: app, containing: ", Read,").waitForExistence(timeout: 15))
        let markAll = app.buttons["Mark all as read"]
        XCTAssertTrue(markAll.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        markAll.tap()
        let confirm = app.buttons["Mark as read"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 10))
        attachScreenshot(in: app, name: "iPad mini Landscape Light mark all confirmation")
        confirm.tap()
        XCTAssertTrue(app.buttons["Show all"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["All caught up"].exists)
        attachScreenshot(in: app, name: "iPad mini Landscape Light caught up")
        XCTAssertTrue(undo.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 10))
        app.buttons["Show all"].tap()
        XCTAssertTrue(harborStory(in: app, containing: ", Read,").waitForExistence(timeout: 15))
    }

    @MainActor
    private func verifyReadButton(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["Mark unread"].wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssertFalse(app.buttons["Mark read"].exists)
    }

    @MainActor
    private func verifyOfflineRead(in app: XCUIApplication) {
        app.buttons["Mark unread"].tap()
        XCTAssertTrue(harborStory(in: app, containing: ", Unread,").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Mark read"].wait(for: \.isEnabled, toEqual: true, timeout: 10))

        // The earlier toolbar check saved list + article. Relaunch with Focus pinned.
        enterFocus(in: app)
        app.terminate()
        app.launchArguments = ["-appearance", "Black", "--simulate-offline"]
        app.launch()
        let badge = app.buttons["offline-indicator"]
        XCTAssertTrue(badge.waitForExistence(timeout: 15))
        let unread = harborStory(in: app, containing: ", Unread,")
        XCTAssertTrue(unread.waitForExistence(timeout: 15))
        unread.tap()
        verifyArticleLoaded(in: app, headline: app.webViews.firstMatch.staticTexts["A map of the harbor"])
        verifyReadButton(in: app)
        let exitFocus = app.buttons["reader-focus"]
        XCTAssertTrue(exitFocus.wait(for: \.label, toEqual: "Exit Focus", timeout: 10))
        exitFocus.tap()
        let read = harborStory(in: app, containing: ", Read,")
        XCTAssertTrue(read.wait(for: \.isHittable, toEqual: true, timeout: 10))
        let queued = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND value == %@", "offline-indicator", "1 article change pending"
        )).firstMatch
        XCTAssertTrue(queued.waitForExistence(timeout: 15), "Expected one queued article change")
        attachScreenshot(in: app, name: "iPad mini Portrait Black offline article")
    }

    @MainActor
    private func harborStory(in app: XCUIApplication, containing status: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@",
                                        "A map of the harbor", status)).firstMatch
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) {
        app.buttons["library-settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
    }

    @MainActor
    private func verifyArticleLoaded(in app: XCUIApplication, headline: XCUIElement) {
        let ready = app.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "reader-test-state", " | true | "
        )).firstMatch
        // A cold simulator can take over a minute to start WebKit and load the bundled fonts.
        XCTAssertTrue(ready.waitForExistence(timeout: 90), "Expected WebKit to finish loading the article")
        XCTAssertTrue(headline.exists, "Expected the article headline in WebKit")
    }

    @MainActor
    private func enterFocus(in app: XCUIApplication) {
        if app.webViews.firstMatch.frame.width < 410 {
            app.buttons["reader-more"].tap()
            let focus = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Focus")).firstMatch
            XCTAssertTrue(focus.waitForExistence(timeout: 10))
            focus.tap()
        } else {
            app.buttons["reader-focus"].tap()
        }
        XCTAssertTrue(app.buttons["reader-focus"].wait(for: \.label, toEqual: "Exit Focus", timeout: 10))
    }

    @MainActor
    private func verifyReader(in app: XCUIApplication, orientation: String, appearance: String) async throws {
        let story = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "A map of the harbor")).firstMatch
        if orientation == "Landscape" { app.typeKey("j", modifierFlags: []) }
        else { story.tap() }

        let web = app.webViews.firstMatch
        let headline = web.staticTexts["A map of the harbor"]
        verifyArticleLoaded(in: app, headline: headline)
        XCTAssertTrue(web.staticTexts["Coastal surveys"].exists)
        XCTAssertTrue(app.buttons["Unstar"].isHittable)
        if orientation == "Portrait" {
            for _ in 0..<20 {
                if !story.exists || !story.isHittable { break }
                try await Task.sleep(for: .milliseconds(250))
            }
            XCTAssertFalse(story.exists && story.isHittable)
            attachScreenshot(in: app, name: "iPad mini Portrait Black opening in Focus")
            app.typeKey(" ", modifierFlags: [])
            let before = try await waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1, scrolled: true)
            app.typeKey("r", modifierFlags: [])
            let refreshed = try await waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1, scrolled: true)
            XCTAssertEqual(refreshed[6], before[6], "Refresh should keep the open WebKit document")
            XCTAssertFalse(story.exists && story.isHittable, "Refresh should keep Focus on")
            app.typeKey("j", modifierFlags: [])
            XCTAssertTrue(web.staticTexts["Tide tables for the harbor"].waitForExistence(timeout: 30))
            XCTAssertFalse(story.exists && story.isHittable)
            app.typeKey("k", modifierFlags: [])
            XCTAssertTrue(headline.waitForExistence(timeout: 30))
            _ = try await waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1, scrolled: true)
            app.typeKey(" ", modifierFlags: .shift)
            _ = try await waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1, scrolled: false)
            app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
            let escapeWorked = story.wait(for: \.isHittable, toEqual: true, timeout: 3)
            if !escapeWorked { app.typeKey("[", modifierFlags: .command) }
            let listReturned = escapeWorked || story.wait(for: \.isHittable, toEqual: true, timeout: 10)
            if listReturned { print("Back succeeded with \(escapeWorked ? "Escape" : "Command-[")") }
            #if DEBUG && targetEnvironment(simulator)
            if !listReturned { attachEscapeDiagnostics(in: app) }
            #endif
            XCTAssertTrue(listReturned, "Escape or Command-[ should return to the selected story beside the reader")
        }
        XCTAssertTrue(harborStory(in: app, containing: ", Read,").waitForExistence(timeout: 10))
        verifyReadButton(in: app)
        let name = "iPad mini \(orientation) \(appearance)"
        verifyPresentations(in: app, narrow: orientation == "Portrait", screenshot: "\(name) Appearance beside the list")

        attachScreenshot(in: app, name: "iPad mini \(orientation) \(appearance) reader beside the list")

        enterFocus(in: app)
        for _ in 0..<20 {
            if !story.exists || !story.isHittable { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertFalse(story.exists && story.isHittable, "Focus should hide the article list")
        XCTAssertTrue(headline.waitForExistence(timeout: 60))
        verifyPresentations(in: app, narrow: false, screenshot: "\(name) Appearance in Focus")
        attachScreenshot(in: app, name: "iPad mini \(orientation) \(appearance) reader in Focus")

        app.buttons["reader-focus"].tap()
        for _ in 0..<20 {
            if story.exists && story.isHittable { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(story.exists && story.isHittable, "Exiting Focus should restore the article list")
        XCTAssertTrue(headline.waitForExistence(timeout: 60))

        openAppearance(in: app)
        app.typeKey("j", modifierFlags: [])
        app.typeKey("1", modifierFlags: [])
        let panel = app.segmentedControls["reader-theme"]
        XCTAssertTrue(panel.exists, "Article commands should leave Appearance open")
        app.typeKey(XCUIKeyboardKey.escape, modifierFlags: [])
        let escapeDismissed = panel.waitForNonExistence(timeout: 3)
        if !escapeDismissed { app.typeKey(".", modifierFlags: .command) }
        let dismissed = escapeDismissed || panel.waitForNonExistence(timeout: 10)
        if dismissed { print("Appearance closed with \(escapeDismissed ? "Escape" : "Command-period")") }
        #if DEBUG && targetEnvironment(simulator)
        if !dismissed { attachEscapeDiagnostics(in: app) }
        #endif
        XCTAssertTrue(dismissed, "Escape or Command-period should close Appearance")
        XCTAssertTrue(headline.exists)
        XCTAssertTrue(app.segmentedControls["story-filter"].buttons["All"].isSelected)
        XCTAssertTrue(story.wait(for: \.isHittable, toEqual: true, timeout: 10), "Dismissing Appearance should keep the list visible")
        app.typeKey("j", modifierFlags: [])
        XCTAssertTrue(web.staticTexts["Tide tables for the harbor"].waitForExistence(timeout: 60))
        app.typeKey("k", modifierFlags: [])
        XCTAssertTrue(headline.waitForExistence(timeout: 60))
    }

    #if DEBUG && targetEnvironment(simulator)
    @MainActor
    private func attachEscapeDiagnostics(in app: XCUIApplication) {
        let label = app.descendants(matching: .any)["reader-escape-trace"].firstMatch
        let trace = label.exists ? label.label : "Escape trace label missing"
        let hierarchy = app.debugDescription
        for (name, value) in [("Reader Escape trace", trace), ("Reader Escape hierarchy", hierarchy)] {
            print("BEGIN \(name)\n\(value)\nEND \(name)")
            let attachment = XCTAttachment(string: value)
            attachment.name = name
            attachment.lifetime = .keepAlways
            add(attachment)
        }
    }
    #endif

    @MainActor
    private func verifyLinkInsideHighlight(in app: XCUIApplication) async throws {
        _ = try await waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1)
        let link = app.webViews.firstMatch.links["same chart"]
        let browserBar = app.otherElements["TopBrowserBar"]
        let dismiss = browserBar.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "Close"])).firstMatch
        for pass in 1...5 {
            XCTAssertTrue(link.wait(for: \.isHittable, toEqual: true, timeout: 15), app.debugDescription)
            link.tap()

            // On a cold simulator the sheet can appear well before Safari exposes its controls.
            XCTAssertTrue(dismiss.waitForExistence(timeout: 60),
                          "Expected the Safari sheet after tapping the highlighted link on pass \(pass)")
            dismiss.tap()
            XCTAssertTrue(browserBar.waitForNonExistence(timeout: 15))
            XCTAssertTrue(app.buttons["reader-appearance"].wait(for: \.isHittable, toEqual: true, timeout: 15))
        }
    }

    @MainActor
    private func verifyAppearanceAndCreateHighlight(in app: XCUIApplication) async throws -> String {
        _ = try await waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1)
        let web = app.webViews.firstMatch
        web.swipeUp(velocity: .slow)
        let before = try await waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1,
                                             scrolled: true)

        openAppearance(in: app)
        attachScreenshot(in: app, name: "iPad mini Portrait Black Appearance")

        app.buttons["reader-font-newsreader"].tap()
        increment("reader-text-size", in: app)
        increment("reader-line-spacing", in: app)
        closeAppearance(in: app)

        let after = try await waitForReader(in: app, size: "21px", font: "Newsreader Variable", highlights: 1,
                                            line: "1.8", scrolled: true)
        XCTAssertEqual(before[6], after[6], "Appearance changes should keep the same WebKit document")
        XCTAssertEqual(before[8], after[8], "The same paragraph should remain first in the viewport")
        XCTAssertEqual(try XCTUnwrap(Double(after[9])), try XCTUnwrap(Double(before[9])), accuracy: 3)

        let visibleY = 0..<Double(web.frame.height)
        var state = after
        for _ in 0..<3 {
            if let y = Double(state[4]), visibleY.contains(y) { break }
            web.swipeDown(velocity: .fast)
            state = try await waitForReader(in: app, size: "21px", font: "Newsreader Variable", highlights: 1, line: "1.8")
        }
        XCTAssertTrue(visibleY.contains(try XCTUnwrap(Double(state[4]))), "Expected the first word to be visible")
        let word = try coordinate(in: web, x: state[3], y: state[4])
        word.press(forDuration: 1.2)
        let highlight = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "Highlight")).firstMatch
        XCTAssertTrue(highlight.waitForExistence(timeout: 15), app.debugDescription)
        highlight.tap()

        _ = try await waitForReader(in: app, size: "21px", font: "Newsreader Variable", highlights: 2)
        let post = app.staticTexts["reader-test-client-id"]
        XCTAssertTrue(post.waitForExistence(timeout: 15))
        XCTAssertNotNil(UUID(uuidString: post.label), post.label)
        XCTAssertFalse(app.staticTexts["A highlight change is still waiting to sync."].exists)
        XCTAssertFalse(app.buttons["Discard change"].exists, "A temporary error should stay quiet")
        return post.label
    }

    @MainActor
    private func verifyRemoveAndUndo(in app: XCUIApplication) async throws {
        let state = try await waitForReader(in: app, size: "20px", font: "Literata Variable", highlights: 2)
        let mark = try coordinate(in: app.webViews.firstMatch, x: state[11], y: state[12])
        mark.tap()
        let remove = app.menuItems["Remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.menuItems["Copy"].exists)
        remove.tap()
        let undo = app.buttons["reader-undo-highlight"]
        XCTAssertTrue(undo.waitForExistence(timeout: 5), app.debugDescription)
        _ = try await waitForReader(in: app, size: "20px", font: "Literata Variable", highlights: 1)
        undo.tap()
        _ = try await waitForReader(in: app, size: "20px", font: "Literata Variable", highlights: 2)
    }

    @MainActor
    private func coordinate(in web: XCUIElement, x: String, y: String) throws -> XCUICoordinate {
        web.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: try XCTUnwrap(Double(x)), dy: try XCTUnwrap(Double(y))))
    }

    @MainActor
    private func increment(_ identifier: String, in app: XCUIApplication) {
        let stepper = app.steppers[identifier]
        XCTAssertTrue(stepper.isHittable, app.debugDescription)
        let increment = stepper.buttons.matching(NSPredicate(
            format: "identifier ENDSWITH[c] %@ OR label CONTAINS[c] %@", "increment", "increment"
        )).firstMatch
        XCTAssertTrue(increment.exists, stepper.debugDescription)
        increment.tap()
    }

    @MainActor
    private func openAppearance(in app: XCUIApplication) {
        let button = app.buttons["reader-appearance"]
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 10))
        let anchor = button.frame
        button.tap()
        let theme = app.segmentedControls["reader-theme"]
        XCTAssertTrue(theme.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Done"].exists)
        XCTAssertEqual(theme.frame.midX, anchor.midX, accuracy: 4, "Expected Appearance to point at Aa")
        XCTAssertLessThan(abs(theme.frame.midY - anchor.maxY), 110, "Expected a popover anchored in the toolbar")
        let last = app.buttons["reader-font-opendyslexic"]
        if !last.isHittable { app.buttons["reader-font-newsreader"].swipeUp() }
        XCTAssertTrue(last.isHittable, "The last font should be reachable")
        if !theme.isHittable { last.swipeDown() }
    }

    @MainActor
    private func closeAppearance(in app: XCUIApplication) {
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.8)).tap()
        XCTAssertTrue(app.segmentedControls["reader-theme"].waitForNonExistence(timeout: 10))
    }

    @MainActor
    private func waitForReader(
        in app: XCUIApplication, size: String, font: String, highlights: Int, line: String? = nil, scrolled: Bool? = nil
    ) async throws -> [String] {
        let diagnostic = app.staticTexts["reader-test-state"]
        XCTAssertTrue(diagnostic.waitForExistence(timeout: 45), app.debugDescription)
        var state: [String] = []
        for _ in 0..<45 {
            state = diagnostic.label.components(separatedBy: " | ")
            if state.count == 15, state[0] == size, state[1].contains(font), state[2] == String(highlights), state[5] == "true",
               line == nil || state[7] == line, scrolled == nil || ((Double(state[10]) ?? 0) > 0) == scrolled {
                return state
            }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("Expected \(size), \(font) and \(highlights) highlights, got \(diagnostic.label)")
        return state
    }

    @MainActor
    private func verifySearchTyping(in app: XCUIApplication) {
        let search = app.searchFields.firstMatch
        if !search.isHittable {
            let searchButton = app.buttons["Search"]
            if searchButton.isHittable {
                searchButton.tap()
            } else {
                let story = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "A map of the harbor")).firstMatch
                story.swipeDown()
            }
        }
        XCTAssertTrue(search.waitForExistence(timeout: 10), app.debugDescription)
        search.tap()
        search.typeText("fjksmo")
        XCTAssertEqual(search.value as? String, "fjksmo")
    }

    @MainActor
    private func verifyColumns(
        in app: XCUIApplication, width: CGFloat, orientation: String, appearance: String
    ) async throws {
        let window = app.windows.firstMatch
        var windowFrame = window.frame
        for _ in 0..<30 where abs(windowFrame.width - width) >= 1 {
            try await Task.sleep(for: .milliseconds(500))
            windowFrame = window.frame
        }
        XCTAssertEqual(windowFrame.width, width, accuracy: 1, "Expected \(orientation) at \(width) pt")

        let story = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "A map of the harbor")).firstMatch
        let reader = app.staticTexts["Select an article"]
        XCTAssertTrue(story.waitForExistence(timeout: 30))
        XCTAssertTrue(reader.waitForExistence(timeout: 15))
        let storyFrame = story.frame
        let readerFrame = reader.frame
        XCTAssertLessThan(storyFrame.midX, readerFrame.midX)
        XCTAssertTrue(windowFrame.contains(readerFrame))
        XCTAssertLessThan(storyFrame.minX - windowFrame.minX, 100, "Expected the story list at the leading edge")
        let sources = app.staticTexts["Sources"]
        XCTAssertFalse(sources.exists && sources.isHittable, "Expected the sidebar to start hidden")
        print("Verified \(orientation) with list and reader at \(windowFrame.width) pt")

        let nextPage = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "A new crossing")).firstMatch
        XCTAssertTrue(nextPage.waitForExistence(timeout: 15))
        XCTAssertLessThan(storyFrame.height, 100)
        XCTAssertFalse(app.buttons["Load more"].exists)
        attachScreenshot(in: app, name: "iPad mini \(orientation) \(appearance) inbox")
    }

    @MainActor
    private func attachScreenshot(in app: XCUIApplication, name: String) {
        let window = app.windows.firstMatch
        // The app-level screenshot can crop the window after an iPad rotates.
        let image = window.screenshot().image
        let format = UIGraphicsImageRendererFormat()
        format.scale = image.scale
        let upright = UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: image.size))
        }
        XCTAssertEqual(upright.size.width > upright.size.height, window.frame.width > window.frame.height)
        let screenshot = XCTAttachment(image: upright)
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        return try String(contentsOf: url, encoding: .utf8)
    }
}
