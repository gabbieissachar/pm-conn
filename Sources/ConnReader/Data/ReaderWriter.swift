// How the native reader writes through the reader's own POST routes (pins, stars, hidden turns, the read-later queue, task marks, photos,
// sends, sheet marks and Re-render), the way the reader's page does (ROADMAP N132; the owner's answer O1: allowed, behind a setting, on by default since E13). One client
// holds the reader's guard rules so no feature builds its own POST: the page token in `x-transcript-reader-token`, an `Origin` equal to the
// served origin (the guard refuses a POST with none, and URLSession sends none), `Content-Type: application/json`, a body of at most the
// route's cap, loopback only, no redirects. A POST is sent again only after the guard refused it (HTTP 403 and a new token): the guard
// refuses before any handler runs, so nothing happened. A handler's answer, a timeout and a dropped connection are never sent again, and the
// error says which it was, so a caller can say "not sent" or "may have been sent". Nothing here logs a body (a send's text is the owner's) or
// the token. Foundation only: macOS and iOS.
import Foundation

/// What a POST got back: the status (2xx) and the body, exactly as the reader sent them.
public struct ReaderReply: Sendable, Equatable {
    public let status: Int
    public let body: Data
    public init(status: Int, body: Data) { self.status = status; self.body = body }
    /// The body as a JSON object, or nil when it is not one.
    public var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
}

public enum ReaderWriteError: Error, Equatable, CustomStringConvertible {
    /// The writes setting is off, so the model holds no writer (a feature shows its control disabled).
    case writesOff
    /// The address is not a reader on this Mac: nothing is ever sent anywhere but loopback.
    case notLoopback
    /// The body is over the route's cap (`size` and `limit` in bytes); nothing was sent.
    case tooLarge(size: Int, limit: Int)
    /// The guard refused the POST (HTTP 403), also after one new token, or with a token that did not change. Nothing ran.
    case refused(Int)
    /// The request never reached the reader (a bad route name, a body that is not JSON, no connection, no usable token): nothing ran.
    case notSent(String)
    /// The request left and no answer came (a timeout, a dropped connection): the reader may have done it. Never sent again.
    case mayHaveRun(String)
    /// The reader's handler answered with an error (`code` and `message` as its body gives them): it ran and said no, or failed. Never sent again.
    case rejected(status: Int, code: String, message: String)

    /// Plain words for a person; never the token and never the body that was sent.
    public var plain: String {
        switch self {
        case .writesOff: return WritesWords.controlOff
        case .notLoopback: return "The native reader writes to a reader on this Mac only."
        case .tooLarge(let size, let limit): return "That is too large to send (\(size) bytes; the limit is \(limit))."
        case .refused(let c): return "The reader refused the request, HTTP \(c). Nothing was done."
        case .notSent(let why): return "Not sent: \(why)."
        case .mayHaveRun(let why): return "No answer from the reader (\(why)). It may have been done: check before trying again."
        case .rejected(let status, _, let message): return message.isEmpty ? "The reader said no, HTTP \(status)." : message
        }
    }

    public var description: String { "ReaderWriteError: " + plain }
}

public protocol ReaderWriter: Sendable {
    /// POST `<reader>/api/transcript-reader/<route>` with `json` as the body, waiting `timeout` seconds for the answer (nil: the writer's own
    /// wait, 15 s). Throws `ReaderWriteError`.
    func post(_ route: String, json: [String: Any], maxBytes: Int, timeout: TimeInterval?) async throws -> ReaderReply
}

extension ReaderWriter {
    /// The reader's own cap for a JSON route (`api.js` `MAX_BODY_BYTES`); the photo route takes about 16 MB and its caller says so.
    public static var defaultMaxBytes: Int { 16 * 1024 }
    /// A route that answers only after slow work of its own (the send route) names a longer `timeout`.
    public func post(_ route: String, json: [String: Any], timeout: TimeInterval? = nil) async throws -> ReaderReply {
        try await post(route, json: json, maxBytes: Self.defaultMaxBytes, timeout: timeout)
    }
    public func post(_ route: String, json: [String: Any], maxBytes: Int) async throws -> ReaderReply {
        try await post(route, json: json, maxBytes: maxBytes, timeout: nil)
    }
}

enum ReaderWriteRules {
    /// A route's name as the reader's table has them (`pins`, `reply-queue`, `board-mark`): lower case letters, digits and dashes.
    static func validRoute(_ r: String) -> Bool { r.range(of: "^[a-z][a-z0-9-]{0,40}\\z", options: .regularExpression) != nil }

    /// The body as bytes (sorted keys, so a test can compare them), checked against the cap before anything is sent.
    static func encode(_ json: [String: Any], route: String, maxBytes: Int) throws -> Data {
        guard validRoute(route) else { throw ReaderWriteError.notSent("a bad route name") }
        guard JSONSerialization.isValidJSONObject(json), let data = try? JSONSerialization.data(withJSONObject: json, options: [.sortedKeys, .withoutEscapingSlashes]) else {
            throw ReaderWriteError.notSent("the body is not JSON")
        }
        guard data.count <= maxBytes else { throw ReaderWriteError.tooLarge(size: data.count, limit: maxBytes) }
        return data
    }

