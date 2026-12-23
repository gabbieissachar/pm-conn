// The page's bubbles and cards in the native reader's one text view (slice Q3, ROADMAP). A "group" is a run of paragraphs that sit in one rounded
// rectangle: your message or Firstmate's or another session's (a bubble, the page's `.input`), or a reply with its steps (a card, the page's `.reply`).
// The text maker marks every paragraph of a group with `Styles.cardKey` (`CardCode`: the kind and a start flag) and gives its paragraphs the indents
// and spacing that keep the words inside the rectangle (`CardLook.Metrics`). The rectangle itself is drawn by `CardCanvas`, one view that lies under
// the text view's own views (its selection and its text) and draws the groups in view from the layout fragments TextKit has laid out
// (`ReaderController.placeCards`, `CardScan`). A fill painted by a paragraph's own layout fragment would hide the system's selection, which TextKit 2
// draws below the fragments; the spike for this slice (the planning notes) measured both. The page's geometry and colours:
// `setup/transcript-reader/prototype/template.html` (`:root`, `.input`, `.reply`), the colours through `PageTokens`.
//
// The text container is the card's rectangle and its line fragment padding the card's padding (`PageTokens.linePadding`, 12): a reply's words are
// 12 pt inside it already, so a paragraph carries only the card's border (and a bubble's margin) as its indent, and a prose paragraph's 35 rem cap
// is the one positive tail indent it had before.
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum CardKind: UInt8 {
    case none = 0
    /// Your message: the page's `.input.captain`.
    case you = 1
    /// Firstmate's message: `.input.firstmate`.
    case mate = 2
    /// Another session's message: `.input.peer`.
    case peer = 3
    /// A reply: `.reply`.
    case reply = 4
    /// A reply that asks you something still open: `.reply.needs`, with the 4 pt yellow edge.
    case replyNeeds = 5
}

/// What `StyleKey.card` holds: the kind in the low four bits, a flag for the paragraph that begins a group, and a flag for a queued reply.
enum CardCode {
    static let kindMask: UInt8 = 0x0F
    /// This paragraph begins a group (set on the paragraph's first run only).
    static let start: UInt8 = 0x10
    /// The reply is in the queue: the page draws it with a blue border (`.reply.queued`).
    static let queued: UInt8 = 0x20

    static func kind(_ c: UInt8) -> CardKind { CardKind(rawValue: c & kindMask) ?? .none }
    static func starts(_ c: UInt8) -> Bool { c & start != 0 }
    static func isQueued(_ c: UInt8) -> Bool { c & queued != 0 }
}

enum CardLook {
    // MARK: The page's numbers (`prototype/template.html`: `.input` and `.reply`, near lines 153 to 169)

    static let radius: CGFloat = 12
    static let border: CGFloat = 1
    static let edge: CGFloat = 4
    /// 2.2 rem and 1.2 rem at the page's 16 px root.
    static let youIndent: CGFloat = 35.2
    static let mateIndent: CGFloat = 19.2
    /// A pill's padding beside its label (`.pin`: `padding: 0 9px`) and a button's (`.btn`: `4px 9px`), inside the 1 px border.
    static let pillPadX: CGFloat = 9
    static let buttonPadX: CGFloat = 9
    static let buttonPadY: CGFloat = 4

    struct Metrics: Equatable {
        let marginLeft: CGFloat
        let marginRight: CGFloat
        /// The space above the rectangle (the page's margin-top; the vertical margins collapse on the page, so each group keeps only its top one).
        let marginTop: CGFloat
        let padX: CGFloat
        let padY: CGFloat
        let borderLeft: CGFloat
        /// Where the words start and stop, from the text container's two edges (the container is the card column).
        var textLeft: CGFloat { marginLeft + borderLeft + padX }
        var textRight: CGFloat { marginRight + CardLook.border + padX }
        /// What a paragraph's own indent and tail add to the line fragment padding TextKit already keeps at each end.
        var indent: CGFloat { max(0, textLeft - PageTokens.linePadding) }
        var tail: CGFloat { max(0, textRight - PageTokens.linePadding) }
        /// The paragraph spacing before the group's first paragraph and after its last: the margin, the border and the padding.
        var firstBefore: CGFloat { marginTop + CardLook.border + padY }
        var lastAfter: CGFloat { CardLook.border + padY }
    }

