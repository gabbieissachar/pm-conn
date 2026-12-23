import Testing
import Foundation
@testable import ConnReader

/// Slice Q6's rules held to what the web page's own code draws (`WakeParityData`, from `tools/wake-parity.js`): which turns make a run, when it happened, what each row and divider
/// says, and the count line. The page writes its dates in the browser's language, so the data names them in UTC with a fixed writing; the checks of words that hold a date compare
/// the rest of the words and take the date from the reader's own writing of the same time.
@Suite("Wake-up rows: the page's data") struct WakeParityTests {
    struct Row { let form: String; let turn: Int?; let raw: [String: Any] }
    struct Case { let name: String; let showWakes: Bool; let turns: [Turn]; let raw: [[String: Any]]; let rows: [[String: Any]]; let countLine: String }

    static let utc = TimeZone(identifier: "UTC")!

    static let cases: [Case] = {
        let root = try! JSONSerialization.jsonObject(with: Data(WakeParityData.json.utf8)) as! [String: Any]
        return (root["cases"] as! [[String: Any]]).map { c in
            let raw = c["turns"] as! [[String: Any]]
            let exchanges: [[String: Any]] = raw.enumerated().map { i, t in
                var e: [String: Any] = ["uid": "c-\(i)", "input": "input \(i)"]
                for (k, v) in t { e[k] = v }
                return e
            }
            let data = try! JSONSerialization.data(withJSONObject: ["id": "c", "exchanges": exchanges])
            return Case(name: c["name"] as! String, showWakes: c["showWakes"] as! Bool, turns: try! LiveConversation.decode(data).turns, raw: raw, rows: c["rows"] as! [[String: Any]], countLine: c["countLine"] as! String)
        }
    }()

    /// Two built texts say the same (a built text is no `Equatable`: its tables hold views' measurements).
    static func same(_ a: TurnText?, _ b: TurnText?) -> Bool {
        guard let a, let b else { return a == nil && b == nil }
        return a.uid == b.uid && a.hash == b.hash && a.text == b.text && a.runs == b.runs && a.styles == b.styles && a.links == b.links
    }
    /// The words of the turn's first paragraph: its row, line or divider (a card, when there is one, follows it).
    static func words(_ t: TurnText) -> String { TurnTextMaker.plain(t.text).components(separatedBy: "\n")[0] }
    static func hasCard(_ t: TurnText) -> Bool { t.styles.contains { [CardKind.reply, .replyNeeds].contains(CardCode.kind($0.card)) } }
    /// The words after the link's `fold:` or `run`: the count a row draws at its right edge.
    static func count(_ t: TurnText) -> String {
        guard let link = t.links.first, let url = URL(string: link), case .turn("wake", let arg?)? = ReaderAction(url), let colon = arg.firstIndex(of: ":") else { return "" }
        return String(arg[arg.index(after: colon)...])
    }
    static func tip(_ t: TurnText) -> String? { t.links.first { $0.hasPrefix(TurnText.tipPrefix) }.map { String($0.dropFirst(TurnText.tipPrefix.count)) } }

    @Test func thePageDataHasEveryCaseWeBuiltTheTestsFor() {
        #expect(Self.cases.count == 14)
        #expect(Self.cases.map(\.name).contains("over midnight") && Self.cases.map(\.name).contains("shown"))
    }

    @Test func theRunsAndTheirSpansAreThePages() {
        for c in Self.cases {
            let runs = RunRows.runs(of: c.turns, showWakes: c.showWakes)
            let expected = c.rows.filter { $0["form"] as? String == "run" }
            #expect(runs.count == expected.count, "\(c.name): \(runs.count) runs, the page draws \(expected.count)")
            for (run, e) in zip(runs, expected) {
                let key = (e["key"] as! String).split(separator: ":")
                #expect(Int(key[1]) == run.first && key.last == "run", "\(c.name): the run's key")
                #expect(RunRows.span(first: run.firstAt, last: run.lastAt, timeZone: Self.utc) == e["span"] as? String, "\(c.name): the span")
                #expect(RunRows.words(count: run.count) == e["words"] as? String, "\(c.name): the words")
                #expect((e["open"] as! [[String: Any]]).count == run.count, "\(c.name): the opened run has a row for each turn")
            }
        }
    }

