import Testing
import Foundation
@testable import ConnReader

/// A GET of any route of the reader's server through the native reader's connection (ROADMAP N132), against the stand-in
/// (`FakeReaderServer`, a loopback listener on a port the system picks, a token made at run time). Nothing is written and no real route is read.
@Suite("Native reader: reading any reader route", .serialized) struct ReaderRouteTests {
    static let open = "/api/transcript-reader/open-asks"

    /// A stand-in with no conversations: the folder is a name only, nothing is written there.
    func makeServer() async throws -> FakeReaderServer {
        try await FakeReaderServer.start(folder: FileManager.default.temporaryDirectory.appendingPathComponent("reader-route-\(UUID().uuidString)"))
    }

    @Test func aRouteIsReadWithTheTokenAndItsBodyIsReturned() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.routes[Self.open] = Data(#"{"status":"ok","asks":[]}"#.utf8)
        let source = HTTPReaderSource(base: server.base)
        let body = try await source.route(Self.open)
        #expect(String(decoding: body, as: UTF8.self) == #"{"status":"ok","asks":[]}"#)
        let reads = server.objectReads
        #expect(reads.count == 1 && reads[0].method == "GET" && reads[0].path == Self.open)
        #expect(reads[0].tokenOK && reads[0].status == 200 && reads[0].host == "127.0.0.1:\(server.port)")
        #expect(server.pageFetches == 1)
    }

    @Test func aQueryStringSurvives() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.routes["/api/transcript-reader/board"] = Data("{}".utf8)
        _ = try await HTTPReaderSource(base: server.base).route("/api/transcript-reader/board?session=ab-12&since=3%2C4")
        #expect(server.objectReads.first?.query == "session=ab-12&since=3%2C4")
    }

    @Test func aRefusedTokenIsRenewedOnceAfterAReaderRestart() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.routes[Self.open] = Data("{}".utf8)
        let source = HTTPReaderSource(base: server.base)
        _ = try await source.route(Self.open)
        server.restart()
        _ = try await source.route(Self.open)
        #expect(server.pageFetches == 2)
        #expect(server.objectReads.map(\.status) == [200, 403, 200])
    }

    @Test func aRouteTheReaderDoesNotHaveIsAStatusError() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        await #expect(throws: ReaderSourceError.status(404)) { _ = try await HTTPReaderSource(base: server.base).route("/api/transcript-reader/nothing") }
    }

    @Test func aPathThatIsNotAPlainReaderRouteIsRefusedBeforeAnyRequest() async throws {
        let server = try await makeServer()
        let elsewhere = try await makeServer()
        defer { server.stop(); elsewhere.stop() }
        let source = HTTPReaderSource(base: server.base)
        let hostile = [
            "/api/transcript-reader/../x", "/api/transcript-reader/a/../../b", "/etc/passwd", "api/transcript-reader/open-asks", "/api/transcript-readerx/open-asks",
            "//127.0.0.1:\(elsewhere.port)/api/transcript-reader/open-asks", "http://127.0.0.1:\(elsewhere.port)/api/transcript-reader/open-asks",
            "https://evil.example/api/transcript-reader/x", "/api/transcript-reader/", "/api/transcript-reader//x", "/api/transcript-reader/x#frag",
            "/api/transcript-reader/x y", "/api/transcript-reader/x?a=b c", "/api/transcript-reader/x?a=b#c", "", "/api/transcript-reader/open-asks\n",
            "/api/transcript-reader/%2e%2e/x", "/api/transcript-reader/x?a=\u{0}", "/api/transcript-reader/x?a=%zz", "/api/transcript-reader/x?a=%", "/api/transcript-reader/x?a=%4",
        ]
        for path in hostile {
            await #expect(throws: ReaderSourceError.badPath(path), "\(path.debugDescription)") { _ = try await source.route(path) }
        }
        #expect(server.seen.isEmpty, "no request, not even the page that holds the token")
        #expect(elsewhere.seen.isEmpty)
    }

    @Test func theAddressIsBuiltFromTheConnectionNotFromTheString() throws {
        let base = URL(string: "http://user:pw@localhost:8768/setup/transcript-reader/out/live/")!
        let url = try #require(ReaderRoutePath.url("/api/transcript-reader/pins?x=1", on: base))
        #expect(url.absoluteString == "http://localhost:8768/api/transcript-reader/pins?x=1", "no user info, the connection's own host and port")
        #expect(ReaderRoutePath.url("/api/transcript-reader/x?a=%2C%7e", on: base)?.absoluteString == "http://localhost:8768/api/transcript-reader/x?a=%2C%7e")
        #expect(ReaderRoutePath.url("/api/transcript-reader/stars", on: URL(string: "http://[::1]:8768/x/")!)?.absoluteString == "http://[::1]:8768/api/transcript-reader/stars")
    }

    @Test func aRouteOnAnotherAddressIsNeverAsked() async throws {
        let other = HTTPReaderSource(base: URL(string: "http://192.0.2.1:8768/setup/transcript-reader/out/live/")!)
        await #expect(throws: ReaderSourceError.notLoopback) { _ = try await other.route(Self.open) }
    }

    @Test func theSourceStillReadsItsFilesThroughTheSameConnection() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.routes[Self.open] = Data("{}".utf8)
        let connection = ReaderConnection(base: server.base)
        let source = HTTPReaderSource(connection: connection)
        _ = try await source.route(Self.open)
        _ = try await source.route(Self.open)
        #expect(server.pageFetches == 1, "the token is kept for every read")
        #expect(source.base == connection.base)
    }
}
