// The file chips of a turn (slice D5, ROADMAP N139): one line under the message or the reply that names files, "Files" and then a link for each file the
// app opens, as the page's `docChips` draws them. `TurnTextMaker.make` calls `fileChips` after the message and after the reply; the choice of chips
// is `DocFiles.chips`. A chip is the reader's own link, `ReaderAction.turn("doc", <the file's id>)`: the model shows the file in the Documents view
// (slice Q10).
// Foundation only: macOS and iOS.
import Foundation

extension ReaderAction {
    /// The name of the turn action a file chip makes.
    static let documentAction = "doc"

    /// A link that needs a door the iPhone has none of (the Editor): a file path (slice B). The phone draws it as plain text. A file chip is a link
    /// there too: it opens the Documents view.
    var needsEditor: Bool {
        if case .file = self { return true }
        return false
    }
}

extension TurnTextMaker {
    /// A chip is a tinted wash around the file's mark and name: the page's blue chip (`.doc-chip`) in the accent colour of a link, on the iPhone too, since it
    /// opens the Documents view there (slice Q10).
    private static var chipColor: ColorKey { .accent }

    /// Whether the files a turn names draw any chip, so the text above can sit close to them.
    static func hasFileChips(_ docs: [DocumentRef]) -> Bool { !DocFiles.chips(docs).isEmpty }

    /// "Files" and a tab, then the chips in the builder's order (at most `DocFiles.maxChips`, then "and N more"). Nothing for a turn with no file the app opens.
    static func fileChips(_ docs: [DocumentRef], indent: Float, into b: inout TurnTextBuilder) {
        let chips = DocFiles.chips(docs)
        guard !chips.isEmpty else { return }
        // A second line of chips hangs under the first, after the label: the head indent and the tab stop are the same place.
        let para = p(indent: indent, head: indent + 40, before: 2, after: 8, tab: indent + 40)
        let quiet = StyleKey(font: small, color: .secondary, para: para)
        b.add("Files\t", StyleKey(font: FontKey(size: PageTokens.Size.who, bold: true), color: .secondary, para: para))
        for (i, d) in chips.shown.enumerated() {
            if i > 0 { b.add("  ", quiet) }
            let mark = DocFiles.mark(DocFiles.kind(of: d) ?? .text)
            b.add("\u{00A0}" + mark + "\u{00A0}" + DocFiles.displayName(d, max: 48) + "\u{00A0}",
                  StyleKey(font: FontKey(size: PageTokens.Size.docChip), color: chipColor, para: para, tag: .doc), link: ReaderAction.turn(ReaderAction.documentAction, d.id).link)
        }
        if chips.more > 0 { b.add("  and \(chips.more) more", quiet) }
        b.add("\n", quiet)
    }
}
