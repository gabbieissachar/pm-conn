// What the answer sheet reads (slice D4, ROADMAP N138): the conversation's `a/<id>.json`, which the reader writes for its lite page (`build_prototype.py`
// `session_sheet`, `build_questionnaire.py`): `{ "questionnaires": [ ... ] }`, one for each reply of the conversation that asks keyed questions. The shapes
// are the builder's, so every field is optional or has a default and a field the builder adds never fails a decode; one questionnaire that does not decode
// is left out, not the file. Foundation only: macOS and iOS.
import Foundation

/// One choice of a card.
public struct SheetOption: Equatable, Sendable {
    public let value: String
    public let note: String
    public let recommended: Bool
    public init(value: String, note: String = "", recommended: Bool = false) { self.value = value; self.note = note; self.recommended = recommended }
}

/// One question of a sheet, as the builder's reading of the reply gives it (`build_questionnaire.table_card`), with what a typed ask adds.
public struct AnswerCard: Equatable, Sendable {
    /// A typed ask's gate: the backlog's task that holds the call, and its state (`open`, `stale`, `closed`, `unknown`).
    public struct Gate: Equatable, Sendable {
        public let task: String
        public let mode: String
        public let state: String
        public let reason: String
        public init(task: String, mode: String = "done", state: String = "unknown", reason: String = "") { self.task = task; self.mode = mode; self.state = state; self.reason = reason }
    }
    /// An answer given in chat that a typed ask's record has not been told.
    public struct Chat: Equatable, Sendable {
        public let value: String
        public init(value: String) { self.value = value }
    }

    public let key: String
    public let question: String
    /// The cards this one depends on, as the reply wrote them (`A1, B2` or `none`).
    public let depends: String
    public let recommended: String
    public let options: [SheetOption]
    /// The index of the card's review group in `AnswerSheet.groups`, when the reply is written in groups.
    public let group: Int?
    public let gate: Gate?
    public let chat: Chat?

    public init(key: String, question: String = "", depends: String = "", recommended: String = "", options: [SheetOption] = [], group: Int? = nil, gate: Gate? = nil, chat: Chat? = nil) {
        self.key = key; self.question = question; self.depends = depends; self.recommended = recommended; self.options = options; self.group = group; self.gate = gate; self.chat = chat
    }
}

/// A review group of a reply written in groups: its label, title and the lead-in above its cards.
public struct SheetGroup: Equatable, Sendable {
    public let label: String
    public let title: String
    public let text: String
    public init(label: String, title: String = "", text: String = "") { self.label = label; self.title = title; self.text = text }
}

/// A call the log already answers: what was sent and how the builder read it.
public struct ResolvedCall: Equatable, Sendable {
    public let key: String
    public let submitted: String
    public let decision: String
    public init(key: String, submitted: String = "", decision: String = "") { self.key = key; self.submitted = submitted; self.decision = decision }
}

/// A call that opens after other answers.
public struct LockedCall: Equatable, Sendable {
    public let key: String
    public let text: String
    public init(key: String, text: String = "") { self.key = key; self.text = text }
}

/// What a typed ask (a record Firstmate's captain-ask command wrote) adds to a sheet: where it came from and how it was checked.
public struct TypedAsk: Equatable, Sendable {
    public struct Writer: Equatable, Sendable {
        public let role: String
        public let session: String
        public let task: String
        public let captainDriven: Bool
        public init(role: String = "", session: String = "", task: String = "", captainDriven: Bool = false) { self.role = role; self.session = session; self.task = task; self.captainDriven = captainDriven }
    }
    public struct Closed: Equatable, Sendable {
        public let key: String
        public let state: String
        public init(key: String, state: String = "") { self.key = key; self.state = state }
    }

    public let sha: String
    public let kind: String
    public let home: String
    public let createdAt: Double?
    public let writer: Writer
    /// The record's three checks: linked to its turn, file unmodified, written by this conversation.
    public let linked: Bool
    public let unmodified: Bool
    public let writtenHere: Bool
    /// The keys answered in chat that the record was not told, and those of them over an hour old.
    public let chat: [String]
    public let lag: [String]
    /// The cards that will not be asked any more.
    public let closed: [Closed]

    public init(sha: String = "", kind: String = "decision", home: String = "", createdAt: Double? = nil, writer: Writer = Writer(), linked: Bool = false, unmodified: Bool = false, writtenHere: Bool = false,
                chat: [String] = [], lag: [String] = [], closed: [Closed] = []) {
        self.sha = sha; self.kind = kind; self.home = home; self.createdAt = createdAt; self.writer = writer; self.linked = linked; self.unmodified = unmodified; self.writtenHere = writtenHere
        self.chat = chat; self.lag = lag; self.closed = closed
    }
}

