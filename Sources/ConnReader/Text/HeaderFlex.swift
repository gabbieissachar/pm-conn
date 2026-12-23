// The page's header line as a flex row, laid out for the width in force (slice Q3b, ROADMAP N230). On the page a message's and a reply's line (`.who`,
// `prototype/template.html` line 158) is `display: flex; flex-wrap: wrap; gap: 0 6px`: its items wrap one by one (never inside an item), and the first capsule has
// `margin-left: auto`, so on the line that holds it the capsules end at the line's right edge. Below 440 px of page width the queue chip has `margin-right: 100%`, so it
// has a line of its own. The built text knows no width (it is cached), so the stored line is only marked (`FlexRole` on every run, `Styles.flexKey`) and the line is
// laid out when TextKit asks for it: `FlexParagraph` hands TextKit a copy of the same length in which a gap at a line break is a line separator (and the tab that takes
// a capsule to the left stop), the gap before the right-aligned capsules is a tab, and the paragraph style has the stops. Nothing here touches the storage: Copy, Find,
// the Mirror and the selection read the stored characters. The pure parts (`plan`, `narrow`, `display`) are tested without TextKit. Compiles for macOS and iOS.
import Foundation
import CoreText
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What a run of a header line is, for the layout above. Only a line in a bubble or card is marked; every other paragraph has no role.
enum FlexRole: UInt8 {
    case none = 0
    /// A word item: the name, the time, the busy note, a chip, a capsule's label.
    case item = 1
    /// The gap between two items that are not capsules (the page's 6 px column gap).
    case gap = 2
    /// The gap before the first capsule: where the page's `margin-left: auto` takes the free room.
    case autoGap = 3
    /// The gap between two capsules.
    case pillGap = 4
    /// The paragraph's end.
    case end = 5
    /// The queue chip: an item the page gives `margin-right: 100%` below 440 px.
    case fill = 6
}

enum HeaderFlex {
    /// A capsule's border and padding on each side of its label (the page's `.pin`: 1 px and `padding: 0 9px`).
    static let pad: CGFloat = CardLook.pillPadX + CardLook.border
    /// The page's chip has 7 px of padding on each side (`.chip`: `padding: 1px 7px`). The native chip's padding is the no-break space at each end of its words, which is
    /// narrower, so the plan counts the page's width and a line breaks where the page's breaks; the chip itself is drawn as wide as its text (the page's rounded, padded chip
    /// is ledger row 80).
    static let chipPad: CGFloat = 7
    /// The page's `@media (max-width: 440px)`.
    static let narrowLimit: CGFloat = 440
    /// Room a line keeps so that a line the plan keeps whole is not wrapped by TextKit for a hair's width of difference between a measure and its own.
    static let slack: CGFloat = 0.5
    /// The tab, the line separator and the zero-width space the laid-out copy is made of.
    static let tab = "\t"
    static let lineBreak = "\u{2028}"
    static let zero = "\u{200B}"

    /// Whether the page's width is 440 pt or less. The reader's view is the container plus the two side insets (12 pt each) while the column is narrower than 704 pt, and a
    /// wider view has a 680 pt column, so the page's rule is a container of 416 pt or less.
    static func narrow(containerWidth: CGFloat) -> Bool { containerWidth + 2 * PageTokens.Width.gutter <= narrowLimit }

    // MARK: The page's flex rule

    struct Item: Equatable {
        /// The item's own width: a label's words.
        var width: CGFloat
        var pill = false
        /// `margin-left: auto`: the first capsule.
        var auto = false
        /// `margin-right: 100%`: the queue chip below 440.
        var fills = false
        /// The width the line has to hold: a capsule's border and padding are part of its box.
        var outer: CGFloat { width + (pill ? 2 * HeaderFlex.pad : 0) }
    }

    struct Line: Equatable {
        var items: Range<Int>
        /// The item whose auto margin takes this line's free room: the capsules from there to the end of the line are right aligned. nil: the line is left aligned.
        var auto: Int?
    }

