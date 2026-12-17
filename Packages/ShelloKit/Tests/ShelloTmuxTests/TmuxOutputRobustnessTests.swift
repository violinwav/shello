import Testing

@testable import ShelloTmux

/// The tmux parsers read what a server Shello does not control printed, so whatever they are given,
/// they never trap, and what they accept follows their rules. Fuzz/TmuxOutput checks the same with
/// libFuzzer on Linux; this is its short, seeded stand-in, which runs with every `xcodebuild test`.
struct TmuxOutputRobustnessTests {
    /// What tmux printed, which the random edits start from, so that they reach deep into the parsers.
    static let seeds = [
        "tmux 3.4\n", "tmux 3.7c\n", "tmux next-3.6\n", "tmux master\n", "tmux 3.2-rc3\r\n",
        "Welcome\ntmux 1.8\n", TmuxSessionTests.tmux32a, TmuxSessionTests.tmux34, TmuxSessionTests.tmux37c,
        "$12\t1792738700\t2\t4\twork\r\n", TmuxSnapshotTests.tmux34, TmuxSnapshotTests.tmux37c,
        TmuxSnapshotTests.tmux38, TmuxPaneMapTests.tmux34, TmuxPaneMapTests.tmux38,
        TmuxSnapshotTests.tmux37c + TmuxPaneMapTests.panes("nvim"), "S\t$7\tit's #(id)\n",
        #"a\\b \033 \\$HOME #(x) z\303\274rich"#,
        #"it's "q"; $(id) #{session_id} a\\b z\303\274rich"#, "main", "N\t$1\t@2\t%3\tw #{x} $(id);\n", "w x;",
    ].map { Array($0.utf8) }

    @Test func randomBytesNeverTrap() {
        var random = SeededRandom(seed: 0x544D_5558)
        for _ in 0..<20_000 {
            let count = Int.random(in: 0...96, using: &random)
            let alphabet: [UInt8] =
                Array("tmux $@%0123456789.-abcSWCPN#;\\\t\n\r".utf8) + [0x00, 0x1B, 0xC3, 0xBC, 0xCC, 0x81, 0xFF]
            // Bytes from all over, or from the characters the parsers look for.
            let bytes =
                Bool.random(using: &random)
                ? (0..<count).map { _ in UInt8.random(in: 0...255, using: &random) }
                : (0..<count).map { _ in alphabet.randomElement(using: &random)! }
            Self.check(bytes)
        }
    }

    @Test func editedOutputNeverTraps() {
        var random = SeededRandom(seed: 2026)
        var versions = 0
        var sessions = 0
        var snapshotSessions = 0
        var windows = 0
        var panes = 0
        var arguments = 0
        for _ in 0..<20_000 {
            var bytes = Self.seeds.randomElement(using: &random)!
            for _ in 0..<Int.random(in: 1...4, using: &random) where !bytes.isEmpty {
                let index = Int.random(in: bytes.indices, using: &random)
                switch Int.random(in: 0..<4, using: &random) {
                case 0: bytes[index] = UInt8.random(in: 0...255, using: &random)
                case 1: bytes.remove(at: index)
                case 2: bytes.insert(Array("\t\n$@%.-9 \\#".utf8).randomElement(using: &random)!, at: index)
                default: bytes.insert(contentsOf: bytes[index..<min(bytes.count, index + 8)], at: index)
                }
            }
            let (version, listed) = Self.check(bytes)
            if version != nil { versions += 1 }
            sessions += listed
            let snapshot = Self.checkSnapshot(bytes)
            snapshotSessions += snapshot.sessions.count
            windows += snapshot.sessions.reduce(0) { $0 + $1.windows.count }
            panes += snapshot.sessions.flatMap(\.windows).reduce(0) { $0 + $1.panes.count }
            if TmuxName.argument(forListed: String(decoding: bytes, as: UTF8.self)) != nil { arguments += 1 }
        }
        // Some edits leave the output readable, and those must read.
        #expect(versions > 100)
        #expect(sessions > 100)
        #expect(snapshotSessions > 100)
        #expect(windows > 100)
        #expect(panes > 100)
        #expect(arguments > 100)
    }

