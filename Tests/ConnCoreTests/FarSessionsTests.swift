import Testing
import ConnCore

private let sigma = MachineID("sigma")!
private let mbp = MachineID("mbp")!
private let before = "11111111-0000-4000-8000-000000000001"
private let after = "22222222-0000-4000-8000-000000000002"

@Suite("Far sessions: the conversations of other machines the reader lists") struct FarSessionsTests {
    private let list = FarSessions([FarSessions.Conversation(machine: sigma, ids: [after, before], pane: "scout")])

    @Test func aListedSessionIsHeldForItsOwnMachineOnly() {
        #expect(list.holds(after, on: sigma))
        #expect(!list.holds(after, on: mbp))
        #expect(list.conversation(after)?.machine == sigma)
    }

    @Test func theIdFromBeforeAClearIsTheSameConversation() {
        #expect(list.holds(before, on: sigma))
        #expect(list.conversation(before) == list.conversation(after))
    }

    @Test func theFirstEightCharactersNameItAsTheReaderAddressDoesAndNoOtherLength() {
        #expect(list.holds("11111111", on: sigma))
        #expect(!list.holds("1111111", on: sigma))
        #expect(!list.holds("11111111-0000", on: sigma))
    }

    @Test func nothingIsHeldThatTheListDoesNotName() {
        #expect(!list.holds("33333333-0000-4000-8000-000000000003", on: sigma))
        #expect(!list.holds("", on: sigma))
        #expect(!FarSessions().holds(after, on: sigma))
        #expect(FarSessions().conversation(after) == nil)
    }

    @Test func anEmptyPaneNameIsNoName() {
        #expect(FarSessions.Conversation(machine: sigma, ids: [after], pane: "").pane == nil)
        #expect(list.conversation(after)?.pane == "scout")
    }
}
