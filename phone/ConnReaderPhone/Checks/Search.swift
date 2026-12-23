// The phone check's steps for slice Q5 part B (the search): the panel and its marks on the phone, where the buttons are the whole interface (the phone has no hardware keys). The same
// entry points as Conn's `native-reader-search` check, on the two made-up search conversations in a folder of their own (the store's folder is left as it is, and the reader's source
// is put back at the end). Photographed: the panel open with the list, and the panel at the phone's width with a word marked in the text.
import Foundation
import SwiftUI
import UIKit

extension PhoneCheck {
    func searchSteps() async {
        let r = store.reader, c = r.controller, s = r.search
        let A = FakeReaderData.searchSessionA, B = FakeReaderData.searchSessionB
        func ua(_ n: Int) -> String { FakeReaderData.uid(A, n) }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("phone-search-\(getpid())")
        let live = dir.appendingPathComponent("live")
        try? FakeReaderData.write(FakeReaderData.searchConversations(), to: live)
        let before = (source: r.source, session: r.session)
        defer { r.source = before.source; if let id = before.session { r.show(session: id) }; try? FileManager.default.removeItem(at: dir) }
        r.source = FolderReaderSource(folder: live)
        // The earlier groups opened other conversations in this reader: the search starts with none loaded, so it counts the two of this group.
        s.reset()
        r.show(session: A)
        await until(20) { r.phase == .ready && r.whole && r.session == A && r.turnCount == 8 }
        c.settle(); await s.waitUntilSettled()
        report("the phone loads the search's made-up conversation for the search", r.phase == .ready && s.loaded == 1, "phase=\(r.phase) loaded=\(s.loaded)")

        s.open(.here)
        s.type("zanzibar")
        await s.waitUntilSettled(); c.settle(); await wait(0.5)
        await until(5) { s.marksDrawn >= 3 }
        report("the phone's search finds the word in each part that holds it, with the last read first, and marks the occurrences that are drawn",
               s.hitKeys == [ua(0) + ":in", ua(2) + ":steps", ua(3) + ":in", ua(4) + ":reply", ua(6) + ":notes"] && s.currentKey == ua(6) + ":notes" && s.marksDrawn == 3,
               "hits=\(s.hitKeys.count) current=\(s.currentKey ?? "nil") drawn=\(s.marksDrawn)")
        shot("phone-search-here")

        s.submit(); await s.waitUntilSettled()
        report("the phone's arrows go round the matches", s.currentKey == ua(0) + ":in" && s.count == "1 of 5", "current=\(s.currentKey ?? "nil") count=\(s.count)")

        s.type("marmot"); await s.waitUntilSettled()
        if let at = s.hitKeys.firstIndex(of: ua(1) + ":reply") { s.chooseHit(at: at) }
        await until(5) { r.openKeys(of: ua(1)).contains("reply") && s.marksDrawn >= 1 }
        report("a word past a closed fold opens the fold on the phone and is marked", r.openKeys(of: ua(1)).contains("reply") && s.marksDrawn >= 1, "open=\(r.openKeys(of: ua(1)).sorted()) drawn=\(s.marksDrawn)")
        s.close()
        c.settle(); await wait(0.2)
        report("closing the search on the phone folds back what it opened and takes the marks off", !s.isOpen && !r.openKeys(of: ua(1)).contains("reply") && s.marksDrawn == 0,
               "open=\(s.isOpen) reply=\(r.openKeys(of: ua(1)).contains("reply")) drawn=\(s.marksDrawn)")

        s.open(.all)
        s.type("zanzibar"); await s.waitUntilSettled()
        report("the phone's search of all conversations lists the matches of the conversations it has loaded, and says how many that is", s.scope == .all && s.rowsListed == 5 && s.note.contains("(1 of 2)"),
               "scope=\(s.scope) rows=\(s.rowsListed) note=\(s.note)")
        r.show(session: B)
        await until(15) { r.phase == .ready && r.whole && r.session == B && s.loaded == 2 }
        await s.waitUntilSettled(); c.settle(); await wait(0.4)
        report("a conversation shown joins the search of all conversations: two groups, the newest first", s.groupsListed == ["Search B 1", "Search A 5"], "groups=\(s.groupsListed)")
        shot("phone-search-all")
        s.close()
        r.show(session: A)
        await until(15) { r.phase == .ready && r.whole && r.session == A }
    }
}
