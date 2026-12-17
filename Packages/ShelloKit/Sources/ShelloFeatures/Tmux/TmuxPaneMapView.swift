import ShelloCore
import ShelloModel
import ShelloTmux
import SwiftUI

/// The pane map (GLOSSARY, README section 8) of one tmux session: its windows as tabs, and the panes
/// of the window picked there drawn to scale inside its outline, each labelled with its index and
/// current command, the active one marked. A zoomed window shows its zoomed pane, and says so. The
/// panes' text is left out: drawing it would take `capture-pane` on every listing.
///
/// A tap on a pane selects its window and pane on the server, by their identifiers, then attaches
/// the session as the browser's rows do: in a new tab, or the tab that shows it already. A pane gone
/// by then gets a message, and nothing else is selected.
///
/// The tmux actions (README section 8) on its windows and panes are in each window tab's and pane's
/// context menu and VoiceOver actions, and in the toolbar at the bottom, for the window shown and
/// the pane chosen there, tmux's active one until another is chosen: select without attaching,
/// split right or down, new window, rename and kill, which asks first (`TmuxActions`).
///
/// It lists with the browser, every few seconds while it shows and Shello is in front. VoiceOver
/// reads each pane as one element, in tmux's order, with the tap as its action. At the accessibility
/// text sizes the panes are a list, which stays readable where the drawing would not.
struct TmuxPaneMapView: View {
    let browser: TmuxBrowser
    /// tmux's identifier of the session whose panes the map shows.
    let sessionID: String
    /// Attaches the chosen session, once the caller has put the browser away.
    let attach: (TmuxChosenSession) -> Void
    @Environment(TerminalTabsModel.self) private var tabs: TerminalTabsModel?
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    /// The window whose panes the map shows: tmux's current window until the user picks another.
    @State private var pickedWindowID: String?
    /// Whether a tap is being carried out on the server.
    @State private var isSelecting = false
    /// Why a tap selected nothing, while the alert says so.
    @State private var problem: Problem?
    /// The width the map has, once known: the panes are listed where some would be drawn smaller
    /// than a tap target.
    @State private var width: CGFloat?
    /// The pane the toolbar's actions act on: tmux's active pane of the shown window until the user
    /// chooses another.
    @State private var pickedPaneID: String?
    /// The actions on the windows and panes.
    @State private var actions: TmuxActions

    init(browser: TmuxBrowser, sessionID: String, attach: @escaping (TmuxChosenSession) -> Void) {
        self.browser = browser
        self.sessionID = sessionID
        self.attach = attach
        _actions = State(initialValue: TmuxActions(browser: browser))
    }

    private struct Problem: Identifiable {
        let title: String
        let message: String

        var id: String { title + message }
    }

