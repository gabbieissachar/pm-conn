// What the page draws around a wake-up row and a divider line with a border and a pseudo-element, drawn by the layout fragment of that paragraph (parity slice Q6): the dashed line
// above a row (the page's `.fold`: `border-top: 1px dashed var(--line)`, 5 px of padding above the words), the word count at a row's right edge (the row's flex gap, with the label cut
// short of it), and the hairline either side of a centred divider (`.divider::before` and `::after`: `flex: 1; border-top: 1px solid var(--line)`, 8 px from the words).
// The layout delegate hands this fragment to a paragraph that carries `Styles.rowKey` (`RowKind`). The fragment never changes what TextKit lays out: the words, their cut (the paragraph's
// ellipsis) and their centring are the paragraph's own, so selection, find and copy see the same characters. The count is not text: it is drawn from the row's link (`wake` with
// `fold:<count>`), which is why a copy of a row leaves it out. Foundation, AppKit and UIKit.
import Foundation
import CoreText
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class ReaderRowFragment: NSTextLayoutFragment {
    var kind = RowKind.none
    /// The row's word count ("12w"), drawn at its right edge; empty for none.
    var count = ""

    /// The page's padding above a row's words, and the dashed line's own width.
    static let padAbove: CGFloat = 6
    static let dash: [CGFloat] = [3, 3]
    /// How far the count is from the column's edge (the row's right padding).
    static let countInset: CGFloat = 2
    /// How far a divider's hairlines stay from its words.
    static let dividerGap: CGFloat = 8

    /// The container's width (the column of cards) and its left edge in the fragment's own coordinates (the fragment starts where its words do).
    private var containerWidth: CGFloat { textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.maxX }
    private var edge: CGFloat { -layoutFragmentFrame.minX }
    private var firstLine: CGRect { textLineFragments.first?.typographicBounds ?? CGRect(x: 0, y: 0, width: layoutFragmentFrame.width, height: layoutFragmentFrame.height) }
    /// The dashed line's middle: its 1 pt sits just above the padding.
    private var ruleY: CGFloat { firstLine.minY - Self.padAbove - 0.5 }

    override var renderingSurfaceBounds: CGRect {
        let base = super.renderingSurfaceBounds
        switch kind {
        case .fold: return base.union(CGRect(x: edge, y: ruleY - 1, width: containerWidth, height: max(2, layoutFragmentFrame.height - (ruleY - 1))))
        case .divider: return base.union(CGRect(x: edge, y: firstLine.midY - 1, width: containerWidth, height: 2))
        case .line, .none: return base
        }
    }

    /// The count's words as CoreText sets them: one line in the row's type (the muted colour is the context's fill when it is drawn).
    private func countLine() -> CTLine? {
        guard !count.isEmpty else { return nil }
        // CoreText draws black unless the string says to take the context's fill: the muted colour is set on the context just before.
        return CTLineCreateWithAttributedString(NSAttributedString(string: count, attributes: [.font: Styles.font(FontKey(size: TurnTextMaker.rowSize)),
                                                                                                    NSAttributedString.Key(kCTForegroundColorFromContextAttributeName as String): true]))
    }

    var countWidth: CGFloat { countLine().map { CGFloat(CTLineGetTypographicBounds($0, nil, nil, nil)) } ?? 0 }

    override func draw(at point: CGPoint, in context: CGContext) {
        switch kind {
        case .fold:
            context.saveGState()
            context.setStrokeColor(PageTokens.color("line").cgColor)
            context.setLineWidth(1)
            context.setLineDash(phase: 0, lengths: Self.dash)
            let y = point.y + ruleY
            context.move(to: CGPoint(x: point.x + edge, y: y))
            context.addLine(to: CGPoint(x: point.x + edge + containerWidth, y: y))
            context.strokePath()
            context.restoreGState()
            if let line = countLine() {
                var ascent: CGFloat = 0
                let width = CGFloat(CTLineGetTypographicBounds(line, &ascent, nil, nil))
                let first = textLineFragments.first
                // The count's baseline is the row's: the line fragment's own glyph origin, from its top.
                let baseline = point.y + firstLine.minY + (first?.glyphOrigin.y ?? ascent)
                context.saveGState()
                context.setFillColor(Styles.color(.secondary).cgColor)
                // The context is flipped (y grows downward), so the text is turned over to stand upright.
                context.textMatrix = CGAffineTransform(scaleX: 1, y: -1)
                context.textPosition = CGPoint(x: point.x + edge + containerWidth - Self.countInset - width, y: baseline)
                CTLineDraw(line, context)
                context.restoreGState()
            }
        case .divider:
            let words = firstLine
            context.saveGState()
            context.setStrokeColor(PageTokens.color("line").cgColor)
            context.setLineWidth(1)
            let y = point.y + words.midY
            let left = point.x + words.minX - Self.dividerGap, right = point.x + words.maxX + Self.dividerGap
            if left > point.x + edge {
                context.move(to: CGPoint(x: point.x + edge, y: y)); context.addLine(to: CGPoint(x: left, y: y))
            }
            if right < point.x + edge + containerWidth {
                context.move(to: CGPoint(x: right, y: y)); context.addLine(to: CGPoint(x: point.x + edge + containerWidth, y: y))
            }
            context.strokePath()
            context.restoreGState()
        case .line, .none:
            break
        }
        super.draw(at: point, in: context)
    }
}

extension ReaderController {
    /// A row, line or divider TextKit has laid out in the window now, for a check: its kind (`RowKind`'s raw value), the count it draws at its right edge, how many lines it has (a
    /// row is one: its words are cut with an ellipsis), where it lies in the text view and its words.
    public struct RowInfo: Equatable {
        public let kind: Int
        public let count: String
        public let lines: Int
        public let top: CGFloat
        public let height: CGFloat
        public let words: String
        /// How wide the count is where it is drawn, 0 with none.
        public let countWidth: CGFloat
    }

    public var rowInfos: [RowInfo] {
        guard let tlm = textView?.textLayoutManager, let vr = tlm.textViewportLayoutController.viewportRange else { return [] }
        var out: [RowInfo] = []
        tlm.enumerateTextLayoutFragments(from: vr.location, options: []) { f in
            if let r = f as? ReaderRowFragment {
                let words = (f.textElement as? NSTextParagraph)?.attributedString.string.trimmingCharacters(in: .newlines) ?? ""
                out.append(RowInfo(kind: Int(r.kind.rawValue), count: r.count, lines: r.textLineFragments.count, top: f.layoutFragmentFrame.minY, height: f.layoutFragmentFrame.height, words: words, countWidth: r.countWidth))
            }
            return f.rangeInElement.endLocation.compare(vr.endLocation) == .orderedAscending
        }
        return out
    }
}
