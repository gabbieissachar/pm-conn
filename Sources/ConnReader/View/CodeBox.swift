// What is drawn behind and over a paragraph, by layout fragments the text layout manager's delegate hands out. A code box (slice B) is two
// paragraphs that carry `Styles.boxKey`: the line with Copy and the code, which is one paragraph (its lines are joined by the line separator).
// Each is drawn by `ReaderBoxFragment` as one slice of the same grey box, so the box is whole; the first also draws the language on the box's
// top edge and the border of Copy (parity slice Q8, `.codebox` on the page). The box over a folded asking reply (slice C4) is the same
// fragment with the tint of `Styles.askBoxFill`: its paragraph carries `Styles.boxKey` with the value `Styles.boxAsk`. `ReaderBlockFragment`
// draws the rest of slice Q8's blocks: a quote's rule, a row of the bordered list of steps, the dashed "N more steps" button and the fade at
// the foot of a folded text. Nothing about layout changes: selection, find and copy see the same characters. Fills, borders and
// sizes are the page's tokens (`PageTokens`, slice Q2); neither the code box nor the asks box has a border.
// The box behind the faded copy of a sent message (ROADMAP N174) is the same fragment again, in the colours of `BarStyle` and with the page's
// dashed border: its paragraph carries `PendingText.boxKind`.
// A permission card (slice Q11) is several paragraphs, each drawn by the same fragment as one slice of its box, which has a border.
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// The drawing the two fragments share.
enum BlockDraw {
    /// A rounded rectangle that is one slice of a taller one: an end that is not closed runs past `rect` and is cut off there, so slices
    /// stacked one under another read as one box.
    static func slice(_ rect: CGRect, top: Bool, bottom: Bool, radius: CGFloat, fill: PColor?, stroke: PColor?, in context: CGContext, inside: () -> Void = {}) {
        var whole = rect
        if !top { whole.origin.y -= 2 * radius; whole.size.height += 2 * radius }
        if !bottom { whole.size.height += 2 * radius }
        let path = rounded(whole, radius: radius, inset: stroke == nil ? 0 : 0.5)
        context.saveGState()
        context.clip(to: rect)
        if let fill {
            context.setFillColor(fill.cgColor)
            context.addPath(path)
            context.fillPath()
        }
        context.saveGState()
        context.addPath(path)
        context.clip()
        inside()
        context.restoreGState()
        if let stroke {
            context.setStrokeColor(stroke.cgColor)
            context.setLineWidth(1)
            context.addPath(path)
            context.strokePath()
        }
        context.restoreGState()
    }

    /// The outline of a box, with a radius its size can hold (Core Graphics stops the app on a larger one). A box with a border is drawn half a point in, so
    /// the whole of its 1 pt stays inside the rectangle; a box with a fill alone fills it.
    static func rounded(_ rect: CGRect, radius: CGFloat, inset: CGFloat = 0.5) -> CGPath {
        let r = rect.insetBy(dx: inset, dy: inset)
        let corner = max(0, min(radius, r.width / 2, r.height / 2))
        return CGPath(roundedRect: r, cornerWidth: corner, cornerHeight: corner, transform: nil)
    }

    /// Draws `content`, then takes its alpha away inside `rect`, from none of it at `start` to all of it at `end`. It does not depend on the
    /// colour behind.
    static func faded(_ rect: CGRect, start: CGFloat, end: CGFloat, in context: CGContext, content: () -> Void) {
        let parts: [CGFloat] = [0, 0, 0, 1]
        let places: [CGFloat] = [0, 1]
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        content()
        if let gradient = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: parts, locations: places, count: 2) {
            context.clip(to: rect)
            context.setBlendMode(.destinationOut)
            context.drawLinearGradient(gradient, start: CGPoint(x: rect.minX, y: start), end: CGPoint(x: rect.minX, y: end), options: [.drawsAfterEndLocation])
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }

    /// A line of the reader's own words drawn into a fragment (they are not part of the text).
    static func words(_ s: NSAttributedString, at point: CGPoint, in context: CGContext) {
        #if os(macOS)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        s.draw(at: point)
        NSGraphicsContext.restoreGraphicsState()
        #else
        UIGraphicsPushContext(context)
        s.draw(at: point)
        UIGraphicsPopContext()
        #endif
    }
}

