// The tmux actions of the tmux browser and its pane map (README section 8, docs/spec/STACK.md section
// 7.6): new session, rename, kill, new window, split, select and detach, each one tmux command on a
// hidden channel. They target sessions, windows and panes by tmux's identifiers (`$1`, `@2`, `%3`),
// never by name, so that they work whatever the key bindings are and whatever runs in the pane, and
// an action on something that has gone fails rather than landing elsewhere. A name the user types
// reaches tmux as one shell-quoted argument (`TmuxName.argument(for:)`), and tmux's answer says
// whether it named the session or window exactly that.
import ShelloModel
import ShelloSSH

/// A session, by tmux's identifier for it, such as `$1`: never by name, which tmux reads as a prefix
/// or a pattern.
public struct TmuxSessionTarget: Hashable, Sendable {
    /// The session's identifier, such as `$1`.
    public let session: String

    /// The target, or nil unless `session` is `$` and digits, as tmux lists it.
    public init?(session: String) {
        guard TmuxIdentifier.isValid(session, marker: "$") else { return nil }
        self.session = session
    }
}

/// A window of a session, by tmux's identifiers for them, as `$1:@2`: tmux finds the window only in
/// that session, so a window that has gone, or is no longer linked to the session, fails the command.
public struct TmuxWindowTarget: Hashable, Sendable {
    /// The session's identifier, such as `$1`.
    public let session: String
    /// The window's identifier, such as `@2`.
    public let window: String

    /// The target, or nil unless each identifier is its marker and digits, as tmux lists it.
    public init?(session: String, window: String) {
        guard TmuxIdentifier.isValid(session, marker: "$"), TmuxIdentifier.isValid(window, marker: "@") else {
            return nil
        }
        self.session = session
        self.window = window
    }

    /// The target of identifiers already checked, as a pane target's are.
    init(checkedSession session: String, window: String) {
        self.session = session
        self.window = window
    }

    /// The target as tmux reads it: `$1:@2`.
    var argument: String { "\(session):\(window)" }
}

/// A client attached to a session (`TmuxSnapshot.Client`), by tmux's name for it and the session's
/// identifier: the client is detached only while it still shows that session.
public struct TmuxClientTarget: Hashable, Sendable {
    /// The identifier of the session the client showed when it was listed, such as `$1`.
    public let session: String
    /// tmux's name for the client: its terminal's device, such as `/dev/pts/3`, or `client-` and its
    /// process.
    public let name: String

    /// The longest client name taken: more than any terminal device's path.
    static let maximumNameLength = 256

    /// The target, or nil unless `session` is an identifier and `name` looks like a name tmux gives a
    /// client: 1 to 256 ASCII letters, digits, `/`, `.`, `_` and `-`, which mean nothing more to a
    /// shell between quotes nor to tmux as a target. The name is the server's data.
    public init?(session: String, name: String) {
        guard TmuxIdentifier.isValid(session, marker: "$"), !name.isEmpty,
            name.unicodeScalars.count <= Self.maximumNameLength,
            name.unicodeScalars.allSatisfy({ scalar in
                switch scalar {
                case "a"..."z", "A"..."Z", "0"..."9", "/", ".", "_", "-": true
                default: false
                }
            })
        else { return nil }
        self.session = session
        self.name = name
    }
}

/// Where `split-window` puts the new pane, beside the pane it splits.
public enum TmuxSplit: Hashable, Sendable {
    /// To the right: the pane is split into a left and a right one (`split-window -h`).
    case right
    /// Below: the pane is split into a top and a bottom one (`split-window -v`).
    case down
}

/// An action on a tmux server (README section 8), as the tmux browser and its pane map carry it out:
/// one tmux command on a hidden channel (`Tmux.perform(_:on:)`).
public enum TmuxAction: Hashable, Sendable {
    /// Starts a session of this name, detached (`new-session -d`); the browser then attaches it.
    case newSession(TmuxSessionName)
    /// Renames a session to the name given, as the user typed it.
    case renameSession(TmuxSessionTarget, to: String)
    /// Ends a session, and every program in its windows.
    case killSession(TmuxSessionTarget)
    /// Makes a window in the session, its current one, named as given, or as tmux names it, after
    /// its program, when nil.
    case newWindow(TmuxSessionTarget, name: String?)
    /// Renames a window to the name given, as the user typed it.
    case renameWindow(TmuxWindowTarget, to: String)
    /// Closes a window, and every program in its panes.
    case killWindow(TmuxWindowTarget)
    /// Makes a window its session's current one, without attaching it.
    case selectWindow(TmuxWindowTarget)
    /// Makes a pane its window's active one and the window its session's current one, without
    /// attaching it (`Tmux.selectCommand(_:)`).
    case selectPane(TmuxPaneTarget)
    /// Splits a pane in two; the new pane is the active one.
    case split(TmuxPaneTarget, TmuxSplit)
    /// Closes a pane, and the program in it.
    case killPane(TmuxPaneTarget)
    /// Detaches one client of a session, while it shows the session still.
    case detachClient(TmuxClientTarget)
    /// Detaches every client of a session.
    case detachAllClients(TmuxSessionTarget)
}

