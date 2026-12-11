import UIKit
import XCTest

final class LibraryLayoutTests: XCTestCase {
    @MainActor
    func testDownloadedArticleOpensOfflineAndReplaysReadOnReconnect() throws {
        continueAfterFailure = false
        let entries = try fixture("entries")
        let completeEntries = entries.replacingOccurrences(of: "newest|fixture-cursor", with: "")
        let changes = try fixture("changes-offline")
        let fixtures = [
            "/api/status": #"{"apiVersion":1,"auth":{"enabled":false}}"#,
            "/api/navigation": try fixture("navigation"),
            "/api/settings/reading": #"{"revision":0,"generation":0,"values":{}}"#,
            "/api/annotations:synthetic-entry-12": #"{"items":[],"next":null}"#,
            "/api/entries": entries,
            "/api/entries:bootstrap": completeEntries,
            "/api/entries/item:synthetic-entry-12": try fixture("article-harbor"),
            "/api/sync/changes": changes,
            "/api/sync/changes etag": #""offline-fixture""#,
            "POST /api/entries/offline-state": #"{"states":{"synthetic-entry-12":{"read":false,"starred":true,"stateRevision":1}}}"#,
            "POST /api/entries/state": #"{"ok":true,"revisions":{"synthetic-entry-12":2},"modifiedAtMs":102}"#,
        ]
        let app = XCUIApplication()
        app.launchEnvironment["PAPER_UI_FIXTURES"] = String(decoding: try JSONEncoder().encode(fixtures), as: UTF8.self)
        app.launchEnvironment["PAPER_UI_FIXTURE_RUN"] = UUID().uuidString
        app.launchArguments = ["-appearance", "Black", "--clear-test-session"]
        addTeardownBlock { () async throws in
            await MainActor.run {
                app.terminate()
                app.launchArguments = ["--clear-test-session"]
                app.launch()
                defer { app.terminate() }
                XCTAssertTrue(app.buttons["Connect"].waitForExistence(timeout: 10))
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
        XCTAssertTrue(note.waitForExistence(timeout: 10))
        note.buttons["OK"].tap()
        openSettings(in: app)
        let downloaded = app.staticTexts["1"]
        XCTAssertTrue(downloaded.waitForExistence(timeout: 30), "Expected one downloaded article")

        app.terminate()
        app.launchArguments = ["-appearance", "Black", "--simulate-offline"]
        app.launch()
        let harbor = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "A map of the harbor")).firstMatch
        XCTAssertTrue(harbor.waitForExistence(timeout: 15))
        XCTAssertTrue(app.descendants(matching: .any)["offline-indicator"].firstMatch.waitForExistence(timeout: 10))
        harbor.tap()
        let headline = app.webViews.firstMatch.staticTexts["A map of the harbor"]
        XCTAssertTrue(headline.waitForExistence(timeout: 90))
        XCTAssertTrue(app.buttons["Mark unread"].waitForExistence(timeout: 15))
        XCTAssertTrue(harbor.label.contains(", Read,"))
        attachScreenshot(in: app, name: "iPad mini Portrait Black offline article")
        openSettings(in: app)
        XCTAssertTrue(app.staticTexts["Pending article changes"].waitForExistence(timeout: 10))

        app.terminate()
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launchArguments = ["-appearance", "Light"]
        app.launch()
        XCTAssertTrue(harbor.waitForExistence(timeout: 15))
        openSettings(in: app)
        let pending = app.staticTexts["Pending article changes"]
        XCTAssertTrue(pending.waitForNonExistence(timeout: 30))
        app.buttons["Done"].tap()
        XCTAssertTrue(harbor.label.contains(", Read,"))
        attachScreenshot(in: app, name: "iPad mini Landscape Light after reconnect")
    }

    @MainActor
    private func openSettings(in app: XCUIApplication) {
        app.buttons["Library options"].tap()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
    }

