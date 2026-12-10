import XCTest

final class LibraryLayoutTests: XCTestCase {
    @MainActor
    func testBlackLayout() async throws {
        try await verifyLayout(appearance: "Black")
    }

    @MainActor
    func testLightLayout() async throws {
        try await verifyLayout(appearance: "Light")
    }

    @MainActor
    private func verifyLayout(appearance: String) async throws {
        continueAfterFailure = false
        let fixtures = [
            "/api/status": #"{"apiVersion":1,"auth":{"enabled":false,"bearerTokens":true,"pkceDeviceFlow":true}}"#,
            "/api/navigation": try fixture("navigation"),
            "/api/entries": try fixture("entries")
        ]
        let fixtureJSON = String(decoding: try JSONEncoder().encode(fixtures), as: UTF8.self)
        let app = XCUIApplication()
        app.launchEnvironment["PAPER_UI_FIXTURES"] = fixtureJSON
        app.launchArguments = ["-appearance", appearance, "--clear-test-session"]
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

        try await verifyColumns(in: app, width: 744, orientation: "Portrait", appearance: appearance)
        app.terminate()
        app.launchArguments = ["-appearance", appearance]
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        try await verifyColumns(in: app, width: 1133, orientation: "Landscape", appearance: appearance)
        XCTAssertFalse(note.exists)

        app.buttons["Library options"].tap()
        app.buttons["Settings"].tap()
        XCTAssertTrue(app.staticTexts[message].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Disconnect"].exists)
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

        let story = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "A map of the harbor")).firstMatch
        let reader = app.staticTexts["Select an article"]
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        XCTAssertTrue(reader.exists)
        let storyFrame = story.frame
        let readerFrame = reader.frame
        XCTAssertLessThan(storyFrame.midX, readerFrame.midX)
        XCTAssertTrue(windowFrame.contains(readerFrame))
        XCTAssertLessThan(storyFrame.minX - windowFrame.minX, 100, "Expected the story list at the leading edge")
        let sources = app.staticTexts["Sources"]
        XCTAssertFalse(sources.exists && sources.isHittable, "Expected the sidebar to start hidden")
        print("Verified \(orientation) with list and reader at \(windowFrame.width) pt")

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "iPad mini \(orientation) \(appearance)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        return try String(contentsOf: url, encoding: .utf8)
    }
}
