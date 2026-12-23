// `--ui-check` steps for slice C5 of the native reader: links to other sessions and to keys, and copy on select (README "The native reader").
// Everything runs in this process on made-up conversations in a temporary folder (`FakeReaderData`, the links conversations); copy on select writes to
// a pasteboard of this run's own and the owner's clipboard is never touched; no real mouse is used (the mouse hook is reached through the controller's
// selection entry), so nothing takes focus.
//   CONN_UI_CHECK_ONLY=native-reader-links ./run.sh --fixture --native-reader --ui-check     these steps alone
//   CONN_UI_CHECK_SHOT_DIR=<folder>                                                          pictures of the links, light and dark
//   CONN_NATIVE_READER_CHECK_TURNS=<n>                                                       a smaller long conversation (default 3009)
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderLinksCheck {
    static func link(session id: String) -> String { "conn-reader:turn?a=session&v=\(id)" }
    static func link(key turn: String) -> String { "conn-reader:turn?a=key&v=\(turn)" }

    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader links (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let reader = model.nativeReader, c = reader.controller
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, appearance: model.appearance, copy: reader.copyOnSelect.enabled)
        let ms = NativeReaderCheck.ms
        let until = NativeReaderCheck.until

        // The Reader column shows the native reader, on the fixture's shapes agent (as the other native reader check does), then moves to this check's folder.
        model.nativeReaderOn = true
        if model.watchOn { model.watchOn = false }
        model.showWeb = true
        model.webTab = .reader
        model.appearance = .light   // the "light" pictures are light whatever the Mac's own setting is (the end puts it back)
        guard let agent = model.snapshot.agents.first(where: { $0.sessionID == FakeReaderData.fixtureSessions[0] }) else {
            report("native reader links: the fixture has the agent of the shapes conversation", false, "no agent with session \(FakeReaderData.fixtureSessions[0])"); return
        }
        guard await NativeReaderCheck.follow(agent.id, session: FakeReaderData.fixtureSessions[0], model: model, wait: wait) else {
            report("native reader links: the Reader column shows the chosen agent's conversation before this check's own", false, "phase=\(reader.phase) session=\(reader.session ?? "nil")"); return
        }

        let src = FakeReaderData.linksSession, target = FakeReaderData.linksTarget, late = FakeReaderData.linksLate
        func u(_ n: Int) -> String { FakeReaderData.uid(src, n) }
        func sessionLinks(_ id: String, turn n: Int) -> Int { c.linkCount(prefix: link(session: id), inTurn: u(n)) }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-links-\(getpid())")
        let dir = base.appendingPathComponent("live")
        func write(_ convs: [FakeReaderData.Conversation]) { try? FakeReaderData.write(convs, to: dir) }
        write([FakeReaderData.linksConversation(), FakeReaderData.linksTargetConversation()])
        let sourceBefore = reader.source
        let wiring = reader.onOpenSession
        reader.source = FolderReaderSource(folder: dir)
        reader.show(session: src)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == src && reader.turnCount == 10 }
        c.settle(); await wait(0.5)

        // 1. A pane label in a reply is a link, as is a code span that is only the label; the label of a conversation not in the list, the reply's own
        // label, a code block, a command and a path are not. A full session id links; a label behind a fold links when the fold opens.
        let counts = (prose: sessionLinks(target, turn: 0), late: sessionLinks(late, turn: 0), own: sessionLinks(src, turn: 0), id: sessionLinks(target, turn: 1), notLinks: sessionLinks(target, turn: 4), plain: sessionLinks(target, turn: 9))
        report("native reader links: a pane label in prose and a code span that is only a label are links to that conversation, an id too",
               counts.prose == 2 && counts.id == 1, "turn 0 label links=\(counts.prose) turn 1 id links=\(counts.id)")
        report("native reader links: a label the list does not have, the reply's own label, a code block, a command and a path are not links",
               counts.late == 0 && counts.own == 0 && counts.notLinks == 0 && counts.plain == 0, "late=\(counts.late) own=\(counts.own) code/command/path=\(counts.notLinks) plain=\(counts.plain)")
        let foldedBefore = sessionLinks(target, turn: 5)
        reader.toggle("reply", atTurn: 5); c.settle(); await wait(0.2)
        let foldedAfter = sessionLinks(target, turn: 5)
        reader.toggle("reply", atTurn: 5); c.settle()
        report("native reader links: a label behind a closed fold is a link once the fold opens", foldedBefore == 0 && foldedAfter == 1, "closed=\(foldedBefore) open=\(foldedAfter)")
        report("native reader links: the text view is still TextKit 2 after the links were made", c.isTextKit2, "textKit2=\(c.isTextKit2)")
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-links-light.png")
        model.appearance = .dark; await wait(0.6)
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-links-dark.png")
        c.scrollToTurn(uid: u(3)); c.settle(); await wait(0.4)
        await shot(model, "native-reader-links-keys-dark.png")
        model.appearance = .light; await wait(0.4)
        c.scrollToTurn(uid: u(3)); c.settle(); await wait(0.3)
        await shot(model, "native-reader-links-keys-light.png")

        // 2. A click on a session link asks the app to show that conversation: first what the model hands over, then the app's own wiring.
        var opened: [String] = []
        reader.onOpenSession = { opened.append($0) }
        let sessionURL = link(session: target)
        let at = c.offset(ofLink: sessionURL, inTurn: u(0)) ?? 0
        let clicked = c.activate(link: sessionURL, atOffset: at)
        report("native reader links: a click on a session link hands over that conversation's id", clicked && opened == [target], "clicked=\(clicked) opened=\(opened)")
        reader.onOpenSession = wiring
        _ = c.activate(link: sessionURL, atOffset: at)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == target }
        report("native reader links: with the app's own wiring the click shows that conversation in the Reader column", reader.session == target && reader.phase == .ready && reader.title == FakeReaderData.linksTargetLabel,
               "session=\(reader.session ?? "none") title=\(reader.title) phase=\(reader.phase)")
        reader.show(session: src)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == src && reader.turnCount == 10 }
        c.settle(); await wait(0.4)

        // 3. A key link scrolls to the reply that asked the key, from anywhere in the conversation. A key nobody asked is not a link.
        let ask = FakeReaderData.linksAskTurn(), keyURL = link(key: ask)
        let keyLinks = c.linkCount(prefix: "conn-reader:turn?a=key", inTurn: u(3)), askLinks = c.linkCount(prefix: "conn-reader:turn?a=key", inTurn: u(2))
        c.scrollToBottom(); c.settle(); await wait(0.4)
        let farTop = c.turnTop(uid: ask) ?? .nan
        let keyAt = c.offset(ofLink: keyURL, inTurn: u(3)) ?? 0
        let keyClicked = c.activate(link: keyURL, atOffset: keyAt)
        c.settle(); await wait(0.4)
        let nearTop = c.turnTop(uid: ask) ?? .nan
        report("native reader links: a key the reply names (E1, E2, not the E3 nobody asked) is a link, and the asking reply links nothing", keyLinks == 2 && askLinks == 0, "turn 3 key links=\(keyLinks) asking turn key links=\(askLinks)")
        report("native reader links: a click on a key link scrolls to the reply that asked it", keyClicked && !reader.pinMissed && abs(nearTop - 8) < 6 && farTop < -50,
               "the asking turn's top was \(Int(farTop)) pt, now \(Int(nearTop)) pt from the window's top")

        // 4. A label that comes into the list later becomes a link with nothing built again, and one that goes loses it.
        let built = reader.stats.built, text = c.storage.string, edits = c.sessionLinkEdits
        write([FakeReaderData.linksConversation(), FakeReaderData.linksTargetConversation(), FakeReaderData.linksLateConversation()])
        await reader.pollOnce(); c.settle(); await wait(0.3)
        let appeared = sessionLinks(late, turn: 0), editedOnce = c.sessionLinkEdits - edits
        c.scrollToTurn(uid: u(0)); c.settle(); await wait(0.3)
        await shot(model, "native-reader-links-late-light.png")
        write([FakeReaderData.linksConversation(), FakeReaderData.linksTargetConversation()])
        await reader.pollOnce(); c.settle(); await wait(0.3)
        let gone = sessionLinks(late, turn: 0), editedTwice = c.sessionLinkEdits - edits
        report("native reader links: a label that comes into the list later is a link at once, with no turn built again, and one that goes loses it",
               appeared == 1 && gone == 0 && reader.stats.built == built && c.storage.string == text && editedOnce == 1 && editedTwice == 2 && c.isTextKit2,
               "link after=\(appeared) after it left=\(gone) turnsEdited=\(editedOnce),\(editedTwice) built \(built) to \(reader.stats.built) textChanged=\(c.storage.string != text)")

        // 5. Copy on select, to a pasteboard of this run's own: it waits 0.8 s, copies once for the same selection twice, honours the toggle and never copies
        // an empty selection or one made by code.
        let copy = reader.copyOnSelect
        let board = NSPasteboard(name: NSPasteboard.Name("conn.native-reader-links.\(getpid())"))
        c.codePasteboard = board
        let general = NSPasteboard.general.changeCount
        func choose(_ words: String, turn n: Int) -> NSRange {
            guard let start = c.turnStart(u(n)) else { return NSRange(location: 0, length: 0) }
            let r = (c.storage.string as NSString).range(of: words, range: NSRange(location: start, length: c.storage.length - start))
            return r.location == NSNotFound ? NSRange(location: 0, length: 0) : r
        }
        copy.enabled = true
        let sentence = choose("is the one to read", turn: 1)
        c.selectedRange = sentence
        await wait(1.2)
        let byCode = board.string(forType: .string)
        c.mouseSelectionEnded()
        await wait(0.4)
        let early = board.string(forType: .string)
        await wait(0.7)
        let copied = board.string(forType: .string), note = copy.copied
        await shot(model, "native-reader-links-copied-light.png")   // the note shows for about a second: this picture is taken inside it
        report("native reader links: a selection made by code never copies, one ended by the mouse copies after the 0.8 s wait, and Copied shows",
               byCode == nil && early == nil && copied == "is the one to read" && note, "byCode=\(byCode ?? "nothing") after 0.4 s=\(early ?? "nothing") after 1.1 s=\(copied ?? "nothing") note=\(note)")
        let changes = board.changeCount
        c.mouseSelectionEnded(); await wait(1.2)
        report("native reader links: the same selection ended again is not copied again", board.changeCount == changes, "pasteboard changes \(changes) to \(board.changeCount)")
        await wait(0.6)
        report("native reader links: the Copied note goes after about a second", !copy.copied, "copied=\(copy.copied)")
        copy.enabled = false
        let other = choose("The log of", turn: 1)
        c.selectedRange = other; c.mouseSelectionEnded(); await wait(1.2)
        let off = board.string(forType: .string)
        let savedPref = AppModel.defaults.object(forKey: NativeReader.copyOnSelectKey) as? Bool
        copy.enabled = true
        let onPref = AppModel.defaults.object(forKey: NativeReader.copyOnSelectKey) as? Bool
        report("native reader links: with the toggle off a selection is not copied, and the toggle is kept in the preferences", off == "is the one to read" && savedPref == false && onPref == true,
               "board=\(off ?? "nothing") preference off=\(savedPref.map(String.init) ?? "unset") on=\(onPref.map(String.init) ?? "unset")")
        c.selectedRange = NSRange(location: other.location + 2, length: 0)
        c.mouseSelectionEnded(); await wait(1.2)
        c.selectedRange = choose(" ", turn: 6)   // one space: a blank selection
        c.mouseSelectionEnded(); await wait(1.2)
        report("native reader links: an empty selection is not copied", board.string(forType: .string) == "is the one to read", "board=\(board.string(forType: .string) ?? "nothing")")
        c.selectedRange = other; c.mouseSelectionEnded()
        c.selectedRange = NSRange(location: other.location, length: 0); c.mouseSelectionEnded()
        await wait(1.2)
        report("native reader links: a click elsewhere inside the wait drops the copy", board.string(forType: .string) == "is the one to read", "board=\(board.string(forType: .string) ?? "nothing")")
        report("native reader links: the person's clipboard was not touched", NSPasteboard.general.changeCount == general, "general pasteboard change count \(general) to \(NSPasteboard.general.changeCount)")
        c.codePasteboard = .general
        board.releaseGlobally()
        c.selectedRange = NSRange(location: 0, length: 0)

        // 5b. The model of a Watch column (slice E2): a key link goes to the asking reply as in the Reader column, its session names are plain text (it has
        // no door to show another conversation until E2's task 8, and a link that opens nothing is not drawn), and copy on select is one setting with the
        // Reader column's, whichever pill changes it.
        if let make = model.watch.makeNativeModel {
            let pane = make()
            let paneCopy = pane.copyOnSelect
            reader.copyOnSelect.enabled = true
            let followsOn = paneCopy.enabled
            reader.copyOnSelect.enabled = false
            let followsOff = !paneCopy.enabled
            reader.copyOnSelect.enabled = true
            let followsBack = paneCopy.enabled
            paneCopy.enabled = false
            let leadsOff = !reader.copyOnSelect.enabled && AppModel.defaults.object(forKey: NativeReader.copyOnSelectKey) as? Bool == false
            paneCopy.enabled = true
            let leadsBack = reader.copyOnSelect.enabled
            pane.source = FolderReaderSource(folder: dir)
            pane.show(session: src)
            _ = await until(wait, 15) { pane.phase == .ready && pane.whole && pane.session == src && pane.turnCount == 10 }
            let pc = pane.controller
            let paneSession = pc.linkCount(prefix: link(session: target), inTurn: u(0)), paneKeys = pc.linkCount(prefix: "conn-reader:turn?a=key", inTurn: u(3))
            report("native reader links: a Watch column's model has no door to another session and so draws none, and its key links work",
                   pane.onOpenSession == nil && paneSession == 0 && paneKeys == 2 && pane.turnCount == 10, "door=\(pane.onOpenSession != nil) session links=\(paneSession) key links=\(paneKeys) turns=\(pane.turnCount)")
            report("native reader links: copy on select is one saved setting, changed from the Reader column or a Watch column",
                   followsOn && followsOff && followsBack && leadsOff && leadsBack, "on=\(followsOn) off=\(followsOff) on again=\(followsBack) from the column off=\(leadsOff) on=\(leadsBack)")
        } else {
            report("native reader links: a Watch column's model has no door to another session and shares copy on select", false, "the app has no native column model")
        }

        // 6. A long conversation: cold open, a label that comes into the list, a live turn that names one.
        let turns = Int(ProcessInfo.processInfo.environment["CONN_NATIVE_READER_CHECK_TURNS"] ?? "") ?? 3009
        let bigID = "00000000-0000-4000-8000-0000000000c8"
        var big = FakeReaderData.linksLongExchanges(id: bigID, turns: turns)
        func writeBig(late withLate: Bool) {
            var all = [FakeReaderData.linksConversation(), FakeReaderData.linksTargetConversation(), .init(id: bigID, pane: "fm-links-long-run", exchanges: big)]
            if withLate { all.append(FakeReaderData.linksLateConversation()) }
            write(all)
        }
        writeBig(late: false)
        if let dir = reader.cacheDir { try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(bigID).turns")) }
        let load0 = ProcessInfo.processInfo.systemUptime
        reader.show(session: bigID)
        _ = await until(wait, 120) { reader.phase == .ready && reader.whole && reader.turnCount == turns }
        let cold = reader.stats
        let named = (0..<turns).filter { $0 % 5 == 0 }.count, withLate = (0..<turns).filter { $0 % 50 == 0 }.count
        func inBig(_ id: String, _ n: Int) -> Int { c.linkCount(prefix: link(session: id), inTurn: FakeReaderData.uid(bigID, n)) }
        report("native reader links: a \(turns)-turn conversation opens cold with the links in place",
               reader.turnCount == turns && cold.wholePaint != nil && (cold.firstPaint ?? 99) < 3 && inBig(target, 0) == 1 && inBig(target, 5) == 1 && inBig(target, 4) == 0,
               "first=\(ms(cold.firstPaint)) whole=\(ms(cold.wholePaint)) built=\(cold.built) turns naming a label=\(named) load \(String(format: "%.2f", ProcessInfo.processInfo.systemUptime - load0)) s")
        c.scrollToTurn(uid: FakeReaderData.uid(bigID, 1000)); c.settle(); await wait(0.3)
        // The list gains a tab that 61 of the replies name: only those are edited, in place, and quickly.
        let editsBefore = c.sessionLinkEdits, builtBefore = reader.stats.built, textBefore = c.length
        writeBig(late: true)
        let t0 = Date()
        await reader.pollOnce()
        let appliedMs = Date().timeIntervalSince(t0) * 1000
        let editedLong = c.sessionLinkEdits - editsBefore
        report("native reader links: a tab that comes into the list of a \(turns)-turn conversation edits only the turns that name it, in place",
               editedLong == withLate && inBig(late, 0) == 1 && inBig(late, 1) == 0 && c.length == textBefore && reader.stats.built == builtBefore && appliedMs < 1500 && c.isTextKit2,
               "turnsEdited=\(editedLong) expected=\(withLate) poll+edit=\(String(format: "%.0f", appliedMs)) ms textChanged=\(c.length != textBefore) textKit2=\(c.isTextKit2)")
        // An index that only moved counts and times edits nothing (the stamp of the long conversation moves with the new turn below, its labels do not).
        big += FakeReaderData.linksLongExchanges(id: bigID, turns: 1).map { var e = $0; e["uid"] = FakeReaderData.uid(bigID, turns); e["reply"] = "A live turn naming \(FakeReaderData.linksTargetLabel) now."; return e }
        let editsAfterIndex = c.sessionLinkEdits
        writeBig(late: true)
        c.scrollToBottom(); c.settle(); await wait(0.3)
        let t1 = Date()
        await reader.pollOnce(); _ = await until(wait, 10) { reader.turnCount == turns + 1 }
        let liveMs = Date().timeIntervalSince(t1) * 1000
        c.settle(); await wait(0.3)
        report("native reader links: a live turn that names a tab is a link as it is appended, and the list that only moved edits nothing", reader.turnCount == turns + 1 && inBig(target, turns) == 1 && c.sessionLinkEdits == editsAfterIndex,
               "turns=\(reader.turnCount) link in the live turn=\(inBig(target, turns)) turnsEdited=\(c.sessionLinkEdits - editsAfterIndex) poll+apply=\(String(format: "%.0f", liveMs)) ms")

        // Back as it was.
        reader.source = sourceBefore
        reader.onOpenSession = wiring
        copy.enabled = saved.copy
        model.nativeReaderOn = saved.on
        model.showWeb = saved.web
        model.webTab = saved.tab
        model.appearance = saved.appearance
        await wait(0.3)
        try? FileManager.default.removeItem(at: base)
        if let dir = reader.cacheDir { try? FileManager.default.removeItem(at: dir.appendingPathComponent("\(bigID).turns")) }
    }
}
