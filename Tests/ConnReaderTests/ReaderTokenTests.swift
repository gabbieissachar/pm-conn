import Testing
import Foundation
@testable import ConnReader

/// Everything the native reader does to read the real reader (ROADMAP N111, option a), against a stand-in that issues a token in its lite
/// page and refuses an object read without it (FakeReaderServer, a real loopback listener, so the Host and headers tested are the wire's).
@Suite("Native reader: the reader's page token", .serialized) struct ReaderTokenTests {
    static let conv = "tokconv"

    /// A fake reader serving one small made-up conversation from a fresh folder.
    func makeServer(turns: Int = 8, outputs: [String: String] = [:]) async throws -> (server: FakeReaderServer, scratch: URL) {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("reader-token-\(UUID().uuidString)")
        let live = scratch.appendingPathComponent("live")
        try FakeReaderData.write([.init(id: Self.conv, pane: "Token", exchanges: FakeReaderData.exchanges(id: Self.conv, turns: turns, seed: 5), outputs: outputs)], to: live)
        return (try await FakeReaderServer.start(folder: live), scratch)
    }

    @MainActor func until(_ done: @MainActor () -> Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitOnMain(done, sourceLocation: sourceLocation)
    }

    /// Standard output and error of this process while a body runs, for a test that the token is in no log.
    final class OutputCapture {
        private let pipe = Pipe()
        private let lock = NSLock()
        private var data = Data()
        private var savedOut: Int32 = -1, savedErr: Int32 = -1
        private var kept: String?
        func start() {
            fflush(stdout); fflush(stderr)
            savedOut = dup(1); savedErr = dup(2)
            let w = pipe.fileHandleForWriting.fileDescriptor
            dup2(w, 1); dup2(w, 2)
            // Everything is kept for the test and also passed on to the real standard output, so the other tests running meanwhile lose no line of theirs.
            let passOn = savedOut
            pipe.fileHandleForReading.readabilityHandler = { [self] h in
                let d = h.availableData
                lock.withLock { data.append(d) }
                d.withUnsafeBytes { if let base = $0.baseAddress, d.count > 0 { _ = write(passOn, base, d.count) } }
            }
        }
        /// Gives the output back and answers what was caught; a second call only answers again, so a test can `defer` it for the way out after a failure.
        @discardableResult func stop() -> String {
            if let kept { return kept }
            fflush(stdout); fflush(stderr)
            dup2(savedOut, 1); dup2(savedErr, 2); close(savedOut); close(savedErr)
            try? pipe.fileHandleForWriting.close()
            pipe.fileHandleForReading.readabilityHandler = nil
            // What is left is read without waiting for the end of the pipe: a process another test started while the capture was on (a stand-in
            // server, a shell) inherited its write end and holds it for as long as it lives, so reading to the end could wait for that long.
            let fd = pipe.fileHandleForReading.fileDescriptor
            _ = fcntl(fd, F_SETFL, fcntl(fd, F_GETFL) | O_NONBLOCK)
            var rest = Data()
            var buffer = [UInt8](repeating: 0, count: 65536)
            while true {
                let n = read(fd, &buffer, buffer.count)
                if n > 0 { rest.append(buffer, count: n) } else { break }
            }
            // Passed on too, like the rest: it can hold the line that says why a test failed.
            rest.withUnsafeBytes { if let base = $0.baseAddress, rest.count > 0 { _ = write(1, base, rest.count) } }
            let all = String(decoding: lock.withLock { data } + rest, as: UTF8.self)
            kept = all
            return all
        }
    }

    // MARK: The way in

    @Test func readsAreMadeWithTheTokenTheLitePageHandsOutAndOnlyAsGets() async throws {
        let (server, _) = try await makeServer()
        defer { server.stop() }
        let source = HTTPReaderSource(base: server.base)
        let index = try await source.index()
        let entry = try #require(index.entry(forSession: Self.conv))
        let conv = try LiveConversation.decode(try await source.object(entry.object))
        #expect(conv.turns.count == 8)
        let seen = server.seen
        #expect(seen.count == 3)
        #expect(seen.allSatisfy { $0.method == "GET" })
        #expect(seen.first?.path == FakeReaderServer.livePath + "index.html")
        #expect(seen.first?.hasToken == false, "the page is asked for without a token")
        #expect(seen.dropFirst().allSatisfy { $0.tokenOK && $0.status == 200 })
        #expect(!seen.contains { $0.fetchMetadata }, "a client with no Fetch-Metadata is the one the reader hands its page to")
        #expect(seen.allSatisfy { $0.host == "127.0.0.1:\(server.port)" })
    }

