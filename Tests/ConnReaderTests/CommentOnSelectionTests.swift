import Testing
import Foundation
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

// Slice Q9 task 2: "Comment on this" and Cmd+Enter with a selection. The page's rules are `selectedPassage`, `placeFloat` and `commentkey.js`: only a passage
// inside one reply, a pointer to that reply with the passage in it.

@Suite("Native reader Comment on this: the key and the place") struct CommentRuleTests {
    func key(_ code: UInt16, command: Bool = false, control: Bool = false, shift: Bool = false, option: Bool = false, isRepeat: Bool = false) -> Bool {
        CommentRules.isCommentKey(code: code, command: command, control: control, shift: shift, option: option, isRepeat: isRepeat)
    }

    @Test func commandOrControlWithReturnOrEnter() {
        #expect(key(36, command: true) && key(76, command: true) && key(36, control: true))
        #expect(!key(36), "Return alone is not it")
        #expect(!key(36, command: true, shift: true) && !key(36, command: true, option: true))
        #expect(!key(36, command: true, isRepeat: true), "held down, it is one comment")
        #expect(!key(0, command: true))
    }

    @Test func theButtonSitsUnderTheSelectionAndInsideTheView() {
        let size = CGSize(width: 160, height: 24)
        #expect(CommentRules.origin(under: CGRect(x: 100, y: 40, width: 80, height: 20), button: size, width: 640) == CGPoint(x: 100, y: 66))
        #expect(CommentRules.origin(under: CGRect(x: 600, y: 40, width: 30, height: 20), button: size, width: 640).x == 472, "never past the right side")
        #expect(CommentRules.origin(under: CGRect(x: 0, y: 40, width: 30, height: 20), button: size, width: 640).x == 8)
    }
}

/// The reader with a message bar on a made-up conversation of two replies.
@MainActor @Suite("Native reader Comment on this: the reader", .serialized) struct CommentOnSelectionTests {
    static let conv = "comments1"
    func uid(_ n: Int) -> String { FakeReaderData.uid(Self.conv, n) }

    func rig(bar: Bool = true) async throws -> (model: ReaderModel, bar: MessageBarModel?) {
        let first = FakeReaderData.exchange(Self.conv, 0, at: 1_796_000_000, reply: "We ship the new totals on Friday.", input: "When do we ship the totals?", steps: 0)
        let second = FakeReaderData.exchange(Self.conv, 1, at: 1_796_000_600, reply: "The refunds need one more check.", input: "And the refunds?", steps: 0)
        // A turn still being worked on: steps and an agent message, no reply.
        var third = FakeReaderData.exchange(Self.conv, 2, at: 1_796_001_200, reply: "", input: "Check the ledger", steps: 1)
        third["narration"] = ["Reading the ledger first."]
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("comment-\(UUID().uuidString)")
        try FakeReaderData.write([FakeReaderData.Conversation(id: Self.conv, pane: "Comments", exchanges: [first, second, third])], to: dir)
        let m = ReaderModel(source: FolderReaderSource(folder: dir), cacheDir: nil)
        let b = bar ? MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: FixtureSender()) : nil
        m.bar = b
        #if os(macOS)
        m.controller.container.frame = CGRect(x: 0, y: 0, width: 640, height: 700)
        #endif
        m.show(session: Self.conv)
        try await waitOnMain({ m.phase == .ready && m.whole }, sourceLocation: #_sourceLocation)
        return (m, b)
    }

    /// The range of `words` as they stand in the reader's text.
    func range(_ m: ReaderModel, _ words: String) -> NSRange { (m.controller.storage.string as NSString).range(of: words) }

    @Test func aPassageInAReplyPointsTheBarAtThatReplyWithThePassage() async throws {
        let r = try await rig()
        r.model.controller.selectedRange = range(r.model, "new totals")
        #expect(r.model.controller.commentOnSelection())
        #expect(r.bar?.target?.title.hasPrefix("Reply to ") == true)
        #expect(r.bar?.target?.passage == "new totals")
        #expect(r.bar?.target?.pointer.contains("new totals") == true)
    }

    @Test func aPassageOutsideOneReplyIsNotCommented() async throws {
        let r = try await rig()
        let c = r.model.controller
        c.selectedRange = range(r.model, "do we ship")
        #expect(!c.commentOnSelection(), "your own message is not a reply")
        let from = range(r.model, "new totals").location, to = NSMaxRange(range(r.model, "one more check"))
        c.selectedRange = NSRange(location: from, length: to - from)
        #expect(!c.commentOnSelection(), "two replies are no one reply")
        c.selectedRange = NSRange(location: range(r.model, "new totals").location, length: 0)
        #expect(!c.commentOnSelection(), "a caret is no passage")
        #expect(r.bar?.target == nil)
    }

    @Test func theCardOfATurnWithNoReplyHasNothingToComment() async throws {
        let r = try await rig()
        let words = range(r.model, "Reading the ledger")
        try #require(words.location != NSNotFound, "the agent message is drawn")
        r.model.controller.selectedRange = words
        #expect(!r.model.controller.commentOnSelection())
        #expect(r.bar?.target == nil)
    }

    @Test func withoutAMessageBarThereIsNothingToComment() async throws {
        let r = try await rig(bar: false)
        r.model.controller.selectedRange = range(r.model, "new totals")
        #expect(!r.model.controller.commentOnSelection())
    }

