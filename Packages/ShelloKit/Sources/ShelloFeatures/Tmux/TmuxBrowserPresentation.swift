import ShelloCore
import ShelloModel
import ShelloTmux
import SwiftUI

/// What opens the tmux browser of a host from the host list or its details: the host, and its route
/// as it is saved now, if Shello connects along it.
struct TmuxBrowserRequest: Identifiable {
    let host: Host
    let route: Route?

    var id: Host.ID { host.id }
}

extension View {
    /// Shows the tmux browser (README section 8) of the host `request` names, in a sheet, while it is
    /// set; Attach there puts the sheet away, then shows the session in a tab of the window. When no
    /// tab of the window is connected to the host, the browser makes a connection of its own: if its
    /// route's first host is on the local network, the Local Network sheet explains iOS's question
    /// first, as Connect does (README section 3).
    func tmuxBrowserSheet(_ request: Binding<TmuxBrowserRequest?>) -> some View {
        modifier(TmuxBrowserPresentation(request: request))
    }
}

/// `View.tmuxBrowserSheet(_:)`.
private struct TmuxBrowserPresentation: ViewModifier {
    @Binding var request: TmuxBrowserRequest?
    @Environment(TerminalTabsModel.self) private var tabs: TerminalTabsModel?
    @Environment(\.localNetworkNotice) private var localNetworkNotice
    /// The host whose browser shows.
    @State private var browsed: Browsed?
    /// The host whose Local Network question the sheet explains, before its browser shows.
    @State private var explained: Browsed?
    /// The browser to show once the Local Network sheet has gone.
    @State private var browsesAfterExplanation: Browsed?
    /// The session to attach once the browser has gone: one presentation at a time.
    @State private var attachesAfterBrowser: (session: TmuxChosenSession, host: Host)?

    private struct Browsed: Identifiable {
        let host: Host
        let reason: LocalNetworkReason?

        var id: Host.ID { host.id }
    }

    func body(content: Content) -> some View {
        content
            .onChange(of: request?.id) {
                guard let request else { return }
                self.request = nil
                open(request)
            }
            .sheet(item: $explained, onDismiss: explanationDismissed) { item in
                if let reason = item.reason {
                    LocalNetworkSheet(reason: reason, host: item.host) {
                        localNetworkNotice?.markExplained()
                        browsesAfterExplanation = item
                        explained = nil
                    } cancel: {
                        explained = nil
                    }
                }
            }
            .sheet(item: $browsed, onDismiss: browserDismissed) { item in
                if let tabs {
                    NavigationStack {
                        TmuxBrowserView(
                            browser: tabs.tmuxBrowser(for: item.host),
                            attach: { session in
                                attachesAfterBrowser = (session, item.host)
                                browsed = nil
                            },
                            close: { browsed = nil })
                    }
                }
            }
    }

    /// The Local Network sheet went: the browser shows, if the user went on.
    private func explanationDismissed() {
        browsed = browsesAfterExplanation
        browsesAfterExplanation = nil
    }

    /// The browser went: the session chosen in it, if any, shows in a tab.
    private func browserDismissed() {
        if let attach = attachesAfterBrowser {
            tabs?.attach(attach.session, of: attach.host)
        }
        attachesAfterBrowser = nil
    }

    /// Shows the browser of the request's host, after the Local Network sheet if the browser would
    /// connect to the local network first.
    private func open(_ request: TmuxBrowserRequest) {
        let hasTab = tabs?.tabs.tabs.contains { $0.host.id == request.host.id && $0.hiddenChannels != nil } ?? false
        if !hasTab, let route = request.route,
            case .server(let firstHop)? = localNetworkNotice?.reason(connectingAlong: route)
        {
            explained = Browsed(host: request.host, reason: .server(firstHop))
        } else {
            browsed = Browsed(host: request.host, reason: nil)
        }
    }
}
