import Foundation
import ShelloCore
import ShelloModel
import ShelloTmux

/// What the tmux browser (GLOSSARY) says about the server's sessions and windows, on screen and to
/// VoiceOver (README sections 8 and 16). A window's flags are said in words and shown by a symbol
/// and tmux's own marks, never only by a colour.
enum TmuxBrowserDisplay {
    /// A name tmux listed, as the screen shows it: without the bidirectional overrides and isolates
    /// that would draw it in another order than it has, nor the invisible spaces that could make it
    /// look empty or like another; "Unnamed" if nothing is left. tmux before 3.7 lists them as they
    /// are. Joiners stay, which scripts and emoji need.
    static func shown(_ name: String) -> String {
        let shown = String(String.UnicodeScalarView(name.unicodeScalars.filter { !isHidden($0) }))
        return shown.allSatisfy(\.isWhitespace) ? "Unnamed" : shown
    }

    /// `name` as `shown(_:)` shows it, isolated in text around it, so that a name written right to
    /// left does not move what follows it.
    static func isolated(_ name: String) -> String {
        "\u{2068}\(shown(name))\u{2069}"
    }

    private static func isHidden(_ scalar: Unicode.Scalar) -> Bool {
        (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value)
            || [0x200B, 0x200E, 0x200F, 0x061C, 0x2060, 0xFEFF].contains(scalar.value)
    }

    /// "web-01 · 3 sessions", under the title.
    static func subtitle(host: Host, state: TmuxBrowser.State) -> String {
        guard case .listed(let snapshot) = state else { return host.name }
        return "\(host.name) · \(count(snapshot.sessions.count, "session"))"
    }

    /// How many clients are attached: "Attached, 2 clients", or "Detached".
    static func clients(_ session: TmuxSnapshot.Session) -> String {
        switch session.attachedClients {
        case 0: "Detached"
        case 1: "Attached"
        case let count: "Attached, \(count) clients"
        }
    }

    /// The line under a session's name: "3 windows · active 2m ago · created 3d ago".
    static func summary(_ session: TmuxSnapshot.Session, at reference: Date) -> String {
        [
            count(session.windows.count, "window"),
            "active \(ago(session.lastActivity, at: reference, style: .abbreviated))",
            "created \(ago(session.created, at: reference, style: .abbreviated))",
        ]
        .joined(separator: " · ")
    }

    /// A window as the screen shows it, with tmux's marks for its flags: "1:nvim*" for the current
    /// window, "#" after one with activity, "!" after one that rang the bell.
    static func window(_ window: TmuxSnapshot.Window) -> String {
        var text = window.name.isEmpty ? "\(window.index)" : "\(window.index):\(isolated(window.name))"
        if window.isActive { text += "*" }
        if window.hasActivity { text += "#" }
        if window.hasBell { text += "!" }
        return text
    }

    /// A window as VoiceOver reads it: "window 1, nvim, current, bell".
    static func spokenWindow(_ window: TmuxSnapshot.Window) -> String {
        var parts = ["window \(window.index)"]
        if !window.name.isEmpty { parts.append(shown(window.name)) }
        if window.isActive { parts.append("current") }
        if window.hasActivity { parts.append("activity") }
        if window.hasBell { parts.append("bell") }
        return parts.joined(separator: ", ")
    }

    /// The flags of a session's windows together: what its row shows beside its name.
    static func flags(_ session: TmuxSnapshot.Session) -> (activity: Bool, bell: Bool) {
        (session.windows.contains(where: \.hasActivity), session.windows.contains(where: \.hasBell))
    }

    /// A session's row as VoiceOver reads it after the name: whether clients are attached, whether a
    /// tab of this window shows it, which windows rang the bell or had activity, and how many it has.
    /// Its windows and times are the row's custom content (`spokenWindows(_:)`, `ago`).
    static func spokenValue(_ session: TmuxSnapshot.Session, isShownInTab: Bool) -> String {
        var parts = [clients(session)]
        if isShownInTab { parts.append("open in a tab here") }
        let bells = session.windows.filter(\.hasBell).map { "window \($0.index)" }
        if !bells.isEmpty { parts.append("bell in " + bells.joined(separator: " and ")) }
        let active = session.windows.filter(\.hasActivity).map { "window \($0.index)" }
        if !active.isEmpty { parts.append("activity in " + active.joined(separator: " and ")) }
        parts.append(count(session.windows.count, "window"))
        return parts.joined(separator: ", ")
    }

    /// A session's windows as VoiceOver reads them on request: "window 0, zsh, current; window 1, …".
    static func spokenWindows(_ session: TmuxSnapshot.Session) -> String {
        session.windows.map(spokenWindow).joined(separator: "; ")
    }

    /// What a session's row does: shows the tab that shows it, or attaches it in a new tab; nothing
    /// for a session whose name cannot be given back.
    static func hint(isShownInTab: Bool, canAttach: Bool = true) -> String {
        guard canAttach else { return "Can’t be attached: tmux listed it without a name." }
        return isShownInTab ? "Shows its tab." : "Attaches it in a new tab."
    }

    /// What VoiceOver says once the browser shows something else: the sessions listed, none, or why
    /// there are none. Nil while it loads, so that listing again says nothing until something
    /// changes.
    static func announcement(_ state: TmuxBrowser.State) -> String? {
        switch state {
        case .loading, .connecting: nil
        case .listed(let snapshot) where snapshot.sessions.isEmpty: "No tmux sessions"
        case .listed(let snapshot): count(snapshot.sessions.count, "tmux session")
        case .missing: "tmux isn’t installed"
        case .tooOld: "tmux is too old"
        case .failed(let reason): "Couldn’t list the tmux sessions: \(reason)"
        }
    }

    /// Why the server's tmux is too old for the browser, while a tab still attaches a session.
    static func tooOld(_ version: TmuxVersion, host: Host) -> String {
        "tmux \(version) on \(host.name) is older than \(Tmux.browserMinimumRelease), which the tmux browser needs. "
            + "Attaching the host’s tmux session on connect works from tmux \(Tmux.minimumRelease) on."
    }

    /// The session the empty browser starts, as auto-attach would: the host's.
    static func hostSession(of host: Host) -> TmuxChosenSession {
        TmuxChosenSession(TmuxSessionName(host.tmuxSessionName) ?? TmuxSessionName("main")!)
    }

    /// How long ago the server's time `seconds`, since 1970, was: "2m ago", or "2 minutes ago" when
    /// spoken. A time after `reference`, on a server whose clock runs ahead, is "now".
    static func ago(_ seconds: Int, at reference: Date, style: RelativeDateTimeFormatter.UnitsStyle) -> String {
        let date = min(Date(timeIntervalSince1970: TimeInterval(seconds)), reference)
        let formatter = RelativeDateTimeFormatter()
        formatter.unitsStyle = style
        formatter.dateTimeStyle = .named
        return formatter.localizedString(for: date, relativeTo: reference)
    }

    private static func count(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}