    #if os(macOS)
    @Test func theButtonComesUnderAPassageAMouseSelectedAndGoesWithTheSelection() async throws {
        let r = try await rig()
        let c = r.model.controller
        // A mouse selection is also copied: to a pasteboard of this test's own, never the owner's.
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        c.codePasteboard = board
        c.settle()
        c.selectedRange = range(r.model, "new totals")
        #expect(c.commentButtonFrame == nil, "a selection made by code offers nothing")
        c.mouseSelectionEnded()
        let button = try #require(c.commentButtonFrame), words = try #require(c.commentSelectionFrame)
        #expect(button.minY == words.maxY + 6)
        #expect(button.width > 0 && button.height > 0)
        c.selectedRange = NSRange(location: 0, length: 0)
        #expect(c.commentButtonFrame == nil)
    }

    @Test func commentingDropsTheCopyThatWasWaiting() async throws {
        let r = try await rig()
        let c = r.model.controller
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        c.codePasteboard = board
        c.selectedRange = range(r.model, "new totals")
        c.mouseSelectionEnded()
        #expect(r.model.copyOnSelect.isWaiting)
        #expect(c.commentOnSelection())
        #expect(!r.model.copyOnSelect.isWaiting)
    }

    @Test func aCommentRefusedInTheUndoWindowKeepsTheButtonAndTheWaitingCopy() async throws {
        let r = try await rig()
        let c = r.model.controller, bar = try #require(r.bar)
        let board = NSPasteboard.withUniqueName()
        defer { board.releaseGlobally() }
        c.codePasteboard = board
        bar.text = "Hold on"
        bar.press()
        #expect(bar.isHeld)
        c.settle()
        c.selectedRange = range(r.model, "new totals")
        c.mouseSelectionEnded()
        #expect(c.commentOnSelection(), "the key is still this one's, so no other box's Send gets it")
        #expect(bar.target == nil)
        #expect(c.commentButtonFrame != nil && r.model.copyOnSelect.isWaiting)
        bar.undo()
    }

    @Test func theKeyMonitorTakesTheKeyOnlyWithAPassageAndTheKeyboard() async throws {
        let r = try await rig()
        let c = r.model.controller
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        defer { withExtendedLifetime(window) {} }
        let content = try #require(window.contentView)
        content.addSubview(c.container)
        let tv = try #require(c.hostedTextView)
        #expect(c.watchesCommentKey)
        func key(_ flags: NSEvent.ModifierFlags = [.command], repeated: Bool = false) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36))
        }
        let press = try key(), bare = try key([]), held = try key(repeated: true)
        window.makeFirstResponder(tv)
        c.selectedRange = NSRange(location: 0, length: 0)
        #expect(c.passCommentKey(press) != nil, "no passage: the key goes on")
        c.selectedRange = range(r.model, "new totals")
        #expect(c.passCommentKey(bare) != nil, "a bare Return is not the key")
        window.makeFirstResponder(nil)
        #expect(c.passCommentKey(press) != nil, "without the keyboard the key goes on")
        window.makeFirstResponder(tv)
        #expect(c.passCommentKey(press) == nil)
        #expect(r.bar?.target != nil)
        #expect(c.passCommentKey(held) == nil, "a held key's repeat is taken")
        window.makeFirstResponder(nil)
        #expect(c.passCommentKey(held) == nil, "and still taken once the keyboard has left the text")
        #expect(c.passCommentKey(press) != nil, "a fresh press there goes on")
        #expect(c.passCommentKey(held) != nil, "and so do its repeats")
        c.container.removeFromSuperview()
        #expect(!c.watchesCommentKey, "out of a window, no monitor is left")
    }

    /// A table cell with words selected is a text of its own inside the reader's, with the keyboard. A plain text view stands in for it here; the UI check drives a real cell.
    @Test func wordsSelectedInATextInsideTheReaderKeepTheKeyAndCommentNothing() async throws {
        let r = try await rig()
        let c = r.model.controller
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 700), styleMask: [.borderless], backing: .buffered, defer: false)
        defer { withExtendedLifetime(window) {} }
        let content = try #require(window.contentView)
        content.addSubview(c.container)
        defer { c.container.removeFromSuperview() }
        let tv = try #require(c.hostedTextView)
        let cell = NSTextView(frame: NSRect(x: 10, y: 10, width: 200, height: 20))
        cell.string = "apples 3"
        tv.addSubview(cell)
        defer { cell.removeFromSuperview() }
        func key(repeated: Bool = false) throws -> NSEvent {
            try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                          context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: repeated, keyCode: 36))
        }
        let press = try key(), held = try key(repeated: true)
        #expect(window.makeFirstResponder(cell))
        cell.setSelectedRange(NSRange(location: 0, length: 0))
        #expect(c.passCommentKey(press) != nil, "nothing selected there: the key goes on")
        cell.setSelectedRange(NSRange(location: 0, length: 6))
        #expect(c.passCommentKey(press) == nil, "words selected there: no Send gets the key")
        #expect(c.passCommentKey(held) == nil, "nor a held key's repeat")
        #expect(r.bar?.target == nil, "and nothing is commented")
    }
    #endif
}