    @MainActor
    func testBlackPortraitAndLightLandscapeLaunch() async throws {
        continueAfterFailure = false
        let fixtures = [
            "/api/status": #"{"apiVersion":1,"auth":{"enabled":false,"bearerTokens":true,"pkceDeviceFlow":true}}"#,
            "/api/navigation": try fixture("navigation"),
            "/api/settings/reading": #"{"revision":1,"generation":0,"values":{"font":{"value":"literata","revision":1,"token":"00000000000000000000000000000001"}}}"#,
            "PATCH /api/settings/reading": #"{"revision":2,"generation":0,"values":{"font":{"value":"newsreader","revision":2,"token":"00000000000000000000000000000002"}},"appliedTokens":{"font":"00000000000000000000000000000002"}}"#,
            "PATCH /api/settings/reading:lineHeight": #"{"revision":3,"generation":0,"values":{"font":{"value":"newsreader","revision":2,"token":"00000000000000000000000000000002"},"lineHeight":{"value":"1.8","revision":3,"token":"00000000000000000000000000000003"}},"appliedTokens":{"lineHeight":"00000000000000000000000000000003"}}"#,
            "/api/annotations:synthetic-entry-12": try fixture("annotations-harbor"),
            "/api/annotations:synthetic-entry-11": #"{"items":[],"parents":{},"next":null}"#,
            "POST /api/annotations status": "503",
            "POST /api/annotations": #"{"error":"Fixture server unavailable."}"#,
            "/api/entries": try fixture("entries"),
            "/api/entries/item:synthetic-entry-12": try fixture("article-harbor"),
            "/api/entries/item:synthetic-entry-11": try fixture("article-tides"),
            "/api/entries/state": #"{"ok":true}"#
        ]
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

        try await verifyColumns(in: app, width: 744, orientation: "Portrait", appearance: "Black")
        app.buttons["Library options"].tap()
        let settings = app.buttons["Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 15))
        settings.tap()
        XCTAssertTrue(app.staticTexts[message].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["Disconnect"].exists)
        app.buttons["Done"].tap()
        try await verifyReader(in: app, orientation: "Portrait", appearance: "Black")
        try await verifyLinkInsideHighlight(in: app)
        let queuedClientID = try await verifyAppearanceAndCreateHighlight(in: app)
        attachScreenshot(in: app, name: "iPad mini Portrait Black highlights")

        app.terminate()
        app.launchArguments = ["-appearance", "Light"]
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        try await verifyColumns(in: app, width: 1133, orientation: "Landscape", appearance: "Light")
        XCTAssertFalse(note.exists)
        try await verifyReader(in: app, orientation: "Landscape", appearance: "Light")
        _ = try await waitForReader(in: app, size: "20px", font: "Literata Variable", highlights: 2)
        let replayed = app.staticTexts["reader-test-client-id"]
        XCTAssertTrue(replayed.waitForExistence(timeout: 15))
        XCTAssertEqual(replayed.label, queuedClientID, "Expected replay with the same clientId")
        try await verifyRemoveAndUndo(in: app)
        let appearance = app.buttons["reader-appearance"]
        appearance.tap()
        verifyPopover(in: app, below: appearance)
        attachScreenshot(in: app, name: "iPad mini Landscape Light Appearance")
        app.buttons["Done"].tap()
        attachScreenshot(in: app, name: "iPad mini Landscape Light highlights")
        verifySearchTyping(in: app)
    }

    @MainActor
    private func verifyReader(in app: XCUIApplication, orientation: String, appearance: String) async throws {
        let story = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "A map of the harbor")).firstMatch
        story.tap()

        let web = app.webViews.firstMatch
        let headline = web.staticTexts["A map of the harbor"]
        // A cold WebKit process can take longer to start on the Intel runner.
        XCTAssertTrue(headline.waitForExistence(timeout: 90), "Expected the article headline in WebKit")
        XCTAssertTrue(web.staticTexts["Coastal surveys"].exists)
        XCTAssertTrue(app.buttons["Unstar"].isHittable)
        if orientation == "Portrait" {
            XCTAssertTrue(app.buttons["More"].isHittable)
            XCTAssertFalse(app.buttons["reader-appearance"].isHittable)
        } else {
            XCTAssertTrue(app.buttons["Share article"].isHittable)
        }