    var body: some View {
        content
            .font(Typography.body)
            .background(Palette.ground)
            .navigationTitle(session.map { TmuxBrowserDisplay.shown($0.name) } ?? "tmux")
            .navigationSubtitle("Panes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Refresh", systemImage: "arrow.clockwise") {
                        Task { await browser.refresh() }
                    }
                    .keyboardShortcut("r")
                }
                ToolbarItemGroup(placement: .bottomBar) {
                    if let session, let window = shownWindow(of: session) {
                        actionBar(window, of: session)
                    }
                }
            }
            .tmuxActions(actions, attach: attach) { made in
                // A new window, or a split's new pane: tmux makes it current, and the map shows it.
                pickedWindowID = made.window
                pickedPaneID = nil
            }
            // Lists with the browser while the map shows and Shello is in front, as the browser does.
            .task(id: scenePhase != .background) {
                guard scenePhase != .background else { return }
                await browser.run()
            }
            .alert(item: $problem) { problem in
                Alert(title: Text(problem.title), message: Text(problem.message))
            }
            // VoiceOver hears why a listing failed, and that the session ended: the browser's own
            // announcements are under the map in the navigation stack.
            .onChange(of: browser.refreshProblem) { _, problem in
                if let problem { announce(problem) }
            }
            .onChange(of: hasEnded) { _, ended in
                if ended { announce("Session ended") }
            }
    }

    /// Whether the session is no longer listed, once the browser lists.
    private var hasEnded: Bool {
        if case .listed = browser.state { session == nil } else { false }
    }

    /// The session, as last listed; nil once it has gone.
    private var session: TmuxSnapshot.Session? {
        guard case .listed(let snapshot) = browser.state else { return nil }
        return snapshot.sessions.first { $0.id == sessionID }
    }

    /// The window the map shows: the one picked, while it is there, or else tmux's current one.
    private func shownWindow(of session: TmuxSnapshot.Session) -> TmuxSnapshot.Window? {
        session.windows.first { $0.id == pickedWindowID } ?? session.windows.first(where: \.isActive)
            ?? session.windows.first
    }

    @ViewBuilder private var content: some View {
        if let session, let window = shownWindow(of: session) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let problem = browser.refreshProblem {
                        ProblemText(problem: problem)
                    }
                    windowTabs(session, shown: window)
                    if let zoomed = TmuxPaneMapDisplay.zoomed(window) {
                        Label(zoomed, systemImage: "arrow.up.left.and.arrow.down.right")
                            .font(Typography.footnote)
                            .foregroundStyle(Palette.textSecondary)
                            .accessibilityIdentifier("tmux-pane-map-zoomed")
                    }
                    panes(of: window, in: session)
                    if isSelecting {
                        ProgressView("Selecting the pane…")
                            .font(Typography.footnote)
                    } else if actions.isActing {
                        ProgressView("Asking tmux…")
                            .font(Typography.footnote)
                    }
                    FooterText(
                        "Tap a pane to select it in tmux and attach the session. Touch and hold a pane or a window, "
                            + "or use the toolbar, to split, rename or kill it. The map shows where the panes are, "
                            + "not their text.")
                }
                .padding()
                .onGeometryChange(for: CGFloat.self) {
                    $0.size.width
                } action: {
                    width = $0
                }
            }
            .refreshable { await browser.refresh() }
        } else {
            switch browser.state {
            case .loading, .connecting:
                ProgressView("Listing the panes…")
            default:
                EmptyStateView(
                    title: "Session Ended", systemImage: "rectangle.dashed",
                    description: "The tmux session is no longer running on \(browser.host.name).")
            }
        }
    }

    // MARK: - Window tabs

    private func windowTabs(_ session: TmuxSnapshot.Session, shown: TmuxSnapshot.Window) -> some View {
        FlowLayout(horizontalSpacing: 6, verticalSpacing: 6) {
            ForEach(session.windows) { window in
                let isShown = window.id == shown.id
                Button {
                    pickedWindowID = window.id
                } label: {
                    TmuxWindowTab(window: window, isShown: isShown)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(TmuxBrowserDisplay.spokenWindow(window))
                .accessibilityAddTraits(isShown ? [.isSelected] : [])
                .accessibilityHint(isShown ? "Its panes show below." : "Shows its panes.")
                .accessibilityInputLabels(
                    window.name.isEmpty
                        ? ["Window \(window.index)"]
                        : ["Window \(window.index)", TmuxBrowserDisplay.shown(window.name)]
                )
                .accessibilityIdentifier("tmux-window-tab")
                .contextMenu { windowMenu(window, of: session) }
                .accessibilityActions {
                    if canAct {
                        Button("Select Window") { actions.select(window, of: session) }
                        Button("Rename Window") { actions.askRename(window, of: session) }
                        Button("Kill Window") {
                            actions.confirmKill(window, of: session, isShownInTab: isShownInTab(session))
                        }
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Windows")
    }

    // MARK: - Panes

    @ViewBuilder private func panes(of window: TmuxSnapshot.Window, in session: TmuxSnapshot.Session) -> some View {
        let shown = window.shownPanes
        let drawn = window.layout.flatMap { layout in
            width.map {
                TmuxPaneMapLayout(columns: layout.columns, rows: layout.rows).fits(frames(of: window), width: $0 - 8)
            }
        }
        if dynamicTypeSize.isAccessibilitySize || drawn != true {
            if drawn == false && !dynamicTypeSize.isAccessibilitySize {
                Text("Some panes are too small to draw here, so they’re listed.")
                    .font(Typography.footnote)
                    .foregroundStyle(Palette.textSecondary)
            }
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { offset, pane in
                    paneButton(pane, of: window, in: session) {
                        TmuxPaneRow(
                            pane: pane, place: place(of: pane, in: window),
                            isPicked: pane.id == pickedPane(of: window)?.id)
                    }
                    .accessibilitySortPriority(Double(shown.count - offset))
                }
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Panes of window \(window.index)")
        } else if let layout = window.layout {
            TmuxPaneMapLayout(columns: layout.columns, rows: layout.rows) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { offset, pane in
                    paneButton(pane, of: window, in: session) {
                        TmuxPaneTile(pane: pane, isPicked: pane.id == pickedPane(of: window)?.id)
                    }
                    // tmux's order, whatever the places.
                    .accessibilitySortPriority(Double(shown.count - offset))
                    .layoutValue(
                        key: TmuxPaneFrame.self,
                        value: window.layout?.isZoomed == true
                            ? TmuxPaneFrame.Value(left: 0, top: 0, columns: layout.columns, rows: layout.rows)
                            : TmuxPaneFrame.Value(
                                left: pane.left, top: pane.top, columns: pane.columns, rows: pane.rows))
                }
            }
            .padding(4)
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Palette.hairline, lineWidth: 1)
            }
            .accessibilityElement(children: .contain)
            .accessibilityLabel("Panes of window \(window.index)")
        }
    }

    /// Where the map draws each pane the window shows: a zoomed pane fills the window.
    private func frames(of window: TmuxSnapshot.Window) -> [TmuxPaneFrame.Value] {
        guard let layout = window.layout else { return [] }
        return window.shownPanes.map { pane in
            layout.isZoomed
                ? TmuxPaneFrame.Value(left: 0, top: 0, columns: layout.columns, rows: layout.rows)
                : TmuxPaneFrame.Value(left: pane.left, top: pane.top, columns: pane.columns, rows: pane.rows)
        }
    }

    private func place(of pane: TmuxSnapshot.Pane, in window: TmuxSnapshot.Window) -> String? {
        guard let layout = window.layout else { return nil }
        return layout.isZoomed ? "zoomed, whole window" : TmuxPaneMapDisplay.place(of: pane, in: layout)
    }

    private func paneButton(
        _ pane: TmuxSnapshot.Pane, of window: TmuxSnapshot.Window, in session: TmuxSnapshot.Session,
        @ViewBuilder label: () -> some View
    ) -> some View {
        let chosen = TmuxChosenSession(name: session.name)
        return Button {
            Task { await select(pane, of: window, in: session) }
        } label: {
            label()
        }
        .buttonStyle(.plain)
        // Not disabled when it cannot attach, which would take its VoiceOver actions with it: its
        // hint says so, and `select` does nothing then.
        .disabled(isSelecting || actions.isActing)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(TmuxPaneMapDisplay.spokenPane(pane, in: window))
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(
            chosen == nil
                ? "Can’t be attached: tmux listed its session without a name." : "Selects it and attaches the session."
        )
        .accessibilityInputLabels(["Pane \(pane.index)", TmuxPaneMapDisplay.command(pane)])
        // In words, not as selected: tmux's active pane is another thing.
        .accessibilityValue(pane.id == pickedPane(of: window)?.id ? "Toolbar acts on it" : "")
        .accessibilityIdentifier("tmux-pane")
        .contextMenu { paneMenu(pane, of: window, in: session) }
        .accessibilityActions {
            if canAct {
                Button("Select Pane Without Attaching") { actions.select(pane, of: window, in: session) }
                Button("Split Right") { split(pane, of: window, in: session, .right) }
                Button("Split Down") { split(pane, of: window, in: session, .down) }
                Button("Kill Pane") {
                    actions.confirmKill(pane, of: window, in: session, isShownInTab: isShownInTab(session))
                }
            }
        }
    }

    // MARK: - Actions

    /// Whether tmux can be asked: the browser lists, and nothing else is being asked.
    private var canAct: Bool {
        if case .listed = browser.state { !actions.isActing && !isSelecting } else { false }
    }

    /// Whether a tab of this window shows `session`.
    private func isShownInTab(_ session: TmuxSnapshot.Session) -> Bool {
        TmuxChosenSession(name: session.name).map { tabs?.tabs.tab(of: browser.host.id, showing: $0) != nil } ?? false
    }

    /// The pane the toolbar acts on: the one chosen, while the window shows it, or else tmux's active
    /// one.
    private func pickedPane(of window: TmuxSnapshot.Window) -> TmuxSnapshot.Pane? {
        let shown = window.shownPanes
        return shown.first { $0.id == pickedPaneID } ?? shown.first(where: \.isActive) ?? shown.first
    }

    private func split(
        _ pane: TmuxSnapshot.Pane, of window: TmuxSnapshot.Window, in session: TmuxSnapshot.Session, _ split: TmuxSplit
    ) {
        actions.split(pane, of: window, in: session, split) { outcome in
            // tmux makes the new pane active: the toolbar acts on it next.
            if case .pane = outcome { pickedPaneID = nil }
        }
    }

    /// The toolbar at the bottom: the pane chosen, with its actions and a picker to choose another;
    /// the splits of that pane; and the shown window's actions.
    @ViewBuilder private func actionBar(_ window: TmuxSnapshot.Window, of session: TmuxSnapshot.Session) -> some View {
        let pane = pickedPane(of: window)
        Menu {
            Picker(
                "Pane for Actions",
                selection: Binding(get: { pickedPane(of: window)?.id }, set: { pickedPaneID = $0 })
            ) {
                ForEach(window.shownPanes) { shown in
                    Text("Pane \(shown.index) · \(TmuxPaneMapDisplay.command(shown))").tag(Optional(shown.id))
                }
            }
            if let pane {
                paneMenu(pane, of: window, in: session)
            }
        } label: {
            Label(pane.map { "Pane \($0.index)" } ?? "Pane", systemImage: "square.dashed")
        }
        .disabled(!canAct || pane == nil)
        // Named apart from the panes, whose names Voice Control would otherwise take for this menu.
        .accessibilityLabel("Pane Actions")
        .accessibilityValue(pane.map { "Pane \($0.index), \(TmuxPaneMapDisplay.command($0))" } ?? "")
        .accessibilityInputLabels(["Pane Actions", "Pane Menu"])
        .accessibilityHint("Chooses the pane the toolbar acts on, and acts on it.")
        .accessibilityIdentifier("tmux-pane-actions")
        Spacer()
        Button("Split Right", systemImage: "rectangle.split.2x1") {
            if let pane { split(pane, of: window, in: session, .right) }
        }
        .disabled(!canAct || pane == nil)
        .accessibilityValue(pane.map { "Pane \($0.index)" } ?? "")
        .keyboardShortcut("d")
        .accessibilityIdentifier("tmux-split-right")
        Button("Split Down", systemImage: "rectangle.split.1x2") {
            if let pane { split(pane, of: window, in: session, .down) }
        }
        .disabled(!canAct || pane == nil)
        .accessibilityValue(pane.map { "Pane \($0.index)" } ?? "")
        .keyboardShortcut("d", modifiers: [.command, .shift])
        .accessibilityIdentifier("tmux-split-down")
        Spacer()
        Menu {
            windowMenu(window, of: session)
        } label: {
            Label("Window \(window.index)", systemImage: "macwindow")
        }
        .disabled(!canAct)
        .accessibilityLabel("Window Actions")
        .accessibilityValue("Window \(window.index)")
        .accessibilityInputLabels(["Window Actions", "Window Menu"])
        .accessibilityIdentifier("tmux-window-actions")
    }

    /// What can be done to `pane`: select it without attaching, attach it, split it, and kill it,
    /// which asks first.
    @ViewBuilder private func paneMenu(
        _ pane: TmuxSnapshot.Pane, of window: TmuxSnapshot.Window, in session: TmuxSnapshot.Session
    ) -> some View {
        Section("Pane \(pane.index)") {
            Button("Select Without Attaching", systemImage: "checkmark.circle") {
                actions.select(pane, of: window, in: session)
            }
            Button("Select and Attach", systemImage: "terminal") {
                Task { await select(pane, of: window, in: session) }
            }
            Button("Split Right", systemImage: "rectangle.split.2x1") { split(pane, of: window, in: session, .right) }
            Button("Split Down", systemImage: "rectangle.split.1x2") { split(pane, of: window, in: session, .down) }
            Button("Kill Pane…", systemImage: "xmark.octagon", role: .destructive) {
                actions.confirmKill(pane, of: window, in: session, isShownInTab: isShownInTab(session))
            }
        }
    }

    /// What can be done to `window`: select it without attaching, make another, rename it, and kill
    /// it, which asks first.
    @ViewBuilder private func windowMenu(_ window: TmuxSnapshot.Window, of session: TmuxSnapshot.Session)
        -> some View
    {
        Section("Window \(window.index)") {
            Button("Select Without Attaching", systemImage: "checkmark.circle") {
                actions.select(window, of: session)
            }
            Button("New Window…", systemImage: "macwindow.badge.plus") { actions.askNewWindow(in: session) }
            Button("Rename Window…", systemImage: "pencil") { actions.askRename(window, of: session) }
            Button("Kill Window…", systemImage: "xmark.octagon", role: .destructive) {
                actions.confirmKill(window, of: session, isShownInTab: isShownInTab(session))
            }
        }
    }

    /// Selects `pane` on the server, then attaches the session; says why if it could not.
    private func select(
        _ pane: TmuxSnapshot.Pane, of window: TmuxSnapshot.Window, in session: TmuxSnapshot.Session
    ) async {
        guard !isSelecting, let chosen = TmuxChosenSession(name: session.name),
            let target = TmuxPaneTarget(session: session.id, window: window.id, pane: pane.id)
        else { return }
        isSelecting = true
        defer { isSelecting = false }
        announce("Selecting pane \(pane.index)…", priority: .low)
        switch await browser.select(target) {
        case .selected:
            attach(chosen)
        case .gone:
            problem = Problem(title: "Pane Closed", message: TmuxPaneMapDisplay.gone(pane, in: window))
        case .failed(let reason):
            problem = Problem(title: "Couldn’t Select the Pane", message: reason)
        }
    }
}

/// A window's tab above the map: its index and name with tmux's marks, `*` for the current window,
/// `#` for activity and `!` for the bell, a symbol for each flag, and the shown window filled and in
/// bold.
private struct TmuxWindowTab: View {
    let window: TmuxSnapshot.Window
    let isShown: Bool

    var body: some View {
        HStack(spacing: 4) {
            Text(TmuxPaneMapDisplay.tab(window))
                .font(isShown ? Typography.selectedTab : Typography.tab)
            if window.hasBell {
                Image(systemName: "bell.fill")
                    .font(Typography.footnote)
            }
            if window.hasActivity {
                Image(systemName: "waveform")
                    .font(Typography.footnote)
            }
        }
        .foregroundStyle(isShown ? Palette.ground : Palette.textPrimary)
        .padding(.horizontal, 10)
        .frame(minWidth: 44, minHeight: 44)
        .background(isShown ? Palette.textPrimary : Palette.tile, in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    window.isActive ? Palette.accentInk : Palette.hairline, lineWidth: window.isActive ? 2 : 1)
        }
        .contentShape(.rect)
    }
}

