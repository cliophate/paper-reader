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
        for _ in 0..<30 {
            if abs(window.frame.width - width) < 1 { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertEqual(window.frame.width, width, accuracy: 1, "Expected \(orientation) at \(width) pt")

        let story = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label BEGINSWITH %@", "A map of the harbor")).firstMatch
        let reader = app.staticTexts["Select an article"]
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        XCTAssertTrue(reader.exists)
        XCTAssertLessThan(story.frame.midX, reader.frame.midX)
        XCTAssertTrue(reader.isHittable)
        let sources = app.staticTexts["Sources"]
        XCTAssertFalse(sources.exists && sources.isHittable)
        print("Verified \(orientation) with list and reader at \(window.frame.width) pt")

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
