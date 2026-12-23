// The page's rows for wake-ups that added nothing, as pure rules (parity slice Q6, ROADMAP N141): which turns form a run, when it happened, what it says, and what each slot of the
// text holds while the run is closed. Ported from `prototype/template.html` (`exchangeNode`, the render loop, `runSpan`, `collapseRun`), held to the page by `WakeParityData`
// (`tools/wake-parity.js`). Foundation only: any thread, macOS and iOS.
//
// The reader's text keeps one slot for each turn (`ReaderController.uids`), so a closed run is not one slot standing for many: the run's first turn holds the run's row and its other
// turns hold no text. `plan` says which is which, `shown` puts those texts in place of the turns' own after the build cache and before the text view. The build cache keeps every
// turn's own text, so opening a run needs no build of the turns beyond their rows.
import Foundation

enum RunRows {
    /// Three or more folded turns in a row are one row (the page's `collapseRun`); one or two stay rows of their own.
    static let minimum = 3

    /// A run of folded turns: where it starts, how many, and when it began and ended (the first turn that has a time, and the reply's time, or the time, of the last turn that has one).
    struct Run: Equatable {
        let first: Int
        let count: Int
        let firstAt: Double?
        let lastAt: Double?
        var last: Int { first + count - 1 }
    }

    /// What a turn's slot holds.
    enum Kind: Equatable {
        /// The turn's own text.
        case plain
        /// The turn is a folded wake-up shown as its row (alone, or one of an opened run); `prev` and `next` say whether a row is just above and just below it, which the spacing reads.
        case row(prev: Bool, next: Bool)
        /// The first turn of a closed run: the run's row.
        case runRow(Run)
        /// Any other turn of a closed run: no text.
        case hidden
        /// A change of session, which a row follows (`beforeRow`): the divider keeps more room under it than before a message or a card, as the page's margins add up.
        case divider(beforeRow: Bool)
    }

    /// The folded turns that make a run, in order. While the wake-ups are shown (`w`) the page draws every one in full and makes no run.
    static func runs(of turns: [Turn], showWakes: Bool) -> [Run] {
        guard !showWakes else { return [] }
        var out: [Run] = []
        var i = 0
        while i < turns.count {
            guard turns[i].folded else { i += 1; continue }
            var j = i
            var firstAt: Double?, lastAt: Double?
            while j < turns.count, turns[j].folded {
                // The page: `if (ex.at) { first = first || ex.at; last = ex.reply_at || ex.at }`, so a time of 0 is none.
                if let at = turns[j].at, at != 0 {
                    if firstAt == nil { firstAt = at }
                    lastAt = turns[j].replyAt.flatMap { $0 != 0 ? $0 : nil } ?? at
                }
                j += 1
            }
            if j - i >= minimum { out.append(Run(first: i, count: j - i, firstAt: firstAt, lastAt: lastAt)) }
            i = j
        }
        return out
    }

    /// What each turn's slot holds. `isOpen` says whether the run that begins at a turn was opened (its first turn's `wakerun` key).
    static func kinds(of turns: [Turn], showWakes: Bool, isOpen: (Turn) -> Bool) -> [Kind] {
        var out = [Kind](repeating: .plain, count: turns.count)
        guard !showWakes else { return out }
        var closed: [Run] = []
        for run in runs(of: turns, showWakes: showWakes) where !isOpen(turns[run.first]) { closed.append(run) }
        var next = 0
        for i in turns.indices where turns[i].source == "session" && !turns[i].folded {
            out[i] = .divider(beforeRow: i + 1 < turns.count && turns[i + 1].folded)
        }
        for i in turns.indices where turns[i].folded {
            if next < closed.count, i >= closed[next].first, i <= closed[next].last {
                out[i] = i == closed[next].first ? .runRow(closed[next]) : .hidden
                if i == closed[next].last { next += 1 }
            } else {
                out[i] = .row(prev: i > 0 && turns[i - 1].folded, next: i + 1 < turns.count && turns[i + 1].folded)
            }
        }
        return out
    }

    /// The run, if any, that holds the turn at `index` and is closed, from the kinds `kinds(of:...)` gave.
    static func closedRun(holding index: Int, in kinds: [Kind]) -> Run? {
        guard index >= 0, index < kinds.count else { return nil }
        switch kinds[index] {
        case .runRow(let run): return run
        case .hidden:
            var i = index
            while i > 0 {
                i -= 1
                if case .runRow(let run) = kinds[i] { return run }
            }
            return nil
        default: return nil
        }
    }

    // MARK: Words

    /// The run's words after its span (the page's `collapseRun`).
    static func words(count: Int) -> String { "\(count) wake-ups, nothing new" }

