import Foundation

/// The tabs a window has open, as Restore recreates them after Shello was terminated (GLOSSARY:
/// Restore): the host of each tab, in the tabs' order, the tmux session of each tab attached from
/// the tmux browser, and which tab is selected. Nothing else: not what the terminals showed, which
/// goes with Shello, and nothing secret.
public struct RememberedTabs: Hashable, Sendable, Codable {
    /// The host of each tab, in the tabs' order. A host can have several tabs.
    public let hostIDs: [Host.ID]
    /// The tmux session each tab attaches as its own, chosen in the tmux browser, in the same order:
    /// nil for a tab that attaches its host's tmux session, if any.
    public let tmuxSessions: [TmuxChosenSession?]
    /// The selected tab's place among them, or nil if none is selected.
    public let selectedIndex: Int?

    /// Tabs of the hosts `hostIDs`, in their order, with the tmux sessions `tmuxSessions` of the
    /// first ones, the one at `selectedIndex` selected. A place that is not one of theirs selects
    /// none.
    public init(hostIDs: [Host.ID], tmuxSessions: [TmuxChosenSession?] = [], selectedIndex: Int?) {
        self.hostIDs = hostIDs
        self.tmuxSessions = hostIDs.indices.map { tmuxSessions.indices.contains($0) ? tmuxSessions[$0] : nil }
        self.selectedIndex = selectedIndex.flatMap { hostIDs.indices.contains($0) ? $0 : nil }
    }

    /// No tabs: a window whose last tab was closed restores nothing.
    public static let empty = RememberedTabs(hostIDs: [], selectedIndex: nil)

    public var isEmpty: Bool { hostIDs.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case hostIDs, tmuxSessions, selectedIndex
    }

    /// Reads what any version of Shello wrote: one before the tmux browser wrote no tmux sessions,
    /// and its tabs restore to their hosts' own.
    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let names = try container.decodeIfPresent([String?].self, forKey: .tmuxSessions) ?? []
        self.init(
            hostIDs: try container.decode([Host.ID].self, forKey: .hostIDs),
            tmuxSessions: names.map { $0.flatMap(TmuxChosenSession.init(name:)) },
            selectedIndex: try container.decodeIfPresent(Int.self, forKey: .selectedIndex))
    }

    /// Writes the tmux sessions only when a tab has one, so that tabs without are written as before
    /// the tmux browser, and any version of Shello reads them.
    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(hostIDs, forKey: .hostIDs)
        if tmuxSessions.contains(where: { $0 != nil }) {
            try container.encode(tmuxSessions.map { $0?.name }, forKey: .tmuxSessions)
        }
        try container.encodeIfPresent(selectedIndex, forKey: .selectedIndex)
    }
}
