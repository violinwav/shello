import ShelloCore
import ShelloModel
import ShelloTmux
import SwiftUI

/// The tmux actions (README section 8) of a screen of the tmux browser: what is being asked of the
/// user, a name or a confirmation, what is being carried out, and what went wrong. The browser and
/// its pane map each have one, and present it with `View.tmuxActions(_:attach:)`. Every action runs
/// on the browser's hidden channel (`TmuxBrowser.perform(_:)`), which lists again afterwards.
@MainActor
@Observable
final class TmuxActions {
    let browser: TmuxBrowser
    /// The name the sheet asks for.
    var nameRequest: NameRequest?
    /// The kill or detach the confirmation dialog asks about.
    var confirmation: Confirmation?
    /// What went wrong, which the alert says.
    var problem: Problem?
    /// Whether an action is being carried out on the server.
    private(set) var isActing = false

    init(browser: TmuxBrowser) {
        self.browser = browser
    }

    /// A name the sheet asks for, and what it is for.
    struct NameRequest: Identifiable {
        enum Purpose {
            case newSession
            case renameSession(TmuxSessionTarget)
            case newWindow(TmuxSessionTarget)
            case renameWindow(TmuxWindowTarget)
        }

        let id = UUID()
        let purpose: Purpose
        /// The sheet's title: "New Session", "Rename Session".
        let title: String
        /// The name the field starts with.
        let initialName: String
        /// The names of the sessions running, as tmux lists them, which a session's name must not be.
        let takenNames: [String]
        /// Says what the name is for, under the field.
        let note: String
        /// What the name is for, if it has gone meanwhile: "The session “work”".
        let target: String
        /// What it says to VoiceOver once done.
        let done: String

        var kind: TmuxActionDisplay.NameKind {
            switch purpose {
            case .newSession: .newSession
            case .renameSession: .session
            case .newWindow: .newWindow
            case .renameWindow: .window
            }
        }

        /// The confirm button's title.
        var confirmTitle: String {
            switch purpose {
            case .newSession, .newWindow: "Create"
            case .renameSession, .renameWindow: "Rename"
            }
        }

        /// The action that gives the server `name`.
        func action(_ name: String) -> TmuxAction? {
            switch purpose {
            case .newSession: TmuxSessionName(name).map(TmuxAction.newSession)
            case .renameSession(let target): .renameSession(target, to: name)
            case .newWindow(let target): .newWindow(target, name: name.isEmpty ? nil : name)
            case .renameWindow(let target): .renameWindow(target, to: name)
            }
        }

        /// What the alert's title says if the action fails.
        var failureTitle: String {
            switch purpose {
            case .newSession: "Couldn’t Start the Session"
            case .renameSession: "Couldn’t Rename the Session"
            case .newWindow: "Couldn’t Make the Window"
            case .renameWindow: "Couldn’t Rename the Window"
            }
        }
    }

    /// A kill or a detach that the confirmation dialog asks about first.
    struct Confirmation: Identifiable {
        let id = UUID()
        let title: String
        let message: String
        /// The confirming button's title: "Kill Session".
        let actionTitle: String
        /// Whether it ends something: the button is destructive.
        let isDestructive: Bool
        let action: TmuxAction
        let texts: Texts
    }

    /// What the screen says about an action once it ran.
    struct Texts {
        /// The alert's title if it fails: "Couldn’t Kill the Session".
        let failureTitle: String
        /// What has gone, if it had: "The session “work”".
        let target: String
        /// What VoiceOver hears once it is done: "Killed the session “work”".
        let done: String
    }

    struct Problem: Identifiable {
        let id = UUID()
        let title: String
        let message: String
    }

    /// Carries out `action` on the server, says what went wrong, if anything, and else what it did,
    /// and hands its outcome to `then`.
    func run(_ action: TmuxAction, _ texts: Texts, then: @escaping (TmuxActionOutcome) -> Void = { _ in }) {
        guard !isActing else { return }
        isActing = true
        Task {
            defer { isActing = false }
            switch await browser.perform(action) {
            case .done(.gone):
                problem = Problem(title: "Already Gone", message: TmuxActionDisplay.gone(texts.target))
            case .done(.renamedOtherwise(let listed)):
                problem = Problem(title: "tmux Changed the Name", message: TmuxActionDisplay.renamedOtherwise(listed))
            case .done(let outcome):
                // At the default priority: the listing that follows announces at a low one, and this is
                // the only word that a kill, say, was done.
                announce(texts.done)
                then(outcome)
            case .failed(let reason):
                problem = Problem(title: texts.failureTitle, message: reason)
            }
        }
    }

