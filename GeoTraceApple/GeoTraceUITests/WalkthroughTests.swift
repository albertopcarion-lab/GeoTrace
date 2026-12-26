import XCTest

/// Walks through every screen with sample trips and saves screenshots.
final class WalkthroughTests: XCTestCase {
    private let shots = URL(fileURLWithPath: "/tmp/geotrace-shots")

    @MainActor
    private func shoot(_ name: String) throws {
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: shots.appendingPathComponent("ui-\(name).png"))
    }

    /// Trip rows read out as one element holding the name, places and dates.
    @MainActor
    private static func row(_ app: XCUIApplication, _ text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
    }

    /// Short drags in the lower half, where the studios keep their settings; swipes can fly past a row.
    @MainActor
    private static func scroll(_ app: XCUIApplication, to element: XCUIElement) {
        for _ in 0..<12 where !(element.exists && element.isHittable && element.frame.maxY < app.tabBars.firstMatch.frame.minY) {
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.82))
                .press(
                    forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.7)),
                    withVelocity: .slow, thenHoldForDuration: 0.4   // Holding stops the list from gliding on
                )
        }
    }

    /// Search, rename, hide, split, merge and cover, all from the list and the trip screen.
    @MainActor
    func testTripEditing() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-demoData", "-resetTripEdits"]
        app.launch()
        let japan = Self.row(app, "Tokyo, Kyoto, Osaka")
        XCTAssertTrue(japan.waitForExistence(timeout: 60))
        app.buttons["Hide Map"].firstMatch.tap()
        sleep(2)
        try shoot("t1-list")

        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("milan")
        XCTAssertTrue(Self.row(app, "Milan").waitForExistence(timeout: 10))
        // The list needs a moment to filter on a busy machine
        expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: japan)
        waitForExpectations(timeout: 15)
        try shoot("t2-search")
        app.buttons["Cancel"].firstMatch.tap()

        XCTAssertTrue(japan.waitForExistence(timeout: 10))
        japan.tap()
        let menu = app.buttons["Edit Trip"].firstMatch
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        menu.tap()
        sleep(1)
        try shoot("t3-menu")
        app.buttons["Rename"].firstMatch.tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        field.typeText("Sakura Trip")
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["Sakura Trip"].waitForExistence(timeout: 10))

        menu.tap()
        app.buttons["Change Cover Photo"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Choose a Cover"].waitForExistence(timeout: 10))
        sleep(2)
        try shoot("t4-cover")
        app.buttons["Cancel"].firstMatch.tap()

        menu.tap()
        app.buttons["Split Trip"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Split Trip"].waitForExistence(timeout: 10))
        try shoot("t5-split")
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Kyoto'")).firstMatch.tap()
        sleep(2)
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(Self.row(app, "Sakura Trip").waitForExistence(timeout: 10))
        XCTAssertTrue(Self.row(app, "Kyoto, Osaka").waitForExistence(timeout: 10))
        sleep(1)
        try shoot("t6-after-split")

        Self.row(app, "Kyoto, Osaka").tap()
        menu.tap()
        app.buttons.matching(NSPredicate(format: "label CONTAINS 'Merge with Sakura Trip'")).firstMatch.tap()
        XCTAssertTrue(japan.waitForExistence(timeout: 10), "merged back and returned to the list")

        app.tabBars.buttons["Map Video"].tap()
        app.buttons["choose-trip"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Choose a Trip"].waitForExistence(timeout: 10))
        sleep(2)
        try shoot("t7-chooser")
        Self.row(app, "Milan").tap()
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 10))
        sleep(2)
        try shoot("t8-chosen")
    }

    /// One-tap video from a trip, then a year in review.
    @MainActor
    func testQuickAndYearVideo() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-demoData", "-resetTripEdits", "-GeoTrace.timeline.showsMap", "NO"]
        app.launch()
        let japan = Self.row(app, "Tokyo, Kyoto, Osaka")
        XCTAssertTrue(japan.waitForExistence(timeout: 60))
        japan.tap()
        let make = app.buttons["Make a Video for Me"].firstMatch
        XCTAssertTrue(make.waitForExistence(timeout: 10))
        make.tap()
        app.buttons["About 30 seconds"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Pause"].firstMatch.waitForExistence(timeout: 60), "starts playing by itself")
        try shoot("q1-title")
        sleep(5)
        try shoot("q2-playing")
        for i in 3...5 {
            app.swipeUp()
            sleep(1)
            try shoot("q\(i)-controls")
        }
        app.buttons["Pause"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 10), "pauses")

        app.tabBars.buttons["Timeline"].tap()
        app.navigationBars.buttons.firstMatch.tap()
        let year = app.buttons.matching(identifier: "Year Video").element(boundBy: 1)   // 2025, the fuller year
        XCTAssertTrue(year.waitForExistence(timeout: 10))
        year.tap()
        XCTAssertTrue(app.buttons["Play"].firstMatch.waitForExistence(timeout: 10))
        sleep(3)
        try shoot("y1-title")
        app.sliders.firstMatch.adjust(toNormalizedSliderPosition: 0.5)
        sleep(4)
        try shoot("y2-middle")
        app.sliders.firstMatch.adjust(toNormalizedSliderPosition: 1)
        sleep(2)
        try shoot("y3-ending")
    }

    @MainActor
    func testEveryScreen() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-demoData", "-resetTripEdits"]
        app.launch()

        let trip = Self.row(app, "Tokyo, Kyoto, Osaka")
        XCTAssertTrue(trip.waitForExistence(timeout: 60))
        sleep(5)
        try shoot("1-timeline")

        // A route over the Pacific must take the short way.
        Self.row(app, "San Francisco").tap()
        sleep(5)
        try shoot("2b-pacific-trip")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(trip.waitForExistence(timeout: 10))

        trip.tap()
        XCTAssertTrue(app.buttons["Map Video"].firstMatch.waitForExistence(timeout: 20))
        sleep(4)
        try shoot("2-trip")

        // Going back must show the list again
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(trip.waitForExistence(timeout: 10))
        sleep(1)
        try shoot("2c-back")
        trip.tap()

        // Opening the studio from a trip must select that trip.
        app.scrollViews.buttons["Map Video"].firstMatch.tap()
        let play = app.buttons["Play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        play.tap()
        sleep(4)
        try shoot("3-map-video")
        app.buttons["Pause"].firstMatch.tap()
        app.swipeUp()
        sleep(1)
        try shoot("3b-map-controls")
        let choose = app.buttons["Choose Photos for Each Stop"].firstMatch
        Self.scroll(app, to: choose)
        choose.tap()
        XCTAssertTrue(app.navigationBars["Photos at Each Stop"].waitForExistence(timeout: 10))
        sleep(2)
        try shoot("3d-choose-photos")
        // Stops with a single photo start out fully selected
        let all = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'elect All'")).firstMatch
        XCTAssertTrue(all.waitForExistence(timeout: 10))
        all.tap()
        app.buttons["Done"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Go Back to Automatic"].firstMatch.waitForExistence(timeout: 10))
        sleep(2)
        try shoot("3e-own-photos")

        // Choose a different part of a clip
        let trimButton = app.buttons["Trim Video Clips"].firstMatch
        Self.scroll(app, to: trimButton)
        trimButton.tap()
        let summary = app.staticTexts["trim-summary"].firstMatch
        XCTAssertTrue(summary.waitForExistence(timeout: 30))
        sleep(3)
        try shoot("3f-trim")
        let before = summary.label
        let end = app.descendants(matching: .any)["End of the clip"].firstMatch
        end.press(forDuration: 0.2, thenDragTo: app.descendants(matching: .any)["Start of the clip"].firstMatch)
        sleep(2)
        XCTAssertNotEqual(summary.label, before)
        XCTAssertTrue(app.buttons["Let the App Choose"].firstMatch.isEnabled)
        try shoot("3g-trimmed")
        app.buttons["Done"].firstMatch.tap()
        sleep(3)
        try shoot("3h-after-trim")
        app.swipeUp()
        sleep(1)
        try shoot("3c-map-controls")

        app.tabBars.buttons["PiP Slideshow"].tap()
        sleep(4)
        try shoot("4-slideshow")
        app.buttons["Choose Photos & Clips"].firstMatch.tap()
        XCTAssertTrue(app.buttons["Done"].firstMatch.waitForExistence(timeout: 10))
        sleep(2)
        try shoot("4b-picker")
        app.buttons["Clear"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["0 selected"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["Select All"].firstMatch.tap()
        XCTAssertFalse(app.staticTexts["0 selected"].firstMatch.exists)
        try shoot("4c-picker-day")
        app.buttons["Done"].firstMatch.tap()
        sleep(2)
        app.swipeUp()
        sleep(1)
        try shoot("4d-transitions")

        app.tabBars.buttons["Home & Sync"].tap()
        sleep(1)
        try shoot("5-settings")
        let add = app.buttons["Add Home"].firstMatch
        XCTAssertTrue(add.waitForExistence(timeout: 10))
        add.tap()
        XCTAssertTrue(app.navigationBars["Add Home"].waitForExistence(timeout: 10))
        sleep(3)
        try shoot("6-add-home")
        app.buttons["Save"].firstMatch.tap()
        XCTAssertTrue(app.staticTexts["Home"].firstMatch.waitForExistence(timeout: 10))
    }

    /// Real PhotoKit path, using the simulator's own geotagged sample photos (allows the permission prompt).
    @MainActor
    func testSyncSurvivesRelaunch() throws {
        let app = XCUIApplication()
        app.resetAuthorizationStatus(for: .photos)
        app.launch()
        app.tabBars.buttons["Home & Sync"].tap()
        app.buttons["Sync iCloud Geotags (0 Downloads)"].firstMatch.tap()
        let allow = XCUIApplication(bundleIdentifier: "com.apple.springboard").buttons["Allow Full Access"]
        if allow.waitForExistence(timeout: 60) { allow.tap() }
        let indexed = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH '✓ Indexed'")).firstMatch
        XCTAssertTrue(indexed.waitForExistence(timeout: 120))
        sleep(3)
        try shoot("7-synced")

        app.terminate()
        app.launch()
        app.tabBars.buttons["Home & Sync"].tap()
        let restored = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'loaded from this device'")).firstMatch
        XCTAssertTrue(restored.waitForExistence(timeout: 20))
        app.tabBars.buttons["Timeline"].tap()
        sleep(3)
        try shoot("8-relaunched")
    }
}

/// Goes back and forth between the studios while clips load, play and are let go.
final class StudioSwitchTests: XCTestCase {
    @MainActor
    func testSwitchingStudiosNeverFreezes() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = ["-demoData", "-resetTripEdits", "-GeoTrace.timeline.showsMap", "NO"]
        app.launch()
        let trip = app.buttons.matching(NSPredicate(format: "label CONTAINS 'Tokyo, Kyoto, Osaka'")).firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 60))
        trip.tap()
        app.scrollViews.buttons["Map Video"].firstMatch.tap()
        for round in 0..<10 {
            for tab in ["Map Video", "PiP Slideshow"] {
                app.tabBars.buttons[tab].tap()
                let slider = app.sliders.firstMatch
                XCTAssertTrue(slider.waitForExistence(timeout: 30), "\(tab), round \(round)")
                // Sometimes leaves at once, sometimes in the middle of a clip
                if round % 3 != 0 {
                    slider.adjust(toNormalizedSliderPosition: CGFloat(round % 5) * 0.15 + 0.1)
                    app.buttons["Play"].firstMatch.tap()
                    if round % 2 == 0 { sleep(3) }
                    app.buttons["Pause"].firstMatch.tap()
                }
            }
        }
        XCTAssertTrue(app.buttons["Choose Photos & Clips"].firstMatch.waitForExistence(timeout: 30))
    }
}
