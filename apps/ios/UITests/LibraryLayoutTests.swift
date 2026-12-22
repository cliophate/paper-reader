import UIKit
import XCTest

final class LibraryLayoutTests: LibraryTestCase {
    @MainActor
    func testPortraitListAndArticleBars() throws {
        let app = try launchLibrary()
        _ = verifyMainActorResponsive(in: app, context: "after portrait launch", freshWindow: true)
        checkListBar(in: app)
        XCTAssertFalse(app.staticTexts["Select an article"].exists)
        attachScreenshot(in: app, name: "iPad mini Portrait Black list")
        openHarbor(in: app)
        XCTAssertTrue(app.buttons["reader-focus"].wait(for: \.label, toEqual: "Exit Focus", timeout: 15))
        checkArticleBar(in: app)
        attachScreenshot(in: app, name: "iPad mini Portrait Black article only")
        verifyPreviousButton(in: app)
    }

    @MainActor
    func testPortraitSidebarSectionTitles() throws {
        let app = try launchLibrary()
        showSidebar(in: app)
        for title in ["Saved views", "Sources", "Labels"] {
            let header = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
            XCTAssertTrue(header.waitForExistence(timeout: 10), title)
            XCTAssertEqual(header.label, title)
        }
        attachScreenshot(in: app, name: "iPad mini Portrait Black sidebar overlay")
    }

    @MainActor
    func testCaughtUpRowFollowsOpenArticleAndZerosCount() throws {
        let app = try launchLibrary(landscape: true)
        app.segmentedControls["story-filter"].buttons["Unread"].tap()
        let first = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Mapping the northern inlet")).firstMatch
        XCTAssertTrue(first.wait(for: \.isHittable, toEqual: true, timeout: 15))
        first.tap()
        verifyReadButton(in: app)
        tapArticleButton("Next article", in: app)
        let retained = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND label CONTAINS %@", "Tides at the inlet", ", Read,"
        )).firstMatch
        XCTAssertTrue(retained.waitForExistence(timeout: 15))
        let caughtUp = app.cells.staticTexts["All caught up"].firstMatch
        XCTAssertTrue(caughtUp.wait(for: \.isHittable, toEqual: true, timeout: 15))
        XCTAssertTrue(app.staticTexts["0 unread"].exists)
        XCTAssertTrue(retained.isHittable)
        XCTAssertGreaterThan(caughtUp.frame.minY, retained.frame.maxY)
        XCTAssertLessThan(caughtUp.frame.minY - retained.frame.maxY, 60)
        attachScreenshot(in: app, name: "iPad mini Landscape Light caught up below open article")
        app.buttons["Show all"].tap()
        XCTAssertTrue(caughtUp.waitForNonExistence(timeout: 10))
        waitForLibrary(in: app)
    }

    @MainActor
    func testAppearanceSwatchesSelectTheme() throws {
        let app = try launchLibrary()
        openHarbor(in: app)
        openAppearance(in: app)
        var selected = app.buttons["reader-theme-Black"]
        XCTAssertTrue(selected.isSelected)
        attachScreenshot(in: app, name: "iPad mini Portrait Black Appearance swatch borders")
        for title in ["Light", "Dark", "System", "Black"] {
            let choice = app.buttons["reader-theme-\(title)"]
            XCTAssertTrue(choice.wait(for: \.isHittable, toEqual: true, timeout: 10))
            choice.tap()
            XCTAssertTrue(choice.wait(for: \.isSelected, toEqual: true, timeout: 10))
            XCTAssertFalse(selected.isSelected)
            selected = choice
        }
        closeAppearance(in: app)
        openAppearance(in: app)
        XCTAssertTrue(selected.isSelected)
    }

    @MainActor
    func testDateHeadersAndThumbnails() throws {
        let app = try launchLibrary(illustrated: true)
        XCTAssertTrue(app.staticTexts["Today"].wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertTrue(app.staticTexts["Yesterday"].wait(for: \.isHittable, toEqual: true, timeout: 10))
        let thumbnail = app.descendants(matching: .any)["story-row-with-thumbnail"].firstMatch
        XCTAssertFalse(thumbnail.exists)
        attachScreenshot(in: app, name: "iPad mini Portrait Black dates")
        let baseline = verifyMainActorResponsive(in: app, context: "with date headers", freshWindow: true)
        app.buttons["story-more"].tap()
        tapMenuAction("Show thumbnails", in: app)
        XCTAssertTrue(thumbnail.waitForExistence(timeout: 10), app.debugDescription)
        verifyMainActorResponsive(in: app, context: "with dates and thumbnails", minimumSamples: baseline + 2)
        attachScreenshot(in: app, name: "iPad mini Portrait Black thumbnails")
        app.buttons["story-more"].tap()
        tapMenuAction("Show thumbnails", in: app)
        XCTAssertTrue(thumbnail.waitForNonExistence(timeout: 10))
    }

    @MainActor
    func testRotatePortraitListBeforeOpeningAnArticle() throws {
        let app = try launchLibrary()
        XCTAssertFalse(app.staticTexts["Select an article"].exists)
        XCUIDevice.shared.orientation = .landscapeLeft
        let reader = app.staticTexts["Select an article"]
        XCTAssertTrue(reader.wait(for: \.isHittable, toEqual: true, timeout: 15))
        let list = app.segmentedControls["story-filter"]
        XCTAssertTrue(list.buttons["All"].wait(for: \.isHittable, toEqual: true, timeout: 15))
        XCTAssertLessThan(list.frame.minX, app.windows.firstMatch.frame.minX + 150)
        XCTAssertLessThan(list.frame.maxX, reader.frame.midX)
        let settings = app.buttons["library-settings"]
        XCTAssertFalse(settings.exists && settings.isHittable)
    }

    @MainActor
    func testPortraitSidebarIsNotSavedAsTheReadingLayout() throws {
        let app = try launchLibrary(twoFolders: true)
        openHarbor(in: app)
        let focus = app.buttons["reader-focus"]
        XCTAssertTrue(focus.wait(for: \.label, toEqual: "Exit Focus", timeout: 15))
        focus.tap()
        XCTAssertTrue(focus.wait(for: \.label, toEqual: "Focus", timeout: 10))
        showSidebar(in: app)
        let folder = app.buttons["Design"]
        XCTAssertTrue(folder.wait(for: \.isHittable, toEqual: true, timeout: 15))
        folder.tap()
        XCTAssertTrue(app.staticTexts["story-list-title"].wait(for: \.label, toEqual: "Design", timeout: 10))
        waitForLibrary(in: app)
        openHarbor(in: app)
        // Opening an article restores the saved reading layout, never the sidebar overlay.
        let settings = app.buttons["library-settings"]
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: false, timeout: 10), "The sidebar reopened with the article")
    }

    @MainActor
    func testReadFilterKeepsTheReaderOpen() throws {
        let app = try launchLibrary(landscape: true)
        openHarbor(in: app)
        let before = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1)
        let filter = app.segmentedControls["story-filter"]
        filter.buttons["Unread"].tap()
        let inlet = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Mapping the northern inlet")).firstMatch
        XCTAssertTrue(inlet.waitForExistence(timeout: 15))
        XCTAssertTrue(harborStory(in: app, containing: ", Read,").exists)
        app.buttons["story-more"].tap()
        tapMenuAction("Show read articles only", in: app)
        let subtitle = app.staticTexts.matching(NSPredicate(format: "label MATCHES %@", ".*[0-9][+]? read")).firstMatch
        XCTAssertTrue(subtitle.waitForExistence(timeout: 10))
        filter.buttons["All"].tap()
        waitForLibrary(in: app)
        let after = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1)
        XCTAssertEqual(before[6], after[6], "Filter changes should keep the same WebKit document")
    }

    @MainActor
    func testLandscapeColumnBars() throws {
        let app = try launchLibrary(landscape: true)
        openHarbor(in: app)
        checkListBar(in: app)
        checkArticleBar(in: app)
        attachScreenshot(in: app, name: "iPad mini Landscape Light two columns")
        showSidebar(in: app)
        XCTAssertEqual(app.buttons["reader-appearance"].frame.midY, app.buttons["story-search"].frame.midY, accuracy: 5)
        let settings = app.buttons["library-settings"]
        XCTAssertEqual(settings.frame.midY, app.buttons["story-search"].frame.midY, accuracy: 5)
        XCTAssertTrue(app.buttons["library-refresh"].isHittable)
        attachScreenshot(in: app, name: "iPad mini Landscape Light three columns")
    }

    @MainActor
    func testFilterChangesSidebarAndRestoresHiddenSources() throws {
        let app = try launchLibrary(landscape: true)
        let afterLaunch = verifyMainActorResponsive(in: app, context: "after landscape launch", freshWindow: true)
        showSidebar(in: app)
        _ = verifyMainActorResponsive(in: app, context: "after opening the sidebar",
                                      minimumSamples: afterLaunch + 2)
        let filter = app.segmentedControls["story-filter"]
        // A first-match lookup across every type faults in each node's AX attributes.
        let stream = app.buttons.matching(identifier: "library-stream").element
        let hidden = app.buttons["library-show-all"]
        let empty = app.buttons["Harbor Review"]
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        filter.buttons["Unread"].tap()
        XCTAssertTrue(stream.wait(for: \.label, toEqual: "Unread", timeout: 10))
        XCTAssertTrue(empty.waitForNonExistence(timeout: 10))
        XCTAssertFalse(hidden.exists)
        XCTAssertFalse(app.staticTexts["library-empty-sources"].exists)
        XCTAssertTrue(app.buttons["Tidewatch"].exists)
        filter.buttons["Starred"].tap()
        XCTAssertTrue(stream.wait(for: \.label, toEqual: "Starred", timeout: 10))
        XCTAssertTrue(app.buttons["Tidewatch"].waitForNonExistence(timeout: 10))
        XCTAssertFalse(hidden.exists)
        filter.buttons["All"].tap()
        XCTAssertTrue(filter.buttons["All"].wait(for: \.isSelected, toEqual: true, timeout: 10))
        XCTAssertEqual(stream.label, "All")
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        XCTAssertFalse(hidden.exists)
    }

    @MainActor
    func testEmptyUnreadSidebarShowsOneCount() throws {
        let app = try launchLibrary(landscape: true, emptyUnread: true)
        app.segmentedControls["story-filter"].buttons["Unread"].tap()
        showSidebar(in: app)
        let empty = app.staticTexts["library-empty-sources"]
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        XCTAssertEqual(empty.label, "0 unread")
        XCTAssertFalse(app.buttons["library-show-all"].exists)
        XCTAssertFalse(app.buttons["Design"].exists)
    }

    @MainActor
    func testNextFolderOpensItsFirstArticleAndStopsAtTheEnd() throws {
        let app = try launchLibrary(landscape: true, twoFolders: true)
        showSidebar(in: app)
        let folder = app.buttons["Design"]
        XCTAssertTrue(folder.wait(for: \.isHittable, toEqual: true, timeout: 15))
        folder.tap()
        let title = app.staticTexts["story-list-title"]
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Design", timeout: 10))
        XCTAssertTrue(folder.wait(for: \.isSelected, toEqual: true, timeout: 10))
        waitForLibrary(in: app)
        openHarbor(in: app)
        let web = app.webViews.firstMatch
        let footer = web.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "Next folder · Tech", "Tide tables for the harbor"
        )).firstMatch
        for _ in 0..<10 {
            if footer.isHittable { break }
            web.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(footer.wait(for: \.isHittable, toEqual: true, timeout: 15))
        footer.tap()
        XCTAssertTrue(web.staticTexts["Tide tables for the harbor"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["Previous article"].isEnabled)
        XCTAssertFalse(app.buttons["Next article"].isEnabled)
        XCTAssertTrue(title.wait(for: \.label, toEqual: "Tech", timeout: 10))
        XCTAssertTrue(app.buttons["Tech"].wait(for: \.isSelected, toEqual: true, timeout: 10))
        XCTAssertFalse(folder.isSelected)
    }

    @MainActor
    func testSearchAppearsOnRequestAndDisappearsOnCancel() throws {
        let app = try launchLibrary(illustrated: true)
        let field = openSearch(in: app)
        field.typeText("fjksmo")
        XCTAssertEqual(field.value as? String, "fjksmo")
        XCTAssertTrue(app.staticTexts["Today"].waitForNonExistence(timeout: 10))
        let source = app.staticTexts["story-list-test-source"]
        XCTAssertTrue(source.wait(for: \.label, toEqual: "Live stories ready", timeout: 15))
        XCTAssertEqual(field.value as? String, "fjksmo")
        cancelSearch(in: app)
        XCTAssertTrue(app.staticTexts["Today"].waitForExistence(timeout: 10))
    }

    @MainActor
    private func openSearch(in app: XCUIApplication) -> XCUIElement {
        let field = app.searchFields.firstMatch
        XCTAssertFalse(field.exists)
        app.buttons["story-search"].tap()
        XCTAssertTrue(field.wait(for: \.isHittable, toEqual: true, timeout: 10))
        // A fresh simulator shows the slide-to-type introduction on the first software keyboard.
        let proceed = app.otherElements["UIContinuousPathIntroductionView"].buttons["Continue"]
        if proceed.exists && proceed.isHittable { proceed.tap() }
        return field
    }

    @MainActor
    private func cancelSearch(in app: XCUIApplication) {
        let field = app.searchFields.firstMatch
        let cancel = app.buttons["story-cancel-search"]
        XCTAssertTrue(cancel.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        XCTAssertEqual(cancel.label, "Cancel")
        cancel.tap()
        XCTAssertTrue(field.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["story-search"].wait(for: \.isHittable, toEqual: true, timeout: 10))
    }

    @MainActor
    func testCancellingSearchKeepsTheScrolledList() throws {
        let app = try launchLibrary(longList: true)
        let last = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "Survey number 20,")).firstMatch
        let first = harborStory(in: app, containing: ", Unread,")
        for _ in 0..<4 {
            if last.exists && last.isHittable { break }
            app.swipeUp()
        }
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertFalse(first.exists && first.isHittable)
        _ = openSearch(in: app)
        cancelSearch(in: app)
        XCTAssertTrue(last.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        XCTAssertFalse(first.exists && first.isHittable)
    }

    @MainActor
    private func verifyPreviousButton(in app: XCUIApplication) {
        tapArticleButton("Next article", in: app)
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Tide tables for the harbor"].waitForExistence(timeout: 30))
        tapArticleButton("Previous article", in: app)
        XCTAssertTrue(web.staticTexts["A map of the harbor"].waitForExistence(timeout: 30))
    }

    @MainActor
    func testUnreadFilterAndRowActions() throws {
        let app = try launchLibrary(landscape: true, harborRead: true)
        verifyUnreadFilter(in: app)
    }
}

