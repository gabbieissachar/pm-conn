// The header's rules (parity slice Q4): the fold, the pills, the tabs, the origin line, the Synced line and the addresses. Every value is made up.
import Foundation
import Testing
@testable import ConnReader

@Suite struct HeaderRulesTests {
    private let utc = TimeZone(identifier: "UTC")!
    /// 2026-12-05 09:14:07 UTC.
    private let t0 = 1_796_462_047.0

    private func entry(id: String = "abcdef0123456789", ids: [String] = [], pane: String? = "worker-alpha", live: Bool = true, machine: String? = nil,
                       home: String? = "main", folder: String? = "conn", herdr: String? = "default", reopened: Bool = false) -> LiveIndex.Entry {
        LiveIndex.Entry(id: id, ids: ids, object: "s/x.json", stamp: "1", pane: pane, paneLive: live, machine: machine,
                        home: home, folder: folder, herdr: herdr, reopened: reopened)
    }

    @Test func theHeaderIsOpenAboveTheWidthAndAChoiceWins() {
        #expect(HeaderRules.open(width: 480, chosen: nil))
        #expect(!HeaderRules.open(width: 440, chosen: nil))
        #expect(!HeaderRules.open(width: 300, chosen: nil))
        #expect(HeaderRules.open(width: 300, chosen: true))
        #expect(!HeaderRules.open(width: 900, chosen: false))
    }

    @Test func theConversationAddressIsThePagesOwn() throws {
        let page = URL(string: "http://localhost:1/setup/transcript-reader/out/index.html?x=1#old")!
        let url = try #require(HeaderRules.conversationAddress(page, session: "0a1b2c3d-1111-4222-8333-444455556666"))
        #expect(url.absoluteString == "http://localhost:1/setup/transcript-reader/out/index.html?x=1#s=0a1b2c3d-1111-4222-8333-444455556666")
        #expect(HeaderRules.conversationAddress(page, session: "") == nil)
        #expect(HeaderRules.conversationAddress(page, session: "a b&c") == nil && HeaderRules.conversationAddress(page, session: "a/b") == nil, "an id is never taken for more than its own words")
    }

    @Test func thePillsFollowThePagesOrderAndWords() {
        var s = HeaderPillState()
        #expect(HeaderRules.pills(s).map(\.label) == ["Your previous", "Your next \u{2193}", "Next ask \u{2193}", "Wake-ups"])
        s.hasTasks = true; s.wakesShown = true
        #expect(HeaderRules.pills(s).map(\.label) == ["Your previous", "Your next \u{2193}", "Next ask \u{2193}", "Wake-ups", "By task"])
        #expect(HeaderRules.pills(s).first { $0.kind == .wakes }?.pressed == true && HeaderRules.pills(s).first { $0.kind == .wakes }?.help == "Show or fold wake-ups (w)")
        #expect(HeaderRules.pills(s).first { $0.kind == .byTask }?.help == "Opens the web page: By task works there" && HeaderRules.pills(s).first { $0.kind == .byTask }?.pressed == nil)
        s.hasTasks = false; s.wakesShown = false
        s.marks = true; s.pins = 2; s.queued = 0; s.hidden = 1; s.copyOnSelect = true; s.canClose = true; s.follow = false
        let pills = HeaderRules.pills(s)
        #expect(pills.map(\.label) == ["Your previous", "Your next \u{2193}", "Next ask \u{2193}", "Wake-ups", "Pins \u{00B7} 2", "Queue", "Hidden \u{00B7} 1", "Copy on select", "Close", "Follow Herdr"])
        #expect(pills.first { $0.kind == .copyOnSelect }?.help == "Copy selected text to the clipboard")
        #expect(pills.first { $0.kind == .follow }?.pressed == false)
        #expect(pills.first { $0.kind == .follow }?.help == "Show the conversation of the agent selected in Conn")
        #expect(pills.first { $0.kind == .previous }?.pressed == nil)
    }

    @Test func hiddenShowsOnlyWithSomethingHiddenOrTheHiddenOnShow() {
        var s = HeaderPillState()
        s.marks = true
        #expect(!HeaderRules.pills(s).contains { $0.kind == .hidden })
        s.hidden = 1
        let off = HeaderRules.pills(s).first { $0.kind == .hidden }
        #expect(off?.pressed == false && off?.help == "Show the messages and replies hidden from this conversation, each with Show again")
        s.hidden = 0; s.hiddenShown = true
        let on = HeaderRules.pills(s).first { $0.kind == .hidden }
        #expect(on?.label == "Hidden" && on?.pressed == true && on?.help == "Hide the hidden messages again")
    }

    @Test func theTasksTabsShowOnlyForABoard() {
        let e = entry(ids: ["older-id"])
        #expect(HeaderRules.tabs(entry: e, boards: nil).map(\.label) == ["Conversation", "Documents"])
        let boards = HeaderBoards(page: "/setup/transcript-reader/board/", boards: ["older-id": "board-1"])
        #expect(HeaderRules.tabs(entry: e, boards: boards).map(\.label) == ["Conversation", "Documents", "Tasks", "All tasks"])
        #expect(HeaderRules.tabs(entry: entry(), boards: boards).map(\.label) == ["Conversation", "Documents", "All tasks"])
        #expect(HeaderRules.board(of: e, in: boards) == "board-1")
        #expect(HeaderRules.tabs(entry: e, boards: nil, documents: 3).map(\.label) == ["Conversation", "Documents (3)"])
        #expect(HeaderRules.tabs(entry: e, boards: nil).map(\.selected) == [true, false])
        #expect(HeaderRules.tabs(entry: e, boards: nil, viewing: .documents).map(\.selected) == [false, true])
    }