        let readStory = app.buttons.matching(NSPredicate(format:
            "label BEGINSWITH %@ AND label CONTAINS %@", "A map of the harbor", ", Read,")).firstMatch
        XCTAssertTrue(readStory.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Mark unread"].isHittable)

        attachScreenshot(in: app, name: "iPad mini \(orientation) \(appearance) reader beside the list")

        let focus = app.buttons["reader-focus"]
        XCTAssertTrue(focus.exists)
        focus.tap()
        for _ in 0..<20 {
            if !story.exists || !story.isHittable { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertFalse(story.exists && story.isHittable, "Focus should hide the article list")
        XCTAssertTrue(headline.waitForExistence(timeout: 60))
        XCTAssertTrue(app.buttons["reader-appearance"].isHittable)
        attachScreenshot(in: app, name: "iPad mini \(orientation) \(appearance) reader in Focus")

        focus.tap()
        for _ in 0..<20 {
            if story.exists && story.isHittable { break }
            try await Task.sleep(for: .milliseconds(250))
        }
        XCTAssertTrue(story.exists && story.isHittable, "Exiting Focus should restore the article list")
        XCTAssertTrue(headline.waitForExistence(timeout: 60))

        app.buttons["Next article"].tap()
        XCTAssertTrue(web.staticTexts["Tide tables for the harbor"].waitForExistence(timeout: 60))
        app.buttons["Previous article"].tap()
        XCTAssertTrue(headline.waitForExistence(timeout: 60))
    }

    @MainActor
    private func verifyLinkInsideHighlight(in app: XCUIApplication) async throws {
        _ = try await waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1)
        let link = app.webViews.firstMatch.links["same chart"]
        XCTAssertTrue(link.waitForExistence(timeout: 15), app.debugDescription)
        link.tap()
        let dismiss = app.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "Close"])).firstMatch
        XCTAssertTrue(dismiss.waitForExistence(timeout: 15), "Expected the Safari sheet after tapping the highlighted link")
        dismiss.tap()
        XCTAssertTrue(app.buttons["More"].waitForExistence(timeout: 15))
    }

    @MainActor
    private func verifyAppearanceAndCreateHighlight(in app: XCUIApplication) async throws -> String {
        _ = try await waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1)
        let web = app.webViews.firstMatch
        web.swipeUp(velocity: .slow)
        let before = try await waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1,
                                             scrolled: true)

        let more = app.buttons["More"]
        let anchor = more.frame
        more.tap()
        let appearance = app.buttons["reader-appearance"]
        XCTAssertTrue(appearance.waitForExistence(timeout: 10), app.debugDescription)
        appearance.tap()
        verifyPopover(in: app, below: anchor)
        attachScreenshot(in: app, name: "iPad mini Portrait Black Appearance")

        app.buttons["reader-font-newsreader"].tap()
        increment("reader-text-size", in: app)
        increment("reader-line-spacing", in: app)
        app.buttons["Done"].tap()

        let after = try await waitForReader(in: app, size: "21px", font: "Newsreader Variable", highlights: 1,
                                            line: "1.8", scrolled: true)
        XCTAssertEqual(before[6], after[6], "Appearance changes should keep the same WebKit document")
        XCTAssertEqual(before[8], after[8], "The same paragraph should remain first in the viewport")
        XCTAssertEqual(try XCTUnwrap(Double(after[9])), try XCTUnwrap(Double(before[9])), accuracy: 3)

        web.swipeDown(velocity: .fast)
        let state = try await waitForReader(in: app, size: "21px", font: "Newsreader Variable", highlights: 1,
                                            line: "1.8", scrolled: false)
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
    private func verifyPopover(in app: XCUIApplication, below anchor: XCUIElement) {
        verifyPopover(in: app, below: anchor.frame)
    }

    @MainActor
    private func verifyPopover(in app: XCUIApplication, below anchor: CGRect) {
        let title = app.staticTexts["Appearance"]
        XCTAssertTrue(title.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertLessThan(abs(title.frame.midY - anchor.maxY), 85, "Expected a popover anchored in the toolbar")
        XCTAssertTrue(app.buttons["reader-font-opendyslexic"].isHittable, "The last font should fit without scrolling")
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
            if state.count == 13, state[0] == size, state[1].contains(font), state[2] == String(highlights), state[5] == "true",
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

        attachScreenshot(in: app, name: "iPad mini \(orientation) \(appearance)")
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
