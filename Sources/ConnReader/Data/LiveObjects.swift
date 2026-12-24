// What the native reader reads: the files the transcript reader writes for its lite page (setup/transcript-reader/README.md, "What a
// build writes"). `index.json` lists the conversations with a stamp each; `s/<id>.json` is one conversation; `n/<id>.json` is a long
// conversation's newest turns. The shapes are the reader builder's, so every field here is optional or has a default: a field the
// builder drops or adds never fails a decode. Foundation only: macOS and iOS.
import Foundation

/// A string the builder may write as a number (a stamp, an id): decoded as text either way.
struct LooseString: Decodable, Equatable {
    let value: String
    init(_ value: String) { self.value = value }
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let s = try? c.decode(String.self) { value = s }
        else if let i = try? c.decode(Int64.self) { value = String(i) }
        else if let d = try? c.decode(Double.self) { value = String(d) }
        else { value = "" }
    }
}

/// A number the builder may write as a number or a numeric string; anything else is nil. Never throws.
struct LooseInt: Decodable, Equatable {
    let value: Int?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let i = try? c.decode(Int.self) { value = i }
        else if let d = try? c.decode(Double.self), d.isFinite, abs(d) < 1e15 { value = Int(d) }
        else if let s = try? c.decode(String.self) { value = Int(s) }
        else { value = nil }
    }
}

/// A time the builder may write as a number or a numeric string; anything else is nil. Never throws.
struct LooseDouble: Decodable, Equatable {
    let value: Double?
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let d = try? c.decode(Double.self), d.isFinite { value = d }
        else if let s = try? c.decode(String.self), let d = Double(s), d.isFinite { value = d }
        else { value = nil }
    }
}

/// A flag the builder may write as a boolean or a number (nonzero is true); anything else is false. Never throws.
struct LooseBool: Decodable, Equatable {
    let value: Bool
    init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if let b = try? c.decode(Bool.self) { value = b }
        else if let i = try? c.decode(Int.self) { value = i != 0 }
        else { value = false }
    }
}

/// Stands for a field only its presence matters of (an object the native reader does not read inside). Never throws.
struct Present: Decodable, Equatable {
    init(from decoder: Decoder) throws {}
}