    /// Carries out what the sheet asked a name for: the name, as the user typed it, goes to tmux as
    /// it is.
    func submit(_ name: String, for request: NameRequest, then: @escaping (TmuxActionOutcome) -> Void) {
        guard let action = request.action(name) else { return }
        run(action, Texts(failureTitle: request.failureTitle, target: request.target, done: request.done), then: then)
    }

    // MARK: - Asking

    private var sessionNames: [String] {
        if case .listed(let snapshot) = browser.state { snapshot.sessions.map(\.name) } else { [] }
    }

    /// Asks for the name of a new session, which a tab then attaches.
    func askNewSession() {
        nameRequest = NameRequest(
            purpose: .newSession, title: "New Session", initialName: "", takenNames: sessionNames,
            note: "Letters A–Z, digits, hyphens and underscores, as a host’s tmux session has. Shello starts the "
                + "session, then attaches it in a new tab.",
            target: "The server", done: "Started the session")
    }

    /// Asks for a new name for `session`.
    func askRename(_ session: TmuxSnapshot.Session) {
        guard let target = TmuxSessionTarget(session: session.id) else { return }
        nameRequest = NameRequest(
            purpose: .renameSession(target), title: "Rename Session",
            initialName: TmuxActionDisplay.editable(session.name),
            takenNames: sessionNames.filter { $0 != session.name },
            note: "tmux gets the name exactly as you type it: nothing in it runs. Tabs here that show the session "
                + "keep it under its new name.",
            target: "The session “\(TmuxBrowserDisplay.shown(session.name))”", done: "Renamed the session")
    }

    /// Asks for the name of a new window of `session`, which may be left empty.
    func askNewWindow(in session: TmuxSnapshot.Session) {
        guard let target = TmuxSessionTarget(session: session.id) else { return }
        nameRequest = NameRequest(
            purpose: .newWindow(target), title: "New Window", initialName: "", takenNames: [],
            note: "The window becomes the session’s current one. Without a name, tmux names it after the program "
                + "that runs in it.",
            target: "The session “\(TmuxBrowserDisplay.shown(session.name))”",
            done: "Made a new window, which is now current")
    }

    /// Asks for a new name for `window` of `session`.
    func askRename(_ window: TmuxSnapshot.Window, of session: TmuxSnapshot.Session) {
        guard let target = TmuxWindowTarget(session: session.id, window: window.id) else { return }
        nameRequest = NameRequest(
            purpose: .renameWindow(target), title: "Rename Window",
            initialName: TmuxActionDisplay.editable(window.name), takenNames: [],
            note: "tmux gets the name exactly as you type it: nothing in it runs.",
            target: TmuxActionDisplay.spokenWindowTitle(window), done: "Renamed the window")
    }

    /// Asks before ending `session`.
    func confirmKill(_ session: TmuxSnapshot.Session, isShownInTab: Bool) {
        guard let target = TmuxSessionTarget(session: session.id) else { return }
        let name = "the session “\(TmuxBrowserDisplay.shown(session.name))”"
        confirmation = Confirmation(
            title: TmuxActionDisplay.killTitle(session),
            message: TmuxActionDisplay.killMessage(session, isShownInTab: isShownInTab),
            actionTitle: "Kill Session", isDestructive: true, action: .killSession(target),
            texts: Texts(failureTitle: "Couldn’t Kill the Session", target: "The session", done: "Killed \(name)"))
    }

    /// Asks before closing `window` of `session`.
    func confirmKill(_ window: TmuxSnapshot.Window, of session: TmuxSnapshot.Session, isShownInTab: Bool) {
        guard let target = TmuxWindowTarget(session: session.id, window: window.id) else { return }
        confirmation = Confirmation(
            title: TmuxActionDisplay.killTitle(window),
            message: TmuxActionDisplay.killMessage(window, of: session, isShownInTab: isShownInTab),
            actionTitle: "Kill Window", isDestructive: true, action: .killWindow(target),
            texts: Texts(
                failureTitle: "Couldn’t Kill the Window", target: TmuxActionDisplay.spokenWindowTitle(window),
                done: "Killed window \(window.index)"))
    }

