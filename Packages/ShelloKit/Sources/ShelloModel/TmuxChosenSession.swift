/// A tmux session chosen in the tmux browser (GLOSSARY), which a tab attaches as its own instead of
/// its host's (README section 8): on its first connection, on each reconnect and after Restore. It
/// is known by its name as tmux lists it, which stays when tmux's identifier for it does not, as
/// when the server restarted, and a session gone meanwhile starts anew under it, as auto-attach
/// starts the host's.
public struct TmuxChosenSession: Hashable, Sendable, CustomStringConvertible {
    /// The name as tmux lists it.
    public let name: String

    /// The session named `name` as tmux lists it; nil for an empty name, which no session has.
    public init?(name: String) {
        guard !name.isEmpty else { return nil }
        self.name = name
    }

    /// The session `name`, such as the host's own, which auto-attach would attach.
    public init(_ name: TmuxSessionName) {
        self.name = name.rawValue
    }

    public var description: String { name }
}
