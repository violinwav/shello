import Foundation
import ShelloModel
import ShelloSSH
import ShelloTmux
import Testing

@testable import ShelloCore

/// The pane map (README section 8) against the test servers' tmux (TestServers/README.md): a window
/// split three ways has its panes' places, sizes, commands and active pane read as tmux has them, and
/// a zoomed window its zoomed pane; a tap's selection makes that window and pane current on the
/// server, which `display-message -p` on a hidden channel confirms, and a pane closed or moved by
/// then selects nothing. Each test skips, saying why, when its server, or its server's tmux, is not
/// there.
@MainActor
@Suite(.serialized, .enabled(TestServer.notRunning) { await TestServer.isRunning }, .timeLimit(.minutes(3)))
struct TmuxPaneMapIntegrationTests {
    let test: TestConnector

    init() throws {
        test = try TestConnector()
    }

    /// On each test server with tmux the browser can list (3.7c on 2222, 3.4 on 2223, or this Mac's
    /// as CI runs it): window 0 split into a pane on the left and two on the right, the middle one
    /// running `sleep`, the left one active; window 1 split in two with its second pane zoomed.
    @Test(.enabled(TmuxTestServer.noTmux) { await TmuxTestServer.hasTmux })
    func readsAWindowSplitThreeWaysAndAZoomedOne() async throws {
        var checked: [String] = []
        for port in TmuxTestServer.portsWithTmux {
            guard let queries = try? await TmuxTestServer.signedInConnection(port: port, test: test) else { continue }
            defer { Task { await queries.close() } }
            guard case .available(let version) = try await Tmux.check(on: queries),
                version.isAtLeast(Tmux.browserMinimumRelease)
            else { continue }
            let name = TmuxTestServer.uniqueSessionName()
            do {
                try await Self.startSplitSession(name, on: queries)
                let session = try #require(try await Tmux.snapshot(on: queries).sessions.first { $0.name == name })

                #expect(session.windows.map(\.name) == ["split", "zoomed"])
                let split = session.windows[0]
                #expect(split.layout == TmuxSnapshot.Layout(columns: 80, rows: 24, isZoomed: false))
                #expect(split.panes.map(\.index) == [0, 1, 2])
                #expect(split.panes.map(\.left) == [0, 41, 41])
                #expect(split.panes.map(\.top) == [0, 0, 13])
                #expect(split.panes.map(\.columns) == [40, 39, 39])
                #expect(split.panes.map(\.rows) == [24, 12, 11])
                #expect(split.panes.map(\.isActive) == [true, false, false])
                #expect(split.panes[1].command == "sleep", "tmux \(version): \(split.panes.map(\.command))")
                #expect(!split.panes[0].command.isEmpty && split.panes[0].command != "sleep")
                #expect(split.shownPanes == split.panes)
                let zoomed = session.windows[1]
                #expect(zoomed.layout == TmuxSnapshot.Layout(columns: 80, rows: 24, isZoomed: true))
                #expect(zoomed.panes.count == 2)
                let shown = try #require(zoomed.shownPanes.first)
                #expect(zoomed.shownPanes.count == 1)
                let geometry: [Int] = [shown.index, shown.left, shown.top, shown.columns, shown.rows]
                #expect(geometry == [1, 0, 0, 80, 24])
                #expect(shown.isActive)
                checked.append("tmux \(version) on port \(port)")
            } catch {
                await TmuxBrowserIntegrationTests.kill([name], on: queries)
                throw error
            }
            await TmuxBrowserIntegrationTests.kill([name], on: queries)
        }
        print(checked.joined(separator: "; "))
        #expect(!checked.isEmpty)
    }

