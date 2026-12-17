import Foundation
import ShelloModel
import ShelloSSH
import ShelloSecurity
import ShelloStorage
import Synchronization
import Testing

@testable import ShelloCore

/// The network and the servers behind tabs, as a test makes them behave: each try to connect
/// succeeds or fails as queued, and each connection it makes can then be lost, its shell end, its
/// keepalive go unanswered, or its path change. A try goes through each hop of its route, and asks
/// what it asks at the hop the outcome names, the tab's host by default.
final class FakeServer: TabConnector {
    /// How a try to connect ends.
    enum Outcome: Sendable {
        case connects
        case fails(SSHError)
        /// Asks each question at its hop, in their order, as `HostConnector` does: a hop's host key
        /// before its sign-in. Connects if the user trusts every key and answers every question.
        case asks([Question])
        /// Fails with `error` at the hop `hop`, as `HostConnector` does: one at a jump host names it.
        case failsAt(hop: Int, any Error)
        /// Waits until the try is cancelled.
        case hangs

        /// Asks to trust `key` at the hop `hop`, the route's last if nil, then connects if the user
        /// trusts it.
        static func asksToTrust(_ key: HostKey, hop: Int? = nil) -> Outcome {
            .asks([.trust(key, hop: hop)])
        }

        /// Asks the question at the hop `hop`, the route's last if nil, then connects with the
        /// answers.
        static func asksToSignIn(_ challenge: KeyboardInteractiveChallenge, hop: Int? = nil) -> Outcome {
            .asks([.signIn(challenge, hop: hop)])
        }
    }

    /// What a try asks the user, at the hop `hop`, the route's last if nil.
    enum Question: Sendable {
        /// To trust the hop's host key.
        case trust(HostKey, hop: Int? = nil)
        /// The hop's keyboard-interactive questions.
        case signIn(KeyboardInteractiveChallenge, hop: Int? = nil)
    }

    private struct State {
        var outcomes: [Outcome] = []
        var tries = 0
        var connections: [FakeConnection] = []
        var keepaliveAnswers = true
        var tmux = FakeTmux.installed("tmux 3.4\n")
        /// Each try's route.
        var routes: [Route] = []
        /// Each step each try reported.
        var progress: [RouteProgress] = []
        /// Called with each connection as it is made, before the tab gets it.
        var onConnect: (@Sendable (FakeConnection) -> Void)?
    }

    private let state = Mutex(State())

    /// Has `configure` set up each connection made from now on, before the tab gets it.
    func onConnect(_ configure: @escaping @Sendable (FakeConnection) -> Void) {
        state.withLock { $0.onConnect = configure }
    }

    /// How the next tries end, in order; once these are used up, tries connect.
    func queue(_ outcomes: Outcome...) {
        state.withLock { $0.outcomes += outcomes }
    }

    /// Whether the keepalives of the connections made from now on are answered.
    func setKeepaliveAnswers(_ answers: Bool) {
        state.withLock { $0.keepaliveAnswers = answers }
    }

    /// How tmux answers on the hidden channels of the connections made from now on.
    func setTmux(_ tmux: FakeTmux) {
        state.withLock { $0.tmux = tmux }
    }

    var tries: Int { state.withLock(\.tries) }
    var connections: [FakeConnection] { state.withLock(\.connections) }
    var lastConnection: FakeConnection? { connections.last }
    /// The route of each try, in order.
    var routes: [Route] { state.withLock(\.routes) }
    /// Every step the tries reported, in order.
    var progress: [RouteProgress] { state.withLock(\.progress) }

