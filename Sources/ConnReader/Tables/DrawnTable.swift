// The backup table (decision NR8): the same cells drawn with CoreText in a sideways scroll view, no SwiftUI. The second scout measured
// a step that brings a table into view at 8 ms against the Grid's 31 ms on the Mac. It draws find highlights itself and its cells are
// not selectable on their own (a selection takes the table whole, as everywhere). Chosen by the preference `conn.reader.tables = drawn`.
import Foundation
import Combine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class DrawnTableCanvas: PView {
    var attachment: TableAttachment? { didSet { watch(); refresh() } }
    private var watching: AnyCancellable?
    var onScrollTo: ((CGRect) -> Void)?

    #if os(macOS)
    override var isFlipped: Bool { true }
    func refresh() { needsDisplay = true }
    #else
    override init(frame: CGRect) { super.init(frame: frame); backgroundColor = .clear; contentMode = .redraw }
    required init?(coder: NSCoder) { fatalError("not coded") }
    func refresh() { setNeedsDisplay() }
    #endif

    private func watch() {
        guard let a = attachment else { watching = nil; return }
        watching = a.find.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, let a = self.attachment else { return }
                self.refresh()
                if let h = a.find.current { self.onScrollTo?(self.cellRect(h.row, h.col)) }
            }
        }
    }

    func cellRect(_ r: Int, _ c: Int) -> CGRect {
        guard let t = attachment?.table else { return .zero }
        let L = t.layout
        var x: CGFloat = 0
        for k in 0..<c { x += L.widths[k] + 2 * TableModel.padX }
        var y: CGFloat = 0
        for k in 0..<r { y += L.heights[k] }
        return CGRect(x: x, y: y, width: L.widths[c] + 2 * TableModel.padX, height: L.heights[r])
    }

    override func draw(_ dirty: CGRect) {
        guard let a = attachment else { return }
        let t = a.table
        let body = PFont.systemFont(ofSize: TableModel.fontSize)
        let bold = PFont.systemFont(ofSize: TableModel.fontSize, weight: .semibold)
        let line = PageTokens.color("line")
        let label = PageTokens.color(a.quoted ? "muted" : "ink")
        for r in 0..<t.rows.count {
            for c in 0..<t.columns {
                let rect = cellRect(r, c)
                guard rect.intersects(dirty) else { continue }
                if r == 0 { PageTokens.color("wash").setFill(); PBezier(rect: rect).fill() }
                for h in a.find.hits where h.row == r && h.col == c {
                    (h == a.find.current ? PColor.systemYellow : PColor.systemYellow.withAlphaComponent(0.35)).setFill()
                    PBezier(rect: rect.insetBy(dx: 1, dy: 1)).fill()
                }
                // A hairline above each row, none between columns.
                if r > 0 { line.setFill(); PBezier(rect: CGRect(x: rect.minX, y: rect.minY, width: rect.width, height: 1)).fill() }
                let para = NSMutableParagraphStyle()
                para.alignment = [NSTextAlignment.left, .center, .right][Int(t.alignment(c))]
                para.lineSpacing = TableModel.lineSpacing
                let s = NSAttributedString(string: t.cellText(r, c), attributes: [.font: r == 0 ? bold : body, .foregroundColor: label, .paragraphStyle: para])
                s.draw(with: rect.insetBy(dx: TableModel.padX, dy: TableModel.padY), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
            }
        }
        // The card's border around the whole table.
        let card = bounds.insetBy(dx: 0.5, dy: 0.5)
        #if os(macOS)
        let outline = PBezier(roundedRect: card, xRadius: ContentLook.tableRadius, yRadius: ContentLook.tableRadius)
        #else
        let outline = PBezier(roundedRect: card, cornerRadius: ContentLook.tableRadius)
        #endif
        line.setStroke()
        outline.lineWidth = 1
        outline.stroke()
        // At the foot of a folded text the table fades, as the text does.
        if a.fade > 0 {
            #if os(macOS)
            let context = NSGraphicsContext.current?.cgContext
            #else
            let context = UIGraphicsGetCurrentContext()
            #endif
            if let context, let gradient = CGGradient(colorSpace: CGColorSpaceCreateDeviceGray(), colorComponents: [0, 0, 0, 1 - a.fadeEnd], locations: [0, 1], count: 2) {
                context.setBlendMode(.destinationOut)
                context.drawLinearGradient(gradient, start: CGPoint(x: 0, y: bounds.maxY - a.fade), end: CGPoint(x: 0, y: bounds.maxY), options: [])
            }
        }
    }
}

#if os(macOS)
typealias PBezier = NSBezierPath

@MainActor final class DrawnHost: TableHosting {
    let scroll = NSScrollView()
    let canvas = DrawnTableCanvas()
    var view: PView { scroll }
    init(_ a: TableAttachment) {
        scroll.hasHorizontalScroller = true
        scroll.hasVerticalScroller = false
        scroll.drawsBackground = false
        scroll.documentView = canvas
        canvas.onScrollTo = { [weak self] r in self?.canvas.scrollToVisible(r) }
        show(a)
    }
    func show(_ a: TableAttachment) {
        let s = a.table.layout.size
        canvas.frame = CGRect(x: 0, y: 0, width: s.width, height: s.height - TableModel.scrollBarRoom)
        canvas.attachment = a
    }
}
#else
typealias PBezier = UIBezierPath

@MainActor final class DrawnHost: TableHosting {
    let scroll = UIScrollView()
    let canvas = DrawnTableCanvas(frame: .zero)
    var view: PView { scroll }
    init(_ a: TableAttachment) {
        scroll.showsHorizontalScrollIndicator = true
        scroll.alwaysBounceVertical = false
        scroll.addSubview(canvas)
        canvas.onScrollTo = { [weak self] r in self?.scroll.scrollRectToVisible(r, animated: false) }
        show(a)
    }
    func show(_ a: TableAttachment) {
        let s = a.table.layout.size
        canvas.frame = CGRect(x: 0, y: 0, width: s.width, height: s.height - TableModel.scrollBarRoom)
        scroll.contentSize = canvas.frame.size
        scroll.contentOffset = .zero
        canvas.attachment = a
    }
}
#endif
