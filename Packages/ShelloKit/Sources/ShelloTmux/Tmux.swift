// tmux on a server, which Shello asks over hidden channels (docs/spec/STACK.md section 7.6): its
// version, which decides whether a connection attaches a tmux session (README section 8), its
// sessions, and what the tmux browser lists. No UIKit, so that it stays buildable on Linux (STACK
// section 4).
import ShelloModel
import ShelloSSH

/// Where Shello runs tmux's commands: the hidden channels (GLOSSARY) of a connection, which never
/// show in a tab. `SSHConnection` has them; tests stand in for it.
public protocol HiddenChannels: Sendable {
    /// Runs `command` on a hidden channel, and returns what it printed and how it exited.
    func run(_ command: String) async throws -> SSHCommandResult
}

extension SSHConnection: HiddenChannels {}

/// tmux on a server, as Shello asks it over hidden channels.
public enum Tmux {
    /// The oldest tmux that Shello attaches a tmux session with: 1.8, which added `new-session -A`,
    /// the one command auto-attach runs, which attaches the session, or starts it if it is not
    /// running. The distributions whose OpenSSH is 8.8 or later, the oldest Shello supports (README
    /// section 4), ship tmux 3.2a or later, as Alpine 3.15 and Ubuntu 22.04 do; the test servers
    /// have 3.4 and 3.7c.
    public static let minimumRelease = TmuxVersion.Release(major: 1, minor: 8)

    /// The oldest tmux that the tmux browser (GLOSSARY) lists: 3.2. Its formats need 2.4
    /// (`client_name`; `session_activity` came with 2.1). tmux reads a new session's name as a format
    /// from 2.7 on, which is why each `#` is doubled. And from 3.2 on, tmux keeps a session's name
    /// with what it would not print escaped (`TmuxName`), so that a listed name has no tab, which
    /// the formats separate their fields with, and reads back as the name it stands for. The
    /// distributions whose OpenSSH is 8.8 or later ship 3.2a or later; the test servers have 3.4
    /// and 3.7c, and CI Homebrew's latest.
    public static let browserMinimumRelease = TmuxVersion.Release(major: 3, minor: 2)

    /// The command that prints tmux's version.
    static let versionCommand = "tmux -V"

    /// The command that lists the tmux sessions, in `TmuxSession.listFormat`. With `-u`, tmux passes
    /// the format's tabs and the names' UTF-8 on as they are, whatever the server's locale.
    static let listSessionsCommand = "tmux -u list-sessions -F \(shellQuoted(TmuxSession.listFormat))"

    /// The command that lists what the tmux browser shows, in one tmux client, so that the four lists
    /// are of the same moment: the sessions, every session's windows, every window's panes for the
    /// pane map, and the clients, each in its format of `TmuxSnapshot`. With `-u`, tmux passes the
    /// formats' tabs and the names' UTF-8 on as they are, whatever the server's locale.
    public static let snapshotCommand =
        "tmux -u list-sessions -F \(shellQuoted(TmuxSnapshot.sessionFormat))"
        + " ';' list-windows -a -F \(shellQuoted(TmuxSnapshot.windowFormat))"
        + " ';' list-panes -a -F \(shellQuoted(TmuxSnapshot.paneFormat))"
        + " ';' list-clients -F \(shellQuoted(TmuxSnapshot.clientFormat))"

    /// The command that makes `target`'s pane the active one of its window, then that window its
    /// session's current one, as a tap on a pane in the pane map does (GLOSSARY). Both target
    /// identifiers, never names: `select-pane` finds the pane only in that window of that session, so
    /// a pane that closed or moved to another window fails it, and tmux skips the rest of the command,
    /// and selects nothing else. tmux unzooms a zoomed window when another of its panes is selected.
    public static func selectCommand(_ target: TmuxPaneTarget) -> String {
        "tmux select-pane -t \(shellQuoted("\(target.session):\(target.window).\(target.pane)"))"
            + " ';' select-window -t \(shellQuoted("\(target.session):\(target.window)"))"
    }

