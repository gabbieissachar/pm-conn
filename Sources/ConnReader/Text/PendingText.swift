// The faded copies at the end of the conversation (ROADMAP N174), as the text view draws them: the page's `pendingNode` (`template.html`). Each is one
// paragraph, so one dashed box goes behind it (`View/CodeBox.swift`), with its lines joined by the line separator and its buttons as the reader's
// own links, which a copy leaves out. Colours and sizes are `BarStyle`'s. macOS and iOS.
import Foundation
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum PendingText {
    /// The value of `Styles.boxKey` on a faded copy's paragraph (`Styles.boxCode` is 1, `Styles.boxAsk` is 2).
    static let boxKind = 3
    /// How strongly the copy reads, on its paragraph, for the box behind it.
    static let strengthKey = NSAttributedString.Key("conn.reader.sent.strength")
    static let line = "\u{2028}"

    /// What each button says (the page's words).
    static func words(_ action: SendStatusLine.Action) -> String {
        switch action {
        case .undo: return "Undo"
        case .now: return "Send now"
        case .dismiss: return "Dismiss"
        }
    }

    static func build(_ copies: [PendingCopy]) -> NSMutableAttributedString {
        let out = NSMutableAttributedString()
        for copy in copies { out.append(one(copy)) }
        return out
    }

    private static func one(_ copy: PendingCopy) -> NSAttributedString {
        let alpha = copy.strength
        let style = NSMutableParagraphStyle()
        // The box's padding is the page's `.input` (1 pt border and 11 pt), and TextKit already keeps `linePadding` at each end of a line.
        let inset = BarStyle.sentPadX + 1 - PageTokens.linePadding
        style.firstLineHeadIndent = BarStyle.sentIndent + inset
        style.headIndent = BarStyle.sentIndent + inset
        style.tailIndent = -inset
        style.paragraphSpacingBefore = BarStyle.sentGapAbove + BarStyle.sentPadY
        style.paragraphSpacing = BarStyle.sentGapBelow + BarStyle.sentPadY
        style.lineSpacing = Styles.lineSpacing(size: PageTokens.Size.body, ratio: PageTokens.Size.bodyLine, font: PFont.systemFont(ofSize: BarStyle.sentText))

        let out = NSMutableAttributedString()
        func add(_ s: String, size: CGFloat, color: BarStyle.Token, bold: Bool = false, extra: [NSAttributedString.Key: Any] = [:]) {
            var attributes: [NSAttributedString.Key: Any] = [
                .font: bold ? PFont.boldSystemFont(ofSize: size) : PFont.systemFont(ofSize: size),
                .foregroundColor: BarStyle.platform(color, alpha),
            ]
            attributes.merge(extra) { _, new in new }
            out.append(NSAttributedString(string: s, attributes: attributes))
        }

        add("You", size: BarStyle.sentSmall, color: BarStyle.you, bold: true)
        add("  " + copy.line.say, size: BarStyle.sentSmall, color: BarStyle.muted)
        for action in copy.line.actions {
            guard let url = URL(string: ReaderAction.sent(action, copy.id).link) else { continue }
            add("  ", size: BarStyle.sentSmall, color: BarStyle.muted)
            // Undo is the filled one, as on the page.
            var extra: [NSAttributedString.Key: Any] = [.link: url]
            if action == .undo { extra[.backgroundColor] = BarStyle.platform(BarStyle.you, alpha) }
            add("\u{00A0}\(words(action))\u{00A0}", size: BarStyle.sentSmall, color: action == .undo ? BarStyle.paper : BarStyle.you, bold: action == .undo, extra: extra)
        }
        if !copy.line.hint.isEmpty { add(line + copy.line.hint, size: BarStyle.sentSmall, color: BarStyle.muted) }
        let typed = copy.text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n", with: line)
        if !typed.isEmpty { add(line + typed, size: BarStyle.sentText, color: BarStyle.ink) }
        add("\n", size: BarStyle.sentText, color: BarStyle.ink)

        let whole = NSRange(location: 0, length: out.length)
        out.addAttributes([.paragraphStyle: style, Styles.boxKey: boxKind, strengthKey: alpha], range: whole)
        return out
    }
}
