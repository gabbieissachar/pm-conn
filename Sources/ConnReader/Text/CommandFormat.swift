// A shell command laid out for reading, the way the page's step sheet shows it with its Format button (`formatCommand` in
// `prototype/steps.js`, ported statement for statement): one statement per line, split at `;` and at a newline, and a command that goes on
// after `&&`, `||`, `|` or `|&` breaks after the operator and continues on a line indented by two spaces (the operator stays at the end of
// the line, so the layout is still a valid command). Only the layout changes: quoted strings, `$( )`, `( )`, `{ }`, `[[ ]]`, backticks,
// comments, escapes, redirections (`2>&1`, `>|`) and a heredoc's body are copied exactly as they were, and after a heredoc's start the rest
// of its line is left whole, because its body must follow that line. A command this cannot read with certainty (an unclosed quote or
// bracket, a `case ... in`, a heredoc inside a bracket, a stray `;;`) comes back unchanged. The Copy button always copies the original.
// Works on the command's UTF-8 bytes: everything it reads is ASCII, and other characters are copied as they are. Foundation only.
import Foundation

enum CommandFormat {
    private struct Bail: Error {}
    private enum Kind { case cmd, dq, paren, brace, bt, dbl }

    private static func isSpace(_ b: UInt8) -> Bool { b == 0x20 || (b >= 0x09 && b <= 0x0D) }

