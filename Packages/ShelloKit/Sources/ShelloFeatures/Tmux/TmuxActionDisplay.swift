import Foundation
import ShelloModel
import ShelloTmux

/// What the tmux actions (README section 8) say: whether a name the user typed can be given to tmux,
/// and if not, what is wrong with it; what a kill or a detach would end, and what runs there now;
/// and what happened. Names and commands from the server are shown as data
/// (`TmuxBrowserDisplay.shown(_:)`, `TmuxPaneMapDisplay.command(_:)`).
enum TmuxActionDisplay {
    /// What a name the user types names.
    enum NameKind: Equatable {
        /// A new session, which a tab then attaches: a `TmuxSessionName`, as a host's session.
        case newSession
        /// A session renamed: any name tmux keeps as it is.
        case session
        /// A window renamed.
        case window
        /// A new window, which tmux names after its program when the name is left empty.
        case newWindow
    }

    /// The longest name a session or window is renamed to, in characters: more than any name a
    /// person types.
    static let maximumNameLength = 200

    /// What is wrong with `name` for `kind`, as one sentence; nil if tmux can be given it as it is.
    /// `taken` are the names, as tmux lists them, of the sessions a new or renamed session's name
    /// must not be.
    static func problem(with name: String, for kind: NameKind, taken: [String] = []) -> String? {
        if kind == .newWindow, name.isEmpty { return nil }
        guard !name.allSatisfy(\.isWhitespace) else { return "Enter a name." }
        switch kind {
        case .newSession:
            if TmuxSessionName(name) == nil {
                if name.unicodeScalars.count > TmuxSessionName.maximumLength {
                    return "Use at most \(TmuxSessionName.maximumLength) characters."
                }
                if name.hasPrefix("-") { return "A session name can’t start with a hyphen." }
                return "Use only letters A–Z, digits, hyphens (-) and underscores (_)."
            }
        case .session, .window, .newWindow:
            if name.unicodeScalars.contains(where: isControl) {
                return "A name can’t have tabs, line breaks or other control characters."
            }
            if name.count > maximumNameLength { return "Use at most \(maximumNameLength) characters." }
            if kind == .session, name.contains(":") || name.contains(".") {
                return "A session name can’t have “:” or “.”: tmux before 3.7 changes them to “_”."
            }
        }
        if kind == .newSession || kind == .session,
            let existing = taken.first(where: { TmuxName.unescaped($0) == Array(name.utf8) })
        {
            return "A session named “\(TmuxBrowserDisplay.shown(existing))” is running already."
        }
        return nil
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
    }

    /// The name tmux lists, `listed`, as the user would type it, to start renaming from; empty if it
    /// stands for no text Shello can show.
    static func editable(_ listed: String) -> String {
        guard let bytes = TmuxName.unescaped(listed), let name = String(validating: bytes, as: UTF8.self),
            !name.unicodeScalars.contains(where: isControl)
        else { return "" }
        return name
    }

    // MARK: - Kill

    /// "Kill the session “work”?"
    static func killTitle(_ session: TmuxSnapshot.Session) -> String {
        "Kill the session “\(TmuxBrowserDisplay.shown(session.name))”?"
    }

    /// What killing `session` ends: each window with what runs in it, the clients it detaches, and
    /// the tab of this window that shows it.
    static func killMessage(_ session: TmuxSnapshot.Session, isShownInTab: Bool) -> String {
        var lines = [
            "This closes its \(count(session.windows.count, "window")) and ends what runs in "
                + "\(session.windows.count == 1 ? "it" : "them"):"
        ]
        lines += session.windows.map { "\(spokenWindowTitle($0)): \(commands(of: $0))" }
        if session.attachedClients > 0 {
            lines.append(
                session.attachedClients == 1
                    ? "Its attached client is detached."
                    : "Its \(session.attachedClients) attached clients are detached.")
        }
        if isShownInTab { lines.append("The tab here that shows it returns to its shell.") }
        return lines.joined(separator: "\n")
    }

    /// "Kill window 1 “logs”?"
    static func killTitle(_ window: TmuxSnapshot.Window) -> String {
        "Kill \(spokenWindowTitle(window).lowercasedFirst)?"
    }

    /// What killing `window` of `session` ends: its panes with what runs in them, and the session
    /// with it when it is the session's only window.
    static func killMessage(_ window: TmuxSnapshot.Window, of session: TmuxSnapshot.Session, isShownInTab: Bool)
        -> String
    {
        var lines = [
            "This closes its \(count(window.panes.count, "pane")) and ends what runs in "
                + "\(window.panes.count == 1 ? "it" : "them"): \(commands(of: window))."
        ]
        if session.windows.count <= 1 {
            lines.append(
                "It’s the only window of “\(TmuxBrowserDisplay.shown(session.name))”, so the session ends too.")
            if isShownInTab { lines.append("The tab here that shows it returns to its shell.") }
        }
        return lines.joined(separator: "\n")
    }

