import Foundation
import Observation
import ShelloModel
import ShelloSSH
import ShelloSecurity
import ShelloTmux
import os

/// The tmux browser (GLOSSARY) of one host, as its screen shows it (README section 8): the server's
/// tmux sessions, each with its windows and the clients attached to it, listed again every few
/// seconds while the screen shows and Shello is in front (`run()`), and on demand (`refresh()`).
///
/// It lists them over a hidden channel (GLOSSARY): of a tab of the window that is connected to the
/// host, through its jump hosts if it has any; or else of a connection of the browser's own, made
/// along the host's route with the host key checks and sign-in of a tab, which closes once the
/// browser stops. A server that refuses a second channel beside a tab's shell, as one that allows a
/// single session a connection (`MaxSessions 1`) does, gets a connection of the browser's own too,
/// where a channel refused for a moment after the last one closed is asked for again
/// (`ChannelRefusals`).
@MainActor
@Observable
public final class TmuxBrowser {
    /// The host whose tmux sessions the browser lists.
    public let host: Host
    /// What the browser shows.
    public private(set) var state = State.loading
    /// When the sessions were last listed.
    public private(set) var listedAt: Date?
    /// Why the last listing failed while an earlier one still shows; nil once one works again.
    public private(set) var refreshProblem: String?
    /// Whether the browser lists over a connection of its own rather than a tab's.
    public private(set) var usesOwnConnection = false
    /// The host key the trust sheet asks about, for the browser's own connection.
    public private(set) var trustQuestion: TrustQuestion?
    /// The keyboard-interactive questions the sign-in sheet asks, for the browser's own connection.
    public private(set) var signInQuestion: SignInQuestion?
    /// Whether the server is asking keyboard-interactive questions, from the first round until signing
    /// in ends.
    public private(set) var isSigningIn = false

    /// How long the browser waits between listings while it shows.
    public static let refreshInterval = Duration.seconds(5)

    /// What the browser shows.
    public enum State: Equatable, Sendable {
        /// Asking the server's tmux for the first time.
        case loading
        /// Making a connection of the browser's own, before the first listing.
        case connecting
        /// The sessions, as last listed: none when no tmux server runs.
        case listed(TmuxSnapshot)
        /// The server has no tmux, as far as its shell finds.
        case missing
        /// The server's tmux is older than `Tmux.browserMinimumRelease`.
        case tooOld(TmuxVersion)
        /// The browser could not list the sessions, for the reason given.
        case failed(String)
    }

    /// The question the browser waits for the user to answer, for its own connection.
    public var prompt: Prompt? {
        if let trustQuestion { return .trust(trustQuestion) }
        return isSigningIn ? .signIn : nil
    }

    public enum Prompt: Identifiable, Equatable, Sendable {
        case trust(TrustQuestion)
        case signIn

        public var id: String {
            switch self {
            case .trust(let question): "trust-\(question.id)"
            case .signIn: "sign-in"
            }
        }
    }

    @ObservationIgnored private let services: TabServices
    /// The hidden channels of a tab of the window that is connected to the host, if one is.
    @ObservationIgnored private let tabChannels: @MainActor () -> (any HiddenChannels)?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var ownConnection: (any TabConnection)?
    /// The route of the browser's own connection, being made or made.
    @ObservationIgnored private var route: Route?
    /// Whether the server refused a hidden channel beside a tab's shell: the browser lists over its
    /// own connection from then on.
    @ObservationIgnored private var tabRefusesChannels = false
    /// The server's tmux, once the browser found one it can list with.
    @ObservationIgnored private var version: TmuxVersion?
    /// How many `run()` calls run: one, but for a moment two when the screen starts another while
    /// the one it cancelled still ends.
    @ObservationIgnored private var runs = 0
    private var isRunning: Bool { runs > 0 }
    @ObservationIgnored private var isListing = false
    @ObservationIgnored private var listingWaiters: [CheckedContinuation<Void, Never>] = []
    @ObservationIgnored private var trustAnswer: CheckedContinuation<Bool, Never>?
    @ObservationIgnored private var signInAnswer: CheckedContinuation<[Secret]?, Never>?
    /// Whether the user dismissed the sign-in sheet between rounds of questions: the next round gets
    /// no answers.
    @ObservationIgnored private var declinedSignIn = false

    private static let logger = Logger(subsystem: "ch.shello.Shello", category: "TmuxBrowser")