/// One answer sheet: the page's questionnaire.
public struct AnswerSheet: Equatable, Sendable, Identifiable {
    public let title: String
    /// The reply's own words above the cards, as markdown.
    public let intro: String
    public let cards: [AnswerCard]
    public let groups: [SheetGroup]
    public let resolved: [ResolvedCall]
    public let locked: [LockedCall]
    /// The keys the reply lets you correct (answered already, named in its reply line).
    public let corrections: [String]
    public let leftOut: [String]
    /// The pane's newest session id, which the answers are sent to. For another machine's sheet the reader sets it to the conversation the
    /// sheet was read for, whatever the file says.
    public var session: String
    /// The linked machine the sheet's conversation lives on, nil for this Mac's. The file does not say: the reader sets it from the list entry.
    public var machine: String? = nil
    /// When the reply was written (seconds since the epoch).
    public let at: Double
    /// The reply the sheet was made from, as markdown.
    public let reply: String
    /// The keyed answers the session already holds (a message you wrote after the reply), and when.
    public let sent: [String: String]
    public let sentAt: Double?
    /// A questionnaire from before a `/clear` (the session it was asked in) or from before a compaction, and the log that holds it.
    public let fromSession: String
    public let log: String
    public let compactedAway: Bool
    public let typed: TypedAsk?

    public init(title: String = "", intro: String = "", cards: [AnswerCard] = [], groups: [SheetGroup] = [], resolved: [ResolvedCall] = [], locked: [LockedCall] = [], corrections: [String] = [],
                leftOut: [String] = [], session: String = "", at: Double = 0, reply: String = "", sent: [String: String] = [:], sentAt: Double? = nil,
                fromSession: String = "", log: String = "", compactedAway: Bool = false, typed: TypedAsk? = nil) {
        self.title = title; self.intro = intro; self.cards = cards; self.groups = groups; self.resolved = resolved; self.locked = locked; self.corrections = corrections
        self.leftOut = leftOut; self.session = session; self.at = at; self.reply = reply; self.sent = sent; self.sentAt = sentAt
        self.fromSession = fromSession; self.log = log; self.compactedAway = compactedAway; self.typed = typed
    }

    /// JavaScript's `Math.round` (halves go up), which the page keys a sheet by.
    /// A time past a quadrillion seconds is no time: it is 0, as `LooseInt` reads such a number as none, so a damaged file cannot crash the app.
    static func jsRound(_ x: Double) -> Int { abs(x) < 1e15 ? Int((x + 0.5).rounded(.down)) : 0 }

    /// The sheet's id in a reply's link: `<8 characters of the session>:<epoch>` (the page's `#q=`, and the id of a turn's `sheet`).
    public var id: String { "\(session.prefix(8)):\(Self.jsRound(at))" }

    /// What the page keeps the picks under (`tr-q:<session>:<time>`), with the machine for another machine's sheet: one session id on two
    /// machines is two sheets.
    public var storeKey: String { "tr-q:\(machine.map { "m/\($0):" } ?? "")\(session):\(Self.jsRound(at))" }

    public enum DecodeError: Error, Equatable { case notAnObject }

    /// The sheets of one `a/<id>.json`, in the file's order (oldest first). A questionnaire that does not decode is left out; a file that is not
    /// an object throws, and one with no list gives none.
    public static func decodeAll(_ data: Data) throws -> [AnswerSheet] {
        let file: File
        do { file = try JSONDecoder().decode(File.self, from: data) } catch { throw DecodeError.notAnObject }
        return (file.questionnaires?.value ?? []).compactMap { $0.value }.map { $0.sheet }
    }

    // MARK: The builder's shapes, read leniently

    struct File: Decodable {
        let questionnaires: Lenient<[Lenient<Raw>]>?
    }

    struct RawOption: Decodable {
        let value: LooseString?
        let note: LooseString?
        let recommended: LooseBool?
    }

    struct RawCard: Decodable {
        struct Gate: Decodable {
            let task: LooseString?
            let mode: LooseString?
            let state: LooseString?
            let reason: LooseString?
        }
        struct Typed: Decodable {
            let gate: Lenient<Gate>?
            let chat: Lenient<RawChat>?
        }
        struct RawChat: Decodable { let value: LooseString? }
        let key: LooseString?
        let question: LooseString?
        let depends: LooseString?
        let recommended: LooseString?
        let options: Lenient<[Lenient<RawOption>]>?
        let group: LooseInt?
        let typed: Lenient<Typed>?
    }

    struct RawGroup: Decodable { let label: LooseString?; let title: LooseString?; let text: LooseString? }
    struct RawResolved: Decodable { let key: LooseString?; let submitted: LooseString?; let decision: LooseString? }
    struct RawLocked: Decodable { let key: LooseString?; let text: LooseString? }

    struct RawTyped: Decodable {
        struct Writer: Decodable { let role: LooseString?; let session: LooseString?; let task: LooseString?; let captain_driven: LooseBool? }
        struct Checks: Decodable { let linked: LooseBool?; let unmodified: LooseBool?; let writer: LooseBool? }
        struct Closed: Decodable { let key: LooseString?; let state: LooseString? }
        let sha: LooseString?
        let kind: LooseString?
        let home: LooseString?
        let created_at: LooseDouble?
        let writer: Lenient<Writer>?
        let checks: Lenient<Checks>?
        let chat: Lenient<[LooseString]>?
        let lag: Lenient<[LooseString]>?
        let closed: Lenient<[Lenient<Closed>]>?
    }

