// Text styles as small value keys, so a built turn is plain data (text, runs of style keys) that any thread can make, the build cache
// can store, and the text view's storage turns into attributes only once per distinct style. The platform's font and colour types
// differ in name only (NSFont and UIFont), so this compiles for macOS and iOS with the aliases below.
import Foundation
#if os(macOS)
import AppKit
typealias PFont = NSFont
typealias PColor = NSColor
#else
import UIKit
typealias PFont = UIFont
typealias PColor = UIColor
#endif

/// The page's colour roles (slice Q2): each is one of `PageTokens`' colours. `label` is the page's ink and `secondary` its muted grey, `accent` its blue (you, links
/// and the reader's own buttons), `ask` its yellow (a reply that needs you, and nothing else), `ok` its green, `mate` its purple (Firstmate and the sessions a reply
/// names), `open` its red (a failure, and nothing else). Raw values 3 and 4 were `attention` and `good`; no stored file is read across the version change.
enum ColorKey: UInt8 { case label = 0, secondary = 1, accent = 2, ask = 3, ok = 4, mate = 5, open = 6, faint = 7, dim = 8, line = 9, paper = 10 }

/// A small label in the text with a tinted background: the header's tags and a file's chip.
enum TagKind: UInt8 { case none = 0, needs = 1, answered = 2, neutral = 3, typed = 4, picture = 5, doc = 6 }

/// The box behind a permission card (slice Q11), by the state the page colours it by (`.ask-card` and its classes): a fill and a border.
enum CardBox: UInt8 { case off = 0, open = 1, allowed = 2, denied = 3, ended = 4, away = 5 }

/// What a paragraph is, to the layout, among the page's wake-up and divider shapes (slice Q6): `StyleKey.row` holds the raw value, and a paragraph that has one is given a
/// `ReaderRowFragment` (`View/RowFragment.swift`), which draws what the page draws with a border or a pseudo-element.
enum RowKind: UInt8 {
    case none = 0
    /// A folded wake-up's row, or a closed run's: the page's `.fold` (13 px, a dashed line above, the words cut with an ellipsis, a count at the right edge).
    case fold = 1
    /// A wake-up that added something: `.who.wake-who` (12 px, muted, one line cut with an ellipsis).
    case line = 2
    /// A divider: `.divider` (12 px, faint, centred, a hairline on each side).
    case divider = 3
}

struct FontKey: Hashable {
    var size: Float
    var bold = false
    var italic = false
    var mono = false
}

struct ParaKey: Hashable {
    var indent: Float = 0
    var head: Float = 0
    var before: Float = 0
    var after: Float = 6
    var tab: Float = 0
    /// How far in from the right edge the text stops (a code box keeps its text off its edge).
    var tail: Float = 0
    /// The longest a line of this paragraph runs, in points of text (the page's `--measure`, 35 rem, for prose); 0 for no limit (a table, a code box). It is a
    /// positive tail indent, which TextKit measures from where the text region starts (the container's edge and its line fragment padding), plus the paragraph's own indent, so a container narrower than this is not narrowed further.
    var measure: Float = 0
    /// The page's line height as a ratio of the size where it is not the body's 1.5 (the agent's messages: 1.45); 0 for the default.
    var line: Float = 0
    /// Where the cap starts, from the text region's left edge (slice Q3): the left edge of the bubble or card the paragraph sits in, not a list's or a quote's own indent. The page
    /// caps the block (35 rem of its box), so a quote or a nested item ends where a paragraph ends. 0 outside a group.
    var capFrom: Float = 0
}