extension NSTextLayoutFragment {
    /// The lines that hold characters (the last paragraph of a text may also have an empty line after it).
    fileprivate var writtenLines: [NSTextLineFragment] { textLineFragments.filter { $0.characterRange.length > 0 } }

    /// The top of the first line and the foot of the last, in the fragment's own coordinates.
    fileprivate var lineSpan: (top: CGFloat, bottom: CGFloat) {
        let lines = writtenLines
        guard let first = lines.first, let last = lines.last else { return (0, layoutFragmentFrame.height) }
        return (first.typographicBounds.minY, last.typographicBounds.maxY)
    }

    fileprivate var containerWidth: CGFloat { textLayoutManager?.textContainer?.size.width ?? layoutFragmentFrame.width }

    /// The rule at the left of a quoted paragraph, in the fragment's own coordinates: to the fragment's foot while the quote goes on, so the
    /// next paragraph's rule meets it, and to the foot of the words (and of a code box's padding) where the quote ends.
    fileprivate func quoteRule(_ deco: Deco) -> CGRect {
        let inset = (self as? ReaderFragment)?.wordsLeft ?? 0
        let end = deco.contains(.last) ? lineSpan.bottom + (self is ReaderBoxFragment ? ContentLook.codePadY : 0) : layoutFragmentFrame.height
        return CGRect(x: inset - layoutFragmentFrame.minX, y: 0, width: CGFloat(ContentLook.quoteRule), height: end)
    }

    fileprivate func drawQuoteRule(_ deco: Deco, at point: CGPoint, in context: CGContext) {
        guard deco.contains(.quote) else { return }
        context.saveGState()
        context.setFillColor(PageTokens.color("line").cgColor)
        context.fill(quoteRule(deco).offsetBy(dx: point.x, dy: point.y))
        context.restoreGState()
    }

    /// The part of the fade that falls on this fragment, in the coordinates `point` puts it in (with room for a code box's padding below):
    /// `height` is what fades, `below` how far the fade ends under this fragment's last line.
    fileprivate func fadeArea(at point: CGPoint, below: CGFloat, height: CGFloat) -> (rect: CGRect, start: CGFloat, end: CGFloat) {
        let span = lineSpan
        let end = point.y + span.bottom + below
        let top = max(point.y + span.top, end - height)
        let rect = CGRect(x: point.x - layoutFragmentFrame.minX, y: top, width: containerWidth, height: max(0, point.y + span.bottom - top) + ContentLook.codePadY)
        return (rect, end - height, end)
    }
}

/// What a box and a block have in common: what is drawn, the fade, and the card they sit in.
class ReaderFragment: NSTextLayoutFragment {
    var deco: Deco = []
    var below: CGFloat = 0, fadeHeight: CGFloat = 0
    /// Inside a bubble or a card the drawing stops where the group's words do (slice Q3): how far in from the container's two edges. 0 outside
    /// any group.
    var insetLeft: CGFloat = 0
    var insetRight: CGFloat = 0

    /// Where the words start, from the container's left edge: the card's, or the container's line padding outside any card.
    var wordsLeft: CGFloat { insetLeft > 0 ? insetLeft : textLayoutManager?.textContainer?.lineFragmentPadding ?? 0 }
}

final class ReaderBoxFragment: ReaderFragment {
    /// How far the asks box reaches above and below its lines (a multiple of 4 on the 4 pt grid).
    static let padV: CGFloat = 4
    /// The page's corners: 6 on a code block (`.md pre`), 8 on the asks box (`.asks`).
    static let codeRadius: CGFloat = 6
    static let askRadius: CGFloat = 8
    /// The language on a code box's edge (`.code-label`).
    static let labelSize = CGFloat(PageTokens.Size.codeLabel)
    /// How far Copy's border reaches above and below its line.
    static let copyReach: CGFloat = 1

    /// The box over a folded asking reply (its fill is the page's yellow wash), not a code box.
    var tinted = false
    /// A permission card's box (slice Q11): its own fill and a border, rounder and with more room above and below (`.ask-card`).
    var card = CardBox.off
    /// A permission card's long value: a box of its own inside the card's (`.ask-card pre`).
    var cardPre = false
    static let cardRadius: CGFloat = 12
    static let cardPadV: CGFloat = 8
    /// The box behind the faded copy of a sent message, and how strongly it reads; nil for every other box.
    var sent: Double?

