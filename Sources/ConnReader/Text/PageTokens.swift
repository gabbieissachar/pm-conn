// The reader page's design tokens as the native reader's own (slice Q2, ROADMAP N195). The page (`setup/transcript-reader/prototype/template.html`) draws with
// a few CSS variables in a light block and a dark twin, a type scale and two widths; the native reader draws with these, so a person who knows one knows the other.
// The values are written here once and held to the page by `tools/page-tokens.js` (it reads the page and writes `tools/page-tokens.json`) and by
// `PageTokensTests`, which fails when a native token, size or width differs from that file. A colour is named as the page's variable without its dashes
// (`you-wash`). Compiles for macOS and iOS (AppKit or UIKit for the platform colour, SwiftUI for the panels).
import Foundation
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One colour variable of the page: its name and its value in the light and the dark scheme (sRGB, 0xRRGGBB).
struct PageColor: Equatable {
    let name: String
    let light: UInt32
    let dark: UInt32
}

public enum PageTokens {
    /// The page's colour variables the native reader draws with, in the page's own order. Yellow (`ask`) is for "Needs you" and the asks box alone, red (`open`)
    /// for a failure alone, blue (`you`) is you and the links, purple (`mate`) is Firstmate, green (`ok`) is a settled state in a panel.
    static let colors: [PageColor] = [
        PageColor(name: "ink", light: 0x1D2433, dark: 0xE7E9EE),
        PageColor(name: "muted", light: 0x5D6779, dark: 0xA3AAB8),
        PageColor(name: "faint", light: 0x8B93A3, dark: 0x7B8394),
        PageColor(name: "line", light: 0xDFE3EA, dark: 0x343A46),
        PageColor(name: "paper", light: 0xFFFFFF, dark: 0x1B1F27),
        PageColor(name: "wash", light: 0xF4F5F8, dark: 0x12151B),
        PageColor(name: "you", light: 0x1F5FD1, dark: 0x8DB4FF),
        PageColor(name: "you-wash", light: 0xE9F0FD, dark: 0x1D2A44),
        PageColor(name: "mate", light: 0x6B3FC4, dark: 0xC3A6FF),
        PageColor(name: "mate-wash", light: 0xF1ECFB, dark: 0x2A2340),
        PageColor(name: "ask", light: 0x8A5A00, dark: 0xFFD27A),
        PageColor(name: "ask-wash", light: 0xFFF3D6, dark: 0x3A2F15),
        PageColor(name: "ask-line", light: 0xF0C45C, dark: 0xA3802E),
        PageColor(name: "ok", light: 0x2F6B45, dark: 0x8FD3A8),
        PageColor(name: "ok-wash", light: 0xE8F3EC, dark: 0x1B3024),
        PageColor(name: "open", light: 0xB4232D, dark: 0xFF8A8A),
        PageColor(name: "code", light: 0xF1F3F6, dark: 0x252A34),
        PageColor(name: "dim", light: 0x657083, dark: 0x8F97A8),
        PageColor(name: "tk-del", light: 0xFBE3E3, dark: 0x4A2326),
        PageColor(name: "tk-add", light: 0xE1F4E6, dark: 0x1D3A28),
    ]

    private static let byName: [String: PageColor] = Dictionary(uniqueKeysWithValues: colors.map { ($0.name, $0) })

    /// The value of a token in one scheme, or nil for a name the native reader does not have.
    public static func hex(_ name: String, dark: Bool) -> UInt32? { byName[name].map { dark ? $0.dark : $0.light } }