    /// Selects `target`'s window and pane on the server, on a hidden channel (`selectCommand(_:)`).
    /// - Returns: `.selected`, or `.gone` when the pane, its window or its session is no longer
    ///   there, or no tmux server runs any more.
    /// - Throws: `TmuxError` when tmux fails otherwise; the `SSHError` of the connection; or
    ///   `CancellationError`.
    public static func select(_ target: TmuxPaneTarget, on channels: some HiddenChannels) async throws
        -> TmuxSelection
    {
        let result = try await channels.run(selectCommand(target))
        guard result.exitStatus == 0 else {
            let message = String(decoding: result.errorOutput, as: UTF8.self)
            let goneMessages = ["can't find pane", "can't find window", "can't find session"]
            if isNoServer(result) || (result.exitStatus == 1 && goneMessages.contains { message.contains($0) }) {
                return .gone
            }
            throw TmuxError.commandFailed(exitStatus: result.exitStatus, TmuxCheck.detail(of: result))
        }
        return .selected
    }

    /// Checks tmux on the server on a hidden channel: `tmux -V`, with the `PATH` the server gives a
    /// command, as `ssh host tmux -V` runs it. A tmux that only the login shell's profile puts on the
    /// `PATH`, as Homebrew's on a Mac, counts as missing.
    /// - Throws: `CancellationError`, or the `SSHError` of a connection that is gone. A command that
    ///   failed otherwise is a result: Shello cannot tell what tmux there is.
    public static func check(on channels: some HiddenChannels) async throws -> TmuxCheck {
        try await check(on: channels, passingOnRefusal: false)
    }

    /// As `check(on:)`, but a channel the server refused, as one that allows a single session a
    /// connection (`MaxSessions 1`) refuses a second one beside a tab's shell, is thrown as
    /// `SSHError.channelRefused`: the tmux browser then asks on a connection of its own.
    public static func checkForBrowser(on channels: some HiddenChannels) async throws -> TmuxCheck {
        try await check(on: channels, passingOnRefusal: true)
    }

    private static func check(on channels: some HiddenChannels, passingOnRefusal: Bool) async throws -> TmuxCheck {
        let result: SSHCommandResult
        do {
            result = try await channels.run(versionCommand)
        } catch let error as SSHError where error.endsTheConnection || (passingOnRefusal && error.isRefusal) {
            throw error
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return .unknown(TmuxCheck.detail(String(describing: error)))
        }
        switch result.exitStatus {
        case 0?:
            guard let version = TmuxVersion(versionOutput: result.output) else {
                return .unknown(TmuxCheck.detail(of: result))
            }
            return version.isAtLeast(minimumRelease) ? .available(version) : .tooOld(version)
        case 127?:
            // The shell's status for a command it did not find.
            return .missing
        default:
            return .unknown(TmuxCheck.detail(of: result))
        }
    }

    /// How a connection of a host with auto-attach on starts (README section 8): it attaches the tmux
    /// session `sessionName`, if the server's tmux can, which a hidden channel checks first; else it
    /// runs a plain shell, for the reason given.
    /// - Throws: As `check(on:)`.
    public static func attachment(sessionName: String, on channels: some HiddenChannels) async throws
        -> TmuxAttachment
    {
        guard let name = TmuxSessionName(sessionName) else {
            return .plainShell(.invalidSessionName(TmuxCheck.detail(sessionName)))
        }
        switch try await check(on: channels) {
        case .available(let version): return .attaching(TmuxAttach(name), version)
        case .missing: return .plainShell(.missing)
        case .tooOld(let version): return .plainShell(.tooOld(version))
        case .unknown(let detail): return .plainShell(.unknown(detail))
        }
    }

    /// How a connection of a tab attached from the tmux browser starts (README section 8): it
    /// attaches the session the user chose there, `session`, if the server's tmux can, which a hidden
    /// channel checks first; else it runs a plain shell, for the reason given.
    ///
    /// A name a host's own session could have (`TmuxSessionName`) is typed as auto-attach types it,
    /// `tmux -u new-session -A -s '<name>'`. Any other name is never typed: a hidden channel finds
    /// the session running under it, or starts it anew, detached, as `new-session -A` would, and the
    /// tab types `tmux -u attach-session -t '$3'` with tmux's identifier for it. Typed into a shell,
    /// a name's other characters could reach its line editor as keys: some shells read a byte that
    /// is not ASCII, in a locale that is not UTF-8, as Meta and a key, and a control character as
    /// an editing command.
    /// - Throws: As `check(on:)`, and when the connection is gone under the hidden channel that finds
    ///   the session.
    public static func attachment(chosen session: TmuxChosenSession, on channels: some HiddenChannels)
        async throws -> TmuxAttachment
    {
        let version: TmuxVersion
        switch try await check(on: channels) {
        case .available(let available): version = available
        case .missing: return .plainShell(.missing)
        case .tooOld(let old): return .plainShell(.tooOld(old))
        case .unknown(let detail): return .plainShell(.unknown(detail))
        }
        if let name = TmuxSessionName(session.name) {
            return .attaching(TmuxAttach(name), version)
        }
        guard version.isAtLeast(browserMinimumRelease) else { return .plainShell(.tooOldForBrowser(version)) }
        do {
            let id = try await identifier(of: session, on: channels)
            let command = "tmux -u attach-session -t \(shellQuoted(id))"
            return .attaching(TmuxAttach(sessionName: session.name, command: command), version)
        } catch let error as TmuxError {
            return .plainShell(.sessionNotStarted(session.name, error.detail))
        }
    }