    /// The page's line breaking: items go on a line while they and the gaps between them fit; one that does not starts the next line (one wider than the line stands
    /// alone); an item that fills the line is alone on it. `gaps[i]` is the gap between item i and item i + 1. `available` is the line's content width.
    static func plan(_ items: [Item], gaps: [CGFloat], available: CGFloat) -> [Line] {
        guard !items.isEmpty else { return [] }
        let limit = available - slack
        let finish: (Range<Int>) -> Line = { r in Line(items: r, auto: r.first(where: { items[$0].auto })) }
        var lines: [Line] = []
        var start = 0
        var used: CGFloat = 0
        for i in items.indices {
            let outer = items[i].outer + (items[i].fills ? available : 0)
            if i == start { used = outer; continue }
            let need = used + (i - 1 < gaps.count ? gaps[i - 1] : 0) + outer
            if need > limit {
                lines.append(finish(start..<i))
                start = i
                used = outer
            } else {
                used = need
            }
        }
        lines.append(finish(start..<items.count))
        return lines
    }

    // MARK: Reading a stored line

    /// One run of a stored line.
    struct Part: Equatable {
        var range: NSRange
        var role: FlexRole
        var pill: Bool
    }

    /// The marked runs of a paragraph in order, or empty when it is not a header line.
    static func parts(of s: NSAttributedString) -> [Part] {
        guard s.length > 0, s.attribute(Styles.flexKey, at: 0, effectiveRange: nil) != nil else { return [] }
        var out: [Part] = []
        s.enumerateAttribute(Styles.flexKey, in: NSRange(location: 0, length: s.length), options: []) { v, range, _ in
            guard let raw = v as? Int, let role = FlexRole(rawValue: UInt8(truncatingIfNeeded: raw)), role != .none else { return }
            let pill = (s.attribute(Styles.pillKey, at: range.location, effectiveRange: nil) as? Int ?? 0) != 0
            out.append(Part(range: range, role: role, pill: pill))
        }
        return out
    }

    /// The width of a stretch of a stored line as TextKit lays it out: the line's typographic width with the stretch's own fonts.
    static func width(of s: NSAttributedString, _ range: NSRange) -> CGFloat {
        guard range.length > 0 else { return 0 }
        let line = CTLineCreateWithAttributedString(s.attributedSubstring(from: range) as CFAttributedString)
        return CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
    }

    /// The stored line split into items and the gaps between them: `gaps[i]` lies between `items[i]` and `items[i + 1]`. A line that begins with a gap (a reply with no tag and no
    /// time) has an empty first item.
    struct Row {
        var items: [Part]
        var gaps: [Part?]
        /// `gaps[i]` as plain gap widths, with the capsule padding each neighbour already holds in its box taken out (the page's 6 px, as the spaces make it).
        var gapWidths: [CGFloat]
        var flex: [Item]
    }

    static func row(of s: NSAttributedString, narrow: Bool, measure: (NSRange) -> CGFloat) -> Row? {
        let all = parts(of: s)
        guard !all.isEmpty else { return nil }
        var items: [Part] = []
        var gaps: [Part?] = []
        var pendingGap: Part?
        for part in all {
            switch part.role {
            case .item, .fill:
                if items.isEmpty {
                    if let g = pendingGap { items.append(Part(range: NSRange(location: 0, length: 0), role: .item, pill: false)); gaps.append(g) }
                } else {
                    gaps.append(pendingGap)
                }
                items.append(part)
                pendingGap = nil
            case .gap, .autoGap, .pillGap:
                pendingGap = part
            case .end, .none:
                break
            }
        }
        guard !items.isEmpty, gaps.count == items.count - 1 else { return nil }
        var widths: [CGFloat] = []
        var flex: [Item] = []
        let chars = s.string as NSString
        for (n, item) in items.enumerated() {
            let auto = n > 0 && gaps[n - 1]?.role == .autoGap
            var width = measure(item.range)
            // A tag chip: its words between two no-break spaces and a tint behind them.
            if !item.pill, item.range.length > 2, s.attribute(.backgroundColor, at: item.range.location, effectiveRange: nil) != nil,
               chars.character(at: item.range.location) == 0x00A0, chars.character(at: NSMaxRange(item.range) - 1) == 0x00A0 {
                let own = measure(NSRange(location: item.range.location, length: 1)) + measure(NSRange(location: NSMaxRange(item.range) - 1, length: 1))
                width += max(0, 2 * chipPad - own)
            }
            flex.append(Item(width: width, pill: item.pill, auto: auto, fills: narrow && item.role == .fill))
        }
        for (n, gap) in gaps.enumerated() {
            // A line that begins with a gap (a reply with no tag and no time) has an empty first item and the page has no gap before its first capsule.
            let raw = items[n].range.length == 0 ? 0 : (gap.map { measure($0.range) } ?? 0)
            widths.append(max(0, raw - (items[n].pill ? pad : 0) - (items[n + 1].pill ? pad : 0)))
        }
        return Row(items: items, gaps: gaps, gapWidths: widths, flex: flex)
    }