/// A pane drawn on the map: its index and command, and for the active pane a symbol and a thicker
/// border.
private struct TmuxPaneTile: View {
    let pane: TmuxSnapshot.Pane
    /// Whether the toolbar acts on the pane: a dashed outline inside its border.
    let isPicked: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Text("\(pane.index)")
                    .font(Typography.badge)
                if pane.isActive {
                    Image(systemName: "checkmark.circle.fill")
                        .font(Typography.footnote)
                        .foregroundStyle(Palette.accentInk)
                }
            }
            Text(TmuxPaneMapDisplay.command(pane))
                .font(Typography.dataCaption)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
                .truncationMode(.middle)
        }
        .foregroundStyle(Palette.textPrimary)
        .padding(6)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(pane.isActive ? Palette.cell : Palette.tile, in: .rect(cornerRadius: 6))
        .overlay {
            RoundedRectangle(cornerRadius: 6)
                .strokeBorder(
                    pane.isActive ? Palette.accentInk : Palette.statusOffline, lineWidth: pane.isActive ? 3 : 1)
        }
        .overlay {
            if isPicked {
                RoundedRectangle(cornerRadius: 4)
                    .strokeBorder(Palette.textPrimary, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                    .padding(5)
            }
        }
        .contentShape(.rect)
        .clipped()
    }
}