public struct LiveIndex: Decodable, Equatable {
    public struct Newest: Decodable, Equatable {
        public let object: String
        public let stamp: String
        public let from: Int
        enum CodingKeys: String, CodingKey { case object, stamp, from }
        public init(object: String, stamp: String, from: Int) { self.object = object; self.stamp = stamp; self.from = from }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            object = try c.decode(String.self, forKey: .object)
            stamp = (try? c.decode(LooseString.self, forKey: .stamp).value) ?? ""
            from = (try? c.decode(Int.self, forKey: .from)) ?? 0
        }
    }

    public struct Entry: Decodable, Equatable {
        public let id: String
        /// Every session id the conversation has had (a pane's sessions across `/clear`).
        public let ids: [String]
        /// The conversation's object, relative to the folder of `index.json` (`s/<id>.json`).
        public let object: String
        public let stamp: String
        /// The pane's label: the one a live pane runs the conversation in, or (the reader keeps it) the last one it was seen in after the pane closed.
        public let pane: String?
        /// A live pane runs the conversation now: true for a plain label and for a label record that says `live` (or says nothing); false for the record of a
        /// pane that has closed (`{label, live: false}`), which the page reads as not running (`pane.live`).
        public let paneLive: Bool
        public let turns: Int
        public let needs: Int
        public let last: Double
        public let newest: Newest?
        /// The machine a far conversation lives on (the id of a `machines` entry); nil for this machine's own. An object under `m/<machine>/` says it
        /// too, so a far text is never taken for this machine's, which would turn its actions on.
        public let machine: String?
        /// What the header's origin line says (slice Q4): the home the conversation is filed under, the folder it ran in (`where`), the Herdr
        /// session of its pane (`pane.herdr`), and whether it is a closed pane's conversation opened again (`reopened`).
        public let home: String?
        public let folder: String?
        public let herdr: String?
        public let reopened: Bool
        /// The agent's state in the pane record (`pane.status`): what another machine last said, for its conversations' rows.
        public let paneStatus: String?
        /// What the session runs (`runs_on`), for the message bar's chip (`SessionChip`); nil when the build read nothing.
        public let runsOn: RunsOn?
        /// The same `where` as `folder`, as the message bar reads it (slice Q7): "worker copy" for a worker's copy of a project, empty when it says nothing.
        public var place: String { folder ?? "" }

        enum CodingKeys: String, CodingKey { case id, ids, object, stamp, pane, turns, needs, last, newest, machine, home, folder = "where", reopened, runsOn = "runs_on" }
        public init(id: String, ids: [String] = [], object: String, stamp: String, pane: String? = nil, paneLive: Bool = true, turns: Int = 0, needs: Int = 0, last: Double = 0, newest: Newest? = nil, machine: String? = nil, home: String? = nil, folder: String? = nil, herdr: String? = nil, reopened: Bool = false, paneStatus: String? = nil, runsOn: RunsOn? = nil) {
            self.machine = machine.flatMap { ObjectPath.validMachine($0) ? $0 : nil }
            self.id = id; self.ids = ids; self.object = object; self.stamp = stamp; self.pane = pane; self.paneLive = paneLive; self.turns = turns; self.needs = needs; self.last = last; self.newest = newest
            self.home = home; self.folder = folder; self.herdr = herdr; self.reopened = reopened; self.paneStatus = paneStatus
            self.runsOn = runsOn
        }
        public init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            id = try c.decode(LooseString.self, forKey: .id).value
            ids = ((try? c.decode([LooseString].self, forKey: .ids)) ?? []).map(\.value)
            object = try c.decode(String.self, forKey: .object)
            stamp = (try? c.decode(LooseString.self, forKey: .stamp).value) ?? ""
            // The pane's label: a string, or the reader's label record ({ "label": ..., "live": ... }).
            var session: String?, state: String?
            if let p = try? c.decode(String.self, forKey: .pane) { pane = p; paneLive = true }
            else if let o = try? c.decode(PaneRecord.self, forKey: .pane) { pane = o.label?.value ?? o.name?.value ?? o.title?.value; paneLive = o.live?.value ?? true; session = o.herdr?.value; state = o.status?.value }
            else { pane = nil; paneLive = true }
            herdr = session
            paneStatus = state
            home = (try? c.decode(LooseString.self, forKey: .home))?.value
            folder = (try? c.decode(LooseString.self, forKey: .folder))?.value
            reopened = (try? c.decode(LooseBool.self, forKey: .reopened))?.value ?? false
            runsOn = try? c.decode(RunsOn.self, forKey: .runsOn)
            turns = (try? c.decode(Int.self, forKey: .turns)) ?? 0
            needs = (try? c.decode(Int.self, forKey: .needs)) ?? 0
            last = (try? c.decode(Double.self, forKey: .last)) ?? 0
            newest = try? c.decode(Newest.self, forKey: .newest)
            let said = (try? c.decode(String.self, forKey: .machine)).flatMap { ObjectPath.validMachine($0) ? $0 : nil }
            let under = ObjectPath.machine(of: object)
            // A machine's folder that names no machine, or two names for one conversation: the entry is left out, never taken for this machine's.
            if under == nil, object.hasPrefix("m/") { throw DecodingError.dataCorruptedError(forKey: .object, in: c, debugDescription: "a machine's folder that names no machine") }
            if let said, let under, said != under { throw DecodingError.dataCorruptedError(forKey: .machine, in: c, debugDescription: "the object is another machine's") }
            machine = under ?? said
        }

        /// What the build cache and the kept folds are filed under. A far conversation is filed under its machine too: the cache outlives an
        /// index, and two machines may one day list the same id. A local entry keeps its id, so nothing already cached is lost.
        public var cacheKey: String { filed(id) }
        /// `cacheKey`, then the keys of the ids the conversation had before a /clear.
        public var cacheKeys: [String] { [cacheKey] + ids.filter { $0 != id }.map(filed) }
        private func filed(_ id: String) -> String { machine.map { "\($0):\(id)" } ?? id }

        struct PaneRecord: Decodable { let label: LooseString?; let name: LooseString?; let title: LooseString?; let live: LooseBool?; let herdr: LooseString?; let status: LooseString? }

        /// Whether a session id (or its first 8 characters, as the reader's addresses allow) names this conversation.
        public func matches(session s: String) -> Bool {
            guard !s.isEmpty else { return false }
            if id == s || ids.contains(s) { return true }
            guard s.count == 8 else { return false }
            return id.hasPrefix(s) || ids.contains { $0.hasPrefix(s) }
        }
    }

    /// The build time, the page's own stamp.
    public let asOf: Double
    public let conversations: [Entry]
    /// The machines the index lists, this one first (the merged index only); empty when the block is missing.
    public let machines: [MachineStatus]
    /// The conversations' answer sheets by conversation id (slice D4): the `a/` object of each, its stamp and the picker's lines (`AnswerSheet.swift`).
    public let sheets: [String: SheetEntry]

    enum CodingKeys: String, CodingKey { case asOf = "as_of", conversations, machines, sheets }
    public init(asOf: Double, conversations: [Entry], machines: [MachineStatus] = [], sheets: [String: SheetEntry] = [:]) {
        self.asOf = asOf; self.conversations = conversations; self.machines = machines; self.sheets = sheets
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        asOf = (try? c.decode(Double.self, forKey: .asOf)) ?? 0
        // One entry that does not decode is left out, not the whole index.
        let raw = (try? c.decode([Lenient<Entry>].self, forKey: .conversations)) ?? []
        conversations = raw.compactMap(\.value)
        machines = ((try? c.decode([Lenient<MachineStatus>].self, forKey: .machines)) ?? []).compactMap(\.value)
        sheets = ((try? c.decode([String: Lenient<SheetEntry>].self, forKey: .sheets)) ?? [:]).compactMapValues(\.value)
    }

    public func entry(forSession s: String) -> Entry? { conversations.first { $0.matches(session: s) } }
}

