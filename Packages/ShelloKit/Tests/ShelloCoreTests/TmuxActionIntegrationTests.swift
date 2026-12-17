import Foundation
import ShelloModel
import ShelloSSH
import ShelloTmux
import Testing

@testable import ShelloCore

/// The tmux actions (README section 8) against the test servers' tmux (TestServers/README.md): each
/// action carried out by the tmux browser, then the server's state checked with tmux's list commands
/// on a hidden channel of the test's own. Names with spaces, quotes, `;`, `$()`, `#{…}`, `#()` and
/// non-ASCII letters make and rename exactly that, and run nothing; an action on what has gone does
/// nothing; and a second client, attached over SSH with a terminal as `ssh -t host tmux attach`
/// does, is detached, and then every client. Each test skips, saying why, when its server, or its
/// server's tmux, is not there.
@MainActor
@Suite(.serialized, .enabled(TestServer.notRunning) { await TestServer.isRunning }, .timeLimit(.minutes(3)))
struct TmuxActionIntegrationTests {
    let test: TestConnector

    init() throws {
        test = try TestConnector()
    }

    /// On each test server with tmux the browser can list (3.7c on 2222, 3.4 on 2223, or this Mac's
    /// as CI runs it), through a browser of its own connection: new session, new window, rename of
    /// both, both splits, selecting a window and a pane without attaching, and kills of a pane, a
    /// window and the session, each checked in tmux's own lists.
    @Test(.enabled(TmuxTestServer.noTmux) { await TmuxTestServer.hasTmux })
    func eachActionChangesTheServerAsAsked() async throws {
        var checked: [String] = []
        for port in TmuxTestServer.portsWithTmux {
            guard let queries = try? await TmuxTestServer.signedInConnection(port: port, test: test) else { continue }
            defer { Task { await queries.close() } }
            guard case .available(let version) = try await Tmux.check(on: queries),
                version.isAtLeast(Tmux.browserMinimumRelease)
            else { continue }
            let name = TmuxTestServer.uniqueSessionName()
            let marker = UUID().uuidString.prefix(8)
            do {
                try await carryOutEachAction(name, marker: marker, port: port, version: version, on: queries)
                checked.append("tmux \(version) on port \(port)")
            } catch {
                await Self.kill(name, marker: marker, on: queries)
                throw error
            }
            await Self.kill(name, marker: marker, on: queries)
        }
        print(checked.joined(separator: "; "))
        #expect(!checked.isEmpty)
    }

