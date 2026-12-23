// The small drawing pieces the answer sheet's view is made of (slice D4): the page's two accent colours (now `PageTokens`'), a layout that wraps the choices of a
// card like words, inline markdown as styled text, and the reader's own markdown blocks (`Markdown.blocks`) as SwiftUI, for the sheet's lead-in text and its
// "Original reply" panel. Nothing here is the model's: it draws what it is given. Compiles for macOS and iOS.
import SwiftUI

enum SheetColors {
    /// The key's amber (`--ask`, `--ask-wash`) and the answered green (`--ok`, `--ok-wash`) of the page: its tokens (`PageTokens`).
    static let ask = PageTokens.swiftUI("ask")
    static let askWash = PageTokens.swiftUI("ask-wash")
    static let ok = PageTokens.swiftUI("ok")
    static let okWash = PageTokens.swiftUI("ok-wash")
    /// A failure: the page's red (`--open`).
    static let open = PageTokens.swiftUI("open")

    static var card: Color {
        #if os(macOS)
        Color(nsColor: .controlBackgroundColor)
        #else
        Color(uiColor: .secondarySystemBackground)
        #endif
    }
    static var page: Color {
        #if os(macOS)
        Color(nsColor: .windowBackgroundColor)
        #else
        Color(uiColor: .systemBackground)
        #endif
    }
    /// The wash behind the cards, so a card stands out from the page in the light appearance too.
    static let wash = Color.gray.opacity(0.08)
    static let line = Color.gray.opacity(0.3)
    static let code = Color.gray.opacity(0.14)
}

/// Lays its children out left to right and wraps to a new row when one does not fit: the choices of a card, the header's tabs, pills and icons.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    /// Children of different heights sit on their row's middle line, not its top.
    var centered = false

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let r = rows(in: proposal.width ?? .infinity, subviews: subviews)
        return CGSize(width: proposal.width ?? r.map(\.width).max() ?? 0, height: r.reduce(0) { $0 + $1.height } + CGFloat(max(0, r.count - 1)) * spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in rows(in: bounds.width, subviews: subviews) {
            var x = bounds.minX
            for i in row.items {
                let s = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: centered ? y + (row.height - s.height) / 2 : y), proposal: ProposedViewSize(width: min(s.width, bounds.width), height: s.height))
                x += min(s.width, bounds.width) + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func rows(in width: CGFloat, subviews: Subviews) -> [Row] {
        var out: [Row] = [Row()]
        for i in subviews.indices {
            let s = subviews[i].sizeThatFits(.unspecified), w = min(s.width, width)
            if !out[out.count - 1].items.isEmpty && out[out.count - 1].width + spacing + w > width { out.append(Row()) }
            var r = out[out.count - 1]
            r.width += (r.items.isEmpty ? 0 : spacing) + w
            r.height = max(r.height, s.height)
            r.items.append(i)
            out[out.count - 1] = r
        }
        return out.filter { !$0.items.isEmpty }
    }
}

enum SheetText {
    /// Inline markdown as styled text: bold, italic, code (monospaced on a wash), strike-through, and links to web addresses (the parser gives no other).
    static func attributed(_ inlines: [Inline], size: CGFloat = 14, color: Color? = nil) -> AttributedString {
        var out = AttributedString()
        for i in inlines {
            var piece = AttributedString(i.text)
            var font = Font.system(size: i.code ? size - 1 : size, design: i.code ? .monospaced : .default)
            if i.bold { font = font.weight(.semibold) }
            if i.italic { font = font.italic() }
            piece.font = font
            if i.code { piece.backgroundColor = SheetColors.code }
            if i.strike { piece.strikethroughStyle = .single }
            if let color { piece.foregroundColor = color }
            if let link = i.link { piece.link = link }
            out.append(piece)
        }
        return out
    }

    static func text(_ markdown: String, size: CGFloat = 14, color: Color? = nil) -> Text { Text(attributed(AskBox.inline(markdown), size: size, color: color)) }
}

/// The reader's markdown blocks as SwiftUI: paragraphs, headings, list items, code boxes, tables (which scroll sideways), quotes and rules. It is `Equatable`, and a
/// caller puts `.equatable()` on it, so the text is parsed when it changes and not each time the sheet's model publishes (a pick, a keystroke).
struct SheetMarkdownView: View, Equatable {
    let markdown: String
    var size: CGFloat = 14

    init(_ markdown: String, size: CGFloat = 14) { self.markdown = markdown; self.size = size }

    var body: some View {
        let blocks = Markdown.blocks(markdown)
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
                if case .quoted(let inner, _) = block {
                    draw(inner).foregroundStyle(.secondary).padding(.leading, 12)
                        .overlay(alignment: .leading) { Rectangle().fill(SheetColors.line).frame(width: 4) }
                } else {
                    draw(block)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func draw(_ block: Block) -> some View {
        switch block {
        case .paragraph(let i): Text(SheetText.attributed(i, size: size)).fixedSize(horizontal: false, vertical: true)
        case .heading(_, let i): Text(SheetText.attributed(i.map { var j = $0; j.bold = true; return j }, size: size + 1)).fixedSize(horizontal: false, vertical: true).padding(.top, 4)
        case .item(let depth, let marker, let i):
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(marker).font(.system(size: size)).foregroundStyle(.secondary).frame(minWidth: 16, alignment: .trailing)
                Text(SheetText.attributed(i, size: size)).fixedSize(horizontal: false, vertical: true)
            }
            .padding(.leading, CGFloat(max(0, depth - 1)) * 16)
        case .code(_, let text):
            Text(verbatim: text.hasSuffix("\n") ? String(text.dropLast()) : text)
                .font(.system(size: size - 2, design: .monospaced)).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
                .background(SheetColors.code, in: RoundedRectangle(cornerRadius: 8))
        case .table(let header, let rows, let align): table(header, rows, align)
        case .rule: Divider()
        case .quoted: EmptyView()
        }
    }

    private func table(_ header: [[Inline]], _ rows: [[[Inline]]], _ align: [UInt8]) -> some View {
        let columns = max(header.count, rows.map(\.count).max() ?? 0)
        func cell(_ cells: [[Inline]], _ c: Int, bold: Bool) -> some View {
            let inlines = (c < cells.count ? cells[c] : []).map { var j = $0; if bold { j.bold = true }; return j }
            let a: Alignment = c < align.count ? (align[c] == 1 ? .center : align[c] == 2 ? .trailing : .leading) : .leading
            return Text(SheetText.attributed(inlines, size: size - 1)).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 8).padding(.vertical, 4).frame(minWidth: 44, maxWidth: 280, alignment: a)
        }
        return ScrollView(.horizontal, showsIndicators: false) {
            Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                GridRow { ForEach(0..<columns, id: \.self) { cell(header, $0, bold: true) } }.background(SheetColors.code)
                ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                    Divider()
                    GridRow { ForEach(0..<columns, id: \.self) { cell(row, $0, bold: false) } }
                }
            }
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(SheetColors.line, lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
    }
}
