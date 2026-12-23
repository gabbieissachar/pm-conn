// The phone check's steps for slice F1 (folds): find opens the fold that holds a match, a copy leaves the reader's own labels out, and what is
// open is remembered between launches. The same steps as Conn's NativeReaderFoldsCheck, on made-up conversations in the simulator. The find
// panel's own search runs inside UIKit, so the steps call what its delegate calls: the searcher's `decorate` for the current match and
// `scrollRangeToVisible` after it.
import SwiftUI
import UIKit

extension PhoneCheck {
    func foldsSteps() async {
        let r = store.reader, c = r.controller
        let chrome = PhoneStore.foldsID
        func cu(_ n: Int) -> String { FakeReaderData.uid(chrome, n) }
        r.show(session: chrome)
        await until(15) { r.phase == .ready && r.whole && r.session == chrome && r.turnCount == 13 }
        c.settle(); await wait(0.5)

        // Copy: a selection across a fold line and a code box's Copy line carries no label; a selection of only a label copies nothing.
        let foldedText = c.turnText(cu(0))
        let board = UIPasteboard.general
        board.string = "kept"
        c.selectedRange = c.range(ofTurns: 0, through: 0)
        c.textView?.copy(nil)
        let copiedFolded = board.string ?? ""
        let ns = c.storage.string as NSString
        board.string = "kept"
        // A text without the label has no paragraph to take, and asking for one of a range that is not there raises an exception that ends the whole app.
        let labelAt = ns.range(of: "Show full reply")
        c.selectedRange = labelAt.location == NSNotFound ? NSRange(location: 0, length: 0) : ns.paragraphRange(for: labelAt)
        c.textView?.copy(nil)
        let afterLabelOnly = board.string ?? ""
        r.toggle("reply", atTurn: 0); c.settle()
        c.selectedRange = c.range(ofTurns: 0, through: 0)
        c.textView?.copy(nil)
        let copiedOpen = board.string ?? ""
        report("a copy across a fold line and a Copy line carries no label, and a selection of only a label copies nothing",
               foldedText.contains("Show full reply (") && copiedFolded.contains("alpha1 ") && !copiedFolded.contains("Show full reply") && afterLabelOnly == "kept"
               && copiedOpen.contains("items.reduce(0, +)") && !copiedOpen.contains("Copy") && !copiedOpen.contains("Show less"),
               "foldedCopy=\(copiedFolded.count) chars labelOnly=\(afterLabelOnly) openCopy=\(copiedOpen.count) chars")
        r.toggle("reply", atTurn: 0); c.settle()

        // The find panel comes on: the hidden words are made.
        c.onFind?(true)
        await until(15) { r.foldFindState == .ready }
        let st = r.foldFindStats
        report("the find panel's start makes the words that closed folds hide", r.foldFindState == .ready && c.hiddenTextCount == st.segments && st.segments >= 8,
               "state=\(r.foldFindState) segments=\(st.segments) chars=\(st.characters) build=\(ms(st.seconds))")
        shot("phone-folds-find-before")

        guard let searcher = c.searcher else { report("the find panel has its searcher", false, "none"); return }
        struct Case { let name: String; let query: String; let turn: Int; let keys: Set<String> }
        let cases = [Case(name: "a reply fold", query: "end of the long", turn: 0, keys: ["reply"]), Case(name: "a long message", query: "note300", turn: 9, keys: ["note:1"]),
                     Case(name: "a run of steps", query: "Sources/Area/", turn: 9, keys: ["run:7"]), Case(name: "the earlier messages", query: "Message 1 on", turn: 10, keys: ["earlier"])]
        for k in cases {
            c.scrollToTurn(uid: cu(k.turn)); c.settle(); await wait(0.4); c.settle()
            let hit = c.search(k.query).first { c.hiddenTurn(ofHit: $0) == cu(k.turn) }
            let before = r.openKeys(of: cu(k.turn))
            // What the panel does for the match it moves to: decorate it as the current one, then scroll to it.
            if let h = hit {
                searcher.decorate(foundTextRange: MirrorRange(h), document: nil, usingStyle: .highlighted)
                searcher.scrollRangeToVisible(MirrorRange(h), inDocument: nil)
            }
            c.settle(); await wait(0.5); c.settle()
            let sel = hit == nil ? "" : ns2(c).substring(with: c.selectedRange)
            let opened = r.openKeys(of: cu(k.turn)).subtracting(before)
            let visible = c.visibleTurns()?.contains(k.turn) == true
            report("find reaches a word in \(k.name), opens that fold in place and selects the word",
                   hit != nil && opened == k.keys && sel.lowercased().hasPrefix(k.query.lowercased()) && visible,
                   "keysOpened=\(opened.sorted()) selected=\"\(sel)\" turnVisible=\(visible) turnTop=\(Int(c.turnTop(uid: cu(k.turn)) ?? .nan)) pt")
            if k.name == "a reply fold" { shot("phone-folds-found") }
        }
        // A fold opened or closed under the panel keeps the window's top line (the jump lands where it was).
        c.scrollToTurn(uid: cu(0)); c.settle(); await wait(0.4); c.settle()
        let top0 = c.turnTop(uid: cu(0)) ?? .nan
        r.toggle("reply", atTurn: 0); c.settle(); await wait(0.3); c.settle()
        let top1 = c.turnTop(uid: cu(0)) ?? .nan
        report("a fold opened or closed under the find panel keeps the window's top line", abs(top1 - top0) < 1, "turn 0 top \(Int(top0)) to \(Int(top1)) pt")
        r.toggle("reply", atTurn: 0); c.settle()

        c.onFind?(false)
        report("the find panel going drops the hidden words", r.foldFindState == .off && c.hiddenTextCount == 0 && c.search("end of the long").count == 1, "state=\(r.foldFindState) hiddenTexts=\(c.hiddenTextCount)")

        // Remembered: a model over a store of its own has folds opened, and a new model over the same store, as a relaunch, shows them as they were left.
        // Not the reader of the steps above: its finds left folds open (the reply of turn 0, the note and a run of turn 9), so a toggle on it closes one it opened,
        // and it keeps what is open in the app's own store, which a model that starts clean must not read (ROADMAP N172).
        let suite = "dev.local.conn.phone.check.folds"
        guard let defaults = UserDefaults(suiteName: suite) else { return }
        defaults.removePersistentDomain(forName: suite)
        let kept = DefaultsOpenStateStore(defaults: defaults)
        let first = ReaderModel(source: FolderReaderSource(folder: store.folder), cacheDir: nil, openStore: kept)
        first.show(session: chrome)
        await until(15) { first.phase == .ready && first.whole && first.turnCount == 13 }
        first.toggle("reply", atTurn: 0); first.toggle("run:0", atTurn: 9)
        first.flushOpenState()
        let again = ReaderModel(source: FolderReaderSource(folder: store.folder), cacheDir: nil, openStore: kept)
        again.show(session: chrome)
        await until(15) { again.phase == .ready && again.whole && again.turnCount == 13 }
        report("what is open is open again after a relaunch (a new model over the same store)",
               again.openKeys(of: cu(0)) == ["reply"] && again.openKeys(of: cu(9)) == ["run:0"] && again.controller.storage.string == first.controller.storage.string,
               "turn0=\(again.openKeys(of: cu(0)).sorted()) turn9=\(again.openKeys(of: cu(9)).sorted()) writes=\(kept.writes)")
        defaults.removePersistentDomain(forName: suite)

        // The long conversation: the cost of the hidden words on the phone's own CPU (the simulator runs on this Mac's). The live steps before these wrote two more
        // turns into it, so the wait and the count are the turns the folder holds now, not the number it was made with.
        let longTurns = (try? await FolderReaderSource(folder: store.folder).index().conversations.first { $0.id == PhoneStore.longID }?.turns) ?? store.turns
        r.show(session: PhoneStore.longID)
        await until(180) { r.phase == .ready && r.whole && r.turnCount == longTurns }
        c.settle(); await wait(0.5)
        c.onFind?(true)
        await until(120) { r.foldFindState == .ready }
        let big = r.foldFindStats
        let rare = c.search(FakeReaderData.rareWord)
        let hidden = rare.first { c.hiddenTurn(ofHit: $0) != nil }
        let t0 = Date()
        if let h = hidden { searcher.decorate(foundTextRange: MirrorRange(h), document: nil, usingStyle: .highlighted); searcher.scrollRangeToVisible(MirrorRange(h), inDocument: nil) }
        c.settle(); await wait(0.3); c.settle()
        let reveal = Date().timeIntervalSince(t0)
        let sel = hidden == nil ? "" : ns2(c).substring(with: c.selectedRange)
        report("on \(longTurns) turns the hidden words are made in seconds and a reveal in place lands on the word",
               big.turns == longTurns && big.seconds < 8 && !rare.isEmpty && (hidden == nil || sel.lowercased() == FakeReaderData.rareWord),
               "turns=\(big.turns) build=\(ms(big.seconds)) segments=\(big.segments) chars=\(big.characters) hits=\(rare.count) hidden=\(rare.filter { c.hiddenTurn(ofHit: $0) != nil }.count) reveal+jump=\(ms(reveal)) selected=\"\(sel)\" memory \(Int(Self.footprintMB())) MB")
        c.onFind?(false)
        shot("phone-folds-long")
    }

    private func ns2(_ c: ReaderController) -> NSString { c.storage.string as NSString }
}
