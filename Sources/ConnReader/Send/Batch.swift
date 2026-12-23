// Comments written one after another and sent as one message (a port of `docbatch.js`, the reader page's `docBatch`): the pointer of a comment on
// a file, a pointer read back into its parts, what a comment is about (a file or a reply), the runs of comments in a row about one thing, and `join`,
// which is the text Send types. Several comments in a row on the same file or the same reply name it once; every other comment keeps its pointer.
// Pure functions on text, so `BatchTests` runs the page's own cases. Foundation only: macOS and iOS.
import Foundation

/// One comment of a batch as `join` reads it: `pointer` as written (with its `[From ...]` note, if any), `bare` the same without the part, `typed`
/// the words.
public struct BatchPart: Equatable, Sendable, Codable {
    public var pointer: String
    public var bare: String
    public var typed: String
    public init(pointer: String, bare: String = "", typed: String) { self.pointer = pointer; self.bare = bare; self.typed = typed }
}

/// What a comment is about, for comments that name their object once.
public struct BatchTarget: Equatable, Sendable {
    public enum Kind: String, Sendable { case file, reply }
    public var kind: Kind
    /// The same for comments about the same object.
    public var key: String
    /// What the message says once for them.
    public var head: String
    /// The line of the batch list that stands for them.
    public var text: String
    /// The same line, whole.
    public var title: String
    /// What the comment is about inside the object: `section "Goals", the part "ship"`, or "" for the whole.
    public var detail: String
    public var note: String
    public var file: String
}

/// A run of two or more comments in a row about one object: `from` to `to`, inclusive indexes of the comments given.
public struct BatchRun: Equatable, Sendable {
    public var kind: BatchTarget.Kind
    public var key: String
    public var head: String
    public var text: String
    public var title: String
    public var note: String
    public var file: String
    public var from: Int
    public var to: Int
}

public enum DocBatch {
    // MARK: Regular expressions, as the page has them (`\z` is JavaScript's `$` with no multiline flag: the end of the text and nothing else)