    static func format(_ text: String) -> String {
        let src = Array(text.utf8)
        let n = src.count
        var out: [String] = []
        var stack: [Kind] = [.cmd]
        var heredocs: [(word: String, dash: Bool)] = []
        var cur: [UInt8] = []
        var i = 0
        var wasChained = false, holdLine = false, blankBefore = false
        var contAt = -1

        func at(_ k: Int) -> UInt8? { k >= 0 && k < n ? src[k] : nil }
        func str(_ b: [UInt8]) -> String { String(decoding: b, as: UTF8.self) }
        func wordStart(_ k: Int) -> Bool {
            if k == 0 { return true }
            let p = src[k - 1]
            return isSpace(p) || p == UInt8(ascii: ";") || p == UInt8(ascii: "|") || p == UInt8(ascii: "&") || p == UInt8(ascii: "(")
        }
        func trimmed(_ b: [UInt8]) -> [UInt8] {
            var a = 0, e = b.count
            while a < e && isSpace(b[a]) { a += 1 }
            while e > a && isSpace(b[e - 1]) { e -= 1 }
            return Array(b[a..<e])
        }
        func take() -> String {
            var t = cur
            // The author's backslash and newline right before an operator are replaced by the layout.
            if contAt >= 0 && contAt + 2 <= t.count, t[contAt] == UInt8(ascii: "\\"), t[contAt + 1] == 0x0A, t[(contAt + 2)...].allSatisfy({ $0 == 0x20 || $0 == 0x09 }) { t = Array(t[..<contAt]) }
            cur = []; contAt = -1
            return str(trimmed(t))
        }
        func push(_ t: String, _ op: String) {
            if blankBefore && !out.isEmpty && !wasChained { out.append("") }
            blankBefore = false
            out.append((wasChained ? "  " : "") + t + (op.isEmpty ? "" : " " + op))
            wasChained = !op.isEmpty
        }
        func endStatement() {
            let t = take()
            if !t.isEmpty { push(t, "") } else { wasChained = false }
        }
        func op(_ o: String, _ width: Int) throws {
            let t = take()
            if t.isEmpty { throw Bail() }
            push(t, o)
            i += width
            while i < n {
                if isSpace(src[i]) { i += 1 }
                else if src[i] == UInt8(ascii: "\\") && at(i + 1) == 0x0A { i += 2 }
                else { break }
            }
        }
        func copy(_ a: Int, _ b: Int) { cur.append(contentsOf: src[a..<min(b, n)]) }
        func indexOf(_ byte: UInt8, from: Int) -> Int? { var k = from; while k < n { if src[k] == byte { return k }; k += 1 }; return nil }

        do {
            while i < n {
                let c = src[i], top = stack[stack.count - 1], base = stack.count == 1, next = at(i + 1)
                if top == .dq {
                    if c == UInt8(ascii: "\\") { copy(i, i + 2); i += 2; continue }
                    if c == UInt8(ascii: "\"") { stack.removeLast(); cur.append(c); i += 1; continue }
                    if c == UInt8(ascii: "$") && next == UInt8(ascii: "(") { stack.append(.paren); copy(i, i + 2); i += 2; continue }
                    if c == UInt8(ascii: "$") && next == UInt8(ascii: "{") { stack.append(.brace); copy(i, i + 2); i += 2; continue }
                    if c == UInt8(ascii: "`") { stack.append(.bt); cur.append(c); i += 1; continue }
                    cur.append(c); i += 1; continue
                }
                if c == UInt8(ascii: "\\") {
                    if next == 0x0A { contAt = cur.count; copy(i, i + 2); i += 2; continue }
                    copy(i, i + 2); i += 2; continue
                }
                if c == UInt8(ascii: "'") {
                    guard let j = indexOf(UInt8(ascii: "'"), from: i + 1) else { throw Bail() }
                    copy(i, j + 1); i = j + 1; continue
                }
                if c == UInt8(ascii: "$") && next == UInt8(ascii: "'") {
                    var j = i + 2
                    while j < n && src[j] != UInt8(ascii: "'") { j += src[j] == UInt8(ascii: "\\") ? 2 : 1 }
                    if j >= n { throw Bail() }
                    copy(i, j + 1); i = j + 1; continue
                }
                if c == UInt8(ascii: "\"") { stack.append(.dq); cur.append(c); i += 1; continue }
                if c == UInt8(ascii: "$") && next == UInt8(ascii: "(") { stack.append(.paren); copy(i, i + 2); i += 2; continue }
                if c == UInt8(ascii: "$") && next == UInt8(ascii: "{") { stack.append(.brace); copy(i, i + 2); i += 2; continue }
                if c == UInt8(ascii: "`") { if top == .bt { stack.removeLast() } else { stack.append(.bt) }; cur.append(c); i += 1; continue }
                if c == UInt8(ascii: "(") { stack.append(.paren); cur.append(c); i += 1; continue }
                if c == UInt8(ascii: ")") { if top != .paren { throw Bail() }; stack.removeLast(); cur.append(c); i += 1; continue }
                if c == UInt8(ascii: "{") && wordStart(i) && (next.map(isSpace) ?? false) { stack.append(.brace); cur.append(c); i += 1; continue }
                if c == UInt8(ascii: "}") && top == .brace { stack.removeLast(); cur.append(c); i += 1; continue }
                if c == UInt8(ascii: "[") && next == UInt8(ascii: "[") && wordStart(i) { stack.append(.dbl); copy(i, i + 2); i += 2; continue }
                if c == UInt8(ascii: "]") && next == UInt8(ascii: "]") && top == .dbl { stack.removeLast(); copy(i, i + 2); i += 2; continue }
                if c == UInt8(ascii: "#") && wordStart(i) {
                    let e = indexOf(0x0A, from: i) ?? n
                    copy(i, e); i = e; continue
                }
                if c == UInt8(ascii: "<") && next == UInt8(ascii: "<") {
                    if at(i + 2) == UInt8(ascii: "<") { copy(i, i + 3); i += 3; continue }
                    if !base { throw Bail() }
                    var j = i + 2
                    let dash = at(j) == UInt8(ascii: "-")
                    if dash { j += 1 }
                    while at(j) == 0x20 || at(j) == 0x09 { j += 1 }
                    var word: String
                    if at(j) == UInt8(ascii: "'") || at(j) == UInt8(ascii: "\"") {
                        let q = src[j]
                        guard let k = indexOf(q, from: j + 1) else { throw Bail() }
                        word = str(Array(src[(j + 1)..<k])); j = k + 1
                    } else {
                        var k = j
                        if at(k) == UInt8(ascii: "\\") { k += 1 }
                        let start = k
                        let stops: Set<UInt8> = [UInt8(ascii: ";"), UInt8(ascii: "|"), UInt8(ascii: "&"), UInt8(ascii: "("), UInt8(ascii: ")"), UInt8(ascii: "<"), UInt8(ascii: ">"), UInt8(ascii: "'"), UInt8(ascii: "\""), UInt8(ascii: "\\")]
                        while k < n && !isSpace(src[k]) && !stops.contains(src[k]) { k += 1 }
                        if k == start { throw Bail() }
                        word = str(Array(src[start..<k])); j = k
                    }
                    copy(i, j); i = j
                    heredocs.append((word, dash)); holdLine = true
                    continue
                }
                if !base { cur.append(c); i += 1; continue }
                // From here on the byte is at the top level of the command.
                if c == 0x0A {
                    if !heredocs.isEmpty {
                        i += 1
                        for hd in heredocs {
                            while true {
                                if i >= n { throw Bail() }
                                let e = indexOf(0x0A, from: i) ?? n
                                let line = Array(src[i..<e])
                                cur.append(0x0A); cur.append(contentsOf: line)
                                i = e < n ? e + 1 : n
                                var body = line
                                if hd.dash { while body.first == 0x09 { body.removeFirst() } }
                                if str(body) == hd.word { break }
                            }
                        }
                        heredocs.removeAll(); holdLine = false
                        endStatement()
                        continue
                    }
                    if trimmed(cur).isEmpty && !out.isEmpty {
                        var k = i
                        let from = max(0, i - 40)
                        while k > from && (src[k - 1] == 0x20 || src[k - 1] == 0x09) { k -= 1 }
                        if k > from && src[k - 1] == 0x0A { blankBefore = true }
                    }
                    endStatement(); i += 1
                    continue
                }
                if holdLine { cur.append(c); i += 1; continue }
                if c == UInt8(ascii: ";") {
                    if next == UInt8(ascii: ";") || next == UInt8(ascii: "&") { throw Bail() }
                    endStatement(); i += 1
                    continue
                }
                if c == UInt8(ascii: "&") && next == UInt8(ascii: "&") { try op("&&", 2); continue }
                if c == UInt8(ascii: "|") && (i == 0 || src[i - 1] != UInt8(ascii: ">")) {
                    if next == UInt8(ascii: "|") { try op("||", 2) }
                    else if next == UInt8(ascii: "&") { try op("|&", 2) }
                    else { try op("|", 1) }
                    continue
                }
                if c == UInt8(ascii: "c") && wordStart(i) && i + 5 <= n, str(Array(src[i..<(i + 4)])) == "case", isSpace(src[i + 4]) {
                    let t = str(trimmed(cur))
                    let words = t.split(whereSeparator: { $0.isWhitespace })
                    if t.isEmpty || ["then", "do", "else", "elif"].contains(String(words.last ?? "")) { throw Bail() }
                }
                cur.append(c); i += 1
            }
            if stack.count != 1 || !heredocs.isEmpty { throw Bail() }
        } catch is Bail {
            return text
        } catch { return text }
        endStatement()
        return out.isEmpty ? text : out.joined(separator: "\n")
    }
}