    /// When a run happened (the page's `runSpan`): "09:10\u{2013}11:42", a single time when it began and ended in the same minute, the days too when it crosses midnight, two dots with no time.
    static func span(first: Double?, last: Double?, timeZone: TimeZone = .current) -> String {
        guard let first, first != 0 else { return "\u{00B7}\u{00B7}" }
        let last = last ?? first
        if shortDay(first, timeZone) != shortDay(last, timeZone) { return "\(shortDay(first, timeZone)) \(clock(first, timeZone)) \u{2013} \(shortDay(last, timeZone)) \(clock(last, timeZone))" }
        return first == last ? clock(first, timeZone) : "\(clock(first, timeZone))\u{2013}\(clock(last, timeZone))"
    }

    /// The page's `fmtTime` ("09:10", 24-hour; a turn with no time reads as the epoch, as the page's does) and `fmtShortDay` ("30 Nov"). The page writes them in the browser's language;
    /// these use English, as the reader's own dates do (`TurnTextMaker.when`).
    static func clock(_ t: Double?, _ zone: TimeZone = .current) -> String { stamp("HH:mm", t ?? 0, zone) }
    static func shortDay(_ t: Double?, _ zone: TimeZone = .current) -> String { stamp("d MMM", t ?? 0, zone) }

    nonisolated(unsafe) private static var formats: [String: DateFormatter] = [:]
    private static let formatLock = NSLock()

    private static func stamp(_ format: String, _ t: Double, _ zone: TimeZone) -> String {
        formatLock.lock(); defer { formatLock.unlock() }
        let key = zone.identifier + "|" + format
        let f: DateFormatter
        if let known = formats[key] { f = known } else {
            f = DateFormatter()
            f.locale = Locale(identifier: "en_US_POSIX")
            f.timeZone = zone
            f.dateFormat = format
            formats[key] = f
        }
        return f.string(from: Date(timeIntervalSince1970: t))
    }

    // MARK: Hashes

    /// FNV-1a over words of a slot's hash: the turn's own hash, and the shape of its slot.
    private static func mix(_ h: UInt64, _ values: [UInt64]) -> UInt64 {
        var h = h
        for v in values { h ^= v; h = h &* 0x100000001b3 }
        return h
    }

    /// A run's row names its times in the Mac's time zone, as a turn's header does (`Turn.hash`): another zone is another text.
    private static func zoneHash(_ zone: TimeZone) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in zone.identifier.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
        return h
    }

    /// The hash a slot is known by in the controller (`ReaderController.hashes`), from the hashes the turns have (`hash(i)`: turn `i`'s own): the turn's own for a plain turn and for an
    /// empty slot; a row's mixed with whether a row is above it and below it (its spacing reads that, so a row that gains a neighbour builds again); a run's mixed with every member, so a run that
    /// grew, or whose member changed, builds again.
    static func slotHash(_ kind: Kind, index: Int, hash: (Int) -> UInt64) -> UInt64 {
        switch kind {
        case .plain, .hidden: return hash(index)
        case .row(let prev, let next): return mix(hash(index), [0x77, prev ? 1 : 0, next ? 1 : 0])
        case .divider(let beforeRow): return mix(hash(index), [0x64, beforeRow ? 1 : 0])
        case .runRow(let run):
            var h = mix(0xcbf29ce484222325, [0x72, UInt64(run.count), zoneHash(.current)])
            for k in run.first...run.last { h = mix(h, [hash(k)]) }
            return h
        }
    }

    // MARK: The texts

    /// What a slot holds, given the turn's own text: that text for a plain turn, with its spacing and hash for a row, the run's row for a run's first turn and nothing for
    /// its others. `hash(i)` is turn `i`'s own hash.
    static func text(for kind: Kind, index: Int, real: TurnText, hash: (Int) -> UInt64) -> TurnText {
        switch kind {
        case .plain: return real
        case .row(let prev, let next): return real.fitted(prev: prev, next: next, hash: slotHash(kind, index: index, hash: hash))
        case .runRow(let run):
            return TurnTextMaker.runRow(uid: real.uid, hash: slotHash(kind, index: index, hash: hash), span: span(first: run.firstAt, last: run.lastAt), count: run.count)
        case .hidden: return TurnText(uid: real.uid, hash: real.hash)
        case .divider(let beforeRow): return real.dividerFitted(beforeRow: beforeRow, hash: slotHash(kind, index: index, hash: hash))
        }
    }

    /// The turns' texts as the view takes them: `built` are the own texts (what the build cache keeps) of the turns from `offset` on, and `kinds` is `kinds(of:...)` over the whole
    /// conversation. The result has the same number as `built`, each slot as its kind says; a text is changed only where a slot is not plain.
    static func shown(_ built: [TurnText], kinds: [Kind], from offset: Int = 0) -> [TurnText] {
        precondition(offset >= 0 && offset + built.count <= kinds.count)
        let hashes = built.map(\.hash)
        return built.indices.map { i in
            text(for: kinds[offset + i], index: offset + i, real: built[i], hash: { k in k >= offset && k - offset < hashes.count ? hashes[k - offset] : 0 })
        }
    }
}
