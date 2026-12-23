// How a table is shown (decisions NR3=a, NR8). The table is one attachment character; what draws it is lent from a small pool to the
// tables in the window and given back when they leave, because TextKit keeps every attachment view it ever made: one SwiftUI view
// per table crashed the second scout's sweep after about 756 tables (SwiftUI's graph out of room at 4.9 GB), and the pool held memory
// flat with 2 hosts on the Mac and 4 on the iPhone simulator.
//
// The attachment offers TextKit no view: the reader's controller places hosts over the attachments in the viewport after each layout
// and scroll (ReaderController.placeTables). `UITextView` loads an attachment's view and never shows it (second scout, trap 2), and
// the Mac's text view, after a jump, asked for most tables' views and never loaded them.
//
// Two kinds of host: the SwiftUI `Grid` in a sideways scroll view (the default), and the CoreText table (DrawnTable.swift), the
// backup the preference `conn.reader.tables = drawn` picks if real devices hitch on SwiftUI.
import SwiftUI
#if os(macOS)
import AppKit
typealias PView = NSView
#else
import UIKit
typealias PView = UIView
#endif

public enum TableStyle: String, Sendable {
    case grid
    case drawn

    /// The preference's value, as a defaults string: "drawn" is the CoreText table, anything else the grid.
    public static func from(_ s: String?) -> TableStyle { s?.lowercased() == "drawn" ? .drawn : .grid }
    public static let defaultsKey = "conn.reader.tables"
}

/// What a table shows of a find: every match in it, and the current one.
final class TableFindState: ObservableObject {
    struct Hit: Hashable { let row: Int; let col: Int; let start: Int; let length: Int }
    @Published var hits: [Hit] = []
    @Published var current: Hit? = nil
    /// Bumped to ask the table to scroll its current hit into view.
    @Published var scrollTick = 0
}

// MARK: - The SwiftUI table

extension Color {
    init(look: PColor) {
        #if os(macOS)
        self.init(nsColor: look)
        #else
        self.init(uiColor: look)
        #endif
    }
}

/// Which edges of a table wider than its box have more behind them (`tableCue` on the page). `content` is the table's frame in the
/// coordinates of the box it scrolls in, `width` the box's width.
enum TableCue {
    static func edges(content: CGRect, width: CGFloat) -> (left: Bool, right: Bool) {
        let room = content.width - width
        let offset = -content.minX
        return (room > 1 && offset > 1, room > 1 && offset < room - 1)
    }
}

private struct TableScrollKey: PreferenceKey {
    static let space = "conn.reader.table"
    static var defaultValue: CGRect { .zero }
    static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

/// The shadow on an edge with more behind it, and a round arrow on it (`.table-cue .cue`).
private struct TableEdgeCue: View {
    let left: Bool

    var body: some View {
        LinearGradient(colors: [Color(look: ContentLook.cue), .clear], startPoint: left ? .leading : .trailing, endPoint: left ? .trailing : .leading)
            .frame(width: 30)
            .overlay(alignment: left ? .topLeading : .topTrailing) {
                Text(left ? "\u{2039}" : "\u{203A}")
                    .font(.system(size: 17))
                    .foregroundStyle(Color.secondary)
                    .padding(.bottom, 2)
                    .frame(width: 22, height: 22)
                    .background(Circle().fill(PageTokens.swiftUI("paper")))
                    .overlay(Circle().stroke(PageTokens.swiftUI("line"), lineWidth: 1))
                    .padding(.top, 6)
                    .padding(.horizontal, 3)
            }
    }
}

struct TableGrid: View {
    let table: TableModel
    /// Inside a quote: the words are muted.
    let quoted: Bool
    var fade: CGFloat = 0
    var fadeEnd: CGFloat = 0
    @ObservedObject var find: TableFindState

