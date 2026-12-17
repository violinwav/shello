import ShelloCore
import ShelloModel
import ShelloTmux
import SwiftUI

/// The tmux browser (GLOSSARY, README section 8): the host's tmux sessions, attached ones first,
/// each with whether and how many clients are attached, its windows with the current one and their
/// activity and bell flags, its last activity and when it started. A tap on a session attaches it in
/// a new tab, or shows the tab of this window that already shows it. Panes, beside each session,
/// opens its pane map (`TmuxPaneMapView`).
///
/// It lists them as it appears, every few seconds while it shows and Shello is in front, and on pull
/// to refresh or Refresh; once it goes, or Shello leaves the foreground, it stops, and the connection
/// it made of its own, if any, closes. The host key and sign-in questions of that connection come up
/// as a tab's do.
///
/// VoiceOver reads each session as one element: its name, then its state, windows and times, with
/// Attach as what it does. Callers put it in a navigation stack.
struct TmuxBrowserView: View {
    @State private var browser: TmuxBrowser
    /// Attaches the chosen session, once the caller has put the browser away.
    let attach: (TmuxChosenSession) -> Void
    /// Closes the browser; nil where the navigation stack's back button does.
    var close: (() -> Void)?
    @Environment(TerminalTabsModel.self) private var tabs: TerminalTabsModel?
    @Environment(\.scenePhase) private var scenePhase
    /// The session whose pane map shows, by tmux's identifier.
    @State private var mappedSessionID: String?

    init(browser: TmuxBrowser, attach: @escaping (TmuxChosenSession) -> Void, close: (() -> Void)? = nil) {
        _browser = State(initialValue: browser)
        self.attach = attach
        self.close = close
    }

