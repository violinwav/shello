import Foundation
import Testing

@testable import ShelloModel

/// The tabs Restore remembers (`RememberedTabs`), as the file keeps them: tabs without a tmux
/// session of their own are written as before the tmux browser, and what an earlier version wrote
/// still reads, its tabs restoring to their hosts' own sessions.
struct RememberedTabsTests {
    let nas = UUID(uuidString: "6F1C7A52-0D3E-4C59-9A8B-1D2E3F405162")!
    let web = UUID(uuidString: "0A1B2C3D-4E5F-4061-8273-8495A6B7C8D9")!

    @Test func whatAnEarlierVersionWroteReadsWithoutSessions() throws {
        let written = Data(#"{"hostIDs":["\#(nas)","\#(web)"],"selectedIndex":1}"#.utf8)

        let tabs = try JSONDecoder().decode(RememberedTabs.self, from: written)

        #expect(tabs == RememberedTabs(hostIDs: [nas, web], selectedIndex: 1))
        #expect(tabs.tmuxSessions == [nil, nil])
    }

    @Test func tabsWithoutSessionsAreWrittenAsBefore() throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys

        let written = try encoder.encode(RememberedTabs(hostIDs: [nas, web], selectedIndex: 0))

        #expect(String(decoding: written, as: UTF8.self) == #"{"hostIDs":["\#(nas)","\#(web)"],"selectedIndex":0}"#)
    }

    @Test func sessionsAreWrittenAndReadBack() throws {
        let deploy = try #require(TmuxChosenSession(name: "it's \"q\"; $(id) zürich"))
        let tabs = RememberedTabs(hostIDs: [nas, web], tmuxSessions: [nil, deploy], selectedIndex: 1)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys

        let written = try encoder.encode(tabs)

        #expect(String(decoding: written, as: UTF8.self).contains(#""tmuxSessions":[null,"#))
        #expect(try JSONDecoder().decode(RememberedTabs.self, from: written) == tabs)
    }

    /// Sessions are kept one for each tab: missing ones are none, extra ones go, and an empty name
    /// is none.
    @Test func sessionsAreOneForEachTab() throws {
        let deploy = try #require(TmuxChosenSession(name: "deploy"))

        #expect(
            RememberedTabs(hostIDs: [nas, web], tmuxSessions: [deploy], selectedIndex: nil).tmuxSessions == [
                deploy, nil,
            ])
        #expect(RememberedTabs(hostIDs: [nas], tmuxSessions: [nil, deploy], selectedIndex: nil).tmuxSessions == [nil])
        let written = Data(#"{"hostIDs":["\#(nas)","\#(web)"],"tmuxSessions":["",null,"deploy"]}"#.utf8)
        #expect(try JSONDecoder().decode(RememberedTabs.self, from: written).tmuxSessions == [nil, nil])
    }

    @Test func chosenSessionHasAName() throws {
        #expect(TmuxChosenSession(name: "") == nil)
        #expect(TmuxChosenSession(name: " ")?.name == " ")
        #expect(TmuxChosenSession(try #require(TmuxSessionName("main"))).name == "main")
    }
}
