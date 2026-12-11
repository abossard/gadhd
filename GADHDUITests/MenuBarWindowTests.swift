import XCTest

final class MenuBarWindowTests: XCTestCase {
    @MainActor
    private func launchApp() throws -> XCUIApplication {
        continueAfterFailure = false
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("gadhd-window-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let app = XCUIApplication()
        app.launchArguments = [
            "--manifest-path", directory.appendingPathComponent("manifest.json").path,
            "--db-path", directory.appendingPathComponent("graph.sqlite").path,
            "--disable-remote-sync", "--api-port", "0"
        ]
        app.launch()
        addTeardownBlock { @MainActor in
            app.terminate()
            try FileManager.default.removeItem(at: directory)
        }
        return app
    }

    @MainActor
    func testDetachingFocusingAndClosingPreserveTheDraft() throws {
        let app = try launchApp()

        let menuBarItem = app.descendants(matching: .any)["gadhd-menu-bar"]
        XCTAssertTrue(menuBarItem.waitForExistence(timeout: 10))
        menuBarItem.click()
        let popover = app.descendants(matching: .any)["gadhd-popover"]
        XCTAssertTrue(popover.waitForExistence(timeout: 5))
        popover.buttons["Add an idea"].click()
        let draft = "Keep this draft"
        popover.textFields.firstMatch.click()
        popover.textFields.firstMatch.typeText(draft)

        popover.buttons["gadhd-open-window"].click()
        let nativeWindow = app.windows["gadhd-main-window"]
        XCTAssertTrue(nativeWindow.waitForExistence(timeout: 5))
        XCTAssertFalse(popover.exists)
        XCTAssertEqual(nativeWindow.textFields.firstMatch.value as? String, draft)
        nativeWindow.buttons["Settings"].click()
        let settings = app.windows["GADHD Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.buttons[XCUIIdentifierCloseWindow].click()
        nativeWindow.buttons[XCUIIdentifierMinimizeWindow].click()
        menuBarItem.click()
        XCTAssertTrue(nativeWindow.waitForExistence(timeout: 5))
        XCTAssertEqual(app.state, .runningForeground)
        XCTAssertTrue(nativeWindow.buttons["Settings"].isHittable)
        XCTAssertEqual(app.windows.matching(identifier: "gadhd-main-window").count, 1)
        XCTAssertFalse(popover.exists)
        nativeWindow.buttons[XCUIIdentifierCloseWindow].click()
        XCTAssertTrue(nativeWindow.waitForNonExistence(timeout: 5))
        menuBarItem.click()
        XCTAssertTrue(popover.waitForExistence(timeout: 5))
        XCTAssertEqual(popover.textFields.firstMatch.value as? String, draft)
        XCTAssertTrue(popover.buttons["gadhd-open-window"].exists)
    }

    @MainActor
    func testResizing() throws {
        let app = try launchApp()
        let menuBarItem = app.descendants(matching: .any)["gadhd-menu-bar"]
        XCTAssertTrue(menuBarItem.waitForExistence(timeout: 10))
        menuBarItem.click()
        let popover = app.descendants(matching: .any)["gadhd-popover"]
        XCTAssertTrue(popover.waitForExistence(timeout: 5))
        popover.buttons["Add an idea"].click()
        let draft = "Keep this draft"
        popover.textFields.firstMatch.click()
        popover.textFields.firstMatch.typeText(draft)
        for (identifier, hosts, offset) in [
            ("gadhd-popover", app.descendants(matching: .any), CGVector(dx: -20, dy: -100)),
            ("gadhd-main-window", app.windows, CGVector(dx: 60, dy: 40))
        ] {
            if identifier == "gadhd-main-window" {
                popover.buttons["gadhd-open-window"].click()
            }
            let window = hosts[identifier]
            XCTAssertTrue(window.waitForExistence(timeout: 5))
            let before = window.frame
            let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
                .withOffset(CGVector(dx: -10, dy: -10))
            corner.click(forDuration: 0.1, thenDragTo: corner.withOffset(offset))
            let after = window.frame
            for (delta, original, resized) in [
                (offset.dx, before.width, after.width),
                (offset.dy, before.height, after.height)
            ] {
                if delta < 0 {
                    XCTAssertLessThan(resized, original + delta / 2)
                } else {
                    XCTAssertGreaterThan(resized, original + delta / 2)
                }
            }
            XCTAssertEqual(window.textFields.firstMatch.value as? String, draft)
            let screenshot = XCTAttachment(screenshot: window.screenshot())
            screenshot.name = identifier
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
    }
}
