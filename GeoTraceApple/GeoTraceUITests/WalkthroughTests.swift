import XCTest

/// Walks through every screen with sample trips and saves screenshots.
final class WalkthroughTests: XCTestCase {
    private let shots = URL(fileURLWithPath: "/tmp/geotrace-shots")

    @MainActor
    private func shoot(_ name: String) throws {
        try FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
        try XCUIScreen.main.screenshot().pngRepresentation.write(to: shots.appendingPathComponent("ui-\(name).png"))
    }

    @MainActor
    func testEveryScreen() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-demoData"]
        app.launch()

        let trip = app.staticTexts["Tokyo → Osaka"].firstMatch
        XCTAssertTrue(trip.waitForExistence(timeout: 60))
        sleep(5)
        try shoot("1-timeline")

        trip.tap()
        XCTAssertTrue(app.buttons["Map Video"].firstMatch.waitForExistence(timeout: 20))
        sleep(4)
        try shoot("2-trip")

        // A route over the Pacific must take the short way.
        app.navigationBars.buttons.firstMatch.tap()
        let pacific = app.staticTexts["Taipei → San Francisco"].firstMatch
        XCTAssertTrue(pacific.waitForExistence(timeout: 10))
        pacific.tap()
        sleep(5)
        try shoot("2b-pacific-trip")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(trip.waitForExistence(timeout: 10))
        trip.tap()

        // Opening the studio from a trip must select that trip.
        app.scrollViews.buttons["Map Video"].firstMatch.tap()
        let play = app.buttons["Play"].firstMatch
        XCTAssertTrue(play.waitForExistence(timeout: 20))
        play.tap()
        sleep(4)
        try shoot("3-map-video")
        XCTAssertTrue(app.buttons["Export MP4 Video"].firstMatch.exists)

        app.buttons["Pause"].firstMatch.tap()
        app.swipeUp()
        sleep(1)
        try shoot("3b-map-controls")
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
