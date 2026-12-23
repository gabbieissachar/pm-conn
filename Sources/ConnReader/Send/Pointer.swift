// The start of a message about one reply, one step or one passage (a port of `live.pointer`, `live.js`, and of the step's own pointer in the
// reader's page). It points at the thing (its time and opening words) instead of copying it, because the session holds the text. Foundation only.
import Foundation

public enum BarPointer {
    /// Quoted words come from an agent's reply. Should the line ever land in a shell, `$`, backticks and backslashes are what could run or escape
    /// there, so quotes drop them.
    public static func clip(_ text: String, _ max: Int) -> String {
        let cleaned = String(String.UnicodeScalarView(text.unicodeScalars.filter { $0 != "`" && $0 != "$" && $0 != "\\" }))
        let t = cleaned.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard t.count > max else { return t }
        return String(t.prefix(max - 1)).trimmingCharacters(in: .whitespaces) + "\u{2026}"
    }

    /// The time of day as the reader writes it: `14:02`.
    public static func time(_ at: Double, timeZone: TimeZone = .current) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB_POSIX"); f.timeZone = timeZone; f.dateFormat = "HH:mm"
        return f.string(from: Date(timeIntervalSince1970: at))
    }

    /// The time, with the day first when it is not today: `Mon 14 Dec 14:02`.
    public static func when(_ at: Double, now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = timeZone
        let date = Date(timeIntervalSince1970: at)
        guard !cal.isDate(date, inSameDayAs: now) else { return time(at, timeZone: timeZone) }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB"); f.timeZone = timeZone; f.dateFormat = "EEE d MMM"
        return f.string(from: date) + " " + time(at, timeZone: timeZone)
    }

    /// The first words of a reply: its first non-empty line with the markdown marks off.
    static func opening(_ reply: String) -> String {
        let marks = CharacterSet(charactersIn: " \t\n\r#>*-.)|0123456789")
        for line in reply.split(separator: "\n", omittingEmptySubsequences: false) {
            var s = Substring(line)
            while let c = s.unicodeScalars.first, marks.contains(c) { s = s.dropFirst() }
            let t = String(s).filter { $0 != "*" && $0 != "`" && $0 != "_" }.trimmingCharacters(in: .whitespaces)
            if !t.isEmpty { return t }
        }
        return ""
    }

    /// `Re your reply at 14:02 ("opening words"), the part "passage": `. `unheld` (the session no longer holds the reply) and `asks` are the page's
    /// cases for a reply from a cleared or compacted session; the native turn does not carry them yet, so the bar passes neither.
    public static func reply(at: Double?, reply: String, passage: String = "", unheld: Bool = false, asks: [String] = [], now: Date = Date(), timeZone: TimeZone = .current) -> String {
        var text = "Re your reply"
        if let at, at > 0 { text += " at " + when(at, now: now, timeZone: timeZone) }
        let opening = Self.opening(reply)
        if !unheld { text += " (\"\(clip(opening, 60))\")" }
        else if !asks.isEmpty {
            let joined = asks.map { $0.filter { $0 != "*" && $0 != "_" } }.joined(separator: " / ")
            text += " (\"\(clip(opening, 60))\"), which asked: \"\(clip(joined, 400))\""
        } else {
            let plain = reply.filter { !"*_#>|".contains($0) }
            text += ", which began: \"\(clip(plain, 300))\""
        }
        if !passage.isEmpty { text += ", the part \"\(clip(passage, 100))\"" }
        return text + ": "
    }

    /// `Re your step at 14:02 (Ran "git status"): `.
    public static func step(at: Double?, kind: String, summary: String, timeZone: TimeZone = .current) -> String {
        "Re your step" + (at.map { $0 > 0 ? " at " + time($0, timeZone: timeZone) : "" } ?? "") + " (\(kind) \"\(clip(summary, 80))\"): "
    }
}
