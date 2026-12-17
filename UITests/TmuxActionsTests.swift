import XCTest

/// The tmux actions (README section 8), through the browser, against the test server: a tab's
/// startup command starts a tmux session of the test's own, so that the browser has one to list; the
/// tab closes. From the host's menu in the host list, New Session asks for a name, says why one that
/// starts with a hyphen is no session name, and starts the session under a good one, attached in a
/// new tab. From that tab's Connection sheet, the session's Actions menu renames it to a name with a
/// space, `#` and `;`, which the browser then lists; its pane map splits its pane to the right, and
/// kills the new pane again after asking; and Kill Session asks first, Cancel keeps the session, and
/// Kill Session ends it, which brings the tab back to its shell. Each step is checked in what the
/// browser lists, over the tab's hidden channel, and each sheet and dialog is audited. Skipped when
/// the server is not running, or has no tmux the browser can use.
final class TmuxActionsTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testCreateRenameSplitAndKillThroughTheBrowser() throws {
        try XCTSkipUnless(TestServer.isRunning, TestServer.notRunning)
        let app = XCUIApplication.launchWithEmptyDatabase(
            environment: ["SHELLO_UI_TESTING_SSH_KEY": TestServer.clientKeyLaunchValue])
        let listed = "a" + Self.randomLetters(5)
        let created = "c" + Self.randomLetters(5)
        let renamed = "\(created) #1;x"
        app.addKeyHost(
            address: TestServer.address, port: TestServer.port, startupCommand: "tmux new-session -d -s \(listed)")
        app.buttons["Connect"].tap()
        app.trustHostKey()
        XCTAssertTrue(app.tab(TestServer.hostName, connections: 1).waitForExistence(timeout: 30))
        // The startup command runs once the prompt shows.
        app.settle(for: 3)
        app.closeTab()
        XCTAssertTrue(app.buttons["Connect"].waitForExistence(timeout: 10))
        app.navigationBars[TestServer.hostName].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Hosts"].waitForExistence(timeout: 5))

        // The browser, from the host's menu.
        app.buttons[TestServer.hostName].firstMatch.press(forDuration: 1)
        let menuItem = app.buttons["tmux Sessions"]
        XCTAssertTrue(menuItem.waitForExistence(timeout: 5))
        menuItem.tap()
        XCTAssertTrue(app.navigationBars["tmux"].waitForExistence(timeout: 10))
        guard sessionRow(listed, in: app).waitForExistence(timeout: 30) else {
            if app.staticTexts["tmux Isn’t Installed"].exists || app.staticTexts["tmux Is Too Old"].exists {
                throw XCTSkip("The test server has no tmux the browser can use.")
            }
            XCTFail("The session \(listed) is not listed")
            return
        }