    /// The line with Copy: the top slice of a code box, not a box of its own.
    var isHead: Bool { deco.contains(.codeHead) }

    /// The box, in the fragment's own coordinates (origin at the fragment's frame origin): the width of the card's words, the lines and the padding.
    var box: CGRect {
        let width = containerWidth - insetLeft - insetRight
        guard sent == nil else {
            // The lines alone, not the gap the paragraph keeps above and below them; in from the left, as the page's own message is.
            let lines = textLineFragments.reduce(CGRect.null) { $0.union($1.typographicBounds) }
            let height = lines.isNull ? layoutFragmentFrame.height : lines.height
            let top = lines.isNull ? 0 : lines.minY
            return CGRect(x: BarStyle.sentIndent - layoutFragmentFrame.minX, y: top - BarStyle.sentPadY, width: width - BarStyle.sentIndent, height: height + 2 * BarStyle.sentPadY)
        }
        if card != .off { return CGRect(x: -layoutFragmentFrame.minX + insetLeft, y: -Self.cardPadV, width: width, height: layoutFragmentFrame.height + 2 * Self.cardPadV) }
        if tinted { return CGRect(x: insetLeft - layoutFragmentFrame.minX, y: -Self.padV, width: width, height: layoutFragmentFrame.height + 2 * Self.padV) }
        // A box inside a quote starts in from the rule.
        let left = deco.contains(.quote) ? wordsLeft + CGFloat(ContentLook.quoteIndent) : insetLeft
        // The two slices of a code box meet: the Copy line's reaches the foot of its paragraph and the border of Copy past it, and the code's begins there (its own
        // paragraph keeps 3 pt of leading above the first line); with both cut at their lines a 3 pt seam showed between them, and a slice that began at the
        // paragraph's top covered the foot of Copy's border.
        let span = lineSpan
        let top = isHead ? span.top - ContentLook.codePadY : Self.copyReach
        let bottom = isHead ? layoutFragmentFrame.height + Self.copyReach : span.bottom + ContentLook.codePadY
        return CGRect(x: left - layoutFragmentFrame.minX, y: top, width: containerWidth - left - insetRight, height: bottom - top)
    }

    /// The language label sits half above the box.
    override var renderingSurfaceBounds: CGRect {
        let own = super.renderingSurfaceBounds.union(box.insetBy(dx: 0, dy: -Self.labelSize))
        return deco.contains(.quote) ? own.union(quoteRule(deco)) : own
    }

    /// A card is several paragraphs: whether the one just before, or just after, is of the same card (two cards always have a plain paragraph between them).
    private func joins(after: Bool) -> Bool {
        guard card != .off, let content = textLayoutManager?.textContentManager as? NSTextContentStorage, let storage = content.textStorage,
              let range = textElement?.elementRange else { return false }
        let at = content.offset(from: content.documentRange.location, to: after ? range.endLocation : range.location) - (after ? 0 : 1)
        guard at >= 0, at < storage.length else { return false }
        return (storage.attribute(Styles.boxKey, at: at, effectiveRange: nil) as? Int ?? 0) > Styles.boxCard
    }

    /// Whether this is a card's first paragraph, for a count of cards.
    var startsCard: Bool { card != .off && !joins(after: false) }

    /// A fill and no border, as the page draws the code and asks boxes; a permission card has its border too, and the faded copy a dashed one. The fill is
    /// a dynamic colour: its `cgColor` is the value for the appearance being drawn in.
    override func draw(at point: CGPoint, in context: CGContext) {
        if card != .off || sent != nil { drawCardOrSent(at: point, in: context); return }
        if deco.contains(.fade) {
            let fade = fadeArea(at: point, below: below, height: fadeHeight)
            BlockDraw.faded(fade.rect, start: fade.start, end: fade.end, in: context) { drawBox(at: point, in: context) }
        } else {
            drawBox(at: point, in: context)
        }
    }

