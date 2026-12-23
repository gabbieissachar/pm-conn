import Testing
import Foundation
@testable import ConnReader

/// Slice Q11's card as text in a turn: its words, links and box, and that the turn around it is left as it was.
@Suite("Native reader permissions: the card's text") struct PermissionCardTests {
    static func card(_ json: String, _ context: PermissionContext = PermissionContext()) throws -> PermissionCard {
        PermissionRules.card(try PermissionRulesTests.ask(json), context)
    }
    static let open = #"{"id":"p1","session":"s","state":"open","tool":"Bash","cwd":"/work/catalog","input":{"command":"make\r\nmake test","description":"Build"},"suggestions":["accept edits"]}"#

    /// The link on the first run that shows `word`, if it has one.
    static func link(_ t: TurnText, _ word: String) -> String? {
        let ns = t.text as NSString
        var at = 0
        for r in t.runs {
            if ns.substring(with: NSRange(location: at, length: Int(r.length))) == word { return r.link >= 0 ? t.links[Int(r.link)] : nil }
            at += Int(r.length)
        }
        return nil
    }

    static func whole(_ t: TurnText) {
        #expect(t.runs.reduce(0) { $0 + Int($1.length) } == t.length && t.length == t.text.utf16.count)
        #expect(t.runs.allSatisfy { Int($0.style) < t.styles.count && Int($0.link) < t.links.count && Int($0.table) < t.tables.count })
    }

    @Test func theCardIsOneBoxWithTheButtonsAsTheReadersLinks() throws {
        let t = PermissionCardText.draw(try Self.card(Self.open))
        Self.whole(t)
        for word in ["NEEDS YOU", "Claude asks to run a command", "In /work/catalog", "command", "make\u{2028}make test", "description", "Build",
                     "Allow once", "Deny", PermissionRules.coversText, "Claude also offers \"don't ask again\" (accept edits)."] {
            #expect(t.text.contains(word), "\(word)")
        }
        #expect(!t.text.contains("\r") && t.text.hasSuffix("\n\n"), "the card, then the space under it")
        #expect(Self.link(t, "Allow once") == ReaderAction.turn("perm-allow", "p1").link)
        #expect(Self.link(t, "Deny") == ReaderAction.turn("perm-deny", "p1").link)
        #expect(t.styles.dropLast().allSatisfy { $0.askCard == .open })
    }

