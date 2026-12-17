import Foundation
import ShelloModel
import ShelloSSH
import ShelloTmux
import Synchronization
import Testing

@testable import ShelloCore

/// The tmux browser (README section 8) over a stand-in for the network and the server
/// (`FakeServer`): it lists over a hidden channel of a tab connected to the host, or else over a
/// connection of its own, which closes once it stops; a server that refuses a second channel beside
/// a tab's shell gets one of the browser's own too. It lists again every few seconds while it runs,
/// never after. TmuxBrowserIntegrationTests take the same ways against the test servers.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct TmuxBrowserTests {
    let server = FakeServer()
    let network = FakeNetworkMonitor()
    /// The waits of the browser and the tabs. The browser's, `TmuxBrowser.refreshInterval`, last a
    /// few milliseconds, so that it lists again soon.
    let waits = RecordingSleep()
    let tabs: TerminalTabs<FakeTerminal>

    nonisolated static let list =
        "S\t$0\t1797461757\t1797461758\t1\tmain\nS\t$1\t1797461757\t1797461757\t0\tit's \"q\"; $(id)\n"
        + "W\t$0\t@0\t0\t1\t0\t0\tzsh\nW\t$0\t@1\t1\t0\t0\t1\tnvim\nW\t$1\t@2\t0\t1\t1\t0\tlogs\n"
        + "C\t$0\t1797461758\t1797461758\t80\t24\t/dev/pts/5\n"

    init() {
        let waits = waits
        tabs = TerminalTabs(
            services: TabServices(
                connector: server, hosts: nil, network: network, reconnectPolicy: TabTest.policy,
                viabilityGrace: .milliseconds(200),
                sleep: { duration in
                    // Records the wait, but lists again after a few milliseconds.
                    try await waits.sleep(duration == TmuxBrowser.refreshInterval ? .milliseconds(20) : duration)
                }),
            makeTerminal: { _ in FakeTerminal() })
        server.onConnect { $0.answer("tmux -u list-sessions", with: Self.list) }
    }

    // MARK: - Where it lists

    @Test func listsOverTheConnectionOfATabConnectedToTheHost() async throws {
        let host = TabTest.host()
        let tab = try await activeTab(host)
        let browser = tabs.tmuxBrowser(for: host)

        let run = Task { await browser.run() }
        await waitUntil { browser.listed != nil }

        let sessions = try #require(browser.listed?.sessions)
        #expect(sessions.map(\.name) == ["main", "it's \"q\"; $(id)"])
        #expect(sessions.first?.windows.map(\.hasBell) == [false, true])
        #expect(sessions.last?.windows.map(\.hasActivity) == [true])
        #expect(sessions.first?.clients.count == 1)
        #expect(!browser.usesOwnConnection)
        #expect(server.connections.count == 1)
        #expect(server.connections.first?.commands.prefix(2) == ["tmux -V", Tmux.snapshotCommand])
        run.cancel()
        await run.value
        #expect(tab.state == .active)
        #expect(server.connections.first?.isClosed == false)
        await tabs.close(tab).value
    }

    /// Without a tab connected to the host, the browser connects as a tab does, and closes its
    /// connection once it stops.
    @Test func withoutATabItMakesAConnectionOfItsOwnAndClosesItOnceItStops() async throws {
        let browser = tabs.tmuxBrowser(for: TabTest.host())

        let run = Task { await browser.run() }
        await waitUntil { browser.listed != nil }

        #expect(browser.usesOwnConnection)
        #expect(browser.listed?.sessions.count == 2)
        let connection = try #require(server.connections.first)
        #expect(server.connections.count == 1)
        #expect(server.routes.first?.hops.map(\.name) == ["nas"])
        #expect(!connection.isClosed)
        run.cancel()
        await run.value
        #expect(connection.isClosed)
        #expect(connection.shellSizes.isEmpty)
    }

    /// A server that allows one session a connection (`MaxSessions 1`) refuses a hidden channel
    /// beside a tab's shell: the browser lists over a connection of its own, and leaves the tab's be.
    @Test func serverThatRefusesASecondChannelGetsAConnectionOfTheBrowsersOwn() async throws {
        server.onConnect { connection in
            connection.answer("tmux -u list-sessions", with: Self.list)
            connection.refuseChannelsBesideTheShell()
        }
        let host = TabTest.host()
        let tab = try await activeTab(host)
        let browser = tabs.tmuxBrowser(for: host)

        let run = Task { await browser.run() }
        await waitUntil { browser.listed != nil }

        #expect(browser.listed?.sessions.count == 2)
        #expect(browser.usesOwnConnection)
        #expect(server.connections.count == 2)
        // The browser asks over the tab's connection no more.
        await waitUntil { (server.connections.last?.commands.count ?? 0) >= 4 }
        #expect(server.connections.first?.commands == ["tmux -V"])
        run.cancel()
        await run.value
        #expect(server.connections.last?.isClosed == true)
        #expect(server.connections.first?.isClosed == false)
        #expect(tab.state == .active)
        await tabs.close(tab).value
    }

    /// A tab that connects while the browser lists over its own connection takes over: the
    /// browser's connection closes.
    @Test func tabThatConnectsMeanwhileTakesOverFromTheBrowsersConnection() async throws {
        let host = TabTest.host()
        let browser = tabs.tmuxBrowser(for: host)
        let run = Task { await browser.run() }
        await waitUntil { browser.listed != nil }
        let own = try #require(server.connections.first)

        let tab = try await activeTab(host)
        await waitUntil { own.isClosed }

        #expect(own.isClosed)
        await waitUntil { !browser.usesOwnConnection }
        #expect(!browser.usesOwnConnection)
        run.cancel()
        await run.value
        await tabs.close(tab).value
    }

    // MARK: - When it lists

    /// It lists again every few seconds while it runs, and never once it stopped.
    @Test func listsAgainEveryFewSecondsWhileItRunsAndNeverAfter() async throws {
        let browser = tabs.tmuxBrowser(for: TabTest.host())
        let run = Task { await browser.run() }
        await waitUntil { browser.listed != nil }
        let connection = try #require(server.connections.first)

        await waitUntil { connection.commands.count(where: { $0 == Tmux.snapshotCommand }) >= 3 }
        #expect(connection.commands.count(where: { $0 == Tmux.snapshotCommand }) >= 3)
        // The server's tmux is checked once.
        #expect(connection.commands.count(where: { $0 == "tmux -V" }) == 1)
        #expect(waits.durations.contains(.milliseconds(20)))
        run.cancel()
        await run.value
        let listed = connection.commands.count
        try await Task.sleep(for: .milliseconds(150))

        #expect(connection.commands.count == listed)
        await browser.refresh()
        #expect(connection.commands.count == listed)
        #expect(server.connections.count == 1)
    }

    /// Pull to refresh while a listing is under way waits for it, and asks no more.
    @Test func refreshWhileListingWaitsForTheListingUnderWay() async throws {
        let browser = tabs.tmuxBrowser(for: TabTest.host())
        let run = Task { await browser.run() }
        await waitUntil { browser.listed != nil }

        async let first: Void = browser.refresh()
        async let second: Void = browser.refresh()
        _ = await (first, second)

        #expect(browser.listed?.sessions.count == 2)
        run.cancel()
        await run.value
    }

    /// The screen starts another run while the one it cancelled still ends, as when Shello comes back
    /// to the front: the browser keeps listing.
    @Test func runStartedWhileTheLastOneEndsKeepsListing() async throws {
        let browser = tabs.tmuxBrowser(for: TabTest.host())
        let first = Task { await browser.run() }
        await waitUntil { browser.listed != nil }

        first.cancel()
        let second = Task { await browser.run() }
        await first.value
        let connections = server.connections.count
        await waitUntil {
            (server.connections.last?.commands.count ?? 0) >= 3 && !(server.connections.last?.isClosed ?? true)
        }

        #expect(server.connections.last?.isClosed == false)
        #expect(server.connections.count <= connections + 1)
        second.cancel()
        await second.value
        #expect(server.connections.allSatisfy { $0.isClosed })
    }

    // MARK: - What it says

    @Test func olderTmuxSaysWhichVersionIsNeeded() async throws {
        server.setTmux(.installed("tmux 3.0\n"))
        let browser = tabs.tmuxBrowser(for: TabTest.host())

        let run = Task { await browser.run() }
        await waitUntil { browser.state != .loading && browser.state != .connecting }

        #expect(browser.state == .tooOld(try #require(TmuxVersion(name: "3.0"))))
        #expect(server.connections.first?.commands == ["tmux -V"])
        run.cancel()
        await run.value
        #expect(server.connections.first?.isClosed == true)
    }

    @Test func missingTmuxSaysSo() async throws {
        server.setTmux(.missing)
        let browser = tabs.tmuxBrowser(for: TabTest.host())

        let run = Task { await browser.run() }
        await waitUntil { browser.state != .loading && browser.state != .connecting }

        #expect(browser.state == .missing)
        run.cancel()
        await run.value
    }

    @Test func noSessionsIsAnEmptyList() async throws {
        server.onConnect { $0.answer("tmux -u list-sessions", with: "") }
        let browser = tabs.tmuxBrowser(for: TabTest.host())

        let run = Task { await browser.run() }
        await waitUntil { browser.listed != nil }

        #expect(browser.listed == .empty)
        run.cancel()
        await run.value
    }

    /// A connection that cannot be made says why, and nothing is left open.
    @Test func connectionThatFailsSaysWhy() async throws {
        server.queue(.fails(.unreachable("Connection refused")))
        let browser = tabs.tmuxBrowser(for: TabTest.host())

        let run = Task { await browser.run() }
        await waitUntil { browser.state != .loading && browser.state != .connecting }

        guard case .failed(let reason) = browser.state else {
            Issue.record("Not failed: \(browser.state)")
            return
        }
        #expect(reason.contains("Connection refused"))
        run.cancel()
        await run.value
        #expect(server.connections.allSatisfy { $0.isClosed })
    }

    /// The browser's connection asks to trust the host key as a tab's does; declined, the browser
    /// says it did not sign in.
    @Test func trustQuestionDeclinedSaysTheBrowserDidNotSignIn() async throws {
        server.queue(.asks([.trust(TerminalTabsTests.hostKey)]))
        let browser = tabs.tmuxBrowser(for: TabTest.host())
        let run = Task { await browser.run() }
        await waitUntil { browser.trustQuestion != nil }
        let question = try #require(browser.trustQuestion)
        #expect(browser.prompt == .trust(question))

        browser.answerTrust(false, to: question)
        await waitUntil { browser.state != .connecting }

        #expect(browser.state == .failed("Shello didn’t sign in to list the tmux sessions."))
        #expect(browser.trustQuestion == nil)
        run.cancel()
        await run.value
    }

    @Test func trustQuestionAnsweredListsTheSessions() async throws {
        server.queue(.asks([.trust(TerminalTabsTests.hostKey)]))
        let browser = tabs.tmuxBrowser(for: TabTest.host())
        let run = Task { await browser.run() }
        await waitUntil { browser.trustQuestion != nil }

        browser.answerTrust(true, to: try #require(browser.trustQuestion))
        await waitUntil { browser.listed != nil }

        #expect(browser.listed?.sessions.count == 2)
        run.cancel()
        await run.value
        #expect(server.connections.allSatisfy { $0.isClosed })
    }

    /// The browser stops while it asks: the question goes, and no connection is left open.
    @Test func stoppingWhileAQuestionWaitsLeavesNothingOpen() async throws {
        server.queue(.asks([.signIn(TerminalTabsTests.challenge)]))
        let browser = tabs.tmuxBrowser(for: TabTest.host())
        let run = Task { await browser.run() }
        await waitUntil { browser.isSigningIn }
        #expect(browser.prompt == .signIn)

        run.cancel()
        await run.value

        #expect(browser.prompt == nil)
        #expect(server.connections.allSatisfy { $0.isClosed })
    }

    @Test func hostKeyThatChangedSendsTheUserToATab() {
        let host = TabTest.host()
        let bastion = TabTest.host("bastion")
        let presented = HostKey(algorithm: "ssh-ed25519", wireRepresentation: Data([3]), fingerprint: "SHA256:Aw")
        let trusted = TrustedHostKey(key: TerminalTabsTests.hostKey, trustedAt: .now)
        #expect(
            TmuxBrowser.reason(for: ConnectError.hostKeyChanged(host.server, trusted: trusted, presented: presented))
                == "The server’s host key changed. Connect in a tab to review the new key.")
        #expect(
            TmuxBrowser.reason(
                for: JumpHostError(
                    jumpHost: bastion,
                    error: ConnectError.hostKeyChanged(bastion.server, trusted: trusted, presented: presented)))
                == "The host key of the jump host bastion changed. Connect in a tab to review the new key.")
        #expect(
            TmuxBrowser.reason(for: ConnectError.signInCancelled) == "Shello didn’t sign in to list the tmux sessions.")
    }

    // MARK: - Attaching a session

    /// Attach opens a tab that attaches the chosen session as auto-attach does, whatever the host's
    /// own session, and so does each reconnect.
    @Test func attachOpensATabThatAttachesTheChosenSessionAgainOnEachConnection() async throws {
        var host = TabTest.host()
        host.tmuxAutoAttach = true
        host.tmuxSessionName = "main"
        let session = try #require(TmuxChosenSession(name: "deploy"))

        let tab = try await promptedTab { tabs.open(host, tmuxSession: session) }
        #expect(server.connections.first?.shell.input == " tmux -u new-session -A -s 'deploy'\r")
        #expect(tab.tmuxSession == session)

        server.lastConnection?.lose()
        await waitUntil { server.connections.count == 2 && server.lastConnection?.shellSizes.isEmpty == false }
        server.lastConnection?.shell.print("$ ")
        await waitUntil { tab.connectionCount == 2 && tab.state == .active }

        #expect(server.lastConnection?.shell.input == " tmux -u new-session -A -s 'deploy'\r")
        await tabs.close(tab).value
    }

    /// A name a host's session could not have is never typed: the tab attaches the session running
    /// under it by its identifier, on each connection.
    @Test func otherNameIsAttachedByItsIdentifierOnEachConnection() async throws {
        let name = "it's \"q\"; $(touch /tmp/pwned) zürich"
        server.onConnect { $0.answer("tmux -u list-sessions", with: "$0\t1\t1\t2\tmain\n$4\t1\t0\t1\t\(name)\n") }
        let session = try #require(TmuxChosenSession(name: name))

        let tab = try await promptedTab { tabs.open(TabTest.host(), tmuxSession: session) }
        #expect(server.connections.first?.shell.input == " tmux -u attach-session -t '$4'\r")
        guard case .attaching(let attach, _)? = tab.tmux else {
            Issue.record("Not attached: \(String(describing: tab.tmux))")
            return
        }
        #expect(attach.sessionName == name)

        server.lastConnection?.lose()
        await waitUntil { server.connections.count == 2 && server.lastConnection?.shellSizes.isEmpty == false }
        server.lastConnection?.shell.print("$ ")
        await waitUntil { tab.connectionCount == 2 && tab.state == .active }

        #expect(server.lastConnection?.shell.input == " tmux -u attach-session -t '$4'\r")
        // The name went to no command: the tab found the session by its listed name.
        #expect(server.connections.allSatisfy { !$0.commands.contains { $0.contains("touch") } })
        await tabs.close(tab).value
    }

    /// Attach a session a tab of the window already shows brings that tab to the front: the tab
    /// attached from the browser, or one whose host's auto-attach attached it.
    @Test func attachingASessionATabShowsSelectsThatTab() async throws {
        var host = TabTest.host()
        host.tmuxAutoAttach = true
        host.tmuxSessionName = "main"
        let autoAttached = try await promptedTab { tabs.open(host) }
        let deploy = try #require(TmuxChosenSession(name: "deploy"))
        let attached = try await promptedTab { tabs.open(host, tmuxSession: deploy) }
        #expect(tabs.tabs.count == 2)

        let main = tabs.open(host, tmuxSession: try #require(TmuxChosenSession(name: "main")))
        #expect(main === autoAttached)
        #expect(tabs.selectedTabID == autoAttached.id)
        #expect(tabs.open(host, tmuxSession: deploy) === attached)
        #expect(tabs.selectedTabID == attached.id)
        #expect(tabs.tabs.count == 2)
        #expect(tabs.tab(of: TabTest.host("other").id, showing: deploy) == nil)
        for tab in tabs.tabs {
            await tabs.close(tab).value
        }
    }

    /// Tabs remember their own sessions, and restored tabs come back to them.
    @Test func restoredTabsComeBackToTheirOwnSessions() async throws {
        let host = TabTest.host()
        let deploy = try #require(TmuxChosenSession(name: "deploy"))
        let tab = try await promptedTab { tabs.open(host, tmuxSession: deploy) }
        _ = try await promptedTab { tabs.open(host) }

        let remembered = tabs.remembered
        #expect(remembered.tmuxSessions == [deploy, nil])
        await tabs.close(tab).value
        for open in tabs.tabs {
            await tabs.close(open).value
        }

        tabs.restore([host, host], tmuxSessions: remembered.tmuxSessions, selecting: 0)
        #expect(tabs.tabs.map(\.tmuxSession) == [deploy, nil])
        tabs.isOnScreen = true
        let restored = try #require(tabs.tabs.first)
        await waitUntil { server.lastConnection?.shellSizes.isEmpty == false }
        server.lastConnection?.shell.print("$ ")
        await waitUntil { restored.state == .active }
        #expect(server.lastConnection?.shell.input == " tmux -u new-session -A -s 'deploy'\r")
        for open in tabs.tabs {
            await tabs.close(open).value
        }
    }

    // MARK: - Helpers

    /// Opens a tab with `open`, waits until its shell opened, has it show a prompt, and waits until
    /// the tab is active.
    private func promptedTab(_ open: () -> TerminalTab<FakeTerminal>) async throws -> TerminalTab<FakeTerminal> {
        let connections = server.connections.count
        let tab = open()
        await waitUntil { server.connections.count > connections && server.lastConnection?.shellSizes.isEmpty == false }
        server.lastConnection?.shell.print("$ ")
        await waitUntil { tab.state == .active }
        try #require(tab.state == .active)
        return tab
    }

    // MARK: - The pane map

    /// A tap on a pane selects it on the connection the browser lists over, by identifiers, then
    /// lists again, so that the map shows the server's state.
    @Test func selectingAPaneRunsOnTheTabsConnectionAndListsAgain() async throws {
        let host = TabTest.host()
        let tab = try await activeTab(host)
        let browser = tabs.tmuxBrowser(for: host)
        let run = Task { await browser.run() }
        await waitUntil { browser.listed != nil }
        let connection = try #require(server.connections.first)
        let listings = connection.commands.count(where: { $0 == Tmux.snapshotCommand })
        let target = try #require(TmuxPaneTarget(session: "$0", window: "@1", pane: "%4"))

        #expect(await browser.select(target) == .selected)

        #expect(connection.commands.contains("tmux select-pane -t '$0:@1.%4' ';' select-window -t '$0:@1'"))
        #expect(connection.commands.count(where: { $0 == Tmux.snapshotCommand }) > listings)
        #expect(server.connections.count == 1)
        run.cancel()
        await run.value
        await tabs.close(tab).value
    }

    @Test func selectingAPaneOnceTheBrowserStoppedSelectsNothing() async throws {
        let browser = tabs.tmuxBrowser(for: TabTest.host())
        let target = try #require(TmuxPaneTarget(session: "$0", window: "@1", pane: "%4"))

        #expect(await browser.select(target) == .failed("The tmux browser isn’t listing."))
        #expect(server.connections.isEmpty)
    }

    // MARK: - Actions

    /// An action runs on the connection the browser lists over, as one tmux command by identifiers,
    /// then the browser lists again.
    @Test func actionRunsOnTheTabsConnectionAndListsAgain() async throws {
        let host = TabTest.host()
        let tab = try await activeTab(host)
        let browser = tabs.tmuxBrowser(for: host)
        let run = Task { await browser.run() }
        await waitUntil { browser.listed != nil }
        let connection = try #require(server.connections.first)
        let listings = connection.commands.count(where: { $0 == Tmux.snapshotCommand })
        let window = try #require(TmuxWindowTarget(session: "$0", window: "@1"))

        #expect(await browser.perform(.killWindow(window)) == .done(.done))

        #expect(connection.commands.contains("tmux kill-window -t '$0:@1'"))
        #expect(connection.commands.count(where: { $0 == Tmux.snapshotCommand }) > listings)
        #expect(server.connections.count == 1)
        run.cancel()
        await run.value
        await tabs.close(tab).value
    }

    @Test func actionOnceTheBrowserStoppedDoesNothing() async throws {
        let browser = tabs.tmuxBrowser(for: TabTest.host())
        let session = try #require(TmuxSessionTarget(session: "$0"))

        #expect(await browser.perform(.killSession(session)) == .failed("The tmux browser isn’t listing."))
        #expect(server.connections.isEmpty)
    }

    /// A session renamed in the browser stays the session of the tabs that show it: the tab its
    /// host's auto-attach attached, and the tab attached from the browser, which reattach it under
    /// its new name and remember it so.
    @Test func tabsThatShowARenamedSessionKeepIt() async throws {
        var host = TabTest.host()
        host.tmuxAutoAttach = true
        host.tmuxSessionName = "main"
        let autoAttached = try await promptedTab { tabs.open(host) }
        let browser = tabs.tmuxBrowser(for: host)
        let run = Task { await browser.run() }
        await waitUntil { browser.listed != nil }
        let connection = try #require(server.connections.first)
        connection.answer("tmux -u rename-session", with: "S\t$0\tmy work\n")
        let session = try #require(TmuxSessionTarget(session: "$0"))

        #expect(await browser.perform(.renameSession(session, to: "my work")) == .done(.renamed("my work")))

        let renamed = try #require(TmuxChosenSession(name: "my work"))
        #expect(autoAttached.tmuxSession == renamed)
        #expect(tabs.remembered.tmuxSessions == [renamed])
        #expect(tabs.tab(of: host.id, showing: renamed) === autoAttached)
        run.cancel()
        await run.value
        await tabs.close(autoAttached).value
    }

    private func activeTab(_ host: Host) async throws -> TerminalTab<FakeTerminal> {
        let tab = tabs.open(host)
        await waitUntil { tab.state == .active }
        try #require(tab.state == .active)
        return tab
    }
}

extension TmuxBrowser {
    /// The sessions the browser shows, if it lists any.
    var listed: TmuxSnapshot? {
        if case .listed(let snapshot) = state { snapshot } else { nil }
    }
}
