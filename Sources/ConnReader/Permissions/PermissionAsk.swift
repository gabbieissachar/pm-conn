// A permission ask as the reader's server lists it (`GET /api/transcript-reader/permissions`, `permissions.js` `view`). The tool input is kept with its keys
// in the order they came and its values as written: the card lists them in that order and shows a value that is not a string as
// `JSON.stringify(value, null, 2)` would (`askFields`, `prototype/askcards.js`), and Foundation's dictionaries keep no order. Foundation only: macOS and iOS.
import Foundation

/// A JSON value: a string decoded and as written, any other scalar as written, an object's members in the order they came.
indirect enum PermissionValue: Equatable, Sendable {
    case string(String, raw: String)
    /// A number, `true`, `false` or `null`.
    case literal(String)
    case array([PermissionValue])
    case object([PermissionMember])

    var string: String? { if case .string(let s, _) = self { return s }; return nil }
    var number: Double? { if case .literal(let s) = self { return Double(s) }; return nil }
    var items: [PermissionValue]? { if case .array(let a) = self { return a }; return nil }
    var members: [PermissionMember]? { if case .object(let m) = self { return m }; return nil }
    /// The value under a key of an object: the last one given, as `JSON.parse` keeps it.
    subscript(_ key: String) -> PermissionValue? { members?.last { $0.key == key }?.value }

    /// The value as `JSON.stringify(value, null, 2)` writes it. A string and a scalar are what the server wrote, which is how it writes them.
    func pretty(_ depth: Int = 0) -> String {
        let pad = String(repeating: "  ", count: depth + 1), end = String(repeating: "  ", count: depth)
        switch self {
        case .string(_, let raw): return raw
        case .literal(let s): return s
        case .array(let a): return a.isEmpty ? "[]" : "[\n" + a.map { pad + $0.pretty(depth + 1) }.joined(separator: ",\n") + "\n" + end + "]"
        case .object(let m): return m.isEmpty ? "{}" : "{\n" + m.map { pad + $0.rawKey + ": " + $0.value.pretty(depth + 1) }.joined(separator: ",\n") + "\n" + end + "}"
        }
    }
}

struct PermissionMember: Equatable, Sendable {
    let key: String
    /// The key as written, quotes and all.
    let rawKey: String
    let value: PermissionValue
}

