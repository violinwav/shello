// What a tmux server runs, as the tmux browser lists it (README section 8, docs/spec/STACK.md section
// 7.6): its sessions, their windows with their panes, and the clients attached to them, from one
// tmux command that runs `list-sessions`, `list-windows -a`, `list-panes -a` and `list-clients` in
// explicit formats. The output comes
// from a server that Shello does not control, so the parser reads any bytes without trapping, in
// time proportional to them. Fuzz/TmuxOutput fuzzes it.
//
// This file uses the standard library only, so that the fuzz target builds it with the swift.org
// toolchain on Linux as it is (Fuzz/README.md).

/// What a tmux server runs at one moment, as the tmux browser (GLOSSARY) shows it: its sessions, in
/// tmux's order, each with its windows and the clients attached to it.
public struct TmuxSnapshot: Hashable, Sendable {
    /// The sessions, as `list-sessions` orders them: by name.
    public var sessions: [Session]

    public init(sessions: [Session]) {
        self.sessions = sessions
    }

    /// No tmux server runs, so no session either: tmux's server exits with its last session.
    public static let empty = TmuxSnapshot(sessions: [])

    /// A tmux session.
    public struct Session: Hashable, Sendable, Identifiable {
        /// tmux's identifier for the session, such as `$3`, which it keeps while the session runs and
        /// never gives another session of the same server: commands target the session by it, never
        /// by its name.
        public let id: String
        /// The name as tmux lists it. From 3.2 on, tmux keeps a session's name with characters it
        /// would not print escaped, as `vis(3)` writes them: a backslash as `\\`, a tab as `\t`, other
        /// control characters in octal, so the name has no tab or line break.
        public let name: String
        /// When the session started, in seconds since 1970-01-01T00:00:00Z.
        public let created: Int
        /// When anything last happened in the session, such as output in one of its panes or a key
        /// typed, in seconds since 1970-01-01T00:00:00Z.
        public let lastActivity: Int
        /// How many clients are attached to the session, in this device's tabs or elsewhere.
        public let attachedClients: Int
        /// The session's windows, by index.
        public var windows: [Window]
        /// The clients attached to the session, as `list-clients` lists them.
        public var clients: [Client]

        public init(
            id: String, name: String, created: Int, lastActivity: Int, attachedClients: Int, windows: [Window] = [],
            clients: [Client] = []
        ) {
            self.id = id
            self.name = name
            self.created = created
            self.lastActivity = lastActivity
            self.attachedClients = attachedClients
            self.windows = windows
            self.clients = clients
        }

        /// Whether a client is attached to the session.
        public var isAttached: Bool { attachedClients > 0 }
    }

    /// A window of a session.
    public struct Window: Hashable, Sendable, Identifiable {
        /// tmux's identifier for the window, such as `@2`, which it keeps while the window exists.
        public let id: String
        /// The window's index in its session, which its tab in tmux's status line shows.
        public let index: Int
        /// The name as tmux lists it, escaped as a session's is; it may be empty.
        public let name: String
        /// Whether the window is its session's current one.
        public let isActive: Bool
        /// Whether tmux flagged activity in the window, which it does where `monitor-activity` is on.
        public let hasActivity: Bool
        /// Whether a program in the window rang the bell since the window was last current.
        public let hasBell: Bool
        /// The window's size and whether it is zoomed, as its panes' lines give them; nil when no
        /// pane of the window was listed.
        public var layout: Layout?
        /// The window's panes, by index: tmux's order, which its `display-panes` numbers show.
        public var panes: [Pane]

        public init(
            id: String, index: Int, name: String, isActive: Bool, hasActivity: Bool, hasBell: Bool,
            layout: Layout? = nil, panes: [Pane] = []
        ) {
            self.id = id
            self.index = index
            self.name = name
            self.isActive = isActive
            self.hasActivity = hasActivity
            self.hasBell = hasBell
            self.layout = layout
            self.panes = panes
        }