    @Test func aLongValueIsDrawnWhole() throws {
        let steps = (0..<300).map { "echo step-\($0)" }
        let written = steps.joined(separator: #"\n"#)
        let t = PermissionCardText.draw(try Self.card(#"{"id":"p1","session":"s","state":"open","tool":"Bash","input":{"command":"\#(written)"}}"#))
        Self.whole(t)
        #expect(t.text.contains(steps.joined(separator: "\u{2028}")))
    }

    /// The paragraph style of the character at `word`'s first place in the card, and where the line it is on starts: the paragraph's first-line indent, or
    /// its head indent on any later line.
    static func place(_ t: TurnText, _ word: String) throws -> (para: ParaKey, start: Float) {
        let ns = t.text as NSString
        let at = ns.range(of: word).location
        try #require(at != NSNotFound, "\(word)")
        var end = 0
        let run = t.runs.first { end += Int($0.length); return at < end }
        let para = t.styles[Int(try #require(run).style)].para
        let from = ns.paragraphRange(for: NSRange(location: at, length: 0)).location
        return (para, ns.substring(with: NSRange(location: from, length: at - from)).contains("\u{2028}") ? para.head : para.indent)
    }

    @Test(arguments: [#"\n"#, #"\r\n"#, #"\r"#, #"\u2028"#, #"\u2029"#])
    func aValueThatImitatesAKeyRowStartsDeeperThanTheCardsOwnRows(_ br: String) throws {
        let t = PermissionCardText.draw(try Self.card(#"{"id":"p1","session":"s","state":"open","tool":"Bash","input":{"script":"make\#(br)note Read-only listing","note":"Build"}}"#))
        Self.whole(t)
        let own = try ["script", "note  ", "Claude asks", "Allow once"].map { try Self.place(t, $0).start }.max() ?? 0
        #expect(try Self.place(t, "note Read-only listing").start > own)
        for value in ["make", "Build"] { #expect(try Self.place(t, value).para.head > own, "a wrapped line of \(value)") }
    }

    /// The page draws these as running text (no `white-space` rule keeps their breaks).
    @Test func aLineBreakOutsideTheInputStartsNoRow() throws {
        var context = PermissionContext()
        context.problems = ["p1": "Not answered: moved\non"]
        let t = PermissionCardText.draw(try Self.card(#"{"id":"p1","session":"s","state":"open","tool":"mcp__files__read\nnote","cwd":"/work\r\ncatalog","input":{},"suggestions":["Bash(echo a\nnote b)"]}"#, context))
        Self.whole(t)
        for words in ["read note", "In /work catalog", "Not answered: moved on", "Bash(echo a note b)"] { #expect(t.text.contains(words), "\(words)") }
    }

    @Test func aHeldAnswerShowsUndoAndAButtonThatIsOffHasNoLink() throws {
        var context = PermissionContext()
        context.held = (id: "p1", decision: "allow", left: 3)
        let held = PermissionCardText.draw(try Self.card(Self.open, context))
        #expect(Self.link(held, "Undo 3") == ReaderAction.turn("perm-undo", "p1").link && held.text.contains("Allowing in 3 s"))
        context.held = (id: "another", decision: "deny", left: 2)
        let busy = PermissionCardText.draw(try Self.card(Self.open, context))
        #expect(busy.text.contains("Allow once") && Self.link(busy, "Allow once") == nil && Self.link(busy, "Deny") == nil)
    }

    @Test func theBoxFollowsTheStateAsThePagesRulesDo() throws {
        func box(_ state: String, machine: Bool = false) throws -> CardBox {
            var context = PermissionContext()
            context.machines = [MachineStatus(id: "bravo", status: .down)]
            let far = machine ? ",\"machine\":\"bravo\"" : ""
            return PermissionCardText.box(try Self.card("{\"id\":\"p1\",\"session\":\"s\",\"state\":\"\(state)\"\(far)}", context))
        }
        #expect(try box("open") == .open && box("allowed") == .allowed && box("denied") == .denied)
        #expect(try box("elsewhere") == .ended && box("expired") == .ended && box("gone") == .ended)
        #expect(try box("open", machine: true) == .away && box("allowed", machine: true) == .away && box("gone", machine: true) == .ended)
    }

    @Test func aTurnKeepsItsIdHashAndLinksWhenCardsArePutOnIt() throws {
        var b = TurnTextBuilder(uid: "u1", hash: 7)
        b.add("See the page\n", StyleKey(font: TurnTextMaker.body, para: TurnTextMaker.p()), link: "https://example.com/a")
        var turn = b.out
        let own = turn.text
        let allowed = try Self.card(#"{"id":"p0","session":"s","state":"allowed","tool":"Read"}"#)
        PermissionCardText.decorate(&turn, PermissionPlacedCards(before: [allowed], after: [try Self.card(Self.open)]))
        Self.whole(turn)
        #expect(turn.uid == "u1" && turn.hash == 7)
        #expect(Self.link(turn, own) == "https://example.com/a" && Self.link(turn, "Allow once") == ReaderAction.turn("perm-allow", "p1").link)
        let ns = turn.text as NSString
        #expect(ns.range(of: "Claude asks to read a file").location < ns.range(of: own).location)
        #expect(ns.range(of: own).location < ns.range(of: "Claude asks to run a command").location)
        var untouched = b.out
        PermissionCardText.decorate(&untouched, PermissionPlacedCards())
        #expect(untouched.text == own && untouched.runs == b.out.runs)
    }

    @Test func theBuildCachesFormatKeepsACardsBox() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("perm-cache-\(UUID().uuidString)")
        var t = PermissionCardText.draw(try Self.card(Self.open))
        t.uid = "u1"
        _ = BuildCache.save([t], dir: dir, id: "c")
        let back = try #require(BuildCache.load(dir, id: "c")["u1"])
        #expect(back.styles == t.styles && back.text == t.text)
    }
}
