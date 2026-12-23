// Files named by their absolute path. The reader page links only absolute `.md` paths (`prototype/filerefs.js`); the owner chose, for the
// native reader, any file the Editor can open (text, CSV, TSV and the rest): an absolute path whose last part has an extension, in prose or
// alone in a code span, and whether the file is there is decided when it is clicked (the app's own path check, with a notice). A command that
// merely holds a path stays a command (a code span is a path only when all of it is). A relative path, a home path, a web address, a path
// with `..`, `.` or an empty segment, and an absolute path with no extension (`/clear`, a folder, a route) are left alone.
// Foundation only: macOS and iOS.
import Foundation

enum FileRefs {
    struct Found: Equatable { var start: Int; var end: Int; var path: String }

    /// One segment of a path: no space, quote, bracket, pipe, star, colon (a ":12" line number is not part of the file) or backslash.
    private static let seg = #"[^\s`"'<>()\[\]{}|*?\\:;,/]+"#
    /// An extension: a letter, then letters, digits and a few signs ("md", "csv", "tsv", "swift", "tar.gz" by its last part; not a version like ".2").
    private static let ext = #"\.[A-Za-z][A-Za-z0-9_+-]{0,11}"#
    /// A "/" that is not the end of a word, a path, a web address ("https://x/y.md": the first "/" follows a colon) or a "~/" path, then
    /// segments, then a file name with an extension not followed by more of a name (a word, a "/", a "-" or a ".word").
    private static let prose = try! NSRegularExpression(pattern: #"(^|[^A-Za-z0-9_/.~:@%-])(/(?:"# + seg + #"/)*"# + seg + ext + #")(?![A-Za-z0-9_/-]|\.[A-Za-z0-9_])"#)
    private static let alone = try! NSRegularExpression(pattern: #"^/[^\x00<>"|?*\n]+"# + ext + #"$"#)
    private static let dots = try! NSRegularExpression(pattern: #"(^|/)\.\.?(/|$)"#)

    /// No "..", "." or empty segment: that is not one file.
    private static func clean(_ path: String) -> Bool {
        let all = NSRange(location: 0, length: (path as NSString).length)
        return dots.firstMatch(in: path, range: all) == nil && !path.contains("//")
    }

    /// The absolute paths of files in prose, by UTF-16 offsets. A path the reader's own link cannot carry (`ReaderAction.validPath`: over
    /// PATH_MAX, or with a control character) is not one: a link is only made for what a click can read back.
    static func scan(_ text: String) -> [Found] {
        let ns = text as NSString
        var out: [Found] = []
        for m in prose.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            let r = m.range(at: 2)
            let path = ns.substring(with: r)
            if clean(path) && ReaderAction.validPath(path) { out.append(Found(start: r.location, end: r.location + r.length, path: path)) }
        }
        return out
    }

    /// The path a whole inline-code span is, or nil (a command that holds a path stays a command).
    static func whole(_ text: String) -> String? {
        let all = NSRange(location: 0, length: (text as NSString).length)
        return alone.firstMatch(in: text, range: all) != nil && clean(text) && ReaderAction.validPath(text) ? text : nil
    }
}
