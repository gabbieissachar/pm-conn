// The option Enter would pick on an agent's screen: the row the cursor mark ("❯" or ">") is on, in a list of options. The answer strip says it under its keys, so that
// Enter is not pressed blind (README "Answering a blocked agent").
//
// Strict on purpose: a wrong line sends the person to press Enter on something else, so a screen this cannot read for sure answers nothing. Pure, so it is tested on strings.
import Foundation

public enum CursorChoice {
    /// The most characters the line and Enter's tooltip carry.
    static let longest = 200

    private static let marks: Set<Character> = ["❯", ">"]
    /// The sides, corners and joints of a box.
    private static let box: Set<Character> = ["│", "┃", "║", "╭", "╮", "╰", "╯", "┌", "┐", "└", "┘", "├", "┤"]
    /// The box around a dialog and the space inside it: not words, at either end of a row.
    private static let frame: Set<Character> = box.union([" ", "\t", "\u{a0}"])
    /// What a horizontal line across the screen is drawn with.
    private static let lines: Set<Character> = ["─", "━", "═", "╌", "╍", "┄", "┅", "┈", "┉", "▔", "▁"]

    private struct Row {
        /// The words, without the box and the cursor mark, and without a box drawn to their right.
        let words: String
        /// The column the words start at, so that the marked row and the others of its list line up.
        let column: Int
        /// The column of the last box character before the words.
        let side: Int?
        let marked: Bool
        /// A horizontal line, or the top or bottom of a box, with or without words set into it.
        let rule: Bool
        var blank: Bool { words.isEmpty && !rule && !marked }

        init(_ line: String) {
            var s = Substring(line)
            var column = 0, side: Int?, marked = false
            func skipFrame() {
                while let f = s.first, CursorChoice.frame.contains(f) {
                    if !marked, CursorChoice.box.contains(f) { side = column }
                    s.removeFirst(); column += 1
                }
            }
            skipFrame()
            if let m = s.first, CursorChoice.marks.contains(m), s.dropFirst().first.map({ $0.isWhitespace || CursorChoice.frame.contains($0) }) ?? true {
                marked = true
                s.removeFirst(); column += 1
                skipFrame()
            }
            while let l = s.last, CursorChoice.frame.contains(l) { s.removeLast() }
            // Three line characters start a line that carries a label (Claude names the session in its input box's top line).
            let drawn = s.contains(where: CursorChoice.lines.contains) && s.allSatisfy { CursorChoice.lines.contains($0) || CursorChoice.frame.contains($0) }
            let labelled = s.count > 3 && s.prefix(3).allSatisfy(CursorChoice.lines.contains)
            let rule = !marked && (drawn || labelled)
            let beside = zip(s.indices, s.indices.dropFirst()).first { s[$0].isWhitespace && CursorChoice.box.contains(s[$1]) }
            if let gap = beside?.0 {
                s = s[..<gap]
                while s.last?.isWhitespace == true { s.removeLast() }
            }
            self.words = rule ? "" : String(s)
            self.column = column
            self.side = side
            self.marked = marked
            self.rule = rule
        }
    }

    /// A row under a list that tells the person which keys to press.
    private static func isHint(_ words: String) -> Bool {
        ClaudePermissionPrompt.isHint(words) || words.range(of: "\\b(arrow keys|to (exit|submit|toggle))\\b", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The words of the row the cursor is on, or nil when the screen shows no list with a cursor in it.
    public static func words(in screen: String) -> String? {
        let rows = screen.split(separator: "\n", omittingEmptySubsequences: false).map { Row(String($0)) }
        /// Whether the mark at `i` stands in a box drawn beside a list that has its own mark, higher up in the same run of rows.
        func boxed(_ i: Int) -> Bool {
            guard let side = rows[i].side else { return false }
            return rows[..<i].reversed().prefix { !$0.blank || $0.side != nil }.contains { $0.marked && $0.column < side }
        }
        // Only the lowest mark of a list counts: one higher up is an old message or an answered list.
        guard let at = rows.indices.last(where: { rows[$0].marked && !boxed($0) }), !rows[at].words.isEmpty else { return nil }
        let column = rows[at].column
        var others = 0

        /// Whether `row` holds only a box drawn beside the options, such as the preview of the marked one.
        func aside(_ row: Row) -> Bool { (row.side ?? 0) > column }
        /// Whether `row` still belongs to the list: an option of it, the wrapped rest or the description of one, or a line across it.
        func belongs(_ row: Row) -> Bool { !row.blank && (row.rule || row.column >= column) }
        /// Counts an option of the list; false when a second row is marked, so the list has no single cursor.
        func count(_ row: Row) -> Bool {
            guard !row.rule, row.column == column else { return true }
            if row.marked { return false }
            if !isHint(row.words) { others += 1 }
            return true
        }

        var top = at
        while top > 0, belongs(rows[top - 1]) {
            top -= 1
            guard count(rows[top]) else { return nil }
        }
        var end = at + 1
        while end < rows.count, belongs(rows[end]) {
            guard count(rows[end]) else { return nil }
            end += 1
        }
        guard others > 0 else { return nil }
        // Claude's input box: a line, the typed words, a line. Enter there sends a message; it picks nothing.
        if at > 0, rows[at - 1].rule, !aside(rows[at - 1]), rows[(at + 1)..<end].contains(where: { $0.rule && !aside($0) }) { return nil }
        // Under the list: blank rows, lines, and the rows that name the keys (with the rows such a hint wraps onto). Anything else means the list is not what waits now.
        var hinted = false
        for row in rows[end...] {
            if row.blank || row.rule || aside(row) { hinted = false; continue }
            if !hinted && !isHint(row.words) { return nil }
            hinted = true
        }

        // The rows indented under the marked one are the wrapped rest of its words, or its description: either way they are read with it, so an option is never cut without a sign.
        var under: [String] = []
        var i = at + 1
        while i < end, aside(rows[i]) || (!rows[i].rule && rows[i].column > column) {
            if !aside(rows[i]) { under.append(rows[i].words) }
            i += 1
        }
        var words = rows[at].words
        if !under.isEmpty {
            // A permission prompt's answers have nothing under them but their own wrapped rest; elsewhere a dot sets the rows apart.
            words += (ClaudePermissionPrompt.isShowing(in: screen) ? " " : " · ") + under.joined(separator: " ")
        } else if i < end, !rows[i].marked, rows[i].column == column, words.first?.isUppercase == true, rows[i].words.first?.isLowercase == true {
            // An unnumbered option wraps to the column its words start at, where the next option would be. A sentence that goes on in small letters says so with an ellipsis,
            // and takes none of that row's words: it may be another option.
            words += " …"
        }
        let line = words.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return line.count > longest ? String(line.prefix(longest - 1)) + "…" : line
    }
}
