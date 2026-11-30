import XCTest

/// Opens each screen with the sample library and saves a screenshot, so the UI can be checked
/// against the designs without a Mac. Steps that can't find their button are skipped, not failed.
final class ScreenshotTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @discardableResult
    private func tap(_ element: XCUIElement, timeout: TimeInterval = 4) -> Bool {
        guard element.waitForExistence(timeout: timeout) else { return false }
        element.tap()
        return true
    }

    private func back(_ app: XCUIApplication) {
        let button = app.navigationBars.buttons.element(boundBy: 0)
        if button.exists { button.tap() }
    }

    private func button(_ app: XCUIApplication, startingWith text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    @MainActor
    func testFirstRun() {
        let app = XCUIApplication()
        app.launchArguments = ["-demo", "-emptyLibrary"]
        app.launch()
        sleep(2)
        snap(app, "00-first-run")
    }

    @MainActor
    func testScreens() {
        XCUIDevice.shared.orientation = .portrait
        let app = XCUIApplication()
        app.launchArguments = ["-demo"]
        app.launch()
        sleep(3)
        snap(app, "01-library")

        app.swipeUp()
        sleep(1)
        snap(app, "02-library-scrolled")
        app.swipeDown()

        if tap(button(app, startingWith: "Tidebreaker")) {
            sleep(2)
            snap(app, "03-series")
            app.swipeUp()
            sleep(1)
            snap(app, "04-series-volumes")
            back(app)
        }

        if tap(button(app, startingWith: "Hollow Orbit")) {
            sleep(2)
            app.swipeUp()
            sleep(1)
            snap(app, "05-missing-volumes")
            back(app)
        }

        let tile = button(app, startingWith: "Iron Garden")
        if tile.waitForExistence(timeout: 3) {
            tile.press(forDuration: 1.2)
            sleep(1)
            snap(app, "06-long-press-menu")
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.08)).tap()
            sleep(1)
        }

        if tap(app.tabBars.buttons["Reading Now"]) {
            sleep(2)
            snap(app, "07-reading-now")
            app.swipeUp()
            if tap(button(app, startingWith: "This week")) {
                sleep(2)
                snap(app, "08-stats")
                back(app)
            }
        }

        if tap(app.tabBars.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Needs Review'")).firstMatch) {
            sleep(2)
            snap(app, "09-needs-review")
        }

        if tap(app.tabBars.buttons["Settings"]) {
            sleep(2)
            snap(app, "10-settings")
            if tap(app.buttons["Storage"]) {
                sleep(1)
                snap(app, "11-storage")
                back(app)
            }
            if tap(app.buttons["Privacy"]) {
                sleep(1)
                snap(app, "12-privacy")
                back(app)
            }
        }

        if tap(app.tabBars.buttons["Search"]) {
            sleep(1)
            let field = app.searchFields.firstMatch
            if field.waitForExistence(timeout: 3) {
                field.tap()
                field.typeText("tide")
                sleep(1)
                snap(app, "13-search")
            }
        }

        if tap(app.tabBars.buttons["Library"]) {
            sleep(1)
            if tap(app.buttons["Resume"]) {
                sleep(3)
                snap(app, "14-reader")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                sleep(1)
                snap(app, "15-reader-controls")
                if tap(app.buttons["Pages and chapters"]) {
                    sleep(2)
                    snap(app, "16-page-grid")
                    tap(app.buttons["Done"])
                    sleep(1)
                }
                XCUIDevice.shared.orientation = .landscapeLeft
                sleep(3)
                snap(app, "17-spread")
                XCUIDevice.shared.orientation = .portrait
                sleep(2)
            }
        }
    }
}