    func openConnection(
        along route: Route, progress: @escaping @Sendable (RouteProgress) async -> Void,
        askToTrust: @escaping @Sendable (Host, HostKey) async -> Bool,
        answer: @escaping @Sendable (Host, KeyboardInteractiveChallenge) async -> [Secret]?
    ) async throws -> any TabConnection {
        let outcome = state.withLock { state in
            state.tries += 1
            state.routes.append(route)
            return state.outcomes.isEmpty ? .connects : state.outcomes.removeFirst()
        }
        let report: @Sendable (Int, ConnectStep) async -> Void = { [weak self] hop, step in
            let reached = RouteProgress(hop: hop, step: step)
            self?.state.withLock { $0.progress.append(reached) }
            await progress(reached)
        }
        let last = route.hops.count - 1
        let questions = if case .asks(let asked) = outcome { asked } else { [Question]() }
        for (index, hop) in route.hops.enumerated() {
            await report(index, .connecting)
            await report(index, .verifyingHostKey)
            switch outcome {
            case .fails(let error) where index == last:
                throw error
            case .failsAt(let at, let error) where index == at:
                throw index < last ? JumpHostError(jumpHost: hop, error: error) : error
            case .hangs where index == last:
                try await Task.sleep(for: .seconds(3600))
            default:
                break
            }
            for case .trust(let key, let at) in questions where index == at ?? last {
                guard await askToTrust(hop, key) else { throw ConnectError.hostKeyNotTrusted }
            }
            await report(index, .signingIn)
            for case .signIn(let challenge, let at) in questions where index == at ?? last {
                guard await answer(hop, challenge) != nil else { throw ConnectError.signInCancelled }
            }
        }
        let (connection, onConnect) = state.withLock { state in
            let connection = FakeConnection(
                answersKeepalives: state.keepaliveAnswers, tmux: state.tmux, hops: route.hops.count)
            state.connections.append(connection)
            return (connection, state.onConnect)
        }
        onConnect?(connection)
        return connection
    }

    func replaceTrustedKey(_ trusted: TrustedHostKey, with presented: HostKey, of server: Server) async throws {}
}

/// How tmux answers on a fake connection's hidden channels.
enum FakeTmux: Sendable {
    /// `tmux -V` prints this.
    case installed(String)
    /// The shell does not find tmux.
    case missing
    /// The command never ends, until it is cancelled.
    case hangs
    /// The connection fails under the command.
    case fails(SSHError)
}

/// A signed-in connection that a test drops when it chooses.
final class FakeConnection: TabConnection {
    let shell = FakeShell()
    let pathEvents: AsyncStream<SSHConnection.PathEvent>
    private let pathContinuation: AsyncStream<SSHConnection.PathEvent>.Continuation

    private struct State {
        var isClosed = false
        var keepalives = 0
        var shellSizes: [TerminalSize] = []
        var answersKeepalives: Bool
        var tmux: FakeTmux
        var commands: [String] = []
        /// What commands that start with a prefix print, instead of what `tmux` says.
        var answers: [(prefix: String, output: String)] = []
        /// Whether hidden channels are refused while the shell is open, as a server that allows one
        /// session a connection (`MaxSessions 1`) refuses them.
        var refusesChannelsBesideTheShell = false
        /// How many of the next channels, hidden or the shell, are refused, as a server that allows one
        /// session a connection refuses one for a moment after the last one closed.
        var channelsToRefuse = 0
        var isShellOpen = false
        /// Whether a command was running when the shell was opened.
        var shellOpenedWhileACommandRan = false
        var runningCommands = 0
    }

    private let state: Mutex<State>
    /// How many connections the route has, one for each hop.
    private let hops: Int

    /// The round trip each answered keepalive reports.
    static let roundTrip = Duration.milliseconds(24)

    /// The key exchange each of the route's connections reports: post-quantum at the tab's host,
    /// classical at its jump hosts.
    static let keyExchange = KeyExchange(name: "mlkem768x25519-sha256", isPostQuantum: true)
    static let jumpHostKeyExchange = KeyExchange(name: "curve25519-sha256", isPostQuantum: false)

    init(answersKeepalives: Bool, tmux: FakeTmux = .installed("tmux 3.4\n"), hops: Int = 1) {
        state = Mutex(State(answersKeepalives: answersKeepalives, tmux: tmux))
        self.hops = hops
        (pathEvents, pathContinuation) = AsyncStream.makeStream()
    }

    var isClosed: Bool { state.withLock(\.isClosed) }
    var keepalives: Int { state.withLock(\.keepalives) }
    /// The sizes the shells were opened with.
    var shellSizes: [TerminalSize] { state.withLock(\.shellSizes) }
    /// The commands run on hidden channels, in order.
    var commands: [String] { state.withLock(\.commands) }
    /// Whether the shell was opened while a hidden channel's command still ran: a server that allows
    /// one session per connection (`MaxSessions 1`) would refuse it.
    var shellOpenedWhileACommandRan: Bool { state.withLock(\.shellOpenedWhileACommandRan) }

    /// Commands that start with `prefix` print `output` from now on, while tmux is installed.
    func answer(_ prefix: String, with output: String) {
        state.withLock { $0.answers.insert((prefix, output), at: 0) }
    }

