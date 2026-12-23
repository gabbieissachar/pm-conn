// A markdown file as the text the reader's view draws (parity slice Q10): the reply's own blocks (`TurnTextMaker.blocks`), with a document's heading
// sizes, its front matter in a box, and where each heading sits, for the contents list. Foundation only: macOS and iOS.
import Foundation

enum DocRender {
    struct Heading: Equatable {
        let level: Int
        let words: String
        /// Where the heading starts in the built text, in UTF-16 units.
        let offset: Int
    }

    struct Rendered {
        let text: TurnText
        let headings: [Heading]
    }

    /// The page's heading sizes in a document (`.doc-md h1` to `h6`): 24, 20, 17, then 15.
    static func size(_ level: Int) -> Float { [24, 20, 17, 15][min(max(level, 1), 4) - 1] }

    /// A hash of the file's text, so the view knows a changed file from the one it holds.
    static func hash(_ source: String) -> UInt64 {
        source.utf8.reduce(into: 0xcbf2_9ce4_8422_2325) { h, byte in h = (h ^ UInt64(byte)) &* 0x100_0000_01b3 }
    }

    static func markdown(_ source: String, uid: String) -> Rendered {
        let (front, body) = DocBrowse.splitFrontMatter(DocBrowse.lines(source))
        var b = TurnTextBuilder(uid: uid, hash: hash(source))
        b.paths = false
        var headings: [Heading] = []
        let look = TurnTextMaker.Look(font: TurnTextMaker.body, color: .label)
        if let front { TurnTextMaker.blocks([.code(language: "front matter", text: front)], into: &b, look: look) }
        for block in Markdown.blocks(body) {
            guard case .heading(let level, let inlines) = block else {
                TurnTextMaker.blocks([block], into: &b, look: look)
                continue
            }
            let size = Self.size(level)
            // The page caps a document's headings at the reading width, as it does its prose (`.md > h1` to `h6`).
            let para = TurnTextMaker.p(before: b.out.length == 0 ? 0 : size * 1.1, after: size * 0.45, measure: TurnTextMaker.measure)
            headings.append(Heading(level: level, words: Markdown.plain(inlines), offset: b.out.length))
            TurnTextMaker.inline(inlines, font: FontKey(size: size, bold: true), color: .label, para: para, into: &b)
            b.add("\n", StyleKey(font: TurnTextMaker.body, para: para))
        }
        return Rendered(text: b.out, headings: headings)
    }
}
