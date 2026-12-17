import ShelloTmux

/// What the pane map (GLOSSARY) says about a window's panes, on screen and to VoiceOver (README
/// sections 8 and 16): each pane's index, its current command, where it is in the window in words,
/// and whether it is the active one, which the map also marks by more than colour.
enum TmuxPaneMapDisplay {
    /// A pane's command as the map shows it: as `TmuxBrowserDisplay.shown(_:)` shows a name, without
    /// control characters, which a program could give itself; "Unnamed" if nothing is left.
    static func command(_ pane: TmuxSnapshot.Pane) -> String {
        let printable = String(String.UnicodeScalarView(pane.command.unicodeScalars.filter { !isControl($0) }))
        return TmuxBrowserDisplay.shown(printable)
    }

    private static func isControl(_ scalar: Unicode.Scalar) -> Bool {
        scalar.value < 0x20 || (0x7F...0x9F).contains(scalar.value)
    }

    /// A pane's label on the map: "2 nvim".
    static func label(_ pane: TmuxSnapshot.Pane) -> String {
        "\(pane.index) \(TmuxBrowserDisplay.isolated(command(pane)))"
    }

    /// A pane as VoiceOver reads it: "Pane 2, nvim, left half, active".
    static func spokenPane(_ pane: TmuxSnapshot.Pane, in window: TmuxSnapshot.Window) -> String {
        var parts = ["Pane \(pane.index)", command(pane)]
        if let layout = window.layout {
            parts.append(window.layout?.isZoomed == true ? "zoomed, whole window" : place(of: pane, in: layout))
        }
        if pane.isActive { parts.append("active") }
        return parts.joined(separator: ", ")
    }

    /// Where `pane` is in a window of `layout`'s size, in words: "whole window", "left half", "top
    /// right quarter", "bottom third", "middle". tmux draws a one-cell border between panes, which
    /// counts to neither side.
    static func place(of pane: TmuxSnapshot.Pane, in layout: TmuxSnapshot.Layout) -> String {
        let horizontal = side(start: pane.left, length: pane.columns, of: layout.columns, ("left", "right"))
        let vertical = side(start: pane.top, length: pane.rows, of: layout.rows, ("top", "bottom"))
        switch (vertical, horizontal) {
        case (nil, nil):
            return "whole window"
        case (nil, let along?), (let along?, nil):
            return [along.side ?? "middle", along.share].compactMap(\.self).joined(separator: " ")
        case (let vertical?, let horizontal?):
            let sides = [vertical.side, horizontal.side].compactMap(\.self)
            let isQuarter = vertical.share == "half" && horizontal.share == "half"
            return (sides.isEmpty ? ["middle"] : sides + (isQuarter ? ["quarter"] : [])).joined(separator: " ")
        }
    }

    /// Where a pane is along one side of the window: nil when it spans the whole side; else which end
    /// it is at ("left", "right", or nil for the middle) and its share of the side ("half", "third",
    /// or nil).
    private static func side(start: Int, length: Int, of total: Int, _ ends: (String, String))
        -> (side: String?, share: String?)?
    {
        guard total > 0, length + 1 < total else { return nil }
        let fraction = Double(length + 1) / Double(total)
        let center = (Double(start) + Double(length) / 2) / Double(total)
        let side: String? = center < 0.4 ? ends.0 : center > 0.6 ? ends.1 : nil
        let share: String? =
            switch fraction {
            case 0.4...0.6: "half"
            case 0.28..<0.4: "third"
            default: nil
            }
        return (side, share)
    }

    /// The window shown on the map's tabs: "1:nvim", with tmux's marks for its flags, as the browser's
    /// chips show it (`TmuxBrowserDisplay.window(_:)`).
    static func tab(_ window: TmuxSnapshot.Window) -> String {
        TmuxBrowserDisplay.window(window)
    }

    /// What the map says above a zoomed window: which pane fills it.
    static func zoomed(_ window: TmuxSnapshot.Window) -> String? {
        guard window.layout?.isZoomed == true, let pane = window.shownPanes.first else { return nil }
        return "Zoomed: pane \(pane.index) fills the window."
    }

    /// What the map says when a tapped pane has gone: nothing else was selected.
    static func gone(_ pane: TmuxSnapshot.Pane, in window: TmuxSnapshot.Window) -> String {
        "Pane \(pane.index) of window \(window.index) closed or moved, so Shello selected nothing. "
            + "The map now shows what the server has."
    }
}