/// Decodes a value, or nil when it does not decode, so one bad element never fails its array.
struct Lenient<T: Decodable>: Decodable {
    let value: T?
    init(from decoder: Decoder) throws { value = try? T(from: decoder) }
}

/// One tool step of a turn, as the reader's build writes it (`tool_steps.py`): what kind of call it was, its one-line summary, the file it
/// touched, whether it failed, the lines it added and removed, and how many of the turn's messages the agent wrote before it.
public struct TurnStep: Equatable, Sendable {
    public let kind: String
    public let summary: String
    public let path: String
    public let failed: Bool
    public let added: Int
    public let removed: Int
    public let notesBefore: Int
    // What the step's sheet shows (`prototype/steps.js`, `openStep` in the page): the command, the change as diff rows, what a failure kept of its
    // output, and what there is to fetch. None of these is in the turn's text, so none is in its hash: a running step's output growing rebuilds nothing.
    /// The command of a `ran` step, whole (`c`).
    public let command: String
    /// The change of an edit or a write as diff lines (`d`: "+" added, "-" removed, " " kept, "~" a gap), and whether the copy kept only its start (`x`).
    public let diff: String
    public let diffTruncated: Bool
    /// The last 400 characters of a failed step's output, kept with the step (`t`).
    public let failTail: String
    /// How many characters (`z`) and lines (`l`) the step's output has; `l` is 0 when none was recorded.
    public let outputChars: Int
    public let outputLines: Int
    /// The step touched a dotfile or a credential path: its output is never kept (`h`).
    public let unkept: Bool
    /// The output reads from its start, a JSON result (`of` is "json"), instead of from its end.
    public let outputFromStart: Bool
    /// When the step ran (`at`), and the tool's name (`n`).
    public let at: Double?
    public let tool: String

    public init(kind: String, summary: String = "", path: String = "", failed: Bool = false, added: Int = 0, removed: Int = 0, notesBefore: Int = 0,
                command: String = "", diff: String = "", diffTruncated: Bool = false, failTail: String = "", outputChars: Int = 0, outputLines: Int = 0,
                unkept: Bool = false, outputFromStart: Bool = false, at: Double? = nil, tool: String = "") {
        self.kind = kind; self.summary = summary; self.path = path; self.failed = failed; self.added = added; self.removed = removed; self.notesBefore = notesBefore
        self.command = command; self.diff = diff; self.diffTruncated = diffTruncated; self.failTail = failTail; self.outputChars = outputChars; self.outputLines = outputLines
        self.unkept = unkept; self.outputFromStart = outputFromStart; self.at = at; self.tool = tool
    }
}