    private func drawCardOrSent(at point: CGPoint, in context: CGContext) {
        var r = box.offsetBy(dx: point.x, dy: point.y)
        context.saveGState()
        // A card's paragraph paints its own slice of the card: past a joined end the shape runs on, out of the clip, so that end has no corner and no border.
        let above = joins(after: false), below = joins(after: true)
        if above || below {
            let top = above ? point.y : r.minY, bottom = below ? point.y + layoutFragmentFrame.height : r.maxY
            context.clip(to: CGRect(x: r.minX, y: top, width: r.width, height: bottom - top))
            let past = 2 * Self.cardRadius
            r = CGRect(x: r.minX, y: top - (above ? past : 0), width: r.width, height: bottom - top + (above ? past : 0) + (below ? past : 0))
        }
        let radius = card != .off ? Self.cardRadius : BarStyle.sentRadius
        // A border is drawn half a point in, so the whole of its 1 pt stays inside the container.
        let path = CGPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil)
        let fill: PColor
        if card != .off { fill = Styles.cardFill(card) }
        else { fill = BarStyle.platform(BarStyle.youWash, sent ?? 1) }
        context.setFillColor(fill.cgColor)
        context.addPath(path)
        context.fillPath()
        if card != .off {
            context.setStrokeColor(Styles.cardStroke(card).cgColor)
            context.setLineWidth(1)
            context.addPath(path)
            context.strokePath()
        }
        if let sent {
            context.setStrokeColor(BarStyle.platform(BarStyle.you, 0.3 * sent).cgColor)
            context.setLineWidth(1)
            context.setLineDash(phase: 0, lengths: [4, 3])
            context.addPath(path)
            context.strokePath()
        }
        context.restoreGState()
        if cardPre { drawPre(at: point, in: context) }
        super.draw(at: point, in: context)
    }

    private func drawPre(at point: CGPoint, in context: CGContext) {
        let x = PageTokens.linePadding + CGFloat(PermissionCardText.valueIndent) - 8
        let r = CGRect(x: box.minX + x, y: 0, width: box.width - x - 13, height: layoutFragmentFrame.height).offsetBy(dx: point.x, dy: point.y)
        let path = CGPath(roundedRect: r.insetBy(dx: 0.5, dy: 0.5), cornerWidth: Self.askRadius, cornerHeight: Self.askRadius, transform: nil)
        context.saveGState()
        context.setFillColor(PageTokens.color("paper").cgColor)
        context.addPath(path)
        context.fillPath()
        context.setStrokeColor(PageTokens.color("line").cgColor)
        context.setLineWidth(1)
        context.addPath(path)
        context.strokePath()
        context.restoreGState()
    }

    private func drawBox(at point: CGPoint, in context: CGContext) {
        drawQuoteRule(deco, at: point, in: context)
        let r = box.offsetBy(dx: point.x, dy: point.y)
        if tinted {
            BlockDraw.slice(r, top: true, bottom: true, radius: Self.askRadius, fill: Styles.askBoxFill, stroke: nil, in: context)
        } else {
            BlockDraw.slice(r, top: isHead, bottom: !isHead, radius: Self.codeRadius, fill: Styles.boxFill, stroke: nil, in: context)
            if isHead { drawCopyBorder(at: point, in: context); drawLabel(on: r, in: context) }
        }
        super.draw(at: point, in: context)
    }

    /// The Copy button's outline, around the word the text draws, in the fragment's own coordinates.
    var copyButton: CGRect? {
        guard isHead, let line = writtenLines.first else { return nil }
        let range = line.characterRange
        // The line's own characters: the word, then the newline.
        let start = line.locationForCharacter(at: range.location).x
        let end = line.locationForCharacter(at: range.location + max(0, range.length - 1)).x
        let bounds = line.typographicBounds
        guard end > start else { return nil }
        return CGRect(x: bounds.minX + start - 8, y: bounds.minY - Self.copyReach, width: end - start + 16, height: bounds.height + 2 * Self.copyReach)
    }

    private func drawCopyBorder(at point: CGPoint, in context: CGContext) {
        guard let button = copyButton else { return }
        BlockDraw.slice(button.offsetBy(dx: point.x, dy: point.y), top: true, bottom: true, radius: ContentLook.buttonRadius, fill: PageTokens.color("paper"), stroke: PageTokens.color("line"), in: context)
    }

    /// The language on the box's top edge, at the left, on a chip of the box's own fill, as the page draws it: the box's edge runs around the letters.
    private func drawLabel(on box: CGRect, in context: CGContext) {
        guard let text = (textElement as? NSTextParagraph)?.attributedString else { return }
        var language: String? = nil
        text.enumerateAttribute(ContentLook.noteKey, in: NSRange(location: 0, length: text.length), options: []) { value, _, stop in
            if let s = value as? String { language = s; stop.pointee = true }
        }
        guard let language, !language.isEmpty else { return }
        let s = NSAttributedString(string: language, attributes: [.font: PFont.systemFont(ofSize: Self.labelSize), .foregroundColor: PageTokens.color("muted")])
        let size = s.size()
        let chip = CGRect(x: box.minX + 9, y: box.minY - size.height / 2, width: ceil(size.width) + 8, height: size.height)
        BlockDraw.slice(chip, top: true, bottom: true, radius: 4, fill: Styles.boxFill, stroke: nil, in: context)
        BlockDraw.words(s, at: CGPoint(x: chip.minX + 4, y: chip.minY), in: context)
    }
}