    @Test func eachSlotOfEachCaseIsWhatThePageDraws() {
        for c in Self.cases {
            // Closed runs; no run is open.
            let kinds = RunRows.kinds(of: c.turns, showWakes: c.showWakes) { _ in false }
            var drawn: [[String: Any]] = []
            for (i, kind) in kinds.enumerated() {
                switch kind {
                case .hidden: break
                case .runRow(let run): drawn.append(["form": "run", "first": run.first, "words": RunRows.words(count: run.count)])
                default: drawn.append(["form": "slot", "turn": i])
                }
            }
            #expect(drawn.count == c.rows.count, "\(c.name): \(drawn.count) slots drawn, the page has \(c.rows.count)")
            for (d, e) in zip(drawn, c.rows) {
                if e["form"] as? String == "run" { #expect(d["form"] as? String == "run" && d["words"] as? String == e["words"] as? String, "\(c.name)") }
                else { #expect(d["turn"] as? Int == e["turn"] as? Int, "\(c.name): the turn of the slot") }
            }
        }
    }

    func check(_ c: Case, _ turn: Int, _ e: [String: Any], open: Set<String> = []) {
        let t = c.turns[turn], raw = c.raw[turn]
        let at = raw["at"] as? Double
        let text = TurnTextMaker.make(t, open: open)
        let said = Self.words(text)
        switch e["form"] as! String {
        case "row":
            #expect(RowForm.of(t, open: open) == .fold, "\(c.name) \(turn)")
            #expect(RunRows.clock(at, Self.utc) == e["time"] as? String, "\(c.name) \(turn): the time")
            #expect(said == RunRows.clock(at) + " " + TurnTextMaker.oneLine(e["words"] as! String), "\(c.name) \(turn): the words \(said.debugDescription)")
            #expect(Self.count(text) == e["count"] as? String, "\(c.name) \(turn): the count")
            let opened = TurnTextMaker.make(t, open: ["fold"])
            #expect(Self.hasCard(opened) == (e["opens"] as? Bool), "\(c.name) \(turn): a press shows a card when the turn has a reply")
            #expect(!Self.hasCard(text), "\(c.name) \(turn): a closed row has no card")
        case "line":
            #expect(RowForm.of(t, open: open) == .line, "\(c.name) \(turn)")
            let label = e["tooltip"] as! String
            #expect(said == "Wake-up \u{00B7} " + TurnTextMaker.when(at) + " \u{00B7} " + TurnTextMaker.oneLine(label), "\(c.name) \(turn): the line \(said.debugDescription)")
            #expect((e["words"] as! String).hasPrefix("Wake-up \u{00B7} ") && (e["words"] as! String).hasSuffix(" \u{00B7} " + label), "\(c.name) \(turn): the page's line")
            #expect(Self.tip(text) == label, "\(c.name) \(turn): the whole label is the tooltip")
            #expect(Self.hasCard(text) == (e["card"] as? Bool ?? false), "\(c.name) \(turn): the card")
        case "divider":
            let words = e["words"] as! String
            if raw["source"] as? String == "session" {
                #expect(RowForm.of(t, open: open) == .session && words.hasPrefix(t.who + " \u{00B7} "), "\(c.name) \(turn)")
                #expect(said == t.who + " \u{00B7} " + TurnTextMaker.when(at), "\(c.name) \(turn): the divider \(said.debugDescription)")
                #expect(Self.tip(text) == nil && !Self.hasCard(text))
            } else {
                #expect(RowForm.of(t, open: open) == .doorbell, "\(c.name) \(turn)")
                #expect(RunRows.clock(at, Self.utc) == String(words.dropFirst("Firstmate rang again \u{00B7} ".count)) && words.hasPrefix("Firstmate rang again \u{00B7} "), "\(c.name) \(turn): the page's time")
                #expect(said == "Firstmate rang again \u{00B7} " + RunRows.clock(at), "\(c.name) \(turn): the divider \(said.debugDescription)")
                #expect(Self.tip(text) == TurnTextMaker.when(at) + ": the doorbell for the Firstmate instruction above, again" && (e["tooltip"] as! String).hasSuffix(": the doorbell for the Firstmate instruction above, again"), "\(c.name) \(turn): the tooltip")
                #expect(Self.hasCard(text) == (e["card"] as? Bool ?? false), "\(c.name) \(turn): the card")
            }
            #expect(text.styles.contains { $0.row == RowKind.divider.rawValue })
        default:
            #expect(RowForm.of(t, open: open) == nil, "\(c.name) \(turn): an ordinary turn")
            #expect(Self.hasCard(text) == (e["card"] as? Bool ?? false), "\(c.name) \(turn): the card")
        }
    }

    @Test func rowsLinesAndDividersSayWhatThePageSays() {
        for c in Self.cases {
            for e in c.rows {
                switch e["form"] as! String {
                case "run":
                    for m in e["open"] as! [[String: Any]] { check(c, m["turn"] as! Int, m) }
                default:
                    check(c, e["turn"] as! Int, e, open: c.showWakes ? ["wakes"] : [])
                }
            }
        }
    }

    @Test func theCountLineIsThePages() {
        for c in Self.cases {
            #expect(PickerRules.countLine(turns: c.turns.count, counts: PickerRules.counts(c.turns)) == c.countLine, "\(c.name)")
        }
    }

    @Test func aSpanIsInTheReadersZoneAndCrossesMidnightWithTheDays() {
        let perth = TimeZone(identifier: "Australia/Perth")!   // UTC+8
        let first = 1_796_029_200.0   // 09:00 UTC
        #expect(RunRows.span(first: first, last: first + 900, timeZone: Self.utc) == "09:00\u{2013}09:15")
        #expect(RunRows.span(first: first, last: first + 900, timeZone: perth) == "17:00\u{2013}17:15")
        #expect(RunRows.span(first: first, last: first, timeZone: Self.utc) == "09:00")
        #expect(RunRows.span(first: first, last: first + 20 * 3600, timeZone: Self.utc) == "30 Nov 09:00 \u{2013} 1 Dec 05:00", "across midnight the days are named")
        #expect(RunRows.span(first: first, last: first + 20 * 3600, timeZone: perth) == "30 Nov 17:00 \u{2013} 1 Dec 13:00")
        #expect(RunRows.span(first: nil, last: nil) == "\u{00B7}\u{00B7}" && RunRows.span(first: 0, last: 0) == "\u{00B7}\u{00B7}")
    }

    // MARK: Slots

    func wakes(_ n: Int, folded: Bool = true, at start: Double = 1_796_000_000) -> [Turn] {
        (0..<n).map { Turn(uid: "w\($0)", who: "heartbeat \($0)", at: start + Double($0) * 420, reply: "Nothing new.", replyAt: start + Double($0) * 420 + 60, source: "wake", folded: folded) }
    }
    func message(_ n: Int) -> Turn { Turn(uid: "m\(n)", who: "You", at: 1_796_100_000 + Double(n), message: "A message", reply: "Done.", source: "captain") }

    @Test func runsOfTwoThreeAndTenAndRunsSplitByOtherTurns() {
        func counts(_ turns: [Turn]) -> [Int] { RunRows.runs(of: turns, showWakes: false).map(\.count) }
        #expect(counts(wakes(2)) == [] && counts(wakes(3)) == [3] && counts(wakes(10)) == [10])
        #expect(counts(wakes(3) + [message(0)] + wakes(2)) == [3], "a message ends a run, and two more stay rows")
        #expect(counts(wakes(3) + wakes(4, folded: false) + wakes(3)) == [3, 3], "a wake-up that added something ends a run")
        #expect(counts(wakes(5)) == [5] && RunRows.runs(of: wakes(5), showWakes: true).isEmpty, "while the wake-ups are shown there is no run")
    }

    @Test func theKindsOfASlotAndTheHashesTheControllerKnowsThemBy() {
        let turns = wakes(5) + [message(0)] + wakes(2)
        let kinds = RunRows.kinds(of: turns, showWakes: false) { _ in false }
        guard case .runRow(let run) = kinds[0] else { Issue.record("the first slot is the run's row: \(kinds[0])"); return }
        #expect(run.count == 5 && run.first == 0 && run.last == 4)
        #expect(kinds[1...4].allSatisfy { $0 == .hidden } && kinds[5] == .plain && kinds[6] == .row(prev: false, next: true) && kinds[7] == .row(prev: true, next: false))
        let opened = RunRows.kinds(of: turns, showWakes: false) { $0.uid == "w0" }
        #expect(opened[0] == .row(prev: false, next: true) && opened[1] == .row(prev: true, next: true) && opened[4] == .row(prev: true, next: false), "an opened run's turns are rows, each under the one before")
        // A run's hash holds every member, so a run that grew, or a member that changed, is another slot; an empty slot keeps its turn's own.
        let own = turns.map(\.hash)
        let h = RunRows.slotHash(kinds[0], index: 0, hash: { own[$0] })
        let grown = wakes(6) + [message(0)] + wakes(2)
        let grownKinds = RunRows.kinds(of: grown, showWakes: false) { _ in false }
        #expect(h != RunRows.slotHash(grownKinds[0], index: 0, hash: { grown.map(\.hash)[$0] }))
        #expect(RunRows.slotHash(kinds[2], index: 2, hash: { own[$0] }) == own[2] && RunRows.slotHash(kinds[5], index: 5, hash: { own[$0] }) == own[5])
        #expect(RunRows.slotHash(kinds[6], index: 6, hash: { own[$0] }) != own[6] && RunRows.slotHash(kinds[6], index: 6, hash: { own[$0] }) != RunRows.slotHash(kinds[7], index: 7, hash: { own[$0] }))
    }

    @Test func aChangeOfSessionKeepsMoreRoomUnderItWhenARowFollows() {
        let change = Turn(uid: "s0", who: "Session aaaa0000, cleared later", at: 1_796_000_000, source: "session")
        let before = RunRows.kinds(of: [change] + wakes(1), showWakes: false) { _ in false }
        let after = RunRows.kinds(of: [change, message(0)], showWakes: false) { _ in false }
        #expect(before[0] == .divider(beforeRow: true) && after[0] == .divider(beforeRow: false) && before[1] == .row(prev: false, next: false))
        let built = TurnTextMaker.make(change)
        let roomy = RunRows.text(for: before[0], index: 0, real: built, hash: { _ in built.hash })
        let plain = RunRows.text(for: after[0], index: 0, real: built, hash: { _ in built.hash })
        #expect(roomy.styles.allSatisfy { $0.para.after == TurnTextMaker.dividerBeforeRow } && plain.styles.allSatisfy { $0.para.after == 0 } && roomy.hash != plain.hash)
    }

    @Test func aClosedRunIsTheRowInTheFirstSlotAndNothingInTheOthers() {
        let turns = wakes(4) + [message(0)]
        let built = turns.map { TurnTextMaker.make($0) }
        let kinds = RunRows.kinds(of: turns, showWakes: false) { _ in false }
        let shown = RunRows.shown(built, kinds: kinds)
        #expect(shown.map(\.uid) == turns.map(\.uid) && shown.count == turns.count, "one slot for each turn")
        #expect(Self.words(shown[0]).hasSuffix("4 wake-ups, nothing new") && shown[1...3].allSatisfy { $0.length == 0 && $0.text.isEmpty && $0.runs.isEmpty })
        #expect(Self.same(shown[4], built[4]) && shown[1].hash == built[1].hash, "a plain turn is as built; an empty slot keeps its turn's hash")
        #expect(shown[0].hash != built[0].hash && shown.allSatisfy { BuildCache.valid($0) })
        // From the middle: the tail of the conversation as the live path builds it.
        let tail = RunRows.shown(Array(built[4...]), kinds: kinds, from: 4)
        #expect(tail.count == 1 && Self.same(tail[0], built[4]))
    }

    @Test func aRowUnderAnotherHasNoGapAboveItAndTheCacheKeepsTheRowStyleByte() {
        let t = TurnTextMaker.make(wakes(1)[0])
        let joined = t.fitted(prev: true, next: true, hash: 7)
        #expect(t.styles.allSatisfy { $0.row == RowKind.fold.rawValue && $0.para.before == TurnTextMaker.rowBefore && $0.para.after == TurnTextMaker.rowAfter })
        #expect(joined.styles.allSatisfy { $0.para.before == TurnTextMaker.rowJoinedBefore && $0.para.after == TurnTextMaker.rowJoinedAfter } && joined.hash == 7 && t.fitted(prev: false, next: false, hash: 8).styles == t.styles)
        #expect(t.fitted(prev: true, next: false, hash: 9).styles.allSatisfy { $0.para.before == TurnTextMaker.rowJoinedBefore && $0.para.after == TurnTextMaker.rowAfter })
        let line = TurnTextMaker.make(wakes(2, folded: false)[1])
        let back = BuildCache.decode(BuildCache.encode([t, line]))
        #expect(Self.same(back[t.uid], t) && Self.same(back[line.uid], line) && back.count == 2)
        #expect(back[t.uid]?.styles.first?.row == RowKind.fold.rawValue && back[line.uid]?.styles.first?.row == RowKind.line.rawValue)
    }

    @Test func repeatDecodesAndDefaultsToFalseAndChangesTheHash() throws {
        func decode(_ extra: [String: Any]) throws -> Turn {
            var e: [String: Any] = ["uid": "u", "input": "x", "source": "firstmate", "label": "Firstmate"]
            for (k, v) in extra { e[k] = v }
            return try LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": "c", "exchanges": [e]])).turns[0]
        }
        let plain = try decode([:]), again = try decode(["repeat": true]), odd = try decode(["repeat": "yes"])
        #expect(!plain.repeated && again.repeated && !odd.repeated)
        #expect(plain.hash != again.hash)
    }
}