    /// The browser of `host`, which connects through `services` when no tab's connection lists
    /// (`tabChannels`).
    init(
        host: Host, services: TabServices, tabChannels: @escaping @MainActor () -> (any HiddenChannels)?,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.host = host
        self.services = services
        self.tabChannels = tabChannels
        self.now = now
    }

    isolated deinit {
        trustAnswer?.resume(returning: false)
        signInAnswer?.resume(returning: nil)
        if let ownConnection {
            Task { await ownConnection.close() }
        }
    }

    // MARK: - Listing

    /// Lists the sessions now, then again every `refreshInterval`, until the task is cancelled, as
    /// it is when the screen goes or Shello leaves the foreground; then closes the browser's own
    /// connection, if it made one. The browser does not list again by itself once the server turned
    /// out to have no tmux, or too old a one: `refresh()` asks again.
    public func run() async {
        runs += 1
        await refresh()
        while !Task.isCancelled {
            do {
                try await services.sleep(Self.refreshInterval)
            } catch {
                break
            }
            switch state {
            case .missing, .tooOld: continue
            case .loading, .connecting, .listed, .failed: await refresh()
            }
        }
        runs -= 1
        if !isRunning { await stop() }
    }

    /// Lists the sessions now, as pull to refresh does, and returns once they are listed. A listing
    /// already under way counts as this one. Does nothing unless the browser runs.
    public func refresh() async {
        guard isRunning else { return }
        if isListing {
            await withCheckedContinuation { listingWaiters.append($0) }
            return
        }
        isListing = true
        await list()
        isListing = false
        let waiters = listingWaiters
        listingWaiters = []
        for waiter in waiters {
            waiter.resume()
        }
    }

    /// The hidden channels the browser asks tmux on now: a connected tab's, unless the server refused
    /// one beside its shell, or else the browser's own connection, made now if need be; nil, saying
    /// why, if it could not be made.
    private func currentChannels() async -> (channels: any HiddenChannels, isTab: Bool)? {
        let chosen: (channels: any HiddenChannels, isTab: Bool)
        if !tabRefusesChannels, let tab = tabChannels() {
            // A tab connected meanwhile: its connection is enough.
            await closeOwnConnection()
            chosen = (tab, true)
        } else if let ownConnection {
            chosen = (RetryingChannels(channels: ownConnection, sleep: services.sleep), false)
        } else {
            guard let opened = await openOwnConnection() else { return nil }
            chosen = (RetryingChannels(channels: opened, sleep: services.sleep), false)
        }
        usesOwnConnection = !chosen.isTab
        return chosen
    }

    private func list() async {
        while !Task.isCancelled {
            guard let (channels, isTab) = await currentChannels() else { return }
            do {
                try await list(on: channels, isTab: isTab)
                return
            } catch SSHError.channelRefused(let reason) where isTab {
                Self.logger.info("The server refused a hidden channel beside the tab's shell: \(reason)")
                tabRefusesChannels = true
            } catch is CancellationError {
                return
            } catch {
                if !isTab, error is SSHError {
                    // The connection is gone, or no longer opens channels: the next listing makes
                    // another.
                    await closeOwnConnection()
                }
                failed(Self.reason(for: error))
                return
            }
        }
    }

    /// Checks the server's tmux, the first time, then lists its sessions.
    private func list(on channels: any HiddenChannels, isTab: Bool) async throws {
        if version == nil {
            let check = try await isTab ? Tmux.checkForBrowser(on: channels) : Tmux.check(on: channels)
            switch check {
            case .available(let available) where available.isAtLeast(Tmux.browserMinimumRelease):
                version = available
            case .available(let old), .tooOld(let old):
                state = .tooOld(old)
                return
            case .missing:
                state = .missing
                return
            case .unknown(let detail):
                failed("Shello couldn’t tell which tmux this server has: \(detail)")
                return
            }
        }
        let snapshot = try await Tmux.snapshot(on: channels)
        state = .listed(snapshot)
        listedAt = now()
        refreshProblem = nil
    }

    // MARK: - The pane map

    /// What a tap on a pane in the pane map (GLOSSARY) did.
    public enum PaneSelection: Equatable, Sendable {
        /// The pane is its window's active one, and the window its session's current one.
        case selected
        /// The pane is no longer there, or no longer in that window: nothing was selected.
        case gone
        /// tmux could not be asked, for the reason given.
        case failed(String)
    }

