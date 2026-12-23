import Testing
import Foundation
@testable import ConnReader

/// The answer sheet's data (slice D4): the conversation's `a/<id>.json` and the index's `sheets`, read leniently. Every word is invented.
@Suite("Answer sheet: reading the reader's objects") struct AnswerSheetDecodeTests {
    static let full = """
    {"questionnaires": [{
      "title": "Release note", "intro": "The monthly **release note**.\\n\\n| ID | Decision |",
      "cards": [
        {"key": "B1", "question": "Which month", "depends": "none", "recommended": "`previous`", "group": 0,
         "options": [{"value": "previous", "note": "the last full month", "recommended": true}, {"value": "current", "note": "", "recommended": false}]},
        {"key": "B2", "question": "Who gets the copy", "depends": "B1", "recommended": "finance only", "group": 1, "options": [{"value": "finance", "note": "", "recommended": true}],
         "typed": {"state": "open", "gate": {"task": "ship-note", "mode": "release", "state": "open", "reason": "waiting for the copy"}, "chat": {"value": "ops", "at": 1796000100}}}
      ],
      "groups": [{"label": "A", "title": "Month", "text": "Pick the month."}, {"label": "B", "title": "", "text": ""}],
      "resolved": [{"key": "A1", "submitted": "accept", "decision": "Accepted the plan"}],
      "locked": [{"key": "G1", "text": "Opens after B1"}],
      "corrections": ["A1"], "left_out": ["C1", "C2"], "reply_line": "Reply with keyed answers: B1=...; B2=...",
      "session": "abcd1234-0000-4000-8000-000000000001", "at": 1796000000.4, "reply": "The reply text.",
      "sent": {"B1": "previous"}, "sent_at": 1796000500,
      "from_session": "ffff0000-0000-4000-8000-000000000009", "log": "/tmp/example/old.jsonl", "compacted_away": false,
      "typed": {"sha": "9f8e7d6c", "kind": "decision", "home": "main", "created_at": 1795999000,
                "writer": {"role": "leader", "session": "1234abcd", "task": "ship-note", "captain_driven": false},
                "checks": {"linked": true, "unmodified": true, "writer": false}, "chat": ["B2"], "lag": [], "closed": [{"key": "B3", "state": "withdrawn"}]}
    }]}
    """

    @Test func aFullQuestionnaireDecodesEveryField() throws {
        let sheets = try AnswerSheet.decodeAll(Data(Self.full.utf8))
        #expect(sheets.count == 1)
        let q = sheets[0]
        #expect(q.title == "Release note" && q.intro.hasPrefix("The monthly **release note**."))
        #expect(q.cards.map(\.key) == ["B1", "B2"] && q.cards[0].group == 0 && q.cards[1].group == 1)
        #expect(q.cards[0].options == [SheetOption(value: "previous", note: "the last full month", recommended: true), SheetOption(value: "current")])
        #expect(q.cards[0].depends == "none" && q.cards[0].recommended == "`previous`" && q.cards[1].depends == "B1")
        #expect(q.cards[1].gate == AnswerCard.Gate(task: "ship-note", mode: "release", state: "open", reason: "waiting for the copy") && q.cards[1].chat == AnswerCard.Chat(value: "ops"))
        #expect(q.groups == [SheetGroup(label: "A", title: "Month", text: "Pick the month."), SheetGroup(label: "B")])
        #expect(q.resolved == [ResolvedCall(key: "A1", submitted: "accept", decision: "Accepted the plan")] && q.locked == [LockedCall(key: "G1", text: "Opens after B1")])
        #expect(q.corrections == ["A1"] && q.leftOut == ["C1", "C2"])
        #expect(q.session == "abcd1234-0000-4000-8000-000000000001" && q.at == 1796000000.4 && q.reply == "The reply text.")
        #expect(q.sent == ["B1": "previous"] && q.sentAt == 1796000500)
        #expect(q.fromSession == "ffff0000-0000-4000-8000-000000000009" && q.log == "/tmp/example/old.jsonl" && !q.compactedAway)
        let t = try #require(q.typed)
        #expect(t.sha == "9f8e7d6c" && t.kind == "decision" && t.home == "main" && t.createdAt == 1795999000)
        #expect(t.writer == TypedAsk.Writer(role: "leader", session: "1234abcd", task: "ship-note", captainDriven: false))
        #expect(t.linked && t.unmodified && !t.writtenHere && t.chat == ["B2"] && t.lag.isEmpty && t.closed == [TypedAsk.Closed(key: "B3", state: "withdrawn")])
    }

    @Test func aTimeThatIsNoTimeNeverCrashesTheDecode() throws {
        let json = #"{"questionnaires": [{"session": "aaaaaaaa", "at": 1e30, "title": "huge"}, {"session": "bbbbbbbb", "at": -1e30}, {"session": "cccccccc", "at": 1e15}]}"#
        let sheets = try AnswerSheet.decodeAll(Data(json.utf8))
        #expect(sheets.count == 3)
        #expect(sheets.map(\.id) == ["aaaaaaaa:0", "bbbbbbbb:0", "cccccccc:0"], "a number past a quadrillion is read as none, as `LooseInt` reads it")
        #expect(AnswerSheet(session: "abcd1234", at: 999_999_999_999_999).id == "abcd1234:999999999999999")
    }