    @Test func theBoardsComeFromTheStateRouteAndOnlyAsAPlainPath() {
        let good = Data(#"{"status":"ok","board":{"page":"/setup/transcript-reader/board/","boards":{"a":"b","c":3}}}"#.utf8)
        #expect(HeaderRules.boards(fromState: good) == HeaderBoards(page: "/setup/transcript-reader/board/", boards: ["a": "b"]))
        for page in ["https://example.com/x", "//example.com/x", "/a/../b", "board"] {
            let data = Data("{\"board\":{\"page\":\"\(page)\",\"boards\":{}}}".utf8)
            #expect(HeaderRules.boards(fromState: data) == nil, "\(page)")
        }
        #expect(HeaderRules.boards(fromState: Data("{}".utf8)) == nil)
    }

    @Test func theAddressesStayOnTheReadersServer() {
        let page = URL(string: "http://localhost:8768/setup/transcript-reader/out/prototype.html")!
        #expect(HeaderRules.boardAddress(page, path: "/setup/transcript-reader/board/", board: "b 1")?.absoluteString
                == "http://localhost:8768/setup/transcript-reader/board/?session=b%201")
        #expect(HeaderRules.boardAddress(page, path: "/setup/transcript-reader/board/", board: nil)?.absoluteString == "http://localhost:8768/setup/transcript-reader/board/")
        #expect(HeaderRules.boardAddress(page, path: "//example.com/", board: nil) == nil)
    }

    @Test func theOriginLineSaysWhereTheConversationIs() {
        let day = HeaderRules.originLine(entry(), first: t0, last: t0 + 60, timeZone: utc)
        #expect(day == "Herdr default \u{00B7} Main home \u{00B7} conn \u{00B7} 5 Dec \u{00B7} session abcdef01")
        let closed = HeaderRules.originLine(entry(live: false, home: "workspace", folder: nil), agent: "copilot", first: t0, last: t0 + 86_400 * 2, timeZone: utc)
        #expect(closed == "Herdr pane closed, was in default \u{00B7} Your workspace \u{00B7} 5 Dec to 7 Dec \u{00B7} session abcdef01 \u{00B7} Copilot, read only")
        let none = HeaderRules.originLine(entry(pane: nil, home: "secondmate-docs", herdr: nil), first: nil, last: nil, timeZone: utc)
        #expect(none == "No Herdr pane found \u{00B7} docs home \u{00B7} conn \u{00B7} no turns \u{00B7} session abcdef01")
    }

    @Test func closeIsForAReopenedClosedPaneOfThisMachine() {
        #expect(HeaderRules.canClose(entry(live: false, reopened: true)))
        #expect(HeaderRules.canClose(entry(pane: nil, herdr: nil, reopened: true)))
        #expect(!HeaderRules.canClose(entry(reopened: true)), "a pane runs it now")
        #expect(!HeaderRules.canClose(entry(live: false)), "not opened again")
        #expect(!HeaderRules.canClose(entry(live: false, machine: "sigma", reopened: true)))
    }

    @Test func theSyncedLineSaysWhenAndWhy() {
        let at = Date(timeIntervalSince1970: t0)
        #expect(HeaderRules.syncLine(syncedAt: at, failedSince: nil, failure: nil, timeZone: utc) == "Synced 09:14")
        #expect(HeaderRules.syncLine(syncedAt: at, failedSince: at, failure: "HTTP 500", timeZone: utc) == "Not syncing since 09:14:07: HTTP 500")
        #expect(HeaderRules.syncLine(syncedAt: nil, failedSince: nil, failure: nil, timeZone: utc) == "Not synced yet")
    }

    @Test func theEntryReadsTheOriginFieldsOfTheIndex() throws {
        let json = #"{"conversations":[{"id":"a","object":"s/a.json","home":"main","where":"conn","reopened":true,"pane":{"label":"w","herdr":"default","live":false}}]}"#
        let e = try #require(try JSONDecoder().decode(LiveIndex.self, from: Data(json.utf8)).conversations.first)
        #expect(e.home == "main" && e.folder == "conn" && e.reopened && e.herdr == "default" && !e.paneLive)
    }

    @Test func theConversationsObjectSaysWhoRanIt() throws {
        #expect(try LiveConversation.decode(Data(#"{"id":"a","agent":"copilot","exchanges":[]}"#.utf8)).agent == "copilot")
        #expect(try LiveConversation.decode(Data(#"{"id":"a","exchanges":[]}"#.utf8)).agent == nil)
    }

    @Test func theFoldedHeaderConfirmsACopy() {
        #expect(HeaderRules.foldedNote(open: false, copied: true, hasStatus: false) == .copied)
        #expect(HeaderRules.foldedNote(open: false, copied: true, hasStatus: true) == .copied)
        #expect(HeaderRules.foldedNote(open: false, copied: false, hasStatus: true) == .status)
        #expect(HeaderRules.foldedNote(open: false, copied: false, hasStatus: false) == nil)
        #expect(HeaderRules.foldedNote(open: true, copied: true, hasStatus: true) == nil, "the open header's pill says it")
    }
}