        /// The panes the window shows, as the pane map (GLOSSARY) draws them: all of them, or only
        /// the active one when the window is zoomed. tmux gives a zoomed window's active pane the
        /// whole window, and leaves the others where they were before the zoom, under it.
        public var shownPanes: [Pane] {
            guard layout?.isZoomed == true, let active = panes.first(where: \.isActive) else { return panes }
            return [active]
        }
    }

    /// A window's size, in columns and rows, and whether one pane fills it (`resize-pane -Z`).
    public struct Layout: Hashable, Sendable {
        public let columns: Int
        public let rows: Int
        public let isZoomed: Bool

        public init(columns: Int, rows: Int, isZoomed: Bool) {
            self.columns = columns
            self.rows = rows
            self.isZoomed = isZoomed
        }
    }

    /// A pane of a window: where it is in the window, in columns and rows from its top left corner,
    /// and what runs in it.
    public struct Pane: Hashable, Sendable, Identifiable {
        /// tmux's identifier for the pane, such as `%5`, which it keeps while the pane exists, even
        /// when the pane moves to another window.
        public let id: String
        /// The pane's index in its window.
        public let index: Int
        /// The pane's left column and top row in the window, from 0.
        public let left: Int
        public let top: Int
        /// The pane's size, in columns and rows, without the borders between panes.
        public let columns: Int
        public let rows: Int
        /// Whether the pane is its window's active one, where keys typed in the window go.
        public let isActive: Bool
        /// The name of the program in the foreground of the pane, such as `zsh` or `nvim`, as the
        /// server's process table gives it: any program can choose it, so it is data. It may be empty.
        public let command: String

        public init(
            id: String, index: Int, left: Int, top: Int, columns: Int, rows: Int, isActive: Bool, command: String
        ) {
            self.id = id
            self.index = index
            self.left = left
            self.top = top
            self.columns = columns
            self.rows = rows
            self.isActive = isActive
            self.command = command
        }
    }

    /// A client attached to a session: a terminal that shows it, such as a tab of Shello or a
    /// terminal on a computer.
    public struct Client: Hashable, Sendable, Identifiable {
        /// tmux's name for the client, which `detach-client -t` targets: its terminal's device, such
        /// as `/dev/pts/3`, or `client-` and its process for a client without one.
        public let name: String
        /// When the client attached, in seconds since 1970-01-01T00:00:00Z.
        public let created: Int
        /// When the client last had a key typed or was resized, in seconds since 1970-01-01T00:00:00Z.
        public let lastActivity: Int
        /// The client's terminal's size, in columns and rows.
        public let columns: Int
        public let rows: Int

        public init(name: String, created: Int, lastActivity: Int, columns: Int, rows: Int) {
            self.name = name
            self.created = created
            self.lastActivity = lastActivity
            self.columns = columns
            self.rows = rows
        }

        public var id: String { name }
    }

    // MARK: - The formats

    /// The format of a session's line: `S`, then its fields, then its name, each after a tab. A tab
    /// cannot be in a name: tmux before 3.7 lists one as `\t`, and 3.7 refuses such a name. With `-u`,
    /// tmux passes the format's tab on as it is, whatever the server's locale (STACK section 7.6). The
    /// name comes last, so that a line would still read if a version ever let a tab into one.
    public static let sessionFormat =
        "S\t#{session_id}\t#{session_created}\t#{session_activity}\t#{session_attached}\t#{session_name}"

    /// The format of a window's line, which `list-windows -a` prints for every window of every
    /// session: `W`, its session, its fields and its name last.
    public static let windowFormat =
        "W\t#{session_id}\t#{window_id}\t#{window_index}\t#{window_active}\t#{window_activity_flag}"
        + "\t#{window_bell_flag}\t#{window_name}"

    /// The format of a pane's line, which `list-panes -a` prints for every pane of every window of every
    /// session: `P`, its session and window, the window's size and zoom flag, the pane's fields, and
    /// the pane's current command last. A window's size and zoom repeat on each of its panes' lines,
    /// so that the window's own line keeps the format the browser had before the pane map. A window
    /// linked to several sessions has its panes listed once for each.
    public static let paneFormat =
        "P\t#{session_id}\t#{window_id}\t#{window_width}\t#{window_height}\t#{window_zoomed_flag}"
        + "\t#{pane_id}\t#{pane_index}\t#{pane_left}\t#{pane_top}\t#{pane_width}\t#{pane_height}\t#{pane_active}"
        + "\t#{pane_current_command}"

