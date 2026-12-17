import Testing

@testable import ShelloTmux

/// Reading what the tmux browser lists (`TmuxSnapshot`): `list-sessions`, `list-windows -a` and
/// `list-clients` in Shello's formats, at once, as tmux 3.4, 3.7c and 3.8 printed them for the
/// sessions `main`, with three windows, one of which rang the bell, and a client attached;
/// `it's "q"; $(touch /tmp/pwned) zürich`, whose window is `w;$(id)`; and `a\b c`, which they list
/// with the backslash escaped. The three print the same but for the client's terminal and the
/// shell's name.
struct TmuxSnapshotTests {
    static let tmux34 =
        "S\t$2\t1797461757\t1797461757\t0\ta\\\\b c\n"
        + "S\t$1\t1797461757\t1797461757\t0\tit's \"q\"; $(touch /tmp/pwned) z\u{FC}rich\n"
        + "S\t$0\t1797461757\t1797461758\t1\tmain\n"
        + "W\t$2\t@4\t0\t1\t0\t0\tsh\n" + "W\t$1\t@3\t0\t1\t0\t0\tw;$(id)\n" + "W\t$0\t@0\t0\t1\t0\t0\tzsh\n"
        + "W\t$0\t@1\t1\t0\t0\t1\tnvim edit\n" + "W\t$0\t@2\t2\t0\t0\t0\tlogs\n"
        + "C\t$0\t1797461758\t1797461758\t80\t24\t/dev/pts/5\n"
    static let tmux37c =
        "S\t$2\t1797461762\t1797461762\t0\ta\\\\b c\n"
        + "S\t$1\t1797461762\t1797461762\t0\tit's \"q\"; $(touch /tmp/pwned) z\u{FC}rich\n"
        + "S\t$0\t1797461762\t1797461763\t1\tmain\n"
        + "W\t$2\t@4\t0\t1\t0\t0\tsh\n" + "W\t$1\t@3\t0\t1\t0\t0\tw;$(id)\n" + "W\t$0\t@0\t0\t1\t0\t0\tzsh\n"
        + "W\t$0\t@1\t1\t0\t0\t1\tnvim edit\n" + "W\t$0\t@2\t2\t0\t0\t0\tlogs\n"
        + "C\t$0\t1797461763\t1797461763\t80\t24\t/dev/pts/5\n"
    static let tmux38 =
        "S\t$2\t1797461787\t1797461787\t0\ta\\\\b c\n"
        + "S\t$1\t1797461787\t1797461787\t0\tit's \"q\"; $(touch /tmp/pwned) z\u{FC}rich\n"
        + "S\t$0\t1797461787\t1797461788\t1\tmain\n"
        + "W\t$2\t@4\t0\t1\t0\t0\tzsh\n" + "W\t$1\t@3\t0\t1\t0\t0\tw;$(id)\n" + "W\t$0\t@0\t0\t1\t0\t0\tzsh\n"
        + "W\t$0\t@1\t1\t0\t0\t1\tnvim edit\n" + "W\t$0\t@2\t2\t0\t0\t0\tlogs\n"
        + "C\t$0\t1797461788\t1797461788\t80\t24\t/dev/ttys006\n"

    @Test(arguments: [tmux34, tmux37c, tmux38])
    func readsEachSessionWithItsWindowsAndClients(_ output: String) throws {
        let snapshot = TmuxSnapshot(listOutput: Array(output.utf8))

        #expect(snapshot.sessions.map(\.name) == [#"a\\b c"#, "it's \"q\"; $(touch /tmp/pwned) zürich", "main"])
        #expect(snapshot.sessions.map(\.id) == ["$2", "$1", "$0"])
        let main = try #require(snapshot.sessions.last)
        #expect(main.attachedClients == 1)
        #expect(main.isAttached)
        #expect(main.lastActivity == main.created + 1)
        #expect(main.windows.map(\.index) == [0, 1, 2])
        #expect(main.windows.map(\.name) == ["zsh", "nvim edit", "logs"])
        #expect(main.windows.map(\.isActive) == [true, false, false])
        #expect(main.windows.map(\.hasBell) == [false, true, false])
        #expect(main.windows.map(\.hasActivity) == [false, false, false])
        #expect(main.clients.map(\.columns) == [80])
        #expect(main.clients.map(\.rows) == [24])
        #expect(main.clients.first?.name.hasPrefix("/dev/") == true)
        let quoted = snapshot.sessions[1]
        #expect(!quoted.isAttached)
        #expect(quoted.clients.isEmpty)
        #expect(quoted.windows.map(\.name) == ["w;$(id)"])
    }

    @Test func readsAnEmptyListAsNoSessions() {
        #expect(TmuxSnapshot(listOutput: []).sessions.isEmpty)
    }

