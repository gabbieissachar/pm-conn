import Foundation
import Testing
#if os(macOS)
import AppKit
#else
import UIKit
#endif
@testable import ConnReader

/// Slice Q3b: the page's header line is a flex row. The rule is a pure function (`HeaderFlex.plan`), the stored line only carries roles, and the laid-out copy
/// (`HeaderFlex.display`) has the stored line's length with a line separator and tabs where the plan puts a break and the right edge.
@Suite("Native reader: the header line follows the width") struct HeaderFlexTests {
    typealias Item = HeaderFlex.Item
    static let uid = "abcdef12-3456-4789-8abc-def012345678"

    // MARK: The rule

    /// A reply's header: two chips, the time, then Queue (the auto margin), Pin, Hide and Reply as capsules, as the page's `.who` has them at 12 pt.
    func reply(_ extra: [Item] = []) -> (items: [Item], gaps: [CGFloat]) {
        let items = [Item(width: 58), Item(width: 56), Item(width: 98)] + extra + [
            Item(width: 31, pill: true, auto: true), Item(width: 20, pill: true), Item(width: 25, pill: true), Item(width: 30, pill: true)]
        return (items, Array(repeating: 6, count: items.count - 1))
    }

    @Test func aLineThatHoldsEverythingIsOneLineAndTheCapsulesAreRightAligned() {
        let (items, gaps) = reply()
        let lines = HeaderFlex.plan(items, gaps: gaps, available: 480)
        #expect(lines == [HeaderFlex.Line(items: 0..<7, auto: 3)], "\(lines)")
    }

    @Test func itemsWrapOneByOneAndTheCapsulesThatWrapStartTheNextLineAtTheLeft() {
        let (items, gaps) = reply()
        // The row of outer widths is 58, 56, 98, 51, 40, 45, 50 with 6 between: 434 in all. At 427 the last capsule does not fit.
        let lines = HeaderFlex.plan(items, gaps: gaps, available: 427)
        #expect(lines == [HeaderFlex.Line(items: 0..<6, auto: 3), HeaderFlex.Line(items: 6..<7, auto: nil)], "Queue, Pin and Hide stay right aligned on line 1; Reply is left aligned on line 2: \(lines)")
    }

    @Test func aCapsuleThatDoesNotFitAfterTheWordsBeginsALineOfItsOwnAndThatLineIsRightAligned() {
        let items = [Item(width: 58), Item(width: 98), Item(width: 31, pill: true, auto: true), Item(width: 20, pill: true), Item(width: 25, pill: true)]
        let gaps = [CGFloat](repeating: 6, count: 4)
        // 58 + 6 + 98 = 162; the first capsule (51) does not fit in 200 after the words (162 + 6 + 51 = 219), so it starts line 2 with the others after it.
        let lines = HeaderFlex.plan(items, gaps: gaps, available: 200)
        #expect(lines == [HeaderFlex.Line(items: 0..<2, auto: nil), HeaderFlex.Line(items: 2..<5, auto: 2)], "\(lines)")
    }

    @Test func theQueueChipHasALineOfItsOwnWhenTheViewIsNarrow() {
        var chip = Item(width: 100); chip.fills = true
        let items = [Item(width: 58), chip, Item(width: 98), Item(width: 31, pill: true, auto: true), Item(width: 20, pill: true)]
        let gaps = [CGFloat](repeating: 6, count: 4)
        let lines = HeaderFlex.plan(items, gaps: gaps, available: 380)
        // The tag before it stays on line 1, the chip is alone, and the time and the capsules follow on the third line (the page's rule has the same three lines).
        #expect(lines == [HeaderFlex.Line(items: 0..<1, auto: nil), HeaderFlex.Line(items: 1..<2, auto: nil), HeaderFlex.Line(items: 2..<5, auto: 3)], "\(lines)")
        // A chip that is first takes line 1 alone and the time and the capsules fit line 2.
        let first = HeaderFlex.plan([chip] + items.dropFirst(2), gaps: [6, 6, 6], available: 380)
        #expect(first == [HeaderFlex.Line(items: 0..<1, auto: nil), HeaderFlex.Line(items: 1..<4, auto: 2)], "\(first)")
    }

    @Test func anItemWiderThanTheLineStandsAlone() {
        let lines = HeaderFlex.plan([Item(width: 20), Item(width: 500), Item(width: 20)], gaps: [6, 6], available: 300)
        #expect(lines.map(\.items) == [0..<1, 1..<2, 2..<3])
    }