    private static let parsed = try! NSRegularExpression(pattern: #"^(\[From [^\]]*\]\s*)?Re the file (.+?)(?:, (section ".*?"))?(?:, (the part ".*?"))?: \z"#)
    private static let replyStart = try! NSRegularExpression(pattern: #"^(\[From [^\]]*\]\s*)?Re your reply\b"#)
    private static let replyParsed = try! NSRegularExpression(pattern: #"^(.*?)(?:, (the part ".*"))?: \z"#, options: .dotMatchesLineSeparators)
    private static let replyRest = try! NSRegularExpression(pattern: #"^, (the part ".*"): \z"#, options: .dotMatchesLineSeparators)
    private static let replyShort = try! NSRegularExpression(pattern: #"^(?:\[From [^\]]*\]\s*)?(.*?)(?:, which (?:asked|began): .*)?\z"#, options: .dotMatchesLineSeparators)

    /// The capture groups of the first match (nil for a group that did not take part), or nil when there is no match.
    private static func groups(_ re: NSRegularExpression, _ s: String) -> [String?]? {
        let ns = s as NSString
        guard let m = re.firstMatch(in: s, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return (0..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? nil : ns.substring(with: m.range(at: $0)) }
    }

    // MARK: A comment on a file

    /// The pointer of a comment on a file: `Re the file <path>, section "<heading>", the part "<words>": `. `clip` cleans and shortens quoted words.
    public static func pointer(file: String, section: String, passage: String, clip: (String, Int) -> String) -> String {
        var text = "Re the file \(file)"
        if !section.isEmpty { text += ", section \"\(clip(section, 60))\"" }
        if !passage.isEmpty { text += ", the part \"\(clip(passage, 100))\"" }
        return text + ": "
    }

    /// A file pointer as text, back in its parts: the `[From ...] ` note, the file, and what follows the file's name. nil for any other pointer.
    public static func parse(_ text: String?) -> (note: String, file: String, detail: String)? {
        guard let g = groups(parsed, text ?? "") else { return nil }
        return (g[1] ?? "", g[2] ?? "", [g[3], g[4]].compactMap { $0 }.joined(separator: ", "))
    }

    // MARK: A comment on a reply

    /// The pointer of a comment on a reply, read back: `head` names the reply (everything before the part), `detail` is `the part "..."` or "". The
    /// head is taken from `bare` when it is the start of the pointer, so words in a reply never cut it short. nil for any other pointer.
    private static func replyOf(_ part: BatchPart) -> (head: String, detail: String)? {
        let text = part.pointer
        guard groups(replyStart, text) != nil else { return nil }
        let bare = part.bare
        if bare.hasSuffix(": "), groups(replyStart, bare) != nil, text.hasPrefix(String(bare.dropLast(2))) {
            let head = String(bare.dropLast(2))
            let rest = String(text.dropFirst(head.count))
            if rest == ": " { return (head, "") }
            guard let g = groups(replyRest, rest) else { return nil }
            return (head, g[1] ?? "")
        }
        guard let g = groups(replyParsed, text) else { return nil }
        return (g[1] ?? "", g[2] ?? "")
    }

    // MARK: What a comment is about

    /// A file or a reply, or nil for a plain message, a step, or any other pointer.
    public static func target(_ part: BatchPart) -> BatchTarget? {
        if let file = parse(part.pointer) {
            return BatchTarget(kind: .file, key: "file \(file.note)\(file.file)", head: "\(file.note)Re the file \(file.file)", text: "Re the file \(file.file)",
                               title: file.file, detail: file.detail, note: file.note, file: file.file)
        }
        guard let reply = replyOf(part) else { return nil }
        let short = groups(replyShort, reply.head)?[1] ?? reply.head
        return BatchTarget(kind: .reply, key: "reply \(reply.head)", head: reply.head, text: short, title: reply.head, detail: reply.detail, note: "", file: "")
    }

    /// The detail as it begins an item that has no file or reply in front of it: `Section "..."`, `The part "..."`, or the whole.
    public static func label(_ detail: String, kind: BatchTarget.Kind = .file) -> String {
        guard let first = detail.first else { return kind == .reply ? "The reply as a whole" : "The file as a whole" }
        return first.uppercased() + detail.dropFirst()
    }

    private static func runs(of targets: [BatchTarget?]) -> [BatchRun] {
        var found: [BatchRun] = []
        var i = 0
        while i < targets.count {
            var j = i
            if let t = targets[i] { while j + 1 < targets.count, let n = targets[j + 1], n.key == t.key { j += 1 } }
            if j > i, let t = targets[i] {
                found.append(BatchRun(kind: t.kind, key: t.key, head: t.head, text: t.text, title: t.title, note: t.note, file: t.file, from: i, to: j))
            }
            i = j + 1
        }
        return found
    }

    /// The runs of two or more comments in a row that are about one file, or one reply.
    public static func runs(_ parts: [BatchPart]) -> [BatchRun] { runs(of: parts.map(target)) }

    // MARK: What Send types

    /// What Send types for comments written one after another. One comment goes as it is. Several go numbered under `N comments:`. Where they are all
    /// about one file or reply, it is named in that first line (`Re the file <path>, N comments:`) and no comment repeats it. Where only some in a row
    /// are, the first line stays `N comments:` and that run has a line of its own (`..., comments 1 to 2:`), the others keeping their pointers.
    public static func join(_ parts: [BatchPart]) -> String {
        if parts.count < 2 { return parts.first.map { $0.pointer + $0.typed } ?? "" }
        let targets = parts.map(target), found = runs(of: targets)
        func plain(_ i: Int) -> String { "\(i + 1). \(parts[i].pointer)\(parts[i].typed)" }
        func inRun(_ i: Int) -> String { "\(i + 1). \(label(targets[i]?.detail ?? "", kind: targets[i]?.kind ?? .file)): \(parts[i].typed)" }
        if found.isEmpty { return "\(parts.count) comments:\n\n" + parts.indices.map(plain).joined(separator: "\n\n") }
        if found.count == 1, found[0].from == 0, found[0].to == parts.count - 1 {
            return "\(found[0].head), \(parts.count) comments:\n\n" + parts.indices.map(inRun).joined(separator: "\n\n")
        }
        var blocks: [String] = []
        var at = 0
        while at < parts.count {
            guard let run = found.first(where: { $0.from == at }) else { blocks.append(plain(at)); at += 1; continue }
            blocks.append("\(run.head), comments \(run.from + 1) to \(run.to + 1):")
            for k in run.from...run.to { blocks.append(inRun(k)) }
            at = run.to + 1
        }
        return "\(parts.count) comments:\n\n" + blocks.joined(separator: "\n\n")
    }
}