/// A quote, a row of the list of steps, the "N more steps" button, or a plain paragraph that fades.
final class ReaderBlockFragment: ReaderFragment {
    /// What the fragment draws behind its words, in its own coordinates.
    var area: CGRect {
        let span = lineSpan
        let pad = CGFloat(ContentLook.reach(deco))
        return CGRect(x: insetLeft - layoutFragmentFrame.minX, y: span.top - pad, width: containerWidth - insetLeft - insetRight, height: span.bottom - span.top + 2 * pad)
    }

    override var renderingSurfaceBounds: CGRect {
        let own = super.renderingSurfaceBounds.union(area)
        return deco.contains(.quote) ? own.union(quoteRule(deco)) : own
    }

    override func draw(at point: CGPoint, in context: CGContext) {
        if deco.contains(.fade) {
            let fade = fadeArea(at: point, below: below, height: fadeHeight)
            BlockDraw.faded(fade.rect, start: fade.start, end: fade.end, in: context) { drawBlock(at: point, in: context) }
        } else {
            drawBlock(at: point, in: context)
        }
    }

    private func drawBlock(at point: CGPoint, in context: CGContext) {
        let r = area.offsetBy(dx: point.x, dy: point.y)
        if deco.contains(.row) {
            let failed = deco.contains(.failed)
            BlockDraw.slice(r, top: deco.contains(.first), bottom: deco.contains(.last), radius: ContentLook.listRadius,
                            fill: failed ? PageTokens.color("open").withAlphaComponent(0.07) : nil, stroke: PageTokens.color("line"), in: context) {
                if !deco.contains(.first) {
                    context.setFillColor(PageTokens.color("line").cgColor)
                    context.fill(CGRect(x: r.minX, y: r.minY, width: r.width, height: 1))
                }
                if failed {
                    context.setFillColor(PageTokens.color("open").cgColor)
                    context.fill(CGRect(x: r.minX, y: r.minY, width: 3, height: r.height))
                }
            }
        } else if deco.contains(.more) {
            context.saveGState()
            context.setStrokeColor(PageTokens.color("line").cgColor)
            context.setLineWidth(1)
            context.setLineDash(phase: 0, lengths: [3, 3])
            context.addPath(BlockDraw.rounded(r, radius: ContentLook.listRadius))
            context.strokePath()
            context.restoreGState()
        }
        drawQuoteRule(deco, at: point, in: context)
        super.draw(at: point, in: context)
    }
}

