import Foundation
import ShelloCore
import ShelloModel
import ShelloTmux
import Testing

@testable import ShelloFeatures

/// What the tmux browser says about sessions and windows (`TmuxBrowserDisplay`): a window's flags
/// in tmux's marks and in words, never only in a colour (README section 16), and names drawn in the
/// order they have.
struct TmuxBrowserDisplayTests {
    static let reference = Date(timeIntervalSince1970: 1_797_461_800)

    static func window(
        _ index: Int, _ name: String, isActive: Bool = false, hasActivity: Bool = false, hasBell: Bool = false
    ) -> TmuxSnapshot.Window {
        TmuxSnapshot.Window(
            id: "@\(index)", index: index, name: name, isActive: isActive, hasActivity: hasActivity, hasBell: hasBell)
    }

    static let session = TmuxSnapshot.Session(
        id: "$0", name: "main", created: 1_797_461_800 - 3 * 86_400, lastActivity: 1_797_461_800 - 120,
        attachedClients: 2,
        windows: [
            window(0, "zsh", isActive: true), window(1, "nvim", hasBell: true), window(2, "logs", hasActivity: true),
        ],
        clients: [])

    @Test func windowsShowTmuxsMarks() {
        // The name isolated, so that one written right to left leaves the marks after it.
        #expect(TmuxBrowserDisplay.window(Self.window(0, "zsh", isActive: true)) == "0:\u{2068}zsh\u{2069}*")
        #expect(TmuxBrowserDisplay.window(Self.window(1, "nvim", hasBell: true)) == "1:\u{2068}nvim\u{2069}!")
        #expect(
            TmuxBrowserDisplay.window(Self.window(2, "logs", hasActivity: true, hasBell: true))
                == "2:\u{2068}logs\u{2069}#!")
        #expect(TmuxBrowserDisplay.window(Self.window(3, "")) == "3")
    }

    @Test func windowsSayTheirFlagsInWords() {
        #expect(TmuxBrowserDisplay.spokenWindow(Self.window(0, "zsh", isActive: true)) == "window 0, zsh, current")
        #expect(
            TmuxBrowserDisplay.spokenWindow(Self.window(2, "logs", hasActivity: true, hasBell: true))
                == "window 2, logs, activity, bell")
    }

    @Test func clientsSayHowManyAreAttached() {
        var session = Self.session
        #expect(TmuxBrowserDisplay.clients(session) == "Attached, 2 clients")
        session = TmuxSnapshot.Session(
            id: "$1", name: "x", created: 1, lastActivity: 1, attachedClients: 1, windows: [], clients: [])
        #expect(TmuxBrowserDisplay.clients(session) == "Attached")
        session = TmuxSnapshot.Session(
            id: "$1", name: "x", created: 1, lastActivity: 1, attachedClients: 0, windows: [], clients: [])
        #expect(TmuxBrowserDisplay.clients(session) == "Detached")
    }

    /// VoiceOver hears a session's state after its name, short: clients, its tab, which windows rang
    /// the bell or had activity, how many windows. The windows and times are custom content.
    @Test func sessionsSayTheirStateInWords() {
        #expect(
            TmuxBrowserDisplay.spokenValue(Self.session, isShownInTab: true)
                == "Attached, 2 clients, open in a tab here, bell in window 1, activity in window 2, 3 windows")
        #expect(
            TmuxBrowserDisplay.spokenWindows(Self.session)
                == "window 0, zsh, current; window 1, nvim, bell; window 2, logs, activity")
        #expect(TmuxBrowserDisplay.hint(isShownInTab: true) == "Shows its tab.")
        #expect(TmuxBrowserDisplay.hint(isShownInTab: false) == "Attaches it in a new tab.")
        #expect(
            TmuxBrowserDisplay.hint(isShownInTab: false, canAttach: false)
                == "Can’t be attached: tmux listed it without a name.")
    }

    /// What VoiceOver says once the browser lists, finds nothing, or fails; nothing while it loads.
    @Test func announcementsSayWhatTheBrowserFound() throws {
        #expect(TmuxBrowserDisplay.announcement(.loading) == nil)
        #expect(TmuxBrowserDisplay.announcement(.connecting) == nil)
        #expect(TmuxBrowserDisplay.announcement(.listed(.empty)) == "No tmux sessions")
        #expect(TmuxBrowserDisplay.announcement(.listed(TmuxSnapshot(sessions: [Self.session]))) == "1 tmux session")
        #expect(TmuxBrowserDisplay.announcement(.missing) == "tmux isn’t installed")
        #expect(TmuxBrowserDisplay.announcement(.tooOld(try #require(TmuxVersion(name: "3.0")))) == "tmux is too old")
        #expect(TmuxBrowserDisplay.announcement(.failed("timed out")) == "Couldn’t list the tmux sessions: timed out")
    }

    @Test func summarySaysWindowsAndTimes() {
        let summary = TmuxBrowserDisplay.summary(Self.session, at: Self.reference)

        #expect(summary.hasPrefix("3 windows · active "))
        #expect(summary.contains(" · created "))
    }

    /// A server whose clock runs ahead lists times after now: they are now.
    @Test func timeAheadOfNowIsNow() {
        #expect(
            TmuxBrowserDisplay.ago(1_797_461_900, at: Self.reference, style: .full)
                == TmuxBrowserDisplay.ago(1_797_461_800, at: Self.reference, style: .full))
    }

    /// Bidirectional overrides would draw a name in another order than it has, so a session could
    /// pass for another: they are not drawn.
    @Test func namesAreDrawnWithoutBidirectionalOverrides() {
        #expect(TmuxBrowserDisplay.shown("prod\u{202E}gol.exe") == "prodgol.exe")
        #expect(TmuxBrowserDisplay.shown("a\u{2066}b\u{2069}\u{200F}c") == "abc")
        #expect(TmuxBrowserDisplay.shown("zürich 東京") == "zürich 東京")
        // Invisible spaces go, and a name of nothing else is unnamed; joiners stay, for emoji.
        #expect(TmuxBrowserDisplay.shown("a\u{200B}b\u{FEFF}") == "ab")
        #expect(TmuxBrowserDisplay.shown("\u{202E}\u{200B}") == "Unnamed")
        #expect(TmuxBrowserDisplay.shown("👩\u{200D}💻") == "👩\u{200D}💻")
        #expect(TmuxBrowserDisplay.isolated("שלום") == "\u{2068}שלום\u{2069}")
    }

    @Test func subtitleCountsTheSessions() {
        let host = Host(name: "web-01", address: "web", username: "deploy", authMethod: .password)

        #expect(
            TmuxBrowserDisplay.subtitle(host: host, state: .listed(TmuxSnapshot(sessions: [Self.session])))
                == "web-01 · 1 session")
        #expect(TmuxBrowserDisplay.subtitle(host: host, state: .loading) == "web-01")
    }

    /// With no sessions, the browser starts the host's own, as auto-attach would; "main" if its
    /// name could not be typed.
    @Test func emptyBrowserStartsTheHostsSession() {
        var host = Host(name: "web-01", address: "web", username: "deploy", authMethod: .password)
        host.tmuxSessionName = "work"
        #expect(TmuxBrowserDisplay.hostSession(of: host).name == "work")
        host.tmuxSessionName = "it's"
        #expect(TmuxBrowserDisplay.hostSession(of: host).name == "main")
    }

    @Test func tooOldSaysWhichVersionIsNeeded() throws {
        let host = Host(name: "web-01", address: "web", username: "deploy", authMethod: .password)

        #expect(
            TmuxBrowserDisplay.tooOld(try #require(TmuxVersion(name: "3.0")), host: host)
                == "tmux 3.0 on web-01 is older than 3.2, which the tmux browser needs. Attaching the host’s tmux "
                + "session on connect works from tmux 1.8 on.")
    }
}