    /// Whether the body of a 403 is the guard's refusal and not a handler's own: the guard answers `{ code: "refused" }` (or plain text, which no
    /// handler sends), a handler answers with its own code (`outside`, `secret`, `phone_read_only`).
    static func isGuardRefusal(_ body: Data) -> Bool {
        guard let o = (try? JSONSerialization.jsonObject(with: body.prefix(64 * 1024))) as? [String: Any] else { return true }
        return (o["code"] as? String).map { $0 == "refused" } ?? true
    }

    /// The reader's `{ status: "error", code, message }`, as far as it can be read.
    static func rejection(status: Int, body: Data) -> ReaderWriteError {
        let o = (try? JSONSerialization.jsonObject(with: body.prefix(64 * 1024))) as? [String: Any]
        let code = (o?["code"] as? String) ?? "error"
        let message = (o?["message"] as? String) ?? (o?["error"] as? String) ?? ""
        return .rejected(status: status, code: String(code.prefix(64)), message: String(message.prefix(300)))
    }
}

/// The reader's server, over the connection the reads share.
public struct HTTPReaderWriter: ReaderWriter {
    public let connection: ReaderConnection
    /// A test-only switch: leave the `Origin` header out, to show that the stand-in refuses what the reader's guard refuses.
    var omitsOrigin = false
    static let responseLimit = 1024 * 1024
    /// The wait for an answer when the caller names none (a test sets it shorter, to reach the timeout case).
    var timeout: TimeInterval = 15

    public init(connection: ReaderConnection) { self.connection = connection }

    /// URLSession failures that mean the request never reached the reader.
    private static let neverSent: Set<URLError.Code> = [.cannotConnectToHost, .cannotFindHost, .dnsLookupFailed, .notConnectedToInternet,
                                                        .secureConnectionFailed, .badURL, .unsupportedURL, .internationalRoamingOff]

    public func post(_ route: String, json: [String: Any], maxBytes: Int, timeout: TimeInterval?) async throws -> ReaderReply {
        let body = try ReaderWriteRules.encode(json, route: route, maxBytes: maxBytes)
        // The reader's guard serves plain http on a named port and writes its Origin with both: any other address is refused every time.
        guard connection.isLoopback, connection.base.scheme?.lowercased() == "http", connection.base.port != nil else { throw ReaderWriteError.notLoopback }
        guard let origin = connection.origin, var c = URLComponents(url: connection.base, resolvingAgainstBaseURL: false) else { throw ReaderWriteError.notLoopback }
        c.user = nil; c.password = nil; c.query = nil; c.fragment = nil
        c.path = ReaderRoutePath.prefix + route
        guard let url = c.url else { throw ReaderWriteError.notSent("a bad address") }
        let sendOrigin = !omitsOrigin, machines = ReaderRoutePath.mergedLists.contains(route)
        let wait = timeout ?? self.timeout
        let reply: (data: Data, status: Int)
        do {
            reply = try await connection.exchange(limit: Self.responseLimit, isGuardRefusal: ReaderWriteRules.isGuardRefusal) { token in
                var req = ReaderConnection.authorised(url, method: "POST", token: token, machines: machines)
                if sendOrigin { req.setValue(origin, forHTTPHeaderField: "Origin") }
                req.setValue("application/json", forHTTPHeaderField: "Content-Type")
                req.setValue("application/json", forHTTPHeaderField: "Accept")
                req.timeoutInterval = wait
                req.httpBody = body
                return req
            }
        } catch let f as ReaderConnection.RequestFailure {
            if let e = f.underlying as? URLError, Self.neverSent.contains(e.code) { throw ReaderWriteError.notSent("the reader could not be reached") }
            if let e = f.underlying as? URLError, e.code == .timedOut { throw ReaderWriteError.mayHaveRun("it took too long") }
            throw ReaderWriteError.mayHaveRun("the connection broke")
        } catch ReaderSourceError.notLoopback {
            throw ReaderWriteError.notLoopback
        } catch is URLError {
            // No connection to the page the token comes from: the POST was never made.
            throw ReaderWriteError.notSent("the reader could not be reached")
        } catch {
            // No usable token, or the page could not be read again after the guard refused the POST: nothing ran.
            throw ReaderWriteError.notSent("the reader's page could not give a token")
        }
        switch reply.status {
        case 200..<300: return ReaderReply(status: reply.status, body: reply.data)
        case 403 where ReaderWriteRules.isGuardRefusal(reply.data): throw ReaderWriteError.refused(403)
        default: throw ReaderWriteRules.rejection(status: reply.status, body: reply.data)
        }
    }
}

/// A writer that sends nothing: it records each call in memory and answers from a closure. A fixture launch, the iPhone app and the tests use it,
/// so a check never touches a network. It applies the same route and size rules as the real one.
public actor FixtureReaderWriter: ReaderWriter {
    public struct Call: Sendable, Equatable {
        public let route: String
        public let body: Data
        /// The body as a JSON object.
        public var json: [String: Any]? { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] }
    }

    public private(set) var calls: [Call] = []
    private let answer: @Sendable (String, [String: Any]) throws -> ReaderReply

    public init(answer: @escaping @Sendable (String, [String: Any]) throws -> ReaderReply = { _, _ in ReaderReply(status: 200, body: Data(#"{"status":"ok"}"#.utf8)) }) {
        self.answer = answer
    }

    public func post(_ route: String, json: [String: Any], maxBytes: Int, timeout: TimeInterval?) async throws -> ReaderReply {
        let body = try ReaderWriteRules.encode(json, route: route, maxBytes: maxBytes)
        calls.append(Call(route: route, body: body))
        return try answer(route, json)
    }
}