struct StyleKey: Hashable {
    var font: FontKey
    var color: ColorKey = .label
    var para: ParaKey = ParaKey()
    var codeBack = false
    var strike = false
    /// The text is a small tinted label (a tag or a file's chip).
    var tag: TagKind = .none
    /// The paragraph is a code box: `ReaderBoxFragment` draws the box behind it (`CodeBox.swift`).
    var box = false
    /// With `box`: the box is the tinted one over a folded asking reply (slice C4, `AskBox`), not a code box.
    var boxTint = false
    /// A permission card's box, in place of the two above.
    var askCard = CardBox.off
    /// A reply's plain words or inline code span: words that may name another session, which `SessionLinks` reads when the text is put in the view
    /// (slice C5). Nothing about how the text looks, so `Styles.attributes` ignores it.
    var refs = false
    /// The paragraph sits in a bubble or a card (slice Q3): `CardCode` says which, and whether it starts the group. `CardCanvas` draws the shape behind it.
    var card: UInt8 = 0
    /// The text is a button the canvas draws a capsule behind (slice Q3): `PillKind`'s raw value, 0 for none.
    var pill: UInt8 = 0
    /// The paragraph is one of the page's wake-up or divider shapes (slice Q6): `RowKind`'s raw value, 0 for none.
    var row: UInt8 = 0
    /// The run is part of a header line that is laid out for the width in force (slice Q3b): `FlexRole`'s raw value, 0 for a paragraph that is not one.
    var flex: UInt8 = 0
}

enum Styles {
    /// A code span's fill: the page's `--code`. Inside the asks box the page lets the yellow show through (`color-mix(--code 70%, transparent)`).
    static var codeBack: PColor { PageTokens.color("code") }
    static var codeBackInAsks: PColor { PageTokens.color("code").withAlphaComponent(0.7) }
    /// The box behind a code block (the page's `.md pre`: `--code`, no border) and the box over a folded asking reply (`.asks`: `--ask-wash`, no border).
    static var boxFill: PColor { PageTokens.color("code") }
    static var askBoxFill: PColor { PageTokens.color("ask-wash") }
    /// The attribute a box's paragraph carries, which the layout fragment looks for: `boxCode` for a code box, `boxAsk` for the asks box, `PendingText.boxKind` for a faded copy.
    static let boxKey = NSAttributedString.Key("conn.reader.codebox")
    static let boxCode = 1
    static let boxAsk = 2
    /// The attribute a bubble's or card's paragraph carries (`CardCode`), which the card canvas reads (slice Q3).
    static let cardKey = NSAttributedString.Key("conn.reader.card")
    /// The attribute a button's text carries (`PillKind`), which the card canvas draws a capsule behind (slice Q3).
    static let pillKey = NSAttributedString.Key("conn.reader.pill")
    /// The attribute a wake-up row's or divider's paragraph carries (`RowKind`), which the layout delegate gives a `ReaderRowFragment` for (slice Q6).
    static let rowKey = NSAttributedString.Key("conn.reader.row")
    /// The attribute a header line's runs carry (`FlexRole`), which `FlexParagraph` reads to lay the line out for the container's width (slice Q3b).
    static let flexKey = NSAttributedString.Key("conn.reader.flex")
    /// A permission card's value of `boxKey` is this and its `CardBox`, with `boxCardPre` added on a long value's paragraph.
    static let boxCard = 16
    static let boxCardPre = 8
    static func cardFill(_ c: CardBox) -> PColor {
        switch c {
        case .open: return PageTokens.color("ask-wash")
        case .allowed: return PageTokens.color("ok-wash")
        case .ended: return PageTokens.color("wash")
        case .off, .denied, .away: return PageTokens.color("paper")
        }
    }
    static func cardStroke(_ c: CardBox) -> PColor {
        switch c {
        case .open: return PageTokens.color("ask-line")
        case .allowed: return PageTokens.color("ok").withAlphaComponent(0.45)
        case .denied: return PageTokens.color("open").withAlphaComponent(0.55)
        case .off, .ended, .away: return PageTokens.color("line")
        }
    }

    /// The tag's wash, as the page's chips: yellow for "Needs you", the blue wash for a typed ask and a file chip, the code grey for the rest (Asked, Answered, a reminder, a picture).
    static func tagBackground(_ t: TagKind) -> PColor {
        switch t {
        case .none: return .clear
        case .needs: return PageTokens.color("ask-wash")
        case .typed, .doc: return PageTokens.color("you-wash")
        case .answered, .neutral, .picture: return PageTokens.color("code")
        }
    }