    /// Asks before closing `pane` of `window` of `session`.
    func confirmKill(
        _ pane: TmuxSnapshot.Pane, of window: TmuxSnapshot.Window, in session: TmuxSnapshot.Session,
        isShownInTab: Bool
    ) {
        guard let target = TmuxPaneTarget(session: session.id, window: window.id, pane: pane.id) else { return }
        confirmation = Confirmation(
            title: TmuxActionDisplay.killTitle(pane, of: window),
            message: TmuxActionDisplay.killMessage(pane, of: window, in: session, isShownInTab: isShownInTab),
            actionTitle: "Kill Pane", isDestructive: true, action: .killPane(target),
            texts: Texts(
                failureTitle: "Couldn’t Kill the Pane", target: "Pane \(pane.index) of window \(window.index)",
                done: "Killed pane \(pane.index)"))
    }

    /// Asks before detaching `client` of `session`.
    func confirmDetach(
        _ client: TmuxSnapshot.Client, of session: TmuxSnapshot.Session, isShownInTab: Bool, at reference: Date
    ) {
        guard let target = TmuxClientTarget(session: session.id, name: client.name) else {
            problem = Problem(
                title: "Couldn’t Detach the Client",
                message: "tmux listed the client under a name Shello doesn’t give back to it.")
            return
        }
        confirmation = Confirmation(
            title: TmuxActionDisplay.detachTitle(client),
            message: TmuxActionDisplay.detachMessage(
                client, of: session, isShownInTab: isShownInTab, at: reference),
            actionTitle: "Detach", isDestructive: false, action: .detachClient(target),
            texts: Texts(
                failureTitle: "Couldn’t Detach the Client",
                target: "The client \(TmuxBrowserDisplay.shown(client.name)) of the session",
                done: "Detached \(TmuxBrowserDisplay.shown(client.name))"))
    }

    /// Asks before detaching every client of `session`.
    func confirmDetachAll(_ session: TmuxSnapshot.Session, isShownInTab: Bool) {
        guard let target = TmuxSessionTarget(session: session.id) else { return }
        confirmation = Confirmation(
            title: TmuxActionDisplay.detachAllTitle(session),
            message: TmuxActionDisplay.detachAllMessage(session, isShownInTab: isShownInTab),
            actionTitle: "Detach All", isDestructive: false, action: .detachAllClients(target),
            texts: Texts(
                failureTitle: "Couldn’t Detach the Clients",
                target: "The session “\(TmuxBrowserDisplay.shown(session.name))”",
                done: "Detached every client"))
    }

    // MARK: - Without asking

    /// Makes `window` its session's current one, without attaching it.
    func select(_ window: TmuxSnapshot.Window, of session: TmuxSnapshot.Session) {
        guard let target = TmuxWindowTarget(session: session.id, window: window.id) else { return }
        run(
            .selectWindow(target),
            Texts(
                failureTitle: "Couldn’t Select the Window", target: TmuxActionDisplay.spokenWindowTitle(window),
                done: "Window \(window.index) is current"))
    }

    /// Makes `pane` its window's active one and the window current, without attaching it.
    func select(_ pane: TmuxSnapshot.Pane, of window: TmuxSnapshot.Window, in session: TmuxSnapshot.Session) {
        guard let target = TmuxPaneTarget(session: session.id, window: window.id, pane: pane.id) else { return }
        run(
            .selectPane(target),
            Texts(
                failureTitle: "Couldn’t Select the Pane", target: "Pane \(pane.index) of window \(window.index)",
                done: "Pane \(pane.index) is active"))
    }

    /// Splits `pane` in two, the new pane to the right or below; `then` gets the new pane.
    func split(
        _ pane: TmuxSnapshot.Pane, of window: TmuxSnapshot.Window, in session: TmuxSnapshot.Session,
        _ split: TmuxSplit, then: @escaping (TmuxActionOutcome) -> Void
    ) {
        guard let target = TmuxPaneTarget(session: session.id, window: window.id, pane: pane.id) else { return }
        run(
            .split(target, split),
            Texts(
                failureTitle: "Couldn’t Split the Pane", target: "Pane \(pane.index) of window \(window.index)",
                done: split == .right
                    ? "Split pane \(pane.index) right. The new pane is active."
                    : "Split pane \(pane.index) down. The new pane is active."),
            then: then)
    }
}

extension View {
    /// Presents `actions`' questions and problems: the name sheet, the confirmation dialog and the
    /// alert. A new session, once started, attaches through `attach`; what a new window or split made
    /// goes to `made`.
    func tmuxActions(
        _ actions: TmuxActions, attach: @escaping (TmuxChosenSession) -> Void,
        made: @escaping (TmuxSnapshot.PrintedPane) -> Void = { _ in }
    ) -> some View {
        modifier(TmuxActionsPresentation(actions: actions, attach: attach, made: made))
    }
}

