import XCTest

final class LibraryLayoutTests: XCTestCase {
    @MainActor
    func testListAndReaderFitBothMiniOrientations() async throws {
        continueAfterFailure = false
        let fixtures = [
            "/api/status": #"{"apiVersion":1,"auth":{"enabled":false,"bearerTokens":true,"pkceDeviceFlow":true}}"#,
            "/api/navigation": try fixture("navigation"),
            "/api/entries": try fixture("entries")
        ]
        let app = XCUIApplication()
        app.launchEnvironment["PAPER_UI_FIXTURES"] = String(decoding: try JSONEncoder().encode(fixtures), as: UTF8.self)
        app.launchArguments += ["-appearance", "Black"]
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        app.launch()

        let address = app.textFields["Server address"]
        if app.buttons["Connect"].waitForExistence(timeout: 5) {
            address.tap()
            address.typeText("https://paper.example.org")
            app.buttons["Connect"].tap()
        }

        try await verifyColumns(in: app, width: 744, orientation: "Portrait")
        app.terminate()
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        try await verifyColumns(in: app, width: 1133, orientation: "Landscape")
    }

    @MainActor
    private func verifyColumns(in app: XCUIApplication, width: CGFloat, orientation: String) async throws {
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
        XCTAssertFalse(app.staticTexts["Sources"].exists, "Expected the sidebar to start hidden")
        print("Verified \(orientation) with list and reader at \(windowFrame.width) pt")

        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = "iPad mini \(orientation)"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    private func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        return try String(contentsOf: url, encoding: .utf8)
    }
}