    /// The format of a client's line: `C`, the session it shows, its fields and its name last.
    public static let clientFormat =
        "C\t#{session_id}\t#{client_created}\t#{client_activity}\t#{client_width}\t#{client_height}\t#{client_name}"

    // MARK: - Reading

    /// The snapshot in what `list-sessions -F sessionFormat`, `list-windows -a -F windowFormat`,
    /// `list-panes -a -F paneFormat` and `list-clients -F clientFormat` printed, in any order. A line
    /// in none of these formats, such as one the server's shell printed as it started, is left out,
    /// and so are a window or a client of a session that is not listed, a pane of a window that is
    /// not, and a session, window, pane or client listed twice. A window takes its layout from the
    /// first of its panes' lines.
    public init(listOutput output: some Collection<UInt8>) {
        var sessions: [Session] = []
        var sessionIndices: [String: Int] = [:]
        var windows: [(session: String, window: Window)] = []
        var clients: [(session: String, client: Client)] = []
        var panes: [PaneLine] = []
        for rawLine in Array(output).split(separator: UInt8(ascii: "\n")) {
            // A line printed with \r\n, as a pseudo-terminal would.
            let line = rawLine.last == UInt8(ascii: "\r") ? rawLine.dropLast() : rawLine
            guard line.count >= 2, line[line.startIndex + 1] == UInt8(ascii: "\t") else { continue }
            let fields = line.dropFirst(2)
            switch line.first {
            case UInt8(ascii: "S"):
                if let session = Self.session(in: fields), sessionIndices[session.id] == nil {
                    sessionIndices[session.id] = sessions.count
                    sessions.append(session)
                }
            case UInt8(ascii: "W"):
                if let window = Self.window(in: fields) { windows.append(window) }
            case UInt8(ascii: "C"):
                if let client = Self.client(in: fields) { clients.append(client) }
            case UInt8(ascii: "P"):
                if let pane = Self.pane(in: fields) { panes.append(pane) }
            default:
                continue
            }
        }
        // Where each listed window is, by its session and identifier.
        var windowPositions: [String: (session: Int, window: Int)] = [:]
        for (session, window) in windows {
            let key = "\(session) \(window.id)"
            guard let index = sessionIndices[session], windowPositions[key] == nil else { continue }
            windowPositions[key] = (index, sessions[index].windows.count)
            sessions[index].windows.append(window)
        }
        var paneIDs: Set<String> = []
        for line in panes {
            guard let (index, windowIndex) = windowPositions["\(line.session) \(line.window)"],
                paneIDs.insert("\(line.session) \(line.window) \(line.pane.id)").inserted
            else { continue }
            if sessions[index].windows[windowIndex].layout == nil {
                sessions[index].windows[windowIndex].layout = line.layout
            }
            sessions[index].windows[windowIndex].panes.append(line.pane)
        }
        var clientNames: Set<String> = []
        for (session, client) in clients {
            guard let index = sessionIndices[session], clientNames.insert(client.name).inserted else { continue }
            sessions[index].clients.append(client)
        }
        for index in sessions.indices {
            sessions[index].windows.sort { $0.index < $1.index }
            for windowIndex in sessions[index].windows.indices {
                sessions[index].windows[windowIndex].panes.sort { $0.index < $1.index }
            }
        }
        self.sessions = sessions
    }

    /// A session's fields, after its tag, or nil if they are not a session's.
    private static func session(in line: ArraySlice<UInt8>) -> Session? {
        let fields = TmuxFields.split(line, into: 5)
        guard fields.count == 5, let id = TmuxFields.identifier(fields[0], marker: "$"),
            let created = TmuxFields.number(in: fields[1]), let lastActivity = TmuxFields.number(in: fields[2]),
            let attachedClients = TmuxFields.number(in: fields[3]), !fields[4].isEmpty
        else { return nil }
        return Session(
            id: id, name: String(decoding: fields[4], as: UTF8.self), created: created, lastActivity: lastActivity,
            attachedClients: attachedClients)
    }