    @Test func theFakeRefusesWhatTheReadersGuardRefuses() async throws {
        let (server, _) = try await makeServer()
        defer { server.stop() }
        let session = URLSession(configuration: .ephemeral)
        let url = server.base.appendingPathComponent("index.json")
        var plain = URLRequest(url: url); plain.httpMethod = "GET"
        #expect((try await session.data(for: plain).1 as? HTTPURLResponse)?.statusCode == 403, "no token")
        var wrong = plain; wrong.setValue(FakeReaderServer.newToken(), forHTTPHeaderField: "x-transcript-reader-token")
        #expect((try await session.data(for: wrong).1 as? HTTPURLResponse)?.statusCode == 403, "another token")
        var right = plain; right.setValue(server.token, forHTTPHeaderField: "x-transcript-reader-token")
        #expect((try await session.data(for: right).1 as? HTTPURLResponse)?.statusCode == 200, "the reader's own token")
    }

    @Test func theTokenIsKeptInMemoryAndManyReadsFetchThePageOnce() async throws {
        let (server, _) = try await makeServer()
        defer { server.stop() }
        let source = HTTPReaderSource(base: server.base)
        let counts = try await withThrowingTaskGroup(of: Int.self) { group -> [Int] in
            for _ in 0..<20 { group.addTask { try await source.index().conversations.count } }
            var out: [Int] = []
            for try await n in group { out.append(n) }
            return out
        }
        #expect(counts.count == 20 && counts.allSatisfy { $0 == 1 })
        #expect(server.pageFetches == 1)
        _ = try await source.index()
        #expect(server.pageFetches == 1)
    }

    // MARK: A reader that restarts

    @Test func aRestartedReaderIsFollowedWithOneNewTokenAndOneRetry() async throws {
        let (server, _) = try await makeServer()
        defer { server.stop() }
        let source = HTTPReaderSource(base: server.base)
        _ = try await source.index()
        #expect(server.pageFetches == 1)
        let before = server.token
        server.restart()
        #expect(server.token != before)
        let index = try await source.index()
        #expect(index.conversations.count == 1)
        #expect(server.pageFetches == 2)
        #expect(server.objectReads.map(\.status) == [200, 403, 200])
        // And the new token is kept: the next read asks for nothing more.
        _ = try await source.index()
        #expect(server.pageFetches == 2 && server.objectReads.count == 4)
    }

    @Test func readsRefusedTogetherAfterARestartFetchThePageOnce() async throws {
        let (server, _) = try await makeServer()
        defer { server.stop() }
        let source = HTTPReaderSource(base: server.base)
        _ = try await source.index()
        server.restart()
        let counts = try await withThrowingTaskGroup(of: Int.self) { group -> [Int] in
            for _ in 0..<12 { group.addTask { try await source.index().conversations.count } }
            var out: [Int] = []
            for try await n in group { out.append(n) }
            return out
        }
        #expect(counts.count == 12 && counts.allSatisfy { $0 == 1 })
        #expect(server.pageFetches == 2, "one fetch at the start and one for the whole group")
    }

    @Test func aReaderThatKeepsRefusingEndsInAPlainRefusalAfterOneRenewal() async throws {
        // The reader refuses for a reason the token does not cure: the token did not change, so there is nothing to try again with.
        let (server, _) = try await makeServer()
        defer { server.stop() }
        server.refuseObjects = true
        let source = HTTPReaderSource(base: server.base)
        await #expect(throws: ReaderSourceError.status(403)) { _ = try await source.index() }
        #expect(server.pageFetches == 2 && server.objectReads.count == 1)
    }

    @Test func aReaderThatMakesANewTokenEachTimeAndStillRefusesIsTriedOnceMore() async throws {
        let (server, _) = try await makeServer()
        defer { server.stop() }
        server.rotate = true
        server.refuseObjects = true
        let source = HTTPReaderSource(base: server.base)
        await #expect(throws: ReaderSourceError.status(403)) { _ = try await source.index() }
        #expect(server.pageFetches == 2 && server.objectReads.count == 2, "a new token, one retry, then the refusal stands: no loop")
    }

    // MARK: A page that gives no token

    @Test func aPageWithoutAUsableTokenIsSaidSo() async throws {
        let (server, _) = try await makeServer()
        defer { server.stop() }
        for page in [FakeReaderServer.Page.noTag, .unfilledSlot, .shortValue, .upperCase] {
            server.page = page
            let source = HTTPReaderSource(base: server.base)
            await #expect(throws: ReaderSourceError.noToken, "\(page)") { _ = try await source.index() }
        }
        server.page = .notFound
        await #expect(throws: ReaderSourceError.pageStatus(404)) { _ = try await HTTPReaderSource(base: server.base).index() }
        #expect(server.objectReads.isEmpty, "no object was asked for without a token")
    }