    /// tmux's identifier of the session `session` names: the one running under that name, or else
    /// one started anew under it, detached, as `new-session -A` would start it. A session started
    /// anew that tmux lists under another name, as tmux 3.4 lists a `$` before a letter, is ended
    /// again: Shello would not find it under the chosen name on the next reconnect.
    /// - Throws: `TmuxError` when tmux fails, or the name cannot be given to tmux; the `SSHError` of
    ///   the connection; or `CancellationError`.
    static func identifier(of session: TmuxChosenSession, on channels: some HiddenChannels) async throws -> String {
        if let running = try await sessions(on: channels).first(where: { $0.name == session.name }) {
            return running.id
        }
        guard let argument = TmuxName.argument(forListed: session.name) else {
            throw TmuxError.unusableName
        }
        let result = try await channels.run(
            "tmux -u new-session -d -P -F \(shellQuoted(TmuxSnapshot.startedFormat)) -s \(shellQuoted(argument))")
        guard result.exitStatus == 0, let started = TmuxSnapshot.startedSession(in: result.output) else {
            throw TmuxError.commandFailed(exitStatus: result.exitStatus, TmuxCheck.detail(of: result))
        }
        guard started.name == session.name else {
            _ = try await channels.run("tmux kill-session -t \(shellQuoted(started.id))")
            throw TmuxError.unusableName
        }
        return started.id
    }

    /// The command that attaches the tmux session `session`, or starts it if it is not running, as
    /// `tmux new -A -s main` does. `-u` tells tmux that the terminal takes UTF-8, which Shello's
    /// always does: without it, tmux draws other characters than ASCII as `_` when the server's shell
    /// has no UTF-8 locale, and libssh sends none. The name is quoted for the shell, although a
    /// `TmuxSessionName` has nothing a shell would read in it.
    public static func attachCommand(for session: TmuxSessionName) -> String {
        "tmux -u new-session -A -s \(shellQuoted(session.rawValue))"
    }

    /// The tmux sessions running on the server, listed on a hidden channel: none when no tmux server
    /// runs.
    /// - Throws: `TmuxError` when tmux fails otherwise, as when it is missing; the `SSHError` of the
    ///   connection; or `CancellationError`.
    public static func sessions(on channels: some HiddenChannels) async throws -> [TmuxSession] {
        let result = try await channels.run(listSessionsCommand)
        guard result.exitStatus == 0 else {
            if isNoServer(result) { return [] }
            throw TmuxError.commandFailed(exitStatus: result.exitStatus, TmuxCheck.detail(of: result))
        }
        return TmuxSession.sessions(inListOutput: result.output)
    }

    /// What the tmux browser shows (GLOSSARY): the sessions, their windows and their clients, listed
    /// on a hidden channel at once; none when no tmux server runs, since tmux's server exits with
    /// its last session.
    /// - Throws: `TmuxError` when tmux fails otherwise; the `SSHError` of the connection, such as
    ///   `channelRefused` from a server that allows one session a connection; or
    ///   `CancellationError`.
    public static func snapshot(on channels: some HiddenChannels) async throws -> TmuxSnapshot {
        let result = try await channels.run(snapshotCommand)
        guard result.exitStatus == 0 else {
            if isNoServer(result) { return .empty }
            throw TmuxError.commandFailed(exitStatus: result.exitStatus, TmuxCheck.detail(of: result))
        }
        return TmuxSnapshot(listOutput: result.output)
    }

