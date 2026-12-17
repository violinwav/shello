import ShelloModel
import ShelloSSH
import Synchronization
import Testing

@testable import ShelloTmux

/// The tmux actions (README section 8): each one tmux command that targets sessions, windows and
/// panes by their identifiers, never by name, with a name the user typed as one quoted argument; and
/// what tmux's answer means: done, gone, tmux's own message, or a name tmux changed.
/// TmuxActionIntegrationTests carry them out against the test servers' tmux.
struct TmuxActionTests {
    let session = TmuxSessionTarget(session: "$1")!
    let window = TmuxWindowTarget(session: "$1", window: "@2")!
    let pane = TmuxPaneTarget(session: "$1", window: "@2", pane: "%3")!

    // MARK: - Commands

    @Test func eachActionTargetsByIdentifiers() throws {
        let format = "'N\t#{session_id}\t#{window_id}\t#{pane_id}\t#{window_name}'"
        let commands: [(TmuxAction, String)] = [
            (
                .newSession(try #require(TmuxSessionName("work"))),
                "tmux -u new-session -d -P -F 'S\t#{session_id}\t#{session_name}' -s 'work'"
            ),
            (
                .renameSession(session, to: "x"),
                "tmux -u rename-session -t '$1' -- 'x' ';' display-message -p -t '$1' 'S\t#{session_id}\t#{session_name}'"
            ),
            (.killSession(session), "tmux kill-session -t '$1'"),
            (.newWindow(session, name: nil), "tmux -u new-window -P -F \(format) -t '$1:'"),
            (.newWindow(session, name: "logs"), "tmux -u new-window -P -F \(format) -t '$1:' -n 'logs'"),
            (
                .renameWindow(window, to: "y"),
                "tmux -u rename-window -t '$1:@2' -- 'y' ';' display-message -p -t '$1:@2' \(format)"
            ),
            (.killWindow(window), "tmux kill-window -t '$1:@2'"),
            (.selectWindow(window), "tmux select-window -t '$1:@2'"),
            (.selectPane(pane), "tmux select-pane -t '$1:@2.%3' ';' select-window -t '$1:@2'"),
            (.split(pane, .right), "tmux -u split-window -h -P -F \(format) -t '$1:@2.%3'"),
            (.split(pane, .down), "tmux -u split-window -v -P -F \(format) -t '$1:@2.%3'"),
            (.killPane(pane), "tmux kill-pane -t '$1:@2.%3'"),
            (
                .detachClient(try #require(TmuxClientTarget(session: "$1", name: "/dev/pts/3"))),
                "tmux list-clients -t '$1' -F '#{client_name}' | grep -Fxq -e '/dev/pts/3'"
                    + " && tmux detach-client -t '/dev/pts/3'"
            ),
            (.detachAllClients(session), "tmux detach-client -s '$1'"),
        ]
        for (action, command) in commands {
            #expect(try Tmux.command(for: action) == command)
        }
    }

    /// A name goes as one quoted argument after `--`, so that one starting with a hyphen is no option:
    /// quotes, `;`, `$()` and non-ASCII as they are, each `#` doubled, as tmux reads names as formats,
    /// and a `;` at the end written `\;`, which tmux would read as the end of the command.
    @Test(arguments: [
        ("it's \"q\"; $(touch /tmp/x) zürich", #"'it'\''s "q"; $(touch /tmp/x) zürich'"#),
        ("#{session_id} #(id)", "'##{session_id} ##(id)'"),
        ("-t evil", "'-t evil'"),
        ("end;", #"'end'\\';'"#),
        (#"a\;"#, #"'a'\\''\\';'"#),
    ])
    func nameIsOneArgument(_ name: String, quoted: String) throws {
        #expect(try Tmux.command(for: .renameWindow(window, to: name)).contains(" -- \(quoted) ';' "))
    }

    @Test(arguments: ["", "line\nbreak", "tab\there", "esc\u{1B}"])
    func nameWithAControlCharacterIsNeverGiven(_ name: String) {
        #expect(throws: TmuxError.unusableName) { try Tmux.command(for: .renameSession(session, to: name)) }
        #expect(throws: TmuxError.unusableName) { try Tmux.command(for: .newWindow(session, name: name)) }
    }

    @Test func targetsTakeOnlyIdentifiersAndClientNamesOnlyDevicePaths() {
        #expect(TmuxSessionTarget(session: "main") == nil)
        #expect(TmuxSessionTarget(session: "$") == nil)
        #expect(TmuxWindowTarget(session: "$1", window: "2") == nil)
        #expect(TmuxWindowTarget(session: "$1", window: "@2;id") == nil)
        #expect(TmuxClientTarget(session: "$1", name: "/dev/pts/3") != nil)
        #expect(TmuxClientTarget(session: "$1", name: "client-4821") != nil)
        #expect(TmuxClientTarget(session: "$1", name: "/dev/pts/3'; id") == nil)
        #expect(TmuxClientTarget(session: "$1", name: "") == nil)
        #expect(TmuxClientTarget(session: "main", name: "/dev/pts/3") == nil)
    }

    // MARK: - Outcomes

    @Test func newSessionIsStartedUnderItsNameDetached() async throws {
        let channels = AnsweringChannels()
        channels.answer("tmux -u new-session", output: "S\t$7\twork\n")

        let outcome = try await Tmux.perform(.newSession(try #require(TmuxSessionName("work"))), on: channels)

        #expect(outcome == .startedSession(id: "$7", name: "work"))
    }

    /// tmux refuses a name another session has, in its own words, which Shello passes on.
    @Test func refusalSaysTmuxsOwnMessageWithoutControlCharacters() async throws {
        let channels = AnsweringChannels()
        channels.answer("tmux -u new-session", error: "duplicate session: work\u{1B}[31m\n", status: 1)

        await #expect(throws: TmuxError.commandFailed(exitStatus: 1, "duplicate session: work [31m")) {
            try await Tmux.perform(.newSession(try #require(TmuxSessionName("work"))), on: channels)
        }
    }

    @Test func renameReadsBackTheName() async throws {
        let channels = AnsweringChannels()
        channels.answer("tmux -u rename-session", output: "S\t$1\tit's \"q\" #{x}\n")

        #expect(
            try await Tmux.perform(.renameSession(session, to: "it's \"q\" #{x}"), on: channels)
                == .renamed("it's \"q\" #{x}"))
    }

    /// tmux 3.4 lists `$HOME` as `\\$HOME`, which stands for another name than the one given.
    @Test func renameThatTmuxListsOtherwiseSaysSo() async throws {
        let channels = AnsweringChannels()
        channels.answer("tmux -u rename-session", output: "S\t$1\t" + #"\\$HOME"# + "\n")

        #expect(
            try await Tmux.perform(.renameSession(session, to: "$HOME"), on: channels)
                == .renamedOtherwise(#"\\$HOME"#))
    }

    /// A window's name is listed escaped: a backslash as `\\`, which stands for the name given.
    @Test func windowRenameReadsBackAnEscapedName() async throws {
        let channels = AnsweringChannels()
        channels.answer("tmux -u rename-window", output: "N\t$1\t@2\t%3\t" + #"a\\b"# + "\n")

        #expect(try await Tmux.perform(.renameWindow(window, to: #"a\b"#), on: channels) == .renamed(#"a\\b"#))
    }

    @Test func newWindowAndSplitSayWhatTheyMade() async throws {
        let channels = AnsweringChannels()
        channels.answer("tmux -u new-window", output: "N\t$1\t@5\t%9\tlogs\n")
        channels.answer("tmux -u split-window", output: "N\t$1\t@2\t%10\tzsh\n")

        let made = TmuxSnapshot.PrintedPane(session: "$1", window: "@5", pane: "%9", windowName: "logs")
        #expect(try await Tmux.perform(.newWindow(session, name: "logs"), on: channels) == .pane(made))
        let split = TmuxSnapshot.PrintedPane(session: "$1", window: "@2", pane: "%10", windowName: "zsh")
        #expect(try await Tmux.perform(.split(pane, .down), on: channels) == .pane(split))
    }

    /// A new window tmux names otherwise is closed again: the user asked for another name.
    @Test func newWindowNamedOtherwiseIsClosedAgain() async throws {
        let channels = AnsweringChannels()
        channels.answer("tmux -u new-window", output: "N\t$1\t@5\t%9\tother\n")

        await #expect(throws: TmuxError.unusableName) {
            try await Tmux.perform(.newWindow(session, name: "logs"), on: channels)
        }
        #expect(channels.commands.last == "tmux kill-window -t '$1:@5'")
    }

    @Test(arguments: [
        "can't find session: $1", "can't find window: @2", "can't find pane: %3", "can't find client: /dev/pts/3",
        "no server running on /tmp/tmux-1000/default",
    ])
    func somethingGoneDoesNothing(_ message: String) async throws {
        let channels = AnsweringChannels()
        channels.answer("tmux", error: message + "\n", status: 1)

        #expect(try await Tmux.perform(.killPane(pane), on: channels) == .gone)
        #expect(channels.commands.count == 1)
    }

    /// A client no longer the session's: `grep` found nothing, and the client was left alone.
    @Test func clientNoLongerOfTheSessionIsGone() async throws {
        let channels = AnsweringChannels()
        channels.answer("tmux list-clients", error: "", status: 1)
        let client = try #require(TmuxClientTarget(session: "$1", name: "/dev/pts/3"))

        #expect(try await Tmux.perform(.detachClient(client), on: channels) == .gone)
    }

    /// `detach-client -s` finds no client to act for when none is attached anywhere: then none was
    /// attached to the session either.
    @Test func detachingAllWithNoClientAnywhereIsDone() async throws {
        let channels = AnsweringChannels()
        channels.answer("tmux detach-client", error: "no current client\n", status: 1)

        #expect(try await Tmux.perform(.detachAllClients(session), on: channels) == .done)
    }

    @Test func selectingAPaneThatMovedIsGone() async throws {
        let channels = AnsweringChannels()
        channels.answer("tmux select-pane", error: "can't find pane: %3\n", status: 1)

        #expect(try await Tmux.select(pane, on: channels) == .gone)
    }

    // MARK: - What tmux prints

    @Test func readsThePanePrinted() {
        let output = Array("shell noise\r\nN\t$1\t@2\t%3\tw #{x} zürich\n".utf8)

        #expect(
            TmuxSnapshot.printedPane(in: output)
                == TmuxSnapshot.PrintedPane(session: "$1", window: "@2", pane: "%3", windowName: "w #{x} zürich"))
        #expect(TmuxSnapshot.printedPane(in: Array("N\t$1\t@2\t3\tx\n".utf8)) == nil)
        #expect(TmuxSnapshot.printedPane(in: Array("N_$1_@2_%3_x\n".utf8)) == nil)
        #expect(TmuxSnapshot.printedPane(in: Array("N\t$1\t@2\t%3\t\n".utf8))?.windowName == "")
    }
}

/// Hidden channels that answer each command as the test says, by how it starts, with output, error
/// output and an exit status; any other command prints nothing and exits with 0. The commands are
/// recorded.
final class AnsweringChannels: HiddenChannels {
    private let state = Mutex<(answers: [(prefix: String, result: SSHCommandResult)], commands: [String])>(([], []))

    func answer(_ prefix: String, output: String = "", error: String = "", status: Int = 0) {
        let result = SSHCommandResult(output: Array(output.utf8), errorOutput: Array(error.utf8), exitStatus: status)
        state.withLock { $0.answers.insert((prefix, result), at: 0) }
    }

    var commands: [String] { state.withLock(\.commands) }

    func run(_ command: String) async throws -> SSHCommandResult {
        state.withLock { state in
            state.commands.append(command)
            return state.answers.first { command.hasPrefix($0.prefix) }?.result
                ?? SSHCommandResult(output: [], errorOutput: [], exitStatus: 0)
        }
    }
}