/// A small JSON reader that keeps what `JSONSerialization` drops: the order of an object's keys and each scalar as written.
struct PermissionJSON {
    struct Bad: Error {}
    static let maxDepth = 256
    private static let ends: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D, UInt8(ascii: ","), UInt8(ascii: "}"), UInt8(ascii: "]")]
    private let bytes: [UInt8]
    private var i = 0

    static func parse(_ data: Data) throws -> PermissionValue {
        var p = PermissionJSON(bytes: [UInt8](data))
        let v = try p.value(depth: 0)
        guard p.peek() == nil else { throw Bad() }
        return v
    }

    private mutating func peek() -> UInt8? {
        while i < bytes.count, bytes[i] == 0x20 || bytes[i] == 0x09 || bytes[i] == 0x0A || bytes[i] == 0x0D { i += 1 }
        return i < bytes.count ? bytes[i] : nil
    }

    private mutating func take(_ c: UInt8) throws {
        guard peek() == c else { throw Bad() }
        i += 1
    }

    private mutating func value(depth: Int) throws -> PermissionValue {
        guard depth <= Self.maxDepth, let c = peek() else { throw Bad() }
        switch c {
        case UInt8(ascii: "\""):
            let s = try string()
            return .string(s.decoded, raw: s.raw)
        case UInt8(ascii: "{"):
            i += 1
            var members: [PermissionMember] = []
            if peek() == UInt8(ascii: "}") { i += 1; return .object(members) }
            while true {
                guard peek() == UInt8(ascii: "\"") else { throw Bad() }
                let key = try string()
                try take(UInt8(ascii: ":"))
                let v = try value(depth: depth + 1)
                members.append(PermissionMember(key: key.decoded, rawKey: key.raw, value: v))
                if peek() == UInt8(ascii: ",") { i += 1; continue }
                try take(UInt8(ascii: "}"))
                return .object(members)
            }
        case UInt8(ascii: "["):
            i += 1
            var items: [PermissionValue] = []
            if peek() == UInt8(ascii: "]") { i += 1; return .array(items) }
            while true {
                items.append(try value(depth: depth + 1))
                if peek() == UInt8(ascii: ",") { i += 1; continue }
                try take(UInt8(ascii: "]"))
                return .array(items)
            }
        default:
            let start = i
            while i < bytes.count, !Self.ends.contains(bytes[i]) { i += 1 }
            let s = String(decoding: bytes[start..<i], as: UTF8.self)
            guard s == "true" || s == "false" || s == "null" || Double(s) != nil else { throw Bad() }
            return .literal(s)
        }
    }

    private mutating func string() throws -> (decoded: String, raw: String) {
        let start = i
        i += 1
        var escaped = false
        while i < bytes.count, bytes[i] != UInt8(ascii: "\"") {
            if bytes[i] == UInt8(ascii: "\\") { escaped = true; i += 1 }
            i += 1
        }
        guard i < bytes.count else { throw Bad() }
        i += 1
        let token = bytes[start..<i]
        let raw = String(decoding: token, as: UTF8.self)
        let inner = String(decoding: token.dropFirst().dropLast(), as: UTF8.self)
        guard escaped else { return (inner, raw) }
        // A half character written as an escape cannot be decoded: it is shown as written.
        let decoded = (try? JSONSerialization.jsonObject(with: Data(token), options: [.fragmentsAllowed])) as? String
        return (decoded ?? inner, raw)
    }
}

/// One ask: open while the hook of that Claude run waits, then a record of what happened.
struct PermissionAsk: Equatable, Sendable {
    var id: String
    var session: String
    var tool: String
    var input: [PermissionMember]
    var cwd: String
    var at: Double
    var state: String
    /// The digest of the tool and input the card shows: an answer names it, and the server refuses one that differs from the live ask.
    var digest: String
    var answeredAt: Double?
    var endedAt: Double?
    var suggestions: [String]
    /// The linked machine the ask is on; nil for this one.
    var machine: String?
    /// Part of another machine's ask cannot be shown here, so it cannot be allowed from here.
    var partial: Bool

    init?(_ v: PermissionValue) {
        guard let id = v["id"]?.string, !id.isEmpty, let session = v["session"]?.string, let state = v["state"]?.string else { return nil }
        self.id = id
        self.session = session
        self.state = state
        tool = v["tool"]?.string ?? ""
        input = v["input"]?.members ?? []
        cwd = v["cwd"]?.string ?? ""
        at = v["at"]?.number ?? 0
        digest = v["digest"]?.string ?? ""
        answeredAt = v["answered_at"]?.number
        endedAt = v["ended_at"]?.number
        suggestions = v["suggestions"]?.items?.compactMap(\.string) ?? []
        let far = v["machine"]?.string ?? ""
        machine = far.isEmpty ? nil : far
        partial = v["partial"] == .literal("true")
    }
}

/// The body of the list route.
struct PermissionList: Equatable, Sendable {
    var asks: [PermissionAsk] = []
    /// The reader lets this caller answer (`write`; false on the phone's address).
    var write = false

    /// Throws when the body is not such a list; one record that cannot be read is left out, not the list.
    static func parse(_ data: Data) throws -> PermissionList {
        let v = try PermissionJSON.parse(data)
        guard let items = v["asks"]?.items else { throw PermissionJSON.Bad() }
        return PermissionList(asks: items.compactMap(PermissionAsk.init), write: v["write"] == .literal("true"))
    }
}