    /// Reads `bytes` with both parsers, and checks that what they accept follows their rules.
    @discardableResult
    private static func check(_ bytes: [UInt8]) -> (TmuxVersion?, Int) {
        let version = TmuxVersion(versionOutput: bytes)
        if let version {
            #expect(!version.name.isEmpty && version.name.utf8.count <= TmuxVersion.maximumNameLength)
            #expect(version.name.unicodeScalars.allSatisfy { $0.isASCII && $0.properties.generalCategory != .control })
            if let release = version.release {
                #expect(release.major >= 0 && release.minor >= 0)
            }
        }
        let sessions = TmuxSession.sessions(inListOutput: bytes)
        for session in sessions {
            #expect(session.id.hasPrefix("$") && session.id.count > 1)
            #expect(!session.name.isEmpty && !session.name.contains("\n"))
            #expect(session.created >= 0 && session.attachedClients >= 0 && session.windows >= 0)
        }
        #expect(sessions.count <= bytes.count(where: { $0 == UInt8(ascii: "\n") }) + 1)
        checkSnapshot(bytes)
        if let started = TmuxSnapshot.startedSession(in: bytes) {
            #expect(started.id.hasPrefix("$") && started.id.count > 1 && !started.name.isEmpty)
        }
        if let printed = TmuxSnapshot.printedPane(in: bytes) {
            #expect(printed.session.hasPrefix("$") && printed.session.count > 1)
            #expect(printed.window.hasPrefix("@") && printed.window.count > 1)
            #expect(printed.pane.hasPrefix("%") && printed.pane.count > 1)
            #expect(!printed.windowName.contains("\n"))
        }
        checkName(String(decoding: bytes, as: UTF8.self))
        return (version, sessions.count)
    }

    /// Reads `bytes` as the tmux browser's lists, and checks that what it accepts follows their
    /// rules: each session, window, pane and client once, from a line of its own, with identifiers,
    /// names and numbers that are not negative, windows and panes in order; and names that go back to
    /// tmux safely.
    @discardableResult
    private static func checkSnapshot(_ bytes: [UInt8]) -> TmuxSnapshot {
        let snapshot = TmuxSnapshot(listOutput: bytes)
        let windows = snapshot.sessions.flatMap(\.windows)
        let clients = snapshot.sessions.flatMap(\.clients)
        let panes = windows.flatMap(\.panes)
        let lines = bytes.count(where: { $0 == UInt8(ascii: "\n") }) + 1
        #expect(snapshot.sessions.count + windows.count + panes.count + clients.count <= lines)
        #expect(Set(snapshot.sessions.map(\.id)).count == snapshot.sessions.count)
        #expect(Set(clients.map(\.name)).count == clients.count)
        for session in snapshot.sessions {
            #expect(session.id.hasPrefix("$") && session.id.count > 1 && !session.name.isEmpty)
            #expect(session.created >= 0 && session.lastActivity >= 0 && session.attachedClients >= 0)
            #expect(Set(session.windows.map(\.id)).count == session.windows.count)
            #expect(zip(session.windows, session.windows.dropFirst()).allSatisfy { $0.index <= $1.index })
            for window in session.windows {
                #expect(window.id.hasPrefix("@") && window.id.count > 1 && window.index >= 0)
                #expect(Set(window.panes.map(\.id)).count == window.panes.count)
                #expect(zip(window.panes, window.panes.dropFirst()).allSatisfy { $0.index <= $1.index })
                #expect(window.panes.isEmpty == (window.layout == nil))
                #expect(window.shownPanes.count <= window.panes.count)
                if let layout = window.layout { #expect(layout.columns >= 0 && layout.rows >= 0) }
                for pane in window.panes {
                    #expect(pane.id.hasPrefix("%") && pane.id.count > 1 && pane.index >= 0)
                    #expect(pane.left >= 0 && pane.top >= 0 && pane.columns >= 0 && pane.rows >= 0)
                }
            }
            for client in session.clients {
                #expect(!client.name.isEmpty && client.columns >= 0 && client.rows >= 0)
            }
            checkName(session.name)
        }
        return snapshot
    }

    /// A name that goes back to tmux has no control character, each `#` in it doubled, and a `;` at
    /// its end after a backslash, which tmux drops: it reads back as the name, as tmux reads it.
    private static func checkName(_ listed: String) {
        guard let argument = TmuxName.argument(forListed: listed) else { return }
        #expect(!argument.unicodeScalars.contains(where: TmuxName.isControl))
        var scalars = Array(argument.unicodeScalars)[...]
        if scalars.last == ";" {
            // tmux ends a command at an argument that ends in `;`, unless a backslash comes before it.
            #expect(scalars.dropLast().last == "\\")
            scalars.remove(at: scalars.index(before: scalars.index(before: scalars.endIndex)))
        }
        var name: [Unicode.Scalar] = []
        while let scalar = scalars.popFirst() {
            if scalar == "#" { #expect(scalars.popFirst() == "#") }
            name.append(scalar)
        }
        let unescaped = TmuxName.unescaped(listed).map { String(decoding: $0, as: UTF8.self) } ?? ""
        #expect(name == Array(unescaped.unicodeScalars))
    }
}

/// A random number generator that repeats its numbers for the same seed (SplitMix64).
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