    /// Makes `target`'s pane its window's active one and the window its session's current one, on a
    /// hidden channel of the connection the browser lists over (`Tmux.select(_:on:)`), then lists
    /// again, so that the map shows what the server has now. Does nothing unless the browser runs.
    public func select(_ target: TmuxPaneTarget) async -> PaneSelection {
        guard isRunning else { return .failed("The tmux browser isn’t listing.") }
        let selection: PaneSelection =
            switch await onChannels("select the pane", { try await Tmux.select(target, on: $0) }) {
            case .success(.selected): .selected
            case .success(.gone): .gone
            case .failure(let failure): .failed(failure.reason)
            }
        await refresh()
        return selection
    }

    // MARK: - Actions

    /// What a tmux action (`perform(_:)`) did.
    public enum ActionResult: Equatable, Sendable {
        /// tmux carried it out, or found what it targets gone (`TmuxActionOutcome`).
        case done(TmuxActionOutcome)
        /// It failed, for the reason given: tmux's own message, or the connection's.
        case failed(String)
    }

    /// Called once a session that a tab of the window may show was renamed: with its name as tmux
    /// listed it before, and as tmux lists it now, so that the tab follows it.
    @ObservationIgnored var onSessionRenamed: (@MainActor (_ from: TmuxChosenSession, _ to: TmuxChosenSession) -> Void)?

    /// Carries out `action` on a hidden channel of the connection the browser lists over
    /// (`Tmux.perform(_:on:)`), then lists again, so that the browser and its map show what the
    /// server has now. A session renamed is followed by the tabs of the window that show it
    /// (`onSessionRenamed`). Does nothing unless the browser runs.
    public func perform(_ action: TmuxAction) async -> ActionResult {
        guard isRunning else { return .failed("The tmux browser isn’t listing.") }
        var renamedFrom: TmuxChosenSession?
        if case .renameSession(let target, _) = action, case .listed(let snapshot) = state,
            let session = snapshot.sessions.first(where: { $0.id == target.session })
        {
            renamedFrom = TmuxChosenSession(name: session.name)
        }
        let result: ActionResult =
            switch await onChannels("carry out the tmux action", { try await Tmux.perform(action, on: $0) }) {
            case .success(let outcome): .done(outcome)
            case .failure(let failure): .failed(failure.reason)
            }
        if let renamedFrom, case .done(let outcome) = result {
            switch outcome {
            case .renamed(let name), .renamedOtherwise(let name):
                if let renamedTo = TmuxChosenSession(name: name), renamedTo != renamedFrom {
                    onSessionRenamed?(renamedFrom, renamedTo)
                }
            default:
                break
            }
        }
        await refresh()
        return result
    }

    /// Why an action on the server failed.
    public struct ActionFailure: Error, Equatable {
        public let reason: String
    }

    /// Runs `body` on the hidden channels the browser asks tmux on now, as listing does: a connected
    /// tab's, or else the browser's own connection; once more on the browser's own if the server
    /// refused a channel beside the tab's shell. `purpose` says, after "Shello couldn’t connect to",
    /// what it was for.
    private func onChannels<Value: Sendable>(
        _ purpose: String, _ body: (any HiddenChannels) async throws -> Value
    ) async -> Result<Value, ActionFailure> {
        while !Task.isCancelled {
            guard let (channels, isTab) = await currentChannels() else {
                return .failure(ActionFailure(reason: "Shello couldn’t connect to \(purpose)."))
            }
            do {
                return .success(try await body(channels))
            } catch SSHError.channelRefused(let reason) where isTab {
                Self.logger.info("The server refused a hidden channel beside the tab's shell: \(reason)")
                tabRefusesChannels = true
            } catch is CancellationError {
                break
            } catch TmuxError.commandFailed(_, let message) {
                // tmux's own words.
                return .failure(ActionFailure(reason: message))
            } catch TmuxError.unusableName {
                return .failure(ActionFailure(reason: "tmux would change that name, so Shello didn’t keep it."))
            } catch {
                if !isTab, error is SSHError { await closeOwnConnection() }
                return .failure(ActionFailure(reason: Self.reason(for: error)))
            }
        }
        return .failure(ActionFailure(reason: "Cancelled before tmux was asked."))
    }

    /// Shows `reason`: beside the sessions last listed, if any, or instead of them.
    private func failed(_ reason: String) {
        if case .listed = state {
            refreshProblem = reason
        } else {
            state = .failed(reason)
        }
    }