    /// Hidden channels are refused while the shell is open from now on, as on a server that allows
    /// one session a connection (`MaxSessions 1`).
    func refuseChannelsBesideTheShell() {
        state.withLock { $0.refusesChannelsBesideTheShell = true }
    }

    /// The next `count` channels, hidden or the shell, are refused.
    func refuseNextChannels(_ count: Int) {
        state.withLock { $0.channelsToRefuse = count }
    }

    func run(_ command: String) async throws -> SSHCommandResult {
        let (tmux, answer, refuses) = state.withLock { state in
            state.commands.append(command)
            state.runningCommands += 1
            let refusedNow = state.channelsToRefuse > 0
            if refusedNow { state.channelsToRefuse -= 1 }
            return (
                state.tmux, state.answers.first { command.hasPrefix($0.prefix) }?.output,
                refusedNow || (state.refusesChannelsBesideTheShell && state.isShellOpen)
            )
        }
        defer { state.withLock { $0.runningCommands -= 1 } }
        if refuses {
            throw SSHError.channelRefused("Session open refused by peer")
        }
        switch tmux {
        case .installed(let version):
            let output = answer ?? (command.hasPrefix("tmux -V") ? version : "")
            return SSHCommandResult(output: Array(output.utf8), errorOutput: [], exitStatus: 0)
        case .missing:
            return SSHCommandResult(output: [], errorOutput: Array("sh: tmux: not found\n".utf8), exitStatus: 127)
        case .hangs:
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        case .fails(let error):
            throw error
        }
    }

    var keyExchange: KeyExchange? {
        get async { hops > 1 ? Self.keyExchange : nil }
    }

    var keyExchanges: [KeyExchange?] {
        get async {
            hops > 1 ? Array(repeating: Self.jumpHostKeyExchange, count: hops - 1) + [Self.keyExchange] : [nil]
        }
    }

    func openShell(for host: Host, size: TerminalSize) async throws -> any TerminalByteStream {
        let refused = state.withLock { state in
            guard state.channelsToRefuse > 0 else { return false }
            state.channelsToRefuse -= 1
            return true
        }
        if refused {
            throw SSHError.channelRefused("Channel opening failure: channel 2 error (2) open failed")
        }
        state.withLock { state in
            state.shellSizes.append(size)
            state.isShellOpen = true
            if state.runningCommands > 0 { state.shellOpenedWhileACommandRan = true }
        }
        return shell
    }

    func keepalive() async throws -> Duration {
        let answers = state.withLock { state in
            state.keepalives += 1
            return state.answersKeepalives
        }
        guard answers else {
            try await Task.sleep(for: .seconds(3600))
            throw CancellationError()
        }
        return Self.roundTrip
    }

    func close() async {
        state.withLock { $0.isClosed = true }
        shell.end()
        pathContinuation.finish()
        endRemoteForwards()
    }

    // MARK: Remote forwards

    private struct RemoteForwards {
        var requests: [String] = []
        var cancels: [String] = []
        /// The cancels made while the connection was still open.
        var cancelsBeforeClose: [String] = []
        var refusedPorts: Set<UInt16> = []
        var listening: [UInt16: AsyncStream<any ForwardTunnel>.Continuation] = [:]
    }

    private let remoteForwards = Mutex(RemoteForwards())

    /// The remote forwards the server was asked to listen for, as `address:port` with the address
    /// as it went to the server, in order.
    var remoteForwardRequests: [String] { remoteForwards.withLock(\.requests) }
    /// The remote forwards the server was asked to stop listening for, the same way.
    var remoteForwardCancels: [String] { remoteForwards.withLock(\.cancels) }
    /// Those of `remoteForwardCancels` that came before the connection was closed.
    var cancelsBeforeClose: [String] { remoteForwards.withLock(\.cancelsBeforeClose) }
    /// The ports the server listens on for remote forwards.
    var remoteForwardPorts: Set<UInt16> { remoteForwards.withLock { Set($0.listening.keys) } }

    /// The server refuses to listen on `port` from now on, as one that does not allow remote
    /// forwards, or whose port another program has.
    func refuseRemoteForward(on port: UInt16) {
        remoteForwards.withLock { _ = $0.refusedPorts.insert(port) }
    }