/// One question of a reply's answer sheet, as the reader's build lists it on the turn (`sheet_cards`): the key, the question and the
/// recommended answer when the card names one.
public struct SheetCard: Equatable, Sendable {
    public let key: String
    public let question: String
    public let recommended: String
    public init(key: String, question: String = "", recommended: String = "") { self.key = key; self.question = question; self.recommended = recommended }
}

/// A task a turn is about (`tags`: the task's id and the reasons, `+` between them), with the title the conversation's leader record gives it.
public struct TaskTag: Equatable, Sendable {
    public let id: String
    public let title: String
    public let reasons: [String]
    public init(id: String, title: String = "", reasons: [String] = []) { self.id = id; self.title = title; self.reasons = reasons }
}

/// A file a conversation lists (the object's `documents` map, the lite record of `build_prototype.py`'s `lite_document`): never its text.
public struct DocumentRef: Equatable, Sendable {
    public let id: String
    public let name: String
    public let path: String
    public let dir: String
    /// How the file is named in a message or reply (a relative name or a path), when the builder resolved one.
    public let mention: String
    /// `` for a markdown file (opened through the Editor), else `html`, `image` and so on.
    public let kind: String
    public let size: Int
    public let mtime: Double
    /// Why a file of kind `note` is not shown (`secret`, `binary`, `big`); empty for any other.
    public let why: String
    public init(id: String, name: String = "", path: String = "", dir: String = "", mention: String = "", kind: String = "", size: Int = 0, mtime: Double = 0, why: String = "") {
        self.id = id; self.name = name; self.path = path; self.dir = dir; self.mention = mention; self.kind = kind; self.size = size; self.mtime = mtime; self.why = why
    }
}

/// A leader's conversation (a run in a Firstmate home) carries its home's tasks: the Tasks board's titles and states.
public struct Leader: Equatable, Sendable {
    public struct Task: Equatable, Sendable {
        public let title: String
        public let state: String
        /// How many more files of the task's folder the build left out of its list.
        public let more: Int
        public init(title: String = "", state: String = "", more: Int = 0) { self.title = title; self.state = state; self.more = more }
    }
    public let dir: String
    public let board: String
    public let tasks: [String: Task]
    public init(dir: String = "", board: String = "", tasks: [String: Task] = [:]) { self.dir = dir; self.board = board; self.tasks = tasks }
}

/// One turn as the reader shows it: your message, the reply's markdown, its tool steps and the messages the agent wrote between them,
/// and what the header says about it (the ask's state, the verdict, typed ask, reminders, stopped).
public struct Turn: Equatable, Sendable {
    /// The turn's stable id (`uid` in the object), which a message link names (`#s=<session>&m=<uid>`).
    public let uid: String
    /// Who began it: "You", a wake-up's task, a session event.
    public let who: String
    public let at: Double?
    public let message: String
    public let reply: String
    public let replyAt: Double?
    /// The tool steps in order (kind `ran`, `read`, `edited` ...).
    public let steps: [TurnStep]
    /// The calls of an older object that kept a count and no rows.
    public let tools: Int
    /// The messages the agent wrote on the way (the object's `narration`).
    public let notes: [String]
    /// The reply's word count: the reader's own (`reply_words`), or counted here.
    public let replyWords: Int
    /// `needs-you`, `no-action`, `none` or empty: the reader's verdict on the reply.
    public let verdict: String
    /// For a reply that asks: `open`, `settled` or `quiet`; empty when the object says nothing (read as open, as the page reads it).
    public let askState: String
    public let quietBy: String
    public let settledBy: String
    /// The reply was answered by a message further down.
    public let answeredBelow: Bool
    /// The reply carries a typed ask record.
    public let typedAsk: Bool
    /// The reply reminds you of open items.
    public let reminds: Bool
    public let stopped: Bool
    // What later slices read (the slice map's P0). Decoded and hashed here, read by no text yet.
    /// Who began the turn, the builder's word: `captain`, `firstmate`, `peer`, `wake`, or any other string; empty when the object says nothing.
    public let source: String
    /// The message's kind (`command` for a slash command, whose label starts with the command) and whether it was sent while the session was busy (`absorbed`): the
    /// page's "You ran /cmd" and "· sent while it was busy" (slice Q3).
    public let kind: String
    public let absorbed: Bool
    /// The builder's wake-up fold flag: a wake-up whose reply does not need you.
    public let folded: Bool
    /// The object's `repeat`: a doorbell for a Firstmate instruction that was already delivered, rung again. The page draws it as a divider line (slice Q6).
    public let repeated: Bool
    /// The 0-based lines of the reply that ask (`ask_lines`).
    public let askLines: [Int]
    /// The answer sheet's id (`<8 characters of the session>:<epoch>`) and its questions; `sheetCount` can be larger than `sheetCards.count` (the card list stops at 8).
    public let sheet: String
    public let sheetCards: [SheetCard]
    public let sheetCount: Int
    /// Keys the reply names, with the id of the turn that asked each (`key_links`).
    public let keyLinks: [String: String]
    /// The tasks the turn is about, the turn's row (`upkeep`, `none` or empty) and its task-mark prefix (`mk`).
    public let tags: [TaskTag]
    public let tagRow: String
    public let mark: String
    /// The files the reply names, and the files the message names, as the conversation lists them.
    public let documents: [DocumentRef]
    public let inputDocuments: [DocumentRef]
    /// What a Firstmate doorbell delivered (`delivered`) and whether it rings again for a message already shown (`repeat`). Only the search reads them (slice Q5 part B): no text is
    /// built from them, so neither is in the hash.
    public var delivered: [String] = []
    public var isRepeat = false
    /// The linked machine the turn's conversation lives on, nil for this machine's own. A turn with one draws only the buttons named for it
    /// (`FarRules.turnButtons`) and links only the files of that machine it lists (`PathLinks`), since anything else would act on this machine.
    /// Set where a listed conversation is read (`ReaderSource.conversation(of:)`).
    public var machine: String?

