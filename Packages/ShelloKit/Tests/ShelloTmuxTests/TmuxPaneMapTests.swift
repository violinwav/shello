import Testing

@testable import ShelloTmux

/// The pane map's part of what the tmux browser lists (`TmuxSnapshot`, `list-panes -a`), and the
/// command a tap on a pane runs (`Tmux.select(_:on:)`). The fixtures are what tmux 3.4, 3.7c and
/// 3.8 printed for a session `main` whose first window is split three ways (one pane on the left,
/// two on the right, the left one active) and whose second window, `zoomed`, is split in two with
/// its second pane zoomed. They print the same but for the shell's name.
struct TmuxPaneMapTests {
    static let sessionAndWindows =
        "S\t$0\t1797461757\t1797461758\t0\tmain\n"
        + "W\t$0\t@0\t0\t1\t0\t0\tsh\nW\t$0\t@1\t1\t0\t0\t0\tzoomed\n"

    static func panes(_ shell: String) -> String {
        "P\t$0\t@0\t80\t24\t0\t%0\t0\t0\t0\t40\t24\t1\t\(shell)\n"
            + "P\t$0\t@0\t80\t24\t0\t%1\t1\t41\t0\t39\t12\t0\t\(shell)\n"
            + "P\t$0\t@0\t80\t24\t0\t%2\t2\t41\t13\t39\t11\t0\t\(shell)\n"
            + "P\t$0\t@1\t80\t24\t1\t%3\t0\t0\t0\t80\t12\t0\t\(shell)\n"
            + "P\t$0\t@1\t80\t24\t1\t%4\t1\t0\t0\t80\t24\t1\t\(shell)\n"
    }

    static let tmux34 = sessionAndWindows + panes("sh")
    static let tmux37c = sessionAndWindows + panes("sh")
    static let tmux38 = sessionAndWindows + panes("zsh")

    @Test(arguments: [tmux34, tmux37c, tmux38])
    func readsEachWindowsPanesWithTheirPlacesSizesAndCommands(_ output: String) throws {
        let snapshot = TmuxSnapshot(listOutput: Array(output.utf8))

        let windows = try #require(snapshot.sessions.first?.windows)
        #expect(windows.map(\.id) == ["@0", "@1"])
        let split = windows[0]
        #expect(split.layout == TmuxSnapshot.Layout(columns: 80, rows: 24, isZoomed: false))
        #expect(split.panes.map(\.id) == ["%0", "%1", "%2"])
        #expect(split.panes.map(\.index) == [0, 1, 2])
        #expect(split.panes.map(\.left) == [0, 41, 41])
        #expect(split.panes.map(\.top) == [0, 0, 13])
        #expect(split.panes.map(\.columns) == [40, 39, 39])
        #expect(split.panes.map(\.rows) == [24, 12, 11])
        #expect(split.panes.map(\.isActive) == [true, false, false])
        #expect(Set(split.panes.map(\.command)).count == 1)
        #expect(split.shownPanes == split.panes)
    }

    /// tmux gives a zoomed window's active pane the whole window and leaves the others where they
    /// were: the map shows the zoomed pane only.
    @Test(arguments: [tmux34, tmux37c, tmux38])
    func zoomedWindowShowsItsZoomedPaneOnly(_ output: String) throws {
        let zoomed = try #require(TmuxSnapshot(listOutput: Array(output.utf8)).sessions.first?.windows.last)

        #expect(zoomed.layout?.isZoomed == true)
        #expect(zoomed.panes.map(\.id) == ["%3", "%4"])
        #expect(zoomed.shownPanes.map(\.id) == ["%4"])
        #expect(zoomed.shownPanes.first.map { [$0.left, $0.top, $0.columns, $0.rows] } == [0, 0, 80, 24])
    }

    @Test func readsPanesInAnyOrderAndSortsThemByIndex() throws {
        let output =
            "P\t$0\t@0\t80\t24\t0\t%7\t1\t41\t0\t39\t24\t0\tnvim  edit\r\n"
            + "P\t$0\t@0\t80\t24\t0\t%5\t0\t0\t0\t40\t24\t1\t\n" + Self.sessionAndWindows

        let window = try #require(TmuxSnapshot(listOutput: Array(output.utf8)).sessions.first?.windows.first)

        #expect(window.panes.map(\.id) == ["%5", "%7"])
        #expect(window.panes.map(\.command) == ["", "nvim  edit"])
    }

    @Test func commandKeepsItsTabsAndComesLast() throws {
        let output = Self.sessionAndWindows + "P\t$0\t@0\t80\t24\t0\t%0\t0\t0\t0\t80\t24\t1\tone\ttwo\n"

        let window = try #require(TmuxSnapshot(listOutput: Array(output.utf8)).sessions.first?.windows.first)

        #expect(window.panes.map(\.command) == ["one\ttwo"])
    }