    @Test func theTagIsReadTheWayThePageReadsIt() {
        let good = FakeReaderServer.newToken()
        func head(_ tag: String) -> Data { Data("<!doctype html><html><head>\(tag)<title>x</title></head>".utf8) }
        #expect(ReaderPage.token(inHead: head("<meta name=\"reader-token\" content=\"\(good)\">"))?.reveal() == good)
        #expect(ReaderPage.token(inHead: head("<meta  name=\"reader-token\"  content=\"\(good)\" />"))?.reveal() == good)
        #expect(ReaderPage.token(inHead: head("<meta name=\"reader-token\" content=\"\">")) == nil)
        #expect(ReaderPage.token(inHead: head("<meta name=\"reader-token\" content=\"__READER_TOKEN__\">")) == nil)
        #expect(ReaderPage.token(inHead: head("<meta name=\"reader-token\" content=\"\(good)ab\">")) == nil, "65 characters")
        #expect(ReaderPage.token(inHead: head("<meta name=\"other\" content=\"\(good)\">")) == nil)
        #expect(ReaderPage.token(inHead: Data()) == nil)
        // Past the head limit nothing is read.
        let late = Data(("<html><head>" + String(repeating: " ", count: ReaderPage.headLimit) + "<meta name=\"reader-token\" content=\"\(good)\">").utf8)
        #expect(ReaderPage.token(inHead: late) == nil)
    }

    // MARK: Where the token may go

    @Test func theTokenGoesToLoopbackOnly() async throws {
        for ok in ["http://localhost:8768/x/", "http://127.0.0.1:1/x/", "http://[::1]:8768/x/", "https://localhost/x/", "HTTP://LOCALHOST/x/"] {
            #expect(HTTPReaderSource.isLoopback(URL(string: ok)!), "\(ok)")
        }
        for bad in ["http://192.0.2.1:8768/x/", "http://localhost.example.com/x/", "http://127.0.0.1.example.com/x/", "http://example.com/x/", "http://100.64.0.1:8768/x/",
                    "ftp://localhost/x/", "file:///tmp/x/", "http://0.0.0.0:8768/x/"] {
            #expect(!HTTPReaderSource.isLoopback(URL(string: bad)!), "\(bad)")
        }
        // A source for another address asks for nothing: no connection is made, so nothing is sent.
        let other = HTTPReaderSource(base: URL(string: "http://192.0.2.1:8768/setup/transcript-reader/out/live/")!)
        await #expect(throws: ReaderSourceError.notLoopback) { _ = try await other.index() }
        await #expect(throws: ReaderSourceError.notLoopback) { _ = try await other.object("s/x.json") }
        await #expect(throws: ReaderSourceError.notLoopback) { _ = try await other.fetchToken() }
    }

    @Test func aRedirectIsNotFollowedSoTheTokenReachesNoOtherListener() async throws {
        let (server, scratch) = try await makeServer()
        let elsewhere = try await FakeReaderServer.start(folder: scratch.appendingPathComponent("live"))
        defer { server.stop(); elsewhere.stop() }
        let target = "http://127.0.0.1:\(elsewhere.port)\(FakeReaderServer.livePath)index.json"
        // An object read redirected: the answer is the redirect's status, and the other listener saw nothing.
        server.indexRedirect = target
        await #expect(throws: ReaderSourceError.status(302)) { _ = try await HTTPReaderSource(base: server.base).index() }
        #expect(elsewhere.seen.isEmpty)
        // The page itself redirected.
        server.indexRedirect = nil
        server.pageRedirect = "http://127.0.0.1:\(elsewhere.port)\(FakeReaderServer.livePath)index.html"
        await #expect(throws: ReaderSourceError.pageStatus(302)) { _ = try await HTTPReaderSource(base: server.base).index() }
        #expect(elsewhere.seen.isEmpty)
    }

    // MARK: The token is in no text, log or file