    var body: some View {
        List {
            if let problem = browser.refreshProblem {
                Section {
                    ProblemText(problem: problem)
                        .labelStyle(.row)
                }
                .listRowBackground(Palette.cell)
            }
            if case .listed(let snapshot) = browser.state, !snapshot.sessions.isEmpty {
                sessions(snapshot)
            }
        }
        .font(Typography.body)
        .scrollContentBackground(.hidden)
        .background(Palette.ground)
        // Scrolls at the largest text sizes, where a long reason would push Try Again off screen.
        .overlay {
            ViewThatFits(in: .vertical) {
                emptyState
                ScrollView { emptyState }
            }
        }
        // VoiceOver hears what the browser found, and why a refresh failed: listing again every few
        // seconds says nothing until something changes.
        .onChange(of: TmuxBrowserDisplay.announcement(browser.state)) { _, announcement in
            if let announcement { announce(announcement, priority: .low) }
        }
        .onChange(of: browser.refreshProblem) { _, problem in
            if let problem { announce(problem) }
        }
        .refreshable { await browser.refresh() }
        .navigationTitle("tmux")
        .navigationSubtitle(TmuxBrowserDisplay.subtitle(host: browser.host, state: browser.state))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            if let close {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark", role: .close, action: close)
                        .keyboardShortcut(.cancelAction)
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Button("Refresh", systemImage: "arrow.clockwise") {
                    Task { await browser.refresh() }
                }
                .keyboardShortcut("r")
            }
        }
        // While the browser shows and Shello is in front: an inactive scene, such as under Face ID's
        // prompt or Control Center, still is.
        .task(id: scenePhase != .background) {
            guard scenePhase != .background else { return }
            await browser.run()
        }
        .questionSheet(item: { browser.prompt }, dismissed: browser.dismissPrompt, content: questionSheet)
        .navigationDestination(item: $mappedSessionID) { sessionID in
            TmuxPaneMapView(browser: browser, sessionID: sessionID, attach: attach)
        }
    }

    /// The sheet that asks `prompt` of the user, for the browser's own connection.
    @ViewBuilder private func questionSheet(_ prompt: TmuxBrowser.Prompt) -> some View {
        switch prompt {
        case .trust(let question):
            HostKeyTrustSheet(question: question) { trusts in browser.answerTrust(trusts, to: question) }
        case .signIn:
            SignInSheet(
                question: browser.signInQuestion,
                hostName: browser.signInQuestion?.hop.name ?? browser.host.name,
                isThroughJumpHosts: !browser.host.jumpHostIDs.isEmpty,
                answer: { answers in browser.answerSignIn(answers) }, cancel: { browser.dismissPrompt(prompt) })
        }
    }

    @ViewBuilder private func sessions(_ snapshot: TmuxSnapshot) -> some View {
        let reference = browser.listedAt ?? .now
        let attached = snapshot.sessions.filter(\.isAttached)
        let detached = snapshot.sessions.filter { !$0.isAttached }
        if !attached.isEmpty {
            Section {
                ForEach(attached) { session in
                    row(session, at: reference)
                }
            } header: {
                SectionHeader("Attached")
            }
            .listRowBackground(Palette.cell)
        }
        if !detached.isEmpty {
            Section {
                ForEach(detached) { session in
                    row(session, at: reference)
                }
            } header: {
                SectionHeader("Detached")
            } footer: {
                FooterText(connectionNote)
            }
            .listRowBackground(Palette.cell)
        }
        if detached.isEmpty {
            Section {
            } footer: {
                FooterText(connectionNote)
            }
        }
    }

    /// A session's row: the session, whose tap attaches it, and Panes, which opens its pane map.
    private func row(_ session: TmuxSnapshot.Session, at reference: Date) -> some View {
        HStack(spacing: 8) {
            attachButton(session, at: reference)
            Button {
                mappedSessionID = session.id
            } label: {
                Image(systemName: "rectangle.split.2x1")
                    .font(Typography.rowTitle)
                    .foregroundStyle(Palette.accentInk)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .help("Panes")
            .accessibilityLabel("Panes")
            .accessibilityValue(TmuxBrowserDisplay.shown(session.name))
            .accessibilityHint("Shows the panes of the session’s windows.")
            .accessibilityInputLabels(["Panes", "Panes of \(TmuxBrowserDisplay.shown(session.name))"])
            .accessibilityIdentifier("tmux-panes")
        }
    }

    private func attachButton(_ session: TmuxSnapshot.Session, at reference: Date) -> some View {
        let chosen = TmuxChosenSession(name: session.name)
        let isShownInTab = chosen.map { tabs?.tabs.tab(of: browser.host.id, showing: $0) != nil } ?? false
        return Button {
            if let chosen { attach(chosen) }
        } label: {
            TmuxSessionRow(
                session: session, reference: reference, isShownInTab: isShownInTab, canAttach: chosen != nil)
        }
        .buttonStyle(.plain)
        .disabled(chosen == nil)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TmuxBrowserDisplay.shown(session.name))
        .accessibilityValue(TmuxBrowserDisplay.spokenValue(session, isShownInTab: isShownInTab))
        .accessibilityHint(TmuxBrowserDisplay.hint(isShownInTab: isShownInTab, canAttach: chosen != nil))
        .accessibilityAddTraits(.isButton)
        // The windows and times on request, so that a swipe from row to row stays short.
        .accessibilityCustomContent("Windows", TmuxBrowserDisplay.spokenWindows(session))
        .accessibilityCustomContent(
            "Last activity", TmuxBrowserDisplay.ago(session.lastActivity, at: reference, style: .full)
        )
        .accessibilityCustomContent("Created", TmuxBrowserDisplay.ago(session.created, at: reference, style: .full))
        // Default tmux names are numbers, which Voice Control takes as its own: "Session 0" works too.
        .accessibilityInputLabels([
            TmuxBrowserDisplay.shown(session.name), "Session \(TmuxBrowserDisplay.shown(session.name))",
            "Attach \(TmuxBrowserDisplay.shown(session.name))", "Attach",
        ])
        .accessibilityIdentifier("tmux-session")
    }

    /// Which connection the browser lists over.
    private var connectionNote: String {
        browser.usesOwnConnection
            ? "Listed over a connection of the browser’s own, which closes with it."
            : "Listed over the tab’s connection."
    }

    @ViewBuilder private var emptyState: some View {
        let host = browser.host
        switch browser.state {
        case .loading:
            ProgressView("Listing the tmux sessions…")
        case .connecting:
            ProgressView("Connecting to \(host.name)…")
        case .listed(let snapshot) where snapshot.sessions.isEmpty:
            let session = TmuxBrowserDisplay.hostSession(of: host)
            EmptyStateView(
                title: "No tmux Sessions", systemImage: "rectangle.stack",
                description: "No tmux server runs on \(host.name), so it has no sessions."
            ) {
                Button("Start \(session.name)") { attach(session) }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .accentFill()
                    .accessibilityHint("Starts the tmux session \(session.name) in a new tab.")
            }
        case .listed:
            EmptyView()
        case .missing:
            EmptyStateView(
                title: "tmux Isn’t Installed", systemImage: "terminal",
                description: "Shello didn’t find tmux on \(host.name).")
        case .tooOld(let version):
            EmptyStateView(
                title: "tmux Is Too Old", systemImage: "clock.arrow.circlepath",
                description: TmuxBrowserDisplay.tooOld(version, host: host))
        case .failed(let reason):
            EmptyStateView(
                title: "Couldn’t List the tmux Sessions", systemImage: "exclamationmark.triangle",
                description: reason
            ) {
                Button("Try Again") { Task { await browser.refresh() } }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
            }
        }
    }
}

