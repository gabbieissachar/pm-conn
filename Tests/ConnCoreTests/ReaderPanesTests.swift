// Which conversation a live pane runs, read from the reader's glance feed, for a pane Herdr names no session for (`ReaderPanes`, `ReaderTarget`). For example
// a Claude session under ~/.claude-personal-2, whose settings have no Herdr hook, so Herdr reports `agent: claude` and no `agent_session`; Cmd+K in Watch said the
// agent "has no conversation in the reader" while the reader had the conversation and knew its pane. Every id here is invented.
import Testing
import Foundation
@testable import ConnCore

@Suite("A live pane's conversation from the glance feed") struct ReaderPanesTests {
    private let a = "11111111-aaaa-4bbb-8ccc-000000000001"
    private let aOlder = "11111111-aaaa-4bbb-8ccc-0000000000f1"
    private let b = "22222222-aaaa-4bbb-8ccc-000000000002"
    private let c = "33333333-aaaa-4bbb-8ccc-000000000003"

    private func feed(_ records: [[String: Any]]) -> Data {
        try! JSONSerialization.data(withJSONObject: ["as_of": 1, "version": 1, "conversations": records])
    }

    private func record(_ id: String, ids: [String]? = nil, label: String?, herdr: String? = "demo", live: Bool = true) -> [String: Any] {
        var pane: [String: Any] = ["live": live]
        if let label = label { pane["label"] = label }
        if let herdr = herdr { pane["herdr"] = herdr }
        return ["id": id, "ids": ids ?? [id], "home": "main", "where": "", "last": 1.0, "open_asks": 0, "pane": pane]
    }

    @Test func aLivePaneWithAnameAndAHerdrSessionIsKnownByThem() {
        let panes = ReaderPanes.parse(feed([record(a, ids: [aOlder, a], label: "notebook-dev")]))
        #expect(panes.session(label: "notebook-dev", herdr: "demo") == a, "the newest id of the conversation is what the reader opens")
        #expect(panes.conversation(label: "notebook-dev", herdr: "demo")?.ids == [aOlder, a])
    }

    @Test func aClosedPaneAMissingPaneOrAnIncompleteOneNamesNobody() {
        let closed = record(a, label: "gone", live: false)
        let noPane: [String: Any] = ["id": b, "ids": [b], "pane": NSNull()]
        let noLabel = record(c, label: nil)
        let emptyLabel = record("44444444-aaaa-4bbb-8ccc-000000000004", label: "")
        let noHerdr = record("55555555-aaaa-4bbb-8ccc-000000000005", label: "somewhere", herdr: nil)
        let badID = record("../etc", label: "badid")
        let panes = ReaderPanes.parse(feed([closed, noPane, noLabel, emptyLabel, noHerdr, badID]))
        #expect(panes.live.isEmpty, "\(panes.live)")
        #expect(panes.session(label: "gone", herdr: "demo") == nil)
    }

    @Test func aNameTwoLiveConversationsCarryTellsNothing() {
        let panes = ReaderPanes.parse(feed([record(a, label: "fm-session"), record(b, label: "fm-session"), record(c, label: "notebook-dev")]))
        #expect(panes.session(label: "fm-session", herdr: "demo") == nil, "two live conversations share the name: which one the pane runs is not known")
        #expect(panes.session(label: "notebook-dev", herdr: "demo") == c)
    }

    @Test func theSameNameInAnotherHerdrSessionOrOnAClosedPaneDoesNotCount() {
        let panes = ReaderPanes.parse(feed([record(a, label: "notebook-dev", herdr: "work"), record(b, label: "notebook-dev", herdr: "demo"), record(c, label: "notebook-dev", herdr: "demo", live: false)]))
        #expect(panes.session(label: "notebook-dev", herdr: "demo") == b)
        #expect(panes.session(label: "notebook-dev", herdr: "work") == a)
        #expect(panes.session(label: "notebook-dev", herdr: "other") == nil)
    }