final class ReaderLayoutTests: LibraryTestCase {
    @MainActor
    func testPortraitBlackReader() throws {
        let app = try launchLibrary(connect: true)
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

        verifyColumns(in: app, width: 744, orientation: "Portrait", appearance: "Black")
        openSettings(in: app)
        XCTAssertTrue(app.staticTexts[message].exists)
        verifyDownload(in: app)
        let disconnect = app.buttons["Disconnect"]
        if !disconnect.exists || !disconnect.isHittable { app.swipeUp() }
        XCTAssertTrue(disconnect.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        closeSettings(in: app)
        openHarbor(in: app)
        let web = app.webViews.firstMatch
        let story = harborStory(in: app, containing: ", Read,")
        XCTAssertFalse(story.exists && story.isHittable)
        XCTAssertTrue(web.staticTexts["Coastal surveys"].exists)
        verifyReadButton(in: app)

        web.swipeUp(velocity: .slow)
        _ = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1, scrolled: true)
        tapArticleButton("Next article", in: app)
        XCTAssertTrue(web.staticTexts["Tide tables for the harbor"].waitForExistence(timeout: 30))
        XCTAssertFalse(story.exists && story.isHittable)
        tapArticleButton("Previous article", in: app)
        XCTAssertTrue(web.staticTexts["A map of the harbor"].waitForExistence(timeout: 30))
        _ = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1, scrolled: true)
        web.swipeDown(velocity: .fast)
        _ = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1, scrolled: false)
        exitFocus(in: app)
        let before = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1)
        let start = story.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: 300)))
        XCTAssertTrue(app.buttons["story-more"].wait(for: \.isHittable, toEqual: true, timeout: 15))
        let refreshed = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1)
        XCTAssertEqual(refreshed[6], before[6], "Pull to refresh should keep the open WebKit document")
    }

    @MainActor
    func testPortraitAppearanceAndSharing() throws {
        let app = try launchLibrary()
        openHarbor(in: app)
        verifyPresentations(in: app)
        exitFocus(in: app)
        XCTAssertTrue(app.segmentedControls["story-filter"].buttons["All"].isSelected)
    }

    @MainActor
    func testOfflineReadAndReplay() throws {
        let app = try launchLibrary()
        openSettings(in: app)
        verifyDownload(in: app)
        closeSettings(in: app)
        openHarbor(in: app)
        exitFocus(in: app)
        try verifyOfflineRead(in: app)
        relaunchLandscape(in: app)
        XCTAssertFalse(app.alerts["No login required"].exists)
        openSettings(in: app)
        XCTAssertTrue(app.descendants(matching: .any)["offline-pending-count"].firstMatch.waitForNonExistence(timeout: 30))
        closeSettings(in: app)
        XCTAssertTrue(harborStory(in: app, containing: ", Read,").waitForExistence(timeout: 15))
    }

    @MainActor
    func testReadingProgressFollowsScrollAndFullArticle() throws {
        let app = try launchLibrary()
        openHarbor(in: app)
        let web = app.webViews.firstMatch
        _ = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1, scrolled: false)
        let progress = app.descendants(matching: .any)["reader-progress"].firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 10))
        XCTAssertEqual(progress.value as? String, "0%")
        web.swipeUp(velocity: .slow)
        _ = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1, scrolled: true)
        let percent = try XCTUnwrap(progress.value as? String)
        XCTAssertGreaterThan(try XCTUnwrap(Int(percent.dropLast())), 0)

        app.buttons["reader-full-article"].tap()
        XCTAssertTrue(web.staticTexts["New soundings at West Pier"].waitForExistence(timeout: 20))
        let reset = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND value == %@", "reader-progress", "0%"
        )).firstMatch
        XCTAssertTrue(reset.waitForExistence(timeout: 10))
    }

    @MainActor
    func testUpNextRowOpensNextArticle() throws {
        let app = try launchLibrary(landscape: true)
        openHarbor(in: app)
        let web = app.webViews.firstMatch
        let row = scrollToUpNext(in: web)
        XCTAssertGreaterThanOrEqual(row.frame.height, 44)
        attachScreenshot(in: app, name: "iPad mini Landscape Light Up next")
        row.tap()
        XCTAssertTrue(web.staticTexts["The new tide tables show when both channels are open to small boats."]
            .waitForExistence(timeout: 20))
    }

    @MainActor
    func testArticleChipsRevealFirstHighlight() throws {
        let app = try launchLibrary(landscape: true, illustrated: true)
        openHarbor(in: app)
        let web = app.webViews.firstMatch
        let state = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1,
                                      scrolled: false, passageVisible: false)
        XCTAssertTrue(web.staticTexts["Coastal surveys"].exists)
        let chip = web.buttons["1 highlight"]
        XCTAssertTrue(chip.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertGreaterThanOrEqual(chip.frame.height, 44)
        let chart = web.descendants(matching: .any)["Harbor chart"].firstMatch
        XCTAssertTrue(chart.waitForExistence(timeout: 10))
        let width = try XCTUnwrap(Double(state[13].replacingOccurrences(of: "px", with: "")))
        XCTAssertEqual(Double(chart.frame.width), width, accuracy: 3)
        attachScreenshot(in: app, name: "iPad mini Landscape Light chips and lead image")
        chip.tap()
        _ = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1,
                              scrolled: true, passageVisible: true)
    }

    @MainActor
    func testLandscapeLightReaderAndWidths() throws {
        let app = try launchLibrary(landscape: true)
        verifyColumns(in: app, width: 1133, orientation: "Landscape", appearance: "Light")
        openHarbor(in: app)
        enterFocus(in: app)
        let story = harborStory(in: app, containing: ", Read,")
        XCTAssertFalse(story.exists && story.isHittable)
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["A map of the harbor"].waitForExistence(timeout: 60))
        attachScreenshot(in: app, name: "iPad mini Landscape Light reader in Focus")
        exitFocus(in: app)
        try verifyWidths(in: app)
        verifyContinueReading(in: app)
    }
}

