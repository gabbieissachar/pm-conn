// Where the marks are read from and written to (slice C3). The real one is the reader's own routes (`pins`, `hidden`, `reply-queue`) through W's
// client: a GET with the page token through the model's route source, a POST through its writer, which is nil unless the writes setting is on.
// The stand-in is `FixtureMarks` (an in-memory port of the stores), which a fixture launch, the iPhone app and the tests use, so no check ever
// calls a write route of the real reader. Foundation only: macOS and iOS.
import Foundation

public protocol MarksBackend: Sendable {
    /// The body of a read of one kind's list (`{ status, rev, <list> }`).
    func read(_ kind: MarkKind) async throws -> Data
    /// Sends one change and returns the body the reader answered with (the new list, and `added`, `removed`, `cleared` or `restored` for the queue).
    /// Throws `ReaderWriteError`.
    func write(_ kind: MarkKind, _ body: [String: Any]) async throws -> Data
    /// The body of a read of the stars (`{ status, rev, stars }`), other machines' among them, each with its `machine`.
    func stars() async throws -> Data
}

extension MarksBackend {
    /// A stand-in that keeps no star.
    public func stars() async throws -> Data { throw MarksError.noRoutes }
}

/// What a read or a write can fail with that no reader error already says.
public enum MarksError: Error, Equatable, CustomStringConvertible {
    /// The model's source reads files only (a folder), so there is no route to ask.
    case noRoutes
    /// The reader answered with something that is not that store's list.
    case notAList

    public var description: String {
        switch self {
        case .noRoutes: return "This reader does not offer the marks."
        case .notAList: return "The reader's answer was not a list of marks."
        }
    }
}

/// The real thing: the route source reads, the writer writes. Either may be missing (a folder source has no routes; the writes setting is off).
struct LiveMarksBackend: MarksBackend {
    let reader: ReaderRouteSource?
    let writer: ReaderWriter?

    /// How long a change kept on another machine waits for its answer: this Mac's node itself waits up to 30 s for that one's.
    static let farWait: TimeInterval = 45

    func read(_ kind: MarkKind) async throws -> Data {
        guard let reader else { throw MarksError.noRoutes }
        return try await reader.route(ReaderRoutePath.prefix + kind.route)
    }

    func write(_ kind: MarkKind, _ body: [String: Any]) async throws -> Data {
        guard let writer else { throw ReaderWriteError.writesOff }
        return try await writer.post(kind.route, json: body, timeout: body["machine"] == nil ? nil : Self.farWait).body
    }

    func stars() async throws -> Data {
        guard let reader else { throw MarksError.noRoutes }
        return try await reader.route(ReaderRoutePath.prefix + "stars")
    }
}