    struct Raw: Decodable {
        let title: LooseString?
        let intro: LooseString?
        let cards: Lenient<[Lenient<RawCard>]>?
        let groups: Lenient<[Lenient<RawGroup>]>?
        let resolved: Lenient<[Lenient<RawResolved>]>?
        let locked: Lenient<[Lenient<RawLocked>]>?
        let corrections: Lenient<[LooseString]>?
        let left_out: Lenient<[LooseString]>?
        let session: LooseString?
        let at: LooseDouble?
        let reply: LooseString?
        let sent: Lenient<[String: LooseString]>?
        let sent_at: LooseDouble?
        let from_session: LooseString?
        let log: LooseString?
        let compacted_away: LooseBool?
        let typed: Lenient<RawTyped>?

        var sheet: AnswerSheet {
            let cards: [AnswerCard] = (self.cards?.value ?? []).compactMap { $0.value }.compactMap { c in
                guard let key = c.key?.value, !key.isEmpty else { return nil }
                let options = (c.options?.value ?? []).compactMap { $0.value }.compactMap { o -> SheetOption? in
                    guard let v = o.value?.value else { return nil }
                    return SheetOption(value: v, note: o.note?.value ?? "", recommended: o.recommended?.value ?? false)
                }
                let typed = c.typed?.value
                let gate = typed?.gate?.value.map { g in AnswerCard.Gate(task: g.task?.value ?? "", mode: g.mode?.value ?? "done", state: g.state?.value ?? "unknown", reason: g.reason?.value ?? "") }
                let chat = typed?.chat?.value.map { AnswerCard.Chat(value: $0.value?.value ?? "") }
                return AnswerCard(key: key, question: c.question?.value ?? "", depends: c.depends?.value ?? "", recommended: c.recommended?.value ?? "", options: options,
                                  group: c.group?.value.flatMap { $0 >= 0 ? $0 : nil }, gate: gate, chat: chat)
            }
            let typedAsk: TypedAsk? = typed?.value.map { t in
                let w = t.writer?.value
                return TypedAsk(sha: t.sha?.value ?? "", kind: t.kind?.value ?? "decision", home: t.home?.value ?? "", createdAt: t.created_at?.value,
                                writer: TypedAsk.Writer(role: w?.role?.value ?? "", session: w?.session?.value ?? "", task: w?.task?.value ?? "", captainDriven: w?.captain_driven?.value ?? false),
                                linked: t.checks?.value?.linked?.value ?? false, unmodified: t.checks?.value?.unmodified?.value ?? false, writtenHere: t.checks?.value?.writer?.value ?? false,
                                chat: (t.chat?.value ?? []).map(\.value), lag: (t.lag?.value ?? []).map(\.value),
                                closed: (t.closed?.value ?? []).compactMap { $0.value }.compactMap { c in c.key.map { TypedAsk.Closed(key: $0.value, state: c.state?.value ?? "") } })
            }
            return AnswerSheet(
                title: title?.value ?? "", intro: intro?.value ?? "", cards: cards,
                groups: (groups?.value ?? []).compactMap { $0.value }.map { SheetGroup(label: $0.label?.value ?? "", title: $0.title?.value ?? "", text: $0.text?.value ?? "") },
                resolved: (resolved?.value ?? []).compactMap { $0.value }.compactMap { r in r.key.map { ResolvedCall(key: $0.value, submitted: r.submitted?.value ?? "", decision: r.decision?.value ?? "") } },
                locked: (locked?.value ?? []).compactMap { $0.value }.compactMap { l in l.key.map { LockedCall(key: $0.value, text: l.text?.value ?? "") } },
                corrections: (corrections?.value ?? []).map(\.value).filter { !$0.isEmpty }, leftOut: (left_out?.value ?? []).map(\.value).filter { !$0.isEmpty },
                session: session?.value ?? "", at: at?.value ?? 0, reply: reply?.value ?? "", sent: (sent?.value ?? [:]).mapValues(\.value), sentAt: sent_at?.value,
                fromSession: from_session?.value ?? "", log: log?.value ?? "", compactedAway: compacted_away?.value ?? false, typed: typedAsk)
        }
    }
}

extension LiveIndex {
    /// A conversation's answer sheets as the index lists them (`sheets[<conversation id>]`): the object to read, and its stamp, which changes when a build wrote it
    /// again. (The entry also has the picker's lines, `list`; the sheet draws its picker from the object it reads, so they are not decoded.)
    public struct SheetEntry: Decodable, Equatable, Sendable {
        public let object: String
        public let stamp: String

        enum CodingKeys: String, CodingKey { case object, stamp }
        public init(object: String, stamp: String) { self.object = object; self.stamp = stamp }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            object = try c.decode(String.self, forKey: .object)
            stamp = (try? c.decode(LooseString.self, forKey: .stamp).value) ?? ""
        }
    }
}
