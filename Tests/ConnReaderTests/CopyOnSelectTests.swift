import Testing
import Foundation
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

/// Copy on select: the toggle, the wait, the repeat rule and what is written where, driven by a clock of the test's own and a writer that records. Nothing
/// here writes to the system pasteboard.
@Suite("Native reader: copy on select", .serialized) @MainActor struct CopyOnSelectTests {
    /// Waits for what another task does. A wait that succeeds returns at once; it is long because the whole unit run shares one main actor, which can be away for most of a minute.
    func until(_ done: () -> Bool) async { let t = Date(); while !done() && Date().timeIntervalSince(t) < 180 { try? await Task.sleep(nanoseconds: 20_000_000) } }

    @MainActor final class Clock {
        var time = 0
        var next = 1
        var timers: [Int: (at: Int, fn: @MainActor () -> Void)] = [:]
        func make() -> (@escaping @MainActor (CopyOnSelect.Job) -> Void) -> SelectCopyRules.Wait<CopyOnSelect.Job> {
            { run in
                SelectCopyRules.Wait<CopyOnSelect.Job>(setTimer: { [unowned self] s, fn in let id = next; next += 1; timers[id] = (time + Int((s * 1000).rounded()), fn); return id },
                                                       clearTimer: { [unowned self] id in timers[id] = nil },
                                                       now: { [unowned self] in Double(time) / 1000 }, run: run)
            }
        }
        func advance(_ ms: Int) {
            let end = time + ms
            while let due = timers.filter({ $0.value.at <= end }).min(by: { $0.value.at < $1.value.at }) { time = due.value.at; timers[due.key] = nil; due.value.fn() }
            time = end
        }
    }

    /// A copy-on-select on a text of its own: `select` is what the view's selection is, `written` is what reached the clipboard.
    @MainActor final class Lab {
        let clock = Clock()
        var selected = NSRange(location: 0, length: 0)
        var written: [String] = []
        let copy: CopyOnSelect
        let words = "First sentence here. Second one there.\nA third line." as NSString
        init() {
            copy = CopyOnSelect(makeWait: clock.make())
            copy.noteSeconds = 0.05
            copy.selection = { [unowned self] in selected }
            copy.text = { [unowned self] in words.substring(with: $0) }
            copy.write = { [unowned self] in written.append($0) }
        }
        /// A mouse selection that ended on a range.
        func select(_ location: Int, _ length: Int) { selected = NSRange(location: location, length: length); copy.selectionEnded() }
    }

