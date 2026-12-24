// The start of a message about one reply, one step or one passage (a port of `live.pointer`, `live.js`, and of the step's own pointer in the
// reader's page). It points at the thing (its time and opening words) instead of copying it, because the session holds the text. Foundation only.
import Foundation

public enum BarPointer {
    /// Quoted words come from an agent's reply. Should the line ever land in a shell, `$`, backticks and backslashes are what could run or escape
    /// there, so quotes drop them. White space is the page's (JavaScript's) and so is the length, in UTF-16 units; a cut that would leave half of
    /// a surrogate pair leaves the whole pair out (the page sends the half).
    public static func clip(_ text: String, _ max: Int) -> String {
        let t = dropping("`$\\", from: text).unicodeScalars.split(whereSeparator: SheetRules.isJSSpace).map { String($0) }.joined(separator: " ")
        guard t.utf16.count > max else { return t }
        var units = t.utf16.prefix(max - 1)
        if let last = units.last, UTF16.isLeadSurrogate(last) { units = units.dropLast() }
        var head = String(decoding: units, as: UTF16.self)
        if head.hasSuffix(" ") { head.removeLast() }
        return head + "\u{2026}"
    }

    /// The text without these characters, taken out scalar by scalar as the page's patterns do.
    private static func dropping(_ characters: String, from text: String) -> String {
        let out = characters.unicodeScalars
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { !out.contains($0) }))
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

    /// The first words of a reply: its first non-empty line with the markdown marks off. Lines end at the line-feed scalar (a CRLF is one Swift
    /// character, so a split by characters would not see it), and white space is the page's.
    static func opening(_ reply: String) -> String {
        let marks = "#>*-.)|0123456789".unicodeScalars
        for line in reply.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
            let marked = line.drop { SheetRules.isJSSpace($0) || marks.contains($0) }
            var t = dropping("*`_", from: String(marked)).unicodeScalars[...]
            while let c = t.first, SheetRules.isJSSpace(c) { t = t.dropFirst() }
            while let c = t.last, SheetRules.isJSSpace(c) { t = t.dropLast() }
            if !t.isEmpty { return String(t) }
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
            let joined = asks.map { dropping("*_", from: $0) }.joined(separator: " / ")
            text += " (\"\(clip(opening, 60))\"), which asked: \"\(clip(joined, 400))\""
        } else {
            text += ", which began: \"\(clip(dropping("*_#>|", from: reply), 300))\""
        }
        if !passage.isEmpty { text += ", the part \"\(clip(passage, 100))\"" }
        return text + ": "
    }

    /// `Re your step at 14:02 (Ran "git status"): `.
    public static func step(at: Double?, kind: String, summary: String, timeZone: TimeZone = .current) -> String {
        "Re your step" + (at.map { $0 > 0 ? " at " + time($0, timeZone: timeZone) : "" } ?? "") + " (\(kind) \"\(clip(summary, 80))\"): "
    }
}