    /// "Kill pane 2 of window 1?"
    static func killTitle(_ pane: TmuxSnapshot.Pane, of window: TmuxSnapshot.Window) -> String {
        "Kill pane \(pane.index) of window \(window.index)?"
    }

    /// What killing `pane` ends: the program in it, and its window, and session, when it is the only
    /// one.
    static func killMessage(
        _ pane: TmuxSnapshot.Pane, of window: TmuxSnapshot.Window, in session: TmuxSnapshot.Session,
        isShownInTab: Bool
    ) -> String {
        var lines = ["\(TmuxPaneMapDisplay.command(pane)) runs in it, and ends."]
        if window.panes.count <= 1 {
            if session.windows.count <= 1 {
                lines.append(
                    "It’s the only pane of the only window of “\(TmuxBrowserDisplay.shown(session.name))”, so the "
                        + "session ends too.")
                if isShownInTab { lines.append("The tab here that shows it returns to its shell.") }
            } else {
                lines.append("It’s the only pane of window \(window.index), so the window closes too.")
            }
        } else {
            let others = window.panes.filter { $0.id != pane.id }
            lines.append(
                "Still running in the window: \(others.map(TmuxPaneMapDisplay.command).joined(separator: ", ")).")
        }
        return lines.joined(separator: "\n")
    }

    // MARK: - Detach

    /// A client as the Detach menu lists it: "/dev/pts/3 · 80×24".
    static func client(_ client: TmuxSnapshot.Client) -> String {
        "\(TmuxBrowserDisplay.shown(client.name)) · \(client.columns)×\(client.rows)"
    }

    /// The client as VoiceOver reads it: "/dev/pts/3, 80 by 24", not "80 times 24".
    static func spokenClient(_ client: TmuxSnapshot.Client) -> String {
        "\(TmuxBrowserDisplay.shown(client.name)), \(client.columns) by \(client.rows)"
    }

    /// "Detach /dev/pts/3?"
    static func detachTitle(_ client: TmuxSnapshot.Client) -> String {
        "Detach \(TmuxBrowserDisplay.shown(client.name))?"
    }

    /// What detaching `client` of `session` does: the terminal leaves the session, which goes on
    /// running; and if a tab of this window shows the session, that the tab may be that terminal.
    static func detachMessage(
        _ client: TmuxSnapshot.Client, of session: TmuxSnapshot.Session, isShownInTab: Bool, at reference: Date
    ) -> String {
        var lines = [
            "That terminal, \(client.columns) by \(client.rows) and attached "
                + "\(TmuxBrowserDisplay.ago(client.created, at: reference, style: .full)), leaves "
                + "“\(TmuxBrowserDisplay.shown(session.name))”, which goes on running."
        ]
        if isShownInTab {
            lines.append(
                session.clients.count == 1
                    ? "It’s the client of the tab here that shows the session: that tab’s shell returns from tmux."
                    : "If it’s the client of the tab here that shows the session, that tab’s shell returns from tmux.")
        }
        return lines.joined(separator: "\n")
    }

    /// "Detach all clients of “work”?"
    static func detachAllTitle(_ session: TmuxSnapshot.Session) -> String {
        "Detach all clients of “\(TmuxBrowserDisplay.shown(session.name))”?"
    }

    /// What detaching every client of `session` does.
    static func detachAllMessage(_ session: TmuxSnapshot.Session, isShownInTab: Bool) -> String {
        var lines = [
            "This detaches \(count(session.clients.count, "terminal")) from the session, which goes on running."
        ]
        if isShownInTab { lines.append("The tab here that shows it is one of them: its shell returns from tmux.") }
        return lines.joined(separator: "\n")
    }

    // MARK: - Outcomes

    /// What the browser says when what an action targeted has gone: nothing was done.
    static func gone(_ what: String) -> String {
        "\(what) is no longer there, or moved, so Shello did nothing. The list now shows what the server has."
    }

    /// What the browser says when tmux renamed something otherwise than asked.
    static func renamedOtherwise(_ listed: String) -> String {
        "tmux lists the new name as “\(TmuxBrowserDisplay.shown(listed))”: some versions of tmux change characters "
            + "such as “$” before a letter in names."
    }

    // MARK: - Words

    /// "Window 1 “logs”", or "Window 1" without a name.
    static func spokenWindowTitle(_ window: TmuxSnapshot.Window) -> String {
        window.name.isEmpty
            ? "Window \(window.index)" : "Window \(window.index) “\(TmuxBrowserDisplay.shown(window.name))”"
    }

    /// What runs in a window's panes: "zsh, nvim", or "nothing listed".
    static func commands(of window: TmuxSnapshot.Window) -> String {
        window.panes.isEmpty ? "nothing listed" : window.panes.map(TmuxPaneMapDisplay.command).joined(separator: ", ")
    }

    private static func count(_ count: Int, _ noun: String) -> String {
        "\(count) \(noun)\(count == 1 ? "" : "s")"
    }
}

extension String {
    /// The text with its first character lowercased: "window 1" from "Window 1".
    fileprivate var lowercasedFirst: String {
        prefix(1).lowercased() + dropFirst()
    }
}
