// The names for the @ list: the registered sessions, fleet roles and live agent tabs, read from the reader's own route (`GET registered-sessions`, a read:
// no write setting is needed, but the list is only offered where the bar can send). The answer is `{available, sessions[{name, harness, live,
// pending}], reason?, reading?, loading?}`: `loading` means the reader has no list yet (it is waiting for fm-session) and `reading` that it is reading
// newer names behind the one it gives. Names are held in memory only, never stored and never shown anywhere but the list. Foundation only.
import Foundation

public struct RegisteredAnswer: Equatable, Sendable {
    public var sessions: [MentionSession]
    /// False when the registry could not be read; `reason` says why.
    public var available: Bool
    public var reason: String
    public var reading: Bool
    public var loading: Bool
    public init(sessions: [MentionSession] = [], available: Bool = true, reason: String = "", reading: Bool = false, loading: Bool = false) {
        self.sessions = sessions; self.available = available; self.reason = reason; self.reading = reading; self.loading = loading
    }

    /// The answer in a route's JSON body, or nil when it is not an object.
    public static func parse(_ data: Data) -> RegisteredAnswer? {
        guard let o = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return RegisteredAnswer(sessions: Mention.sessions(from: o["sessions"]), available: (o["available"] as? Bool) != false,
                                reason: String(((o["reason"] as? String) ?? "").prefix(300)), reading: (o["reading"] as? Bool) == true, loading: (o["loading"] as? Bool) == true)
    }
}

public protocol RegisteredSessionsSource: Sendable {
    func read() async throws -> RegisteredAnswer
}

public struct ReaderRegisteredSessions: RegisteredSessionsSource {
    public static let path = "/api/transcript-reader/registered-sessions"
    public let routes: ReaderRouteSource
    public init(routes: ReaderRouteSource) { self.routes = routes }
    public func read() async throws -> RegisteredAnswer {
        guard let a = RegisteredAnswer.parse(try await routes.route(Self.path)) else { throw ReaderSourceError.badPath(Self.path) }
        return a
    }
}

/// A source that answers from a closure: a fixture launch, the iPhone check and the tests use it, so no check asks the real reader.
public actor FixtureRegisteredSessions: RegisteredSessionsSource {
    public private(set) var reads = 0
    private let answer: @Sendable (Int) throws -> RegisteredAnswer
    public init(answer: @escaping @Sendable (Int) throws -> RegisteredAnswer) { self.answer = answer }
    public init(_ sessions: [MentionSession]) { self.answer = { _ in RegisteredAnswer(sessions: sessions) } }
    public func read() async throws -> RegisteredAnswer {
        reads += 1
        return try answer(reads)
    }
}