    /// Whether tmux failed because no tmux server runs: tmux 3.x says "no server running on
    /// /tmp/tmux-1000/default", or "error connecting to" it when its socket is not there, older
    /// versions that they failed to connect.
    private static func isNoServer(_ result: SSHCommandResult) -> Bool {
        let message = String(decoding: result.errorOutput, as: UTF8.self)
        let noServerMessages = ["no server running", "error connecting to", "failed to connect to server"]
        return result.exitStatus == 1 && noServerMessages.contains { message.contains($0) }
    }

    /// `text` between single quotes, which every shell takes as it is, with each single quote in it
    /// written as `'\''`: the quoting ends, an escaped quote, and the quoting starts again. Each
    /// backslash is written the same way, as `'\\'`: fish reads `\\` and `\'` between single quotes
    /// as escapes, where the other shells keep them. Quotes and backslashes are found by Unicode
    /// scalar, as the shell finds them by byte: a quote that a combining mark follows is one
    /// character of Swift's, but still a quote to the shell.
    static func shellQuoted(_ text: String) -> String {
        var quoted = "'"
        for scalar in text.unicodeScalars {
            switch scalar {
            case "'": quoted += #"'\''"#
            case "\\": quoted += #"'\\'"#
            default: quoted.unicodeScalars.append(scalar)
            }
        }
        return quoted + "'"
    }
}

/// A pane of a window of a session, by tmux's identifiers for them, as commands target it: never by
/// name, which another session, window or pane may have too.
public struct TmuxPaneTarget: Hashable, Sendable {
    /// The session's identifier, such as `$1`.
    public let session: String
    /// The window's identifier, such as `@2`.
    public let window: String
    /// The pane's identifier, such as `%3`.
    public let pane: String

    /// The target, or nil unless each identifier is its marker and digits, as tmux lists them.
    public init?(session: String, window: String, pane: String) {
        func isIdentifier(_ text: String, _ marker: Character) -> Bool {
            text.first == marker && text.count > 1 && text.count <= 19
                && text.dropFirst().allSatisfy { $0.isASCII && $0.isNumber }
        }
        guard isIdentifier(session, "$"), isIdentifier(window, "@"), isIdentifier(pane, "%") else { return nil }
        self.session = session
        self.window = window
        self.pane = pane
    }
}

/// What `Tmux.select(_:on:)` did.
public enum TmuxSelection: Hashable, Sendable {
    /// The pane is its window's active one, and the window its session's current one.
    case selected
    /// The pane, its window or its session is gone, or no longer where it was: nothing was selected.
    case gone
}

/// What `Tmux.check(on:)` found on the server.
public enum TmuxCheck: Hashable, Sendable {
    /// tmux of this version, `Tmux.minimumRelease` or later.
    case available(TmuxVersion)
    /// No tmux: the server's shell did not find the command.
    case missing
    /// tmux of this version, older than `Tmux.minimumRelease`.
    case tooOld(TmuxVersion)
    /// Something else, such as tmux printing no version Shello reads, or the command failing, with
    /// what was said about it, on one line.
    case unknown(String)

    /// The longest detail kept, in characters.
    static let maximumDetailLength = 120

    /// What the result says about itself: the first line it wrote to standard error, or else to
    /// its output, or else its exit status.
    static func detail(of result: SSHCommandResult) -> String {
        for stream in [result.errorOutput, result.output] {
            let line = detail(String(decoding: stream, as: UTF8.self))
            if !line.isEmpty { return line }
        }
        return result.exitStatus.map { "tmux -V exited with status \($0)" } ?? "tmux -V ended without a status"
    }

    /// The first line of `text` that has anything in it, as the terminal can show it: without
    /// control characters and bidirectional overrides, which the server's text could have, and at
    /// most `maximumDetailLength` characters long.
    static func detail(_ text: String) -> String {
        let scalars = text.unicodeScalars.map { scalar -> Unicode.Scalar in
            switch scalar.properties.generalCategory {
            case .lineSeparator, .paragraphSeparator: "\n"
            case .control where scalar != "\n": " "
            case .format where (0x202A...0x202E).contains(scalar.value) || (0x2066...0x2069).contains(scalar.value):
                " "
            default: scalar
            }
        }
        let lines = String(String.UnicodeScalarView(scalars)).split(separator: "\n")
        let line = lines.lazy.map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ") }
            .first { !$0.isEmpty }
        return String((line ?? "").prefix(maximumDetailLength))
    }
}

