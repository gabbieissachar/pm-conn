// Markdown to blocks, with Apple's own parser (Foundation's cmark-based markdown, GitHub tables included). Read through
// NSAttributedString(markdown:): the same parser through AttributedString(markdown:) measured 24 times slower on agent replies
// (0.4 against 9.6 MB/s, the second native reader scout). Foundation only: macOS and iOS.
//
// Rules kept from the web reader (setup/transcript-reader/prototype/markdown.js): a single line break is a break (markdown-it's breaks: true);
// only an http(s) address links, anything else is plain words; an image is never fetched, it is drawn as its description
// (a link when its address is a web address). Every block of a quote says it is one, and a list's markers are a browser's.
import Foundation

struct Inline: Equatable {
    var text: String
    var bold = false
    var italic = false
    var code = false
    var strike = false
    var link: URL? = nil
    var image = false
    /// A picture's address when it is not a web one, for the hover.
    var address: String? = nil
}

indirect enum Block: Equatable {
    case paragraph([Inline])
    case heading(Int, [Inline])
    case item(depth: Int, marker: String, [Inline])
    case code(language: String, text: String)
    /// `align`: one per column, 0 left, 1 centre, 2 right.
    case table(header: [[Inline]], rows: [[[Inline]]], align: [UInt8])
    /// A block inside a quote; `goesOn` when the block after it is of the same quote.
    case quoted(Block, goesOn: Bool)
    case rule
}

enum Markdown {
    static let options = AttributedString.MarkdownParsingOptions(allowsExtendedAttributes: false, interpretedSyntax: .full, failurePolicy: .returnPartiallyParsedIfPossible)

    static func blocks(_ text: String) -> [Block] {
        guard !text.isEmpty, let parsed = try? NSAttributedString(markdown: text, options: options, baseURL: nil) else { return text.isEmpty ? [] : [.paragraph([Inline(text: text)])] }
        let ns = parsed.string as NSString
        var out: [Block] = []
        // The runs of one block, keyed by the identity of the innermost block component.
        var current: (id: Int, intent: PresentationIntent?, inlines: [Inline])? = nil
        // A table being collected: header cells, rows of cells, the row and cell being filled.
        var table: (id: Int, header: [[Inline]], rows: [[[Inline]]], rowId: Int, isHeader: Bool, cellId: Int, align: [UInt8], intent: PresentationIntent)? = nil

        // The quote component of the last quoted block, so the blocks of one quote know each other and its rule is not broken.
        var quoted = -1
        // The list items that have their marker: a second paragraph of one item gets none.
        var marked = Set<Int>()

        func put(_ block: Block, _ intent: PresentationIntent) {
            guard let quote = intent.components.last(where: { if case .blockQuote = $0.kind { return true }; return false }) else { out.append(block); return }
            if quote.identity == quoted, case .quoted(let before, _)? = out.last { out[out.count - 1] = .quoted(before, goesOn: true) }
            out.append(.quoted(block, goesOn: false))
            quoted = quote.identity
        }
        func flushTable() {
            if let t = table { put(.table(header: t.header, rows: t.rows, align: t.align), t.intent) }
            table = nil
        }
        func flush() {
            guard let c = current else { return }
            current = nil
            guard let intent = c.intent, let inner = intent.components.first else { out.append(.paragraph(c.inlines)); return }
            switch inner.kind {
            case .header(let level): put(.heading(level, c.inlines), intent)
            case .codeBlock(let lang): put(.code(language: lang ?? "", text: c.inlines.map(\.text).joined()), intent)
            case .thematicBreak: put(.rule, intent)
            default:
                let lists = intent.components.filter { if case .orderedList = $0.kind { return true }; if case .unorderedList = $0.kind { return true }; return false }
                if !lists.isEmpty, let item = intent.components.first(where: { if case .listItem = $0.kind { return true }; return false }) {
                    var marker = ["•", "◦", "▪"][min(lists.count - 1, 2)]
                    if case .orderedList = lists[0].kind, case .listItem(let ordinal) = item.kind { marker = "\(ordinal)." }
                    if !marked.insert(item.identity).inserted { marker = "" }
                    put(.item(depth: lists.count, marker: marker, c.inlines), intent)
                } else {
                    put(.paragraph(c.inlines), intent)
                }
            }
        }

        parsed.enumerateAttributes(in: NSRange(location: 0, length: parsed.length)) { attrs, range, _ in
            let intent = attrs[.presentationIntentAttributeName] as? PresentationIntent
            let inlineRaw = (attrs[.inlinePresentationIntent] as? NSNumber)?.uintValue ?? 0
            let inlineIntent = InlinePresentationIntent(rawValue: inlineRaw)
            var piece = Inline(text: ns.substring(with: range))
            if inlineIntent.contains(.softBreak) || inlineIntent.contains(.lineBreak) { piece.text = "\n" }
            piece.bold = inlineIntent.contains(.stronglyEmphasized)
            piece.italic = inlineIntent.contains(.emphasized)
            piece.code = inlineIntent.contains(.code)
            piece.strike = inlineIntent.contains(.strikethrough)
            if let image = attrs[.imageURL] as? URL {
                piece.image = true
                if image.scheme == "http" || image.scheme == "https" { piece.link = image } else if !image.absoluteString.isEmpty { piece.address = image.absoluteString }
                // An empty description comes out of the parser as the object replacement character.
                if piece.text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{FFFC}"))).isEmpty { piece.text = "image" }
            } else if let link = attrs[.link] as? URL, link.scheme == "http" || link.scheme == "https" {
                piece.link = link
            }
            // Table cells go to the table being collected.
            if let intent, let cell = intent.components.first, case .tableCell(let column) = cell.kind,
               let rowComp = intent.components.dropFirst().first, let tableComp = intent.components.first(where: { if case .table = $0.kind { return true }; return false }) {
                flush()
                if table?.id != tableComp.identity {
                    flushTable()
                    var align: [UInt8] = []
                    if case .table(let columns) = tableComp.kind {
                        align = columns.map { c -> UInt8 in switch c.alignment { case .center: return 1; case .right: return 2; default: return 0 } }
                    }
                    table = (tableComp.identity, [], [], -1, false, -1, align, intent)
                }
                let isHeader: Bool = { if case .tableHeaderRow = rowComp.kind { return true }; return false }()
                if table!.rowId != rowComp.identity {
                    table!.rowId = rowComp.identity; table!.isHeader = isHeader; table!.cellId = -1
                    if !isHeader { table!.rows.append([]) }
                }
                // An empty cell gives the parser no run at all: pad up to this cell's column, so the cells after it keep their places.
                func pad(_ row: inout [[Inline]]) { while row.count < column { row.append([]) } }
                if table!.cellId != cell.identity {
                    table!.cellId = cell.identity
                    if isHeader { pad(&table!.header); table!.header.append([piece]) } else { pad(&table!.rows[table!.rows.count - 1]); table!.rows[table!.rows.count - 1].append([piece]) }
                } else {
                    if isHeader { table!.header[table!.header.count - 1].append(piece) } else { table!.rows[table!.rows.count - 1][table!.rows[table!.rows.count - 1].count - 1].append(piece) }
                }
                return
            }
            flushTable()
            let id = intent?.components.first?.identity ?? -1
            if current?.id != id { flush(); current = (id, intent, []) }
            current!.inlines.append(piece)
        }
        flush()
        flushTable()
        return out
    }

    /// The words of a block run, as a search or a copy sees them.
    static func plain(_ inlines: [Inline]) -> String { inlines.map(\.text).joined() }
}