    /// A window's session and fields, after its tag, or nil if they are not a window's.
    private static func window(in line: ArraySlice<UInt8>) -> (session: String, window: Window)? {
        let fields = TmuxFields.split(line, into: 7)
        guard fields.count == 7, let session = TmuxFields.identifier(fields[0], marker: "$"),
            let id = TmuxFields.identifier(fields[1], marker: "@"), let index = TmuxFields.number(in: fields[2]),
            let isActive = TmuxFields.flag(fields[3]), let hasActivity = TmuxFields.flag(fields[4]),
            let hasBell = TmuxFields.flag(fields[5])
        else { return nil }
        let window = Window(
            id: id, index: index, name: String(decoding: fields[6], as: UTF8.self), isActive: isActive,
            hasActivity: hasActivity, hasBell: hasBell)
        return (session, window)
    }

    /// A pane's line: its session and window, the window's layout, and the pane.
    private struct PaneLine {
        let session: String
        let window: String
        let layout: Layout
        let pane: Pane
    }

    /// A pane's session, window and fields, after its tag, or nil if they are not a pane's.
    private static func pane(in line: ArraySlice<UInt8>) -> PaneLine? {
        let fields = TmuxFields.split(line, into: 13)
        guard fields.count == 13, let session = TmuxFields.identifier(fields[0], marker: "$"),
            let window = TmuxFields.identifier(fields[1], marker: "@"), let columns = TmuxFields.number(in: fields[2]),
            let rows = TmuxFields.number(in: fields[3]), let isZoomed = TmuxFields.flag(fields[4]),
            let id = TmuxFields.identifier(fields[5], marker: "%"), let index = TmuxFields.number(in: fields[6]),
            let left = TmuxFields.number(in: fields[7]), let top = TmuxFields.number(in: fields[8]),
            let paneColumns = TmuxFields.number(in: fields[9]), let paneRows = TmuxFields.number(in: fields[10]),
            let isActive = TmuxFields.flag(fields[11])
        else { return nil }
        let pane = Pane(
            id: id, index: index, left: left, top: top, columns: paneColumns, rows: paneRows, isActive: isActive,
            command: String(decoding: fields[12], as: UTF8.self))
        return PaneLine(
            session: session, window: window, layout: Layout(columns: columns, rows: rows, isZoomed: isZoomed),
            pane: pane)
    }

    /// A client's session and fields, after its tag, or nil if they are not a client's.
    private static func client(in line: ArraySlice<UInt8>) -> (session: String, client: Client)? {
        let fields = TmuxFields.split(line, into: 6)
        guard fields.count == 6, let session = TmuxFields.identifier(fields[0], marker: "$"),
            let created = TmuxFields.number(in: fields[1]), let lastActivity = TmuxFields.number(in: fields[2]),
            let columns = TmuxFields.number(in: fields[3]), let rows = TmuxFields.number(in: fields[4]),
            !fields[5].isEmpty
        else { return nil }
        let client = Client(
            name: String(decoding: fields[5], as: UTF8.self), created: created, lastActivity: lastActivity,
            columns: columns, rows: rows)
        return (session, client)
    }
}

extension TmuxSnapshot {
    /// What `new-session -P -F` prints for the session it started: `S`, its identifier and its name,
    /// after tabs.
    public static let startedFormat = "S\t#{session_id}\t#{session_name}"

    /// The identifier and the name of the session in what `new-session -P -F startedFormat`
    /// printed, or nil if it printed none. A line in no such format, such as one the server's shell
    /// printed as it started, is left out.
    static func startedSession(in output: some Collection<UInt8>) -> (id: String, name: String)? {
        for rawLine in Array(output).split(separator: UInt8(ascii: "\n")) {
            let line = rawLine.last == UInt8(ascii: "\r") ? rawLine.dropLast() : rawLine
            let fields = TmuxFields.split(line, into: 3)
            guard fields.count == 3, Array(fields[0]) == [UInt8(ascii: "S")],
                let id = TmuxFields.identifier(fields[1], marker: "$"), !fields[2].isEmpty
            else { continue }
            return (id, String(decoding: fields[2], as: UTF8.self))
        }
        return nil
    }
}