/// How a connection of a host with auto-attach on, or of a tab attached from the tmux browser, starts
/// (README section 8).
public enum TmuxAttachment: Hashable, Sendable {
    /// The connection attaches the tmux session, or starts it, with tmux of this version: it types
    /// the attachment's command once the startup command is typed.
    case attaching(TmuxAttach, TmuxVersion)
    /// The connection runs a plain shell (GLOSSARY), for this reason, which a note in the terminal
    /// says.
    case plainShell(TmuxFallback)
}

/// How a connection attaches a tmux session: the session, by its name as tmux lists it, and the
/// command the tab types for it, after the startup command.
public struct TmuxAttach: Hashable, Sendable {
    /// The session's name, as tmux lists it.
    public let sessionName: String
    /// What the tab types, without the space before it and the Return after it.
    public let command: String

    /// Attaches the session `name`, or starts it, as auto-attach does: `Tmux.attachCommand(for:)`.
    public init(_ name: TmuxSessionName) {
        sessionName = name.rawValue
        command = Tmux.attachCommand(for: name)
    }

    init(sessionName: String, command: String) {
        self.sessionName = sessionName
        self.command = command
    }
}

/// Why a connection of a host with auto-attach on, or of a tab attached from the tmux browser, runs a
/// plain shell instead of its tmux session.
public enum TmuxFallback: Hashable, Sendable {
    /// The server has no tmux.
    case missing
    /// The server's tmux is older than `Tmux.minimumRelease`.
    case tooOld(TmuxVersion)
    /// Shello could not tell which tmux the server has, for the reason given.
    case unknown(String)
    /// The host's tmux session name is not a `TmuxSessionName`; the name, as the terminal can show
    /// it. The host editor and import refuse such a name, so only a damaged database has one.
    case invalidSessionName(String)
    /// The server's tmux is older than `Tmux.browserMinimumRelease`, which a session chosen in the
    /// tmux browser needs, when its name is not one a host's session could have.
    case tooOldForBrowser(TmuxVersion)
    /// The session chosen in the tmux browser, by its listed name, is gone, and tmux did not start it
    /// anew, for the reason given.
    case sessionNotStarted(String, String)

    /// The note the terminal shows, one sentence: what the tab does instead, and why.
    public var note: String {
        switch self {
        case .missing:
            "tmux isn’t installed on this server, so this tab runs a plain shell."
        case .tooOld(let version):
            "tmux \(version) on this server is older than \(Tmux.minimumRelease), so this tab runs a plain shell."
        case .unknown(let detail):
            "Shello couldn’t tell which tmux this server has, so this tab runs a plain shell: \(detail)"
        case .invalidSessionName(let name):
            "“\(name)” can’t be a tmux session name, so this tab runs a plain shell."
        case .tooOldForBrowser(let version):
            "tmux \(version) on this server is older than \(Tmux.browserMinimumRelease), which attaching this "
                + "session needs, so this tab runs a plain shell."
        case .sessionNotStarted(let name, let detail):
            "The tmux session “\(TmuxCheck.detail(name))” has ended, and Shello couldn’t start it again, so this tab "
                + "runs a plain shell: \(detail)"
        }
    }
}

/// A tmux command that failed.
public enum TmuxError: Error, Hashable, Sendable, CustomStringConvertible {
    /// The command exited with this status, or none, saying what is given.
    case commandFailed(exitStatus: Int?, String)
    /// A name tmux lists that cannot be given back to it (`TmuxName.argument(forListed:)`), or
    /// that tmux would list otherwise once given back.
    case unusableName

    public var description: String {
        switch self {
        case .commandFailed(let status?, let detail): "tmux failed with status \(status): \(detail)"
        case .commandFailed(nil, let detail): "tmux failed: \(detail)"
        case .unusableName: "tmux can’t be given the name back"
        }
    }

    /// What went wrong, as a note can say it after a colon.
    var detail: String {
        switch self {
        case .commandFailed(_, let detail): detail
        case .unusableName: "tmux would change its name."
        }
    }
}

extension SSHError {
    /// Whether the connection is gone, rather than the command failing on it.
    fileprivate var endsTheConnection: Bool {
        switch self {
        case .connectionLost, .closed: true
        default: false
        }
    }

    /// Whether the server refused to open the channel.
    fileprivate var isRefusal: Bool {
        if case .channelRefused = self { true } else { false }
    }
}
