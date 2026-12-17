import ShelloModel
import ShelloSSH
import Synchronization
import Testing

@testable import ShelloTmux

/// What the tmux browser runs on a hidden channel (README section 8): the lists, in one tmux client;
/// the version check that hands a refused channel on; and how a tab attaches the session chosen in
/// the browser, which names it to tmux by its identifier, or as a single quoted argument with each
/// `#` doubled, so that a name never runs as a command.
struct TmuxBrowserCommandTests {
    // MARK: - The lists

    @Test func snapshotListsSessionsWindowsPanesAndClientsInOneClient() async throws {
        let channels = FakeChannels(.printed(TmuxSnapshotTests.tmux37c))

        let snapshot = try await Tmux.snapshot(on: channels)

        #expect(snapshot.sessions.count == 3)
        #expect(
            channels.commands == [
                "tmux -u list-sessions -F '\(TmuxSnapshot.sessionFormat)' ';' list-windows -a -F "
                    + "'\(TmuxSnapshot.windowFormat)' ';' list-panes -a -F '\(TmuxSnapshot.paneFormat)'"
                    + " ';' list-clients -F '\(TmuxSnapshot.clientFormat)'"
            ])
    }

    @Test(arguments: [
        "no server running on /tmp/tmux-1000/default\n", "error connecting to /tmp/tmux-1000/default (No such file)\n",
    ])
    func noTmuxServerIsAnEmptySnapshot(_ message: String) async throws {
        #expect(try await Tmux.snapshot(on: FakeChannels(.failed(1, message))) == .empty)
    }

    @Test func failingListIsAnError() async {
        await #expect(throws: TmuxError.commandFailed(exitStatus: 127, "sh: tmux: not found")) {
            try await Tmux.snapshot(on: FakeChannels(.failed(127, "sh: tmux: not found\n")))
        }
    }

    /// A server that allows one session a connection refuses a second channel beside a tab's shell:
    /// the browser's check hands that on, so that the browser makes a connection of its own; a tab's
    /// own check says it cannot tell, and runs a plain shell.
    @Test func browserCheckHandsARefusedChannelOn() async throws {
        let refused = SSHError.channelRefused("Session open refused by peer")

        await #expect(throws: refused) {
            try await Tmux.checkForBrowser(on: FakeChannels(.throwing(refused)))
        }
        #expect(
            try await Tmux.check(on: FakeChannels(.throwing(refused)))
                == .unknown(TmuxCheck.detail(String(describing: refused))))
        #expect(
            try await Tmux.checkForBrowser(on: FakeChannels(.printed("tmux 3.4\n")))
                == .available(try #require(TmuxVersion(name: "3.4"))))
    }

    /// The browser's minimum: 3.2, from its formats and tmux's escaping of names (STACK section 7.6).
    @Test func browserNeedsTmux32() throws {
        #expect(Tmux.browserMinimumRelease == TmuxVersion.Release(major: 3, minor: 2))
        for name in ["3.2", "3.2a", "3.4", "3.7c", "3.8", "next-3.9"] {
            #expect(try #require(TmuxVersion(name: name)).isAtLeast(Tmux.browserMinimumRelease), "\(name)")
        }
        for name in ["1.8", "2.9a", "3.0", "3.1c"] {
            #expect(!(try #require(TmuxVersion(name: name)).isAtLeast(Tmux.browserMinimumRelease)), "\(name)")
        }
    }

    // MARK: - Attaching a chosen session

    /// A name a host's session could have is typed as auto-attach types it.
    @Test func simpleNameIsAttachedAsAutoAttachDoes() async throws {
        let channels = ScriptedChannels(version: "tmux 3.4\n")

        let attachment = try await Tmux.attachment(
            chosen: try #require(TmuxChosenSession(name: "deploy-1")), on: channels)

        #expect(
            attachment
                == .attaching(
                    TmuxAttach(try #require(TmuxSessionName("deploy-1"))), try #require(TmuxVersion(name: "3.4"))))
        guard case .attaching(let attach, _) = attachment else { return }
        #expect(attach.command == "tmux -u new-session -A -s 'deploy-1'")
        #expect(channels.commands == ["tmux -V"])
    }

    /// Any other name is never typed: the tab types tmux's identifier for the session running under
    /// it, which a hidden channel found.
    @Test func otherNameIsAttachedByTheIdentifierOfTheSessionRunningUnderIt() async throws {
        let name = "it's \"q\"; $(touch /tmp/pwned) zürich"
        let channels = ScriptedChannels(version: "tmux 3.7c\n")
        channels.answer("tmux -u list-sessions", with: "$0\t1\t0\t1\tmain\n$4\t1\t0\t1\t\(name)\n")

        let attachment = try await Tmux.attachment(chosen: try #require(TmuxChosenSession(name: name)), on: channels)

        guard case .attaching(let attach, let version) = attachment else {
            Issue.record("Not attached: \(attachment)")
            return
        }
        #expect(attach.sessionName == name)
        #expect(attach.command == "tmux -u attach-session -t '$4'")
        #expect(version.name == "3.7c")
        #expect(channels.commands.count == 2)
    }

    /// A session gone meanwhile starts anew under its name, detached, as `new-session -A` would: one
    /// quoted argument, with each `#` doubled, and the tab attaches it by its identifier.
    @Test func goneSessionStartsAnewUnderItsName() async throws {
        let channels = ScriptedChannels(version: "tmux 3.7c\n")
        channels.answer("tmux -u list-sessions", with: "$0\t1\t0\t1\tmain\n")
        channels.answer("tmux -u new-session -d", with: "S\t$9\tit's #(id)\n")

        let attachment = try await Tmux.attachment(
            chosen: try #require(TmuxChosenSession(name: "it's #(id)")), on: channels)

        guard case .attaching(let attach, _) = attachment else {
            Issue.record("Not attached: \(attachment)")
            return
        }
        #expect(attach.command == "tmux -u attach-session -t '$9'")
        #expect(
            channels.commands.last
                == "tmux -u new-session -d -P -F 'S\t#{session_id}\t#{session_name}' -s 'it'\\''s ##(id)'")
    }

    /// tmux 3.4 lists a `$` before a letter escaped, so a session started anew from such a name is
    /// listed under another one: it is ended again, and the tab runs a plain shell, saying why.
    @Test func sessionStartedUnderAnotherNameIsEndedAgain() async throws {
        let listed = #"\\$HOME"#
        let channels = ScriptedChannels(version: "tmux 3.4\n")
        channels.answer("tmux -u list-sessions", with: "")
        channels.answer("tmux -u new-session -d", with: "S\t$3\t\\\\\\\\$HOME\n")

        let attachment = try await Tmux.attachment(chosen: try #require(TmuxChosenSession(name: listed)), on: channels)

        #expect(attachment == .plainShell(.sessionNotStarted(listed, TmuxError.unusableName.detail)))
        #expect(channels.commands.last == "tmux kill-session -t '$3'")
    }

    /// A name that cannot go back to tmux, with a control character, is never started anew.
    @Test func nameWithAControlCharacterIsNotStartedAnew() async throws {
        let channels = ScriptedChannels(version: "tmux 3.4\n")
        channels.answer("tmux -u list-sessions", with: "")

        let attachment = try await Tmux.attachment(
            chosen: try #require(TmuxChosenSession(name: #"line\nbreak"#)), on: channels)

        #expect(attachment == .plainShell(.sessionNotStarted(#"line\nbreak"#, TmuxError.unusableName.detail)))
        #expect(!channels.commands.contains { $0.contains("new-session") })
    }

    /// tmux older than the browser's minimum attaches a name a host's session could have, as
    /// auto-attach does, but not another one.
    @Test func tmuxOlderThanTheBrowsersMinimumAttachesOnlyASimpleName() async throws {
        let old = try #require(TmuxVersion(name: "3.0"))

        let simple = try await Tmux.attachment(
            chosen: try #require(TmuxChosenSession(name: "main")), on: ScriptedChannels(version: "tmux 3.0\n"))
        let other = try await Tmux.attachment(
            chosen: try #require(TmuxChosenSession(name: "my work")), on: ScriptedChannels(version: "tmux 3.0\n"))

        #expect(simple == .attaching(TmuxAttach(try #require(TmuxSessionName("main"))), old))
        #expect(other == .plainShell(.tooOldForBrowser(old)))
    }

    @Test func missingTmuxRunsAPlainShell() async throws {
        let channels = FakeChannels(.failed(127, "sh: tmux: not found\n"))

        let attachment = try await Tmux.attachment(
            chosen: try #require(TmuxChosenSession(name: "my work")), on: channels)

        #expect(attachment == .plainShell(.missing))
    }

    @Test func eachNewPlainShellSaysWhy() throws {
        #expect(
            TmuxFallback.tooOldForBrowser(try #require(TmuxVersion(name: "3.0"))).note
                == "tmux 3.0 on this server is older than 3.2, which attaching this session needs, so this tab runs a "
                + "plain shell.")
        #expect(
            TmuxFallback.sessionNotStarted("my work", "tmux would change its name.").note
                == "The tmux session “my work” has ended, and Shello couldn’t start it again, so this tab runs a plain "
                + "shell: tmux would change its name.")
    }

    // MARK: - Quoting

    /// Backslashes go outside the quotes too, for fish, which reads `\\` and `\'` between single
    /// quotes; and a quote that a combining mark follows is still a quote to the shell.
    @Test(arguments: [
        (#"a\b"#, #"'a'\\'b'"#), ("x'\u{301}; id", "'x'\\''\u{301}; id'"), (#"it's \"#, #"'it'\''s '\\''"#),
    ])
    func quotingKeepsBackslashesAndQuotesFromEveryShell(_ text: String, quoted: String) {
        #expect(Tmux.shellQuoted(text) == quoted)
    }
}

/// Hidden channels that answer each command as the test says, by how it starts, and `tmux -V` with
/// the version given; any other command prints nothing. The commands are recorded.
final class ScriptedChannels: HiddenChannels {
    private let state: Mutex<(answers: [(prefix: String, output: String)], commands: [String])>

    init(version: String) {
        state = Mutex(([("tmux -V", version)], []))
    }

    /// Commands that start with `prefix` print `output`, and exit with 0.
    func answer(_ prefix: String, with output: String) {
        state.withLock { $0.answers.insert((prefix, output), at: 0) }
    }

    var commands: [String] { state.withLock(\.commands) }

    func run(_ command: String) async throws -> SSHCommandResult {
        let output = state.withLock { state in
            state.commands.append(command)
            return state.answers.first { command.hasPrefix($0.prefix) }?.output ?? ""
        }
        return SSHCommandResult(output: Array(output.utf8), errorOutput: [], exitStatus: 0)
    }
}
