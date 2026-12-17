// What a tmux server runs, as the tmux browser lists it (README section 8, docs/spec/STACK.md section
// 7.6): its sessions, their windows and the clients attached to them, from one tmux command that
// runs `list-sessions`, `list-windows -a` and `list-clients` in explicit formats. The output comes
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

        public init(id: String, index: Int, name: String, isActive: Bool, hasActivity: Bool, hasBell: Bool) {
            self.id = id
            self.index = index
            self.name = name
            self.isActive = isActive
            self.hasActivity = hasActivity
            self.hasBell = hasBell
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

    /// The format of a client's line: `C`, the session it shows, its fields and its name last.
    public static let clientFormat =
        "C\t#{session_id}\t#{client_created}\t#{client_activity}\t#{client_width}\t#{client_height}\t#{client_name}"

    // MARK: - Reading

    /// The snapshot in what `list-sessions -F sessionFormat`, `list-windows -a -F windowFormat` and
    /// `list-clients -F clientFormat` printed, in any order. A line in none of these formats, such
    /// as one the server's shell printed as it started, is left out, and so are a window or a client
    /// of a session that is not listed, and a session, window or client listed twice.
    public init(listOutput output: some Collection<UInt8>) {
        var sessions: [Session] = []
        var sessionIndices: [String: Int] = [:]
        var windows: [(session: String, window: Window)] = []
        var clients: [(session: String, client: Client)] = []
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
            default:
                continue
            }
        }
        var windowIDs: Set<String> = []
        for (session, window) in windows {
            guard let index = sessionIndices[session], windowIDs.insert("\(session) \(window.id)").inserted else {
                continue
            }
            sessions[index].windows.append(window)
        }
        var clientNames: Set<String> = []
        for (session, client) in clients {
            guard let index = sessionIndices[session], clientNames.insert(client.name).inserted else { continue }
            sessions[index].clients.append(client)
        }
        for index in sessions.indices {
            sessions[index].windows.sort { $0.index < $1.index }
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

/// The fields of a line that tmux printed in one of Shello's formats.
enum TmuxFields {
    /// The fields of `line`, separated by tabs: at most `count`, the last one with the rest of the
    /// line, tabs and all.
    static func split(_ line: ArraySlice<UInt8>, into count: Int) -> [ArraySlice<UInt8>] {
        line.split(separator: UInt8(ascii: "\t"), maxSplits: count - 1, omittingEmptySubsequences: false)
    }

    /// An identifier, such as `$3` for a session or `@2` for a window: `marker`, then a number.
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