/// A pane as a row of the list the map becomes at the accessibility text sizes.
private struct TmuxPaneRow: View {
    let pane: TmuxSnapshot.Pane
    let place: String?
    /// Whether the toolbar acts on the pane: a dashed outline inside its border.
    let isPicked: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text("\(pane.index)")
                .font(Typography.badge)
            VStack(alignment: .leading, spacing: 2) {
                Text(TmuxPaneMapDisplay.command(pane))
                    .font(Typography.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)
                if let place {
                    Text(place)
                        .font(Typography.footnote)
                        .foregroundStyle(Palette.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if pane.isActive {
                    Label("Active", systemImage: "checkmark.circle.fill")
                        .font(Typography.footnote)
                        .foregroundStyle(Palette.accentInk)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(Palette.textPrimary)
        .padding(12)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .background(Palette.tile, in: .rect(cornerRadius: 8))
        .overlay {
            RoundedRectangle(cornerRadius: 8)
                .strokeBorder(
                    pane.isActive ? Palette.accentInk : Palette.statusOffline, lineWidth: pane.isActive ? 3 : 1)
        }
        .overlay {
            if isPicked {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(Palette.textPrimary, style: StrokeStyle(lineWidth: 2, dash: [5, 3]))
                    .padding(5)
            }
        }
        .contentShape(.rect)
    }
}

/// Where a pane is in its window, in cells, for `TmuxPaneMapLayout`.
nonisolated struct TmuxPaneFrame: LayoutValueKey {
    struct Value: Equatable {
        let left: Int
        let top: Int
        let columns: Int
        let rows: Int
    }

    static let defaultValue = Value(left: 0, top: 0, columns: 0, rows: 0)
}

/// Places panes as tmux has them in a window of `columns` by `rows` cells: the window as wide as
/// offered, a cell twice as high as it is wide, as a terminal's are, up to a height that leaves the
/// rest of the screen. A pane that reaches past the window, as one can while the window is resized,
/// is cut to it.
struct TmuxPaneMapLayout: Layout {
    let columns: Int
    let rows: Int
    /// The highest the map grows, in points.
    static let maximumHeight: CGFloat = 420
    /// The gap between panes, in points, where tmux draws a border.
    static let gap: CGFloat = 2

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 320
        return CGSize(width: width, height: cellHeight(forWidth: width) * CGFloat(max(rows, 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let cellWidth = bounds.width / CGFloat(max(columns, 1))
        let cellHeight = cellHeight(forWidth: bounds.width)
        for subview in subviews {
            let frame = subview[TmuxPaneFrame.self]
            let left = min(max(frame.left, 0), columns)
            let top = min(max(frame.top, 0), rows)
            let width = min(frame.columns, columns - left)
            let height = min(frame.rows, rows - top)
            let size = CGSize(
                width: max(CGFloat(width) * cellWidth - Self.gap, 1),
                height: max(CGFloat(height) * cellHeight - Self.gap, 1))
            subview.place(
                at: CGPoint(x: bounds.minX + CGFloat(left) * cellWidth, y: bounds.minY + CGFloat(top) * cellHeight),
                proposal: ProposedViewSize(size))
        }
    }

    /// Whether every pane at `frames` would be drawn at least `minimumSide` points wide and high, in
    /// a map `width` points wide: the smallest tap target.
    func fits(_ frames: [TmuxPaneFrame.Value], width: CGFloat, minimumSide: CGFloat = 44) -> Bool {
        let cellWidth = width / CGFloat(max(columns, 1))
        let cellHeight = cellHeight(forWidth: width)
        return frames.allSatisfy { frame in
            CGFloat(frame.columns) * cellWidth - Self.gap >= minimumSide
                && CGFloat(frame.rows) * cellHeight - Self.gap >= minimumSide
        }
    }

    private func cellHeight(forWidth width: CGFloat) -> CGFloat {
        let cellWidth = width / CGFloat(max(columns, 1))
        return min(cellWidth * 2, Self.maximumHeight / CGFloat(max(rows, 1)))
    }
}
