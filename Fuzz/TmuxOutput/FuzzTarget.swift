// libFuzzer target for Shello's tmux output parsers: Packages/ShelloKit/Sources/ShelloTmux/
// TmuxVersion.swift, TmuxSession.swift, TmuxSnapshot.swift and TmuxName.swift, compiled into one
// module with this file (Fuzz/README.md).
//
// Each input is read as what `tmux -V` printed, as what `tmux list-sessions -F` printed in Shello's
// format, as what the tmux browser's lists printed (`TmuxSnapshot`), as what `new-session -P`
// printed, as the pane that the tmux actions' `new-window -P`, `split-window -P` and
// `display-message -p` printed, and as a name tmux lists. Nothing may trap, and what the parsers
// accept must follow their rules: a version whose name is printable ASCII, at most 32 bytes, and
// reads back as the same version; sessions, windows, panes and clients with identifiers, names and
// numbers that are not negative, each once, no more of them than lines, windows and panes in order,
// and a window with a layout exactly when it has panes; a printed pane with its three identifiers;
// and a name that Shello gives back to tmux without control characters, each `#` doubled and a `;`
// at its end after a backslash, so that it reads back as the name.

@_cdecl("LLVMFuzzerTestOneInput")
public func fuzzTestOneInput(_ data: UnsafeRawPointer?, _ count: Int) -> CInt {
    let bytes: [UInt8] = data.map { Array(UnsafeRawBufferPointer(start: $0, count: count)) } ?? []

    if let version = TmuxVersion(versionOutput: bytes) {
        precondition(
            !version.name.isEmpty && version.name.utf8.count <= TmuxVersion.maximumNameLength,
            "A version name that is empty or too long")
        precondition(
            version.name.unicodeScalars.allSatisfy { $0.value > 0x20 && $0.value < 0x7F },
            "A version name that is not printable ASCII")
        if let release = version.release {
            precondition(release.major >= 0 && release.minor >= 0, "A negative release")
        }
        precondition(TmuxVersion(name: version.name) == version, "A version that does not read back")
    }

    let sessions = TmuxSession.sessions(inListOutput: bytes)
    precondition(
        sessions.count <= bytes.count(where: { $0 == UInt8(ascii: "\n") }) + 1, "More sessions than lines")
    for session in sessions {
        precondition(session.id.first == "$" && session.id.count > 1, "A session without an identifier")
        precondition(!session.name.isEmpty, "A session without a name")
        precondition(
            session.created >= 0 && session.attachedClients >= 0 && session.windows >= 0, "A negative number")
    }

    checkSnapshot(TmuxSnapshot(listOutput: bytes), lines: bytes.count(where: { $0 == UInt8(ascii: "\n") }) + 1)

    if let started = TmuxSnapshot.startedSession(in: bytes) {
        precondition(started.id.first == "$" && started.id.count > 1, "A started session without an identifier")
        precondition(!started.name.isEmpty, "A started session without a name")
    }

    if let printed = TmuxSnapshot.printedPane(in: bytes) {
        precondition(
            printed.session.first == "$" && printed.session.count > 1 && printed.window.first == "@"
                && printed.window.count > 1 && printed.pane.first == "%" && printed.pane.count > 1,
            "A printed pane without its identifiers")
        precondition(!printed.windowName.contains("\n"), "A printed pane's window name over two lines")
    }

    checkName(String(decoding: bytes, as: UTF8.self))
    return 0
}

private func checkSnapshot(_ snapshot: TmuxSnapshot, lines: Int) {
    let windows = snapshot.sessions.flatMap(\.windows)
    let clients = snapshot.sessions.flatMap(\.clients)
    let panes = windows.flatMap(\.panes)
    precondition(
        snapshot.sessions.count + windows.count + panes.count + clients.count <= lines, "More entries than lines")
    precondition(Set(snapshot.sessions.map(\.id)).count == snapshot.sessions.count, "A session listed twice")
    precondition(Set(clients.map(\.name)).count == clients.count, "A client listed twice")
    for session in snapshot.sessions {
        precondition(session.id.first == "$" && session.id.count > 1, "A session without an identifier")
        precondition(!session.name.isEmpty, "A session without a name")
        precondition(
            session.created >= 0 && session.lastActivity >= 0 && session.attachedClients >= 0, "A negative number")
        precondition(Set(session.windows.map(\.id)).count == session.windows.count, "A window listed twice")
        precondition(
            zip(session.windows, session.windows.dropFirst()).allSatisfy { $0.index <= $1.index },
            "Windows out of order")
        for window in session.windows {
            precondition(window.id.first == "@" && window.id.count > 1, "A window without an identifier")
            precondition(window.index >= 0, "A negative window index")
            checkPanes(of: window)
        }
        for client in session.clients {
            precondition(!client.name.isEmpty, "A client without a name")
            precondition(
                client.created >= 0 && client.lastActivity >= 0 && client.columns >= 0 && client.rows >= 0,
                "A negative number")
        }
        checkName(session.name)
    }
}

private func checkPanes(of window: TmuxSnapshot.Window) {
    precondition(Set(window.panes.map(\.id)).count == window.panes.count, "A pane listed twice")
    precondition(
        zip(window.panes, window.panes.dropFirst()).allSatisfy { $0.index <= $1.index }, "Panes out of order")
    precondition(window.panes.isEmpty == (window.layout == nil), "A layout without panes, or panes without one")
    precondition(window.shownPanes.count <= window.panes.count, "More panes shown than listed")
    if let layout = window.layout {
        precondition(layout.columns >= 0 && layout.rows >= 0, "A negative window size")
    }
    for pane in window.panes {
        precondition(pane.id.first == "%" && pane.id.count > 1, "A pane without an identifier")
        precondition(
            pane.index >= 0 && pane.left >= 0 && pane.top >= 0 && pane.columns >= 0 && pane.rows >= 0,
            "A negative number")
    }
}

private func checkName(_ listed: String) {
    guard let argument = TmuxName.argument(forListed: listed) else { return }
    precondition(!argument.unicodeScalars.contains(where: TmuxName.isControl), "A control character given to tmux")
    guard let bytes = TmuxName.unescaped(listed) else { preconditionFailure("An argument for no name") }
    var scalars = Array(argument.unicodeScalars)[...]
    if scalars.last == ";" {
        // tmux ends a command at an argument that ends in `;`, unless a backslash comes before it.
        precondition(scalars.dropLast().last == "\\", "A ; at the end that tmux would read as the end of a command")
        scalars.remove(at: scalars.index(before: scalars.index(before: scalars.endIndex)))
    }
    var name: [Unicode.Scalar] = []
    while let scalar = scalars.popFirst() {
        if scalar == "#" {
            precondition(scalars.popFirst() == "#", "A # that tmux would read as a format")
        }
        name.append(scalar)
    }
    precondition(name == Array(String(decoding: bytes, as: UTF8.self).unicodeScalars), "A name that does not read back")
}