    /// The reply asks you something that is still open (the page's rule, `asks.js`: a needs-you verdict whose ask state is open or not given).
    public var needsYou: Bool { verdict == "needs-you" && (askState.isEmpty || askState == "open") }
    /// The kinds of the steps, in order.
    public var stepKinds: [String] { steps.map(\.kind) }

    public init(uid: String, who: String = "You", at: Double? = nil, message: String = "", reply: String = "", replyAt: Double? = nil, stepKinds: [String] = [], notes: [String] = [],
                needsYou: Bool = false, steps: [TurnStep] = [], tools: Int = 0, replyWords: Int? = nil, verdict: String = "", askState: String = "", quietBy: String = "", settledBy: String = "",
                answeredBelow: Bool = false, typedAsk: Bool = false, reminds: Bool = false, stopped: Bool = false,
                source: String = "", kind: String = "", absorbed: Bool = false, folded: Bool = false, repeated: Bool = false, askLines: [Int] = [], sheet: String = "", sheetCards: [SheetCard] = [], sheetCount: Int = 0,
                keyLinks: [String: String] = [:], tags: [TaskTag] = [], tagRow: String = "", mark: String = "", documents: [DocumentRef] = [], inputDocuments: [DocumentRef] = []) {
        self.uid = uid; self.who = who; self.at = at; self.message = message; self.reply = reply; self.replyAt = replyAt
        self.steps = steps.isEmpty ? stepKinds.map { TurnStep(kind: $0) } : steps
        self.tools = tools; self.notes = notes
        self.replyWords = replyWords ?? Turn.words(reply)
        self.verdict = verdict.isEmpty && needsYou ? "needs-you" : verdict
        self.askState = askState; self.quietBy = quietBy; self.settledBy = settledBy
        self.answeredBelow = answeredBelow; self.typedAsk = typedAsk; self.reminds = reminds; self.stopped = stopped
        self.source = source; self.kind = kind; self.absorbed = absorbed; self.folded = folded; self.repeated = repeated; self.askLines = askLines; self.sheet = sheet; self.sheetCards = sheetCards; self.sheetCount = sheetCount
        self.keyLinks = keyLinks; self.tags = tags; self.tagRow = tagRow; self.mark = mark; self.documents = documents; self.inputDocuments = inputDocuments
    }

    static func words(_ s: String) -> Int { s.split(whereSeparator: \.isWhitespace).count }

    /// FNV-1a over every field the text is built from, and the builder's version: a cached turn whose hash matches needs no rebuild.
    public var hash: UInt64 { hash(version: TurnTextMaker.version) }

