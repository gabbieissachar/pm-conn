// The session chip's words (parity row 83), a port of the page's `prototype/sessionchip.js`: what the session in the message bar's box runs, as the Claude
// account, the model and its effort, how full its context is and how often it was rolled over (the reader's README, "The session chip"). Whatever is not
// known is left out: never written as zero or guessed. `SessionChipTests` holds these to the page's own answers (`SessionChipParityData`), so a change to
// the page is made here too. Foundation only: macOS and iOS.
import Foundation

/// The index entry's `runs_on`: what the reader's build read from the session's log and from the Firstmate home that supervises it. A field that is
/// missing or of another kind is not known.
public struct RunsOn: Decodable, Equatable, Sendable {
    public var folder: String?
    public var model: String?
    public var effort: String?
    public var tokens: Int?
    /// A Claude session's share of its context, only ever the one its status line gave.
    public var percent: Int?
    /// The context window a Codex session's own log records.
    public var window: Int?
    public var rolls: Int?
    public var summaries: Int?

    public init(folder: String? = nil, model: String? = nil, effort: String? = nil, tokens: Int? = nil, percent: Int? = nil, window: Int? = nil, rolls: Int? = nil, summaries: Int? = nil) {
        self.folder = folder; self.model = model; self.effort = effort; self.tokens = tokens; self.percent = percent; self.window = window; self.rolls = rolls; self.summaries = summaries
    }

    enum CodingKeys: String, CodingKey { case folder, model, effort, tokens, percent, window, rolls, summaries }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func words(_ key: CodingKeys) -> String? { try? c.decode(String.self, forKey: key) }
        // The page's `count`: a whole number of 0 or more that JavaScript holds exactly.
        func count(_ key: CodingKeys) -> Int? {
            guard let d = try? c.decode(Double.self, forKey: key), d >= 0, d <= 9_007_199_254_740_991, d == d.rounded(.down) else { return nil }
            return Int(d)
        }
        self.init(folder: words(.folder), model: words(.model), effort: words(.effort), tokens: count(.tokens), percent: count(.percent), window: count(.window),
                  rolls: count(.rolls), summaries: count(.summaries))
    }
}

public enum SessionChip {
    static let lastSeen = "Last seen in the session log"

    /// What the chip and its card say.
    public struct Said: Equatable, Sendable {
        public var account: String
        public var folder: String
        public var model: String
        public var short: String
        public var modelId: String
        public var effort: String
        /// The chip's context: a percentage, else the tokens in use.
        public var context: String
        /// The card's context, with the tokens.
        public var contextText: String
        public var contextNote: String
        public var rolls: Int?
        public var summaries: Int?
        /// No pane runs the session: the chip is dimmed and dashed.
        public var dim: Bool
        public var source: String
    }

    /// The chip's own words: the account, the model in short and what follows them.
    public struct Parts: Equatable, Sendable {
        public var account: String
        public var model: String
        public var more: String
    }

    /// The account a config folder belongs to, named as Conn's usage list names it: the default `~/.claude` is "work", another folder is its suffix, and
    /// a second folder that would also read "work" says its folder.
    static func accountName(_ folder: String) -> String {
        if folder.isEmpty { return "" }
        if folder == "~/.claude" { return "work" }
        let base = folder.split(separator: "/").last.map(String.init) ?? ""
        let value = base.hasPrefix(".claude-") || base.hasPrefix(".claude_") ? String(base.dropFirst(8)) : base
        let name = value.allSatisfy { $0 == "-" } ? "account" : String(value.replacingOccurrences(of: "-", with: " ").prefix(24))
        return name == "work" ? "work (\(base))" : name
    }