/// What `Tmux.perform(_:on:)` did.
public enum TmuxActionOutcome: Hashable, Sendable {
    /// Done, with nothing more to say.
    case done
    /// Started the session, by its identifier and name as tmux lists it (`newSession`).
    case startedSession(id: String, name: String)
    /// Made the pane, of a new window or of a split (`newWindow`, `split`): its identifiers, and its
    /// window's name as tmux lists it.
    case pane(TmuxSnapshot.PrintedPane)
    /// Renamed the session or window exactly as asked, which tmux lists under this name.
    case renamed(String)
    /// Renamed the session or window, which tmux lists under this name, and which stands for another
    /// than the one given, as tmux 3.4 lists a `$` before a letter as `\$` (`TmuxName`), and tmux
    /// before 3.7 a `:` or `.` in a session's name as `_`.
    case renamedOtherwise(String)
    /// The session, window, pane or client is gone, or no longer where it was: nothing was done.
    case gone
}

extension Tmux {
    /// The command that carries out `action`, targeting by identifiers only.
    /// - Throws: `TmuxError.unusableName` for a name tmux cannot be given as it is
    ///   (`TmuxName.argument(for:)`): empty, or with a control character.
    public static func command(for action: TmuxAction) throws -> String {
        func name(_ name: String) throws -> String {
            guard let argument = TmuxName.argument(for: name) else { throw TmuxError.unusableName }
            return shellQuoted(argument)
        }
        let pane = shellQuoted(TmuxSnapshot.paneCreatedFormat)
        switch action {
        case .newSession(let session):
            let format = shellQuoted(TmuxSnapshot.startedFormat)
            return "tmux -u new-session -d -P -F \(format) -s \(try name(session.rawValue))"
        case .renameSession(let target, let newName):
            let session = shellQuoted(target.session)
            return "tmux -u rename-session -t \(session) -- \(try name(newName))"
                + " ';' display-message -p -t \(session) \(shellQuoted(TmuxSnapshot.startedFormat))"
        case .killSession(let target):
            return "tmux kill-session -t \(shellQuoted(target.session))"
        case .newWindow(let target, let newName):
            // `$1:` is the session's next free index.
            let named = try newName.map { " -n \(try name($0))" } ?? ""
            return "tmux -u new-window -P -F \(pane) -t \(shellQuoted("\(target.session):"))\(named)"
        case .renameWindow(let target, let newName):
            let window = shellQuoted(target.argument)
            return "tmux -u rename-window -t \(window) -- \(try name(newName))"
                + " ';' display-message -p -t \(window) \(pane)"
        case .killWindow(let target):
            return "tmux kill-window -t \(shellQuoted(target.argument))"
        case .selectWindow(let target):
            return "tmux select-window -t \(shellQuoted(target.argument))"
        case .selectPane(let target):
            return selectCommand(target)
        case .split(let target, let split):
            let flag = split == .right ? "-h" : "-v"
            return "tmux -u split-window \(flag) -P -F \(pane) -t \(shellQuoted(target.argument))"
        case .killPane(let target):
            return "tmux kill-pane -t \(shellQuoted(target.argument))"
        case .detachClient(let target):
            // Only while the client shows the session still: a client that switched to another session
            // meanwhile, or a terminal device another client now has, is left alone. `grep -Fx` matches
            // the whole line as it is.
            let client = shellQuoted(target.name)
            return "tmux list-clients -t \(shellQuoted(target.session)) -F '#{client_name}'"
                + " | grep -Fxq -e \(client) && tmux detach-client -t \(client)"
        case .detachAllClients(let target):
            return "tmux detach-client -s \(shellQuoted(target.session))"
        }
    }

