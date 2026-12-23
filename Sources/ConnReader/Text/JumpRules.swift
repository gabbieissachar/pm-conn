// The header's three jumps (slice C2, ROADMAP N133), ported from the reader page's `jump` (`template.html`): your previous message, your next message,
// and the next reply that needs you. Pure rules over the decoded turns and where each turn is on screen, so the unit tests run them without a view;
// the model asks the text view only for the few turns it looks at. Foundation only: macOS and iOS.
import Foundation

public enum ReaderJump: Equatable, Sendable {
    case previousMine, nextMine, nextAsk

    public var forward: Bool { self != .previousMine }
}

/// What a bare key of the Mac's text view does: the page's one key handler (`template.html`). `w` shows or folds the wake-ups (slice Q6).
public enum ReaderKey: Equatable, Sendable {
    case jump(ReaderJump), nextQueued, search, wakes
}

/// The "New reply \u{2193}" pill (the page's `placeNewReply`): a reply lands while the window is away from the end. It goes once the end is on screen.
public enum NewReplyRules {
    /// What the page compares between two copies of a conversation: how many turns, and how many words the last reply has.
    public static func mark(turns: Int, lastReplyWords: Int?) -> String { "\(turns):\(lastReplyWords ?? 0)" }
    public static func shows(before: String, after: String, wasAtEnd: Bool, isAtEnd: Bool) -> Bool { !wasAtEnd && !isAtEnd && before != after }
}

public enum JumpRules {
    /// A turn counts as "at the top" when it starts within this many points of where a jump leaves a turn (the page's 4 px).
    public static let slack = 4.0
    /// Where a jump leaves a turn: this many points below the window's top (`ReaderController.scrollToTurn`).
    public static let rest = 8.0

    /// The turns a jump can land on, as places in `turns`: for yours, those the builder says you began (`captain`) whose message is not hidden; for an
    /// ask, the replies that still wait on you (`needsYou`, the page's `isOpen`) which the builder did not fold as a wake-up and whose reply is not
    /// hidden. A turn id that appears twice is one place, the last (`ReaderController.scrollToTurn` goes to the last).
    public static func candidates(_ kind: ReaderJump, in turns: [Turn], isHidden: (String, String) -> Bool) -> [Int] {
        var last: [String: Int] = [:]
        for (i, t) in turns.enumerated() { last[t.uid] = i }
        return turns.indices.filter { i in
            let t = turns[i]
            guard last[t.uid] == i else { return false }
            switch kind {
            case .previousMine, .nextMine: return t.source == "captain" && !isHidden(t.uid, "message")
            case .nextAsk: return t.needsYou && !t.folded && !isHidden(t.uid, "reply")
            }
        }
    }

    /// Which candidate to go to, looking outward from the turn at the window's top (`anchor`, a place in the text): `top(place)` is where that turn starts,
    /// in points from where a jump leaves a turn (0 is "here"), and is asked only of the few candidates that are looked at. Next is the first candidate that
    /// starts more than `slack` below; previous is the last that starts more than `slack` above. The turn at the top contains the window's first line, so it
    /// starts above it and is never "next"; the one after it may start a few points above where a jump leaves a turn, so previous starts there.
    /// `held` is the turn the last jump went to, when the window has not moved since: a turn can be left a little off its resting place (the end of the text
    /// stops the window short, and the heights of turns not yet laid out are estimates), so by the rule alone a second press would go to it again and the
    /// jumps would never get past it. With `held` the search goes on beyond it.
    public static func target(candidates: [Int], anchor: Int, held: Int? = nil, forward: Bool, top: (Int) -> Double) -> Int? {
        if forward {
            return candidates.first { c in c > anchor && (held.map { c > $0 } ?? true) && top(c) > slack }
        }
        return candidates.last { c in c <= anchor + 1 && (held.map { c < $0 } ?? true) && top(c) < -slack }
    }

    /// What the header says for a moment when there is nowhere to go.
    public static func nothing(_ kind: ReaderJump) -> String {
        switch kind {
        case .previousMine: return "Nothing earlier from you"
        case .nextMine: return "Nothing later from you"
        case .nextAsk: return "No later ask"
        }
    }

    /// What a bare key does; nil for any other key.
    public static func action(forKey key: String) -> ReaderKey? {
        switch key {
        case "q": return .nextQueued
        case "/": return .search
        case "w": return .wakes
        default: return jump(forKey: key).map(ReaderKey.jump)
        }
    }

    /// Whether a key press is a bare one. Command, Option and Control make it the system's, and so does Shift, except for `/`, which some layouts type with it.
    public static func isBare(key: String, command: Bool, option: Bool, control: Bool, shift: Bool) -> Bool {
        !command && !option && !control && (!shift || key == "/")
    }

    /// The jump keys of the Mac's text view (as the page: `j` your next, `k` your previous, `n` the next ask); nil for any other key.
    public static func jump(forKey key: String) -> ReaderJump? {
        switch key {
        case "j": return .nextMine
        case "k": return .previousMine
        case "n": return .nextAsk
        default: return nil
        }
    }
}
