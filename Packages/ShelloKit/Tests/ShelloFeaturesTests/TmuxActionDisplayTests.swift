import Foundation
import ShelloTmux
import Testing

@testable import ShelloFeatures

/// What the tmux actions say (`TmuxActionDisplay`): why a name cannot be given to tmux, and what a
/// kill or a detach would end and what runs there now, before the user confirms it (README section 8).
struct TmuxActionDisplayTests {
    typealias Pane = TmuxPaneMapDisplayTests

    static let editor = TmuxSnapshot.Window(
        id: "@1", index: 1, name: "edit", isActive: false, hasActivity: false, hasBell: false,
        layout: TmuxPaneMapDisplayTests.layout,
        panes: [
            Pane.pane(0, left: 0, top: 0, columns: 40, rows: 24, isActive: true, command: "nvim"),
            Pane.pane(1, left: 41, top: 0, columns: 39, rows: 24, command: "make"),
        ])
    static let shell = TmuxSnapshot.Window(
        id: "@0", index: 0, name: "", isActive: true, hasActivity: false, hasBell: false,
        layout: TmuxPaneMapDisplayTests.layout, panes: [Pane.pane(2, left: 0, top: 0, columns: 80, rows: 24)])
    static let client = TmuxSnapshot.Client(
        name: "/dev/pts/3", created: 1_797_461_000, lastActivity: 1_797_461_000, columns: 80, rows: 24)
    static let session = TmuxSnapshot.Session(
        id: "$1", name: "work", created: 1_797_460_000, lastActivity: 1_797_461_000, attachedClients: 1,
        windows: [shell, editor], clients: [client])

    // MARK: - Names

    @Test(arguments: [
        ("work-2_b", nil),
        ("", "Enter a name."),
        ("  ", "Enter a name."),
        ("-x", "A session name can’t start with a hyphen."),
        ("my work", "Use only letters A–Z, digits, hyphens (-) and underscores (_)."),
        ("zürich", "Use only letters A–Z, digits, hyphens (-) and underscores (_)."),
        (String(repeating: "a", count: 65), "Use at most 64 characters."),
        ("work", "A session named “work” is running already."),
    ])
    func newSessionNameFollowsTheHostsRules(_ name: String, problem: String?) {
        #expect(TmuxActionDisplay.problem(with: name, for: .newSession, taken: ["work"]) == problem)
    }

    /// A renamed session or window keeps any name tmux keeps as it is: what a shell or tmux would read
    /// is only data.
    @Test(arguments: [
        TmuxActionDisplay.NameKind.session, .window, .newWindow,
    ])
    func renameTakesAnyNameTmuxKeeps(_ kind: TmuxActionDisplay.NameKind) {
        #expect(TmuxActionDisplay.problem(with: "it's \"q\"; $(id) #{session_id} zürich;", for: kind) == nil)
        #expect(TmuxActionDisplay.problem(with: "-t x", for: kind) == nil)
        #expect(
            TmuxActionDisplay.problem(with: "a\tb", for: kind)
                == "A name can’t have tabs, line breaks or other control characters.")
        #expect(
            TmuxActionDisplay.problem(with: String(repeating: "a", count: 201), for: kind)
                == "Use at most 200 characters.")
    }

    @Test func emptyNameLetsTmuxNameANewWindow() {
        #expect(TmuxActionDisplay.problem(with: "", for: .newWindow) == nil)
        #expect(TmuxActionDisplay.problem(with: "", for: .window) == "Enter a name.")
    }

    /// tmux before 3.7 changes `:` and `.` in a session's name to `_`; a name another session has, as
    /// tmux lists it, is refused.
    @Test func renamedSessionAvoidsWhatTmuxWouldChangeAndNamesTaken() {
        #expect(
            TmuxActionDisplay.problem(with: "a.b", for: .session)
                == "A session name can’t have “:” or “.”: tmux before 3.7 changes them to “_”.")
        #expect(TmuxActionDisplay.problem(with: "a.b", for: .window) == nil)
        #expect(
            TmuxActionDisplay.problem(with: #"a\b"#, for: .session, taken: [#"a\\b"#])
                == #"A session named “a\\b” is running already."#)
    }

    @Test func renamingStartsFromTheNameAsTyped() {
        #expect(TmuxActionDisplay.editable(#"a\\b \\$HOME"#) == #"a\b \$HOME"#)
        #expect(TmuxActionDisplay.editable(#"a\033b"#) == "")
    }

    // MARK: - Kill and detach

    @Test func killingASessionNamesEachWindowWhatRunsAndItsClients() {
        #expect(TmuxActionDisplay.killTitle(Self.session) == "Kill the session “work”?")
        #expect(
            TmuxActionDisplay.killMessage(Self.session, isShownInTab: true) == """
                This closes its 2 windows and ends what runs in them:
                Window 0: zsh
                Window 1 “edit”: nvim, make
                Its attached client is detached.
                The tab here that shows it returns to its shell.
                """)
    }

    @Test func killingAWindowNamesItsPanesAndWhetherTheSessionEnds() {
        #expect(TmuxActionDisplay.killTitle(Self.editor) == "Kill window 1 “edit”?")
        #expect(
            TmuxActionDisplay.killMessage(Self.editor, of: Self.session, isShownInTab: true)
                == "This closes its 2 panes and ends what runs in them: nvim, make.")
        let alone = TmuxSnapshot.Session(
            id: "$2", name: "solo", created: 0, lastActivity: 0, attachedClients: 0, windows: [Self.editor])
        #expect(
            TmuxActionDisplay.killMessage(Self.editor, of: alone, isShownInTab: false) == """
                This closes its 2 panes and ends what runs in them: nvim, make.
                It’s the only window of “solo”, so the session ends too.
                """)
    }

    @Test func killingAPaneNamesWhatStillRuns() {
        let nvim = Self.editor.panes[0]
        #expect(TmuxActionDisplay.killTitle(nvim, of: Self.editor) == "Kill pane 0 of window 1?")
        #expect(
            TmuxActionDisplay.killMessage(nvim, of: Self.editor, in: Self.session, isShownInTab: false) == """
                nvim runs in it, and ends.
                Still running in the window: make.
                """)
        #expect(
            TmuxActionDisplay.killMessage(Self.shell.panes[0], of: Self.shell, in: Self.session, isShownInTab: false)
                == """
                zsh runs in it, and ends.
                It’s the only pane of window 0, so the window closes too.
                """)
    }

    @Test func detachingSaysTheSessionGoesOnAndWhetherItIsTheTabs() {
        let reference = Date(timeIntervalSince1970: 1_797_461_300)
        #expect(TmuxActionDisplay.client(Self.client) == "/dev/pts/3 · 80×24")
        // VoiceOver would read "×" as "times".
        #expect(TmuxActionDisplay.spokenClient(Self.client) == "/dev/pts/3, 80 by 24")
        #expect(TmuxActionDisplay.detachTitle(Self.client) == "Detach /dev/pts/3?")
        let message = TmuxActionDisplay.detachMessage(
            Self.client, of: Self.session, isShownInTab: true, at: reference)
        #expect(
            message.hasSuffix(
                "leaves “work”, which goes on running.\n"
                    + "It’s the client of the tab here that shows the session: that tab’s shell returns from tmux."))
        #expect(TmuxActionDisplay.detachAllTitle(Self.session) == "Detach all clients of “work”?")
        #expect(
            TmuxActionDisplay.detachAllMessage(Self.session, isShownInTab: false)
                == "This detaches 1 terminal from the session, which goes on running.")
    }
}
