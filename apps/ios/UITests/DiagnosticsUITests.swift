import UIKit
import XCTest

final class DiagnosticsUITests: LibraryTestCase {
    @MainActor
    func testDiagnosticsToggle() throws {
        try checkDiagnosticsToggle(landscape: false)
    }

    @MainActor
    func testDiagnosticsToggleInLandscape() throws {
        try checkDiagnosticsToggle(landscape: true)
    }

    @MainActor
    private func checkDiagnosticsToggle(landscape: Bool) throws {
        // Settings is available from the sidebar as soon as the list toolbar appears.
        let app = try launchLibrary(landscape: landscape, waitForStories: false)
        let search = app.buttons["story-search"]
        XCTAssertTrue(search.waitForExistence(timeout: 90), app.debugDescription)
        XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 15))
        if !landscape { XCTAssertFalse(app.staticTexts["Select an article"].exists) }
        openSettings(in: app)
        let done = app.buttons["Done"]
        XCTAssertTrue(done.wait(for: \.isHittable, toEqual: true, timeout: 20))

        let toggle = app.switches["send-diagnostics"].firstMatch
        if !toggle.exists || !toggle.isHittable { app.swipeUp() }
        XCTAssertTrue(toggle.waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(toggle.wait(for: \.isHittable, toEqual: true, timeout: 20))
        @MainActor func check(_ value: String) {
            let expected = NSPredicate(format: "identifier == %@ AND value == %@", "send-diagnostics", value)
            XCTAssertTrue(app.switches.matching(expected).firstMatch.waitForExistence(timeout: 20),
                          "Expected diagnostics switch value \(value). \(toggle.debugDescription)")
        }
        check("1")
        // SwiftUI can expose the whole row as a switch. Tap the trailing control, clear of its label.
        let inset = min(36, toggle.frame.width / 2)
        for value in ["0", "1"] {
            toggle.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 0.5))
                .withOffset(CGVector(dx: -inset, dy: 0)).tap()
            check(value)
        }
        done.tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForNonExistence(timeout: 15))
    }
}
