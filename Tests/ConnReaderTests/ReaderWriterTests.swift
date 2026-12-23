import Testing
import Foundation
@testable import ConnReader

/// The native reader's POST client (ROADMAP N132) against the stand-in, which refuses what the reader's guard refuses (the token, a loopback
/// Host, an `Origin` equal to its own origin, a JSON content type, Fetch-Metadata of same-origin or none, a body within the route's cap). No test
/// posts to the owner's reader: the stand-in listens on a port the system picks, and no file is written.
@Suite("Native reader: the writer", .serialized) struct ReaderWriterTests {
    static let secretText = "private words of the owner"

    func makeServer() async throws -> FakeReaderServer {
        try await FakeReaderServer.start(folder: FileManager.default.temporaryDirectory.appendingPathComponent("reader-writer-\(UUID().uuidString)"))
    }

    func writer(_ server: FakeReaderServer, omitOrigin: Bool = false) -> HTTPReaderWriter {
        var w = HTTPReaderWriter(connection: ReaderConnection(base: server.base))
        w.omitsOrigin = omitOrigin
        return w
    }

    // MARK: A good POST

    @Test func aPostCarriesTheTokenTheOriginTheHostAndAJSONBody() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let reply = try await writer(server).post("pins", json: ["op": "pin", "key": "t1", "conv": "abc-1", "at": 3])
        #expect(reply.status == 200 && reply.json?["status"] as? String == "ok")
        let post = try #require(server.posts.first)
        #expect(server.posts.count == 1 && post.path == "/api/transcript-reader/pins")
        #expect(post.tokenOK && post.originOK && post.origin == "http://127.0.0.1:\(server.port)")
        #expect(post.host == "127.0.0.1:\(server.port)" && post.contentType == "application/json" && post.status == 200)
        #expect(!post.fetchMetadata, "no Fetch-Metadata: the guard lets a client with none through")
        #expect(String(decoding: try #require(server.postBodies.first), as: UTF8.self) == #"{"at":3,"conv":"abc-1","key":"t1","op":"pin"}"#, "sorted keys")
        #expect(server.pageFetches == 1)
    }

    @Test func theOriginIsTheServedOriginForEveryLoopbackName() {
        for (base, origin) in [("http://localhost:8768/x/", "http://localhost:8768"), ("http://127.0.0.1:1234/x/", "http://127.0.0.1:1234"),
                               ("http://[::1]:8768/x/", "http://[::1]:8768"), ("HTTP://LocalHost:8768/x/", "http://localhost:8768")] {
            #expect(ReaderConnection(base: URL(string: base)!).origin == origin, "\(base)")
        }
    }

    @Test func theReplyIsTheReadersAnswerAsItCame() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.answerPost("reply-queue", status: 200, body: #"{"status":"ok","revision":7}"#)
        let reply = try await writer(server).post("reply-queue", json: ["op": "clear"])
        #expect(reply.status == 200 && reply.json?["revision"] as? Int == 7)
    }

    // MARK: The stand-in enforces the guard (so the tests above mean something)

    @Test func withoutTheOriginTheStandInRefusesAndTheClientSaysSo() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        await #expect(throws: ReaderWriteError.refused(403)) { _ = try await writer(server, omitOrigin: true).post("pins", json: ["op": "unpin", "key": "t1"]) }
        let post = try #require(server.posts.first)
        #expect(server.posts.count == 1, "a refusal whose token did not change is not sent again")
        #expect(post.origin == nil && !post.originOK && post.status == 403 && post.tokenOK)
        #expect(server.postBodies.isEmpty, "the stand-in's handler never ran")
    }

    @Test func theStandInRefusesWhatTheGuardRefuses() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        func post(_ headers: [String: String]) async throws -> Int {
            var req = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/api/transcript-reader/pins")!)
            req.httpMethod = "POST"
            req.httpBody = Data("{}".utf8)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            return (try await session.data(for: req).1 as? HTTPURLResponse)?.statusCode ?? 0
        }
        let good = ["x-transcript-reader-token": server.token, "Origin": "http://127.0.0.1:\(server.port)", "Content-Type": "application/json"]
        #expect(try await post(good) == 200)
        #expect(try await post(good.merging(["Origin": "http://localhost:\(server.port)"]) { $1 }) == 200, "another loopback name for the same port")
        #expect(try await post(good.merging(["Origin": "http://evil.example"]) { $1 }) == 403, "another origin")
        #expect(try await post(good.merging(["Origin": "http://127.0.0.1:1"]) { $1 }) == 403, "another port")
        #expect(try await post(good.filter { $0.key != "Origin" }) == 403, "no origin")
        #expect(try await post(good.filter { $0.key != "x-transcript-reader-token" }) == 403, "no token")
        #expect(try await post(good.merging(["x-transcript-reader-token": FakeReaderServer.newToken()]) { $1 }) == 403, "another token")
        #expect(try await post(good.merging(["Content-Type": "text/plain"]) { $1 }) == 415, "not JSON")
        #expect(try await post(good.merging(["Sec-Fetch-Site": "cross-site"]) { $1 }) == 403, "a cross-site page")
        #expect(try await post(good.merging(["Sec-Fetch-Site": "same-origin"]) { $1 }) == 200)
        #expect(try await post(good.merging(["Sec-Fetch-Site": "none"]) { $1 }) == 200)
        var preflight = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/api/transcript-reader/pins")!)
        preflight.httpMethod = "OPTIONS"
        #expect((try await session.data(for: preflight).1 as? HTTPURLResponse)?.statusCode == 403, "no preflight")
        var big = URLRequest(url: URL(string: "http://127.0.0.1:\(server.port)/api/transcript-reader/pins")!)
        big.httpMethod = "POST"
        big.httpBody = Data(repeating: 0x20, count: 16 * 1024 + 1)
        for (k, v) in good { big.setValue(v, forHTTPHeaderField: k) }
        #expect((try await session.data(for: big).1 as? HTTPURLResponse)?.statusCode == 413, "over the route's cap")
    }

    // MARK: Retries

    @Test func aRefusalAfterAReaderRestartIsSentOnceMoreWithTheNewToken() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let w = writer(server)
        _ = try await w.post("stars", json: ["op": "star", "conv": "a1"])
        server.restart()
        let reply = try await w.post("stars", json: ["op": "star", "conv": "a2"])
        #expect(reply.status == 200)
        #expect(server.posts.map(\.status) == [200, 403, 200])
        #expect(server.pageFetches == 2)
        #expect(server.postBodies.count == 2, "the refused one never reached a handler, so nothing ran twice")
    }

    @Test func aHandlersErrorIsNeverSentAgain() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.answerPost("reply-queue", status: 500, body: #"{"status":"error","code":"queue_failed","message":"The request could not be queued."}"#)
        await #expect(throws: ReaderWriteError.rejected(status: 500, code: "queue_failed", message: "The request could not be queued.")) {
            _ = try await writer(server).post("reply-queue", json: ["op": "add", "id": "r1"])
        }
        #expect(server.posts.count == 1 && server.postBodies.count == 1)
    }

    @Test func aHandlersOwn400And502AreAnswersToo() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.answerPost("send", status: 400, body: #"{"status":"error","code":"error","message":"Write a message first."}"#)
        server.answerPost("add-tab", status: 502, body: #"{"status":"error","code":"herdr_failed","message":"Herdr did not accept the message."}"#)
        await #expect(throws: ReaderWriteError.rejected(status: 400, code: "error", message: "Write a message first.")) { _ = try await writer(server).post("send", json: ["text": "x"]) }
        await #expect(throws: ReaderWriteError.rejected(status: 502, code: "herdr_failed", message: "Herdr did not accept the message.")) { _ = try await writer(server).post("add-tab", json: [:]) }
    }

    @Test func aHandlersOwn403IsNotTheGuardsAndIsNeverSentAgain() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.answerPost("md-open", status: 403, body: #"{"status":"error","code":"outside","message":"That file is outside the folders the reader opens."}"#)
        let w = writer(server)
        await #expect(throws: ReaderWriteError.rejected(status: 403, code: "outside", message: "That file is outside the folders the reader opens.")) { _ = try await w.post("md-open", json: ["path": "/x"]) }
        #expect(server.posts.count == 1 && server.pageFetches == 1, "the token was not blamed: the page was not read again")
        #expect(!ReaderWriteRules.isGuardRefusal(Data(#"{"code":"outside"}"#.utf8)))
        #expect(ReaderWriteRules.isGuardRefusal(Data(#"{"code":"refused"}"#.utf8)) && ReaderWriteRules.isGuardRefusal(Data("Missing or invalid token".utf8)))
    }

    @Test func aDroppedConnectionMayHaveRunAndIsNeverSentAgain() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.dropPosts = true
        await #expect(throws: ReaderWriteError.mayHaveRun("the connection broke")) { _ = try await writer(server).post("send", json: ["session_id": "s1", "text": Self.secretText]) }
        #expect(server.posts.count == 1 && server.postBodies.count == 1)
    }

    @Test func aReaderThatIsNotThereMeansNothingWasSent() async throws {
        let server = try await makeServer()
        let w = writer(server)
        server.stop()
        try? await Task.sleep(nanoseconds: 100_000_000)
        await #expect(throws: ReaderWriteError.notSent("the reader could not be reached")) { _ = try await w.post("pins", json: ["op": "unpin", "key": "t1"]) }
    }

    @Test func aReaderThatHangsMayHaveRunAndIsNeverSentAgain() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        var w = writer(server)
        w.timeout = 0.6
        server.holdPosts = true
        await #expect(throws: ReaderWriteError.mayHaveRun("it took too long")) { _ = try await w.post("send", json: ["session_id": "s1", "text": Self.secretText]) }
        #expect(server.posts.count == 1)
    }

    @Test func aConnectionRefusedOnThePostItselfMeansNothingWasSent() async throws {
        let server = try await makeServer()
        let w = writer(server)
        _ = try await w.post("pins", json: ["op": "unpin", "key": "k1"])
        server.stop()
        try? await Task.sleep(nanoseconds: 100_000_000)
        await #expect(throws: ReaderWriteError.notSent("the reader could not be reached")) { _ = try await w.post("pins", json: ["op": "unpin", "key": "k2"]) }
    }

    // MARK: Sizes, names and addresses

    @Test func aBodyOverTheCapIsRefusedBeforeAnyRequestAndALargerCapLetsItThrough() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let w = writer(server)
        let big = ["text": String(repeating: "a", count: 20_000)]
        do { _ = try await w.post("send", json: big); Issue.record("a body over the cap was sent") } catch let e as ReaderWriteError {
            guard case .tooLarge(let size, let limit) = e else { Issue.record("\(e)"); return }
            #expect(size > 20_000 && limit == 16 * 1024)
        }
        #expect(server.seen.isEmpty, "not even the page that holds the token")
        server.capPost("upload", bytes: 64 * 1024)
        let reply = try await w.post("upload", json: big, maxBytes: 64 * 1024)
        #expect(reply.status == 200 && server.posts.last?.bodyLength ?? 0 > 20_000)
    }

    @Test func aBadRouteNameOrBodyIsNeverSent() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let w = writer(server)
        for route in ["", "../x", "Pins", "pins/x", "http://evil.example/x", "pins\n", "-pins", String(repeating: "a", count: 60)] {
            await #expect(throws: ReaderWriteError.notSent("a bad route name"), "\(route.debugDescription)") { _ = try await w.post(route, json: [:]) }
        }
        await #expect(throws: ReaderWriteError.notSent("the body is not JSON")) { _ = try await w.post("pins", json: ["at": Double.nan]) }
        await #expect(throws: ReaderWriteError.notSent("the body is not JSON")) { _ = try await w.post("pins", json: ["when": Date()]) }
        #expect(server.seen.isEmpty)
    }

    @Test func anAddressTheGuardNeverServesIsNeverWrittenTo() async throws {
        for base in ["https://localhost:8768/x/", "http://localhost/x/"] {
            let w = HTTPReaderWriter(connection: ReaderConnection(base: URL(string: base)!))
            await #expect(throws: ReaderWriteError.notLoopback, "\(base)") { _ = try await w.post("pins", json: [:]) }
        }
    }

    @Test func aReaderOnAnotherAddressIsNeverWrittenTo() async throws {
        let other = HTTPReaderWriter(connection: ReaderConnection(base: URL(string: "http://192.0.2.1:8768/setup/transcript-reader/out/live/")!))
        await #expect(throws: ReaderWriteError.notLoopback) { _ = try await other.post("send", json: ["text": Self.secretText]) }
    }

    // MARK: Nothing private in a text

    @Test func noErrorTextOrReplyHoldsTheTokenOrTheBodySent() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.answerPost("reply-queue", status: 500, body: #"{"status":"error","code":"queue_failed","message":"The request could not be queued."}"#)
        var texts: [String] = []
        func gather(_ f: () async throws -> ReaderReply) async {
            do { texts.append("\(try await f())") } catch { texts.append("\(error)"); texts.append(String(reflecting: error)); texts.append((error as? ReaderWriteError)?.plain ?? "") }
        }
        let body: [String: Any] = ["session_id": "s1", "text": Self.secretText]
        await gather { try await writer(server, omitOrigin: true).post("send", json: body) }
        await gather { try await writer(server).post("reply-queue", json: body) }
        server.dropPosts = true
        await gather { try await writer(server).post("send", json: body) }
        server.dropPosts = false
        await gather { try await writer(server).post("send", json: ["text": String(repeating: "a", count: 20_000), "more": Self.secretText]) }
        await gather { try await writer(server).post("bad route", json: body) }
        await gather { try await HTTPReaderWriter(connection: ReaderConnection(base: URL(string: "http://192.0.2.1:8768/x/")!)).post("send", json: body) }
        await gather { try await writer(server).post("pins", json: body) }
        for e in [ReaderWriteError.writesOff, .notLoopback, .tooLarge(size: 2, limit: 1), .refused(403), .notSent("x"), .mayHaveRun("x"), .rejected(status: 400, code: "c", message: "m")] {
            texts.append("\(e)"); texts.append(e.plain)
        }
        #expect(texts.count > 20)
        for t in texts {
            #expect(!t.contains(server.token), "the token")
            #expect(!t.contains(Self.secretText), "the text that was sent")
        }
    }

    // MARK: One connection

    @Test func twoWritersAndASourceOnOneConnectionFetchThePageOnce() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.routes["/api/transcript-reader/pins"] = Data(#"{"status":"ok","pins":[]}"#.utf8)
        let connection = ReaderConnection(base: server.base)
        let a = HTTPReaderWriter(connection: connection), b = HTTPReaderWriter(connection: connection)
        let source = HTTPReaderSource(connection: connection)
        async let r1 = a.post("pins", json: ["op": "unpin", "key": "k1"])
        async let r2 = b.post("stars", json: ["op": "unstar", "conv": "c1"])
        async let r3 = source.route("/api/transcript-reader/pins")
        _ = try await (r1, r2, r3)
        #expect(server.pageFetches == 1)
        #expect(server.posts.count == 2 && server.posts.allSatisfy { $0.tokenOK && $0.originOK })
    }

    @Test func aRestartRefusesWritesTogetherAndThePageIsFetchedOnceMore() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let connection = ReaderConnection(base: server.base)
        let a = HTTPReaderWriter(connection: connection), b = HTTPReaderWriter(connection: connection)
        _ = try await a.post("pins", json: ["op": "unpin", "key": "k1"])
        server.restart()
        async let r1 = a.post("pins", json: ["op": "unpin", "key": "k2"])
        async let r2 = b.post("stars", json: ["op": "unstar", "conv": "c1"])
        _ = try await (r1, r2)
        #expect(server.pageFetches == 2)
        #expect(server.postBodies.count == 3, "each write ran once")
    }

    // MARK: The fixture writer

    @Test func theFixtureWriterSendsNothingAndKeepsTheRulesOfTheRealOne() async throws {
        let w = FixtureReaderWriter()
        let reply = try await w.post("pins", json: ["op": "pin", "key": "t1"])
        #expect(reply.status == 200 && reply.json?["status"] as? String == "ok")
        let calls = await w.calls
        #expect(calls.count == 1 && calls[0].route == "pins" && calls[0].json?["key"] as? String == "t1")
        await #expect(throws: ReaderWriteError.notSent("a bad route name")) { _ = try await w.post("../x", json: [:]) }
        await #expect(throws: ReaderWriteError.self) { _ = try await w.post("send", json: ["text": String(repeating: "a", count: 20_000)]) }
        #expect(await w.calls.count == 1, "a refused call is not recorded as made")
        let saying = FixtureReaderWriter { route, _ in throw ReaderWriteError.rejected(status: 400, code: "error", message: "No \(route).") }
        await #expect(throws: ReaderWriteError.rejected(status: 400, code: "error", message: "No send.")) { _ = try await saying.post("send", json: [:]) }
    }

    @Test func aWriterIsUsedThroughTheProtocol() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let writers: [ReaderWriter] = [writer(server), FixtureReaderWriter()]
        for w in writers { #expect(try await w.post("pins", json: ["op": "unpin", "key": "k"]).status == 200) }
    }
}
