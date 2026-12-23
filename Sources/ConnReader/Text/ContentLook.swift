// How what is inside a reply looks (parity slice Q8): the fold links, the steps row and its list, the code box, the quote rule and the
// table card. Colours and type sizes are the page's tokens (`PageTokens`, slice Q2); what is here are the page's sizes the tokens do not
// name. What a run is drawn with beyond its style (`StyleKey`) is a `Deco`: bits stored with the run and in the build cache, turned into
// attributes by `apply`, and drawn by the layout fragments in `View/CodeBox.swift`. Foundation only: macOS and iOS.
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// How a run is drawn beyond its style.
struct Deco: OptionSet, Hashable {
    let rawValue: UInt16

    static let underline = Deco(rawValue: 1 << 0)
    static let dotted = Deco(rawValue: 1 << 1)
    /// The run's entry in the turn's links is not a link: it is words for the drawing (a code box's language, the address shown on hover).
    static let note = Deco(rawValue: 1 << 2)
    /// The paragraph is in a quote: a rule at its left, which `last` ends.
    static let quote = Deco(rawValue: 1 << 3)
    /// A paragraph at the foot of a folded text: it fades out.
    static let fade = Deco(rawValue: 1 << 4)
    /// The paragraph is one row of the bordered list of steps; `first` and `last` close its ends.
    static let row = Deco(rawValue: 1 << 5)
    static let first = Deco(rawValue: 1 << 6)
    static let last = Deco(rawValue: 1 << 7)
    static let failed = Deco(rawValue: 1 << 8)
    /// The dashed "N more steps" button.
    static let more = Deco(rawValue: 1 << 9)
    /// The line of a code box that holds Copy, above its code.
    static let codeHead = Deco(rawValue: 1 << 10)
    /// A line that is a button across the whole column: the row of a run of steps, "N earlier messages".
    static let wide = Deco(rawValue: 1 << 11)
    /// The one character of a step row that takes the room its words leave, so what follows it sits at the right.
    static let gap = Deco(rawValue: 1 << 12)
    /// A folded text, built whole: `TurnText.clipped` cuts it at the clip's height.
    static let clip = Deco(rawValue: 1 << 13)
    /// The line end of a cut code box: its entry in the turn's links is all of the box's code, for Copy.
    static let wholeCode = Deco(rawValue: 1 << 14)

    /// The bits that say how a whole paragraph is drawn.
    static let block: Deco = [.quote, .fade, .row, .more, .codeHead, .wide]
    /// The paragraphs a click anywhere on activates, not only on their words.
    static let buttons: Deco = [.row, .more, .wide]
}

enum ContentLook {
    // MARK: Sizes (the page's CSS px)

    /// The page's `.msgs-earlier`.
    static let earlierSize: Float = 12
    static let chevronSize: Float = 10
    /// The kind word's column of a step row, and the gap after it (5.4 em of 11 px, then 8 px).
    static let kindColumn: Float = 67
    static let rowPadX: Float = 10
    static let rowPadY: Float = 9
    static let morePadY: Float = 7
    static let codePadX: Float = 9
    static let codePadY: CGFloat = 7
    static let quoteRule: Float = 3
    static let quotePad: Float = 9
    static let quoteIndent: Float = quoteRule + quotePad
    static let cellMinWidth: CGFloat = 88, firstCellMinWidth: CGFloat = 40

    static let listRadius: CGFloat = 10, tableRadius: CGFloat = 8, buttonRadius: CGFloat = 6

    // MARK: Room

    /// How far a block's drawing reaches above and below its words: a row of steps and "N more steps" have a padding of their own.
    static func reach(_ deco: Deco) -> Float { deco.contains(.row) ? rowPadY : deco.contains(.more) ? morePadY : 0 }

    /// The room a paragraph's words have in a container `width` wide with `padding` at each side: its indent and its tail indent (a card's, a
    /// quote's) taken off. A table is sized by it, so a table stays inside its card.
    static func room(_ width: CGFloat, padding: CGFloat, paragraph: NSParagraphStyle?) -> CGFloat {
        width - 2 * padding - (paragraph?.firstLineHeadIndent ?? 0) - max(0, -(paragraph?.tailIndent ?? 0))
    }

    // MARK: The shadow at a table's edge (the page's `--cue`, which the tokens do not hold)

    #if os(macOS)
    static var cue: PColor { PColor(name: nil) { PColor.black.withAlphaComponent($0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? 0.55 : 0.2) } }
    #else
    static var cue: PColor { PColor { PColor.black.withAlphaComponent($0.userInterfaceStyle == .dark ? 0.55 : 0.2) } }
    #endif