    private static let families = ["opus": ("Opus", "opus"), "sonnet": ("Sonnet", "sonn"), "haiku": ("Haiku", "haiku"), "fable": ("Fable", "fable")]
    private static func pattern(_ p: String) -> NSRegularExpression { try! NSRegularExpression(pattern: p) }
    private static let claudeNow = pattern(#"^claude-(opus|sonnet|haiku|fable)-([0-9]{1,2})(?:-([0-9]{1,2}))?(?:-[0-9]{8})?(?:\[1m\])?\z"#)
    private static let claudeOld = pattern(#"^claude-([0-9])(?:-([0-9]))?-(opus|sonnet|haiku)(?:-[0-9]{8}|-latest)?\z"#)
    private static let codex = pattern(#"^gpt-([0-9]{1,2}(?:\.[0-9]{1,2})?)-(luna|sol|terra)\z"#)

    /// The groups of a match, "" for one that did not take part.
    private static func groups(_ expression: NSRegularExpression, _ id: String) -> [String]? {
        let text = id as NSString
        guard let m = expression.firstMatch(in: id, range: NSRange(location: 0, length: text.length)) else { return nil }
        return (1..<m.numberOfRanges).map { m.range(at: $0).location == NSNotFound ? "" : text.substring(with: m.range(at: $0)) }
    }

    /// A model id's name in full and in short. An id this does not know is shown as it is written.
    static func names(_ id: String) -> (full: String, short: String) {
        func claude(_ family: String, _ major: String, _ minor: String) -> (String, String) {
            let (full, short) = families[family]!
            let version = major + (minor.isEmpty ? "" : ".\(minor)")
            return ("\(full) \(version)", "\(short)\(version)")
        }
        if let g = groups(claudeNow, id) { return claude(g[0], g[1], g[2]) }
        if let g = groups(claudeOld, id) { return claude(g[2], g[0], g[1]) }
        if let g = groups(codex, id) { return ("GPT-\(g[0]) \(g[1].prefix(1).uppercased())\(g[1].dropFirst())", "\(g[1])\(g[0])") }
        return (id, id)
    }

    /// A count of tokens in short: 640, 186k, 1.3M. Halves round up, as the page's do.
    static func amount(_ n: Int) -> String {
        if n < 1000 { return String(n) }
        if n < 999_500 { return "\((n + 500) / 1000)k" }
        // JavaScript's `toFixed(1)` takes the nearest tenth of the number as it is held, and the larger of two as near. Only a quarter is held exactly
        // half way between two tenths, where `%.1f` would take the even one.
        let millions = Double(n) / 1e6
        var said = String(format: "%.1f", millions)
        if (millions * 4).rounded() == millions * 4, n % 500_000 != 0 { said = String(format: "%.1f", millions + 0.05) }
        return (said.hasSuffix(".0") ? String(said.dropLast(2)) : said) + "M"
    }

    /// What the chip and its card say, or nil when there is nothing to say. `runsOn` is the entry's, `folder` the config folder of the process in the live
    /// pane, `live` whether a pane runs the session now, `far` the other machine's name for a session of one.
    public static func view(runsOn: RunsOn?, folder: String = "", live: Bool = false, far: String = "") -> Said? {
        let running = live ? folder : ""
        let place = running.isEmpty ? runsOn?.folder ?? "" : running
        let id = runsOn?.model ?? ""
        if place.isEmpty && id.isEmpty { return nil }
        let effort = runsOn?.effort ?? ""
        let tokens = runsOn?.tokens ?? 0, window = runsOn?.window ?? 0
        let percent = runsOn?.percent
        let measured = place.isEmpty && percent == nil && tokens > 0 && window > 0 && tokens <= window
        let share = measured ? "\(Int((Double(tokens) / Double(window) * 100 + 0.5).rounded(.down)))%" : percent.map { "\($0)%" } ?? ""
        let used = tokens > 0 ? amount(tokens) + (measured ? " of \(amount(window))" : "") + " tokens" : ""
        var asOf = ["model"]
        if !effort.isEmpty { asOf.append("effort") }
        if !share.isEmpty || tokens > 0 { asOf.append("context") }
        let reply = id.isEmpty ? "" : asOf.count == 1 ? " The model is the one on its latest reply."
            : " Model\(asOf.count > 2 ? ", \(asOf[1]) and \(asOf[2])" : " and \(asOf[1])") are as of its latest reply."
        let source = !live ? lastSeen : !far.isEmpty ? "As \(far) reports it.\(reply)" : !folder.isEmpty ? "From the running process in the pane.\(reply)" : "From the session log.\(reply)"
        let name = names(id)
        return Said(account: accountName(place), folder: place, model: name.full, short: name.short, modelId: id, effort: effort,
                    context: share.isEmpty ? (tokens > 0 ? amount(tokens) : "") : share,
                    contextText: [share, used].filter { !$0.isEmpty }.joined(separator: " \u{00B7} "),
                    contextNote: measured ? "tokens over the window its log records" : share.isEmpty ? "" : "as Claude's status line shows it",
                    rolls: runsOn?.rolls, summaries: runsOn?.summaries, dim: !live, source: source)
    }

    /// What the chip itself shows: the account, the model in short, and after them effort, context and roll-overs. On a narrow row (a phone's width) the
    /// model and the context alone, or the account while no model is known.
    public static func parts(_ said: Said, narrow: Bool) -> Parts {
        if narrow { return Parts(account: said.model.isEmpty ? said.account : "", model: said.short, more: said.model.isEmpty ? "" : said.context) }
        let more = [said.effort, said.context, said.rolls.map { "\u{21BB} \($0)" } ?? ""].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
        return Parts(account: said.account, model: said.short, more: more)
    }

    /// The chip read aloud.
    public static func label(_ said: Said) -> String {
        var what: [String] = []
        if !said.account.isEmpty { what.append("account \(said.account)") }
        if !said.model.isEmpty { what.append("model \(said.model)") }
        if !said.effort.isEmpty { what.append("effort \(said.effort)") }
        if !said.context.isEmpty { what.append("context \(said.context)\(said.context.hasSuffix("%") ? "" : " tokens")") }
        if let rolls = said.rolls { what.append("\(rolls) roll-over\(rolls == 1 ? "" : "s")") }
        return "Session \(what.joined(separator: ", ")). \(said.dim ? lastSeen : "Show details")"
    }
}