    /// A window linked to two sessions has its panes listed once for each; a pane listed twice for
    /// the same window, or of a window or session not listed, is left out.
    @Test func leavesOutPanesOfUnknownWindowsAndPanesListedTwice() throws {
        let output =
            Self.sessionAndWindows + "S\t$1\t1\t1\t0\tother\nW\t$1\t@0\t3\t1\t0\t0\tsh\n"
            + "P\t$0\t@0\t80\t24\t0\t%0\t0\t0\t0\t80\t24\t1\tsh\n"
            + "P\t$0\t@0\t90\t30\t1\t%0\t0\t0\t0\t80\t24\t1\tagain\n"
            + "P\t$1\t@0\t80\t24\t0\t%0\t0\t0\t0\t80\t24\t1\tsh\n"
            + "P\t$0\t@9\t80\t24\t0\t%8\t0\t0\t0\t80\t24\t1\tgone\n"
            + "P\t$9\t@0\t80\t24\t0\t%9\t0\t0\t0\t80\t24\t1\tgone\n"

        let sessions = TmuxSnapshot(listOutput: Array(output.utf8)).sessions

        #expect(sessions.map(\.id) == ["$0", "$1"])
        #expect(sessions[0].windows[0].panes.map(\.command) == ["sh"])
        #expect(sessions[0].windows[0].layout == TmuxSnapshot.Layout(columns: 80, rows: 24, isZoomed: false))
        #expect(sessions[0].windows[1].panes.isEmpty)
        #expect(sessions[0].windows[1].layout == nil)
        #expect(sessions[1].windows[0].panes.map(\.id) == ["%0"])
    }

    @Test(arguments: [
        "P\t$0\t@0\t80\t24\t0\t0\t0\t0\t0\t80\t24\t1\tsh\n", "P\t$0\t@0\t80\t24\t2\t%0\t0\t0\t0\t80\t24\t1\tsh\n",
        "P\t$0\t@0\t80\t24\t0\t%0\t0\t-1\t0\t80\t24\t1\tsh\n", "P\t$0\t@0\t80\t24\t0\t%0\t0\t0\t0\t80\t24\t1\n",
        "P\t$0\t@0\t80x\t24\t0\t%0\t0\t0\t0\t80\t24\t1\tsh\n", "P\t$0\t%0\t80\t24\t0\t%0\t0\t0\t0\t80\t24\t1\tsh\n",
        "P\t@0\t@0\t80\t24\t0\t%0\t0\t0\t0\t80\t24\t1\tsh\n", "PP\t$0\t@0\t80\t24\t0\t%0\t0\t0\t0\t80\t24\t1\tsh\n",
        "P\t$0\t@0\t80\t24\t0\t%0\t0\t0\t0\t80\t24\tyes\tsh\n",
    ])
    func leavesOutWhatIsNoPane(_ line: String) throws {
        let window = try #require(
            TmuxSnapshot(listOutput: Array((Self.sessionAndWindows + line).utf8)).sessions.first?.windows.first)

        #expect(window.panes.isEmpty)
        #expect(window.layout == nil)
    }

    @Test func paneFormatListsTheWindowsLayoutThenThePaneWithItsCommandLast() {
        #expect(
            TmuxSnapshot.paneFormat
                == "P\t#{session_id}\t#{window_id}\t#{window_width}\t#{window_height}\t#{window_zoomed_flag}"
                + "\t#{pane_id}\t#{pane_index}\t#{pane_left}\t#{pane_top}\t#{pane_width}\t#{pane_height}"
                + "\t#{pane_active}\t#{pane_current_command}")
    }

    // MARK: - Selecting a pane

    @Test func targetTakesIdentifiersOnly() throws {
        let target = try #require(TmuxPaneTarget(session: "$1", window: "@2", pane: "%3"))
        #expect([target.session, target.window, target.pane] == ["$1", "@2", "%3"])
        #expect(TmuxPaneTarget(session: "main", window: "@2", pane: "%3") == nil)
        #expect(TmuxPaneTarget(session: "$1", window: "2", pane: "%3") == nil)
        #expect(TmuxPaneTarget(session: "$1", window: "@2", pane: "%") == nil)
        #expect(TmuxPaneTarget(session: "$1", window: "@2", pane: "%3;kill-server") == nil)
        #expect(TmuxPaneTarget(session: "$1", window: "@2", pane: "%\u{FF13}") == nil)
        #expect(TmuxPaneTarget(session: "$1'", window: "@2", pane: "%3") == nil)
    }

    /// The pane first, in that window of that session only, so that a pane gone or moved fails the
    /// command before its window is selected.
    @Test func selectTargetsThePaneInItsWindowThenTheWindowByIdentifiers() async throws {
        let channels = FakeChannels(.printed(""))
        let target = try #require(TmuxPaneTarget(session: "$1", window: "@2", pane: "%3"))

        #expect(try await Tmux.select(target, on: channels) == .selected)
        #expect(channels.commands == ["tmux select-pane -t '$1:@2.%3' ';' select-window -t '$1:@2'"])
    }

    @Test(arguments: [
        "can't find pane: %3\n", "can't find window: @2\n", "can't find session: $1\n",
        "no server running on /tmp/tmux-1000/default\n",
    ])
    func paneGoneSelectsNothing(_ message: String) async throws {
        let target = try #require(TmuxPaneTarget(session: "$1", window: "@2", pane: "%3"))

        #expect(try await Tmux.select(target, on: FakeChannels(.failed(1, message))) == .gone)
    }

    @Test func failingSelectIsAnError() async throws {
        let target = try #require(TmuxPaneTarget(session: "$1", window: "@2", pane: "%3"))

        await #expect(throws: TmuxError.commandFailed(exitStatus: 127, "sh: tmux: not found")) {
            try await Tmux.select(target, on: FakeChannels(.failed(127, "sh: tmux: not found\n")))
        }
    }
}