    @Test func noItemsAndOneItem() {
        #expect(HeaderFlex.plan([], gaps: [], available: 100).isEmpty)
        #expect(HeaderFlex.plan([Item(width: 20)], gaps: [], available: 100) == [HeaderFlex.Line(items: 0..<1, auto: nil)])
    }

    @Test func everyLineFitsAndNoItemCouldHaveGoneBackUp() {
        var seed: UInt64 = 0x9E3779B97F4A7C15
        func next(_ n: Int) -> Int { seed = seed &* 6364136223846793005 &+ 1442695040888963407; return Int((seed >> 33) % UInt64(n)) }
        for _ in 0..<2000 {
            let count = 1 + next(9)
            var items: [Item] = []
            for n in 0..<count { items.append(Item(width: CGFloat(5 + next(120)), pill: n > 2 && next(2) == 0, auto: false, fills: next(12) == 0)) }
            let gaps = (0..<max(0, count - 1)).map { _ in CGFloat(4 + next(6)) }
            let available = CGFloat(60 + next(500))
            let lines = HeaderFlex.plan(items, gaps: gaps, available: available)
            #expect(lines.flatMap { Array($0.items) } == Array(0..<count), "each item is on exactly one line, in order")
            for (n, line) in lines.enumerated() {
                func width(_ r: Range<Int>) -> CGFloat {
                    r.reduce(CGFloat(0)) { $0 + items[$1].outer + (items[$1].fills ? available : 0) } + r.dropLast().reduce(CGFloat(0)) { $0 + gaps[$1] }
                }
                if line.items.count > 1 { #expect(width(line.items) <= available - HeaderFlex.slack + 0.001, "line \(n) holds \(line.items)") }
                if n + 1 < lines.count { #expect(width(line.items.lowerBound..<(line.items.upperBound + 1)) > available - HeaderFlex.slack - 0.001, "the first item of line \(n + 1) did not fit on line \(n)") }
            }
        }
    }

    @Test func narrowIsAPageOf440PointsOrLess() {
        // The view is the container plus the two 12 pt side insets while the column is narrower than 704 pt.
        #expect(HeaderFlex.narrow(containerWidth: 416))
        #expect(!HeaderFlex.narrow(containerWidth: 416.5))
        #expect(HeaderFlex.narrow(containerWidth: 276) && HeaderFlex.narrow(containerWidth: 351))
        #expect(!HeaderFlex.narrow(containerWidth: 456) && !HeaderFlex.narrow(containerWidth: 680))
    }

    // MARK: The stored line and its laid-out copy

    func turn(source: String = "captain", reply: String = "The answer.", extra: (inout [String: Any]) -> Void = { _ in }) -> Turn {
        var o: [String: Any] = ["uid": Self.uid, "input": "Can you check this?", "label": source == "captain" ? "You" : "Firstmate", "source": source, "at": 1_797_000_000.0, "reply": reply, "reply_at": 1_797_000_100.0, "verdict": "no-action"]
        extra(&o)
        return try! LiveConversation.decode(JSONSerialization.data(withJSONObject: ["id": "x", "exchanges": [o]])).turns[0]
    }

    /// The header lines of a built turn as the storage holds them: each paragraph whose first character carries a role.
    func headerLines(_ t: TurnText) -> [NSAttributedString] {
        let a = Assembler.assemble([t])
        let ns = a.text.string as NSString
        var out: [NSAttributedString] = []
        var at = 0
        while at < ns.length {
            let r = ns.paragraphRange(for: NSRange(location: at, length: 0))
            if a.text.attribute(Styles.flexKey, at: r.location, effectiveRange: nil) != nil { out.append(a.text.attributedSubstring(from: r)) }
            at = NSMaxRange(r)
        }
        return out
    }

    func shown(_ s: NSAttributedString, width: CGFloat) -> NSAttributedString? {
        HeaderFlex.display(s, regionWidth: width - 24, narrow: HeaderFlex.narrow(containerWidth: width)) { HeaderFlex.width(of: s, $0) }
    }

    @Test func aBubbleAndACardEachHaveAMarkedHeaderLineAndNothingElseIsMarked() {
        let lines = headerLines(TurnTextMaker.make(turn()))
        #expect(lines.count == 2, "the message line and the reply line: \(lines.map(\.string))")
        // The characters are the page's words as before: the roles add nothing to the text.
        #expect(lines[0].string.spaced == "You  " + TurnTextMaker.when(1_797_000_000.0) + " Pin Hide\n", "\(lines[0].string.spaced.debugDescription)")
        #expect(lines[1].string.spaced == TurnTextMaker.when(1_797_000_100.0) + " Queue Pin Hide Reply\n", "\(lines[1].string.spaced.debugDescription)")
        // A wake-up's plain line has no role; only its card's line has.
        #expect(headerLines(TurnTextMaker.make(turn(source: "wake"))).count == 1)
    }

    @Test func theLaidOutCopyHasTheStoredLinesLengthAndOnlyItsGapsDiffer() {
        for line in headerLines(TurnTextMaker.make(turn())) {
            for width in [276.0, 351.0, 480.0, 700.0] {
                // Both lines have capsules, so every one of these widths has a copy to lay out (one line right aligned, or wrapped).
                guard let copy = shown(line, width: width) else { Issue.record("no laid-out copy at \(width) pt for \(line.string.debugDescription)"); continue }
                #expect(copy.length == line.length, "width \(width)")
                // Everywhere but in a gap the characters are the stored ones.
                let parts = HeaderFlex.parts(of: line)
                for p in parts where p.role == .item || p.role == .end { #expect(copy.attributedSubstring(from: p.range).string == line.attributedSubstring(from: p.range).string) }
                // The runs and attributes are the stored ones (the layout copy changes characters and the paragraph style, nothing else).
                var a: [String] = [], b: [String] = []
                line.enumerateAttribute(Styles.flexKey, in: NSRange(location: 0, length: line.length), options: []) { v, r, _ in a.append("\(String(describing: v)):\(r)") }
                copy.enumerateAttribute(Styles.flexKey, in: NSRange(location: 0, length: copy.length), options: []) { v, r, _ in b.append("\(String(describing: v)):\(r)") }
                #expect(a == b)
            }
        }
    }

    @Test func whenEverythingFitsTheCapsuleGroupIsAfterOneTabAndTheStopIsTheContentsRightEdgeLessTheCapsulesPadding() throws {
        let reply = try #require(headerLines(TurnTextMaker.make(turn())).last)
        let copy = try #require(shown(reply, width: 700))
        let style = try #require(copy.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        let stored = try #require(reply.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        // A 700 pt container is 676 pt of text region; the card's tail is the stored paragraph's own.
        #expect(style.tabStops.count == 1 && style.tabStops[0].alignment == .right)
        #expect(abs(style.tabStops[0].location - (676 + stored.tailIndent - HeaderFlex.pad)) < 0.01, "stop \(style.tabStops[0].location) tail \(stored.tailIndent)")
        #expect(copy.string.filter { $0 == "\t" }.count == 1 && !copy.string.contains(HeaderFlex.lineBreak))
        let auto = try #require(HeaderFlex.parts(of: reply).first { $0.role == .autoGap })
        #expect(copy.attributedSubstring(from: auto.range).string.hasSuffix("\t"))
    }

    @Test func aLineThatDoesNotFitBreaksWhereThePlanBreaksAndACapsuleThatStartsALineIsTabbedIn() throws {
        let reply = try #require(headerLines(TurnTextMaker.make(turn())).last)
        let copy = try #require(shown(reply, width: 276))
        #expect(copy.length == reply.length)
        #expect(copy.string.contains(HeaderFlex.lineBreak), "at 276 pt the capsules do not fit after the time: \(copy.string.debugDescription)")
        let style = try #require(copy.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)
        #expect(!style.tabStops.isEmpty)
        // Whatever follows a line separator is a tab or zero-width spaces and then the next item's words, so no line begins with the stored gap's spaces.
        let text = copy.string as NSString
        var at = 0
        while true {
            let r = text.range(of: HeaderFlex.lineBreak, range: NSRange(location: at, length: text.length - at))
            if r.location == NSNotFound { break }
            let after = text.substring(from: NSMaxRange(r))
            #expect(!after.hasPrefix("\u{2002}") && !after.hasPrefix("\u{2003}") && !after.hasPrefix("\u{2009}"), "after a break: \(after.prefix(6).debugDescription)")
            at = NSMaxRange(r)
        }
    }

    @Test func aLineWithNoCapsulesAndRoomForItsWordsIsLeftAsStored() throws {
        let t = TurnTextMaker.make(turn(), buttons: [])
        for line in headerLines(t) { #expect(shown(line, width: 480) == nil, "nothing to push right on a line with no capsule") }
    }

    @Test func theStoredTextIsUnchangedByTheMarks() {
        // A copy of a turn reads the same words with the roles on: the roles are attributes, never characters.
        let t = TurnTextMaker.make(turn())
        let a = Assembler.assemble([t])
        let copied = a.mirror.copyText(a.text, range: NSRange(location: 0, length: a.text.length))
        #expect(copied.contains("Pin Hide") && copied.contains("Queue Pin Hide Reply") && !copied.contains("\t") && !copied.contains("\u{200B}"), "copy: \(copied.prefix(120).debugDescription)")
    }

    @Test func theRolesSurviveTheBuildCache() throws {
        // The cache keeps the turn in its folded form (a turn built with a part opened is never kept).
        let t = TurnTextMaker.make(turn())
        let back = try #require(BuildCache.decode(BuildCache.encode([t]))[t.uid])
        #expect(back.styles == t.styles)
        let roles = Set(back.styles.map(\.flex))
        #expect([FlexRole.item, .gap, .autoGap, .pillGap, .end].allSatisfy { roles.contains($0.rawValue) }, "roles kept: \(roles.sorted())")
        #expect(BuildCache.valid(back))
    }

    @Test func theQueueChipIsTheOneItemThatFillsALineBelow440() {
        let t = TurnTextMaker.make(turn(), open: ["queued:reply", "queuepos:2of5"])
        let fill = t.styles.filter { $0.flex == FlexRole.fill.rawValue }
        #expect(fill.count == 1 && fill[0].tag == .typed, "the blue chip that says where the reply stands in the queue")
        #expect(TurnTextMaker.make(turn()).styles.allSatisfy { $0.flex != FlexRole.fill.rawValue }, "a reply that is not queued has no such chip")
    }

    // MARK: Edge cases of the stored line

    /// A stored header line made by hand: (words, role, is a capsule), in the maker's fonts and paragraph style (1 pt in, a 1 pt tail).
    func hand(_ parts: [(String, FlexRole, Bool)]) -> NSAttributedString {
        let out = NSMutableAttributedString()
        let style = NSMutableParagraphStyle(); style.firstLineHeadIndent = 1; style.headIndent = 1; style.tailIndent = -1
        for (text, role, pill) in parts {
            var attrs: [NSAttributedString.Key: Any] = [.font: PFont.systemFont(ofSize: 12), .paragraphStyle: style, Styles.flexKey: Int(role.rawValue)]
            if pill { attrs[Styles.pillKey] = Int(PillKind.plain.rawValue) }
            out.append(NSAttributedString(string: text, attributes: attrs))
        }
        return out
    }

    @Test func aLineThatBeginsWithAGapHasNoGapBeforeItsFirstCapsuleAndTabsTheGroupToTheRightStop() throws {
        let line = hand([("\u{2002}\u{2002}\u{2009}\u{2009}", .autoGap, false), ("Queue", .item, true), ("\u{2003}\u{2003}\u{2009}", .pillGap, false), ("Pin", .item, true), ("\u{2003}\u{2003}\u{2009}", .pillGap, false), ("Hide", .item, true), ("\n", .end, false)])
        let row = try #require(HeaderFlex.row(of: line, narrow: false) { HeaderFlex.width(of: line, $0) })
        #expect(row.items.count == 4 && row.items[0].range.length == 0, "an empty first item stands for the words that are not there")
        #expect(row.gapWidths[0] == 0, "the page has no gap before its first capsule when it is the first item: \(row.gapWidths)")
        let wide = try #require(shown(line, width: 480))
        #expect(wide.string == "\u{200B}\u{200B}\u{200B}\tQueue\u{2003}\u{2003}\u{2009}Pin\u{2003}\u{2003}\u{2009}Hide\n", "\(wide.string.debugDescription)")
        // Narrow enough that the last capsule wraps: the group is still the first thing on its line, so after the left stop's tab comes the right stop's.
        var wrapped = 0
        for width in stride(from: 150.0, through: 260.0, by: 5.0) {
            guard let copy = shown(line, width: width), copy.string.contains(HeaderFlex.lineBreak) else { continue }
            wrapped += 1
            #expect(copy.length == line.length)
            #expect(copy.string.hasPrefix("\u{200B}\u{200B}\t\t"), "at \(width): \(copy.string.debugDescription)")
        }
        #expect(wrapped > 0, "some width in the range wraps Hide")
    }

    @Test func aHiddenPartOnShowIsLaidOutLikeAnyOtherLine() throws {
        // Its words are muted and its Hide reads "Show again" (two words, an ordinary space between them, so the label may break in a very narrow column); the roles stay.
        let t = TurnTextMaker.make(turn(), open: ["hiddenshown:reply"])
        let lines = headerLines(t)
        #expect(lines.count == 2)
        let reply = try #require(lines.last)
        #expect(reply.string.spaced.contains("Queue Pin Show again Reply"), "\(reply.string.spaced.debugDescription)")
        for width in [276.0, 300.0, 480.0] { let copy = try #require(shown(reply, width: width)); #expect(copy.length == reply.length) }
    }

    // MARK: TextKit lays the copy out (offscreen: a content storage, a layout manager and a container, no window and no view)

    #if os(macOS)
    /// The text of a built turn in the reader's own TextKit 2 stack, with the delegate that gives header lines their `FlexParagraph`.
    @MainActor final class Rig {
        let content = NSTextContentStorage()
        let layout = NSTextLayoutManager()
        let container: NSTextContainer
        let delegate = ReaderContentDelegate()
        let text: NSTextStorage
        init(_ t: TurnText, width: CGFloat) {
            container = NSTextContainer(size: CGSize(width: width, height: 0))
            container.lineFragmentPadding = PageTokens.linePadding
            text = Assembler.assemble([t]).text
            content.delegate = delegate
            content.textStorage = text
            content.addTextLayoutManager(layout)
            content.primaryTextLayoutManager = layout
            layout.textContainer = container
        }
        func settle(width: CGFloat? = nil) {
            if let width { container.size = CGSize(width: width, height: 0) }
            layout.ensureLayout(for: layout.documentRange)
        }
        /// The y of the first line of a word in the text now.
        func y(of needle: String) -> CGFloat? {
            let r = (text.string as NSString).range(of: needle)
            guard r.location != NSNotFound, let a = content.location(content.documentRange.location, offsetBy: r.location), let b = content.location(a, offsetBy: r.length), let tr = NSTextRange(location: a, end: b) else { return nil }
            var y: CGFloat?
            layout.enumerateTextSegments(in: tr, type: .standard, options: []) { _, frame, _, _ in y = frame.minY; return false }
            return y
        }
        /// Where each capsule's label lies now: (the stored range's start, its x range and its y) in the container's coordinates, in text order.
        func labels() -> [(at: Int, minX: CGFloat, maxX: CGFloat, y: CGFloat)] {
            var out: [(at: Int, minX: CGFloat, maxX: CGFloat, y: CGFloat)] = []
            text.enumerateAttribute(Styles.pillKey, in: NSRange(location: 0, length: text.length), options: []) { v, r, _ in
                guard (v as? Int ?? 0) != 0,
                      let a = content.location(content.documentRange.location, offsetBy: r.location), let b = content.location(a, offsetBy: r.length), let tr = NSTextRange(location: a, end: b) else { return }
                layout.enumerateTextSegments(in: tr, type: .standard, options: []) { _, frame, _, _ in out.append((at: r.location, minX: frame.minX, maxX: frame.maxX, y: frame.minY)); return false }
            }
            return out
        }
    }

    /// The x where a bubble's or card's content ends: the container less the group's right margin, its border and its padding.
    func contentRight(_ kind: CardKind, width: CGFloat) -> CGFloat { width - CardLook.metrics(kind).marginRight - CardLook.border - CardLook.metrics(kind).padX }
    func contentLeft(_ kind: CardKind) -> CGFloat { CardLook.metrics(kind).marginLeft + CardLook.metrics(kind).borderLeft + CardLook.metrics(kind).padX }

    @MainActor @Test func theCapsulesOfEveryHeaderLineEndAtTheContentEdgeAndFollowTheWidth() {
        let t = TurnTextMaker.make(turn())
        let rig = Rig(t, width: 480)
        rig.settle()
        func check(_ width: CGFloat, _ label: String) {
            let labels = rig.labels()
            #expect(labels.count == 6, "Pin and Hide of the message, Queue, Pin, Hide and Reply of the reply: \(labels.count) at \(label)")
            // The message line (the one header with a head indent: the bubble's 35.2 pt margin): the line that holds Pin ends at the bubble's content edge, and Hide, if it wrapped, starts on it.
            let message = Array(labels.prefix(2)), reply = Array(labels.suffix(4))
            let messageRows = Dictionary(grouping: message, by: { Int($0.y.rounded()) }).sorted { $0.key < $1.key }.map(\.value)
            #expect(abs((messageRows.first?.last?.maxX ?? 0) + HeaderFlex.pad - contentRight(.you, width: width)) < 0.7, "message line at \(label): ends at \(messageRows.first?.last?.maxX ?? 0) + 10, the edge is \(contentRight(.you, width: width))")
            for row in messageRows.dropFirst() { #expect(abs((row.first?.minX ?? 0) - HeaderFlex.pad - contentLeft(.you)) < 0.7, "a wrapped capsule of the message at \(label): its label starts at \(row.first?.minX ?? 0), the edge is \(contentLeft(.you))") }
            // The reply's capsules by line: the line that holds the first capsule ends at the content edge, and a line after it starts with its border on the content edge.
            let rows = Dictionary(grouping: reply, by: { Int($0.y.rounded()) }).sorted { $0.key < $1.key }.map(\.value)
            #expect(abs((rows.first?.last?.maxX ?? 0) + HeaderFlex.pad - contentRight(.reply, width: width)) < 0.7, "the first line of capsules at \(label): ends at \(rows.first?.last?.maxX ?? 0) + 10, the edge is \(contentRight(.reply, width: width))")
            for row in rows.dropFirst() { #expect(abs((row.first?.minX ?? 0) - HeaderFlex.pad - contentLeft(.reply)) < 0.7, "a wrapped capsule at \(label): its label starts at \(row.first?.minX ?? 0), the edge is \(contentLeft(.reply))") }
        }
        check(480, "480")
        rig.settle(width: 300)
        check(300, "300")
        let wrapped = Set(rig.labels().suffix(4).map { Int($0.y.rounded()) })
        #expect(wrapped.count >= 2, "at 300 pt the reply's four capsules do not fit one line")
        // A Watch column's 300 pt view is a 276 pt container: there the bubble (35 pt in) holds Pin but not Hide, so Hide wraps under it.
        rig.settle(width: 276)
        check(276, "276")
        #expect(Set(rig.labels().prefix(2).map { Int($0.y.rounded()) }).count == 2, "at 276 pt the message's Hide wraps under Pin")
        rig.settle(width: 300)
        rig.settle(width: 480)
        check(480, "480 again")
        #expect(Set(rig.labels().suffix(4).map { Int($0.y.rounded()) }).count == 1, "back at 480 pt they are on one line again")
    }

    @MainActor @Test func theQueueChipHasALineOfItsOwnWhenTheViewIs440PointsOrLess() {
        let t = TurnTextMaker.make(turn(), open: ["queued:reply", "queuepos:2of5"])
        func rows(_ container: CGFloat) -> (chip: CGFloat, time: CGFloat)? {
            let rig = Rig(t, width: container)
            rig.settle()
            guard let chip = rig.y(of: "Queued"), let time = rig.y(of: TurnTextMaker.when(1_797_000_100.0)) else { return nil }
            return (chip, time)
        }
        // A 416 pt container is a 440 pt view (the 12 pt side insets): the page's `max-width: 440px` holds; one point more and it does not.
        let narrow = rows(416), wide = rows(417)
        #expect(narrow != nil && wide != nil)
        #expect((narrow?.time ?? 0) > (narrow?.chip ?? 0) + 10, "at 440 pt the time is on the line under the chip: \(String(describing: narrow))")
        #expect(abs((wide?.time ?? 99) - (wide?.chip ?? 0)) < 1, "at 441 pt the chip and the time share a line: \(String(describing: wide))")
    }

    @MainActor @Test func theStoredTextIsNeverEditedByALayout() {
        let t = TurnTextMaker.make(turn())
        let rig = Rig(t, width: 480)
        let before = rig.text.string
        rig.settle(); rig.settle(width: 300); rig.settle(width: 700)
        #expect(rig.text.string == before && !rig.text.string.contains("\t") && !rig.text.string.contains(HeaderFlex.lineBreak))
    }
    #endif
}