/// A session's row: its name with symbols for the activity and bell in its windows, whether clients
/// are attached, its windows and times, and Attach. At the accessibility text sizes, Attach goes
/// under the rest. VoiceOver reads the row as one element (`TmuxBrowserView`).
private struct TmuxSessionRow: View {
    let session: TmuxSnapshot.Session
    let reference: Date
    /// Whether a tab of this window shows the session, which the row says as VoiceOver does.
    let isShownInTab: Bool
    /// Whether the session can be attached: Attach shows only then.
    let canAttach: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout =
            dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
        layout {
            VStack(alignment: .leading, spacing: 4) {
                title
                Text(TmuxBrowserDisplay.clients(session) + (isShownInTab ? " · open in a tab here" : ""))
                    .font(Typography.footnote)
                    .foregroundStyle(session.isAttached ? Palette.accentInk : Palette.textSecondary)
                Text(TmuxBrowserDisplay.summary(session, at: reference))
                    .font(Typography.dataCaption)
                    .foregroundStyle(Palette.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                if !session.windows.isEmpty {
                    FlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
                        ForEach(session.windows) { window in
                            TmuxWindowChip(window: window)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            if canAttach {
                Text("Attach")
                    .font(Typography.chip)
                    .foregroundStyle(Palette.onAccent)
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 14)
                    .frame(minHeight: 32)
                    .background(Palette.accent, in: .capsule)
            }
        }
        .padding(.vertical, 6)
        .frame(minHeight: 44)
        .contentShape(.rect)
    }

    private var title: some View {
        let flags = TmuxBrowserDisplay.flags(session)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(TmuxBrowserDisplay.shown(session.name))
                .font(Typography.rowTitle)
                .foregroundStyle(Palette.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            if flags.bell {
                Image(systemName: "bell.fill")
                    .foregroundStyle(Palette.accentInk)
            }
            if flags.activity {
                Image(systemName: "waveform")
                    .foregroundStyle(Palette.accentInk)
            }
        }
    }
}

/// One window of a session: its index and name with tmux's marks, `*` for the current window, `#`
/// for activity and `!` for the bell, and a symbol for each flag. The current window has a border
/// too.
private struct TmuxWindowChip: View {
    let window: TmuxSnapshot.Window

    var body: some View {
        HStack(spacing: 4) {
            Text(TmuxBrowserDisplay.window(window))
                .font(Typography.dataCaption)
                .foregroundStyle(Palette.textPrimary)
            if window.hasBell {
                Image(systemName: "bell.fill")
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.accentInk)
            }
            if window.hasActivity {
                Image(systemName: "waveform")
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.accentInk)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(Palette.tile, in: .rect(cornerRadius: 6))
        .overlay {
            if window.isActive {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Palette.accentInk, lineWidth: 1)
            }
        }
    }
}
