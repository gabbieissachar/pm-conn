// A word-level difference between two texts. The cleanup card shows it (removed words struck, added words tinted) and the replacement learner reads
// its hunks. Words are the whitespace-separated chunks, punctuation attached, so `run.sh` and `run.sh,` differ.
import Foundation

public enum DiffOp: String, Sendable, Equatable { case keep, remove, add }

public struct DiffSegment: Equatable, Sendable {
    public var op: DiffOp
    public var text: String
    public init(_ op: DiffOp, _ text: String) { self.op = op; self.text = text }
}

public enum TextDiff {
    /// One run of changed words between two runs of kept ones: the old words `old` were replaced by the new words `new` (either may be empty).
    public struct Hunk: Equatable, Sendable {
        public var old: Range<Int>
        public var new: Range<Int>
    }

    /// Past this many cells a table is not built, and the two texts are one replace: a dictated message is far smaller.
    static let cellLimit = 4_000_000

    public static func words(_ text: String) -> [String] {
        text.split(whereSeparator: { $0.isWhitespace }).map(String.init)
    }

    /// Per word: the old index and the new index it pairs, `(i, nil)` for a removed word, `(nil, j)` for an added one, `(i, j)` for a kept one.
    static func align(_ a: [String], _ b: [String]) -> [(Int?, Int?)] {
        let n = a.count, m = b.count
        if n == 0 { return (0..<m).map { (nil, $0) } }
        if m == 0 { return (0..<n).map { ($0, nil) } }
        if n * m > cellLimit { return (0..<n).map { ($0, nil) } + (0..<m).map { (nil, $0) } }
        // lcs[i][j]: the longest common run of a[i...] and b[j...].
        var lcs = [Int32](repeating: 0, count: (n + 1) * (m + 1))
        let w = m + 1
        for i in stride(from: n - 1, through: 0, by: -1) {
            for j in stride(from: m - 1, through: 0, by: -1) {
                lcs[i * w + j] = a[i] == b[j] ? lcs[(i + 1) * w + j + 1] + 1 : max(lcs[(i + 1) * w + j], lcs[i * w + j + 1])
            }
        }
        var out: [(Int?, Int?)] = []
        var i = 0, j = 0
        while i < n || j < m {
            if i < n, j < m, a[i] == b[j] { out.append((i, j)); i += 1; j += 1 }
            else if i < n, j == m || lcs[(i + 1) * w + j] >= lcs[i * w + j + 1] { out.append((i, nil)); i += 1 }
            else { out.append((nil, j)); j += 1 }
        }
        return out
    }

    public static func hunks(old a: [String], new b: [String]) -> [Hunk] {
        var out: [Hunk] = []
        var oldStart: Int?, newStart: Int?
        var oldEnd = 0, newEnd = 0
        func close() {
            if let o = oldStart, let n = newStart { out.append(Hunk(old: o..<oldEnd, new: n..<newEnd)) }
            oldStart = nil; newStart = nil
        }
        var oi = 0, ni = 0
        for (i, j) in align(a, b) {
            if i != nil, j != nil { close(); oi = i! + 1; ni = j! + 1; continue }
            if oldStart == nil { oldStart = oi; newStart = ni; oldEnd = oi; newEnd = ni }
            if let i = i { oldEnd = i + 1; oi = i + 1 }
            if let j = j { newEnd = j + 1; ni = j + 1 }
        }
        close()
        return out
    }

    /// Runs of kept, removed and added words, in reading order. Removed words come before the added words that replace them. Keep and remove runs
    /// read as the old text and keep and add runs as the new, each with its words joined by one space.
    public static func segments(from old: String, to new: String) -> [DiffSegment] {
        let a = words(old), b = words(new)
        var out: [DiffSegment] = []
        var run: (op: DiffOp, words: [String])?
        func flush() { if let r = run { out.append(DiffSegment(r.op, r.words.joined(separator: " "))) }; run = nil }
        func put(_ op: DiffOp, _ w: String) {
            if run?.op == op { run!.words.append(w) } else { flush(); run = (op, [w]) }
        }
        // A replaced run reads removed first: collect a hunk's removed and added words, then put them.
        var pendingRemoved: [String] = [], pendingAdded: [String] = []
        func drain() {
            for w in pendingRemoved { put(.remove, w) }
            for w in pendingAdded { put(.add, w) }
            pendingRemoved = []; pendingAdded = []
        }
        for (i, j) in align(a, b) {
            switch (i, j) {
            case let (i?, j?): drain(); _ = j; put(.keep, a[i])
            case let (i?, nil): pendingRemoved.append(a[i])
            case let (nil, j?): pendingAdded.append(b[j])
            default: break
            }
        }
        drain(); flush()
        return out
    }
}