    /// The hash as a builder of this version makes it (a turn cached by an earlier version has that version's).
    func hash(version: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        func mix(_ s: String) {
            for b in s.utf8 { h ^= UInt64(b); h = h &* 0x100000001b3 }
            h ^= 0xff; h = h &* 0x100000001b3
        }
        mix(uid); mix(who); mix(at.map { String($0) } ?? ""); mix(message); mix(reply); mix(replyAt.map { String($0) } ?? "")
        for k in steps { mix(k.kind); mix(k.summary); mix(k.path); mix(k.failed ? "f" : "-"); mix(String(k.added)); mix(String(k.removed)); mix(String(k.notesBefore)) }
        mix("|")
        mix(String(tools))
        for n in notes { mix(n) }
        mix(String(replyWords)); mix(verdict); mix(askState); mix(quietBy); mix(settledBy)
        mix((answeredBelow ? "1" : "0") + (typedAsk ? "1" : "0") + (reminds ? "1" : "0") + (stopped ? "1" : "0"))
        // The fields later slices read: every one a text can be built from. A file's size and time and a task's state are left out (no text shows them).
        mix(source); mix(kind); mix(absorbed ? "1" : "0"); mix(folded ? "1" : "0"); mix(repeated ? "1" : "0"); mix(askLines.map(String.init).joined(separator: ","))
        mix(sheet); mix(String(sheetCount)); for c in sheetCards { mix(c.key); mix(c.question); mix(c.recommended) }
        mix("k"); for k in keyLinks.keys.sorted() { mix(k); mix(keyLinks[k] ?? "") }
        mix("t"); for t in tags { mix(t.id); mix(t.title); mix(t.reasons.joined(separator: "+")) }
        mix(tagRow); mix(mark)
        // Only a far turn mixes it: a local turn's hash is what it was, so no cached turn of this machine is built again.
        if let machine { mix("m"); mix(machine) }
        func mixDocs(_ docs: [DocumentRef]) { mix("d"); for d in docs { mix(d.id); mix(d.name); mix(d.kind); mix(d.dir); mix(d.path); mix(d.mention) } }
        mixDocs(documents); mixDocs(inputDocuments)
        mix(version)
        // The header's times are drawn in the Mac's time zone: a cached turn from another zone is built again.
        mix(TimeZone.current.identifier)
        return h
    }
}

/// A conversation object (`s/<id>.json`) or a newest object (`n/<id>.json`), as turns.
public struct LiveConversation: Equatable, Sendable {
    public let id: String
    public let turns: [Turn]
    /// For a newest object: the number of the first turn it holds, and how many the conversation has. A whole object: 0 and its count.
    public let from: Int
    public let total: Int
    public var isWhole: Bool { from == 0 && total == turns.count }
    /// The files the object lists, by id (`documents`), and the leader's record when the conversation is a leader's (`leader`). Each turn carries its own files.
    public let documents: [String: DocumentRef]
    public let leader: Leader?
    /// The program that ran the conversation when it is not Claude (`copilot`). The object names it; the index does not.
    public let agent: String?
    /// The copy the reader's node kept from before, given because it could not ask the machine: it may be behind.
    public var isKeptCopy = false

    public init(id: String, turns: [Turn], from: Int = 0, total: Int? = nil, documents: [String: DocumentRef] = [:], leader: Leader? = nil, agent: String? = nil) {
        self.id = id; self.turns = turns; self.from = from; self.total = total ?? turns.count; self.documents = documents; self.leader = leader; self.agent = agent
    }

    struct Object: Decodable {
        let id: LooseString?
        let exchanges: [Lenient<Exchange>]?
        let from: Int?
        let total: Int?
        let documents: Lenient<[String: Lenient<Document>]>?
        let leader: Lenient<LeaderRecord>?
        let agent: Lenient<LooseString>?
    }

    /// A file of the object's `documents` map, read leniently (its text, `text`, is never decoded).
    struct Document: Decodable {
        let id: LooseString?
        let name: LooseString?
        let path: LooseString?
        let dir: LooseString?
        let mention: LooseString?
        let kind: LooseString?
        let size: LooseInt?
        let mtime: LooseDouble?
        let why: LooseString?
    }