    @Test func aPaneIsFoundFromAnyIdOfItsConversationAndFromTheFirstEightCharacters() {
        let panes = ReaderPanes.parse(feed([record(a, ids: [aOlder, a], label: "notebook-dev"), record(b, label: "other")]))
        for session in [a, aOlder, String(a.prefix(8))] {
            let pane = panes.pane(runningSession: session)
            #expect(pane?.label == "notebook-dev" && pane?.herdr == "demo", "\(session)")
        }
        #expect(panes.pane(runningSession: "99999999-aaaa-4bbb-8ccc-000000000009") == nil)
        #expect(panes.pane(runningSession: "") == nil)
        #expect(panes.pane(runningSession: "1111") == nil, "a short address never matches")
    }

    @Test func anIdThatBelongsToTwoLiveConversationsNamesNoPane() {
        let panes = ReaderPanes.parse(feed([record(a, ids: [aOlder, a], label: "one"), record(b, ids: [aOlder, b], label: "two")]))
        #expect(panes.pane(runningSession: aOlder) == nil)
        #expect(panes.pane(runningSession: a)?.label == "one")
    }

    @Test func aFileThatIsNotAFeedGivesNoPanes() {
        #expect(ReaderPanes.parse(Data("not json".utf8)).live.isEmpty)
        #expect(ReaderPanes.parse(Data("{\"conversations\": 3}".utf8)).live.isEmpty)
        #expect(ReaderPanes.parse(Data()).live.isEmpty)
    }

    @Test func theTargetTakesHerdrFirstThenTheAskThenTheFeed() {
        #expect(ReaderTarget.session(herdr: a, ask: b, feed: c) == a)
        #expect(ReaderTarget.session(herdr: nil, ask: b, feed: c) == b)
        #expect(ReaderTarget.session(herdr: nil, ask: nil, feed: c) == c)
        #expect(ReaderTarget.session(herdr: nil, ask: nil, feed: nil) == nil)
        #expect(ReaderTarget.session(herdr: nil, ask: nil) == nil, "without a feed an agent with no session still has no conversation")
        #expect(ReaderTarget.session(herdr: nil, ask: nil, feed: "../etc") == nil, "an id the reader would not follow is refused from the feed too")
    }

    /// The report, end to end through Conn's own pieces: Herdr's snapshot for the pane has no `agent_session` (so `sessionID` is nil and the target is nil), and the feed gives the conversation.
    @Test func anAgentHerdrNamesNoSessionForTakesItsConversationFromTheFeed() throws {
        let snapshot: [String: Any] = ["result": ["type": "session_snapshot", "snapshot": [
            "panes": [["pane_id": "wJP:p5", "tab_id": "wJP:t4", "workspace_id": "wJP"]],
            "tabs": [["tab_id": "wJP:t4", "workspace_id": "wJP", "label": "notebook-dev", "number": 4, "agent_status": "done", "pane_count": 1]],
            "agents": [["pane_id": "wJP:p5", "tab_id": "wJP:t4", "workspace_id": "wJP", "agent": "claude", "agent_status": "done", "cwd": "/fixture/conn"]],
        ]]]
        let snap = try #require(Snapshot(response: snapshot))
        let agent = try #require(snap.agent("wJP:p5"))
        #expect(agent.sessionID == nil && agent.name == "notebook-dev", "Herdr names no session for a pane under a config folder with no Herdr hook")
        #expect(ReaderTarget.session(herdr: agent.sessionID, ask: nil) == nil, "this is what Watch answered before: no conversation in the reader")
        let panes = ReaderPanes.parse(feed([record(a, ids: [aOlder, a], label: "notebook-dev"), record(b, label: "someone-else")]))
        #expect(ReaderTarget.session(herdr: agent.sessionID, ask: nil, feed: panes.session(label: agent.name, herdr: "demo")) == a)
    }
}
