import XCTest

/// Opens each screen with the sample library and saves a screenshot, so the UI can be checked
/// against the designs without a Mac. Steps that can't find their button are skipped, not failed.
final class ScreenshotTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = true
    }

    private func snap(_ app: XCUIApplication, _ name: String) {
        // The whole screen, so a rotated reader is captured the way it looks.
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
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
        if button.exists {
            button.tap()
            return
        }
        // iPhone Duo: Back sits at the top of the trailing column.
        let column = app.buttons.matching(NSPredicate(format: "identifier == 'BackButton' OR label == 'Back'")).firstMatch
        if column.exists { column.tap() }
    }

    private func button(_ app: XCUIApplication, startingWith text: String) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", text)).firstMatch
    }

    private func element(_ app: XCUIApplication, _ id: String) -> XCUIElement {
        app.descendants(matching: .any)[id].firstMatch
    }

    /// Drags from the lower part of the screen to the upper part (or back), which scrolls reliably.
    private func scroll(_ app: XCUIApplication, up: Bool = true) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.75 : 0.3))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: up ? 0.3 : 0.75))
        from.press(forDuration: 0.05, thenDragTo: to)
        sleep(1)
    }

    /// Drags across the middle of the screen, like turning a page by hand.
    private func swipePage(_ app: XCUIApplication, leftToRight: Bool) {
        let from = app.coordinate(withNormalizedOffset: CGVector(dx: leftToRight ? 0.12 : 0.88, dy: 0.5))
        let to = app.coordinate(withNormalizedOffset: CGVector(dx: leftToRight ? 0.88 : 0.12, dy: 0.5))
        from.press(forDuration: 0.05, thenDragTo: to)
        sleep(2)
    }

    /// The tab bar minimizes while scrolling down; scrolling back up brings the tabs back.
    /// On iPhone Duo the tabs sit in the vertical column on the trailing edge, which may not be reported
    /// as a tab bar, so fall back to any button with that label.
    private func tab(_ app: XCUIApplication, _ name: String) -> Bool {
        let predicate = NSPredicate(format: "label BEGINSWITH %@", name)
        var button = app.tabBars.buttons.matching(predicate).firstMatch
        if !button.waitForExistence(timeout: 2) {
            button = app.buttons.matching(predicate).firstMatch
        }
        if !button.waitForExistence(timeout: 2) || !button.isHittable {
            scroll(app, up: false)
            scroll(app, up: false)
        }
        return tap(button)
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

        scroll(app)
        snap(app, "02-library-scrolled")
        scroll(app, up: false)

        if tap(element(app, "series.Tidebreaker")) {
            sleep(2)
            snap(app, "03-series")
            scroll(app)
            snap(app, "04-series-volumes")
            back(app)
            sleep(1)
        }

        if tap(element(app, "series.Hollow Orbit")) {
            sleep(2)
            scroll(app)
            snap(app, "05-missing-volumes")
            back(app)
            sleep(1)
        }

        scroll(app)
        let tile = element(app, "series.Iron Garden")
        if tile.waitForExistence(timeout: 3) {
            tile.press(forDuration: 1.2)
            sleep(1)
            snap(app, "06-long-press-menu")
            // The far left edge is clear of the menu on iPhone and on the Duo (where it opens near the top).
            app.coordinate(withNormalizedOffset: CGVector(dx: 0.03, dy: 0.55)).tap()
            sleep(1)
        }

        if tab(app, "Reading Now") {
            sleep(2)
            snap(app, "07-reading-now")
            scroll(app)
            scroll(app)
            if tap(element(app, "week")) {
                sleep(2)
                snap(app, "08-stats")
                back(app)
                sleep(1)
            }
        }

        if tab(app, "Needs Review") {
            sleep(2)
            snap(app, "09-needs-review")
        }

        if tab(app, "Settings") {
            sleep(2)
            snap(app, "10-settings")
            scroll(app)
            scroll(app)
            if tap(button(app, startingWith: "Storage")) {
                sleep(1)
                snap(app, "11-storage")
                back(app)
                sleep(1)
            }
            if tap(button(app, startingWith: "Privacy")) {
                sleep(1)
                snap(app, "12-privacy")
                back(app)
                sleep(1)
            }
        }

        if tab(app, "Library") {
            sleep(1)
            scroll(app, up: false)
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
                // Right to left: dragging the left edge over to the right turns forward (7 → 8).
                swipePage(app, leftToRight: true)
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                sleep(1)
                snap(app, "16b-after-swipe-forward")
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                sleep(1)
                swipePage(app, leftToRight: false)
                XCUIDevice.shared.orientation = .landscapeLeft
                sleep(3)
                snap(app, "17-spread")
                swipePage(app, leftToRight: true)
                snap(app, "17b-spread-after-swipe-forward")
                XCUIDevice.shared.orientation = .portrait
                sleep(2)
                // Right to left: the left edge turns forward. Turning past the last page shows the end card.
                for _ in 0..<7 {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).tap()
                    sleep(1)
                }
                sleep(1)
                snap(app, "18-end-card")
                // Last page, then one more turn shows the end card.
                if tap(app.buttons["Close reader"].firstMatch, timeout: 2) == false {
                    app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).tap()
                    tap(app.buttons["Close reader"].firstMatch, timeout: 2)
                }
                sleep(2)
            }
        }

        if tab(app, "Search") {
            sleep(1)
            let field = app.searchFields.firstMatch
            if field.waitForExistence(timeout: 3) {
                field.tap()
                field.typeText("tide")
                sleep(1)
                snap(app, "13-search")
            }
        }
    }
}