    func cell(_ r: Int, _ c: Int) -> AttributedString {
        var out = AttributedString()
        for i in table.cell(r, c) {
            var piece = AttributedString(i.text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\t", with: " "))
            if i.code { piece.font = .system(size: TableModel.fontSize - 0.5, design: .monospaced) }
            else if i.bold { piece.font = .system(size: TableModel.fontSize, weight: .bold) }
            else if r == 0 { piece.font = .system(size: TableModel.fontSize, weight: .semibold) }
            if let link = i.link { piece.link = link }
            out += piece
        }
        let hits = find.hits.filter { $0.row == r && $0.col == c }
        if !hits.isEmpty {
            let chars = String(out.characters)
            for h in hits {
                let u = chars.utf16
                guard h.start + h.length <= u.count,
                      let a = u.index(u.startIndex, offsetBy: h.start, limitedBy: u.endIndex),
                      let b = u.index(a, offsetBy: h.length, limitedBy: u.endIndex),
                      let lo = AttributedString.Index(a, within: out), let hi = AttributedString.Index(b, within: out) else { continue }
                out[lo..<hi].backgroundColor = (h == find.current) ? Color.yellow : Color.yellow.opacity(0.35)
                if h == find.current { out[lo..<hi].foregroundColor = .black }
            }
        }
        return out
    }

    @ViewBuilder func cellView(_ r: Int, _ c: Int, layout: TableModel.Layout) -> some View {
        Text(cell(r, c))
            .font(.system(size: TableModel.fontSize, weight: r == 0 ? .semibold : .regular))
            .lineSpacing(TableModel.lineSpacing)
            // Each cell is its own text: a selection that starts in a cell stays in it (decision NR10).
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: layout.widths[c], height: layout.heights[r] - 2 * TableModel.padY, alignment: [Alignment.topLeading, .top, .topTrailing][Int(table.alignment(c))])
            .multilineTextAlignment([TextAlignment.leading, .center, .trailing][Int(table.alignment(c))])
            .padding(.horizontal, TableModel.padX)
            .padding(.vertical, TableModel.padY)
            .background(r == 0 ? PageTokens.swiftUI("wash") : Color.clear)
            // A hairline above each row, none between columns.
            .overlay(alignment: .top) { if r > 0 { Rectangle().fill(PageTokens.swiftUI("line")).frame(height: 1) } }
            .id(r == 0 ? c : -1 - r * 1000 - c)
    }

    var body: some View {
        GeometryReader { box in
            let layout = table.stretched(to: box.size.width)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: true) {
                    Grid(alignment: .topLeading, horizontalSpacing: 0, verticalSpacing: 0) {
                        ForEach(0..<table.rows.count, id: \.self) { r in
                            GridRow { ForEach(0..<table.columns, id: \.self) { c in cellView(r, c, layout: layout) } }
                        }
                    }
                    .foregroundStyle(PageTokens.swiftUI(quoted ? "muted" : "ink"))
                    .background(GeometryReader { grid in Color.clear.preference(key: TableScrollKey.self, value: grid.frame(in: .named(TableScrollKey.space))) })
                    .padding(.bottom, TableModel.scrollBarRoom)
                }
                .coordinateSpace(.named(TableScrollKey.space))
                .onChange(of: find.scrollTick) {
                    if let h = find.current { proxy.scrollTo(h.col, anchor: .center) }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: ContentLook.tableRadius))
            // The card's border around the rows (the room for the scroll bar is under it), and the cues on its edges.
            .overlayPreferenceValue(TableScrollKey.self, alignment: .top) { content in
                let more = TableCue.edges(content: content, width: box.size.width)
                ZStack {
                    RoundedRectangle(cornerRadius: ContentLook.tableRadius).strokeBorder(PageTokens.swiftUI("line"), lineWidth: 1)
                    HStack(spacing: 0) {
                        if more.left { TableEdgeCue(left: true) }
                        Spacer(minLength: 0)
                        if more.right { TableEdgeCue(left: false) }
                    }
                }
                .frame(height: max(0, layout.size.height - TableModel.scrollBarRoom))
                .allowsHitTesting(false)
            }
        }
        .mask {
            VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .black.opacity(fadeEnd)], startPoint: .top, endPoint: .bottom).frame(height: fade)
                Color.clear.frame(height: fade > 0 ? TableModel.scrollBarRoom : 0)
            }
        }
    }
}

// MARK: - Hosts and the pool

/// A view that draws one table at a time; the pool hands it from table to table.
@MainActor protocol TableHosting: AnyObject {
    var view: PView { get }
    func show(_ a: TableAttachment)
}