final class ReaderHighlightTests: LibraryTestCase {
    @MainActor
    func testTitleOpensOriginalInBrowser() throws {
        let app = try launchLibrary()
        openHarbor(in: app)
        let original = app.webViews.firstMatch.buttons["Open original article"]
        XCTAssertTrue(original.wait(for: \.isHittable, toEqual: true, timeout: 15))
        original.tap()
        XCTAssertTrue(app.otherElements["TopBrowserBar"].waitForExistence(timeout: 60))
    }

    @MainActor
    func testHighlightLinksOpenSafari() throws {
        let app = try launchLibrary()
        openHarbor(in: app)
        try verifyLinkInsideHighlight(in: app)
    }

    @MainActor
    func testHighlightsAndFullArticle() throws {
        let app = try launchLibrary()
        openHarbor(in: app)
        exitFocus(in: app)
        let queuedClientID = try verifyAppearanceAndCreateHighlight(in: app)
        attachScreenshot(in: app, name: "iPad mini Portrait Black highlights")
        relaunchLandscape(in: app)
        openHarbor(in: app)
        // The text size persists locally. The fixture server still supplies Literata.
        let restored = try waitForReader(in: app, size: "20px", font: "Literata Variable", highlights: 2,
                                         viewportWidth: Int(app.webViews.firstMatch.frame.width.rounded()))
        let replayed = app.staticTexts["reader-test-client-id"]
        XCTAssertTrue(replayed.waitForExistence(timeout: 15))
        XCTAssertEqual(replayed.label, queuedClientID, "Expected replay with the same clientId")
        try verifyRemoveAndUndo(in: app, state: restored)
        attachScreenshot(in: app, name: "iPad mini Landscape Light highlights")
        try verifyFullArticle(in: app)
    }
}

final class HighlightActionTests: LibraryTestCase {
    @MainActor
    private func tapHighlight(in app: XCUIApplication) throws {
        let web = app.webViews.firstMatch
        let state = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1,
                                      scrolled: false, viewportWidth: Int(web.frame.width.rounded()))
        try coordinate(in: web, x: state[11], y: state[12]).tap()
        XCTAssertTrue(app.menuItems["Add note"].wait(for: \.isHittable, toEqual: true, timeout: 20), app.debugDescription)
    }

    @MainActor
    func testAddNoteAndOpenMarkerInBlackReader() throws {
        let app = try launchLibrary()
        openHarbor(in: app)
        try tapHighlight(in: app)
        XCTAssertFalse(app.menuItems["Discuss"].exists)
        XCTAssertFalse(app.menuItems["Create Kirby note"].exists)
        app.menuItems["Add note"].tap()
        let editor = app.textViews["highlight-note"]
        XCTAssertTrue(editor.wait(for: \.isHittable, toEqual: true, timeout: 15))
        editor.tap()
        editor.typeText("Compare both surveys.\nCheck the ferry route.")
        let save = app.buttons["save-highlight-note"]
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        save.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 15))
        let marker = app.webViews.firstMatch.buttons["Edit note"]
        XCTAssertTrue(marker.wait(for: \.isHittable, toEqual: true, timeout: 20), app.debugDescription)
        XCTAssertTrue(app.webViews.firstMatch.buttons["1 highlight, 1 note"].waitForExistence(timeout: 10))
        let web = app.webViews.firstMatch
        let start = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75))
        start.press(forDuration: 0.05, thenDragTo: start.withOffset(CGVector(dx: 0, dy: -45)),
                    withVelocity: .slow, thenHoldForDuration: 0.1)
        _ = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1, scrolled: true)
        XCTAssertTrue(marker.isHittable)
        XCTAssertTrue(web.buttons["1 highlight, 1 note"].isHittable)
        attachScreenshot(in: app, name: "iPad mini Portrait Black header progress and noted highlight")
        marker.tap()
        XCTAssertTrue(editor.wait(for: \.isHittable, toEqual: true, timeout: 15))
        XCTAssertTrue((editor.value as? String)?.contains("ferry route") == true)
        attachScreenshot(in: app, name: "iPad mini Portrait Black note editor")
    }

    @MainActor
    func testEditFromHighlightsInLightLandscape() throws {
        let app = try launchLibrary(landscape: true, features: true)
        showSidebar(in: app)
        app.buttons["sidebar-highlights"].tap()
        let row = app.buttons["library-highlight-88"]
        XCTAssertTrue(row.wait(for: \.isHittable, toEqual: true, timeout: 20))
        row.press(forDuration: 1)
        tapMenuAction("Edit note", in: app)
        let editor = app.textViews["highlight-note"]
        XCTAssertTrue(editor.wait(for: \.isHittable, toEqual: true, timeout: 15))
        XCTAssertEqual(editor.value as? String, "Check the original ferry route.")
        editor.tap()
        editor.typeText(" Compare charts.")
        let save = app.buttons["save-highlight-note"]
        XCTAssertTrue(save.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        save.tap()
        XCTAssertTrue(editor.waitForNonExistence(timeout: 15))
        let edited = app.buttons.matching(NSPredicate(format: "identifier == %@ AND label CONTAINS[c] %@",
                                                      "library-highlight-88", "Compare charts")).firstMatch
        XCTAssertTrue(edited.wait(for: \.isHittable, toEqual: true, timeout: 15), app.debugDescription)
        attachScreenshot(in: app, name: "iPad mini Landscape Light Highlights with notes")
    }

    @MainActor
    func testExportHighlightsOffersMarkdownInShareSheet() throws {
        let app = try launchLibrary(features: true)
        showSidebar(in: app)
        app.buttons["sidebar-highlights"].tap()
        let export = app.buttons["export-highlights"]
        XCTAssertTrue(export.wait(for: \.isEnabled, toEqual: true, timeout: 20))
        export.tap()
        let copy = app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ OR identifier == %@", "Copy", "com.apple.UIKit.activity.CopyToPasteboard"
        )).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 60), app.debugDescription)
        let file = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND label BEGINSWITH %@", "paper-highlights.md", "# Tide tables for the harbor"
        )).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10), app.debugDescription)
    }

    @MainActor
    func testConfiguredKirbyFromSelection() throws {
        let app = try launchLibrary(kirby: true, discussion: true)
        openHarbor(in: app)
        try selectReaderWord(in: app, size: "19px", font: "Literata Variable")
        _ = selectionAction("Highlight", in: app)
        _ = selectionAction("Note", in: app)
        _ = selectionAction("Discuss", in: app)
        let action = selectionAction("Create Kirby note", in: app)
        action.tap()
        XCTAssertTrue(app.staticTexts["Kirby note draft created"].waitForExistence(timeout: 15))
    }

    @MainActor
    func testConfiguredDiscussionOnHighlight() throws {
        let app = try launchLibrary(discussion: true)
        openHarbor(in: app)
        try tapHighlight(in: app)
        XCTAssertFalse(app.menuItems["Create Kirby note"].exists)
        tapMenuAction("Discuss", in: app)
        XCTAssertTrue(app.buttons["Send"].waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(app.staticTexts["puts both on the same chart"].exists)
    }

    @MainActor
    func testConfiguredActionsHiddenAfterOfflineRelaunch() throws {
        let app = try launchLibrary(kirby: true, discussion: true)
        openHarbor(in: app)
        _ = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1)
        try relaunchOffline(in: app)
        openHarbor(in: app)
        try tapHighlight(in: app)
        XCTAssertFalse(app.menuItems["Discuss"].exists)
        XCTAssertFalse(app.menuItems["Create Kirby note"].exists)
    }
}