    func requestRemoteForward(bindAddress: String, port: UInt16) async throws -> AsyncStream<any ForwardTunnel> {
        let (channels, continuation) = AsyncStream.makeStream(of: (any ForwardTunnel).self)
        let refuses = remoteForwards.withLock { state in
            state.requests.append("\(bindAddress):\(port)")
            guard !state.refusedPorts.contains(port) else { return true }
            state.listening[port] = continuation
            return false
        }
        if refuses {
            throw SSHError.channelRefused("the server didn’t listen on port \(port)")
        }
        return channels
    }

    func cancelRemoteForward(bindAddress: String, port: UInt16) async {
        let isClosed = isClosed
        let continuation = remoteForwards.withLock { state in
            state.cancels.append("\(bindAddress):\(port)")
            if !isClosed { state.cancelsBeforeClose.append("\(bindAddress):\(port)") }
            return state.listening.removeValue(forKey: port)
        }
        continuation?.finish()
    }

    /// The server forwards a connection that reached its `port` through `tunnel`, as an SSH server
    /// opens a `forwarded-tcpip` channel. Returns false if it listens on no such port.
    @discardableResult
    func forwardConnection(to port: UInt16, through tunnel: any ForwardTunnel) -> Bool {
        guard let continuation = remoteForwards.withLock({ $0.listening[port] }) else { return false }
        continuation.yield(tunnel)
        return true
    }

    /// The connection ended: the server stops listening for its remote forwards.
    private func endRemoteForwards() {
        let continuations = remoteForwards.withLock { state in
            defer { state.listening = [:] }
            return Array(state.listening.values)
        }
        for continuation in continuations {
            continuation.finish()
        }
    }

    private let forwardTunnels = Mutex<(destinations: [String], refuses: Bool)>(([], false))

    /// Where the port forwards' tunnels went, as `address:port`, in order.
    var forwardDestinations: [String] { forwardTunnels.withLock(\.destinations) }

    /// The server refuses the forwards' tunnels from now on, as one whose destination refuses them.
    func refuseForwardTunnels() {
        forwardTunnels.withLock { $0.refuses = true }
    }

    /// A tunnel whose far end sends back what it is sent (`EchoTunnel`).
    func openForwardTunnel(to address: String, port: UInt16) async throws -> any ForwardTunnel {
        let refuses = forwardTunnels.withLock { state in
            state.destinations.append("\(address):\(port)")
            return state.refuses
        }
        if refuses {
            throw SSHError.channelRefused("Channel opening failure: channel 1 error (2) Connection refused")
        }
        return EchoTunnel()
    }

    /// The network drops the connection: the shell's output fails, and the remote forwards end, as
    /// `SSHConnection`'s do.
    func lose() {
        shell.fail(SSHError.connectionLost("the network dropped the connection"))
        endRemoteForwards()
    }

    /// The network under the connection changes.
    func path(_ event: SSHConnection.PathEvent) {
        pathContinuation.yield(event)
    }
}

/// A login shell that prints what the test says, and keeps what the terminal sent.
final class FakeShell: TerminalByteStream {
    let output: AsyncThrowingStream<[UInt8], any Error>
    private let continuation: AsyncThrowingStream<[UInt8], any Error>.Continuation
    private let state = Mutex<(input: [UInt8], sizes: [TerminalSize])>(([], []))

    init() {
        (output, continuation) = AsyncThrowingStream.makeStream()
    }

    /// Everything the terminal sent, as text.
    var input: String { state.withLock { String(decoding: $0.input, as: UTF8.self) } }
    /// The sizes the terminal reported, in order.
    var sizes: [TerminalSize] { state.withLock(\.sizes) }

    func send(_ bytes: [UInt8]) {
        state.withLock { $0.input += bytes }
    }

    func resize(to size: TerminalSize) {
        state.withLock { $0.sizes.append(size) }
    }

    func print(_ text: String) {
        continuation.yield(Array(text.utf8))
    }

    /// The shell exits.
    func end() {
        continuation.finish()
    }

    func fail(_ error: SSHError) {
        continuation.finish(throwing: error)
    }
}

/// A terminal that keeps everything it was shown, as its scrollback, and counts what the tab did.
@MainActor
final class FakeTerminal: TabTerminal {
    private(set) var size = TerminalSize(columns: 80, rows: 24)
    /// Everything every stream printed, and Shello's notes, in order.
    private(set) var text = ""
    private(set) var attachments = 0
    private(set) var preparations = 0
    /// Shello's notes, in order.
    private(set) var notes: [String] = []
    private var stream: (any TerminalByteStream)?
    private var reader: Task<Void, Never>?

