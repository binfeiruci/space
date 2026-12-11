import AppKit
import Carbon
import Darwin
import XCTest

final class SpaceUITests: XCTestCase {
    private var previousInputSource: TISInputSource?
    private var isolatedApp: XCUIApplication?
    private var isolatedDefaultsSuiteName: String?

    override func setUpWithError() throws {
        try super.setUpWithError()
        previousInputSource = TISCopyCurrentKeyboardInputSource()
            .takeRetainedValue()
        let english = TISCopyCurrentASCIICapableKeyboardInputSource()
            .takeRetainedValue()
        XCTAssertEqual(TISSelectInputSource(english), noErr)
    }

    override func tearDownWithError() throws {
        if let isolatedApp, isolatedApp.state != .notRunning {
            isolatedApp.terminate()
        }
        isolatedApp = nil

        if let isolatedDefaultsSuiteName {
            removeDefaultsSuite(named: isolatedDefaultsSuiteName)
            self.isolatedDefaultsSuiteName = nil
        }

        if let previousInputSource {
            XCTAssertEqual(TISSelectInputSource(previousInputSource), noErr)
            self.previousInputSource = nil
        }
        try super.tearDownWithError()
    }

    private func removeDefaultsSuite(named name: String) {
        autoreleasepool {
            let defaults = UserDefaults(suiteName: name)
            defaults?.removePersistentDomain(forName: name)
            defaults?.synchronize()
        }

        let preferencesURL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Preferences", isDirectory: true)
        try? FileManager.default.removeItem(
            at: preferencesURL.appendingPathComponent("\(name).plist")
        )
    }

