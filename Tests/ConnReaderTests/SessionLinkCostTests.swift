import Testing
import Foundation
@testable import ConnReader

/// What reading a long conversation's replies for names of other sessions costs: the assembly of 3,009 built turns with no run marked (what it cost
/// before slice C5), with the words read and no list, and with the list of a real fleet (300 conversations). The bounds are far above what a busy Mac
/// measures, so a loaded run does not fail it; the numbers are printed for the record.
@Suite("Native reader: the cost of session links", .serialized) @MainActor struct SessionLinkCostTests {
    func best(_ runs: Int = 3, _ body: () -> Void) -> Double {
        var least = Double.infinity
        for _ in 0..<runs { let t = ProcessInfo.processInfo.systemUptime; body(); least = min(least, ProcessInfo.processInfo.systemUptime - t) }
        return least * 1000
    }

    @Test func readingThreeThousandTurnsForNamesCostsMillisecondsAndAChangeOfTheListCostsLess() throws {
        let id = "00000000-0000-4000-8000-0000000000c8"
        let data = try JSONSerialization.data(withJSONObject: ["id": id, "exchanges": FakeReaderData.linksLongExchanges(id: id, turns: 3009)])
        let conv = try LiveConversation.decode(data)
        let (built, _) = TurnBuild.build(conv.turns, cached: [:])
        // The same turns with no run marked: what assembly cost before the slice.
        let plain: [TurnText] = built.map { t in var u = t; u.styles = t.styles.map { var s = $0; s.refs = false; return s }; return u }
        // A fleet of 300 conversations, a few with labels that these replies name.
        var entries: [LiveIndex.Entry] = (0..<297).map { LiveIndex.Entry(id: String(format: "%08d-aaaa-4aaa-8aaa-aaaaaaaaaaaa", $0), object: "s/\($0).json", stamp: "1", pane: "fm-fleet-tab-\($0)", last: Double($0)) }
        entries.append(LiveIndex.Entry(id: "00000000-0000-4000-8000-0000000000c6", object: "s/c6.json", stamp: "1", pane: FakeReaderData.linksTargetLabel, last: 1))
        entries.append(LiveIndex.Entry(id: "00000000-0000-4000-8000-0000000000c7", object: "s/c7.json", stamp: "1", pane: FakeReaderData.linksLateLabel, last: 2))
        entries.append(LiveIndex.Entry(id: id, object: "s/c8.json", stamp: "1", pane: "fm-links-long-run", last: 3))
        let fleet = SessionRefs.index(entries, skip: [id], rank: SessionRefs.pickerRank)
        let none = best { _ = Assembler.assemble(plain) }
        let read = best { _ = Assembler.assemble(built) }
        let linked = best { _ = Assembler.assemble(built, sessions: fleet) }
        let a = Assembler.assemble(built, sessions: fleet)
        #expect(a.refs.count == 3009 && fleet.any)
        // A tab joins: the turns that name it are the only ones edited.
        let more = SessionRefs.index(entries + [LiveIndex.Entry(id: "00000000-0000-4000-8000-0000000000d1", object: "s/d1.json", stamp: "1", pane: "fm-brand-new-tab", last: 4)], skip: [id], rank: SessionRefs.pickerRank)
        let named = a.refs.values.filter { SessionLinks.affected($0.names, old: fleet, new: more) }.count
        let check = best { for r in a.refs.values { _ = SessionLinks.affected(r.names, old: fleet, new: more) } }
        print("session links cost, 3,009 turns: no marked run \(String(format: "%.1f", none)) ms, words read \(String(format: "%.1f", read)) ms, words read and linked against \(entries.count) conversations \(String(format: "%.1f", linked)) ms, deciding which turns a changed list touches \(String(format: "%.2f", check)) ms (\(named) turns)")
        #expect(named == 0, "a tab no reply names touches no turn")
        #expect(linked - none < 2000 && check < 500)
        let withLate = SessionRefs.index(entries.filter { $0.pane != FakeReaderData.linksLateLabel }, skip: [id], rank: SessionRefs.pickerRank)
        let touched = a.refs.values.filter { SessionLinks.affected($0.names, old: withLate, new: fleet) }.count
        #expect(touched == (0..<3009).filter { $0 % 50 == 0 }.count, "a tab that 61 replies name touches those 61 turns")
    }
}