    // MARK: Attributes

    /// The paragraph's `Deco` bits (an Int), which the layout delegate reads to choose how to draw it.
    static let decoKey = NSAttributedString.Key("conn.reader.deco")
    /// The words of a `note` run: a code box's language.
    static let noteKey = NSAttributedString.Key("conn.reader.note")
    /// All the code of a box that is cut.
    static let codeKey = NSAttributedString.Key("conn.reader.code")
    /// A fading paragraph's `Run.below` and `Run.fade`.
    static let belowKey = NSAttributedString.Key("conn.reader.below")
    static let fadeKey = NSAttributedString.Key("conn.reader.fade")

    static func deco(_ value: Any?) -> Deco { Deco(rawValue: UInt16(truncatingIfNeeded: (value as? Int) ?? 0)) }

    /// A style inside a quote: in from the rule, and muted where it had the body's colour.
    static func quoted(_ k: StyleKey) -> StyleKey {
        var q = k
        q.para.indent += quoteIndent
        q.para.head += quoteIndent
        if q.para.tab > 0 { q.para.tab += quoteIndent }
        if q.color == .label { q.color = .secondary }
        return q
    }

    /// Adds what `deco` means to a run's attributes. `note` is the run's words for the drawing, when it has any.
    static func apply(_ deco: Deco, note: String?, to a: inout [NSAttributedString.Key: Any]) {
        a[decoKey] = Int(deco.rawValue)
        if deco.contains(.underline) { a[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        if deco.contains(.dotted) {
            a[.underlineStyle] = NSUnderlineStyle.single.rawValue | NSUnderlineStyle.patternDot.rawValue
            a[.underlineColor] = PageTokens.color("faint")
        }
        if let note {
            a[noteKey] = note
            #if os(macOS)
            // The address of a picture that is not a web one, as the page shows it on hover.
            if !deco.contains(.codeHead) { a[.toolTip] = note }
            #endif
        }
        guard !deco.isDisjoint(with: [.row, .more, .codeHead]), let base = a[.paragraphStyle] as? NSParagraphStyle,
              let p = base.mutableCopy() as? NSMutableParagraphStyle else { return }
        if deco.contains(.row) {
            p.lineSpacing = 0
            // One line a step: the cut is inside the summary, so the kind at the start and the counts at the end stay.
            p.lineBreakMode = .byTruncatingMiddle
        }
        if deco.contains(.more) { p.alignment = .center }
        if deco.contains(.codeHead) { p.alignment = .right; p.lineSpacing = 0 }
        a[.paragraphStyle] = p
    }
}

/// The room between a step row's words and its counts (`Deco.gap`): as wide as the line has left, so the counts and "failed" end at the row's
/// right padding at any width.
final class RowGap: NSTextAttachment {
    /// What the rest of the line takes: up to the tab stop, the words on both sides and the padding at the right.
    private var used: CGFloat = 0

    override init(data: Data?, ofType uti: String?) {
        super.init(data: data, ofType: uti)
        image = TableAttachment.clear
        allowsTextAttachmentView = false
    }
    required init?(coder: NSCoder) { fatalError("not coded") }

    /// Measures the row the gap sits in at `offset`, once its whole paragraph has its attributes.
    func measure(_ text: NSAttributedString, at offset: Int) {
        let ns = text.string as NSString
        let line = ns.paragraphRange(for: NSRange(location: offset, length: 0))
        let tab = ns.range(of: "\t", options: .backwards, range: NSRange(location: line.location, length: offset - line.location))
        guard tab.location != NSNotFound, let p = text.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle,
              let stop = p.tabStops.first else { return }
        // Without the paragraph style, whose indents would count as width.
        func width(_ from: Int, _ to: Int) -> CGFloat {
            let words = NSMutableAttributedString(attributedString: text.attributedSubstring(from: NSRange(location: from, length: max(0, to - from))))
            words.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: words.length))
            return words.size().width
        }
        used = stop.location - p.tailIndent + width(NSMaxRange(tab), offset) + width(offset + 1, NSMaxRange(line) - 1) + 2
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: NSTextLocation, textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        let line = textContainer.map { $0.size.width - 2 * $0.lineFragmentPadding } ?? proposedLineFragment.width
        return CGRect(x: 0, y: 0, width: max(8, line - used), height: 1)
    }
}