    struct LeaderRecord: Decodable {
        struct TaskRecord: Decodable { let title: LooseString?; let state: LooseString?; let more: LooseInt? }
        let dir: LooseString?
        let board: LooseString?
        let tasks: Lenient<[String: Lenient<TaskRecord>]>?
    }

    /// A task tag, `[task id, reasons]` where the reasons are a string (`+` between them) or a list of strings; anything else is left out.
    struct RawTag: Decodable {
        let id: String
        let reasons: [String]
        init(from decoder: Decoder) throws {
            var c = try decoder.unkeyedContainer()
            guard let id = try? c.decode(LooseString.self).value, !id.isEmpty else { throw DecodeError.notAnObject }
            self.id = id
            if let s = try? c.decode(String.self) { reasons = s.split(separator: "+").map(String.init) }
            else if let a = try? c.decode([LooseString].self) { reasons = a.map(\.value).filter { !$0.isEmpty } }
            else { reasons = [] }
        }
    }

    struct RawCard: Decodable {
        let key: LooseString?
        let q: LooseString?
        let rec: LooseString?
    }

    struct Exchange: Decodable {
        let uid: String?
        let label: String?
        let input: String?
        let at: Double?
        let reply: String?
        let reply_at: Double?
        let narration: [String]?
        let steps: [Lenient<Step>]?
        let ask_state: String?
        // What the header and the folds need. Each is read leniently: a field of an odd type is left out, it never costs the turn.
        let tools: LooseInt?
        let reply_words: LooseInt?
        let verdict: LooseString?
        let quiet_by: LooseString?
        let settled_by: LooseString?
        let answered_below: LooseBool?
        let typed: Present?
        let reminder_lines: Lenient<[LooseInt]>?
        let stopped: LooseBool?
        // For the later slices (see `Turn`): each is read leniently, so a field of an odd shape is left out and the turn survives.
        let source: LooseString?
        let kind: LooseString?
        let absorbed: LooseBool?
        let folded: LooseBool?
        let `repeat`: LooseBool?
        let ask_lines: Lenient<[LooseInt]>?
        let sheet: LooseString?
        let sheet_cards: Lenient<[Lenient<RawCard>]>?
        let sheet_count: LooseInt?
        let key_links: Lenient<[String: LooseString]>?
        let tags: Lenient<[Lenient<RawTag>]>?
        let tag_row: LooseString?
        let mk: LooseString?
        let documents: Lenient<[LooseString]>?
        let input_documents: Lenient<[LooseString]>?
        let delivered: Lenient<[LooseString]>?
    }

    struct Step: Decodable {
        let k: String?
        let s: LooseString?
        let p: LooseString?
        let f: LooseBool?
        let a: LooseInt?
        let r: LooseInt?
        let o: LooseInt?
        let c: LooseString?
        let d: LooseString?
        let x: LooseBool?
        let t: LooseString?
        let z: LooseInt?
        let l: LooseInt?
        let h: LooseBool?
        let of: LooseString?
        let at: LooseDouble?
        let n: LooseString?
    }

    public enum DecodeError: Error, Equatable { case notAnObject }