final class LibraryFeatureUITests: LibraryTestCase {
    @MainActor
    func testPortraitBlackHighlightsLibrary() throws {
        let app = try launchLibrary(features: true)
        showSidebar(in: app)
        app.buttons["sidebar-highlights"].tap()
        let highlight = app.buttons["library-highlight-88"]
        XCTAssertTrue(highlight.wait(for: \.isHittable, toEqual: true, timeout: 15), app.debugDescription)
        XCTAssertTrue(highlight.label.hasPrefix("Past surveys will stay in the harbor office."))
        XCTAssertTrue(highlight.label.contains("Check the original ferry route."))
        let window = app.windows.firstMatch.frame
        XCTAssertGreaterThanOrEqual(highlight.frame.width, window.width - 52)
        let search = app.textFields["highlight-search"]
        XCTAssertTrue(search.wait(for: \.isHittable, toEqual: true, timeout: 10))
        XCTAssertGreaterThan(search.frame.midY, window.maxY - 100)
        attachScreenshot(in: app, name: "iPad mini Portrait Black Highlights library")

        highlight.tap()
        XCTAssertTrue(app.webViews["article-web-view"].waitForExistence(timeout: 60), app.debugDescription)
        _ = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 2,
                              scrolled: true, passageVisible: true)
        XCTAssertGreaterThan(app.buttons["reader-appearance"].frame.midY, app.windows.firstMatch.frame.maxY - 100)
        attachScreenshot(in: app, name: "iPad mini Portrait Black passage after highlight jump")
    }

    @MainActor
    func testLandscapeLightBriefing() throws {
        let app = try launchLibrary(landscape: true, features: true)
        showSidebar(in: app)
        app.buttons["sidebar-briefings"].tap()
        let briefing = app.buttons["library-briefing-synthetic-morning"]
        XCTAssertTrue(briefing.wait(for: \.isHittable, toEqual: true, timeout: 15), app.debugDescription)
        XCTAssertTrue(briefing.label.contains("1 unread"))
        briefing.tap()
        let web = app.webViews.firstMatch
        XCTAssertTrue(web.staticTexts["Morning briefing"].waitForExistence(timeout: 20), app.debugDescription)
        XCTAssertTrue(web.staticTexts["The survey crew released a new chart of the harbor."].exists)
        XCTAssertTrue(web.links["Tide tables for the harbor"].waitForExistence(timeout: 10))
        attachScreenshot(in: app, name: "iPad mini Landscape Light Briefing source rows")

        let mark = app.buttons["Mark briefing read"]
        let appearance = app.buttons["reader-appearance"]
        XCTAssertEqual(mark.frame.midY, appearance.frame.midY, accuracy: 4)
        let barWidth = min(560, web.frame.width - 12)
        let barMinX = web.frame.minX + (web.frame.width - barWidth) / 2
        let slot = barWidth / 7
        XCTAssertEqual(mark.frame.midX, barMinX + slot * 0.5, accuracy: 8)
        XCTAssertEqual(appearance.frame.midX, barMinX + slot * 3.5, accuracy: 8)
        openAppearance(in: app)
        closeAppearance(in: app)

        let source = web.links["Making a map of the harbor"]
        if !source.isHittable { web.swipeUp(velocity: .slow) }
        XCTAssertTrue(source.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        source.tap()
        let article = app.webViews["article-web-view"]
        XCTAssertTrue(article.staticTexts["A map of the harbor"].waitForExistence(timeout: 90),
                      "Expected the source article to finish loading in its reader")
    }
}

class LibraryTestCase: XCTestCase {
    override func setUp() {
        super.setUp()
        executionTimeAllowance = 360
        continueAfterFailure = false
    }