    private static func parts(_ hex: UInt32) -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        (CGFloat((hex >> 16) & 0xFF) / 255, CGFloat((hex >> 8) & 0xFF) / 255, CGFloat(hex & 0xFF) / 255)
    }

    /// A platform colour that is the page's light value in the light appearance and its dark value in the dark one, decided each time it is drawn.
    private static func dynamic(_ c: PageColor) -> PColor {
        let l = parts(c.light), d = parts(c.dark)
        #if os(macOS)
        return NSColor(name: nil) { appearance in
            let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            let v = isDark ? d : l
            return NSColor(srgbRed: v.r, green: v.g, blue: v.b, alpha: 1)
        }
        #else
        return UIColor { trait in
            let v = trait.userInterfaceStyle == .dark ? d : l
            return UIColor(red: v.r, green: v.g, blue: v.b, alpha: 1)
        }
        #endif
    }

    private static let platform: [String: PColor] = Dictionary(uniqueKeysWithValues: colors.map { ($0.name, dynamic($0)) })

    /// The platform colour of a token. A name the table lacks is a programming error, caught by the unit tests at once.
    static func color(_ name: String) -> PColor {
        guard let c = platform[name] else { preconditionFailure("PageTokens has no colour named \(name)") }
        return c
    }

    /// The same colour for SwiftUI.
    static func swiftUI(_ name: String) -> Color {
        #if os(macOS)
        return Color(nsColor: color(name))
        #else
        return Color(uiColor: color(name))
        #endif
    }

    // MARK: Type

    /// The type sizes of the page, in points (a CSS px is a point here), by the part of the page that sets them, and the page's line height where it gives
    /// one as a ratio of the size. `tools/page-tokens.js` reads the same from the page's rules (`type` in the manifest).
    enum Size {
        static let body: Float = 16        // html, body { font: 16px/1.5 }
        static let who: Float = 12         // .who: the line with the name, the time and the tags
        static let chip: Float = 11        // .chip: a tag
        static let button: Float = 12      // .pin and its kin: Pin, Hide, Queue, Reply
        static let more: Float = 13        // .more: "Show full reply"
        static let code: Float = 13        // .md code: a code span, whatever the size around it
        static let pre: Float = 12         // .md pre: a code block
        static let table: Float = 14       // .md table
        static let asks: Float = 15        // .asks: the box over a folded reply that asks
        static let agentMessage: Float = 15 // .agent-msg: the agent's words between its calls
        static let heading: Float = 15     // .md h4: markdown turns every heading in a reply into this one
        static let stepsRow: Float = 12    // .steps-row: the closed row of tool steps
        static let step: Float = 13        // .step
        static let stepKind: Float = 11    // .step .k
        static let codeLabel: Float = 10   // .code-label: the language on a code block
        static let docChip: Float = 13     // .doc-chip: a file's chip
        static let askTitle: Float = 15    // .ask-head b: a permission card's title (slice Q11, and the rest of the ask- sizes)
        static let askTag: Float = 11      // .ask-tag: "Needs you" over the title
        static let askTime: Float = 12     // .ask-time
        static let askWhere: Float = 12    // .ask-where: the folder
        static let askField: Float = 14    // .ask-field: a short value
        static let askKey: Float = 12      // .ask-key: an input's name
        static let askValue: Float = 13    // .ask-val.mono
        static let askPre: Float = 13      // pre.ask-val: a long value
        static let askButton: Float = 14   // .ask-foot .btn
        static let askSay: Float = 13      // .ask-say: what the buttons do, or what happened
        static let askNote: Float = 12     // .ask-note: the offer that is not given here
        static let askLine: Float = 1.45   // a card is one paragraph, so one line height for all of it: the long value's
        static let bodyLine: Float = 1.5
        static let preLine: Float = 1.45
        static let tableLine: Float = 1.4
        static let agentMessageLine: Float = 1.45

        /// Every entry by the manifest's name: size and the line height the native reader draws (nil when it draws the page's none).
        static let all: [(name: String, size: Float, line: Float?)] = [
            ("body", body, bodyLine), ("who", who, nil), ("chip", chip, nil), ("button", button, nil), ("more", more, nil), ("code", code, nil),
            ("pre", pre, preLine), ("table", table, tableLine), ("asks", asks, nil), ("agent-msg", agentMessage, agentMessageLine), ("heading", heading, nil),
            ("steps-row", stepsRow, nil), ("step", step, nil), ("step-kind", stepKind, nil), ("code-label", codeLabel, nil), ("doc-chip", docChip, nil),
            ("ask-title", askTitle, nil), ("ask-tag", askTag, nil), ("ask-time", askTime, nil), ("ask-where", askWhere, nil), ("ask-field", askField, nil),
            ("ask-key", askKey, nil), ("ask-value", askValue, nil), ("ask-pre", askPre, nil), ("ask-button", askButton, nil), ("ask-say", askSay, nil), ("ask-note", askNote, nil),
        ]
    }

    // MARK: Widths

    /// The page's widths in points (1 rem is 16): the column (`--col: 44rem`), the longest line of prose (`--measure: 35rem`) and the column's side padding
    /// (`main { padding: 10px 12px 80px }`). The text of the column is the column less its two side paddings.
    enum Width {
        static let column: CGFloat = 704
        static let measure: CGFloat = 560
        static let gutter: CGFloat = 12
        static var text: CGFloat { column - 2 * gutter }
    }

    /// The room TextKit keeps at each end of a line (`NSTextContainer.lineFragmentPadding`, which the reader sets to this, slice Q3): the page's card padding. The
    /// text container is the card's rectangle (the page's column less its side paddings), so a reply's words sit this far inside the card by default and a
    /// paragraph needs an indent only for the card's border and for a bubble's margin. A line's text is the container's width less twice this, an indent
    /// and a positive tail indent are both measured from this far inside the container (a tail of 560 is a line of 560, the indent counted from the same place).
    static let linePadding: CGFloat = 12
}

/// Where the reader's text column sits in a view of a given width: the page's column of cards, at most 680 pt wide, centred, and never closer to the edge than
/// the page's side padding (12 pt, `PageTokens.Width.gutter`). The text container is the cards' width, so it is the column and nothing is added to it.
enum ReaderColumn {
    static func sideInset(width: CGFloat, gutter: CGFloat = PageTokens.Width.gutter) -> CGFloat {
        max(gutter, ((width - PageTokens.Width.text) / 2).rounded(.down))
    }
}
