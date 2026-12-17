import XCTest

/// The pane map (README section 8), against the test server: a tab's startup command starts a tmux
/// session of the test's own and splits its window in two, left and right, the left pane active, with
/// tmux's status line showing the active pane's index; the tab closes. From the host's menu in the
/// host list, the browser lists the session, and Panes opens its map, which shows both panes, the
/// left one active. A tap on the second pane selects it on the server and attaches the session in a
/// new tab, whose status line shows the second pane active. The map is audited. Skipped when the
/// server is not running, or has no tmux the browser can use.
final class TmuxPaneMapTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testTappingTheSecondPaneSelectsItInTheTab() throws {
        try XCTSkipUnless(TestServer.isRunning, TestServer.notRunning)
        let app = XCUIApplication.launchWithEmptyDatabase(
            environment: ["SHELLO_UI_TESTING_SSH_KEY": TestServer.clientKeyLaunchValue])
        let session = "p" + Self.randomLetters(5)
        // Split only when the session is new: the startup command runs again in the tab that attaches
        // it. The mouse off, so that a tap on the terminal gives it the keyboard (RestoreTests), and
        // the active pane's index on the right of the status line, which nothing typed has.
        app.addKeyHost(
            address: TestServer.address, port: TestServer.port,
            startupCommand: "tmux new-session -d -s \(session) -n split && tmux split-window -h -t \(session):0 "
                + "&& tmux select-pane -t \(session):0.0; tmux set-option -t \(session) mouse off; "
                + "tmux set-option -t \(session) status-interval 1; "
                + "tmux set-option -t \(session) status-right 'pane=#{pane_index}'")
        app.buttons["Connect"].tap()
        app.trustHostKey()
        XCTAssertTrue(app.tab(TestServer.hostName, connections: 1).waitForExistence(timeout: 30))
        // The startup command runs once the prompt shows.
        app.settle(for: 3)
        app.closeTab()
        XCTAssertTrue(app.buttons["Connect"].waitForExistence(timeout: 10))
        app.navigationBars[TestServer.hostName].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Hosts"].waitForExistence(timeout: 5))

        // The browser, from the host's menu, then the session's map.
        app.buttons[TestServer.hostName].firstMatch.press(forDuration: 1)
        let menuItem = app.buttons["tmux Sessions"]
        XCTAssertTrue(menuItem.waitForExistence(timeout: 5))
        menuItem.tap()
        XCTAssertTrue(app.navigationBars["tmux"].waitForExistence(timeout: 10))
        let panes = app.buttons.matching(
            NSPredicate(format: "identifier == %@ AND value == %@", "tmux-panes", session)
        ).firstMatch
        guard panes.waitForExistence(timeout: 30) else {
            if app.staticTexts["tmux Isn’t Installed"].exists || app.staticTexts["tmux Is Too Old"].exists {
                throw XCTSkip("The test server has no tmux the browser can use.")
            }
            XCTFail("The session \(session) is not listed")
            return
        }
        panes.tap()
        XCTAssertTrue(app.navigationBars[session].waitForExistence(timeout: 10))
        let first = pane(0, in: app)
        let second = pane(1, in: app)
        XCTAssertTrue(second.waitForExistence(timeout: 30))
        XCTAssertTrue(first.label.hasSuffix("left half, active"), first.label)
        XCTAssertTrue(second.label.hasSuffix("right half"), second.label)
        XCTAssertTrue(app.buttons.matching(identifier: "tmux-window-tab").firstMatch.isSelected)
        try app.auditAccessibility()

        second.tap()
        XCTAssertTrue(app.navigationBars[session].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.tab(TestServer.hostName, connections: 1).waitForExistence(timeout: 30))
        XCTAssertTrue(app.waitForTerminalText("[\(session)]", timeout: 30))
        XCTAssertTrue(app.waitForTerminalText("pane=1", timeout: 10))

        // Ends the session: each pane's shell exits, the second's first. Letters only, which the
        // software keyboard types without switching its layout.
        app.typeInTerminal("exit\n")
        XCTAssertTrue(app.waitForTerminalText("pane=0", timeout: 15))
        app.typeInTerminal("exit\n")
        XCTAssertTrue(app.waitForTerminalText("[exited]", timeout: 15))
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
