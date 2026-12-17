import Foundation
import ShelloModel
import ShelloSSH
import ShelloTmux
import Testing

@testable import ShelloCore

/// The tmux browser (README section 8) against the test servers' tmux (TestServers/README.md): it
/// lists sessions with several windows, attached clients and the bell flag, over a tab's connection
/// and over its own, directly and through a jump host, and closes its own once it stops; a server
/// that allows one session a connection still gets its sessions listed while a tab is connected.
/// Names with spaces, quotes, `;`, `$()`, `#()` and non-ASCII come back unchanged and never run, and a
/// tab attaches such a session, and comes back to it on reconnect and once restored. Each test
/// skips, saying why, when its server, or its server's tmux, is not there.
@MainActor
@Suite(.serialized, .enabled(TestServer.notRunning) { await TestServer.isRunning }, .timeLimit(.minutes(3)))
struct TmuxBrowserIntegrationTests {
    let test: TestConnector

    init() throws {
        test = try TestConnector()
    }

    /// A session with three windows, the second of which rang the bell, attached by a tab, and one
    /// whose name has everything a shell or tmux would read: both are listed as they are, over the
    /// tab's connection, and nothing in the name ran.
    @Test(.enabled(TmuxTestServer.noTmux) { await TmuxTestServer.hasTmux })
    func listsWindowsClientsAndTheBellOverATabsConnection() async throws {
        let session = TmuxTestServer.uniqueSessionName()
        let marker = UUID().uuidString.prefix(8)
        let exotic = Self.exoticName(marker)
        let queries = try await TmuxTestServer.signedInConnection(port: TestServer.port, test: test)
        defer { Task { await queries.close() } }
        do {
            try await Self.startSessionWithABell(session, on: queries)
            try await Self.start(exotic, window: "w;$(id) zürich", on: queries)
            var host = try test.keyHost()
            host.tmuxAutoAttach = true
            host.tmuxSessionName = session
            try await test.hostKeys.trust(TestServer.hostKeyA, of: host.server)
            let tabs = tabs()
            let tab = tabs.open(host)
            await waitUntil(timeout: .seconds(30)) { tab.state == .active }
            try #require(tab.state == .active)
            _ = try await TmuxTestServer.waitForSession(session, attachedClients: 1, on: queries)
            let browser = tabs.tmuxBrowser(for: host)

            let run = Task { await browser.run() }
            await waitUntil(timeout: .seconds(30)) { browser.listed != nil }

            #expect(!browser.usesOwnConnection)
            let listed = try #require(browser.listed?.sessions.first { $0.name == session })
            #expect(listed.attachedClients == 1)
            #expect(listed.clients.count == 1)
            #expect(listed.windows.map(\.name) == ["first", "second", "third"])
            #expect(listed.windows.map(\.isActive) == [true, false, false])
            #expect(listed.windows.map(\.hasBell) == [false, true, false])
            let other = try #require(
                browser.listed?.sessions.first { $0.name == exotic }, "\(String(describing: browser.listed))")
            #expect(other.attachedClients == 0)
            #expect(other.windows.map(\.name) == ["w;$(id) zürich"])
            run.cancel()
            await run.value
            #expect(try await Self.ranNothing(marker, on: queries))
            await tabs.close(tab).value
        } catch {
            await Self.kill([session, exotic], on: queries)
            throw error
        }
        await Self.kill([session, exotic], on: queries)
    }

    /// Without a tab, the browser connects through the host's jump host, lists, and closes its
    /// connection once it stops.
    @Test(.enabled(TestServer.jumpServersNotRunning) { await TestServer.areJumpServersRunning })
    func listsThroughAJumpHostOverItsOwnConnectionAndClosesIt() async throws {
        guard await TmuxTestServer.hasTmux else { return }
        let session = TmuxTestServer.uniqueSessionName()
        let queries = try await TmuxTestServer.signedInConnection(port: TestServer.port, test: test)
        defer { Task { await queries.close() } }
        do {
            try await Self.startSessionWithABell(session, on: queries)
            let proxy = try await FaultyProxy(to: 2224)
            var bastion = try test.keyHost(port: proxy.port)
            bastion.name = "bastion"
            bastion.address = "127.0.0.1"
            var web = try test.keyHost()
            web.name = "web-01"
            let reached = TestServer.reachedFromAnother(port: TestServer.port)
            web.address = reached.address
            web.port = reached.port
            web.jumpHostIDs = [bastion.id]
            try await test.hosts.create(bastion)
            try await test.hosts.create(web)
            for hop in [bastion, web] {
                try await test.hostKeys.trust(TestServer.hostKeyA, of: hop.server)
            }
            let browser = tabs().tmuxBrowser(for: web)

            let run = Task { await browser.run() }
            await waitUntil(timeout: .seconds(30)) { browser.listed != nil }

            #expect(browser.usesOwnConnection)
            let listed = try #require(browser.listed?.sessions.first { $0.name == session }, "\(browser.state)")
            #expect(listed.windows.map(\.hasBell) == [false, true, false])
            #expect(listed.attachedClients == 0)
            #expect(proxy.openConnectionCount == 1)
            run.cancel()
            await run.value
            await waitUntil { proxy.openConnectionCount == 0 }
            #expect(proxy.openConnectionCount == 0, "The browser's connection stays open")
            #expect(proxy.acceptedConnectionCount == 1)
        } catch {
            await Self.kill([session], on: queries)
            throw error
        }
        await Self.kill([session], on: queries)
    }

    /// A server that allows one session a connection (`MaxSessions 1`, port 2227) refuses the
    /// browser a channel beside a connected tab's shell: the browser lists over a connection of its
    /// own, and the tab goes on.
    @Test(
        .enabled(
            "The test server is not running on localhost:2227. Start it with TestServers/ssh-server.sh (TestServers/README.md)."
        ) {
            await TestServer.hasSSHBanner(port: 2227)
        })
    func serverWithOneSessionAConnectionStillListsWhileATabIsConnected() async throws {
        // One command a connection: the server lets go of a session a moment after it closed.
        let once: (String) async throws -> SSHCommandResult = { [test] command in
            let connection = try await TmuxTestServer.signedInConnection(port: 2227, test: test)
            let result = try await connection.run(command)
            await connection.close()
            return result
        }
        guard (try await once("tmux -V")).exitStatus == 0 else {
            Issue.record("The test server on port 2227 has no tmux")
            return
        }
        let session = TmuxTestServer.uniqueSessionName()
        do {
            let started = try await once("tmux new-session -d -s \(session) -n first")
            try #require(started.exitStatus == 0, "\(String(decoding: started.errorOutput, as: UTF8.self))")
            let host = try test.keyHost(port: 2227)
            try await test.hostKeys.trust(TestServer.hostKeyA, of: host.server)
            let tabs = tabs()
            let tab = tabs.open(host)
            await waitUntil(timeout: .seconds(30)) { tab.state == .active }
            try #require(tab.state == .active)
            let browser = tabs.tmuxBrowser(for: host)

            let run = Task { await browser.run() }
            await waitUntil(timeout: .seconds(30)) { browser.listed != nil }

            #expect(browser.usesOwnConnection)
            #expect(browser.listed?.sessions.contains { $0.name == session } == true, "\(browser.state)")
            // It lists again over its own connection, one channel at a time.
            let listedAt = browser.listedAt
            await waitUntil(timeout: .seconds(20)) { browser.listedAt != listedAt }
            #expect(browser.listedAt != listedAt)
            #expect(browser.refreshProblem == nil)
            run.cancel()
            await run.value
            tab.terminal.type("echo still-$((6 * 7))\r")
            await waitUntil { tab.terminal.text.contains("still-42") }
            #expect(tab.terminal.text.contains("still-42"))
            await tabs.close(tab).value
        } catch {
            _ = try? await once("tmux kill-session -t '=\(session)'")
            throw error
        }
        _ = try? await once("tmux kill-session -t '=\(session)'")
    }

    /// On a server that allows one session a connection, a tab's hidden channels and its shell come
    /// one after another, each refused for a moment after the last one closed (`ChannelRefusals`):
    /// auto-attach and a session chosen in the browser attach all the same, time after time.
    @Test(
        .enabled(
            "The test server is not running on localhost:2227. Start it with TestServers/ssh-server.sh (TestServers/README.md)."
        ) {
            await TestServer.hasSSHBanner(port: 2227)
        })
    func serverWithOneSessionAConnectionAttachesTabsTimeAfterTime() async throws {
        let prefix = TmuxTestServer.uniqueSessionName()
        var host = try test.keyHost(port: 2227)
        host.tmuxAutoAttach = true
        host.tmuxSessionName = prefix
        try await test.hostKeys.trust(TestServer.hostKeyA, of: host.server)
        let tabs = tabs()
        for round in 1...3 {
            let tab = tabs.open(host)
            await waitUntil(timeout: .seconds(30)) { tab.state == .active }
            #expect(tab.state == .active, "Round \(round): \(tab.state)")
            #expect(tab.tmux.map { if case .attaching = $0 { true } else { false } } == true)
            let chosen = tabs.open(host, tmuxSession: try #require(TmuxChosenSession(name: "\(prefix) it's \(round)")))
            await waitUntil(timeout: .seconds(30)) { chosen.state == .active }
            #expect(chosen.state == .active, "Round \(round): \(chosen.state)")
            guard case .attaching(let attach, _)? = chosen.tmux else {
                Issue.record("Round \(round): \(String(describing: chosen.tmux))")
                break
            }
            #expect(attach.command.hasPrefix("tmux -u attach-session -t '$"))
            await tabs.close(chosen).value
            await tabs.close(tab).value
        }
        // Ends the sessions the tabs started, by their identifiers, one command a connection.
        let queries = try await TmuxTestServer.signedInConnection(port: 2227, test: test)
        let ids = (try? await Tmux.snapshot(on: queries).sessions.filter { $0.name.hasPrefix(prefix) }.map(\.id)) ?? []
        await queries.close()
        for id in ids {
            let connection = try await TmuxTestServer.signedInConnection(port: 2227, test: test)
            _ = try? await connection.run("tmux kill-session -t '\(id)'")
            await connection.close()
        }
    }

    /// A tab attaches the session chosen in the browser, whatever its name, by its identifier, and
    /// reattaches it after the network drops (`FaultyProxy`); a session gone meanwhile starts again
    /// under its name; and a restored tab comes back to it. Nothing in the name runs.
    @Test(.enabled(TmuxTestServer.noTmux) { await TmuxTestServer.hasTmux })
    func attachedTabReconnectsAndRestoresToTheChosenSession() async throws {
        let marker = UUID().uuidString.prefix(8)
        let exotic = Self.exoticName(marker)
        let queries = try await TmuxTestServer.signedInConnection(port: TestServer.port, test: test)
        defer { Task { await queries.close() } }
        do {
            try await Self.start(exotic, window: "first", on: queries)
            let proxy = try await FaultyProxy(to: TestServer.port)
            var host = try test.keyHost(port: proxy.port)
            host.address = "127.0.0.1"
            host.tmuxAutoAttach = true
            host.tmuxSessionName = "main"
            try await test.hostKeys.trust(TestServer.hostKeyA, of: host.server)
            let chosen = try #require(TmuxChosenSession(name: exotic))
            let tabs = tabs(policy: ReconnectPolicy(delays: Array(repeating: .milliseconds(200), count: 50)))

            let tab = tabs.open(host, tmuxSession: chosen)
            await waitUntil(timeout: .seconds(30)) { tab.state == .active }
            try #require(tab.state == .active)
            guard case .attaching(let attach, _)? = tab.tmux else {
                Issue.record("The tab does not attach the session: \(String(describing: tab.tmux))")
                await tabs.close(tab).value
                return
            }
            #expect(attach.sessionName == exotic)
            let before = try await TmuxTestServer.waitForSession(exotic, attachedClients: 1, on: queries)
            #expect(attach.command == "tmux -u attach-session -t '\(before.id)'")
            tab.terminal.type("SHELLO_STATE=held-$((40 + 2)); echo set-$((40 + 2))\r")
            await waitUntil { tab.terminal.text.contains("set-42") }
            try #require(tab.terminal.text.contains("set-42"))

            proxy.cut()
            await waitUntil { tab.reconnecting != nil }
            _ = try await TmuxTestServer.waitForSession(exotic, attachedClients: 0, on: queries)
            proxy.restore()
            await waitUntil(timeout: .seconds(30)) { tab.state == .active && tab.connectionCount == 2 }
            try #require(tab.connectionCount == 2)
            let after = try await TmuxTestServer.waitForSession(exotic, attachedClients: 1, on: queries)
            #expect(after.id == before.id)
            tab.terminal.type("echo \"state-$SHELLO_STATE\"\r")
            await waitUntil { tab.terminal.text.contains("state-held-42") }
            #expect(tab.terminal.text.contains("state-held-42"))
            let remembered = tabs.remembered
            #expect(remembered.tmuxSessions == [chosen])
            await tabs.close(tab).value

            // Gone meanwhile: the restored tab starts it again under its name, and attaches it.
            await Self.kill([exotic], on: queries)
            tabs.restore([host], tmuxSessions: remembered.tmuxSessions, selecting: 0)
            tabs.isOnScreen = true
            let restored = try #require(tabs.tabs.first)
            await waitUntil(timeout: .seconds(30)) { restored.state == .active }
            try #require(restored.state == .active)
            _ = try await TmuxTestServer.waitForSession(exotic, attachedClients: 1, on: queries)
            // Started again: the shell is new.
            restored.terminal.type("echo \"again-$SHELLO_STATE-\"\r")
            await waitUntil { restored.terminal.text.contains("again--") }
            #expect(restored.terminal.text.contains("again--"))
            #expect(restored.tmuxSession == chosen)
            #expect(try await Self.ranNothing(marker, on: queries))
            await tabs.close(restored).value
        } catch {
            await Self.kill([exotic], on: queries)
            throw error
        }
        await Self.kill([exotic], on: queries)
    }

    /// tmux 3.4 lists a `$` before a letter escaped, so a name with one is not given back to it: the
    /// tab finds the session by the name as listed, and attaches it by its identifier, on every tmux.
    @Test(.enabled(TmuxTestServer.noTmux) { await TmuxTestServer.hasTmux })
    func sessionListedUnderAnotherNameIsAttachedByItsIdentifier() async throws {
        var attached: [String] = []
        for port in TmuxTestServer.portsWithTmux {
            guard let queries = try? await TmuxTestServer.signedInConnection(port: port, test: test) else { continue }
            guard case .available(let version) = try await Tmux.check(on: queries),
                version.isAtLeast(Tmux.browserMinimumRelease)
            else {
                await queries.close()
                continue
            }
            let name = "$SHELLO\(UUID().uuidString.prefix(8)) x"
            var id: String?
            do {
                try await Self.start(name, window: "first", on: queries)
                let listed = try #require(
                    try await Tmux.snapshot(on: queries).sessions.first { $0.name.hasSuffix(name.dropFirst()) })
                id = listed.id
                let host = try test.keyHost(port: port)
                try await test.hostKeys.trust(TestServer.hostKeyA, of: host.server)
                let tabs = tabs()

                let tab = tabs.open(host, tmuxSession: try #require(TmuxChosenSession(name: listed.name)))
                await waitUntil(timeout: .seconds(30)) { tab.state == .active }
                #expect(tab.state == .active)
                if case .attaching(let attach, _)? = tab.tmux {
                    #expect(attach.command == "tmux -u attach-session -t '\(listed.id)'")
                    var clients = 0
                    let deadline = ContinuousClock.now + .seconds(20)
                    while clients == 0, ContinuousClock.now < deadline {
                        try await Task.sleep(for: .milliseconds(100))
                        clients =
                            try await Tmux.snapshot(on: queries).sessions.first { $0.id == listed.id }?.attachedClients
                            ?? 0
                    }
                    #expect(clients == 1, "tmux \(version) on port \(port)")
                    attached.append("tmux \(version) lists “\(name)” as “\(listed.name)”")
                } else {
                    Issue.record("tmux \(version) on port \(port): \(String(describing: tab.tmux))")
                }
                await tabs.close(tab).value
            } catch {
                if let id { _ = try? await queries.run("tmux kill-session -t '\(id)'") }
                await queries.close()
                throw error
            }
            if let id { _ = try? await queries.run("tmux kill-session -t '\(id)'") }
            await queries.close()
        }
        print(attached.joined(separator: "; "))
        #expect(!attached.isEmpty)
    }

    // MARK: - Helpers

    private func tabs(policy: ReconnectPolicy = .standard) -> TerminalTabs<FakeTerminal> {
        TerminalTabs(
            services: TabServices(
                connector: test.connector, hosts: test.hosts, network: FakeNetworkMonitor(), reconnectPolicy: policy),
            makeTerminal: { _ in FakeTerminal() })
    }

    /// A session name with spaces, quotes, `;`, `$()`, `#()` and non-ASCII, whose commands would
    /// leave a file named after `marker` in /tmp if they ran.
    static func exoticName(_ marker: Substring) -> String {
        "it's \"q\"; $(touch /tmp/shello-dollar-\(marker)) zürich #(touch /tmp/shello-hash-\(marker))"
    }

    /// `text` as one argument of a POSIX shell, and as tmux reads a name: each `#` doubled.
    static func argument(_ text: String) -> String {
        let doubled = text.replacingOccurrences(of: "#", with: "##")
        return "'" + doubled.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }

    /// Starts the session `name`, detached, with its first window named `window`.
    static func start(_ name: String, window: String, on queries: SSHConnection) async throws {
        let started = try await queries.run(
            "tmux new-session -d -s \(argument(name)) -n \(argument(window)) -x 80 -y 24")
        try #require(started.exitStatus == 0, "\(String(decoding: started.errorOutput, as: UTF8.self))")
    }

    /// Starts the session `name` with the windows `first`, `second` and `third`, the first current,
    /// and has the second ring the bell.
    static func startSessionWithABell(_ name: String, on queries: SSHConnection) async throws {
        let started = try await queries.run(
            "tmux new-session -d -s \(name) -n first -x 80 -y 24 ';' new-window -d -t \(name) -n second"
                + " ';' new-window -d -t \(name) -n third ';' send-keys -t \(name):1 'printf \"\\a\"' Enter")
        try #require(started.exitStatus == 0, "\(String(decoding: started.errorOutput, as: UTF8.self))")
        // The window's shell rings the bell once it has read the line.
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let session = try await Tmux.snapshot(on: queries).sessions.first { $0.name == name }
            if session?.windows.contains(where: \.hasBell) == true { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        Issue.record("The window did not ring the bell")
    }

    /// Whether the commands in `exoticName(marker)` never ran on the server.
    static func ranNothing(_ marker: Substring, on queries: SSHConnection) async throws -> Bool {
        let found = try await queries.run(
            "ls /tmp/shello-dollar-\(marker) /tmp/shello-hash-\(marker) 2>/dev/null; true")
        return found.output.isEmpty
    }

    /// Ends the sessions `names`, by their identifiers: a name as a target could read as a pattern.
    static func kill(_ names: [String], on queries: SSHConnection) async {
        for name in names {
            await killByName(name, on: queries)
        }
    }

    static func killByName(_ name: String, on queries: SSHConnection) async {
        guard let sessions = try? await Tmux.snapshot(on: queries).sessions else { return }
        for session in sessions where session.name == name || TmuxName.unescaped(session.name) == Array(name.utf8) {
            _ = try? await queries.run("tmux kill-session -t '\(session.id)'")
        }
    }
}