    @MainActor
    func launchLibrary(landscape: Bool = false, connect: Bool = false, harborRead: Bool = false,
                       longList: Bool = false, features: Bool = false, illustrated: Bool = false,
                       kirby: Bool = false, discussion: Bool = false,
                       emptyUnread: Bool = false, twoFolders: Bool = false) throws -> XCUIApplication {
        var entries = try fixture("entries")
        // The filter test returns to a previously read story after switching streams.
        if harborRead {
            entries = entries.replacingOccurrences(of: #""read": false"#, with: #""read": true"#)
        }
        let icon = try XCTUnwrap(UIImage(systemName: "map.fill")?.withTintColor(.systemTeal, renderingMode: .alwaysOriginal).pngData())
        var fixtures = [
            "/feed-icons/" + String(repeating: "a", count: 64) + ".png": icon.base64EncodedString(),
            "/api/status": #"{"kirbyConfigured":\#(kirby),"discussionConfigured":\#(discussion),"apiVersion":1,"auth":{"enabled":false,"bearerTokens":true,"pkceDeviceFlow":true}}"#,
            "/api/navigation": try fixture("navigation"),
            "/api/views/counts": #"{"11":{"count":2,"capped":false}}"#,
            "/api/settings/reading": #"{"revision":1,"generation":0,"values":{"font":{"value":"literata","revision":1,"token":"00000000000000000000000000000001"}}}"#,
            "PATCH /api/settings/reading": #"{"revision":2,"generation":0,"values":{"font":{"value":"newsreader","revision":2,"token":"00000000000000000000000000000002"}},"appliedTokens":{"font":"00000000000000000000000000000002"}}"#,
            "PATCH /api/settings/reading:lineHeight": #"{"revision":3,"generation":0,"values":{"font":{"value":"newsreader","revision":2,"token":"00000000000000000000000000000002"},"lineHeight":{"value":"1.8","revision":3,"token":"00000000000000000000000000000003"}},"appliedTokens":{"lineHeight":"00000000000000000000000000000003"}}"#,
            "/api/annotations:synthetic-entry-12": try fixture("annotations-harbor"),
            "/api/annotations:synthetic-entry-11": #"{"items":[],"parents":{},"next":null}"#,
            "POST /api/notes": #"{"ok":true,"result":{"panelUrl":"https://example.test/panel/draft"}}"#,
            "/api/discussion": #"{"enabled":true,"provider":{"provider":"codex","model":"fixture"},"discussion":null}"#,
            "POST /api/discussion": #"{"entryId":"synthetic-entry-12","revision":1,"messages":[],"source":{"title":"Making a map of the harbor","warning":"","paragraphs":[],"kind":"feed"}}"#,
            "PATCH /api/annotations/90 status": "503",
            "PATCH /api/annotations/90": #"{"error":"Fixture server unavailable."}"#,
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
        if illustrated {
            let url = "https://notes.example.org/chart.png"
            let now = Date.now
            let today = max(now.addingTimeInterval(-420), Calendar.current.startOfDay(for: now))
            let yesterday = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -1, to: today))
            func illustratedPage(_ key: String, date: Date) throws -> String {
                let json = try XCTUnwrap(fixtures[key])
                let dated = json.replacingOccurrences(of: "1789041600000", with: String(Int64(date.timeIntervalSince1970 * 1000)))
                let field = #""thumbnailUrl": """#
                return dated.replacingOccurrences(of: field, with: #""thumbnailUrl": "\#(url)""#, range: dated.range(of: field))
            }
            fixtures["/api/entries"] = try illustratedPage("/api/entries", date: today)
            fixtures["/api/entries:next"] = try illustratedPage("/api/entries:next", date: yesterday)
            let article = "/api/entries/item:synthetic-entry-12"
            fixtures[article] = try illustratedPage(article, date: today)
            let library = try JSONSerialization.jsonObject(with: Data(fixture("highlight-library").utf8))
            let items = try XCTUnwrap((library as? [String: Any])?["items"] as? [[String: Any]])
            let target = try XCTUnwrap(items.first { $0["id"] as? Int == 88 })
            let data = try JSONSerialization.data(withJSONObject: ["items": [target]])
            fixtures["/api/annotations:synthetic-entry-12"] = String(decoding: data, as: UTF8.self)
            let chart = UIGraphicsImageRenderer(size: CGSize(width: 64, height: 64)).pngData { drawing in
                UIColor(red: 0.41, green: 0.59, blue: 0.62, alpha: 1).setFill()
                drawing.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
                let coast = UIBezierPath()
                coast.move(to: .zero)
                coast.addLine(to: CGPoint(x: 52, y: 0))
                coast.addCurve(to: CGPoint(x: 14, y: 64), controlPoint1: CGPoint(x: 42, y: 32),
                               controlPoint2: CGPoint(x: 6, y: 12))
                coast.addLine(to: CGPoint(x: 0, y: 64))
                coast.close()
                UIColor(red: 0.51, green: 0.59, blue: 0.45, alpha: 1).setFill()
                coast.fill()
                UIColor(red: 0.88, green: 0.81, blue: 0.62, alpha: 1).setStroke()
                coast.lineWidth = 4
                coast.stroke()
                UIColor.white.setFill()
                UIBezierPath(ovalIn: CGRect(x: 31, y: 36, width: 6, height: 6)).fill()
            }
            fixtures["/chart.png"] = chart.base64EncodedString()
            fixtures["lead:" + url] = """
            <svg viewBox="0 0 720 240" width="100%" role="img" aria-label="Harbor chart">
              <rect width="720" height="240" fill="#69969f"/>
              <path fill="#94b7b9" d="M0 0H488Q475 70 353 95T236 240H0ZM720 78Q599 90 524 240H720Z"/>
              <path fill="#e1cf9f" d="M0 0H431L382 49 258 91 187 154 184 207 138 240H0ZM720 124L670 143 578 240H720Z"/>
              <path fill="#819674" d="M0 0H400L353 43 213 98 155 167 144 208 97 240H0ZM720 155L678 167 605 240H720Z"/>
              <g fill="none" stroke="#fff4d8" stroke-width="2">
                <path d="M0 76L146 77 218 29 240 0M56 240L122 153 146 77 138 0M0 157L122 153 174 180"/>
                <path stroke-dasharray="9 7" d="M213 147L371 131 519 64 720 54"/>
                <path d="M295 240Q377 154 523 123T691 0M357 240Q401 198 482 173T720 37" opacity=".55"/>
              </g>
              <circle cx="371" cy="131" r="6" fill="#ba4e34" stroke="white" stroke-width="2"/>
            </svg>
            """
        }
        if longList {
            let data = Data(try XCTUnwrap(fixtures["/api/entries:next"]).utf8)
            var page = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
            var rows = try XCTUnwrap(page["items"] as? [[String: Any]])
            let sample = try XCTUnwrap(rows.last)
            for number in 1...20 {
                var row = sample
                row["id"] = "survey-\(number)"
                row["displayTitle"] = "Survey number \(number)"
                rows.append(row)
            }
            page["items"] = rows
            fixtures["/api/entries:next"] = String(decoding: try JSONSerialization.data(withJSONObject: page), as: UTF8.self)
        }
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
        if features {
            let highlights = try fixture("highlight-library")
            let article = try fixture("article-harbor").replacingOccurrences(
                of: #""kind": "article","#,
                with: #""kind": "article", "readingPosition": 0.04, "lastReadAt": "2026-09-11T12:00:00.000Z","#
            )
            fixtures["/api/entries/item:synthetic-entry-12"] = article
            fixtures["/api/annotations"] = highlights
            fixtures["/api/annotations:synthetic-entry-12"] = highlights
            fixtures["/api/briefings"] = try fixture("briefing-list")
            fixtures["/api/briefings/synthetic-morning"] = try fixture("briefing-morning")
            fixtures["/api/pulse"] = try fixture("pulse")
            fixtures["POST /api/pulse/visit"] = #"{"ok":true}"#
            fixtures["POST /api/pulse/choice"] = #"{"ok":true}"#
            fixtures["POST /api/pulse/briefing-settings"] = #"{"ok":true}"#
            fixtures["POST /api/pulse/feedback"] = #"{"id":"fb-1","action":"not_same","clusterId":"collection-harbor-chart","entryId":"synthetic-entry-12","targetClusterId":"","createdAt":"2026-09-11T06:00:00.000Z"}"#
            fixtures["DELETE /api/pulse/feedback/fb-1"] = #"{"ok":true}"#
        }
        if emptyUnread {
            fixtures["/api/navigation"] = try fixture("navigation")
                .replacingOccurrences(of: #""unread": \d+"#, with: #""unread": 0"#, options: .regularExpression)
            fixtures["/api/entries:unread"] = #"{"items":[],"continuation":""}"#
        }
        if twoFolders {
            fixtures["/api/navigation"] = """
            {"unread":1,"starred":1,"folders":[
              {"id":"design","title":"Design","unread":1,"feeds":[{"id":"local:feed:7","title":"Field Notes","url":"","unread":1}]},
              {"id":"tech","title":"Tech","unread":0,"feeds":[{"id":"local:feed:9","title":"Tidewatch","url":"","unread":0}]}
            ],"uncategorized":[],"savedViews":[]}
            """
            let data = Data(entries.utf8)
            let page = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [String: Any])
            var rows = try XCTUnwrap(page["items"] as? [[String: Any]])
            rows[1]["feedId"] = "local:feed:9"
            for (index, id) in ["design", "tech"].enumerated() {
                let single: [String: Any] = ["items": [rows[index]], "continuation": "", "order": "newest"]
                let json = try JSONSerialization.data(withJSONObject: single)
                fixtures["/api/entries:category:\(id)"] = String(decoding: json, as: UTF8.self)
            }
        }
        let fixtureJSON = String(decoding: try JSONEncoder().encode(fixtures), as: UTF8.self)
        let run = UUID().uuidString
        let app = XCUIApplication()
        app.launchEnvironment["PAPER_UI_FIXTURES"] = fixtureJSON
        app.launchEnvironment["PAPER_UI_FIXTURE_RUN"] = run
        // A -appearance launch override would prevent changing the theme by touch.
        app.launchEnvironment["PAPER_UI_APPEARANCE"] = landscape ? "Light" : "Black"
        app.launchArguments = [connect ? "--clear-test-session" : "--start-test-session"]
        // Each initial launch clears the simulator-only session and opens an isolated temporary library.
        addTeardownBlock {
            await MainActor.run { XCUIApplication().terminate() }
        }

        XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
        app.launch()
        if !connect { waitForLibrary(in: app) }
        return app
    }

    @MainActor
    fileprivate func waitForLibrary(in app: XCUIApplication) {
        let all = app.segmentedControls["story-filter"].buttons["All"]
        XCTAssertTrue(all.wait(for: \.isSelected, toEqual: true, timeout: 30))
        let source = app.staticTexts["story-list-test-source"]
        XCTAssertTrue(source.wait(for: \.label, toEqual: "Live stories ready", timeout: 30),
                      "Expected the live first page")
    }

    @MainActor
    @discardableResult
    fileprivate func verifyMainActorResponsive(
        in app: XCUIApplication, context: String, minimumSamples: Int = 2,
        freshWindow: Bool = false, maxSelfAllowedMs: Int = 250, maxRecentAllowedMs: Int = 400
    ) -> Int {
        // Traced app work on @MainActor stays strictly <= 250ms (maxSelfAllowedMs).
        // `recent` includes full run-loop wake jitter on Intel CI simulators, which
        // measured up to 338ms in `idle` when `selfMax` was 16ms; 400ms sits just
        // above that CI noise floor while still catching real UI stalls.
        let probe = app.descendants(matching: .any)["main-actor-heartbeat"].firstMatch
        XCTAssertTrue(probe.waitForExistence(timeout: 5), "Expected DEBUG main-actor heartbeat probe \(context)")
        var targetSamples = minimumSamples
        if freshWindow, let initial = parseHeartbeat((probe.value as? String) ?? "") {
            targetSamples = max(minimumSamples, initial.samples + 8)
        }
        let earlier = (0..<targetSamples).map(String.init).joined(separator: "|")
        let ready = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND value BEGINSWITH %@ AND NOT (value MATCHES %@)",
            "main-actor-heartbeat", "samples=", "samples=(\(earlier)) .*"
        )).firstMatch
        XCTAssertTrue(ready.waitForExistence(timeout: 8), "Expected \(targetSamples) heartbeat samples \(context)")
        let raw = (probe.value as? String) ?? ""
        guard let latest = parseHeartbeat(raw) else {
            XCTFail("Missing heartbeat \(context)")
            return 0
        }
        XCTContext.runActivity(named: "Main actor heartbeat \(context): \(raw)") { _ in }
        XCTAssertGreaterThanOrEqual(latest.samples, targetSamples,
                                    "Expected at least \(targetSamples) heartbeat samples \(context); raw='\(raw)'")
        XCTAssertLessThanOrEqual(latest.selfMaxMs, maxSelfAllowedMs,
                                 "Main actor body evaluation stalled (\(latest.selfMaxMs)ms > \(maxSelfAllowedMs)ms in \(latest.selfPhase)) \(context); raw='\(raw)'")
        XCTAssertLessThanOrEqual(latest.recentMs, maxRecentAllowedMs,
                                 "Main actor stalled (\(latest.recentMs)ms > \(maxRecentAllowedMs)ms) \(context); raw='\(raw)'")
        return latest.samples
    }

    private func parseHeartbeat(_ raw: String) -> (
        samples: Int, maxMs: Int, phase: String, recentMs: Int, recentPhase: String,
        selfMaxMs: Int, selfPhase: String
    )? {
        var values: [String: String] = [:]
        for token in raw.split(separator: " ") {
            let parts = token.split(separator: "=", maxSplits: 1)
            if parts.count == 2 { values[String(parts[0])] = String(parts[1]) }
        }
        func ms(_ key: String) -> Int? {
            values[key].flatMap { Int($0.replacingOccurrences(of: "ms", with: "")) }
        }
        guard let samples = values["samples"].flatMap(Int.init),
              let maxMs = ms("max"),
              let phase = values["phase"],
              let recentMs = ms("recent"),
              let recentPhase = values["recentPhase"],
              let selfMaxMs = ms("selfMax"),
              let selfPhase = values["selfPhase"] else { return nil }
        return (samples, maxMs, phase, recentMs, recentPhase, selfMaxMs, selfPhase)
    }

    @MainActor
    fileprivate func relaunchLandscape(in app: XCUIApplication) {
        app.terminate()
        app.launchArguments = ["-appearance", "Light"]
        XCUIDevice.shared.orientation = .landscapeLeft
        app.launch()
        waitForLibrary(in: app)
    }

    @MainActor
    fileprivate func verifyDownload(in app: XCUIApplication) {
        let downloaded = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier == %@ AND value == %@", "offline-download-count", "1"
        )).firstMatch
        XCTAssertTrue(downloaded.waitForExistence(timeout: 30), "Expected one downloaded article")
    }

    @MainActor
    fileprivate func closeSettings(in app: XCUIApplication) {
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForNonExistence(timeout: 15))
    }

    @MainActor
    fileprivate func checkListBar(in app: XCUIApplication) {
        let control = app.segmentedControls["story-filter"]
        XCTAssertTrue(control.buttons["All"].wait(for: \.isHittable, toEqual: true, timeout: 10))
        let frame = control.frame
        XCTAssertGreaterThan(frame.midY, app.windows.firstMatch.frame.maxY - 100)
        XCTAssertEqual(control.buttons.allElementsBoundByIndex.map { $0.label }, ["Unread", "Starred", "All"])
        let mark = app.buttons["Mark all as read"].frame
        let search = app.buttons["story-search"].frame
        XCTAssertLessThan(mark.midX, frame.minX)
        XCTAssertGreaterThan(search.midX, frame.maxX)
        XCTAssertEqual(mark.midY, frame.midY, accuracy: 4)
        XCTAssertEqual(search.midY, frame.midY, accuracy: 4)
    }

    @MainActor
    fileprivate func checkArticleBar(in app: XCUIApplication) {
        verifyReadButton(in: app)
        let window = app.windows.firstMatch.frame
        let actions = ["Mark unread", "Unstar", "reader-full-article", "reader-appearance",
                       "Previous article", "Next article", "Share article"]
        XCTAssertFalse(app.buttons["Previous article"].isEnabled)
        let frames = actions.map { app.buttons[$0].frame }
        let spacing = (frames[6].midX - frames[0].midX) / CGFloat(actions.count - 1)
        for (index, frame) in frames.enumerated() {
            XCTAssertEqual(frame.midX, frames[0].midX + CGFloat(index) * spacing, accuracy: 5)
        }
        let barY = frames[0].midY
        XCTAssertGreaterThan(barY, window.maxY - 100)
        var x = CGFloat.zero
        for (name, frame) in zip(actions, frames) {
            XCTAssertTrue(window.contains(CGPoint(x: frame.midX, y: frame.midY)), name)
            XCTAssertGreaterThan(frame.midX, x, name)
            XCTAssertEqual(frame.midY, barY, accuracy: 4, name)
            x = frame.midX
        }
        XCTAssertLessThan(app.buttons["reader-focus"].frame.midY, 110)
        XCTAssertLessThan(app.buttons["reader-more"].frame.midY, 110)
    }

    @MainActor
    fileprivate func verifyPresentations(in app: XCUIApplication) {
        openAppearance(in: app)
        attachScreenshot(in: app, name: "iPad mini Portrait Black Appearance in Focus")
        closeAppearance(in: app)
        app.buttons["Share article"].tap()
        let copy = app.descendants(matching: .any).matching(NSPredicate(
            format: "label == %@ OR identifier == %@", "Copy", "com.apple.UIKit.activity.CopyToPasteboard"
        )).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 60), app.debugDescription)
        let close = app.buttons.matching(NSPredicate(format: "label == %@", "Close")).firstMatch
        if close.isHittable { close.tap() } else { copy.tap() }
        XCTAssertTrue(copy.waitForNonExistence(timeout: 15))
        XCTAssertTrue(app.buttons["reader-appearance"].wait(for: \.isHittable, toEqual: true, timeout: 15))
    }

    @MainActor
    fileprivate func verifyWidths(in app: XCUIApplication) throws {
        let appearance = app.buttons["reader-appearance"]
        let available = Double(app.webViews.firstMatch.frame.width) - 39
        var previous = 0.0
        for (title, percent) in [("Small", "76"), ("Medium", "84"), ("Large", "92"), ("Extra large", "100")] {
            if previous == 0 {
                openAppearance(in: app)
                attachScreenshot(in: app, name: "iPad mini Landscape Light Appearance")
            } else {
                appearance.tap()
            }
            let segment = app.segmentedControls.buttons[title]
            XCTAssertTrue(segment.waitForExistence(timeout: 10))
            segment.tap()
            closeAppearance(in: app)
            let resized = app.staticTexts.matching(NSPredicate(
                format: "identifier == %@ AND label ENDSWITH %@", "reader-test-state", " | " + percent
            )).firstMatch
            let matched = resized.waitForExistence(timeout: 15)
            let label = try XCTUnwrap(matched ? resized.label : nil, "Expected column width \(percent)%")
            let values = label.components(separatedBy: " | ")
            guard values.count == 18 else { return XCTFail("Incomplete reader state: \(label)") }
            XCTAssertEqual(values.last, percent)
            let width = try XCTUnwrap(Double(values[13].replacingOccurrences(of: "px", with: "")))
            XCTAssertGreaterThan(width - previous, 20)
            XCTAssertLessThanOrEqual(width, available)
            previous = width
        }
    }

    @MainActor
    fileprivate func verifyFullArticle(in app: XCUIApplication) throws {
        let web = app.webViews.firstMatch
        let full = app.buttons["reader-full-article"]
        let original = try waitForReader(in: app, size: "20px", font: "Literata Variable", highlights: 2)
        XCTAssertTrue(full.wait(for: \.isEnabled, toEqual: true, timeout: 10))
        full.tap()
        let text = web.staticTexts["New soundings at West Pier"]
        XCTAssertTrue(text.waitForExistence(timeout: 20))
        XCTAssertTrue(full.wait(for: \.label, toEqual: "Showing full article", timeout: 10))
        let loaded = try waitForReader(in: app, size: "20px", font: "Literata Variable", highlights: 0)
        XCTAssertEqual(loaded[6], original[6])
        attachScreenshot(in: app, name: "iPad mini Landscape Light full article")
        app.buttons["reader-more"].tap()
        let feed = app.descendants(matching: .any)["Show feed version"].firstMatch
        XCTAssertTrue(feed.waitForExistence(timeout: 10))
        feed.tap()
        XCTAssertTrue(text.waitForNonExistence(timeout: 10))
        let restored = try waitForReader(in: app, size: "20px", font: "Literata Variable", highlights: 2)
        XCTAssertEqual(restored[6], original[6])
    }

    @MainActor
    fileprivate func scrollToUpNext(in web: XCUIElement) -> XCUIElement {
        let footer = web.buttons.matching(NSPredicate(
            format: "label CONTAINS %@ AND label CONTAINS %@", "Up next", "Tide tables for the harbor"
        )).firstMatch
        for _ in 0..<10 {
            if footer.isHittable { break }
            web.swipeUp(velocity: .slow)
        }
        XCTAssertTrue(footer.wait(for: \.isHittable, toEqual: true, timeout: 10))
        return footer
    }

    @MainActor
    fileprivate func verifyContinueReading(in app: XCUIApplication) {
        let web = app.webViews.firstMatch
        _ = scrollToUpNext(in: web)
        let start = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85))
        let end = web.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
        start.press(forDuration: 0.05, thenDragTo: end, withVelocity: .fast, thenHoldForDuration: 0)
        XCTAssertTrue(web.staticTexts["The new tide tables show when both channels are open to small boats."]
            .waitForExistence(timeout: 20), web.debugDescription)
    }

    @MainActor
    fileprivate func verifyUnreadFilter(in app: XCUIApplication) {
        let filter = app.segmentedControls["story-filter"]
        filter.buttons["Unread"].tap()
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
        XCTAssertEqual(undo.identifier, "Undo")
        XCTAssertEqual(undo.label, "Undo")
        undo.tap()
        XCTAssertTrue(marked.waitForNonExistence(timeout: 10))
        first.tap()
        let read = app.buttons.matching(NSPredicate(
            format: "label BEGINSWITH %@ AND label CONTAINS %@", "Mapping the northern inlet", ", Read,"
        )).firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 15))
        verifyReadButton(in: app)
        tapArticleButton("Next article", in: app)
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Tides at the inlet"].waitForExistence(timeout: 30))
        XCTAssertTrue(read.exists)
        XCTAssertTrue(marked.waitForExistence(timeout: 15))
        attachScreenshot(in: app, name: "iPad mini Landscape Light retained read stories")
        tapArticleButton("Previous article", in: app)
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Mapping the northern inlet"].waitForExistence(timeout: 30))
        app.buttons["story-more"].tap()
        tapMenuAction("Refresh", in: app)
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
        verifyMainActorResponsive(in: app, context: "after marking all read")
        XCTAssertTrue(app.staticTexts["All caught up"].exists)
        XCTAssertTrue(app.staticTexts["0 unread"].exists)
        attachScreenshot(in: app, name: "iPad mini Landscape Light caught up")
        XCTAssertTrue(undo.wait(for: \.isHittable, toEqual: true, timeout: 15))
        XCTAssertTrue(undo.isEnabled)
        undo.tap()
        XCTAssertTrue(undo.waitForNonExistence(timeout: 10))
        app.buttons["Show all"].tap()
        XCTAssertTrue(harborStory(in: app, containing: ", Read,").waitForExistence(timeout: 15))
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["Mapping the northern inlet"].exists)
    }

    @MainActor
    fileprivate func verifyReadButton(in app: XCUIApplication) {
        XCTAssertTrue(app.buttons["Mark unread"].wait(for: \.isEnabled, toEqual: true, timeout: 10))
        XCTAssertFalse(app.buttons["Mark read"].exists)
    }

    @MainActor
    fileprivate func relaunchOffline(in app: XCUIApplication) throws {
        app.terminate()
        app.launchArguments = ["-appearance", "Black", "--simulate-offline"]
        app.launch()
        let source = app.staticTexts["story-list-test-source"]
        let ready = source.wait(for: \.label, toEqual: "Offline stories ready", timeout: 15)
        _ = try XCTUnwrap(ready ? source.label : nil, "Expected the saved offline list")
    }

    @MainActor
    fileprivate func verifyOfflineRead(in app: XCUIApplication) throws {
        app.buttons["Mark unread"].tap()
        XCTAssertTrue(harborStory(in: app, containing: ", Unread,").waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Mark read"].wait(for: \.isEnabled, toEqual: true, timeout: 10))

        // Save Focus explicitly before the offline relaunch.
        enterFocus(in: app)
        try relaunchOffline(in: app)
        let unread = harborStory(in: app, containing: ", Unread,")
        guard unread.wait(for: \.isHittable, toEqual: true, timeout: 15) else {
            return XCTFail("Expected the saved unread article")
        }
        unread.tap()
        verifyArticleLoaded(in: app, headline: app.webViews.firstMatch.staticTexts["A map of the harbor"])
        verifyReadButton(in: app)
        exitFocus(in: app)
        showSidebar(in: app)
        let queued = app.buttons.matching(NSPredicate(
            format: "identifier == %@ AND value == %@", "offline-indicator", "1 article change pending"
        )).firstMatch
        XCTAssertTrue(queued.waitForExistence(timeout: 15), "Expected one queued article change")
        attachScreenshot(in: app, name: "iPad mini Portrait Black offline article")
    }

    @MainActor
    fileprivate func harborStory(in app: XCUIApplication, containing status: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@ AND label CONTAINS %@",
                                        "A map of the harbor", status)).firstMatch
    }

    @MainActor
    fileprivate func showSidebar(in app: XCUIApplication) {
        let settings = app.buttons["library-settings"]
        if settings.exists && settings.isHittable { return }
        let sidebar = app.buttons.matching(NSPredicate(format: "label CONTAINS[c] %@", "sidebar")).firstMatch
        XCTAssertTrue(sidebar.wait(for: \.isHittable, toEqual: true, timeout: 15), app.debugDescription)
        sidebar.tap()
        XCTAssertTrue(settings.wait(for: \.isHittable, toEqual: true, timeout: 15))
    }

    @MainActor
    func openSettings(in app: XCUIApplication) {
        showSidebar(in: app)
        app.buttons["library-settings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 15))
    }

    @MainActor
    fileprivate func verifyArticleLoaded(in app: XCUIApplication, headline: XCUIElement) {
        let ready = app.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label CONTAINS %@", "reader-test-state", " | true | "
        )).firstMatch
        // A cold simulator can take over a minute to start WebKit and load the bundled fonts.
        XCTAssertTrue(ready.waitForExistence(timeout: 90), "Expected WebKit to finish loading the article")
        // The script can report loaded fonts before WebKit publishes its accessibility tree.
        XCTAssertTrue(headline.waitForExistence(timeout: 15), "Expected the article headline in WebKit")
    }

    @MainActor
    fileprivate func enterFocus(in app: XCUIApplication) {
        app.buttons["reader-focus"].tap()
        XCTAssertTrue(app.buttons["reader-focus"].wait(for: \.label, toEqual: "Exit Focus", timeout: 10))
    }

    @MainActor
    fileprivate func tapMenuAction(_ name: String, in app: XCUIApplication) {
        let item = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", name)).firstMatch
        XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 10), app.debugDescription)
        item.tap()
    }

    @MainActor
    fileprivate func tapArticleButton(_ name: String, in app: XCUIApplication) {
        let button = app.buttons[name]
        XCTAssertTrue(button.wait(for: \.isEnabled, toEqual: true, timeout: 15))
        button.tap()
    }

    @MainActor
    fileprivate func exitFocus(in app: XCUIApplication) {
        let button = app.buttons["reader-focus"]
        XCTAssertTrue(button.wait(for: \.label, toEqual: "Exit Focus", timeout: 15))
        button.tap()
        let story = harborStory(in: app, containing: ", Read,")
        XCTAssertTrue(story.wait(for: \.isHittable, toEqual: true, timeout: 15), "Exiting Focus should restore the article list")
        XCTAssertTrue(app.webViews.firstMatch.staticTexts["A map of the harbor"].waitForExistence(timeout: 60))
    }

    @MainActor
    fileprivate func openHarbor(in app: XCUIApplication) {
        let story = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "A map of the harbor")).firstMatch
        XCTAssertTrue(story.wait(for: \.isHittable, toEqual: true, timeout: 30))
        story.tap()
        let web = app.webViews.firstMatch
        verifyArticleLoaded(in: app, headline: web.staticTexts["A map of the harbor"])
    }

    @MainActor
    fileprivate func verifyLinkInsideHighlight(in app: XCUIApplication) throws {
        _ = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1)
        let link = app.webViews.firstMatch.links["same chart"]
        let browserBar = app.otherElements["TopBrowserBar"]
        let dismiss = browserBar.buttons.matching(NSPredicate(format: "label IN %@", ["Done", "Close"])).firstMatch
        XCTAssertTrue(link.wait(for: \.isHittable, toEqual: true, timeout: 15), app.debugDescription)
        link.tap()
        XCTAssertTrue(dismiss.waitForExistence(timeout: 60), "Expected Safari to open the link inside the highlight")
        XCTAssertGreaterThanOrEqual(browserBar.frame.width, app.frame.width - 2, "Expected Safari to open full screen instead of a form sheet")
        dismiss.tap()
        XCTAssertTrue(browserBar.waitForNonExistence(timeout: 15))
        XCTAssertTrue(app.buttons["reader-appearance"].wait(for: \.isHittable, toEqual: true, timeout: 15))
    }

    @MainActor
    fileprivate func selectReaderWord(in app: XCUIApplication, size: String, font: String, line: String? = nil) throws {
        let web = app.webViews.firstMatch
        let state = try waitForReader(in: app, size: size, font: font, highlights: 1, line: line,
                                      scrolled: false, viewportWidth: Int(web.frame.width.rounded()))
        XCTAssertTrue((0..<Double(web.frame.height)).contains(try XCTUnwrap(Double(state[4]))),
                      "Expected the test word to be visible")
        let word = try coordinate(in: web, x: state[3], y: state[4])
        let selection = readerState(in: app, size: size, font: font, highlights: 1, line: line, hasSelection: true)
        let menu = app.menuItems["Highlight"]

        word.doubleTap()
        if !selection.waitForExistence(timeout: 8) {
            word.press(forDuration: 1.2)
            let selected = selection.waitForExistence(timeout: 10)
            _ = try XCTUnwrap(selected ? selection.label : nil, "Expected WebKit to select the fixture word")
        }
        // WebKit can hold the selection without presenting the edit menu under simulator load.
        if !menu.wait(for: \.isHittable, toEqual: true, timeout: 6) {
            word.tap()
            if !menu.wait(for: \.isHittable, toEqual: true, timeout: 6) {
                word.doubleTap()
            }
        }
    }

    @MainActor
    fileprivate func selectionAction(_ name: String, in app: XCUIApplication) -> XCUIElement {
        let item = app.menuItems[name]
        XCTAssertTrue(item.wait(for: \.isHittable, toEqual: true, timeout: 15), app.debugDescription)
        return item
    }

    @MainActor
    fileprivate func verifyAppearanceAndCreateHighlight(in app: XCUIApplication) throws -> String {
        _ = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1)
        let web = app.webViews.firstMatch
        web.swipeUp(velocity: .slow)
        let before = try waitForReader(in: app, size: "19px", font: "Literata Variable", highlights: 1,
                                             scrolled: true)

        openAppearance(in: app)
        attachScreenshot(in: app, name: "iPad mini Portrait Black Appearance")

        app.buttons["reader-font-newsreader"].tap()
        increment("reader-text-size", in: app)
        increment("reader-line-spacing", in: app)
        closeAppearance(in: app)

        let after = try waitForReader(in: app, size: "21px", font: "Newsreader Variable", highlights: 1,
                                            line: "1.8", scrolled: true)
        XCTAssertEqual(before[6], after[6], "Appearance changes should keep the same WebKit document")
        XCTAssertEqual(before[8], after[8], "The same paragraph should remain first in the viewport")
        XCTAssertEqual(try XCTUnwrap(Double(after[9])), try XCTUnwrap(Double(before[9])), accuracy: 3)

        enterFocus(in: app)
        let viewportWidth = Int(web.frame.width.rounded())
        let top = readerState(in: app, size: "21px", font: "Newsreader Variable", highlights: 1,
                              line: "1.8", scrolled: false, viewportWidth: viewportWidth)
        for _ in 0..<3 {
            if top.exists { break }
            web.swipeDown(velocity: .fast)
            if top.waitForExistence(timeout: 5) { break }
        }
        try selectReaderWord(in: app, size: "21px", font: "Newsreader Variable", line: "1.8")
        let highlight = selectionAction("Highlight", in: app)
        XCTAssertFalse(app.menuItems["Create Kirby note"].exists)
        XCTAssertFalse(app.menuItems["Discuss"].exists)
        highlight.tap()

        _ = try waitForReader(in: app, size: "21px", font: "Newsreader Variable", highlights: 2)
        XCTAssertTrue(web.buttons["2 highlights"].waitForExistence(timeout: 10))
        let post = app.staticTexts["reader-test-client-id"]
        XCTAssertTrue(post.waitForExistence(timeout: 15))
        XCTAssertNotNil(UUID(uuidString: post.label), post.label)
        XCTAssertFalse(app.staticTexts["A highlight change is still waiting to sync."].exists)
        XCTAssertFalse(app.buttons["Discard change"].exists, "A temporary error should stay quiet")
        return post.label
    }

    @MainActor
    fileprivate func verifyRemoveAndUndo(in app: XCUIApplication, state: [String]) throws {
        let mark = try coordinate(in: app.webViews.firstMatch, x: state[11], y: state[12])
        mark.tap()
        let remove = app.menuItems["Remove"]
        XCTAssertTrue(remove.waitForExistence(timeout: 45), "Expected the highlight's edit menu")
        XCTAssertTrue(app.menuItems["Copy"].exists)
        remove.tap()
        let removed = readerState(in: app, size: "20px", font: "Literata Variable", highlights: 1)
        XCTAssertTrue(removed.waitForExistence(timeout: 10), app.debugDescription)
        let undo = app.buttons["reader-undo-highlight"]
        XCTAssertTrue(undo.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        undo.tap()
        _ = try waitForReader(in: app, size: "20px", font: "Literata Variable", highlights: 2)
    }

    @MainActor
    fileprivate func coordinate(in web: XCUIElement, x: String, y: String) throws -> XCUICoordinate {
        web.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: try XCTUnwrap(Double(x)), dy: try XCTUnwrap(Double(y))))
    }

    @MainActor
    fileprivate func increment(_ identifier: String, in app: XCUIApplication) {
        let stepper = app.steppers[identifier]
        XCTAssertTrue(stepper.isHittable, app.debugDescription)
        let increment = stepper.buttons.matching(NSPredicate(
            format: "identifier ENDSWITH[c] %@ OR label CONTAINS[c] %@", "increment", "increment"
        )).firstMatch
        XCTAssertTrue(increment.exists, stepper.debugDescription)
        increment.tap()
    }

    @MainActor
    fileprivate func openAppearance(in app: XCUIApplication) {
        let button = app.buttons["reader-appearance"]
        XCTAssertTrue(button.wait(for: \.isHittable, toEqual: true, timeout: 10))
        let anchor = button.frame
        button.tap()
        let theme = app.buttons["reader-theme-Light"]
        XCTAssertTrue(theme.waitForExistence(timeout: 10), app.debugDescription)
        XCTAssertFalse(app.buttons["Done"].exists)
        XCTAssertGreaterThan(anchor.midY, app.windows.firstMatch.frame.maxY - 100)
        XCTAssertLessThan(theme.frame.maxY, anchor.minY)
        // The 400 pt popover can shift left to stay inside a narrow split.
        let window = app.windows.firstMatch.frame
        let expected = min(anchor.midX, window.maxX - 200)
        let system = app.buttons["reader-theme-System"]
        XCTAssertTrue(system.waitForExistence(timeout: 10))
        let center = (theme.frame.midX + system.frame.midX) / 2
        XCTAssertEqual(center, expected, accuracy: 24, "Expected Appearance above Aa")
        let last = app.buttons["reader-font-opendyslexic"]
        if !last.isHittable { app.buttons["reader-font-newsreader"].swipeUp() }
        XCTAssertTrue(last.isHittable, "The last font should be reachable")
        if !theme.isHittable { last.swipeDown() }
    }

    @MainActor
    fileprivate func closeAppearance(in app: XCUIApplication) {
        let window = app.windows.firstMatch
        let theme = app.buttons["reader-theme-Light"]
        let center = (theme.frame.midX + app.buttons["reader-theme-System"].frame.midX) / 2
        let side: CGFloat = center >= window.frame.midX ? 0.05 : 0.95
        window.coordinate(withNormalizedOffset: CGVector(dx: side, dy: 0.75)).tap()
        if !theme.waitForNonExistence(timeout: 10) {
            window.coordinate(withNormalizedOffset: CGVector(dx: side, dy: 0.9)).tap()
        }
        XCTAssertTrue(theme.waitForNonExistence(timeout: 10), app.debugDescription)
        XCTAssertTrue(app.buttons["reader-appearance"].wait(for: \.isHittable, toEqual: true, timeout: 15))
    }

    @MainActor
    fileprivate func readerState(
        in app: XCUIApplication, size: String, font: String, highlights: Int, line: String? = nil,
        scrolled: Bool? = nil, passageVisible: Bool? = nil, viewportWidth: Int? = nil, hasSelection: Bool? = nil
    ) -> XCUIElement {
        // Match the fields published by the WebKit fixture after fonts and scroll restoration finish.
        var fields = Array(repeating: "[^|]*", count: 18)
        fields[0] = NSRegularExpression.escapedPattern(for: size)
        fields[1] = "[^|]*" + NSRegularExpression.escapedPattern(for: font) + "[^|]*"
        fields[2] = String(highlights)
        fields[5] = "true"
        if let line { fields[7] = NSRegularExpression.escapedPattern(for: line) }
        if let scrolled { fields[10] = scrolled ? #"[0-9.]*[1-9][0-9.]*"# : #"0(?:\.0+)?"# }
        if let passageVisible { fields[14] = String(passageVisible) }
        if let viewportWidth { fields[15] = String(viewportWidth) }
        if let hasSelection { fields[16] = String(hasSelection) }
        return app.staticTexts.matching(NSPredicate(
            format: "identifier == %@ AND label MATCHES %@", "reader-test-state", fields.joined(separator: #" \| "#)
        )).firstMatch
    }

    @MainActor
    fileprivate func waitForReader(
        in app: XCUIApplication, size: String, font: String, highlights: Int, line: String? = nil,
        scrolled: Bool? = nil, passageVisible: Bool? = nil, viewportWidth: Int? = nil
    ) throws -> [String] {
        let diagnostic = app.staticTexts["reader-test-state"]
        let ready = readerState(in: app, size: size, font: font, highlights: highlights, line: line,
                                scrolled: scrolled, passageVisible: passageVisible, viewportWidth: viewportWidth)
        let matched = ready.waitForExistence(timeout: 45)
        let label = try XCTUnwrap(matched ? ready.label : nil, "Expected \(size), \(font) and \(highlights) highlights, got \(diagnostic.label)")
        return label.components(separatedBy: " | ")
    }

    @MainActor
    fileprivate func verifyColumns(
        in app: XCUIApplication, width: CGFloat, orientation: String, appearance: String
    ) {
        let window = app.windows.firstMatch
        _ = window.wait(for: \.frame.size.width, toEqual: width, timeout: 15)
        let windowFrame = window.frame
        XCTAssertEqual(windowFrame.width, width, accuracy: 1, "Expected \(orientation) at \(width) pt")

        let story = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "A map of the harbor")).firstMatch
        let reader = app.staticTexts["Select an article"]
        XCTAssertTrue(story.waitForExistence(timeout: 30))
        let storyFrame = story.frame
        if orientation == "Portrait" {
            XCTAssertFalse(reader.exists)
            XCTAssertGreaterThan(storyFrame.width, width * 0.8)
        } else {
            XCTAssertTrue(reader.waitForExistence(timeout: 15))
            XCTAssertLessThan(storyFrame.midX, reader.frame.midX)
            XCTAssertTrue(windowFrame.contains(reader.frame))
        }
        XCTAssertLessThan(storyFrame.minX - windowFrame.minX, 100, "Expected the story list at the leading edge")
        let sources = app.staticTexts["Sources"]
        XCTAssertFalse(sources.exists && sources.isHittable, "Expected the sidebar to start hidden")
        print("Verified \(orientation) at \(windowFrame.width) pt")

        let nextPage = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "A new crossing")).firstMatch
        XCTAssertTrue(nextPage.waitForExistence(timeout: 15))
        XCTAssertLessThan(storyFrame.height, 100)
        XCTAssertFalse(app.buttons["Load more"].exists)
        attachScreenshot(in: app, name: "iPad mini \(orientation) \(appearance) inbox")
    }

    @MainActor
    fileprivate func attachScreenshot(in app: XCUIApplication, name: String) {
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

    fileprivate func fixture(_ name: String) throws -> String {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: name, withExtension: "json"))
        return try String(contentsOf: url, encoding: .utf8)
    }
}
