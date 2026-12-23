// The search's marks in the text (slice Q5 part B). The page marks every occurrence of the words inside the parts that matched (a yellow tint, a stronger one in the part being read)
// and the step rows that hold the words; the native text view does it with rendering attributes over the ranges of those parts. Where a part sits in a turn's text comes from the
// text maker (`TurnTextMaker.makeParts`); the words in a table's cells are found in the Mirror's table words and shown by the table's own cell marks (F1's machinery), and a closed
// fold opens only for the match being read (`ReaderModel+Search.swift`). F1's machinery is reused: nothing here maps a second way between the text and its words.
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What the search marks in the text now.
struct SearchMarks {
    /// The words, folded.
    var terms: [String]
    /// The turns that have a matching part, by turn id, and which parts.
    var parts: [String: Set<FindPart>]
    /// The part being read.
    var current: (uid: String, part: FindPart)?
    /// Where each part sits in its turn's text.
    var spans: [String: [PartSpan]]
    /// The step rows to mark, by turn id and the step's number in its turn.
    var steps: [String: Set<Int>]
    /// Each turn's place in the text, by id.
    var index: [String: Int]
}

struct SearchMarkReport: Equatable {
    /// The storage offset where the current part's first mark is, and where the current part starts.
    var firstMark: Int?
    var currentStart: Int?
    /// How many ranges were drawn, and in how many tables.
    var drawn = 0
    var inTables = 0
    /// How many step rows were tinted.
    var rows = 0
}

extension ReaderController {
    /// The words as a pattern over folded text: a space in a phrase may be any run of spaces or a line break (the page's `spans` does the same over its text nodes).
    private static func pattern(_ term: String) -> NSRegularExpression? {
        let escaped = term.split(separator: " ", omittingEmptySubsequences: false).map { NSRegularExpression.escapedPattern(for: String($0)) }.joined(separator: "\\s+")
        return try? NSRegularExpression(pattern: escaped)
    }

    /// Takes every search mark off the text.
    func clearSearchMarks() {
        clearHighlights()
        if let tlm = textView?.textLayoutManager { tlm.removeRenderingAttribute(.foregroundColor, for: tlm.documentRange) }
    }

    /// Draws the marks: the current part's first, so the cap never cuts the match being read; then every other matching part, up to the page's cap.
    @discardableResult
    func drawSearchMarks(_ m: SearchMarks) -> SearchMarkReport {
        clearSearchMarks()
        var report = SearchMarkReport()
        guard let tlm = textView?.textLayoutManager, !m.terms.isEmpty else { return report }
        let patterns = m.terms.compactMap { Self.pattern($0) }
        let ns = storage.string as NSString
        let hit = SearchLook.hit.platform, hitText = SearchLook.hitText.platform, now = SearchLook.current.platform
        func paint(_ r: NSRange, current: Bool) {
            guard let tr = textRange(r) else { return }
            tlm.addRenderingAttribute(.backgroundColor, value: current ? now : hit, for: tr)
            tlm.addRenderingAttribute(.foregroundColor, value: hitText, for: tr)
        }
        func mark(uid: String, parts: Set<FindPart>, current: (FindPart)?) {
            guard let index = m.index[uid], let spans = m.spans[uid] else { return }
            let turn = range(ofTurns: index, through: index)
            for span in spans where parts.contains(span.part) && report.drawn < SearchLook.maxRanges {
                let a = turn.location + span.start, b = min(turn.location + span.end, NSMaxRange(turn))
                guard a < b else { continue }
                let isCurrent = current == span.part
                if isCurrent && report.currentStart == nil { report.currentStart = a }
                let sub = ns.substring(with: NSRange(location: a, length: b - a))
                // Folding keeps one character for one character, so a place in the folded copy is a place in the text.
                let folded = FindRules.fold(sub) as NSString
                var found: [NSRange] = []
                for p in patterns { for r in p.matches(in: folded as String, range: NSRange(location: 0, length: folded.length)) { found.append(NSRange(location: a + r.range.location, length: r.range.length)) } }
                for r in found.sorted(by: { $0.location < $1.location }) where report.drawn < SearchLook.maxRanges {
                    paint(r, current: isCurrent)
                    report.drawn += 1
                    if isCurrent && report.firstMark == nil { report.firstMark = r.location }
                }
                // The words in a table's cells: the table's own cell marks.
                var k = mirror.firstTable(atOrAfter: a)
                while k < mirror.count, mirror.offsets[k] < b, report.drawn < SearchLook.maxRanges {
                    let words = FindRules.fold(mirror.tables[k].mirror.text) as NSString
                    let base = mirror.tableStart(k)
                    for p in patterns {
                        for r in p.matches(in: words as String, range: NSRange(location: 0, length: words.length)) {
                            highlight(NSRange(location: base + r.range.location, length: r.range.length), current: isCurrent)
                            report.drawn += 1; report.inTables += 1
                            if isCurrent && report.firstMark == nil { report.firstMark = mirror.offsets[k] }
                        }
                    }
                    k += 1
                }
            }
        }
        if let c = m.current, let parts = m.parts[c.uid] { mark(uid: c.uid, parts: parts, current: c.part) }
        // In the order of the text, so that the cap cuts the far end and not a part chosen by chance.
        for uid in m.parts.keys.sorted(by: { (m.index[$0] ?? .max) < (m.index[$1] ?? .max) }) where uid != m.current?.uid {
            guard report.drawn < SearchLook.maxRanges, let parts = m.parts[uid] else { break }
            mark(uid: uid, parts: parts, current: nil)
        }
        // The step rows that hold the words.
        let rowTint = SearchLook.hit.platform.withAlphaComponent(0.4)
        for (uid, rows) in m.steps {
            guard let index = m.index[uid], !rows.isEmpty else { continue }
            let turn = range(ofTurns: index, through: index)
            storage.enumerateAttribute(.link, in: turn, options: []) { v, run, _ in
                guard let url = v as? URL, let action = ReaderAction(url), case .step(let n) = action, rows.contains(n), let tr = self.textRange(run) else { return }
                tlm.addRenderingAttribute(.backgroundColor, value: rowTint, for: tr)
                report.rows += 1
            }
        }
        return report
    }

    /// Brings the match being read to the top of the window, or its first words when the part is long (`scrollToHit`): the part's start when the first mark is within 60 points
    /// of it, else the first mark's line 60 points down.
    func scrollToSearchMark(partStart: Int, firstMark: Int?) {
        if let f = firstMark, y(ofOffset: f) - y(ofOffset: partStart) > 60 { jump(to: f, dy: -60) } else { jump(to: partStart, dy: -8) }
    }
}