    static func metrics(_ k: CardKind) -> Metrics {
        switch k {
        case .you: return Metrics(marginLeft: youIndent, marginRight: 0, marginTop: 18, padX: 11, padY: 8, borderLeft: border)
        case .mate, .peer: return Metrics(marginLeft: 0, marginRight: mateIndent, marginTop: 18, padX: 11, padY: 8, borderLeft: border)
        case .reply: return Metrics(marginLeft: 0, marginRight: 0, marginTop: 6, padX: 12, padY: 9, borderLeft: border)
        case .replyNeeds: return Metrics(marginLeft: 0, marginRight: 0, marginTop: 6, padX: 12, padY: 9, borderLeft: edge)
        case .none: return Metrics(marginLeft: 0, marginRight: 0, marginTop: 0, padX: 0, padY: 0, borderLeft: 0)
        }
    }

    // MARK: Colours (the page's tokens, light and dark)

    static func fill(_ k: CardKind) -> PColor {
        switch k {
        case .you: return PageTokens.color("you-wash")
        case .mate: return PageTokens.color("mate-wash")
        case .peer: return PageTokens.color("wash")
        default: return PageTokens.color("paper")
        }
    }

    /// `color-mix(in srgb, var(--you) 30%, transparent)` is the `you` token at 30 % opacity; the same for `mate`.
    static func borderColor(_ k: CardKind, queued: Bool = false) -> PColor {
        switch k {
        case .you: return PageTokens.color("you").withAlphaComponent(0.3)
        case .mate: return PageTokens.color("mate").withAlphaComponent(0.3)
        case .reply, .replyNeeds: return queued ? PageTokens.color("you") : PageTokens.color("line")
        default: return PageTokens.color("line")
        }
    }

    static var edgeColor: PColor { PageTokens.color("ask-line") }

    // MARK: Painting