    /// Carries out `action` on a hidden channel (`command(for:)`), and reads tmux's answer: after a
    /// new session, new window or rename, the name tmux gives back, which must be the name given.
    /// - Returns: What tmux did; `.gone` when the session, window, pane or client is no longer there,
    ///   or no tmux server runs any more, so that nothing was done.
    /// - Throws: `TmuxError.commandFailed` with tmux's own message, without control characters, when
    ///   tmux refused otherwise, as for a session name that another session has;
    ///   `TmuxError.unusableName` for a name tmux cannot be given, or would change on a new session
    ///   or window, which is then ended again; the `SSHError` of the connection; or
    ///   `CancellationError`.
    public static func perform(_ action: TmuxAction, on channels: some HiddenChannels) async throws
        -> TmuxActionOutcome
    {
        let result = try await channels.run(command(for: action))
        guard result.exitStatus == 0 else {
            if isGone(result) { return .gone }
            // A client that is no longer the session's: `grep` found nothing, and said nothing.
            if case .detachClient = action, result.exitStatus == 1, result.errorOutput.isEmpty { return .gone }
            // `detach-client` looks for a client to act for even with `-s`, and finds none when none
            // is attached anywhere: then none is attached to the session either.
            if case .detachAllClients = action, message(of: result).contains("no current client") { return .done }
            throw TmuxError.commandFailed(exitStatus: result.exitStatus, message(of: result))
        }
        switch action {
        case .newSession(let name):
            guard let started = TmuxSnapshot.startedSession(in: result.output) else {
                throw TmuxError.commandFailed(exitStatus: 0, "tmux didn’t say which session it started.")
            }
            guard started.name == name.rawValue else {
                _ = try await channels.run("tmux kill-session -t \(shellQuoted(started.id))")
                throw TmuxError.unusableName
            }
            return .startedSession(id: started.id, name: started.name)
        case .renameSession(_, let name):
            guard let renamed = TmuxSnapshot.startedSession(in: result.output) else {
                throw TmuxError.commandFailed(exitStatus: 0, "tmux didn’t say what it named the session.")
            }
            return names(renamed.name, name) ? .renamed(renamed.name) : .renamedOtherwise(renamed.name)
        case .newWindow(_, let name):
            guard let made = TmuxSnapshot.printedPane(in: result.output) else {
                throw TmuxError.commandFailed(exitStatus: 0, "tmux didn’t say which window it made.")
            }
            if let name, !names(made.windowName, name) {
                if let window = TmuxWindowTarget(session: made.session, window: made.window) {
                    _ = try await channels.run("tmux kill-window -t \(shellQuoted(window.argument))")
                }
                throw TmuxError.unusableName
            }
            return .pane(made)
        case .renameWindow(_, let name):
            guard let renamed = TmuxSnapshot.printedPane(in: result.output) else {
                throw TmuxError.commandFailed(exitStatus: 0, "tmux didn’t say what it named the window.")
            }
            let listed = renamed.windowName
            return names(listed, name) ? .renamed(listed) : .renamedOtherwise(listed)
        case .split:
            guard let made = TmuxSnapshot.printedPane(in: result.output) else {
                throw TmuxError.commandFailed(exitStatus: 0, "tmux didn’t say which pane it made.")
            }
            return .pane(made)
        case .killSession, .killWindow, .selectWindow, .selectPane, .killPane, .detachClient, .detachAllClients:
            return .done
        }
    }

    /// Whether the name tmux lists, `listed`, stands for `name`, byte for byte.
    static func names(_ listed: String, _ name: String) -> Bool {
        TmuxName.unescaped(listed) == Array(name.utf8)
    }

    /// Whether tmux failed because what the command targets is not there, or no tmux server runs.
    static func isGone(_ result: SSHCommandResult) -> Bool {
        let message = String(decoding: result.errorOutput, as: UTF8.self)
        let goneMessages = [
            "can't find pane", "can't find window", "can't find session", "can't find client",
            // tmux 3.4, when its server exits as the command reaches it, with its last session.
            "server exited unexpectedly",
        ]
        return isNoServer(result) || (result.exitStatus == 1 && goneMessages.contains { message.contains($0) })
    }

    /// What tmux said about a command that failed, as one line without control characters or
    /// bidirectional overrides: the first line it wrote to standard error, or else to its output, or
    /// else its exit status.
    static func message(of result: SSHCommandResult) -> String {
        for stream in [result.errorOutput, result.output] {
            let line = TmuxCheck.detail(String(decoding: stream, as: UTF8.self))
            if !line.isEmpty { return line }
        }
        return result.exitStatus.map { "tmux exited with status \($0)." } ?? "tmux ended without a status."
    }
}

/// tmux's identifiers: `$` for a session, `@` for a window and `%` for a pane, then digits.
enum TmuxIdentifier {
    /// Whether `text` is `marker` and 1 to 18 ASCII digits, as tmux lists an identifier.
    static func isValid(_ text: String, marker: Character) -> Bool {
        text.first == marker && text.count > 1 && text.count <= 19
            && text.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
    }
}