    // MARK: The laid-out copy

    /// The stored line as it is laid out in a text region `regionWidth` wide (the container less its line fragment padding at both ends), or nil when the stored line is right as
    /// it is (not a header line, or one line with no capsules to push right). The copy has the stored line's length and attributes: only a gap's characters and the paragraph style differ.
    /// `measure` gives the width of a stretch of the stored line (`width(of:_:)` for the real text).
    static func display(_ stored: NSAttributedString, regionWidth: CGFloat, narrow: Bool, measure: (NSRange) -> CGFloat) -> NSAttributedString? {
        guard let row = row(of: stored, narrow: narrow, measure: measure) else { return nil }
        let style = (stored.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle) ?? NSParagraphStyle.default
        let head = style.headIndent
        let first = style.firstLineHeadIndent
        // The words' right edge: a negative tail indent is a distance from the region's right end.
        let right = style.tailIndent > 0 ? style.tailIndent : regionWidth + style.tailIndent
        let available = right - max(head, first)
        let lines = plan(row.flex, gaps: row.gapWidths, available: available)
        guard !lines.isEmpty else { return nil }
        let aligned = lines.contains { $0.auto != nil }
        guard lines.count > 1 || aligned else { return nil }
        // The left stop takes a capsule that starts a continuation line to where its label begins (its border sits on the content edge); the right stop is where the right-aligned
        // capsules' labels end.
        let leftStop = head + pad
        let rightStop = right - pad
        var needsLeft = false
        for line in lines.dropFirst() where line.auto == nil && row.flex[line.items.lowerBound].pill { needsLeft = true }
        var starts = Set<Int>()
        for line in lines { starts.insert(line.items.lowerBound) }
        var autoStarts = Set<Int>()
        for line in lines { if let a = line.auto { autoStarts.insert(a) } }

        let out = NSMutableAttributedString(attributedString: stored)
        for (n, gap) in row.gaps.enumerated() {
            guard let gap, gap.range.length > 0 else { continue }
            let next = n + 1
            var text: [String]
            if starts.contains(next) {
                // A line ends here: the separator, then what the next line needs before its first item.
                text = [lineBreak]
                if autoStarts.contains(next) { text.append(tab); if needsLeft { text.append(tab) } }
                else if row.items[next].pill { text.append(tab) }
            } else if autoStarts.contains(next) {
                // The right-aligned capsules follow words on this line: one tab takes them to the right stop. (After no words at all, the left stop would take the first tab.)
                text = []
                let wordsBefore = row.items[0...n].contains { $0.range.length > 0 }
                if needsLeft && !wordsBefore { text.append(tab) }
                text.append(tab)
                let fill = gap.range.length - text.count
                guard fill >= 0 else { continue }
                out.replaceCharacters(in: gap.range, with: String(repeating: zero, count: fill) + text.joined())
                continue
            } else {
                continue
            }
            let fill = gap.range.length - text.count
            guard fill >= 0 else { continue }
            out.replaceCharacters(in: gap.range, with: text.joined() + String(repeating: zero, count: fill))
        }
        let copy = NSMutableParagraphStyle()
        copy.setParagraphStyle(style)
        var stops: [NSTextTab] = []
        if needsLeft { stops.append(NSTextTab(textAlignment: .left, location: leftStop, options: [:])) }
        if aligned { stops.append(NSTextTab(textAlignment: .right, location: rightStop, options: [:])) }
        copy.tabStops = stops
        copy.defaultTabInterval = 0
        out.addAttribute(.paragraphStyle, value: copy, range: NSRange(location: 0, length: out.length))
        return out
    }
}