    @Test func theIdAndTheStoreKeyAreThePagesOwn() throws {
        let q = try #require(try AnswerSheet.decodeAll(Data(Self.full.utf8)).first)
        // `${session.slice(0, 8)}:${Math.round(at)}` and `tr-q:${session}:${Math.round(at)}`.
        #expect(q.id == "abcd1234:1796000000")
        #expect(q.storeKey == "tr-q:abcd1234-0000-4000-8000-000000000001:1796000000")
        #expect(AnswerSheet(session: "abcd1234", at: 10.5).id == "abcd1234:11", "a half rounds up, as JavaScript's Math.round does")
        #expect(AnswerSheet(session: "abcd1234", at: -0.5).id == "abcd1234:0")
        #expect(AnswerSheet(session: "abcd", at: 0).id == "abcd:0", "a short session id is taken whole")
    }

    @Test func missingAndOddFieldsGetDefaultsAndNeverFailTheFile() throws {
        let json = """
        {"questionnaires": [{"session": 12345678, "at": "1796000000", "cards": [
            {"key": "A1"}, {"question": "no key, so no card"}, {"key": "A2", "options": [{"value": 7, "recommended": 1}, {"note": "no value"}, "text"], "group": "x"}, 5],
          "sent": {"A1": 3}, "sent_at": "soon", "corrections": ["A9", null], "typed": {}}]}
        """
        let q = try #require(try AnswerSheet.decodeAll(Data(json.utf8)).first)
        #expect(q.session == "12345678" && q.at == 1796000000 && q.title.isEmpty && q.intro.isEmpty && q.reply.isEmpty)
        #expect(q.cards.map(\.key) == ["A1", "A2"], "a card with no key and an element that is not a card are left out")
        #expect(q.cards[0].options.isEmpty && q.cards[0].question.isEmpty && q.cards[0].group == nil && q.cards[0].gate == nil)
        #expect(q.cards[1].options == [SheetOption(value: "7", recommended: true)], "a number is text, a flag is a flag, an option with no value is left out")
        #expect(q.cards[1].group == nil)
        #expect(q.sent == ["A1": "3"] && q.sentAt == nil)
        #expect(q.corrections == ["A9"], "an empty key is left out")
        #expect(q.typed != nil && q.typed?.sha == "" && q.typed?.kind == "decision" && q.typed?.linked == false)
        #expect(q.groups.isEmpty && q.resolved.isEmpty && q.locked.isEmpty && q.leftOut.isEmpty && q.fromSession.isEmpty && q.log.isEmpty && !q.compactedAway)
    }

    @Test func oneQuestionnaireThatDoesNotDecodeIsLeftOutNotTheFile() throws {
        let json = #"{"questionnaires": [7, {"session": "aaaaaaaa", "at": 1, "title": "kept"}, "text", {"session": "bbbbbbbb", "at": 2, "cards": "not a list"}]}"#
        let sheets = try AnswerSheet.decodeAll(Data(json.utf8))
        #expect(sheets.map(\.session) == ["aaaaaaaa", "bbbbbbbb"] && sheets[0].title == "kept" && sheets[1].cards.isEmpty)
    }

    @Test func aFileThatIsNotAnObjectThrowsAndOneWithNoListGivesNone() throws {
        #expect(throws: AnswerSheet.DecodeError.notAnObject) { try AnswerSheet.decodeAll(Data("[1, 2]".utf8)) }
        #expect(throws: AnswerSheet.DecodeError.notAnObject) { try AnswerSheet.decodeAll(Data("nope".utf8)) }
        #expect(try AnswerSheet.decodeAll(Data("{}".utf8)).isEmpty)
        #expect(try AnswerSheet.decodeAll(Data(#"{"questionnaires": null}"#.utf8)).isEmpty)
    }

    @Test func theIndexListsTheSheetsOfAConversation() throws {
        let json = """
        {"as_of": 1796000000, "conversations": [{"id": "c1", "object": "s/c1.json", "stamp": "1"}],
         "sheets": {"c1": {"object": "a/c1.json", "stamp": 77, "list": [{"at": 1796000000, "open": 3, "title": "Release note"}, {"at": "1796000600", "open": "0"}, 4]},
                    "c2": {"stamp": "no object, so no entry"}, "c3": "text"}}
        """
        let index = try JSONDecoder().decode(LiveIndex.self, from: Data(json.utf8))
        #expect(index.sheets.keys.sorted() == ["c1"])
        let e = try #require(index.sheets["c1"])
        #expect(e == LiveIndex.SheetEntry(object: "a/c1.json", stamp: "77"), "the picker's lines the builder also writes (`list`) are not read: the picker is drawn from the object")
        #expect(index.conversations.count == 1)
    }

    @Test func anIndexWithNoSheetsHasNone() throws {
        let index = try JSONDecoder().decode(LiveIndex.self, from: Data(#"{"as_of": 1, "conversations": []}"#.utf8))
        #expect(index.sheets.isEmpty)
        #expect(LiveIndex(asOf: 1, conversations: []).sheets.isEmpty)
        let bad = try JSONDecoder().decode(LiveIndex.self, from: Data(#"{"as_of": 1, "conversations": [], "sheets": [1]}"#.utf8))
        #expect(bad.sheets.isEmpty, "a sheets field of the wrong shape costs the sheets, not the index")
    }

    @Test func theObjectsPathIsOneTheReaderMayServe() {
        #expect(ObjectPath.valid("a/0123-abcd.json") && ObjectPath.valid("a/c1.json"))
        #expect(!ObjectPath.valid("a/../s/c1.json") && !ObjectPath.valid("a/x/y.json") && !ObjectPath.valid("a/x.txt"))
    }
}