    func attach<Stream: TerminalByteStream>(_ stream: Stream) {
        detach()
        attachments += 1
        self.stream = stream
        stream.resize(to: size)
        let output = stream.output
        reader = Task { [weak self] in
            do {
                for try await chunk in output {
                    self?.text += String(decoding: chunk, as: UTF8.self)
                }
            } catch {}
        }
    }

    func detach() {
        reader?.cancel()
        reader = nil
        stream = nil
    }

    func prepareForNextConnection() {
        preparations += 1
    }

    func showNote(_ note: String) {
        notes.append(note)
        text += "Shello: \(note)\r\n"
    }

    /// The user resized the terminal, as rotating the device does.
    func resize(to size: TerminalSize) {
        self.size = size
        stream?.resize(to: size)
    }

    func type(_ text: String) {
        stream?.send(Array(text.utf8))
    }
}

/// The device's network, as the test turns it on and off.
final class FakeNetworkMonitor: NetworkMonitor {
    private let state = Mutex<(isAvailable: Bool, continuations: [AsyncStream<Bool>.Continuation])>((true, []))

    func updates() -> AsyncStream<Bool> {
        let (stream, continuation) = AsyncStream.makeStream(of: Bool.self, bufferingPolicy: .bufferingNewest(1))
        let isAvailable = state.withLock { state in
            state.continuations.append(continuation)
            return state.isAvailable
        }
        continuation.yield(isAvailable)
        return stream
    }

    func set(available isAvailable: Bool) {
        let continuations = state.withLock { state in
            state.isAvailable = isAvailable
            return state.continuations
        }
        for continuation in continuations {
            continuation.yield(isAvailable)
        }
    }
}

/// The waits the tabs asked for, which then pass in real time: the tests choose short ones.
final class RecordingSleep: Sendable {
    private let requested = Mutex<[Duration]>([])

    /// Every wait asked for, in order.
    var durations: [Duration] { requested.withLock { $0 } }

    func sleep(_ duration: Duration) async throws {
        requested.withLock { $0.append(duration) }
        try await Task.sleep(for: duration)
    }
}

/// Tabs on a fake server, each with a fake terminal, whose waits are recorded.
@MainActor
struct TabTest {
    let server = FakeServer()
    let network = FakeNetworkMonitor()
    let sleep = RecordingSleep()
    let tabs: TerminalTabs<FakeTerminal>

    /// The waits after each failed try to reconnect: short, and each different from the others.
    static let policy = ReconnectPolicy(delays: [.milliseconds(11), .milliseconds(22), .milliseconds(44)])

    /// Tabs whose routes go through the jump hosts saved in `hosts`, if given.
    init(viabilityGrace: Duration = .milliseconds(200), hosts: HostRepository? = nil) {
        let sleep = sleep
        tabs = TerminalTabs(
            services: TabServices(
                connector: server, hosts: hosts, network: network, reconnectPolicy: Self.policy,
                viabilityGrace: viabilityGrace, sleep: { try await sleep.sleep($0) }),
            makeTerminal: { _ in FakeTerminal() })
    }

    /// A host whose keepalive comes every `keepalive`: by default too rarely to matter after the
    /// first, which goes at once.
    static func host(
        _ name: String = "nas", startupCommand: String = "", keepalive: Duration = .seconds(3600)
    ) -> Host {
        Host(
            name: name, address: "\(name).lan", username: "admin", authMethod: .password,
            startupCommand: startupCommand, keepaliveInterval: keepalive)
    }

    /// Opens a tab for `host` and waits until it is active.
    func openActiveTab(_ host: Host = TabTest.host()) async throws -> TerminalTab<FakeTerminal> {
        let tab = tabs.open(host)
        await waitUntil { tab.state == .active }
        try #require(tab.state == .active)
        return tab
    }
}

/// Waits until `condition` holds, for at most `timeout`, checking every few milliseconds.
@MainActor
func waitUntil(timeout: Duration = .seconds(10), _ condition: @MainActor () -> Bool) async {
    let deadline = ContinuousClock.now + timeout
    while !condition(), ContinuousClock.now < deadline {
        try? await Task.sleep(for: .milliseconds(5))
    }
}
