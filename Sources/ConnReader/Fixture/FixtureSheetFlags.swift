// The stand-in for the reader's marked replies (slice Q9 task 1): the list in memory, as `pinstore.js` keeps it, and a Re-render that only counts. A fixture
// launch, the iPhone app and the tests use it, so no check ever calls a write route of the real reader. Foundation only: macOS and iOS.
import Foundation

public actor FixtureSheetFlags: SheetFlagsBackend {
    private var flags: [[String: Any]] = []
    private var rev = 0
    /// Every change asked for, as sorted JSON (for a check).
    public private(set) var changes: [String] = []
    public private(set) var rerenders = 0
    public private(set) var reads = 0
    private var rerenderFailure: String?
    private let now: @Sendable () -> Double

    public init(now: @escaping @Sendable () -> Double = { Date().timeIntervalSince1970 }) { self.now = now }

    /// The next Re-renders answer with the reader's refusal.
    public func failRerender(_ message: String?) { rerenderFailure = message }

    public func read() async throws -> Data { reads += 1; return try answer() }

    public func change(_ body: [String: Any]) async throws -> Data {
        changes.append(String(decoding: try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys]), as: UTF8.self))
        let key = body["key"] as? String ?? ""
        let has = flags.contains { $0["key"] as? String == key }
        if body["op"] as? String == "unflag" {
            if has { flags.removeAll { $0["key"] as? String == key }; rev += 1 }
        } else if !has {
            var flag = body
            flag["op"] = nil
            flag["flagged"] = now()
            flags.append(flag)
            rev += 1
        }
        return try answer()
    }

    public func rerender() async throws {
        rerenders += 1
        if let why = rerenderFailure { throw ReaderWriteError.rejected(status: 500, code: "error", message: why) }
    }

    private func answer() throws -> Data { try JSONSerialization.data(withJSONObject: ["status": "ok", "rev": rev, "flags": flags]) }
}
