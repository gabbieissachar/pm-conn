// A stand-in for the reader's permission asks (slice Q11): the list in memory, written as the server writes it, and the answers it was sent. A fixture
// launch, a check and the tests use it, so nothing is asked of a real reader and no real permission ask is ever answered. Every value is made up.
import Foundation

public actor FixturePermissions: PermissionBackend {
    public struct Ask: Sendable {
        public var id: String
        public var session: String
        public var tool: String
        /// The tool input as JSON text, its keys in the order given.
        public var input: String
        public var cwd: String
        public var at: Double
        public var state: String
        public var answeredAt: Double?
        public var suggestions: [String]
        public var machine: String?

        public init(id: String, session: String, tool: String = "Bash", input: String = #"{"command":"make test","description":"Run the tests"}"#,
                    cwd: String = "/work/catalog", at: Double, state: String = "open", answeredAt: Double? = nil, suggestions: [String] = [], machine: String? = nil) {
            self.id = id; self.session = session; self.tool = tool; self.input = input; self.cwd = cwd; self.at = at
            self.state = state; self.answeredAt = answeredAt; self.suggestions = suggestions; self.machine = machine
        }
    }

    public struct Answer: Equatable, Sendable {
        public let id: String
        public let shown: String
        public let decision: String
        public let machine: String?
    }

    private var asks: [Ask]
    private var write: Bool
    private var off = false
    private var refusal: ReaderWriteError?
    /// Every answer it was sent, refused ones too.
    public private(set) var answers: [Answer] = []
    public private(set) var reads = 0

    public init(_ asks: [Ask] = [], write: Bool = true) {
        self.asks = asks
        self.write = write
    }

    public func set(_ next: [Ask]) { asks = next }
    public func setWrite(_ next: Bool) { write = next }
    /// The reader has permission asks off: its routes answer 404.
    public func setOff(_ next: Bool) { off = next }
    /// The next answers are refused with this.
    public func refuse(with error: ReaderWriteError?) { refusal = error }
    /// The ask ended elsewhere (answered in the pane).
    public func end(_ id: String, state: String) {
        if let i = asks.firstIndex(where: { $0.id == id }) { asks[i].state = state }
    }

    public func list() async throws -> Data {
        reads += 1
        if off { throw ReaderSourceError.status(404) }
        let records = asks.map { a -> String in
            var fields = [
                "\"id\":\(Self.quoted(a.id))", "\"session\":\(Self.quoted(a.session))", "\"tool\":\(Self.quoted(a.tool))", "\"input\":\(a.input)",
                "\"cwd\":\(Self.quoted(a.cwd))", "\"at\":\(Int(a.at))", "\"state\":\(Self.quoted(a.state))", "\"digest\":\(Self.quoted("digest-" + a.id))",
                "\"answered_at\":\(a.answeredAt.map { String(Int($0)) } ?? "null")", "\"ended_at\":null",
                "\"suggestions\":[\(a.suggestions.map(Self.quoted).joined(separator: ","))]",
            ]
            if let machine = a.machine { fields.append("\"machine\":\(Self.quoted(machine))") }
            return "{\(fields.joined(separator: ","))}"
        }
        return Data("{\"status\":\"ok\",\"enabled\":true,\"write\":\(write),\"asks\":[\(records.joined(separator: ","))]}".utf8)
    }

    public func answer(id: String, shown: String, decision: String, machine: String?) async throws {
        answers.append(Answer(id: id, shown: shown, decision: decision, machine: machine))
        if let refusal { throw refusal }
        guard let i = asks.firstIndex(where: { $0.id == id }), asks[i].state == "open" else {
            throw ReaderWriteError.rejected(status: 409, code: "over", message: "That ask is already answered.")
        }
        asks[i].state = decision == "allow" ? "allowed" : "denied"
        asks[i].answeredAt = asks[i].at + 60
    }

    private static func quoted(_ s: String) -> String {
        let data = try? JSONSerialization.data(withJSONObject: s, options: [.fragmentsAllowed, .withoutEscapingSlashes])
        return data.map { String(decoding: $0, as: UTF8.self) } ?? "\"\""
    }
}

extension FakeReaderData {
    /// The made-up asks of a conversation: one that was allowed at `at - 600`, and one that waits.
    public static func permissionAsks(session: String, at: Double) -> [FixturePermissions.Ask] {
        [
            FixturePermissions.Ask(id: "p00000000a11e", session: session, tool: "Edit",
                                   input: #"{"file_path":"/work/catalog/src/loader.py","old_string":"rows = read()","new_string":"rows = read(limit=100)"}"#,
                                   at: at - 600, state: "allowed", answeredAt: at - 540),
            FixturePermissions.Ask(id: "p00000000b0b0", session: session, at: at, suggestions: ["allow make in this folder"]),
        ]
    }
}