/// `View.tmuxActions(_:attach:made:)`.
private struct TmuxActionsPresentation: ViewModifier {
    @Bindable var actions: TmuxActions
    let attach: (TmuxChosenSession) -> Void
    let made: (TmuxSnapshot.PrintedPane) -> Void

    func body(content: Content) -> some View {
        content
            .sheet(item: $actions.nameRequest) { request in
                NavigationStack {
                    TmuxNameSheet(request: request) { name in
                        actions.submit(name, for: request, then: finished)
                    }
                }
            }
            .confirmationDialog(
                actions.confirmation?.title ?? "",
                isPresented: Binding(
                    get: { actions.confirmation != nil }, set: { if !$0 { actions.confirmation = nil } }),
                titleVisibility: .visible,
                presenting: actions.confirmation
            ) { confirmation in
                Button(confirmation.actionTitle, role: confirmation.isDestructive ? .destructive : nil) {
                    actions.run(confirmation.action, confirmation.texts)
                }
                Button("Cancel", role: .cancel) {}
            } message: { confirmation in
                Text(confirmation.message)
            }
            .alert(
                actions.problem?.title ?? "",
                isPresented: Binding(get: { actions.problem != nil }, set: { if !$0 { actions.problem = nil } }),
                presenting: actions.problem
            ) { _ in
                Button("OK", role: .cancel) {}
            } message: { problem in
                Text(problem.message)
            }
    }

    private func finished(_ outcome: TmuxActionOutcome) {
        switch outcome {
        case .startedSession(_, let name):
            if let session = TmuxChosenSession(name: name) { attach(session) }
        case .pane(let pane):
            made(pane)
        default:
            break
        }
    }
}

/// Asks for a name: of a new session, of a session or window renamed, or of a new window. It says
/// what is wrong with the name as it is typed, and gives it to tmux as it is: nothing in it runs.
struct TmuxNameSheet: View {
    let request: TmuxActions.NameRequest
    let submit: (String) -> Void
    @State private var name: String
    /// Whether the user tried to confirm a name with a problem: the problem shows from then on.
    @State private var triedToConfirm = false
    @Environment(\.dismiss) private var dismiss
    @FocusState private var nameIsFocused: Bool
    @AccessibilityFocusState private var nameHasVoiceOverFocus: Bool

    init(request: TmuxActions.NameRequest, submit: @escaping (String) -> Void) {
        self.request = request
        self.submit = submit
        _name = State(initialValue: request.initialName)
    }

    private var problem: String? {
        TmuxActionDisplay.problem(with: name, for: request.kind, taken: request.takenNames)
    }

    /// The problem as it shows: once the user typed something, or tried to confirm.
    private var shownProblem: String? {
        guard triedToConfirm || name != request.initialName else { return nil }
        return problem
    }

    var body: some View {
        Form {
            Section {
                // Names are often words of the user's own, which autocorrection would change.
                TextField(
                    "Name", text: $name,
                    prompt: Text(request.kind == .newWindow ? "Named after its program" : "Name")
                )
                .accessibilityLabel(request.kind == .newWindow ? "Window Name" : "Name")
                // What is wrong with the name, each time VoiceOver comes back to the field.
                .accessibilityHint(shownProblem ?? "")
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
                .focused($nameIsFocused)
                .accessibilityFocused($nameHasVoiceOverFocus)
                .submitLabel(.done)
                .onSubmit(confirm)
                .accessibilityIdentifier("tmux-name")
            } header: {
                SectionHeader("Name")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    if let shownProblem {
                        ProblemText(problem: shownProblem)
                            .accessibilityIdentifier("tmux-name-problem")
                    }
                    FooterText(request.note)
                }
            }
            .listRowBackground(Palette.cell)
        }
        .font(Typography.body)
        .scrollDismissesKeyboard(.interactively)
        .scrollContentBackground(.hidden)
        .background(Palette.ground)
        .navigationTitle(request.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button("Cancel", systemImage: "xmark", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
            }
            ToolbarItem(placement: .confirmationAction) {
                Button(request.confirmTitle, systemImage: "checkmark", role: .confirm, action: confirm)
                    .prominentToolbarButton()
                    .accessibilityIdentifier("tmux-name-confirm")
            }
        }
        .onAppear { nameIsFocused = true }
    }

    /// Gives the name, or says what is wrong with it. The button stays enabled so that it can say
    /// why, to VoiceOver too, rather than doing nothing.
    private func confirm() {
        if let problem {
            triedToConfirm = true
            announce(problem)
            // VoiceOver goes back to the field, whose hint says what is wrong.
            nameHasVoiceOverFocus = true
            return
        }
        submit(name)
        dismiss()
    }
}
