// The phone check's steps for slice Q3 (the turn look): the bubbles and cards are drawn by one canvas that lies under the text view's own views, on the phone as on the
// Mac. What only a simulator run can show is where UIKit draws the selection highlight relative to a view at index 0 of the text view (the spike for this slice could not
// see it), so a selection across two cards is photographed, and the canvas is checked to be the first subview. The same entry points as Conn's `native-reader-q3` check, on
// the "Folds" conversation (the chrome one: an open ask, each tag, code boxes, a table, steps).
import Foundation
import SwiftUI
import UIKit

extension PhoneCheck {
    func cardsSteps() async {
        let r = store.reader, c = r.controller
        let chrome = PhoneStore.foldsID
        func cu(_ n: Int) -> String { FakeReaderData.uid(chrome, n) }
        r.show(session: chrome)
        await until(15) { r.phase == .ready && r.whole && r.session == chrome && r.turnCount == 13 }
        c.settle(); await wait(0.5)
        c.scrollToTurn(uid: cu(0)); c.settle(); await wait(0.4); c.settle()

        let width = c.textView?.bounds.width ?? 0
        let infos = c.cardInfos, pills = c.pillInfos
        report("the phone draws the bubbles and cards of the turns in view, inside the page's side padding",
               infos.contains { $0.kind == 1 } && infos.contains { $0.kind == 4 || $0.kind == 5 } && infos.allSatisfy { $0.x >= 11 && $0.x + $0.width <= width - 11 },
               "width=\(Int(width)) cards=\(infos.map { "\($0.kind):\(Int($0.x))/\(Int($0.width))" })")
        report("the phone draws a capsule behind each button, inside its card or bubble", pills.count >= 3 && pills.allSatisfy { p in infos.contains { p.rect.minX >= $0.x - 1 && p.rect.maxX <= $0.x + $0.width + 1 } },
               "pills=\(pills.count)")
        report("the canvas is the text view's first subview, under UIKit's own", c.textView?.subviews.first === c.cardCanvas, "subviews=\(c.textView?.subviews.count ?? -1)")

        // The capsules are at the right edge of each header line, as the page's are (slice Q3b); the phone is under 440 pt wide, so the queue chip's own-line rule holds too.
        // The line that holds the first capsule ends with the last capsule's border on the card's content edge, and a capsule that wrapped starts the next line on the content's left edge.
        var bad: [String] = [], lines = 0
        for card in infos {
            let mine = pills.filter { $0.kind < 5 && $0.rect.minY >= card.top - 1 && $0.rect.maxY <= card.bottom + 1 && $0.rect.minX >= card.x - 1 && $0.rect.maxX <= card.x + card.width + 1 }
            guard !mine.isEmpty else { continue }
            let padX: CGFloat = card.kind >= 4 ? 12 : 11, borderLeft: CGFloat = card.kind == 5 ? 4 : 1
            let right = card.x + card.width - 1 - padX, left = card.x + borderLeft + padX
            let byLine = Dictionary(grouping: mine, by: { Int($0.rect.minY.rounded()) }).sorted { $0.key < $1.key }.map { $0.value.sorted { $0.rect.minX < $1.rect.minX } }
            for (n, row) in byLine.enumerated() {
                lines += 1
                if n == 0, let last = row.last, abs(last.rect.maxX - right) > 1.5 { bad.append("kind \(card.kind) line 1 ends at \(Int(last.rect.maxX)), the edge is \(Int(right))") }
                if n > 0, let first = row.first, abs(first.rect.minX - left) > 1.5 { bad.append("kind \(card.kind) line \(n + 1) starts at \(Int(first.rect.minX)), the edge is \(Int(left))") }
            }
        }
        let flex = c.flexFragments
        report("the phone's header lines are laid out for the width: the content storage keeps the reader's delegate and the lines hold their tabs", c.flexDelegateActive && flex.lines > 0 && flex.tabbed > 0,
               "delegate=\(c.flexDelegateActive) made=\(ReaderContentDelegate.made) laid out=\(flex.lines) with a tab=\(flex.tabbed)")
        report("the phone's capsules end at the card's content edge and a capsule that wrapped starts its line at the content's left edge", bad.isEmpty && lines > 0, "\(lines) lines of capsules at \(Int(width)) pt; \(bad.joined(separator: "; "))")
        shot("phone-cards")

        // A selection across a reply card and the next bubble: photographed, since the order UIKit draws its highlight in is what a script cannot read.
        let ns = c.storage.string as NSString
        let a = ns.range(of: "A box with a language")
        if a.location != NSNotFound {
            _ = c.textView?.becomeFirstResponder()   // UIKit shows the highlight of a selection in the view that has the focus
            c.selectedRange = NSRange(location: a.location, length: min(400, ns.length - a.location))
            c.settle(); await wait(0.3)
            c.scrollToTurn(uid: cu(8)); c.settle(); await wait(0.3)
            shot("phone-cards-selection")
            c.selectedRange = NSRange(location: 0, length: 0)
        }

        // A fold opens in place and the card grows.
        c.scrollToTurn(uid: cu(0)); c.settle(); await wait(0.3); c.settle()
        let before = c.length
        r.toggle("reply", atTurn: 0); c.settle(); await wait(0.3); c.settle()
        let after = c.length
        report("a fold changes in place on the phone and the canvas still has its groups", after != before && !c.cardInfos.isEmpty, "length \(before) to \(after) cards=\(c.cardInfos.count)")
        r.toggle("reply", atTurn: 0); c.settle()

        // The page's rule under 440 pt, which the phone always is: a queued reply's chip has a line of its own, so the first capsule moves down a line.
        func firstCapsule(_ n: Int) -> CGFloat? {
            guard let top = c.turnTop(uid: cu(n)) else { return nil }
            let y = top + c.scrollY
            guard let card = c.cardInfos.filter({ ($0.kind == 4 || $0.kind == 5) && $0.top >= y - 1 }).min(by: { $0.top < $1.top }) else { return nil }
            return c.pillInfos.filter { $0.kind < 5 && $0.rect.minY >= card.top - 1 && $0.rect.maxY <= card.bottom + 1 }.map { $0.rect.minY - card.top }.min()
        }
        c.scrollToTurn(uid: cu(0)); c.settle(); await wait(0.3); c.settle()
        let plain = firstCapsule(0)
        r.toggle("queued:reply", atTurn: 0); r.toggle("queuepos:1of1", atTurn: 0)
        c.settle(); await wait(0.3); c.settle()
        let queued = firstCapsule(0)
        r.toggle("queuepos:1of1", atTurn: 0); r.toggle("queued:reply", atTurn: 0); c.settle()
        report("a queued reply's chip has a line of its own on the phone (under 440 pt): the first capsule moves down a line", plain != nil && queued != nil && queued! - plain! > 14,
               "the first capsule is \(plain.map { Int($0) } ?? -1) pt under the card's top, queued \(queued.map { Int($0) } ?? -1) pt")
    }
}
