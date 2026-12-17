import ShelloTmux
import Testing

@testable import ShelloFeatures

/// What the pane map says about panes (`TmuxPaneMapDisplay`): where each is in its window in words,
/// whether it is active, and its command as data, for VoiceOver as on screen (README section 16).
struct TmuxPaneMapDisplayTests {
    nonisolated static let layout = TmuxSnapshot.Layout(columns: 80, rows: 24, isZoomed: false)

    nonisolated static func pane(
        _ index: Int, left: Int, top: Int, columns: Int, rows: Int, isActive: Bool = false, command: String = "zsh"
    ) -> TmuxSnapshot.Pane {
        TmuxSnapshot.Pane(
            id: "%\(index)", index: index, left: left, top: top, columns: columns, rows: rows, isActive: isActive,
            command: command)
    }

    /// The window that tmux 3.4, 3.7c and 3.8 listed in TmuxPaneMapTests: one pane on the left, two
    /// on the right.
    static let split = TmuxSnapshot.Window(
        id: "@0", index: 0, name: "split", isActive: true, hasActivity: false, hasBell: false, layout: layout,
        panes: [
            pane(0, left: 0, top: 0, columns: 40, rows: 24, isActive: true, command: "nvim"),
            pane(1, left: 41, top: 0, columns: 39, rows: 12),
            pane(2, left: 41, top: 13, columns: 39, rows: 11, command: "htop"),
        ])

    @Test func panesAreReadWithTheirIndexCommandPlaceAndWhetherActive() {
        #expect(
            Self.split.panes.map { TmuxPaneMapDisplay.spokenPane($0, in: Self.split) } == [
                "Pane 0, nvim, left half, active", "Pane 1, zsh, top right quarter",
                "Pane 2, htop, bottom right quarter",
            ])
    }

    @Test(arguments: [
        (pane(0, left: 0, top: 0, columns: 80, rows: 24), "whole window"),
        (pane(0, left: 0, top: 0, columns: 80, rows: 12), "top half"),
        (pane(0, left: 0, top: 13, columns: 80, rows: 11), "bottom half"),
        (pane(0, left: 41, top: 0, columns: 39, rows: 24), "right half"),
        (pane(0, left: 0, top: 0, columns: 26, rows: 24), "left third"),
        (pane(0, left: 27, top: 0, columns: 26, rows: 24), "middle third"),
        (pane(0, left: 54, top: 0, columns: 26, rows: 24), "right third"),
        (pane(0, left: 0, top: 0, columns: 10, rows: 24), "left"),
        (pane(0, left: 27, top: 8, columns: 26, rows: 8), "middle"),
        (pane(0, left: 0, top: 0, columns: 40, rows: 8), "top left"),
    ])
    func placeIsSaidInWords(_ pane: TmuxSnapshot.Pane, _ place: String) {
        #expect(TmuxPaneMapDisplay.place(of: pane, in: Self.layout) == place)
    }

    @Test func zoomedWindowSaysWhichPaneFillsIt() {
        let zoomed = TmuxSnapshot.Window(
            id: "@1", index: 1, name: "zoomed", isActive: false, hasActivity: false, hasBell: false,
            layout: TmuxSnapshot.Layout(columns: 80, rows: 24, isZoomed: true),
            panes: [
                Self.pane(0, left: 0, top: 0, columns: 80, rows: 12),
                Self.pane(1, left: 0, top: 0, columns: 80, rows: 24, isActive: true),
            ])

        #expect(TmuxPaneMapDisplay.zoomed(zoomed) == "Zoomed: pane 1 fills the window.")
        #expect(
            zoomed.shownPanes.map { TmuxPaneMapDisplay.spokenPane($0, in: zoomed) } == [
                "Pane 1, zsh, zoomed, whole window, active"
            ])
        #expect(TmuxPaneMapDisplay.zoomed(Self.split) == nil)
    }

    /// A program chooses its own name: control characters and bidirectional overrides are left out,
    /// and a name with nothing left is "Unnamed".
    @Test func commandIsShownAsData() {
        #expect(
            TmuxPaneMapDisplay.command(Self.pane(0, left: 0, top: 0, columns: 1, rows: 1, command: "a\u{1B}[31mb\tc"))
                == "a[31mbc")
        #expect(
            TmuxPaneMapDisplay.command(Self.pane(0, left: 0, top: 0, columns: 1, rows: 1, command: "\u{202E}vim"))
                == "vim")
        #expect(
            TmuxPaneMapDisplay.command(Self.pane(0, left: 0, top: 0, columns: 1, rows: 1, command: "")) == "Unnamed")
        #expect(TmuxPaneMapDisplay.label(Self.split.panes[0]) == "0 \u{2068}nvim\u{2069}")
    }

    @Test func gonePaneSaysNothingWasSelected() {
        #expect(
            TmuxPaneMapDisplay.gone(Self.split.panes[2], in: Self.split)
                == "Pane 2 of window 0 closed or moved, so Shello selected nothing. The map now shows what the server has."
        )
    }

    /// The map draws the panes only where each is a tap target, 44 points a side; else they are listed.
    @Test func mapDrawsPanesOnlyWhereEachIsATapTarget() {
        let layout = TmuxPaneMapLayout(columns: 80, rows: 24)
        let halves = [
            TmuxPaneFrame.Value(left: 0, top: 0, columns: 40, rows: 24),
            TmuxPaneFrame.Value(left: 41, top: 0, columns: 39, rows: 24),
        ]
        let statusLine = halves + [TmuxPaneFrame.Value(left: 0, top: 22, columns: 80, rows: 2)]

        #expect(layout.fits(halves, width: 350))
        #expect(!layout.fits(halves, width: 60))
        #expect(!layout.fits(statusLine, width: 350))
    }
}