        // New Session: a name tmux would take as an option is refused, saying why; a good one starts
        // the session, attached in a new tab.
        let newSession = app.buttons["tmux-new-session"]
        XCTAssertTrue(newSession.waitForExistence(timeout: 5))
        newSession.tap()
        XCTAssertTrue(app.navigationBars["New Session"].waitForExistence(timeout: 5))
        let name = app.textFields["tmux-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        // Return tries the name, as Create does, and puts the keyboard away, whose suggestion bar the
        // audit would report: the audit then sees the sheet at rest.
        name.typeText("-x\n")
        let problem = app.staticTexts["tmux-name-problem"]
        XCTAssertTrue(problem.waitForExistence(timeout: 5))
        XCTAssertEqual(problem.label, "A session name can’t start with a hyphen.")
        XCTAssertTrue(app.navigationBars["New Session"].exists)
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 10))
        try app.auditAccessibility()
        name.tap()
        name.typeText(XCUIKeyboardKey.delete.rawValue + XCUIKeyboardKey.delete.rawValue + created)
        app.buttons["tmux-name-confirm"].tap()
        XCTAssertTrue(app.navigationBars["tmux"].waitForNonExistence(timeout: 15))
        XCTAssertTrue(app.tab(TestServer.hostName, connections: 1).waitForExistence(timeout: 30))
        XCTAssertTrue(app.waitForTerminalText("[\(created)]", timeout: 30))

        // The browser again, from the tab's Connection sheet: it lists over the tab's connection.
        openBrowserFromTheTab(in: app)
        XCTAssertTrue(sessionRow(created, in: app).waitForExistence(timeout: 30))
        XCTAssertEqual(sessionRow(created, in: app).value as? String, "Attached, open in a tab here, 1 window")

        // Rename, from the session's Actions menu.
        choose(
            app.buttons["Rename…"], opening: app.navigationBars["Rename Session"], from: actions(of: created, in: app))
        XCTAssertEqual(name.value as? String, created)
        // The field has the focus already: a tap on it could select the name, which typing would
        // replace. The name goes, by its length, whether its end has the cursor or the whole of it is
        // selected, then the new one is typed.
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: created.count) + renamed)
        app.buttons["tmux-name-confirm"].tap()
        XCTAssertTrue(app.navigationBars["Rename Session"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(sessionRow(renamed, in: app).waitForExistence(timeout: 15))
        XCTAssertFalse(sessionRow(created, in: app).exists)

        // The pane map: Split Right makes a second pane; Kill Pane asks, then kills it.
        let panes = app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND value == %@", "tmux-panes", renamed)
        ).firstMatch
        XCTAssertTrue(panes.waitForExistence(timeout: 5))
        panes.tap()
        XCTAssertTrue(app.navigationBars[renamed].waitForExistence(timeout: 10))
        XCTAssertTrue(pane(0, in: app).waitForExistence(timeout: 30))
        XCTAssertFalse(pane(1, in: app).exists)
        let splitRight = app.buttons["tmux-split-right"]
        XCTAssertTrue(splitRight.waitForExistence(timeout: 5))
        splitRight.tap()
        XCTAssertTrue(pane(1, in: app).waitForExistence(timeout: 15))
        XCTAssertTrue(pane(1, in: app).label.hasSuffix("right half, active"), pane(1, in: app).label)
        try app.auditAccessibility()
        let confirmKillPane = app.buttons["Kill Pane"]
        choose(app.buttons["Kill Pane…"], opening: confirmKillPane, from: app.buttons["tmux-pane-actions"])
        try app.auditAlertAccessibility()
        confirmKillPane.tap()
        XCTAssertTrue(pane(1, in: app).waitForNonExistence(timeout: 15))
        XCTAssertTrue(pane(0, in: app).exists)
        app.navigationBars[renamed].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["tmux"].waitForExistence(timeout: 5))

        // Kill Session: cancelling keeps it; Kill Session ends it, and the tab is back at its shell.
        let killSession = app.buttons["Kill Session…"]
        choose(killSession, opening: app.buttons["Kill Session"], from: actions(of: renamed, in: app))
        try app.auditAlertAccessibility()
        // iOS 26 shows the dialog as a popover where it has room, without a Cancel button: a tap
        // outside it cancels.
        if app.buttons["Cancel"].exists {
            app.buttons["Cancel"].tap()
        } else {
            app.otherElements["PopoverDismissRegion"].tap()
        }
        XCTAssertTrue(app.buttons["Kill Session"].waitForNonExistence(timeout: 5))
        Thread.sleep(forTimeInterval: 2)
        XCTAssertTrue(sessionRow(renamed, in: app).exists)
        choose(killSession, opening: app.buttons["Kill Session"], from: actions(of: renamed, in: app))
        app.buttons["Kill Session"].tap()
        XCTAssertTrue(sessionRow(renamed, in: app).waitForNonExistence(timeout: 15))

        // The session the startup command started goes the same way, without a tab.
        choose(killSession, opening: app.buttons["Kill Session"], from: actions(of: listed, in: app))
        app.buttons["Kill Session"].tap()
        XCTAssertTrue(sessionRow(listed, in: app).waitForNonExistence(timeout: 15))
    }

    /// Opens `menu` and chooses `item`, until `opened` shows, at most three times. The browser lists
    /// every five seconds, which rebuilds an open menu: a tap at that moment was lost, and the menu
    /// stayed open.
    @MainActor
    private func choose(
        _ item: XCUIElement, opening opened: XCUIElement, from menu: XCUIElement, file: StaticString = #filePath,
        line: UInt = #line
    ) {
        for _ in 0..<3 {
            if !item.exists {
                menu.tap()
                guard item.waitForExistence(timeout: 5) else { continue }
            }
            item.tap()
            if opened.waitForExistence(timeout: 5) { return }
        }
        XCTFail("Choosing \(item) did not open \(opened)", file: file, line: line)
    }

    /// Opens the browser from the Connection sheet of the tab in front.
    @MainActor
    private func openBrowserFromTheTab(in app: XCUIApplication) {
        let connection = app.navigationBars[TestServer.hostName].buttons["Connection"]
        XCTAssertTrue(connection.waitForExistence(timeout: 15))
        connection.tap()
        XCTAssertTrue(app.navigationBars["Connection"].waitForExistence(timeout: 5))
        let link = app.buttons["tmux Sessions"]
        app.reveal(link)
        link.tap()
        XCTAssertTrue(app.navigationBars["tmux"].waitForExistence(timeout: 10))
    }

    /// The row of the tmux session `name` in the browser.
    @MainActor
    private func sessionRow(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "tmux-session", name)).firstMatch
    }

    /// The Actions menu of the tmux session `name` in the browser.
    @MainActor
    private func actions(of name: String, in app: XCUIApplication) -> XCUIElement {
        let actions = app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND value == %@", "tmux-session-actions", name)
        ).firstMatch
        XCTAssertTrue(actions.waitForExistence(timeout: 10))
        return actions
    }

    /// The pane of index `index` on the map.
    @MainActor
    private func pane(_ index: Int, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND label BEGINSWITH %@", "tmux-pane", "Pane \(index),")
        ).firstMatch
    }

    private static func randomLetters(_ count: Int) -> String {
        String((0..<count).compactMap { _ in "abcdefghijklmnopqrstuvwxyz".randomElement() })
    }
}