/// Hands a box or block fragment to a paragraph that asks for one, and a plain fragment to every other paragraph.
final class ReaderLayoutDelegate: NSObject, NSTextLayoutManagerDelegate {
    func textLayoutManager(_ textLayoutManager: NSTextLayoutManager, textLayoutFragmentFor location: NSTextLocation, in textElement: NSTextElement) -> NSTextLayoutFragment {
        // A wake-up's row or line and a divider (slice Q6): the page's border and pseudo-elements, drawn around the paragraph.
        if let p = textElement as? NSTextParagraph, p.attributedString.length > 0, let raw = p.attributedString.attribute(Styles.rowKey, at: 0, effectiveRange: nil) as? Int,
           let kind = RowKind(rawValue: UInt8(truncatingIfNeeded: raw)), kind != .none {
            let fragment = ReaderRowFragment(textElement: textElement, range: textElement.elementRange)
            fragment.kind = kind
            // The count a row draws at its right edge rides in the row's link: `wake` with `fold:<count>`.
            if kind == .fold, let url = p.attributedString.attribute(.link, at: 0, effectiveRange: nil) as? URL, case .turn("wake", let arg?)? = ReaderAction(url),
               let colon = arg.firstIndex(of: ":") {
                fragment.count = String(arg[arg.index(after: colon)...])
            }
            return fragment
        }
        if let p = textElement as? NSTextParagraph, p.attributedString.length > 0 {
            var deco = ContentLook.deco(p.attributedString.attribute(ContentLook.decoKey, at: 0, effectiveRange: nil))
            // A quote's paragraphs may be one TextKit paragraph: it ends the quote when its last character does.
            deco.formUnion(ContentLook.deco(p.attributedString.attribute(ContentLook.decoKey, at: p.attributedString.length - 1, effectiveRange: nil)).intersection(.last))
            var made: ReaderFragment? = nil
            if let kind = p.attributedString.attribute(Styles.boxKey, at: 0, effectiveRange: nil) {
                let box = ReaderBoxFragment(textElement: textElement, range: textElement.elementRange)
                if (kind as? Int) == PendingText.boxKind {
                    box.sent = (p.attributedString.attribute(PendingText.strengthKey, at: 0, effectiveRange: nil) as? Double) ?? 1
                } else {
                    let value = kind as? Int ?? 0
                    box.tinted = value == Styles.boxAsk
                    if value > Styles.boxCard {
                        let card = value - Styles.boxCard
                        box.card = CardBox(rawValue: UInt8(card % Styles.boxCardPre)) ?? .off
                        box.cardPre = card >= Styles.boxCardPre
                    }
                }
                made = box
            } else if !deco.isDisjoint(with: .block) {
                made = ReaderBlockFragment(textElement: textElement, range: textElement.elementRange)
            }
            if let fragment = made {
                fragment.deco = deco
                fragment.below = CGFloat(p.attributedString.attribute(ContentLook.belowKey, at: 0, effectiveRange: nil) as? Float ?? 0)
                fragment.fadeHeight = CGFloat(p.attributedString.attribute(ContentLook.fadeKey, at: 0, effectiveRange: nil) as? Float ?? 0)
                if let c = p.attributedString.attribute(Styles.cardKey, at: 0, effectiveRange: nil) as? Int {
                    let m = CardLook.metrics(CardCode.kind(UInt8(truncatingIfNeeded: c)))
                    fragment.insetLeft = m.textLeft; fragment.insetRight = m.textRight
                }
                return fragment
            }
        }
        return NSTextLayoutFragment(textElement: textElement, range: textElement.elementRange)
    }
}

#if os(iOS)
/// The phone's text view takes a tap on the reader's own links itself (a fold, Copy) and leaves every other link to the system.
final class ReaderLinkDelegate: NSObject, UITextViewDelegate, UIGestureRecognizerDelegate {
    weak var controller: ReaderController?
    /// The touch now down is on a button (`ReaderController.button(at:)`): the tap takes it, so its link must not act as well.
    private var onButton = false

    func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
        guard case .link(let url) = textItem.content, url.scheme?.lowercased() == ReaderAction.scheme else { return defaultAction }
        if onButton { return nil }
        let at = textItem.range.location
        return UIAction { [weak controller] _ in MainActor.assumeIsolated { _ = controller?.activate(url, at: at) } }
    }

    /// A passage selected in a reply: "Comment on this" leads the selection's menu (slice Q9, the page's button on a touch screen).
    func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
        guard MainActor.assumeIsolated({ controller?.commentTurn(range) != nil }) else { return nil }
        let comment = UIAction(title: CommentRules.label) { [weak controller] _ in MainActor.assumeIsolated { _ = controller?.commentOnSelection() } }
        return UIMenu(children: [comment] + suggestedActions)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        onButton = controller?.button(at: touch.location(in: gestureRecognizer.view)) != nil
        return onButton
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

    @objc func tap(_ tap: UITapGestureRecognizer) {
        _ = controller?.clickButton(at: tap.location(in: tap.view))
    }
}
#endif