    /// A rounded rectangle path with an own radius on each corner (x and y), so the inside of a border of unequal widths has the curve CSS gives it.
    static func path(_ r: CGRect, tl: CGSize, tr: CGSize, br: CGSize, bl: CGSize) -> CGPath {
        let k: CGFloat = 0.5522847498
        let p = CGMutablePath()
        p.move(to: CGPoint(x: r.minX + tl.width, y: r.minY))
        p.addLine(to: CGPoint(x: r.maxX - tr.width, y: r.minY))
        p.addCurve(to: CGPoint(x: r.maxX, y: r.minY + tr.height), control1: CGPoint(x: r.maxX - tr.width * (1 - k), y: r.minY), control2: CGPoint(x: r.maxX, y: r.minY + tr.height * (1 - k)))
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - br.height))
        p.addCurve(to: CGPoint(x: r.maxX - br.width, y: r.maxY), control1: CGPoint(x: r.maxX, y: r.maxY - br.height * (1 - k)), control2: CGPoint(x: r.maxX - br.width * (1 - k), y: r.maxY))
        p.addLine(to: CGPoint(x: r.minX + bl.width, y: r.maxY))
        p.addCurve(to: CGPoint(x: r.minX, y: r.maxY - bl.height), control1: CGPoint(x: r.minX + bl.width * (1 - k), y: r.maxY), control2: CGPoint(x: r.minX, y: r.maxY - bl.height * (1 - k)))
        p.addLine(to: CGPoint(x: r.minX, y: r.minY + tl.height))
        p.addCurve(to: CGPoint(x: r.minX + tl.width, y: r.minY), control1: CGPoint(x: r.minX, y: r.minY + tl.height * (1 - k)), control2: CGPoint(x: r.minX + tl.width * (1 - k), y: r.minY))
        p.closeSubpath()
        return p
    }

    private static func round(_ r: CGFloat) -> CGSize { CGSize(width: r, height: r) }

    /// Paints one group, or the part of it that `clip` shows. `shape` is the whole group's rectangle; where the group goes on past `clip` (above when the
    /// group began before the first paragraph in view, below when it goes on after the last), the caller stretches `shape` beyond `clip`, so no cap shows
    /// there. Fill, then the border ring, then the yellow edge of a reply that needs you.
    static func paint(_ kind: CardKind, queued: Bool = false, shape: CGRect, clip: CGRect, in ctx: CGContext) {
        guard kind != .none else { return }
        let m = metrics(kind)
        let r = radius
        let bl = m.borderLeft, b = border
        ctx.saveGState()
        ctx.clip(to: clip)
        if queued, kind == .reply || kind == .replyNeeds {
            // `.reply.queued`: a second blue line just outside the border (box-shadow: 0 0 0 1px).
            let halo = shape.insetBy(dx: -1, dy: -1)
            ctx.setFillColor(PageTokens.color("you").cgColor)
            ctx.addPath(path(halo, tl: round(r + 1), tr: round(r + 1), br: round(r + 1), bl: round(r + 1)))
            ctx.fillPath()
        }
        let outer = path(shape, tl: round(r), tr: round(r), br: round(r), bl: round(r))
        ctx.setFillColor(fill(kind).cgColor)
        ctx.addPath(outer); ctx.fillPath()
        let inner = CGRect(x: shape.minX + bl, y: shape.minY + b, width: shape.width - bl - b, height: shape.height - 2 * b)
        let innerPath = path(inner, tl: CGSize(width: max(0, r - bl), height: r - b), tr: round(r - b), br: round(r - b), bl: CGSize(width: max(0, r - bl), height: r - b))
        ctx.setFillColor(borderColor(kind, queued: queued).cgColor)
        ctx.addPath(outer); ctx.addPath(innerPath); ctx.fillPath(using: .evenOdd)
        if kind == .replyNeeds {
            // The left border is the yellow one; CSS joins it to the thin ones along the line from each outer corner to the matching inner corner.
            ctx.saveGState()
            ctx.addPath(outer); ctx.addPath(innerPath); ctx.clip(using: .evenOdd)
            let reach = r + 2
            ctx.move(to: CGPoint(x: shape.minX - 1, y: shape.minY - 0.25))
            ctx.addLine(to: CGPoint(x: shape.minX + reach, y: shape.minY + reach * b / bl))
            ctx.addLine(to: CGPoint(x: shape.minX + reach, y: shape.maxY - reach * b / bl))
            ctx.addLine(to: CGPoint(x: shape.minX - 1, y: shape.maxY + 0.25))
            ctx.closePath()
            ctx.setFillColor(edgeColor.cgColor)
            ctx.fillPath()
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    /// One group as the canvas draws it: the vertical range `top...bottom` of the group in view, and whether the group starts and ends there (`capTop`,
    /// `capBottom`). An open end is stretched past the clip by more than the radius, so the curve and the border are out of sight.
    static func paint(_ c: CardRect, in ctx: CGContext) {
        let bleed = radius + 4
        let clip = CGRect(x: c.x - 2, y: c.top - (c.capTop ? 0 : 0.5), width: c.width + 4, height: c.bottom - c.top + (c.capTop ? 0 : 0.5) + (c.capBottom ? 0 : 0.5))
        let shape = CGRect(x: c.x, y: c.top - (c.capTop ? 0 : bleed), width: c.width, height: c.bottom - c.top + (c.capTop ? 0 : bleed) + (c.capBottom ? 0 : bleed))
        paint(c.kind, queued: c.queued, shape: shape, clip: clip, in: ctx)
    }
}

/// One group's rectangle as the canvas draws it, in the canvas's own coordinates.
struct CardRect: Equatable {
    var kind: CardKind
    var queued = false
    var x: CGFloat
    var width: CGFloat
    var top: CGFloat
    var bottom: CGFloat
    var capTop: Bool
    var capBottom: Bool
}

/// One capsule as the canvas draws it, in the canvas's own coordinates: behind a button's words (`Styles.pillKey`).
struct PillRect: Equatable {
    var kind: PillKind
    var rect: CGRect
}

extension CardLook {
    static func pillFill(_ k: PillKind) -> PColor {
        switch k {
        case .pressed: return PageTokens.color("you-wash")
        case .filled: return PageTokens.color("you")
        default: return PageTokens.color("paper")
        }
    }

    static func pillBorder(_ k: PillKind) -> PColor {
        switch k {
        case .pressed, .filled, .sheet: return PageTokens.color("you")
        default: return PageTokens.color("line")
        }
    }

    /// A capsule: a fill, then a 1 px border inside it. A pill is fully round, the sheet button has the page's 8 pt corners.
    static func paint(_ p: PillRect, in ctx: CGContext) {
        let r = p.kind.isButton ? 8 : p.rect.height / 2
        let outer = path(p.rect, tl: CGSize(width: r, height: r), tr: CGSize(width: r, height: r), br: CGSize(width: r, height: r), bl: CGSize(width: r, height: r))
        let inset = p.rect.insetBy(dx: border, dy: border)
        let ri = max(0, r - border)
        let inner = path(inset, tl: CGSize(width: ri, height: ri), tr: CGSize(width: ri, height: ri), br: CGSize(width: ri, height: ri), bl: CGSize(width: ri, height: ri))
        ctx.setFillColor(pillFill(p.kind).cgColor)
        ctx.addPath(outer); ctx.fillPath()
        ctx.setFillColor(pillBorder(p.kind).cgColor)
        ctx.addPath(outer); ctx.addPath(inner); ctx.fillPath(using: .evenOdd)
    }
}

/// One laid-out paragraph as the scan reads it: the `CardCode` of its first character (0 for a paragraph outside any group) and where its fragment lies.
struct CardFragment: Equatable {
    var code: UInt8
    var minY: CGFloat
    var maxY: CGFloat
}

/// The groups in a run of laid-out fragments, top to bottom, as vertical ranges (a pure function, so it is tested without TextKit). A fragment's frame includes
/// the spacing before and after its paragraph and the next fragment starts where it ends, so a group's range needs no gap filled; a group's rectangle starts
/// below its margin (the first paragraph's frame holds it). A group that began above the first fragment is open at the top (`capTop` false); one that goes on
/// below the last fragment is open at the bottom unless the fragments reach the document's end.
enum CardScan {
    struct Group: Equatable {
        var kind: CardKind
        var queued: Bool
        var top: CGFloat
        var bottom: CGFloat
        var capTop: Bool
        var capBottom: Bool
    }

    static func groups(_ fragments: [CardFragment], reachedEnd: Bool) -> [Group] {
        var out: [Group] = []
        var cur: Group?
        func flush(capBottom: Bool) {
            if var g = cur { g.capBottom = capBottom; out.append(g) }
            cur = nil
        }
        for f in fragments {
            let kind = CardCode.kind(f.code)
            if let g = cur, kind != g.kind || CardCode.starts(f.code) { flush(capBottom: true) }
            guard kind != .none else { continue }
            if cur == nil {
                let start = CardCode.starts(f.code)
                cur = Group(kind: kind, queued: CardCode.isQueued(f.code), top: f.minY + (start ? CardLook.metrics(kind).marginTop : 0), bottom: f.maxY, capTop: start, capBottom: false)
            } else {
                cur?.bottom = f.maxY
            }
        }
        flush(capBottom: reachedEnd)
        return out
    }
}

// MARK: - The canvas

/// One view that lies under the text view's own views (its selection, its text) and draws the groups in view. It never takes a click.
final class CardCanvas: PView {
    var cards: [CardRect] = [] {
        didSet { if cards != oldValue { markNeedsDisplay() } }
    }
    var pills: [PillRect] = [] {
        didSet { if pills != oldValue { markNeedsDisplay() } }
    }

    private func markNeedsDisplay() {
        #if os(macOS)
        needsDisplay = true
        #else
        setNeedsDisplay()
        #endif
    }

    #if os(macOS)
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidChangeEffectiveAppearance() { needsDisplay = true }
    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        for c in cards { CardLook.paint(c, in: ctx) }
        for p in pills { CardLook.paint(p, in: ctx) }
    }
    #else
    override init(frame: CGRect) {
        super.init(frame: frame)
        // A UIView is opaque by default and shows black where it draws nothing: the canvas lies over the text view's paper and draws only the cards.
        isOpaque = false
        backgroundColor = .clear
    }
    required init?(coder: NSCoder) { fatalError("not used") }
    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool { false }
    override func traitCollectionDidChange(_ previous: UITraitCollection?) { super.traitCollectionDidChange(previous); setNeedsDisplay() }
    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        for c in cards { CardLook.paint(c, in: ctx) }
        for p in pills { CardLook.paint(p, in: ctx) }
    }
    #endif
}
