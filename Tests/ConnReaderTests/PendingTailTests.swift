import Testing
import Foundation
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

/// The faded copies after the last turn (ROADMAP N174): text that is no turn. Every edit at the end keeps them last, no turn's range reaches into
/// them, and a copy of the text leaves their buttons out.
@Suite("Native reader: the faded copies after the last turn") @MainActor struct PendingTailTests {
    func built(_ uid: String, _ reply: String) -> TurnText { TurnTextMaker.make(Turn(uid: uid, reply: reply, verdict: "no-action"), open: []) }

    func copy(_ id: Int, _ text: String, actions: [SendStatusLine.Action] = []) -> PendingCopy {
        PendingCopy(id: id, line: SendStatusLine(stage: .delivered, say: "Sent 14:02", hint: "", actions: actions), text: text, pointed: false)
    }

    @Test func theyStayLastThroughEveryEditAndNoTurnHoldsThem() {
        let c = ReaderController()
        c.install([built("a", "First reply.")])
        c.showSent([copy(1, "the sent words")], follow: false)
        #expect(c.sentText.contains("You  Sent 14:02") && c.sentText.contains("the sent words") && c.turnCount == 1)
        c.append([built("b", "Second reply.")])
        #expect(c.sentText.contains("the sent words") && !c.sentText.contains("Second reply."))
        #expect(c.turnText("b").contains("Second reply.") && !c.turnText("b").contains("the sent words"))
        c.replaceTurn(at: 1, with: built("b", "Second reply, longer than it was before."))
        #expect(c.turnText("b").contains("longer than it was") && !c.turnText("b").contains("the sent words"))
        c.replace(fromTurn: 1, with: [built("b", "Again.")])
        #expect(c.sentText.contains("the sent words") && c.turnText("b").contains("Again."))
        c.replace(fromTurn: 1, with: [])
        #expect(c.sentText.contains("the sent words") && c.turnCount == 1)
        c.showSent([], follow: false)
        #expect(c.sentText.isEmpty && !c.showsSent && !c.storage.string.contains("the sent words"))
    }

    @Test func anotherTextStartsWithNone() {
        let c = ReaderController()
        c.install([built("a", "First.")])
        c.showSent([copy(1, "the sent words")], follow: false)
        c.install([built("z", "Elsewhere.")])
        #expect(!c.showsSent && c.sentText.isEmpty)
    }

    @Test func theButtonsAreLinksOfTheirOwnAndACopyLeavesThemOut() {
        let c = ReaderController()
        c.install([built("a", "First.")])
        c.showSent([copy(3, "two\nlines", actions: [.undo, .now])], follow: false)
        let storage = c.storage
        let undo = (storage.string as NSString).range(of: "Undo")
        let url = storage.attribute(.link, at: undo.location, effectiveRange: nil) as? URL
        #expect(url.flatMap { ReaderAction($0) } == .sent(.undo, 3))
        var said: (SendStatusLine.Action, Int)?
        c.onSent = { said = ($0, $1) }
        if let url { c.activate(url, at: undo.location) }
        #expect(said?.0 == .undo && said?.1 == 3)
        let text = c.mirror.copyText(storage, range: NSRange(location: 0, length: storage.length))
        #expect(text.contains("two") && text.contains("lines") && !text.contains("Undo") && !text.contains("Send now"))
    }
}