    @MainActor
    func testNewTabCreatesAnotherTab() throws {
        let app = launchIsolatedApp()

        let rows = terminalTabRows(in: app)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 3))
        app.typeKey("t", modifierFlags: .command)

        expectation(
            for: NSPredicate { _, _ in rows.count == 2 },
            evaluatedWith: nil
        )
        waitForExpectations(timeout: 3)
    }

    @MainActor
    func testTabDividerCanBeAddedAndRemoved() throws {
        let app = launchIsolatedApp()

        let rows = terminalTabRows(in: app)
        XCTAssertTrue(rows.firstMatch.waitForExistence(timeout: 3))
        app.typeKey("t", modifierFlags: .command)
        expectation(
            for: NSPredicate { _, _ in rows.count == 2 },
            evaluatedWith: nil
        )
        waitForExpectations(timeout: 3)

        let dividers = app.descendants(matching: .any).matching(
            NSPredicate(
                format: "identifier BEGINSWITH %@",
                "terminal-tab-divider:"
            )
        )
        rows.firstMatch.rightClick()
        let newDividerMenuItem = app.menuItems["New Divider Below"]
        XCTAssertTrue(newDividerMenuItem.waitForExistence(timeout: 3))
        newDividerMenuItem.click()
        let divider = dividers.firstMatch
        XCTAssertTrue(divider.waitForExistence(timeout: 3))

        rows.firstMatch.rightClick()
        XCTAssertTrue(newDividerMenuItem.waitForExistence(timeout: 3))
        XCTAssertTrue(newDividerMenuItem.isEnabled)
        app.typeKey(.escape, modifierFlags: [])

        divider.rightClick()
        let removeDivider = app.menuItems["Remove Divider"]
        XCTAssertTrue(removeDivider.waitForExistence(timeout: 3))
        removeDivider.click()
        XCTAssertEqual(dividers.count, 0)
    }

    @MainActor
    func testNewSplitsCreateExpectedPanes() throws {
        let app = launchIsolatedApp()

        let panes = app.descendants(matching: .any).matching(
            identifier: "terminal-split-pane"
        )
        let dividers = app.descendants(matching: .any).matching(
            identifier: "terminal-split-divider"
        )
        XCTAssertEqual(panes.count, 1)
        app.typeKey("d", modifierFlags: .command)
        app.typeKey("d", modifierFlags: [.command, .shift])

        expectation(
            for: NSPredicate { _, _ in
                panes.count == 3 && dividers.count == 2
            },
            evaluatedWith: nil
        )
        waitForExpectations(timeout: 3)
    }

    @MainActor
    func testClosingThirdSplitKeepsPreviousSplitInteractive() throws {
        let app = launchIsolatedApp()

        let panes = app.descendants(matching: .any).matching(
            identifier: "terminal-split-pane"
        )
        let row = terminalTabRows(in: app).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        app.typeText("cd /tmp\n")
        XCTAssertTrue(waitForLabel("tmp", on: row))
        app.typeText("cd ~\n")
        XCTAssertTrue(waitForLabel("~", on: row))

        app.typeKey("d", modifierFlags: .command)
        app.typeKey("d", modifierFlags: [.command, .shift])
        expectation(
            for: NSPredicate { _, _ in panes.count == 3 },
            evaluatedWith: nil
        )
        waitForExpectations(timeout: 3)

        app.typeKey("w", modifierFlags: .command)
        expectation(
            for: NSPredicate { _, _ in panes.count == 2 },
            evaluatedWith: nil
        )
        waitForExpectations(timeout: 3)

        app.typeText("cd /tmp\n")
        XCTAssertTrue(waitForLabel("tmp", on: row))
    }

    @MainActor
    func testExitingShellKeepsRemainingSplitInteractive() throws {
        let app = launchIsolatedApp()
        let panes = app.descendants(matching: .any).matching(
            identifier: "terminal-split-pane"
        )
        let row = terminalTabRows(in: app).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 3))
        app.typeText("cd ~\n")
        XCTAssertTrue(waitForLabel("~", on: row))

        for _ in 0..<3 {
            app.typeKey("d", modifierFlags: .command)
            expectation(
                for: NSPredicate { _, _ in panes.count == 2 },
                evaluatedWith: nil
            )
            waitForExpectations(timeout: 3)

            // Exit after a burst of output so closing overlaps scheduled drawing.
            app.typeText("for i in {1..100}; do printf 'closing %s\\n' $i; done; exit\n")
            expectation(
                for: NSPredicate { _, _ in panes.count == 1 },
                evaluatedWith: nil
            )
            waitForExpectations(timeout: 5)

            app.typeText("cd /tmp\n")
            XCTAssertTrue(waitForLabel("tmp", on: row))
            app.typeText("cd ~\n")
            XCTAssertTrue(waitForLabel("~", on: row))
        }
    }

    @MainActor
    func testCommandFFocusesTerminalSearchField() throws {
        let app = launchIsolatedApp()

        app.typeKey("f", modifierFlags: .command)
        let searchField = app.searchFields["terminal-search-field"]
        XCTAssertTrue(searchField.waitForExistence(timeout: 3))
        app.typeText("needle")
        XCTAssertEqual(searchField.value as? String, "needle")
    }

    @MainActor
    func testTerminalScrollbarCanDragAndPageThroughScrollback() throws {
        let app = launchIsolatedApp()
        let scrollbar = app.scrollBars["terminal-scrollbar"]
        XCTAssertTrue(scrollbar.waitForExistence(timeout: 3))
        app.typeKey("u", modifierFlags: .control)
        app.typeText("for i in {1..300}; do printf 'scrollback %s\\n' $i; done\n")
        expectation(
            for: NSPredicate { _, _ in scrollbar.isEnabled },
            evaluatedWith: nil
        )
        waitForExpectations(timeout: 5)

        func waitForValue(matching condition: @escaping (Double) -> Bool) {
            expectation(
                for: NSPredicate { _, _ in
                    (scrollbar.value as? NSNumber).map { condition($0.doubleValue) } ?? false
                },
                evaluatedWith: nil
            )
            waitForExpectations(timeout: 3)
        }

        scrollbar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25)).hover()
        let bottomValue = try XCTUnwrap(scrollbar.value as? NSNumber).doubleValue
        scrollbar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).click()
        waitForValue { $0 < bottomValue }

        let pageValue = try XCTUnwrap(scrollbar.value as? NSNumber).doubleValue
        let knob = scrollbar.descendants(matching: .valueIndicator).firstMatch
        XCTAssertTrue(knob.exists)
        knob.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.25))
            .click(forDuration: 0.1, thenDragTo:
                scrollbar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
            )
        waitForValue { $0 < pageValue }

        let topValue = try XCTUnwrap(scrollbar.value as? NSNumber).doubleValue
        scrollbar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.8)).click()
        waitForValue { $0 > topValue }
    }

    @MainActor
    func testTerminalUsesHiddenTitleBarSpace() throws {
        let app = launchIsolatedApp()

        let window = app.windows.firstMatch
        XCTAssertTrue(window.waitForExistence(timeout: 3))
        let pane = app.descendants(matching: .any)["terminal-split-pane"]
        XCTAssertTrue(pane.waitForExistence(timeout: 3))
        XCTAssertLessThanOrEqual(pane.frame.minY - window.frame.minY, 2)
    }

    @MainActor
    func testNewWindowsHaveIndependentTabsSplitsAndShortcuts() throws {
        let app = launchIsolatedApp()
        let initial = app.windows.firstMatch
        XCTAssertTrue(initial.waitForExistence(timeout: 3))
        let firstID = initial.identifier
        XCTAssertFalse(firstID.isEmpty)
        let first = app.windows[firstID]

        app.typeKey("n", modifierFlags: .command)
        waitForWindowCount(2, in: app)
        let second = app.windows.matching(NSPredicate(
            format: "identifier != %@", firstID
        )).firstMatch
        XCTAssertTrue(second.exists)
        app.typeKey("t", modifierFlags: .command)
        app.typeKey("d", modifierFlags: .command)
        XCTAssertEqual(terminalTabRows(in: first).count, 1)
        XCTAssertEqual(terminalTabRows(in: second).count, 2)
        XCTAssertEqual(first.descendants(matching: .any).matching(
            identifier: "terminal-split-pane"
        ).count, 1)
        XCTAssertEqual(second.descendants(matching: .any).matching(
            identifier: "terminal-split-pane"
        ).count, 2)

        first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.02)).click()
        app.typeKey("t", modifierFlags: .command)
        XCTAssertEqual(terminalTabRows(in: first).count, 2)
        XCTAssertEqual(terminalTabRows(in: second).count, 2)
        app.menuBars.menuBarItems["File"].click()
        app.menuItems["Close Window"].click()
        waitForWindowCount(1, in: app)
        XCTAssertTrue(second.exists)
        XCTAssertEqual(terminalTabRows(in: second).count, 2)
    }

    @MainActor
    func testMultipleWindowsRestoreSplitsAndDirectories() throws {
        let app = launchIsolatedApp()
        let first = app.windows.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 3))
        let firstID = first.identifier
        app.typeText("cd /tmp\n")
        XCTAssertTrue(waitForLabel("tmp", on: terminalTabRows(in: first).firstMatch))
        app.typeKey("d", modifierFlags: .command)
        app.typeText("cd /\n")
        XCTAssertTrue(waitForLabel("/", on: terminalTabRows(in: first).firstMatch))
        app.typeKey("n", modifierFlags: .command)
        waitForWindowCount(2, in: app)
        app.typeKey("t", modifierFlags: .command)
        app.typeKey("q", modifierFlags: .command)
        expectation(for: NSPredicate { _, _ in app.state == .notRunning }, evaluatedWith: nil)
        waitForExpectations(timeout: 5)

        app.launch()
        waitForWindowCount(2, in: app)
        let restored = app.windows[firstID]
        XCTAssertTrue(restored.exists)
        XCTAssertEqual(terminalTabRows(in: restored).count, 1)
        XCTAssertTrue(waitForLabel("/", on: terminalTabRows(in: restored).firstMatch))
        XCTAssertEqual(restored.descendants(matching: .any).matching(
            identifier: "terminal-split-pane"
        ).count, 2)
        let other = app.windows.matching(NSPredicate(
            format: "identifier != %@", firstID
        )).firstMatch
        XCTAssertEqual(terminalTabRows(in: other).count, 2)
    }

    @MainActor
    func testWindowCloseChecksOnlyItsOwnProcessesAndCanBeCancelled() throws {
        let app = launchIsolatedApp()
        let first = app.windows.firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 3))
        app.typeText("sleep 60\n")
        let row = terminalTabRows(in: first).firstMatch
        expectation(for: NSPredicate { _, _ in row.label.contains("sleep") }, evaluatedWith: nil)
        waitForExpectations(timeout: 5)

        app.typeKey("n", modifierFlags: .command)
        waitForWindowCount(2, in: app)
        app.windows.firstMatch.buttons["_XCUI:CloseWindow"].click()
        waitForWindowCount(1, in: app)
        XCTAssertFalse(app.buttons["Cancel"].exists)

        app.windows.firstMatch.buttons["_XCUI:CloseWindow"].click()
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.click()
        XCTAssertEqual(app.windows.count, 1)
        app.typeKey("c", modifierFlags: .control)
        app.windows.firstMatch.buttons["_XCUI:CloseWindow"].click()
        waitForWindowCount(0, in: app)
        app.typeKey("n", modifierFlags: .command)
        waitForWindowCount(1, in: app)
        XCTAssertEqual(terminalTabRows(in: app).count, 1)
    }

    @MainActor
    func testCloseWindowConfirmsProcessesAndRemovesRestorationRecord() throws {
        let app = launchIsolatedApp()
        let initial = app.windows.firstMatch
        XCTAssertTrue(initial.waitForExistence(timeout: 3))
        let remainingWindowID = initial.identifier
        app.typeKey("n", modifierFlags: .command)
        waitForWindowCount(2, in: app)
        let closingWindow = app.windows.matching(NSPredicate(
            format: "identifier != %@", remainingWindowID
        )).firstMatch
        let closingWindowID = closingWindow.identifier
        let pidFile = FileManager.default.temporaryDirectory
            .appendingPathComponent("SpaceUITests-\(UUID()).pid")
        defer { try? FileManager.default.removeItem(at: pidFile) }
        app.typeText("sh -c 'echo $$ > \"\(pidFile.path)\"; exec sleep 60'\n")
        let row = terminalTabRows(in: closingWindow).firstMatch
        expectation(for: NSPredicate { _, _ in row.label.contains("sleep") }, evaluatedWith: nil)
        waitForExpectations(timeout: 5)
        let processID = try XCTUnwrap(Int32(
            String(contentsOf: pidFile, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        ))
        func closeWindow() {
            app.menuBars.menuBarItems["File"].click()
            app.menuItems["Close Window"].click()
        }

        closeWindow()
        let cancel = app.buttons["Cancel"]
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.click()
        XCTAssertEqual(app.windows.count, 2)
        XCTAssertEqual(kill(processID, 0), 0)

        closeWindow()
        let confirm = app.buttons["Close Window"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        waitForWindowCount(1, in: app)
        expectation(
            for: NSPredicate { _, _ in kill(processID, 0) == -1 && errno == ESRCH },
            evaluatedWith: nil
        )
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.windows[remainingWindowID].exists)
        XCTAssertFalse(app.windows[closingWindowID].exists)

        app.typeKey("q", modifierFlags: .command)
        XCTAssertTrue(app.wait(for: .notRunning, timeout: 5))
        app.launch()
        waitForWindowCount(1, in: app)
        XCTAssertTrue(app.windows[remainingWindowID].exists)
        XCTAssertFalse(app.windows[closingWindowID].exists)
    }

    @MainActor
    func testClipboardReadRequiresConfirmationAndSupportsBothDecisions() throws {
        let pasteboard = NSPasteboard.general
        let savedItems = (pasteboard.pasteboardItems ?? []).map { item in
            item.types.compactMap { type in
                item.data(forType: type).map { (type, $0) }
            }
        }
        pasteboard.clearContents()
        pasteboard.setString("space-clipboard-regression", forType: .string)
        let changeCount = pasteboard.changeCount
        defer {
            if pasteboard.changeCount == changeCount {
                pasteboard.clearContents()
                let items = savedItems.map { values in
                    let item = NSPasteboardItem()
                    for (type, data) in values { item.setData(data, forType: type) }
                    return item
                }
                pasteboard.writeObjects(items)
            }
        }
        let app = launchIsolatedApp()
        XCTAssertTrue(terminalTabRows(in: app).firstMatch.waitForExistence(timeout: 3))
        app.typeText("printf '\\033]52;c;?\\a'\n")
        let prompt = app.staticTexts["Allow Clipboard Access?"]
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        app.buttons["Cancel"].click()
        XCTAssertFalse(prompt.exists)
        app.typeText("printf '\\033]52;c;?\\a'\n")
        XCTAssertTrue(prompt.waitForExistence(timeout: 5))
        app.buttons["Allow"].click()
        XCTAssertFalse(prompt.exists)
        // Clear the OSC response that this deliberately simple shell probe
        // leaves in the input line.
        app.typeKey("u", modifierFlags: .control)
        app.typeText("cd /tmp\n")
        XCTAssertTrue(waitForLabel("tmp", on: terminalTabRows(in: app).firstMatch))
    }

    @MainActor
    private func launchIsolatedApp() -> XCUIApplication {
        let app = XCUIApplication()
        if app.state != .notRunning { app.terminate() }
        let defaultsSuiteName = "SpaceUITests.\(UUID().uuidString)"
        isolatedApp = app
        isolatedDefaultsSuiteName = defaultsSuiteName
        app.launchEnvironment["SPACE_UI_TEST_DEFAULTS_SUITE"] =
            defaultsSuiteName
        app.launchArguments += ["-ApplePersistenceIgnoreState", "YES"]
        app.launch()
        return app
    }

    @MainActor
    private func terminalTabRows(in parent: XCUIElement) -> XCUIElementQuery {
        parent.images.matching(
            NSPredicate(
                format: "identifier BEGINSWITH %@",
                "terminal-tab-row:"
            )
        )
    }

    @MainActor
    private func waitForWindowCount(_ count: Int, in app: XCUIApplication) {
        expectation(
            for: NSPredicate { _, _ in app.windows.count == count },
            evaluatedWith: nil
        )
        waitForExpectations(timeout: 5)
    }

    @MainActor
    private func waitForLabel(
        _ label: String,
        on element: XCUIElement
    ) -> Bool {
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", label),
            object: element
        )
        return XCTWaiter.wait(for: [expectation], timeout: 3) == .completed
    }
}