    /// Decodes an object. A turn that does not decode is left out; a file that is not a conversation object throws. `machine` is the linked
    /// machine the conversation lives on, from its list entry: the object does not say. This is the one door another machine's object comes in
    /// by, so it is cleaned here: it keeps only the files whose id carries that machine (any other would be opened as this Mac's). Its answer
    /// sheet's fields are data about its own conversation and are kept: the sheet itself is read from that machine (`AnswerSheetModel`).
    public static func decode(_ data: Data, machine: String? = nil) throws -> LiveConversation {
        let o: Object
        do { o = try JSONDecoder().decode(Object.self, from: data) } catch { throw DecodeError.notAnObject }
        guard let raw = o.exchanges else { throw DecodeError.notAnObject }
        let from = max(0, o.from ?? 0)
        // The side data is resolved into each turn here, so a built turn needs no extra argument and its hash covers what its text depends on.
        var docs: [String: DocumentRef] = [:]
        for (key, l) in o.documents?.value ?? [:] {
            guard let d = l.value else { continue }
            let id = d.id?.value.isEmpty == false ? d.id!.value : key
            if let machine, DocBrowse.machine(ofID: id) != machine { continue }
            docs[key] = DocumentRef(id: id, name: d.name?.value ?? "", path: d.path?.value ?? "", dir: d.dir?.value ?? "", mention: d.mention?.value ?? "", kind: d.kind?.value ?? "",
                                    size: max(0, d.size?.value ?? 0), mtime: d.mtime?.value ?? 0, why: d.why?.value ?? "")
        }
        var leader: Leader?
        if let l = o.leader?.value {
            var tasks: [String: Leader.Task] = [:]
            for (id, t) in l.tasks?.value ?? [:] { tasks[id] = Leader.Task(title: t.value?.title?.value ?? "", state: t.value?.state?.value ?? "", more: max(0, t.value?.more?.value ?? 0)) }
            leader = Leader(dir: l.dir?.value ?? "", board: l.board?.value ?? "", tasks: tasks)
        }
        var turns: [Turn] = []
        turns.reserveCapacity(raw.count)
        for (i, l) in raw.enumerated() {
            guard let e = l.value else { continue }
            let steps = (e.steps ?? []).compactMap { $0.value }.map {
                TurnStep(kind: $0.k ?? "other", summary: $0.s?.value ?? "", path: $0.p?.value ?? "", failed: $0.f?.value ?? false, added: max(0, $0.a?.value ?? 0), removed: max(0, $0.r?.value ?? 0),
                         notesBefore: max(0, $0.o?.value ?? 0), command: $0.c?.value ?? "", diff: $0.d?.value ?? "", diffTruncated: $0.x?.value ?? false, failTail: $0.t?.value ?? "",
                         outputChars: max(0, $0.z?.value ?? 0), outputLines: max(0, $0.l?.value ?? 0), unkept: $0.h?.value ?? false, outputFromStart: $0.of?.value == "json",
                         at: $0.at?.value, tool: $0.n?.value ?? "")
            }
            var turn = Turn(uid: (e.uid?.isEmpty == false ? e.uid! : "turn-\(from + i)"), who: e.label ?? "You", at: e.at, message: e.input ?? "", reply: e.reply ?? "",
                              replyAt: e.reply_at, notes: e.narration ?? [], steps: steps, tools: max(0, e.tools?.value ?? 0), replyWords: e.reply_words?.value, verdict: e.verdict?.value ?? "",
                              askState: e.ask_state ?? "", quietBy: e.quiet_by?.value ?? "", settledBy: e.settled_by?.value ?? "", answeredBelow: e.answered_below?.value ?? false,
                              typedAsk: e.typed != nil, reminds: !(e.reminder_lines?.value ?? []).isEmpty, stopped: e.stopped?.value ?? false,
                              source: e.source?.value ?? "", kind: e.kind?.value ?? "", absorbed: e.absorbed?.value ?? false, folded: e.folded?.value ?? false, repeated: e.`repeat`?.value ?? false, askLines: (e.ask_lines?.value ?? []).compactMap(\.value).filter { $0 >= 0 },
                              sheet: e.sheet?.value ?? "",
                              sheetCards: (e.sheet_cards?.value ?? []).compactMap { $0.value }.compactMap { c in
                                  guard let k = c.key?.value, !k.isEmpty else { return nil }
                                  return SheetCard(key: k, question: c.q?.value ?? "", recommended: c.rec?.value ?? "")
                              },
                              sheetCount: max(0, e.sheet_count?.value ?? 0),
                              keyLinks: (e.key_links?.value ?? [:]).compactMapValues { $0.value.isEmpty ? nil : $0.value },
                              tags: (e.tags?.value ?? []).compactMap { $0.value }.map { TaskTag(id: $0.id, title: leader?.tasks[$0.id]?.title ?? "", reasons: $0.reasons) },
                              tagRow: e.tag_row?.value ?? "", mark: e.mk?.value ?? "",
                              documents: (e.documents?.value ?? []).compactMap { docs[$0.value] }, inputDocuments: (e.input_documents?.value ?? []).compactMap { docs[$0.value] })
            turn.delivered = (e.delivered?.value ?? []).map(\.value)
            turn.isRepeat = e.`repeat`?.value ?? false
            turn.machine = machine
            turns.append(turn)
        }
        return LiveConversation(id: o.id?.value ?? "", turns: turns, from: from, total: max(o.total ?? (from + turns.count), from + turns.count), documents: docs, leader: leader, agent: o.agent?.value?.value)
    }
}
