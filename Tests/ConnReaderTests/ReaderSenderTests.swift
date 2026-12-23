import Testing
import Foundation
@testable import ConnReader

/// The sender and the bar against the stand-in for the reader's server, which refuses what the reader's guard refuses. Nothing here reaches a
/// real reader or a real pane: the stand-in listens on a port the system picks, and no file is written.
@Suite("Message bar: the send route", .serialized) struct ReaderSenderTests {
    func makeServer() async throws -> FakeReaderServer {
        try await FakeReaderServer.start(folder: FileManager.default.temporaryDirectory.appendingPathComponent("reader-sender-\(UUID().uuidString)"))
    }
    func sender(_ server: FakeReaderServer, omitOrigin: Bool = false) -> HTTPReaderSender {
        var w = HTTPReaderWriter(connection: ReaderConnection(base: server.base))
        w.omitsOrigin = omitOrigin
        return HTTPReaderSender(writer: w)
    }
    static let sid = "aaaaaaaa-0000-4000-8000-000000000001"

    @Test func theRequestIsExactlyTheRoutesBodyWithTheTokenAndTheOrigin() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.answerPost("send", status: 200, body: #"{"status":"working","label":"Atlas","herdr":"main","delivery":{"state":"delivered"}}"#)
        let out = await sender(server).send(session: Self.sid, text: "hello \"there\"\nline two", images: [])
        #expect(out == .sent(SentInfo(label: "Atlas", agent: "working", delivery: .delivered)))
        let post = try #require(server.posts.first)
        #expect(server.posts.count == 1 && post.path == "/api/transcript-reader/send" && post.tokenOK && post.originOK && post.contentType == "application/json")
        let body = String(decoding: try #require(server.postBodies.first), as: UTF8.self)
        #expect(body == #"{"session_id":"\#(Self.sid)","text":"hello \"there\"\nline two"}"#, "no key but session_id and text")
    }

    @Test func theTextTheReaderTypedComesBackWithTheAnswer() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.answerPost("send", status: 200, body: #"{"status":"idle","label":"Atlas","text":"look /tmp/photo.png"}"#)
        let out = await sender(server).send(session: Self.sid, text: "look", images: ["p1.png"])
        #expect(out == .sent(SentInfo(label: "Atlas", agent: "idle", text: "look /tmp/photo.png")))
    }

    @Test func photoIdsAreAKeyOnlyWhenThereAreSome() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        _ = await sender(server).send(session: Self.sid, text: "x", images: ["p1.png"])
        #expect(String(decoding: try #require(server.postBodies.first), as: UTF8.self).contains(#""images":["p1.png"]"#))
    }

    @Test func theStandInRefusesTheSendWithoutTheOriginAndNothingIsClaimed() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let out = await sender(server, omitOrigin: true).send(session: Self.sid, text: "x", images: [])
        guard case .notSent(let why) = out else { Issue.record("\(out)"); return }
        #expect(why.contains("refused") && server.postBodies.isEmpty)
    }

    @Test func eachRefusalCodeMapsToTheReadersWords() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        for (status, code, message) in [(409, "agent_blocked", "The agent is waiting at a permission prompt or question, so nothing was sent. Answer it in Herdr first."),
                                        (409, "no_pane", "No live Herdr pane is running that session, so nothing was sent."),
                                        (409, "busy", "Another message is still being sent."), (413, "too_long", "The message is over 4000 characters."),
                                        (502, "herdr_failed", "Herdr did not accept the message."), (409, "not_listed", "That session is not on the reading list.")] {
            server.answerPost("send", status: status, body: #"{"status":"error","code":"\#(code)","message":"\#(message)"}"#)
            let out = await sender(server).send(session: Self.sid, text: "x", images: [])
            #expect(out == .refused(code: code, message: message), "\(code)")
        }
        server.answerPost("send", status: 409, body: #"{"status":"error","code":"other_session"}"#)
        #expect(await sender(server).send(session: Self.sid, text: "x", images: []) == .refused(code: "other_session", message: SendRefusal.words(code: "other_session", message: "")))
        #expect(server.posts.count == 7, "a handler's answer is never sent again")
    }

    @Test func aDroppedConnectionMayHaveRunAndIsNeverSentAgain() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.dropPosts = true
        let out = await sender(server).send(session: Self.sid, text: "x", images: [])
        guard case .mayHaveRun(let why) = out else { Issue.record("\(out)"); return }
        #expect(why.contains("check before trying again") && server.posts.count == 1)
    }

    @Test func theReadersLateAnswerIsReadWithinTheSendsOwnWaitWhileOtherRoutesKeepTheShortOne() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        var w = HTTPReaderWriter(connection: ReaderConnection(base: server.base))
        w.timeout = 0.5
        server.postDelay = 1.5
        server.answerPost("send", status: 200, body: #"{"status":"idle","label":"Atlas","herdr":"main","delivery":{"state":"not_delivered","screen":[]}}"#)
        let out = await HTTPReaderSender(writer: w).send(session: Self.sid, text: "x", images: [])
        #expect(out == .sent(SentInfo(label: "Atlas", agent: "idle", delivery: .notDelivered)), "the reader's own answer, not \"may have been sent\"")
        #expect(HTTPReaderSender.timeout >= 45, "the route's worst case")
        await #expect(throws: ReaderWriteError.mayHaveRun("it took too long")) { _ = try await w.post("pins", json: ["op": "unpin", "key": "t1"]) }
        #expect(server.posts.count == 2)
    }

    @Test func aMessageOverTheBodyLimitIsRefusedBeforeTheRequest() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let out = await sender(server).send(session: Self.sid, text: String(repeating: "\"", count: 9000), images: [])
        guard case .refused(let code, _) = out else { Issue.record("\(out)"); return }
        #expect(code == "too_large" && server.posts.isEmpty)
    }

    @MainActor @Test func twoPressesInTheWindowMakeOneRequestToTheStandIn() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let clock = ManualClock()
        let (bar, _) = BarFixtures.bar(sender: sender(server), clock: clock)
        bar.text = "hello"
        bar.press(); bar.press()
        clock.advance(5)
        try await waitOnMain({ !bar.flight }, sourceLocation: #_sourceLocation)
        #expect(server.posts.count == 1 && bar.text.isEmpty)
        if case .sent(let rec)? = bar.result { #expect(rec.label == "the agent") } else { Issue.record("not sent") }
    }
}
