import XCTest

final class MenuBarWindowTests: XCTestCase {
    @MainActor
    private func launchApp(extraArguments: [String] = []) throws -> XCUIApplication {
        continueAfterFailure = false
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("gadhd-window-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let app = XCUIApplication()
        app.launchArguments = [
            "--manifest-path", directory.appendingPathComponent("manifest.json").path,
            "--db-path", directory.appendingPathComponent("graph.sqlite").path,
            "--disable-remote-sync", "--api-port", "0"
        ] + extraArguments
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

    @MainActor
    func testMergeAgentSurfaceInLightMode() throws {
        try exerciseMergeAgentSurface(appearance: "light")
    }

    @MainActor
    func testMergeAgentSurfaceInDarkMode() throws {
        try exerciseMergeAgentSurface(appearance: "dark")
    }

    @MainActor
    private func exerciseMergeAgentSurface(appearance: String) throws {
        let app = try launchApp(extraArguments: [
            "--ui-test-seed-b2",
            "--ui-test-pending-agent-action",
            "--ui-test-appearance-\(appearance)"
        ])

        let menuBarItem = app.descendants(matching: .any)["gadhd-menu-bar"]
        XCTAssertTrue(menuBarItem.waitForExistence(timeout: 10))
        menuBarItem.click()

        let popover = app.descendants(matching: .any)["gadhd-popover"]
        XCTAssertTrue(popover.waitForExistence(timeout: 10))

        let pendingStrip = popover.descendants(matching: .any)["gadhd-pending-agent-strip"]
        XCTAssertTrue(pendingStrip.waitForExistence(timeout: 10))
        attachScreenshot(of: popover, name: "b2-\(appearance)-pending-agent-strip")

        let dismissPending = popover.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "gadhd-agent-action-dismiss-"))
            .firstMatch
        XCTAssertTrue(dismissPending.waitForExistence(timeout: 5))
        dismissPending.click()
        XCTAssertTrue(pendingStrip.waitForNonExistence(timeout: 5))

        let leadID = "github:issue-71"
        let leadRow = popover.descendants(matching: .any)["gadhd-item-row-\(leadID)"]
        XCTAssertTrue(leadRow.waitForExistence(timeout: 10))
        XCTAssertTrue(popover.buttons["gadhd-act-\(leadID)"].exists)
        XCTAssertTrue(popover.buttons["gadhd-defer-\(leadID)"].exists)
        XCTAssertTrue(popover.buttons["gadhd-agent-count-\(leadID)"].exists)
        attachScreenshot(of: popover, name: "b2-\(appearance)-lead-collapsed")

        let mergedButton = popover.buttons["gadhd-merged-\(leadID)"]
        XCTAssertTrue(mergedButton.exists)
        mergedButton.click()
        let bundleDrawer = popover.descendants(matching: .any)["gadhd-merge-bundle-drawer-\(leadID)"]
        XCTAssertTrue(bundleDrawer.waitForExistence(timeout: 5))
        attachScreenshot(of: popover, name: "b2-\(appearance)-merge-drawer")

        popover.buttons["gadhd-agent-count-\(leadID)"].click()
        let activityDrawer = popover.descendants(matching: .any)["gadhd-agent-activity-drawer"]
        XCTAssertTrue(activityDrawer.waitForExistence(timeout: 10))
        attachScreenshot(of: popover, name: "b2-\(appearance)-agent-activity")
        popover.buttons["gadhd-agent-count-\(leadID)"].click()

        let candidateID = "github:pull-request-75"
        let moreButton = popover.buttons["gadhd-more-\(candidateID)"]
        XCTAssertTrue(moreButton.waitForExistence(timeout: 5))
        moreButton.click()
        let mergeMenuItem = app.menuItems["Merge into…"]
        XCTAssertTrue(mergeMenuItem.waitForExistence(timeout: 5))
        mergeMenuItem.click()

        let picker = popover.descendants(matching: .any)["gadhd-merge-picker-\(candidateID)"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5))
        attachScreenshot(of: popover, name: "b2-\(appearance)-merge-picker")
        popover.buttons["gadhd-merge-cancel-\(candidateID)"].click()

        let suggestion = popover.buttons["gadhd-merge-suggestion-\(candidateID)"]
        XCTAssertTrue(suggestion.waitForExistence(timeout: 5))
        suggestion.click()
        let suggestionDrawer = popover.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "gadhd-merge-suggestion-drawer-"))
            .firstMatch
        XCTAssertTrue(suggestionDrawer.waitForExistence(timeout: 5))
        attachScreenshot(of: popover, name: "b2-\(appearance)-merge-suggestion")

        let confirmSuggestion = popover.buttons
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "gadhd-merge-suggestion-confirm-"))
            .firstMatch
        XCTAssertTrue(confirmSuggestion.waitForExistence(timeout: 5))
        confirmSuggestion.click()

        let undoStrip = popover.descendants(matching: .any)["gadhd-merge-undo-strip"]
        XCTAssertTrue(undoStrip.waitForExistence(timeout: 10))
        attachScreenshot(of: popover, name: "b2-\(appearance)-merge-undo")

        popover.buttons["Settings"].click()
        let settings = app.windows["GADHD Settings"]
        XCTAssertTrue(settings.waitForExistence(timeout: 10))
        let agentsSegment = settings.descendants(matching: .any)["Agents"]
        XCTAssertTrue(agentsSegment.waitForExistence(timeout: 5))
        agentsSegment.click()

        let nameField = settings.textFields["gadhd-agent-name-field"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        nameField.click()
        nameField.typeText("UI test agent")
        settings.buttons["gadhd-create-agent"].click()

        let tokenSection = settings.descendants(matching: .any)["gadhd-agent-token-section"]
        XCTAssertTrue(tokenSection.waitForExistence(timeout: 5))
        XCTAssertTrue(settings.buttons["gadhd-copy-copilot-snippet"].exists)
        XCTAssertTrue(settings.buttons["gadhd-copy-claude-snippet"].exists)
        XCTAssertTrue(settings.buttons["gadhd-copy-vscode-snippet"].exists)
        XCTAssertTrue(settings.buttons["gadhd-copy-url-header"].exists)
        attachScreenshot(of: settings, name: "b2-\(appearance)-settings-agents-token")
    }

    @MainActor
    private func attachScreenshot(of element: XCUIElement, name: String) {
        let screenshot = XCTAttachment(screenshot: element.screenshot())
        screenshot.name = name
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }
}