    /// The browser, over a connection of its own, selects the third pane of window 0 while window 1
    /// is current: both are current on the server afterwards. A pane closed since, and one moved to
    /// another window, select nothing, and what was current stays so.
    @Test(.enabled(TmuxTestServer.noTmux) { await TmuxTestServer.hasTmux })
    func selectingAPaneMakesItsWindowAndItCurrentAndAGonePaneSelectsNothing() async throws {
        let name = TmuxTestServer.uniqueSessionName()
        let queries = try await TmuxTestServer.signedInConnection(port: TestServer.port, test: test)
        defer { Task { await queries.close() } }
        do {
            try await Self.startSplitSession(name, on: queries)
            let selectZoomed = try await queries.run("tmux select-window -t \(name):1")
            try #require(selectZoomed.exitStatus == 0)
            let browser = TerminalTabs(
                services: TabServices(
                    connector: test.connector, hosts: test.hosts, network: FakeNetworkMonitor(),
                    reconnectPolicy: .standard),
                makeTerminal: { _ in FakeTerminal() }
            ).tmuxBrowser(for: try test.keyHost())
            let run = Task { await browser.run() }
            await waitUntil(timeout: .seconds(30)) { browser.listed != nil }
            let session = try #require(browser.listed?.sessions.first { $0.name == name }, "\(browser.state)")
            let split = session.windows[0]
            let third = split.panes[2]
            let target = try #require(TmuxPaneTarget(session: session.id, window: split.id, pane: third.id))

            #expect(await browser.select(target) == .selected)
            #expect(try await Self.current(of: session.id, on: queries) == "\(split.id) \(third.id)")
            let listedAgain = browser.listed?.sessions.first { $0.id == session.id }
            #expect(listedAgain?.windows.first(where: \.isActive)?.id == split.id)
            #expect(listedAgain?.windows.first?.panes.first(where: \.isActive)?.id == third.id)

            // The second pane moves to a window of its own, and the first closes: neither is where
            // the map had it.
            let second = split.panes[1]
            let first = split.panes[0]
            let moved = try await queries.run("tmux break-pane -d -s '\(second.id)' ';' kill-pane -t '\(first.id)'")
            try #require(moved.exitStatus == 0, "\(String(decoding: moved.errorOutput, as: UTF8.self))")
            for gone in [second, first] {
                let goneTarget = try #require(TmuxPaneTarget(session: session.id, window: split.id, pane: gone.id))
                #expect(await browser.select(goneTarget) == .gone)
                #expect(try await Self.current(of: session.id, on: queries) == "\(split.id) \(third.id)")
            }
            run.cancel()
            await run.value
        } catch {
            await TmuxBrowserIntegrationTests.kill([name], on: queries)
            throw error
        }
        await TmuxBrowserIntegrationTests.kill([name], on: queries)
    }

    // MARK: - Helpers

    /// Starts the session `name`: window 0, `split`, with a pane on the left and two on the right, the
    /// top right one running `sleep`, the left one active; window 1, `zoomed`, split in two, its
    /// second pane zoomed. Window 0 is current. `exec`, because Ubuntu's `sh -c` ran `sleep` as a
    /// child in the shell's process group, which tmux then names after the shell.
    static func startSplitSession(_ name: String, on queries: SSHConnection) async throws {
        let started = try await queries.run(
            "tmux new-session -d -s \(name) -n split -x 80 -y 24 ';' split-window -h -t \(name):0 'exec sleep 600'"
                + " ';' split-window -v -t \(name):0.1 ';' select-pane -t \(name):0.0"
                + " ';' new-window -d -t \(name) -n zoomed ';' split-window -v -t \(name):1"
                + " ';' resize-pane -Z -t \(name):1.1 ';' select-window -t \(name):0")
        try #require(started.exitStatus == 0, "\(String(decoding: started.errorOutput, as: UTF8.self))")
        // The sleep shows as the pane's command once the pane's shell has started it.
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline {
            let session = try await Tmux.snapshot(on: queries).sessions.first { $0.name == name }
            if session?.windows.first?.panes.dropFirst().first?.command == "sleep" { return }
            try await Task.sleep(for: .milliseconds(100))
        }
    }

    /// The current window and its active pane of the session `id`, as `display-message -p` prints
    /// them on a hidden channel: "@3 %7".
    static func current(of id: String, on queries: SSHConnection) async throws -> String {
        let shown = try await queries.run("tmux display-message -p -t '\(id)' '#{window_id} #{pane_id}'")
        return String(decoding: shown.output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
