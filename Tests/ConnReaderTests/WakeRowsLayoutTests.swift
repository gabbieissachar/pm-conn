import Testing
import Foundation
#if os(macOS)
import AppKit
@testable import ConnReader

/// What TextKit 2 does with the paragraphs of slice Q6's rows, measured on a text layout manager made by hand (the facts the row's design stands on; the picture check shows the
/// rest): a line cut with an ellipsis stays one line, a tail indent keeps the cut short of the count the row draws itself, a centred line's fragment is centred in the column, and a
/// negative indent does not start a line left of the text region (which is why a row's words start where a card's do).
@Suite("Wake rows: what TextKit 2 does with their paragraphs", .serialized) @MainActor struct WakeRowsLayoutTests {
    struct Placed { var frames: [CGRect]; var lines: [[CGRect]] }

    func lay(_ text: NSAttributedString, width: CGFloat = 400, padding: CGFloat = 12) -> Placed {
        let storage = NSTextStorage(attributedString: text)
        let content = NSTextContentStorage()
        content.textStorage = storage
        let layout = NSTextLayoutManager()
        content.addTextLayoutManager(layout)
        content.primaryTextLayoutManager = layout
        let tc = NSTextContainer(size: CGSize(width: width, height: 0))
        tc.lineFragmentPadding = padding
        layout.textContainer = tc
        var out = Placed(frames: [], lines: [])
        layout.enumerateTextLayoutFragments(from: layout.documentRange.location, options: [.ensuresLayout]) { f in
            out.frames.append(f.layoutFragmentFrame)
            out.lines.append(f.textLineFragments.map { $0.typographicBounds })
            return true
        }
        return out
    }

    func para(_ build: (NSMutableParagraphStyle) -> Void) -> NSParagraphStyle {
        let p = NSMutableParagraphStyle()
        build(p)
        return p
    }

    func text(_ s: String, _ style: NSParagraphStyle, size: CGFloat = 13) -> NSAttributedString {
        NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size), .paragraphStyle: style])
    }

    let long = "09:10 Wake-up \u{00B7} " + String(repeating: "a long label that runs on and on ", count: 8)

    @Test func aLineCutWithAnEllipsisStaysOneLineAndAPlainOneWraps() {
        let plain = lay(text(long, para { _ in }))
        let cut = lay(text(long, para { $0.lineBreakMode = .byTruncatingTail }))
        #expect((plain.lines.first?.count ?? 0) > 1, "without the cut the label wraps")
        #expect(cut.lines.first?.count == 1 && (cut.frames.first?.height ?? 99) < 20, "with it the label is one line: \(cut.lines)")
    }

    @Test func aTailIndentKeepsTheCutShortOfTheCountARowDrawsItself() {
        let free = lay(text(long, para { $0.lineBreakMode = .byTruncatingTail }))
        let reserved = lay(text(long, para { $0.lineBreakMode = .byTruncatingTail; $0.tailIndent = -40 }))
        let region: CGFloat = 400 - 24
        let a = free.lines.first?.first?.width ?? 0, b = reserved.lines.first?.first?.width ?? 0
        #expect(a > region - 8 && a <= region, "the cut line fills the text region: \(a)")
        #expect(b <= region - 40 && b > region - 60, "with a reserve of 40 it stops short of it: \(b)")
        #expect(reserved.lines.first?.count == 1)
    }

    @Test func aCentredLineIsCentredInTheColumnByItsFragment() {
        let centred = lay(text("Firstmate rang again \u{00B7} 09:14", para { $0.alignment = .center }, size: 12))
        let f = centred.frames[0]
        #expect(abs((f.minX + f.width / 2) - 200) < 1, "the fragment's middle is the column's middle: \(f)")
    }

    @Test func aNegativeIndentDoesNotStartALineLeftOfTheTextRegion() {
        let base = lay(text("09:10 Wake-up", para { _ in }))
        let pulled = lay(text("09:10 Wake-up", para { $0.firstLineHeadIndent = -10; $0.headIndent = -10 }))
        #expect(base.frames.first?.minX == 12 && pulled.frames.first?.minX == 12, "both start at the text region's edge: \(base.frames) \(pulled.frames)")
    }
}
#endif
