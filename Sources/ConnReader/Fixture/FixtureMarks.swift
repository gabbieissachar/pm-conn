// A stand-in for the reader's three mark stores (`pinstore.js` pins and hidden, `replyqueuestore.js`), in memory, for a fixture launch, the iPhone
// app and the tests: it answers the three reads and the three kinds of change by the stores' own rules, so the native reader's marks run with no
// network and no real write. The real stores are the oracle: `MarksStoreTests` replays a recording of their answers against this port. It does not
// port the queue's `import` operation (the page's one-time move of a browser's queue to the server; the native reader never sends one).
// A pin or a hidden part that names a `machine` is that machine's store's, apart from this one's, as the node forwards it. The stars are only
// listed, for a test that seeds them: a star is changed through the writer.
// Foundation only: macOS and iOS.
import Foundation

public actor FixtureMarks: MarksBackend {
    private var pins: [Mark]
    private var pinsRev: Int
    private var hidden: [Mark]
    private var hiddenRev: Int
    private var queues: [QueueEntry]
    private var queueRev: Int
    private let stars: [Star]?
    private let now: @Sendable () -> Double
    /// How many changes were sent, by kind (for a check: a store that saw one write per click).
    public private(set) var writes: [MarkKind: Int] = [:]

    /// `now` is the store's clock in milliseconds (the reader uses `Date.now()`).
    public init(pins: [Mark] = [], hidden: [Mark] = [], queues: [QueueEntry] = [], stars: [Star]? = nil, now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 * 1000 }) {
        self.pins = pins; self.hidden = hidden; self.queues = queues; self.stars = stars; self.now = now
        pinsRev = pins.isEmpty ? 0 : 1; hiddenRev = hidden.isEmpty ? 0 : 1; queueRev = queues.isEmpty ? 0 : 1
    }

    static let keepMs = 14.0 * 864e5
    static let maxItems = 200
    static let maxConversations = 100

    private static func rejected(_ message: String, status: Int = 400, code: String = "error") -> ReaderWriteError { .rejected(status: status, code: code, message: message) }
    private static func finite(_ v: Any?) -> Double? {
        guard let n = v as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(), n.doubleValue.isFinite else { return nil }
        return n.doubleValue
    }

    private static func json(_ o: [String: Any]) -> Data { (try? JSONSerialization.data(withJSONObject: o, options: [.sortedKeys])) ?? Data() }

    private static func markObject(_ m: Mark, stampField: String) -> [String: Any] {
        var o: [String: Any] = ["key": m.key, "conv": m.conv, "at": m.at, stampField: m.stamp]
        if let d = m.description, !d.isEmpty { o["description"] = d }
        if let machine = m.machine { o["machine"] = machine }
        return o
    }

    private static func queueObject(_ i: QueueItem) -> [String: Any] { ["key": i.key, "at": i.at, "queued": i.queued] }

    // MARK: Reading

    public func read(_ kind: MarkKind) async throws -> Data {
        // The real store prunes on its own read, and the revision moves when something went.
        if kind == .queue { pruned() }
        return Self.json(view(kind))
    }

    public func stars() async throws -> Data {
        guard let stars else { throw MarksError.noRoutes }
        return Self.json(["status": "ok", "rev": 1, "stars": stars.map { s in
            var o: [String: Any] = ["conv": s.conv, "starred": s.starred]
            if let machine = s.machine { o["machine"] = machine }
            return o
        }])
    }

    private func view(_ kind: MarkKind) -> [String: Any] {
        switch kind {
        case .pin: return ["status": "ok", "rev": pinsRev, "pins": pins.map { Self.markObject($0, stampField: "pinned") }]
        case .hide: return ["status": "ok", "rev": hiddenRev, "hidden": hidden.map { Self.markObject($0, stampField: "hidden") }]
        case .queue: return ["status": "ok", "rev": queueRev, "queues": queues.map { ["conv": $0.conv, "items": $0.items.map(Self.queueObject), "at": $0.at] as [String: Any] }]
        }
    }

    // MARK: Changing

    public func write(_ kind: MarkKind, _ body: [String: Any]) async throws -> Data {
        // Through JSON and back, as on the wire: numbers and strings are what the reader's handler would see.
        guard let wire = try? JSONSerialization.data(withJSONObject: body), let parsed = (try? JSONSerialization.jsonObject(with: wire)) as? [String: Any] else {
            throw Self.rejected("Invalid request.")
        }
        writes[kind, default: 0] += 1
        switch kind {
        case .pin: return Self.json(try changePins(parsed))
        case .hide: return Self.json(try changeHidden(parsed))
        case .queue: return Self.json(try changeQueue(parsed))
        }
    }

    private static func checkFields(_ body: [String: Any], allowed: [String]) throws {
        for name in body.keys where !allowed.contains(name) { throw rejected("Unknown field.") }
    }

    private static func checkMachine(_ body: [String: Any]) throws -> String? {
        guard let v = body["machine"] else { return nil }
        guard let machine = v as? String, ObjectPath.validMachine(machine) else { throw rejected("Unknown machine.") }
        return machine
    }

    private static func checkKey(_ body: [String: Any]) throws -> String {
        guard let key = body["key"] as? String, MarksStore.split(key) != nil else { throw rejected("Invalid message id.") }
        return key
    }

    /// `normalizedDescription` of the store: trimmed, spaces joined, at most 80 characters on one line; nil for none.
    private static func description(_ v: Any?, required: Bool) throws -> String? {
        let message = "Description must be one line and at most 80 characters."
        guard let v else { if required { throw rejected(message) }; return nil }
        guard let s = v as? String else { throw rejected(message) }
        let value = s.trimmingCharacters(in: .whitespacesAndNewlines).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if MarksStore.units(value) > MarksStore.maxDescription || s.contains("\n") || s.contains("\r") { throw rejected(message) }
        return value
    }

    private func changePins(_ body: [String: Any]) throws -> [String: Any] {
        let op = body["op"] as? String
        try Self.checkFields(body, allowed: (op == "pin" ? ["op", "key", "conv", "at", "description"] : op == "describe" ? ["op", "key", "description"] : ["op", "key"]) + ["machine"])
        guard op == "pin" || op == "unpin" || op == "describe" else { throw Self.rejected("Unknown operation.") }
        let key = try Self.checkKey(body), machine = try Self.checkMachine(body)
        func answer() -> [String: Any] { ["status": "ok", "rev": pinsRev, "pins": pins.map { Self.markObject($0, stampField: "pinned") }] }
        func mine(_ m: Mark) -> Bool { m.key == key && m.machine == machine }
        let has = pins.contains(where: mine)
        if op == "unpin" {
            guard has else { return answer() }
            pins.removeAll(where: mine); pinsRev += 1
            return answer()
        }
        if op == "describe" {
            let value = try Self.description(body["description"], required: true) ?? ""
            guard has, let at = pins.firstIndex(where: mine) else { return answer() }
            let c = pins[at]
            if (c.description ?? "") == value { return answer() }
            pins[at] = Mark(key: c.key, conv: c.conv, at: c.at, stamp: c.stamp, description: value.isEmpty ? nil : value, machine: c.machine)
            pinsRev += 1
            return answer()
        }
        guard let conv = body["conv"] as? String, MarksStore.validConv(conv) else { throw Self.rejected("Invalid conversation id.") }
        guard let at = Self.finite(body["at"]) else { throw Self.rejected("Invalid time.") }
        let value = try Self.description(body["description"], required: false)
        if has { return answer() }
        if pins.filter({ $0.machine == machine }).count >= MarksStore.maxPins { throw Self.rejected("Too many pins: unpin some first.", status: 409, code: "too_many") }
        var more = pins
        more.append(Mark(key: key, conv: conv, at: at, stamp: now() / 1000, description: (value ?? "").isEmpty ? nil : value, machine: machine))
        // Newest pinned first; a stable sort, so pins of one moment keep the order they were in.
        pins = more.enumerated().sorted { a, b in a.element.stamp != b.element.stamp ? a.element.stamp > b.element.stamp : a.offset < b.offset }.map(\.element)
        pinsRev += 1
        return answer()
    }

    private func changeHidden(_ body: [String: Any]) throws -> [String: Any] {
        let op = body["op"] as? String
        try Self.checkFields(body, allowed: (op == "hide" ? ["op", "key", "conv", "at"] : ["op", "key"]) + ["machine"])
        guard op == "hide" || op == "unhide" else { throw Self.rejected("Unknown operation.") }
        let key = try Self.checkKey(body), machine = try Self.checkMachine(body)
        func answer() -> [String: Any] { ["status": "ok", "rev": hiddenRev, "hidden": hidden.map { Self.markObject($0, stampField: "hidden") }] }
        func mine(_ m: Mark) -> Bool { m.key == key && m.machine == machine }
        let has = hidden.contains(where: mine)
        if op == "unhide" {
            guard has else { return answer() }
            hidden.removeAll(where: mine); hiddenRev += 1
            return answer()
        }
        guard let conv = body["conv"] as? String, MarksStore.validConv(conv) else { throw Self.rejected("Invalid conversation id.") }
        guard let at = Self.finite(body["at"]) else { throw Self.rejected("Invalid time.") }
        if has { return answer() }
        if hidden.filter({ $0.machine == machine }).count >= MarksStore.maxHidden { throw Self.rejected("Too many hidden messages: show some again first.", status: 409, code: "too_many") }
        hidden.append(Mark(key: key, conv: conv, at: at, stamp: now() / 1000, machine: machine))
        hiddenRev += 1
        return answer()
    }

    // MARK: The queue (`replyqueuestore.js`)

    private static func itemOrder(_ a: QueueItem, _ b: QueueItem) -> Bool { a.at != b.at ? a.at < b.at : a.queued != b.queued ? a.queued < b.queued : a.key < b.key }

    private static func validItem(_ i: QueueItem) -> Bool { MarksStore.split(i.key)?.part == .reply && i.at.isFinite && i.queued.isFinite }

    private func cleanItems(_ items: [QueueItem]) -> [QueueItem] {
        var seen: [String: QueueItem] = [:]
        for i in items where Self.validItem(i) && now() - i.queued < Self.keepMs {
            if let old = seen[i.key], old.queued <= i.queued { continue }
            seen[i.key] = i
        }
        return Array(seen.values.sorted(by: Self.itemOrder).prefix(Self.maxItems))
    }

    private func cleanQueues(_ list: [QueueEntry]) -> [QueueEntry] {
        var order: [String] = []
        var by: [String: (items: [QueueItem], at: Double)] = [:]
        for q in list where MarksStore.validConv(q.conv) && q.at.isFinite {
            let items = cleanItems(q.items)
            if items.isEmpty { continue }
            if let old = by[q.conv] { by[q.conv] = (cleanItems(old.items + items), max(old.at, q.at)) } else { by[q.conv] = (items, q.at); order.append(q.conv) }
        }
        let made = order.map { QueueEntry(conv: $0, items: by[$0]!.items, at: by[$0]!.at) }
        let sorted = made.sorted { a, b in a.at != b.at ? a.at < b.at : a.conv < b.conv }
        return Array(sorted.suffix(Self.maxConversations))
    }

    /// The queues with what has run out of its 14 days taken off, written (and the revision moved) only when something went.
    private func pruned() {
        let clean = cleanQueues(queues)
        if clean != queues { queues = clean; queueRev += 1 }
    }

    private func changeQueue(_ body: [String: Any]) throws -> [String: Any] {
        guard let op = body["op"] as? String else { throw Self.rejected("Invalid request.") }
        if op == "import" { throw Self.rejected("The stand-in does not take an import.") }
        guard let conv = body["conv"] as? String, MarksStore.validConv(conv) else { throw Self.rejected("Invalid conversation id.") }
        var ids: [String]
        if let raw = body["ids"] {
            guard let list = raw as? [Any], list.count >= 1, list.count <= 64, list.allSatisfy({ ($0 as? String).map(MarksStore.validConv) ?? false }) else { throw Self.rejected("Invalid conversation ids.") }
            ids = []
            for id in list.compactMap({ $0 as? String }) where !ids.contains(id) { ids.append(id) }
        } else { ids = [conv] }
        guard op == "add" || op == "remove" || op == "clear" || op == "restore" else { throw Self.rejected("Unknown operation.") }
        try Self.checkFields(body, allowed: op == "add" ? ["op", "conv", "ids", "key", "at", "queued"] : op == "remove" ? ["op", "conv", "ids", "key"] : op == "clear" ? ["op", "conv", "ids"] : ["op", "conv", "ids", "items"])

        pruned()
        func view() -> [String: Any] { self.view(.queue) }
        let found = queues.filter { ids.contains($0.conv) }
        let current = cleanItems(found.flatMap(\.items))
        let without = queues.filter { !ids.contains($0.conv) }
        var next = current.isEmpty ? without : without + [QueueEntry(conv: conv, items: current, at: found.map(\.at).max() ?? 0)]
        var extra: [String: Any] = [:]
        let key = body["key"] as? String
        switch op {
        case "add":
            guard let k = key, let p = MarksStore.split(k), p.part == .reply, let at = Self.finite(body["at"]) else { throw Self.rejected("Invalid reply.") }
            var queued = now()
            if let q = body["queued"] { guard let d = Self.finite(q) else { throw Self.rejected("Invalid queued time.") }; queued = d }
            if current.contains(where: { $0.key == k }) { return view() }
            if current.count >= Self.maxItems { throw Self.rejected("The queue holds \(Self.maxItems) replies already: mark some Done first.", status: 409, code: "too_many") }
            let item = QueueItem(key: k, at: at, queued: queued)
            next = without + [QueueEntry(conv: conv, items: cleanItems(current + [item]), at: now())]
            extra = ["added": Self.queueObject(item)]
        case "remove":
            guard let k = key, let p = MarksStore.split(k), p.part == .reply else { throw Self.rejected("Invalid reply.") }
            guard let removed = current.first(where: { $0.key == k }) else { return view() }
            let left = current.filter { $0.key != k }
            next = left.isEmpty ? without : without + [QueueEntry(conv: conv, items: left, at: now())]
            extra = ["removed": Self.queueObject(removed)]
        case "clear":
            if current.isEmpty { return view() }
            next = without
            extra = ["cleared": current.map(Self.queueObject)]
        default:
            guard let raw = body["items"] as? [Any] else { throw Self.rejected("Invalid replies.") }
            let incoming: [QueueItem] = raw.compactMap { r in
                guard let o = r as? [String: Any], let k = o["key"] as? String, let at = Self.finite(o["at"]), let q = Self.finite(o["queued"]) else { return nil }
                return QueueItem(key: k, at: at, queued: q)
            }
            let added = cleanItems(current + incoming)
            if added.count > Self.maxItems { throw Self.rejected("The queue holds \(Self.maxItems) replies already: mark some Done first.", status: 409, code: "too_many") }
            if added.count == current.count { return view() }
            next = without + [QueueEntry(conv: conv, items: added, at: now())]
            extra = ["restored": added.count - current.count]
        }
        queues = cleanQueues(next)
        queueRev += 1
        var out = view()
        for (k, v) in extra { out[k] = v }
        return out
    }
}