    private func carryOutEachAction(
        _ name: String, marker: Substring, port: UInt16, version: TmuxVersion, on queries: SSHConnection
    ) async throws {
        let host = try test.keyHost(port: port)
        try await test.hostKeys.trust(TestServer.hostKeyA, of: host.server)
        let browser = tabs().tmuxBrowser(for: host)
        let run = Task { await browser.run() }
        defer { run.cancel() }
        await waitUntil(timeout: .seconds(30)) { browser.listed != nil }
        try #require(browser.listed != nil, "\(browser.state)")

        // New session: started detached under exactly its name.
        let started = await browser.perform(.newSession(try #require(TmuxSessionName(name))))
        guard case .done(.startedSession(let id, let startedName)) = started else {
            Issue.record("tmux \(version): \(started)")
            return
        }
        #expect(startedName == name)
        var session = try #require(try await Self.session(id, on: queries))
        #expect(session.name == name && session.attachedClients == 0 && session.windows.count == 1)
        let target = try #require(TmuxSessionTarget(session: id))

        // New window, named with everything a shell or tmux would read, ending in `;`.
        let windowName = Self.exoticName(marker, ending: ";")
        guard case .done(.pane(let made)) = await browser.perform(.newWindow(target, name: windowName)) else {
            Issue.record("tmux \(version): no new window")
            return
        }
        session = try #require(try await Self.session(id, on: queries))
        #expect(session.windows.count == 2)
        let newWindow = try #require(session.windows.first { $0.id == made.window })
        #expect(TmuxName.unescaped(newWindow.name) == Array(windowName.utf8), "tmux \(version): \(newWindow.name)")
        #expect(newWindow.isActive)

        // Rename of both, to such names: exactly that, and nothing ran.
        let sessionName = Self.exoticName(marker, ending: " Grüße")
        #expect(await browser.perform(.renameSession(target, to: sessionName)) == .done(.renamed(sessionName)))
        let window = try #require(TmuxWindowTarget(session: id, window: made.window))
        let renamedWindow = "w2 " + Self.exoticName(marker, ending: "\\;")
        let renamed = await browser.perform(.renameWindow(window, to: renamedWindow))
        session = try #require(try await Self.session(id, on: queries))
        #expect(TmuxName.unescaped(session.name) == Array(sessionName.utf8), "tmux \(version): \(session.name)")
        let listedWindow = try #require(session.windows.first { $0.id == made.window })
        #expect(TmuxName.unescaped(listedWindow.name) == Array(renamedWindow.utf8), "tmux \(version)")
        #expect(renamed == .done(.renamed(listedWindow.name)))
        #expect(try await TmuxBrowserIntegrationTests.ranNothing(marker, on: queries))

        // Splits: right, then down on the new pane; each new pane is the active one.
        let first = try #require(TmuxPaneTarget(session: id, window: made.window, pane: made.pane))
        guard case .done(.pane(let right)) = await browser.perform(.split(first, .right)),
            let rightPane = TmuxPaneTarget(session: id, window: right.window, pane: right.pane),
            case .done(.pane(let below)) = await browser.perform(.split(rightPane, .down))
        else {
            Issue.record("tmux \(version): no split")
            return
        }
        session = try #require(try await Self.session(id, on: queries))
        let panes = try #require(session.windows.first { $0.id == made.window }?.panes)
        #expect(panes.map(\.id) == [made.pane, right.pane, below.pane])
        #expect(panes[1].left > 0 && panes[1].top == 0, "The right one is right of the first")
        #expect(panes[2].left == panes[1].left && panes[2].top > 0, "The one below is under the right one")
        #expect(panes.map(\.isActive) == [false, false, true])

        // Select without attaching: window 0, then the first pane of the new window.
        let firstWindow = try #require(session.windows.first)
        let window0 = try #require(TmuxWindowTarget(session: id, window: firstWindow.id))
        #expect(await browser.perform(.selectWindow(window0)) == .done(.done))
        #expect(try await TmuxPaneMapIntegrationTests.current(of: id, on: queries).hasPrefix(window0.window + " "))
        #expect(await browser.perform(.selectPane(first)) == .done(.done))
        #expect(try await TmuxPaneMapIntegrationTests.current(of: id, on: queries) == "\(made.window) \(made.pane)")
        #expect(try await Self.session(id, on: queries)?.attachedClients == 0)

        // Kill a pane, then the window: each goes, and the rest stays.
        #expect(await browser.perform(.killPane(rightPane)) == .done(.done))
        session = try #require(try await Self.session(id, on: queries))
        #expect(session.windows.first { $0.id == made.window }?.panes.map(\.id) == [made.pane, below.pane])
        #expect(await browser.perform(.killPane(rightPane)) == .done(.gone))
        #expect(await browser.perform(.killWindow(window)) == .done(.done))
        session = try #require(try await Self.session(id, on: queries))
        #expect(session.windows.map(\.id) == [window0.window])
        // What has gone stays gone: nothing lands elsewhere.
        #expect(await browser.perform(.renameWindow(window, to: "x")) == .done(.gone))
        #expect(await browser.perform(.split(first, .right)) == .done(.gone))
        #expect(try await Self.session(id, on: queries)?.windows.count == 1)

        // Kill the session.
        #expect(await browser.perform(.killSession(target)) == .done(.done))
        #expect(try await Self.session(id, on: queries) == nil)
        #expect(await browser.perform(.killSession(target)) == .done(.gone))
        #expect(try await TmuxBrowserIntegrationTests.ranNothing(marker, on: queries))
    }

    /// Ends the session `name`, or the one renamed to a name with `marker` in it, by its identifier.
    static func kill(_ name: String, marker: Substring, on queries: SSHConnection) async {
        guard let sessions = try? await Tmux.snapshot(on: queries).sessions else { return }
        for session in sessions where session.name == name || session.name.contains(marker) {
            _ = try? await queries.run("tmux kill-session -t '\(session.id)'")
        }
    }

    /// A tmux name with what a shell or tmux would read: spaces, quotes, `;`, `$()`, `#{…}`, `#()` and
    /// non-ASCII letters, whose commands would leave a file named after `marker` in /tmp if they ran
    /// (`TmuxBrowserIntegrationTests.ranNothing(_:on:)`), then `ending`.
    static func exoticName(_ marker: Substring, ending: String) -> String {
        "it's \"q\"; $(touch /tmp/shello-dollar-\(marker)) #{session_id} #(touch /tmp/shello-hash-\(marker)) "
            + "zürich\(ending)"
    }

    /// A session started with a name the browser checks (`TmuxSessionName`) is refused when another
    /// session has it, in tmux's own words.
    @Test(.enabled(TmuxTestServer.noTmux) { await TmuxTestServer.hasTmux })
    func newSessionUnderATakenNameSaysWhy() async throws {
        let name = TmuxTestServer.uniqueSessionName()
        let queries = try await TmuxTestServer.signedInConnection(port: TestServer.port, test: test)
        defer { Task { await queries.close() } }
        do {
            try await TmuxBrowserIntegrationTests.start(name, window: "first", on: queries)
            await #expect(throws: TmuxError.commandFailed(exitStatus: 1, "duplicate session: \(name)")) {
                try await Tmux.perform(.newSession(try #require(TmuxSessionName(name))), on: queries)
            }
        } catch {
            await TmuxBrowserIntegrationTests.kill([name], on: queries)
            throw error
        }
        await TmuxBrowserIntegrationTests.kill([name], on: queries)
    }

    /// Two clients attached over SSH with a terminal, as `ssh -t host tmux attach` attaches one: the
    /// browser detaches the first, while the second stays, and then every client. A client that no
    /// longer shows the session is left alone.
    @Test(.enabled(TmuxTestServer.noTmux) { await TmuxTestServer.hasTmux })
    func detachesOneClientAndThenAll() async throws {
        let name = TmuxTestServer.uniqueSessionName()
        let other = TmuxTestServer.uniqueSessionName()
        let queries = try await TmuxTestServer.signedInConnection(port: TestServer.port, test: test)
        defer { Task { await queries.close() } }
        var clients: [SSHConnection] = []
        var readers: [Task<Void, Never>] = []
        do {
            try await TmuxBrowserIntegrationTests.start(name, window: "first", on: queries)
            try await TmuxBrowserIntegrationTests.start(other, window: "first", on: queries)
            let id = try #require(try await Tmux.snapshot(on: queries).sessions.first { $0.name == name }?.id)
            let tmux = String(decoding: try await queries.run("command -v tmux").output, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            for _ in 0..<2 {
                let connection = try await TmuxTestServer.signedInConnection(port: TestServer.port, test: test)
                clients.append(connection)
                let shell = try await connection.openShell(
                    terminalType: "xterm-256color", size: TerminalSize(columns: 80, rows: 24))
                // Reads what tmux draws, so that the terminal never stops it.
                readers.append(
                    Task {
                        do {
                            for try await _ in shell.output {}
                        } catch {}
                    })
                shell.send(Array(" exec '\(tmux)' -u attach-session -t '\(id)'\r".utf8))
            }
            _ = try await TmuxTestServer.waitForSession(name, attachedClients: 2, on: queries)
            let listed = try #require(try await Self.session(id, on: queries))
            #expect(listed.clients.count == 2)
            let host = try test.keyHost()
            try await test.hostKeys.trust(TestServer.hostKeyA, of: host.server)
            let browser = tabs().tmuxBrowser(for: host)
            let run = Task { await browser.run() }
            defer { run.cancel() }
            await waitUntil(timeout: .seconds(30)) { browser.listed != nil }

            // A client of the session, as if it showed another one: left alone.
            let otherID = try #require(try await Tmux.snapshot(on: queries).sessions.first { $0.name == other }?.id)
            let notOfOther = try #require(TmuxClientTarget(session: otherID, name: listed.clients[0].name))
            #expect(await browser.perform(.detachClient(notOfOther)) == .done(.gone))
            #expect(try await Self.session(id, on: queries)?.clients.count == 2)

            let first = try #require(TmuxClientTarget(session: id, name: listed.clients[0].name))
            #expect(await browser.perform(.detachClient(first)) == .done(.done))
            _ = try await TmuxTestServer.waitForSession(name, attachedClients: 1, on: queries)
            #expect(try await Self.session(id, on: queries)?.clients.map(\.name) == [listed.clients[1].name])

            let session = try #require(TmuxSessionTarget(session: id))
            #expect(await browser.perform(.detachAllClients(session)) == .done(.done))
            _ = try await TmuxTestServer.waitForSession(name, attachedClients: 0, on: queries)
            #expect(try await Self.session(id, on: queries)?.clients.isEmpty == true)
            // With no client attached anywhere, detaching all does nothing, and says nothing.
            #expect(await browser.perform(.detachAllClients(session)) == .done(.done))
        } catch {
            for reader in readers { reader.cancel() }
            for client in clients { await client.close() }
            await TmuxBrowserIntegrationTests.kill([name, other], on: queries)
            throw error
        }
        for reader in readers { reader.cancel() }
        for client in clients { await client.close() }
        await TmuxBrowserIntegrationTests.kill([name, other], on: queries)
    }

    // MARK: - Helpers

    private func tabs() -> TerminalTabs<FakeTerminal> {
        TerminalTabs(
            services: TabServices(
                connector: test.connector, hosts: test.hosts, network: FakeNetworkMonitor(),
                reconnectPolicy: .standard),
            makeTerminal: { _ in FakeTerminal() })
    }

    /// The session `id` as tmux's lists give it now, on a hidden channel of the test's own; nil once
    /// it has gone.
    static func session(_ id: String, on queries: SSHConnection) async throws -> TmuxSnapshot.Session? {
        try await Tmux.snapshot(on: queries).sessions.first { $0.id == id }
    }
}