@MainActor final class GridHost: TableHosting {
    #if os(macOS)
    let hosting: NSHostingView<TableGrid>
    var view: PView { hosting }
    init(_ a: TableAttachment) { hosting = NSHostingView(rootView: TableGrid(table: a.table, quoted: a.quoted, fade: a.fade, fadeEnd: a.fadeEnd, find: a.find)) }
    func show(_ a: TableAttachment) { hosting.rootView = TableGrid(table: a.table, quoted: a.quoted, fade: a.fade, fadeEnd: a.fadeEnd, find: a.find) }
    #else
    let controller: UIHostingController<TableGrid>
    var view: PView { controller.view }
    init(_ a: TableAttachment) {
        controller = UIHostingController(rootView: TableGrid(table: a.table, quoted: a.quoted, fade: a.fade, fadeEnd: a.fadeEnd, find: a.find))
        controller.view.backgroundColor = .clear
    }
    func show(_ a: TableAttachment) { controller.rootView = TableGrid(table: a.table, quoted: a.quoted, fade: a.fade, fadeEnd: a.fadeEnd, find: a.find) }
    #endif
}

@MainActor public enum TablePool {
    /// Which host draws tables in this process (the preference, read once by the app at launch, before any text is put together; so
    /// `TurnText.clipped` may read it off the main thread).
    public nonisolated(unsafe) static var style: TableStyle = .grid
    /// Hosts kept for reuse; more than this many in a window at once are made and then let go.
    static let keep = 6
    static var free: [TableStyle: [TableHosting]] = [:]
    /// Hosts ever made, and lent right now: a check reads them to see that the pool, not TextKit, holds the tables.
    public private(set) static var made = 0
    public private(set) static var lent = 0

    static func take(for a: TableAttachment) -> TableHosting {
        lent += 1
        if let h = free[style]?.popLast() { h.show(a); return h }
        made += 1
        switch style {
        case .grid: return GridHost(a)
        case .drawn: return DrawnHost(a)
        }
    }

    static func give(_ h: TableHosting) {
        lent -= 1
        h.view.removeFromSuperview()
        let kind: TableStyle = h is DrawnHost ? .drawn : .grid
        if (free[kind]?.count ?? 0) < keep { free[kind, default: []].append(h) }
    }
}

// MARK: - The attachment

final class TableAttachment: NSTextAttachment {
    let table: TableModel
    let find = TableFindState()
    /// The host drawing this table while it is shown (from the pool).
    weak var host: AnyObject?
    let quoted: Bool
    /// How much of the table's foot fades, at the foot of a folded text.
    let fade: CGFloat, fadeEnd: CGFloat

    init(table: TableModel, quoted: Bool = false, fade: CGFloat = 0, fadeEnd: CGFloat = 0) {
        self.table = table
        self.quoted = quoted
        self.fade = fade
        self.fadeEnd = fadeEnd
        super.init(data: nil, ofType: nil)
        image = Self.clear
        // The reader's controller places the table's host itself (ReaderController.placeTables), on both platforms.
        allowsTextAttachmentView = false
    }
    required init?(coder: NSCoder) { fatalError("not coded") }

    /// The page's tables fill their box: a narrow one is stretched (`TableModel.stretched(to:)`), a wider one scrolls inside it. The CoreText
    /// table does not stretch, so its room is that of its own layout. `lineWidth` is the room its paragraph has (`ContentLook.room`).
    func size(lineWidth: CGFloat) -> CGSize {
        let width = max(60, lineWidth - 4)
        // Sizes are asked on the main thread only (`TableModel.layout`).
        let stretches = MainActor.assumeIsolated { TablePool.style == .grid }
        return CGSize(width: width, height: table.stretched(to: stretches ? width : 0).size.height)
    }

    override func attachmentBounds(for attributes: [NSAttributedString.Key: Any], location: NSTextLocation, textContainer: NSTextContainer?, proposedLineFragment: CGRect, position: CGPoint) -> CGRect {
        // The same room the controller places the host by, so the room and the host are one height.
        let paragraph = attributes[.paragraphStyle] as? NSParagraphStyle
        return CGRect(origin: .zero, size: size(lineWidth: textContainer.map { ContentLook.room($0.size.width, padding: $0.lineFragmentPadding, paragraph: paragraph) } ?? proposedLineFragment.width))
    }

    /// Nothing is drawn under the table: without an image TextKit draws a file icon for an attachment. Set as the property: overriding
    /// the image methods instead makes the Mac's TextKit 2 draw the image and never ask for the table's view.
    #if os(macOS)
    static let clear = NSImage(size: NSSize(width: 1, height: 1))
    #else
    static let clear = UIGraphicsImageRenderer(size: CGSize(width: 1, height: 1)).image { _ in }
    #endif
}
