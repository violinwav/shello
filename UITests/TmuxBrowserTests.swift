import XCTest

/// The tmux browser (README section 8), against the test server, through a proxy that counts
/// Shello's connections: a tab's startup command starts a tmux session of the test's own, with a
/// window of its own name; the tab closes; the browser, opened from the host's menu in the host list,
/// lists the session over a connection of its own, and a tap attaches it in a new tab, which shows
/// its window, while the browser's connection closes. From that tab's Connection sheet, the browser
/// lists the session over the tab's connection, as shown in a tab, and a tap brings that tab back.
/// Each screen of the browser is audited. Skipped when the server is not running, or has no tmux.
final class TmuxBrowserTests: XCTestCase {
    override func setUp() {
        continueAfterFailure = false
    }

    @MainActor
    func testBrowserFromTheHostListAttachesASessionInANewTab() async throws {
        try XCTSkipUnless(TestServer.isRunning, TestServer.notRunning)
        let proxy = try await FaultyProxy(to: UInt16(TestServer.port))
        let app = XCUIApplication.launchWithEmptyDatabase(
            environment: ["SHELLO_UI_TESTING_SSH_KEY": TestServer.clientKeyLaunchValue])
        // Short names, and no status line on the right, so that tmux's status line has room for both
        // on a phone: "[bxxxxx] 0:wxxxx*".
        let session = "b" + Self.randomLetters(5)
        let window = "w" + Self.randomLetters(4)
        // The mouse off, so that a tap on the terminal gives it the keyboard (RestoreTests).
        app.addKeyHost(
            address: "127.0.0.1", port: Int(proxy.port),
            startupCommand: "tmux new-session -d -s \(session) -n \(window); tmux set-option -t \(session) mouse off; "
                + "tmux set-option -t \(session) status-right ''")
        app.buttons["Connect"].tap()
        app.trustHostKey()
        XCTAssertTrue(app.tab(TestServer.hostName, connections: 1).waitForExistence(timeout: 30))
        // The startup command runs once the prompt shows.
        app.settle(for: 3)
        app.closeTab()
        XCTAssertTrue(app.buttons["Connect"].waitForExistence(timeout: 10))
        XCTAssertTrue(proxy.waitUntilNoConnectionIsOpen(timeout: 30), "The tab's connection stays open")
        app.navigationBars[TestServer.hostName].buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Hosts"].waitForExistence(timeout: 5))

        // The host's menu in the host list.
        app.buttons[TestServer.hostName].firstMatch.press(forDuration: 1)
        let menuItem = app.buttons["tmux Sessions"]
        XCTAssertTrue(menuItem.waitForExistence(timeout: 5))
        menuItem.tap()
        XCTAssertTrue(app.navigationBars["tmux"].waitForExistence(timeout: 10))
        let row = sessionRow(session, in: app)
        guard row.waitForExistence(timeout: 30) else {
            if app.staticTexts["tmux Isn’t Installed"].exists || app.staticTexts["tmux Is Too Old"].exists {
                throw XCTSkip("The test server has no tmux the browser can use.")
            }
            XCTFail("The session \(session) is not listed")
            return
        }
        let value = row.value as? String ?? ""
        XCTAssertEqual(value, "Detached, 1 window")
        XCTAssertTrue(app.staticTexts["Listed over a connection of the browser’s own, which closes with it."].exists)
        XCTAssertEqual(proxy.openConnectionCount, 1)
        try app.auditAccessibility()

        row.tap()
        XCTAssertTrue(app.navigationBars["tmux"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.tab(TestServer.hostName, connections: 1).waitForExistence(timeout: 30))
        // tmux's status line shows the session and its window once the attach command has run: text
        // the startup command, typed in the login shell first, does not have.
        XCTAssertTrue(app.waitForTerminalText("0:\(window)", timeout: 30))
        XCTAssertTrue(app.waitForTerminalText("[\(session)]", timeout: 5))
        let tabOnly = NSPredicate { [proxy] _, _ in proxy.openConnectionCount == 1 }
        await fulfillment(of: [XCTNSPredicateExpectation(predicate: tabOnly, object: nil)], timeout: 30)
        XCTAssertEqual(proxy.openConnectionCount, 1, "The browser's connection stays open")

        // From the tab's Connection sheet: listed over the tab's connection, as shown in a tab.
        let connection = app.navigationBars[TestServer.hostName].buttons["Connection"]
        XCTAssertTrue(connection.waitForExistence(timeout: 15))
        connection.tap()
        XCTAssertTrue(app.navigationBars["Connection"].waitForExistence(timeout: 5))
        let link = app.buttons["tmux Sessions"]
        app.reveal(link)
        link.tap()
        XCTAssertTrue(app.navigationBars["tmux"].waitForExistence(timeout: 10))
        let shown = sessionRow(session, in: app)
        XCTAssertTrue(shown.waitForExistence(timeout: 30))
        let shownValue = shown.value as? String ?? ""
        XCTAssertEqual(shownValue, "Attached, open in a tab here, 1 window")
        XCTAssertTrue(app.staticTexts["Listed over the tab’s connection."].exists)
        XCTAssertEqual(proxy.acceptedConnectionCount, 3, "The browser made a connection beside the tab's")
        try app.auditAccessibility()
        shown.tap()
        XCTAssertTrue(app.navigationBars["Connection"].waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.tab(TestServer.hostName).isSelected)
        XCTAssertFalse(app.tab("\(TestServer.hostName) (2)").exists)

        // Ends the session: its only window's shell exits.
        app.typeInTerminal("exit\n")
        XCTAssertTrue(app.waitForTerminalText("[exited]", timeout: 15))
    }

    /// The row of the tmux session `name` in the browser.
    @MainActor
    private func sessionRow(_ name: String, in app: XCUIApplication) -> XCUIElement {
        app.buttons.matching(NSPredicate(format: "identifier == %@ AND label == %@", "tmux-session", name)).firstMatch
    }

    private static func randomLetters(_ count: Int) -> String {
        String((0..<count).compactMap { _ in "abcdefghijklmnopqrstuvwxyz".randomElement() })
    }
}
