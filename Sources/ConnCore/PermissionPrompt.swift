// Claude's permission prompt, recognised from the text of the pane.
//
// Herdr reads each pane's screen and decides `idle`, `working` or `blocked` (its detection manifest for Claude). A worker once sat at
// Claude's WebFetch prompt ("Do you want to allow Claude to fetch this content? 1. Yes / 2. Yes, and don't ask again for ... / 3. No")
// for minutes and Conn showed nothing, because Herdr had not called it blocked and Conn shows what Herdr reports. A lab run with a real
// Claude 2.1.346 (ROADMAP N11) did not reproduce that: Herdr called the WebFetch and the Bash prompt blocked within 2 s. This is Conn's
// own narrow check of the same screen, kept as a net under Herdr: the question line, then the numbered answers (Yes first, No last), at the
// bottom of the pane, and nothing under them but a hint line (an answered prompt is redrawn away, an empty input box comes back).
//
// Narrow on purpose: a false positive tells the captain an agent needs them when it does not. Pure, so it is tested on strings.
import Foundation

public enum ClaudePermissionPrompt {
    /// Only the bottom of the screen counts: an earlier prompt that scrolled up, or text quoting one, is not a prompt waiting now.
    static let bottomLines = 14
    /// The answers, with the rows an answer wraps onto, take at most this many rows (Claude 2.1.346's Bash prompt has four answers and one of them wraps onto
    /// two more rows; a narrow pane wraps more).
    static let answerWindow = 10

    /// The box and the cursor mark: characters that are not text, whether the row starts with them or ends with them.
    private static let frame: Set<Character> = ["│", "┃", "║", "╭", "╮", "╰", "╯", "─", "━", " ", "\t"]

    /// A line without the box Claude draws around the prompt.
    static func bare(_ line: String) -> String {
        var s = Substring(line)
        while let f = s.first, frame.contains(f) { s.removeFirst() }
        while let l = s.last, frame.contains(l) { s.removeLast() }
        return String(s)
    }

    private static func matches(_ pattern: String, _ s: String) -> Bool { s.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }

    /// One screen row: its text and how far it is indented (the box, the spaces and the cursor mark all count, so the chosen answer and the others line up).
    private struct Row {
        let text: String
        let indent: Int
        init(_ line: String) {
            text = ClaudePermissionPrompt.bare(line)
            indent = line.prefix { ClaudePermissionPrompt.frame.contains($0) || $0 == "❯" || $0 == ">" }.count
        }
    }

    /// The answer's number and its words, from a row like "2. Yes, and don't ask again" (the cursor mark "❯" or ">" in front of the chosen answer is dropped).
    private static func numbered(_ text: String) -> (Int, String)? {
        var t = Substring(text)
        if let f = t.first, f == "❯" || f == ">" { t = Substring(bare(String(t.dropFirst()))) }
        guard let dot = t.firstIndex(of: "."), let n = Int(t[t.startIndex..<dot]), n >= 1 else { return nil }
        return (n, bare(String(t[t.index(after: dot)...])))
    }

    /// A hint row under a prompt: "Esc to cancel", "Tab to amend", "enter to confirm · esc to cancel", "ctrl+x r to report ...".
    private static func isHint(_ text: String) -> Bool {
        matches("^(esc|tab|ctrl|enter|shift|press)\\b", text) || matches("^[↑↓?]", text) || matches("\\bto (cancel|amend|explain|navigate|select|confirm)\\b", text)
    }

    /// True when the screen shows a Claude permission prompt waiting for an answer.
    public static func isShowing(in screen: String) -> Bool {
        let rows = screen.split(separator: "\n", omittingEmptySubsequences: false).map { Row(String($0)) }.filter { !$0.text.isEmpty }
        let bottom = Array(rows.suffix(bottomLines))
        // The last question: "Do you want to ...?" (allow Claude to fetch this content, proceed, make this edit, create ...). In a narrow pane it wraps onto a
        // second or third row, so a row that opens the question without closing it takes the rows under it, up to the first numbered answer.
        for q in stride(from: bottom.count - 1, through: 0, by: -1) where matches("^do you want to\\b", bottom[q].text) {
            var text = bottom[q].text, end = q
            while !text.hasSuffix("?"), end + 1 < bottom.count, end - q < 2, numbered(bottom[end + 1].text) == nil {
                end += 1
                text += " " + bottom[end].text
            }
            guard matches("^do you want to .{2,200}\\?$", text) else { continue }
            return answered(Array(bottom[(end + 1)...]))
        }
        return false
    }

    /// The rows under the question: numbered answers in order (1, 2, 3 ...) with Yes first and No last, the rows an answer wraps onto (indented deeper than its
    /// number), and then only hint rows. The input box that comes back after an answer, or more conversation, means the prompt is gone or was only quoted.
    private static func answered(_ rows: [Row]) -> Bool {
        var expected = 1, markerIndent = 0, lastIsNo = false, i = 0
        while i < rows.count {
            let row = rows[i]
            if let (n, words) = numbered(row.text) {
                guard n == expected, n <= 9 else { return false }
                if n == 1 && !matches("^yes\\b", words) { return false }
                lastIsNo = matches("^no\\b", words)
                markerIndent = row.indent
                expected += 1
            } else if expected > 1 && row.indent > markerIndent && !isHint(row.text) && !row.text.hasPrefix("❯") && !row.text.hasPrefix(">") {
                // the wrapped rest of the answer above (a row that opens with the input box's cursor is the box that came back, not a wrapped answer)
            } else {
                break
            }
            i += 1
        }
        guard expected > 2, lastIsNo, i <= answerWindow else { return false }
        return rows[i...].allSatisfy { isHint($0.text) }
    }
}

extension Snapshot {
    /// This snapshot with the given panes shown as needing the captain: only agents Herdr reports as working or idle change (a pane Herdr
    /// already says is blocked, done or unknown is left as it is), with the tab and space states rolled up the way Herdr does.
    public func showingPermissionPrompts(on panes: Set<String>) -> Snapshot {
        if panes.isEmpty { return self }
        var s = self
        for id in panes {
            guard let a = s.agent(id), a.state == .working || a.state == .idle else { continue }
            s.setState(id, to: .blocked)
        }
        return s
    }
}