    /// Lines in any order: a window or a client before its session.
    @Test func linesMayComeInAnyOrder() {
        let output = "C\t$1\t5\t6\t100\t30\t/dev/pts/1\nW\t$1\t@7\t3\t1\t1\t0\ttop\nS\t$1\t1\t2\t1\twork\r\n"

        let snapshot = TmuxSnapshot(listOutput: Array(output.utf8))

        #expect(
            snapshot
                == TmuxSnapshot(sessions: [
                    TmuxSnapshot.Session(
                        id: "$1", name: "work", created: 1, lastActivity: 2, attachedClients: 1,
                        windows: [
                            TmuxSnapshot.Window(
                                id: "@7", index: 3, name: "top", isActive: true, hasActivity: true, hasBell: false)
                        ],
                        clients: [
                            TmuxSnapshot.Client(name: "/dev/pts/1", created: 5, lastActivity: 6, columns: 100, rows: 30)
                        ])
                ]))
    }

    /// Windows are put in their index's order, whatever order tmux listed them in.
    @Test func windowsAreInTheirIndexOrder() {
        let output = "S\t$0\t1\t1\t0\tmain\nW\t$0\t@5\t4\t0\t0\t0\tb\nW\t$0\t@2\t1\t1\t0\t0\ta\n"

        #expect(TmuxSnapshot(listOutput: Array(output.utf8)).sessions.first?.windows.map(\.index) == [1, 4])
    }

    /// The name comes last, so a tab in one would not shift the fields; a window's name may be empty.
    @Test func namesComeLastAndKeepWhatTheyHave() {
        let output = "S\t$0\t1\t1\t0\tone\ttwo\nW\t$0\t@0\t0\t1\t0\t0\t\nC\t$0\t1\t1\t80\t24\tclient\t9\n"

        let session = TmuxSnapshot(listOutput: Array(output.utf8)).sessions.first

        #expect(session?.name == "one\ttwo")
        #expect(session?.windows.map(\.name) == [""])
        #expect(session?.clients.map(\.name) == ["client\t9"])
    }

    /// A window or a client of a session not listed, as one that ended between the lists, is left
    /// out, and so is anything listed twice.
    @Test func leavesOutWhatBelongsToNoSessionAndWhatIsListedTwice() {
        let output =
            "S\t$0\t1\t1\t1\tmain\nS\t$0\t1\t1\t1\tagain\nW\t$9\t@1\t0\t1\t0\t0\tgone\n"
            + "W\t$0\t@0\t0\t1\t0\t0\tzsh\nW\t$0\t@0\t0\t1\t0\t0\tzsh\nC\t$9\t1\t1\t80\t24\t/dev/pts/9\n"
            + "C\t$0\t1\t1\t80\t24\t/dev/pts/1\nC\t$0\t1\t1\t80\t24\t/dev/pts/1\n"

        let snapshot = TmuxSnapshot(listOutput: Array(output.utf8))

        #expect(snapshot.sessions.map(\.name) == ["main"])
        #expect(snapshot.sessions.first?.windows.map(\.id) == ["@0"])
        #expect(snapshot.sessions.first?.clients.map(\.name) == ["/dev/pts/1"])
    }

    /// What the server's shell prints on starting, and lines in no format of Shello's, are left out.
    @Test(arguments: [
        "Welcome to forge\n", "no server running on /tmp/tmux-1000/default\n", "S\n", "S\t\n", "X\t$0\t1\t1\t0\tmain\n",
        "S $0\t1\t1\t0\tmain\n", "S\t$0\t1\t1\t0\n", "S\t$0\t1\t1\t0\t\n", "S\t0\t1\t1\t0\tmain\n",
        "S\t$\t1\t1\t0\tmain\n",
        "S\t$0\t-1\t1\t0\tmain\n", "S\t$0\t1\t1\t1x\tmain\n", "S\t$0\t1234567890123456789\t1\t0\tmain\n",
        "S\t$0\t\u{FF11}\t1\t0\tmain\n", "SS\t$0\t1\t1\t0\tmain\n",
    ])
    func leavesOutWhatIsNoSession(_ output: String) {
        #expect(TmuxSnapshot(listOutput: Array(output.utf8)).sessions.isEmpty)
    }

    @Test(arguments: [
        "W\t$0\t0\t0\t1\t0\t0\tzsh\n", "W\t$0\t@0\t0\t2\t0\t0\tzsh\n", "W\t$0\t@0\t0\t1\t0\tyes\tzsh\n",
        "W\t$0\t@0\t-1\t1\t0\t0\tzsh\n", "W\t$0\t@0\t0\t1\t0\t0\n", "C\t$0\t1\t1\t80\t24\t\n",
        "C\t$0\t1\t1\t80x\t24\tc\n",
        "C\t@0\t1\t1\t80\t24\tc\n",
    ])
    func leavesOutWhatIsNoWindowOrClient(_ line: String) {
        let snapshot = TmuxSnapshot(listOutput: Array(("S\t$0\t1\t1\t0\tmain\n" + line).utf8))

        #expect(snapshot.sessions.map(\.name) == ["main"])
        #expect(snapshot.sessions.first?.windows.isEmpty == true)
        #expect(snapshot.sessions.first?.clients.isEmpty == true)
    }

    @Test func formatsListTheFieldsByTabsWithTheNameLast() {
        #expect(
            TmuxSnapshot.sessionFormat
                == "S\t#{session_id}\t#{session_created}\t#{session_activity}\t#{session_attached}\t#{session_name}")
        #expect(
            TmuxSnapshot.windowFormat
                == "W\t#{session_id}\t#{window_id}\t#{window_index}\t#{window_active}\t#{window_activity_flag}"
                + "\t#{window_bell_flag}\t#{window_name}")
        #expect(
            TmuxSnapshot.clientFormat
                == "C\t#{session_id}\t#{client_created}\t#{client_activity}\t#{client_width}\t#{client_height}"
                + "\t#{client_name}")
    }

    // MARK: - A session started

    @Test func readsTheSessionThatNewSessionStarted() throws {
        let started = try #require(TmuxSnapshot.startedSession(in: Array("motd\nS\t$7\tit's\tdone\r\n".utf8)))

        #expect(started.id == "$7")
        #expect(started.name == "it's\tdone")
    }

    @Test(arguments: ["", "S\t$7\t\n", "S\t7\tmain\n", "X\t$7\tmain\n", "S\t$7\n"])
    func readsNoSessionWhereNoneStarted(_ output: String) {
        #expect(TmuxSnapshot.startedSession(in: Array(output.utf8)) == nil)
    }
}