extension TmuxSnapshot {
    /// What `new-window -P -F`, `split-window -P -F` and `display-message -p` print for a pane, as
    /// the tmux actions read it: `N`, the identifiers of its session, window and pane, and its
    /// window's name, as tmux lists it, last, after tabs.
    public static let paneCreatedFormat = "N\t#{session_id}\t#{window_id}\t#{pane_id}\t#{window_name}"

    /// A pane, by the identifiers of its session, window and pane, and its window's name as tmux
    /// lists it, as `paneCreatedFormat` prints them: a window or pane a tmux action made, or the
    /// window it renamed.
    public struct PrintedPane: Hashable, Sendable {
        /// The session's identifier, such as `$1`.
        public let session: String
        /// The window's identifier, such as `@2`.
        public let window: String
        /// The pane's identifier, such as `%3`.
        public let pane: String
        /// The window's name as tmux lists it, escaped as `list-windows` lists it; it may be empty.
        public let windowName: String

        public init(session: String, window: String, pane: String, windowName: String) {
            self.session = session
            self.window = window
            self.pane = pane
            self.windowName = windowName
        }
    }

    /// The pane in what tmux printed in `paneCreatedFormat`, or nil if it printed none. A line in
    /// no such format, such as one the server's shell printed as it started, is left out; the first
    /// pane found counts.
    public static func printedPane(in output: some Collection<UInt8>) -> PrintedPane? {
        for rawLine in Array(output).split(separator: UInt8(ascii: "\n")) {
            let line = rawLine.last == UInt8(ascii: "\r") ? rawLine.dropLast() : rawLine
            let fields = TmuxFields.split(line, into: 5)
            guard fields.count == 5, Array(fields[0]) == [UInt8(ascii: "N")],
                let session = TmuxFields.identifier(fields[1], marker: "$"),
                let window = TmuxFields.identifier(fields[2], marker: "@"),
                let pane = TmuxFields.identifier(fields[3], marker: "%")
            else { continue }
            return PrintedPane(
                session: session, window: window, pane: pane, windowName: String(decoding: fields[4], as: UTF8.self))
        }
        return nil
    }
}

/// The fields of a line that tmux printed in one of Shello's formats.
enum TmuxFields {
    /// The fields of `line`, separated by tabs: at most `count`, the last one with the rest of the
    /// line, tabs and all.
    static func split(_ line: ArraySlice<UInt8>, into count: Int) -> [ArraySlice<UInt8>] {
        line.split(separator: UInt8(ascii: "\t"), maxSplits: count - 1, omittingEmptySubsequences: false)
    }

    /// An identifier, such as `$3` for a session, `@2` for a window or `%5` for a pane: `marker`, then
    /// a number.
    static func identifier(_ field: ArraySlice<UInt8>, marker: Unicode.Scalar) -> String? {
        guard field.first == UInt8(ascii: marker), let number = number(in: field.dropFirst()) else { return nil }
        return "\(marker)\(number)"
    }

    /// A flag, which tmux prints as `1` when it is set and `0` when not.
    static func flag(_ field: ArraySlice<UInt8>) -> Bool? {
        switch Array(field) {
        case [UInt8(ascii: "1")]: true
        case [UInt8(ascii: "0")]: false
        default: nil
        }
    }

    /// The number `digits` writes in decimal: 1 to 18 ASCII digits, which an `Int` always holds.
    static func number(in digits: ArraySlice<UInt8>) -> Int? {
        guard (1...18).contains(digits.count) else { return nil }
        var number = 0
        for digit in digits {
            guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(digit) else { return nil }
            number = number * 10 + Int(digit - UInt8(ascii: "0"))
        }
        return number
    }
}