    @Test func aSelectionIsCopiedOnceAfterTheWaitAndTheNoteShowsAndGoes() async throws {
        let lab = Lab()
        lab.select(0, 14)
        #expect(lab.copy.isWaiting && lab.written.isEmpty)
        lab.clock.advance(799)
        #expect(lab.written.isEmpty)
        lab.clock.advance(1)
        #expect(lab.written == ["First sentence"] && !lab.copy.isWaiting && lab.copy.copied)
        // The note goes after 50 ms of the real clock; on a busy Mac the timer can be late, so the wait is for the note to go, not for a fixed time.
        try await waitOnMain({ !lab.copy.copied }, sourceLocation: #_sourceLocation)
    }

    @Test func theSameSelectionTwiceIsCopiedOnceAndAnotherOneIsCopied() {
        let lab = Lab()
        lab.select(0, 14); lab.clock.advance(800)
        lab.select(0, 14); lab.clock.advance(800)
        #expect(lab.written == ["First sentence"], "the same selection again is not copied again")
        lab.select(21, 10); lab.clock.advance(800)
        #expect(lab.written == ["First sentence", "Second one"])
    }

    @Test func aNewSelectionInsideTheWaitReplacesTheOneWaitingAndAClickElsewhereDropsIt() {
        let lab = Lab()
        lab.select(0, 5); lab.clock.advance(300)
        lab.select(6, 8); lab.clock.advance(800)
        #expect(lab.written == ["sentence"], "only the second selection was copied")
        lab.select(0, 5); lab.clock.advance(300)
        lab.select(2, 0)  // a click: the selection is empty
        lab.clock.advance(2000)
        #expect(lab.written == ["sentence"] && !lab.copy.isWaiting, "a click elsewhere in the wait leaves the clipboard as it was")
    }

    @Test func aSelectionThatMovedOrWentDuringTheWaitIsNotCopied() {
        let lab = Lab()
        lab.select(0, 5); lab.clock.advance(300)
        lab.selected = NSRange(location: 0, length: 0)  // cleared by code (another conversation, a find)
        lab.clock.advance(1000)
        #expect(lab.written.isEmpty)
        lab.select(0, 5); lab.clock.advance(300)
        lab.selected = NSRange(location: 6, length: 4)
        lab.clock.advance(1000)
        #expect(lab.written.isEmpty)
    }

    @Test func anEmptyOrBlankSelectionIsNeverCopied() {
        let lab = Lab()
        lab.select(5, 0); lab.clock.advance(1000)
        lab.select(20, 1); lab.clock.advance(1000)  // one space
        #expect(lab.written.isEmpty && !lab.copy.isWaiting)
    }

    @Test func withTheToggleOffNothingIsCopiedAndTurningItOffInTheWaitDropsTheCopy() {
        let lab = Lab()
        var saved: [Bool] = []
        lab.copy.onEnabledChanged = { saved.append($0) }
        lab.copy.enabled = false
        lab.select(0, 14); lab.clock.advance(2000)
        #expect(lab.written.isEmpty && saved == [false])
        lab.copy.enabled = true
        lab.copy.enabled = true
        #expect(saved == [false, true], "a change is told once, a same value is not a change")
        lab.select(0, 14); lab.clock.advance(300)
        lab.copy.enabled = false
        lab.clock.advance(2000)
        #expect(lab.written.isEmpty && !lab.copy.isWaiting)
    }

    @Test func itIsOnByDefault() { #expect(CopyOnSelect().enabled) }

    #if os(macOS)
    /// The real controller: a selection made through `selectedRange` (a find, a jump) never copies; the mouse hook does, to the controller's own pasteboard.
    @Test func aSelectionMadeByCodeNeverCopiesAndOneEndedByTheMouseWritesToTheControllersPasteboardOnly() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("reader-copy-\(UUID().uuidString)")
        let id = "00000000-0000-4000-8000-000000000001"
        try FakeReaderData.write([.init(id: id, pane: "Shapes", exchanges: FakeReaderData.fixtureExchanges(id: id))], to: dir)
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        m.show(session: id)
        try await waitOnMain({ m.phase == .ready && m.whole }, sourceLocation: #_sourceLocation)
        let c = m.controller
        let clock = Clock()
        let copy = CopyOnSelect(makeWait: clock.make())
        copy.attach(c)
        let board = NSPasteboard(name: NSPasteboard.Name("conn.test.copy-on-select.\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        c.codePasteboard = board
        let before = NSPasteboard.general.changeCount
        // By code: a find shows a match by selecting it.
        let hit = try #require(c.search("Nested").first)
        c.show(hit)
        clock.advance(2000)
        #expect(board.string(forType: .string) == nil && !copy.isWaiting, "a selection made by code is never a copy")
        // By the mouse: the hook the text view calls after its tracking of the drag.
        let range = NSRange(location: c.selectedRange.location, length: 6)
        c.selectedRange = range
        c.mouseSelectionEnded()
        #expect(copy.isWaiting)
        clock.advance(800)
        #expect(board.string(forType: .string) == c.copyText(range) && board.string(forType: .string)?.isEmpty == false)
        #expect(NSPasteboard.general.changeCount == before, "the owner's clipboard was not touched")
        // A selection across the wide table copies the table as tab-separated rows, as Cmd+C does.
        let all = c.range(ofTurns: 0, through: 0)
        c.selectedRange = all
        c.mouseSelectionEnded(); clock.advance(800)
        #expect(board.string(forType: .string) == c.copyText(all) && NSPasteboard.general.changeCount == before)
    }
    #endif
}