    @Test func theTokenPrintsAsHiddenEverywhere() throws {
        let text = FakeReaderServer.newToken()
        let token = try #require(ReaderToken(text))
        var dumped = ""
        dump(token, to: &dumped)
        let renderings = [String(describing: token), String(reflecting: token), "\(token)", token.description, token.debugDescription, dumped,
                          "\(Swift.Mirror(reflecting: token).children.map { "\($0.value)" })", "\([token])", "\(Optional(token) as Any)", "\(ReaderSourceError.status(403))"]
        for r in renderings { #expect(!r.contains(text) && !r.contains(String(text.prefix(12)))) }
        #expect(Swift.Mirror(reflecting: token).children.isEmpty)
        #expect(String(describing: token) == "ReaderToken(hidden)")
        #expect(token.reveal() == text)
        #expect(ReaderToken(text.uppercased()) == nil && ReaderToken(String(text.dropLast())) == nil && ReaderToken("") == nil)
    }

    @Test func theOutputCaptureDoesNotWaitForAProcessThatHoldsItsPipe() throws {
        // A full run hung once: a process started by another test while the capture was on held the pipe's write end, and the capture read to its end.
        let capture = OutputCapture()
        capture.start()
        defer { capture.stop() }
        print("held-marker")
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["60"]
        try child.run()
        let started = Date()
        let text = capture.stop()
        let took = Date().timeIntervalSince(started)
        child.terminate()
        #expect(took < 30, "stop took \(took) s")   // it did not wait for the minute the child sleeps
        #expect(text.contains("held-marker"))
    }

    @Test @MainActor func aModelThatOpensThroughTheReaderLeavesNoTokenInTextOutputOrFiles() async throws {
        let (server, scratch) = try await makeServer(turns: 12)
        defer { server.stop() }
        let cache = scratch.appendingPathComponent("cache")
        let model = ReaderModel(source: HTTPReaderSource(base: server.base), cacheDir: cache)
        var tokens = [server.token]
        var texts: [String] = []

        let capture = OutputCapture()
        capture.start()
        defer { capture.stop() }
        // The proof that the capture sees this process's output at all.
        print("capture-marker-out")
        FileHandle.standardError.write(Data("capture-marker-err\n".utf8))

        model.show(session: Self.conv)
        try await until { model.phase == .ready && model.whole }
        try await until { model.cacheWrites > 0 }
        #expect(model.phase == .ready && model.turnCount == 12)
        // A restart: the next open takes the new token on its own.
        server.restart(); tokens.append(server.token)
        model.reload()
        try await until { model.phase == .ready && model.whole }
        #expect(model.phase == .ready)
        // A reader that refuses whatever it is sent: the notice is plain.
        server.refuseObjects = true
        model.reload()
        try await until { if case .failed = model.phase { return true }; return false }
        if case .failed(let why) = model.phase { texts.append(why); #expect(why.contains("HTTP 403") && why.contains("fresh token")) } else { Issue.record("the model did not report the refusal: \(model.phase)") }
        for e in [ReaderSourceError.status(403), .status(500), .noToken, .notLoopback, .badPath("x")] { texts.append(ReaderModel.describe(e)); texts.append(String(describing: e)); texts.append(e.localizedDescription) }
        let output = capture.stop()

        #expect(output.contains("capture-marker-out") && output.contains("capture-marker-err"))
        for t in tokens {
            #expect(!output.contains(t), "the token is in this process's output")
            for text in texts { #expect(!text.contains(t), "the token is in a notice or an error text") }
            #expect(!"\(UserDefaults.standard.dictionaryRepresentation())".contains(t), "the token is in the preferences")
        }
        // Every file the run made: the build cache and the folders of this test.
        let found = FileManager.default.enumerator(at: scratch, includingPropertiesForKeys: [.isRegularFileKey])?.compactMap { $0 as? URL }.filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true } ?? []
        #expect(found.contains { $0.pathExtension == "turns" }, "the cache file was written, so the scan has something to read")
        for f in found {
            let bytes = try Data(contentsOf: f)
            for t in tokens { #expect(bytes.range(of: Data(t.utf8)) == nil, "the token is in \(f.lastPathComponent)") }
        }
    }

    // MARK: Code review findings 3 and 4, and the proxy

    @Test func aReaderThatKeepsRefusingCostsOnePageFetchNotOnePerRefusedRead() async throws {
        let (server, _) = try await makeServer()
        defer { server.stop() }
        server.refuseObjects = true
        let source = HTTPReaderSource(base: server.base)
        for _ in 0..<6 { await #expect(throws: ReaderSourceError.status(403)) { _ = try await source.index() } }
        #expect(server.pageFetches == 2, "the first read fetched the page and renewed once; the five after it asked for nothing more")
        #expect(server.objectReads.count == 6)
        // The refusal ends when the reader stops refusing and the renewal comes back different: after the window the page is asked again.
        let saved = TokenKeeper.sameTokenWindow
        TokenKeeper.sameTokenWindow = 0.2
        defer { TokenKeeper.sameTokenWindow = saved }
        let quick = HTTPReaderSource(base: server.base)
        await #expect(throws: ReaderSourceError.status(403)) { _ = try await quick.index() }
        let before = server.pageFetches
        try? await Task.sleep(nanoseconds: 400_000_000)
        server.refuseObjects = false
        server.restart()
        _ = try await quick.index()
        #expect(server.pageFetches > before, "after the window a refused read renews again, and a new token is taken")
    }

    @Test func aRefusedPageIsSaidApartFromARefusedObject() async throws {
        let (server, _) = try await makeServer()
        defer { server.stop() }
        server.page = .refused
        await #expect(throws: ReaderSourceError.pageStatus(403)) { _ = try await HTTPReaderSource(base: server.base).index() }
        #expect(server.objectReads.isEmpty)
        #expect(await MainActor.run { ReaderModel.describe(ReaderSourceError.pageStatus(403)) } == "the reader would not hand out its page, HTTP 403")
        #expect(await MainActor.run { ReaderModel.describe(ReaderSourceError.pageStatus(404)) } == "the reader's page answered HTTP 404")
        #expect(await MainActor.run { ReaderModel.describe(ReaderSourceError.status(403)) } == "the reader refused the request even with a fresh token, HTTP 403", "an object refused after a renewal keeps its own words")
    }

    @Test func theSessionNeverGoesThroughASystemProxy() {
        let source = HTTPReaderSource(base: URL(string: "http://localhost:8768/setup/transcript-reader/out/live/")!)
        #expect(source.transport.session.configuration.connectionProxyDictionary?.isEmpty == true, "the token header is sent to loopback directly, whatever proxy the system names")
    }

    // MARK: The step outputs route (the owner's answer Q3: the sheet fetches a step's output with the page token, GETs only)

    @Test func aConversationsStepOutputsAreFetchedWithTheTokenAsAGet() async throws {
        let outputs = ["t1:0": "line one\nline two", "t1:4": "second"]
        let (server, _) = try await makeServer(outputs: outputs)
        defer { server.stop() }
        let source = HTTPReaderSource(base: server.base)
        let got = try await source.stepOutputs(conversation: Self.conv, machine: nil)
        #expect(got == outputs)
        let seen = server.seen.filter { $0.path == "/api/transcript-reader/steps" }
        #expect(seen.count == 1 && seen[0].method == "GET" && seen[0].tokenOK && seen[0].status == 200 && !seen[0].fetchMetadata)
        #expect(server.pageFetches == 1, "the same token as the objects")
        // A restart is followed as for any read.
        server.restart()
        #expect(try await source.stepOutputs(conversation: Self.conv, machine: nil) == outputs)
        #expect(server.pageFetches == 2)
    }

    @Test func aConversationWithNoOutputsGivesNoneAndABadIdIsNeverAsked() async throws {
        let (server, _) = try await makeServer()
        defer { server.stop() }
        let source = HTTPReaderSource(base: server.base)
        #expect(try await source.stepOutputs(conversation: Self.conv, machine: nil).isEmpty)
        for bad in ["", "a/b", "../x", "x y", String(repeating: "a", count: 65), "a?b=c"] {
            await #expect(throws: ReaderSourceError.badPath(bad)) { _ = try await source.stepOutputs(conversation: bad, machine: nil) }
        }
        #expect(server.seen.filter { $0.path.hasPrefix("/api/") }.count == 1, "only the good one went out")
        server.refuseObjects = true
        await #expect(throws: ReaderSourceError.status(403)) { _ = try await source.stepOutputs(conversation: Self.conv, machine: nil) }
    }

    @Test func theFolderSourceReadsTheSameFile() async throws {
        let outputs = ["t1:2": "from a folder"]
        let (_, scratch) = try await makeServer(outputs: outputs)
        let folder = FolderReaderSource(folder: scratch.appendingPathComponent("live"))
        #expect(try await folder.stepOutputs(conversation: Self.conv, machine: nil) == outputs)
        #expect(try await folder.stepOutputs(conversation: "nothing-here", machine: nil).isEmpty)
        // A value that is not text is left out, never a failure.
        let odd = Data(#"{"status":"ok","outputs":{"a":"text","b":5,"c":null,"d":["x"]}}"#.utf8)
        #expect(StepOutputsFile.decode(odd) == ["a": "text"])
        #expect(StepOutputsFile.decode(Data("not json".utf8)).isEmpty && StepOutputsFile.decode(Data("[]".utf8)).isEmpty)
    }
}