    /// What the browser says when it could not list for `error`.
    static func reason(for error: any Error) -> String {
        let jumpHost = (error as? JumpHostError)?.jumpHost
        switch (error as? JumpHostError)?.error ?? error {
        case ConnectError.hostKeyChanged:
            let whose = jumpHost.map { "The host key of the jump host \($0.name)" } ?? "The server’s host key"
            return "\(whose) changed. Connect in a tab to review the new key."
        case ConnectError.hostKeyNotTrusted, ConnectError.signInCancelled:
            return "Shello didn’t sign in to list the tmux sessions."
        case let error as TmuxError:
            return error.description
        default:
            return String(describing: error)
        }
    }

    // MARK: - The browser's own connection

    /// A connection of the browser's own along the host's route, as a tab makes one; nil, saying why,
    /// if it could not be made, or the browser stopped meanwhile.
    private func openOwnConnection() async -> (any TabConnection)? {
        if case .listed = state {} else { state = .connecting }
        declinedSignIn = false
        do {
            let host = await services.refreshedHost(host)
            let route = try await services.route(to: host)
            self.route = route
            let connection = try await services.connector.openConnection(
                along: route, progress: { _ in },
                askToTrust: { [weak self] hop, key in await self?.askToTrust(hop, key) ?? false },
                answer: { [weak self] hop, challenge in await self?.askToSignIn(hop, challenge) })
            isSigningIn = false
            guard isRunning, !Task.isCancelled, ownConnection == nil else {
                await connection.close()
                return ownConnection
            }
            ownConnection = connection
            return connection
        } catch {
            isSigningIn = false
            if !(error is CancellationError) {
                Self.logger.error("Could not connect for the tmux browser: \(String(describing: error))")
                failed(Self.reason(for: error))
            }
            return nil
        }
    }

    private func closeOwnConnection() async {
        guard let connection = ownConnection else { return }
        ownConnection = nil
        await connection.close()
    }

    /// The browser stopped: no question waits any more, and its own connection closes.
    private func stop() async {
        endTrustQuestion(false)
        answerSignIn(nil)
        isSigningIn = false
        await closeOwnConnection()
    }

    // MARK: - Questions

    /// Shows the trust sheet for the server of `hop`, a host on the route, and waits for the user's
    /// answer; false once the browser stops.
    private func askToTrust(_ hop: Host, _ key: HostKey) async -> Bool {
        guard isRunning, !Task.isCancelled else { return false }
        let place = routeHop(for: hop)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                trustAnswer = continuation
                trustQuestion = TrustQuestion(server: hop.server, key: key, hop: place)
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.endTrustQuestion(false) }
        }
    }

    /// The user's answer to the trust sheet that asks `question`. An answer to a question no longer
    /// asked changes nothing.
    public func answerTrust(_ trusts: Bool, to question: TrustQuestion) {
        guard question == trustQuestion else { return }
        endTrustQuestion(trusts)
    }

    private func endTrustQuestion(_ trusts: Bool) {
        trustQuestion = nil
        trustAnswer?.resume(returning: trusts)
        trustAnswer = nil
    }

    /// Shows the sign-in sheet with the questions of the server of `hop`, and waits for the user's
    /// answers; nil if they cancel, or once the browser stops.
    private func askToSignIn(_ hop: Host, _ challenge: KeyboardInteractiveChallenge) async -> [Secret]? {
        guard isRunning, !Task.isCancelled, !declinedSignIn else { return nil }
        let place = routeHop(for: hop)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                signInAnswer = continuation
                signInQuestion = SignInQuestion(server: hop.server, challenge: challenge, hop: place)
                isSigningIn = true
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.answerSignIn(nil) }
        }
    }

    /// The user's answers to the sign-in sheet, one for each question, or nil if they cancelled.
    public func answerSignIn(_ answers: [Secret]?) {
        signInQuestion = nil
        signInAnswer?.resume(returning: answers)
        signInAnswer = nil
    }

    /// The user dismissed the sheet that showed `prompt`: no trust, or no answers.
    public func dismissPrompt(_ prompt: Prompt) {
        guard prompt == self.prompt else { return }
        switch prompt {
        case .trust: endTrustQuestion(false)
        case .signIn:
            isSigningIn = false
            // Between rounds, while the server checks the last answers, nothing waits for them: the
            // next round gets none.
            if signInAnswer == nil { declinedSignIn = true }
            answerSignIn(nil)
        }
    }

    /// Where `hop` is on the route of the browser's own connection.
    private func routeHop(for hop: Host) -> RouteHop {
        guard let route, let index = route.hops.firstIndex(where: { $0.id == hop.id }) else {
            return RouteHop(name: hop.name, place: .direct)
        }
        return RouteHop(route, at: index)
    }
}
