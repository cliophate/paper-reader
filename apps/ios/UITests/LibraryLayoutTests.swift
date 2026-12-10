import UIKit
import XCTest

final class LibraryLayoutTests: XCTestCase {
    @MainActor
    func testBlackPortraitAndLightLandscapeLaunch() async throws {
        continueAfterFailure = false
        let fixtures = [
            "/api/status": #"{"apiVersion":1,"auth":{"enabled":false,"bearerTokens":true,"pkceDeviceFlow":true}}"#,
            "/api/navigation": try fixture("navigation"),
            "/api/settings/reading": #"{"revision":1,"generation":0,"values":{"font":{"value":"literata","revision":1,"token":"synthetic"},"spacing":{"value":"comfortable","revision":1,"token":"synthetic"}}}"#,
            "/api/entries": try fixture("entries"),
            "/api/entries/item:synthetic-entry-12": try fixture("article-harbor"),
            "/api/entries/item:synthetic-entry-11": try fixture("article-tides"),
            "/api/entries/state": #"{"ok":true}"#
        ]
        let fixtureJSON = String(decoding: try JSONEncoder().encode(fixtures), as: UTF8.self)
        let app = XCUIApplication()
        app.launchEnvironment["PAPER_UI_FIXTURES"] = fixtureJSON
        app.launchArguments = ["-appearance", "Black", "--clear-test-session"]
        addTeardownBlock { () async throws in
            await MainActor.run {
                let cleanupApp = XCUIApplication()
                cleanupApp.terminate()
                XCUIDevice.shared.orientation = .portrait
                cleanupApp.launchEnvironment["PAPER_UI_FIXTURES"] = fixtureJSON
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

        app.terminate()
        app.launchArguments = ["-appearance", "Light"]
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        try await verifyColumns(in: app, width: 1133, orientation: "Landscape", appearance: "Light")
        XCTAssertFalse(note.exists)
        try await verifyReader(in: app, orientation: "Landscape", appearance: "Light")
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
        } else {
            XCTAssertTrue(app.buttons["Share article"].isHittable)
        }

        let readStory = app.buttons.matching(NSPredicate(format:
            "label BEGINSWITH %@ AND label CONTAINS %@", "A map of the harbor", ", Read,")).firstMatch
        XCTAssertTrue(readStory.waitForExistence(timeout: 10))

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