    static func color(_ c: ColorKey) -> PColor {
        switch c {
        case .label: return PageTokens.color("ink")
        case .secondary: return PageTokens.color("muted")
        case .accent: return PageTokens.color("you")
        case .ask: return PageTokens.color("ask")
        case .ok: return PageTokens.color("ok")
        case .mate: return PageTokens.color("mate")
        case .open: return PageTokens.color("open")
        case .faint: return PageTokens.color("faint")
        case .dim: return PageTokens.color("dim")
        case .line: return PageTokens.color("line")
        case .paper: return PageTokens.color("paper")
        }
    }

    static func font(_ f: FontKey) -> PFont {
        let size = CGFloat(f.size)
        if f.mono { return PFont.monospacedSystemFont(ofSize: size, weight: f.bold ? .bold : .regular) }
        let base = f.bold ? PFont.boldSystemFont(ofSize: size) : PFont.systemFont(ofSize: size)
        guard f.italic else { return base }
        #if os(macOS)
        return PFont(descriptor: base.fontDescriptor.withSymbolicTraits(f.bold ? [.italic, .bold] : .italic), size: size) ?? base
        #else
        return base.fontDescriptor.withSymbolicTraits(f.bold ? [.traitItalic, .traitBold] : .traitItalic).map { PFont(descriptor: $0, size: size) } ?? base
        #endif
    }

    /// The font's own line height, which TextKit gives a line when nothing else is asked.
    static func naturalLineHeight(_ font: PFont) -> CGFloat {
        #if os(macOS)
        return font.ascender - font.descender + font.leading
        #else
        return font.lineHeight
        #endif
    }

    /// The page's line height as TextKit's extra space between lines: its ratio (the paragraph's own, else 1.5, and 1.45 in a code block) times the size, less what the font already takes.
    static func lineSpacing(size: Float, ratio: Float, font: PFont) -> CGFloat {
        max(0, (CGFloat(ratio) * CGFloat(size) - naturalLineHeight(font)).rounded())
    }

    static func paragraph(_ p: ParaKey, lineSpacing: CGFloat) -> NSParagraphStyle {
        let s = NSMutableParagraphStyle()
        s.firstLineHeadIndent = CGFloat(p.indent)
        s.headIndent = CGFloat(p.head)
        s.paragraphSpacingBefore = CGFloat(p.before)
        s.paragraphSpacing = CGFloat(p.after)
        s.lineSpacing = lineSpacing
        if p.measure > 0 { s.tailIndent = CGFloat(p.measure) + CGFloat(p.capFrom) } else if p.tail > 0 { s.tailIndent = -CGFloat(p.tail) }
        if p.tab > 0 { s.tabStops = [NSTextTab(textAlignment: .left, location: CGFloat(p.tab), options: [:])] }
        return s
    }

    static func attributes(_ k: StyleKey) -> [NSAttributedString.Key: Any] {
        let font = Self.font(k.font)
        let ratio = k.para.line > 0 ? k.para.line : (k.box && !k.boxTint && k.askCard == .off ? PageTokens.Size.preLine : PageTokens.Size.bodyLine)
        let spacing = lineSpacing(size: k.font.size, ratio: ratio, font: font)
        var a: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color(k.color), .paragraphStyle: paragraph(k.para, lineSpacing: spacing)]
        if k.codeBack { a[.backgroundColor] = k.boxTint ? codeBackInAsks : codeBack }
        if k.tag != .none { a[.backgroundColor] = tagBackground(k.tag) }
        if k.askCard != .off { a[boxKey] = boxCard + Int(k.askCard.rawValue) + (k.box ? boxCardPre : 0) } else if k.box { a[boxKey] = k.boxTint ? boxAsk : boxCode }
        if k.card != 0 { a[cardKey] = Int(k.card) }
        if k.pill != 0 { a[pillKey] = Int(k.pill) }
        if let row = RowKind(rawValue: k.row), row != .none, let style = a[.paragraphStyle] as? NSParagraphStyle, let own = style.mutableCopy() as? NSMutableParagraphStyle {
            a[rowKey] = Int(k.row)
            // A row and a one-liner are one line, cut with an ellipsis at the column's edge (the page's `text-overflow`); a divider's words are centred.
            if row == .divider { own.alignment = .center } else { own.lineBreakMode = .byTruncatingTail }
            a[.paragraphStyle] = own
        }
        if k.flex != 0 { a[flexKey] = Int(k.flex) }
        if k.strike { a[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
        return a
    }
}
