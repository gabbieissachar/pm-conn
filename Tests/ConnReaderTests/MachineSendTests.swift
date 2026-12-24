import Testing
import Foundation
@testable import ConnReader

/// A writer that records the wait each POST asked for and answers what it was given. Nothing is sent.
private final class WaitWriter: ReaderWriter, @unchecked Sendable {
    private let lock = NSLock()
    private var _waits: [String: TimeInterval?] = [:]
    var waits: [String: TimeInterval?] { lock.withLock { _waits } }
    func post(_ route: String, json: [String: Any], maxBytes: Int, timeout: TimeInterval?) async throws -> ReaderReply {
        lock.withLock { _waits[json["machine"] == nil ? route : "far " + route] = timeout }
        return ReaderReply(status: 200, body: Data(#"{"status":"ok","id":"p.png","label":"alpha"}"#.utf8))
    }
}

/// A sender that looks at something while the message is on its way, and answers nothing.
private struct Looking: FarReaderSending {
    let look: @MainActor @Sendable () -> Void
    func send(_ message: FarSend) async -> FarReply { await look(); return .noAnswer }
}

private final class Noted: @unchecked Sendable { var unanswered: Bool? }

/// A Send to a session of another machine: what each answer means, the ids kept for it, and the app's own sender against the stand-in reader,
/// whose far node types at most once for an id. Nothing here reaches a real reader, machine or pane, and no file is written.
@MainActor @Suite("Message bar: a send to another machine", .serialized) struct MachineSendTests {
    static let utc = TimeZone(identifier: "UTC")!
    static let sid = FakeFarNode.session
    static let info = SentInfo(label: "alpha", agent: "idle", delivery: .delivered)

    func verdict(_ reply: FarReply, retry: Bool = false, unanswered: Bool = false) -> FarVerdict {
        FarSendRules.verdict(reply, machine: "sigma-1", retry: retry, unanswered: unanswered, now: FakeFarNode.typedAt + 60, timeZone: Self.utc)
    }
    func refused(_ status: Int, _ code: String, _ message: String) -> FarReply { .refused(status: status, code: code, message: message) }

    // MARK: The table, row by row

    @Test func deliveredQueuedOrAnsweredIsSentAndTheIdIsDone() {
        for delivery in [SendDelivery.delivered, .queued, .answeredDialog, nil] {
            let info = SentInfo(label: "alpha", delivery: delivery)
            #expect(verdict(.answered(info, already: false, at: nil)) == FarVerdict(.sent(info, note: nil), .settled))
        }
    }

    @Test func aRetryThatFindsItLandedIsSentAndSaysSo() {
        let note = "Already sent at 14:02: the first try reached sigma-1. Nothing was typed again."
        #expect(verdict(.answered(Self.info, already: true, at: FakeFarNode.typedAt), retry: true, unanswered: true) == FarVerdict(.sent(Self.info, note: note), .settled))
    }

    @Test func aFreshSendThatFindsItLandedPutsTheWordsBack() {
        let words = "Already sent at 14:02: nothing was typed. Press Send again to send it once more."
        #expect(verdict(.answered(Self.info, already: true, at: FakeFarNode.typedAt)) == FarVerdict(.back(words: words, retry: false), .settled, mayBeThere: true))
        #expect(verdict(.answered(Self.info, already: true, at: nil)).bar == .back(words: "Already sent: nothing was typed. Press Send again to send it once more.", retry: false))
    }

    @Test func aTimeOfAnotherDayIsSaidWithItsDate() {
        let later = FarSendRules.verdict(.answered(Self.info, already: true, at: FakeFarNode.typedAt), machine: "sigma-1", retry: false, unanswered: false,
                                         now: FakeFarNode.typedAt + 3 * 86_400, timeZone: Self.utc)
        #expect(later.bar == .back(words: "Already sent on 11 Dec at 14:02: nothing was typed. Press Send again to send it once more.", retry: false))
    }

    @Test func aMessageTheFarLogNeverTookComesBack() {
        let info = SentInfo(label: "alpha", delivery: .notDelivered)
        let want = FarVerdict(.back(words: "alpha did not take that message. It is back in your box: check the pane before you send it again.", retry: false), .settled, mayBeThere: true,
                              notTaken: true)
        #expect(verdict(.answered(info, already: false, at: nil)) == want)
        #expect(verdict(.answered(info, already: false, at: nil), retry: true, unanswered: true) == want)
    }

    @Test func theLedgersTwoRefusalsEndTheIdWithNoRetry() {
        let ledger = "A message with this id was being typed at 14:02 UTC and it is not known whether it reached the pane, so nothing was typed again."
        for unanswered in [false, true] {
            #expect(verdict(refused(409, "maybe_sent", ledger), retry: unanswered, unanswered: unanswered) == FarVerdict(.back(words: ledger, retry: false), .settled, mayBeThere: true))
            #expect(verdict(refused(409, "send_id_reused", "That send id was used for another message."), unanswered: unanswered)
                    == FarVerdict(.back(words: "Not confirmed: the first try may have been sent. Look at the pane before you send it again.", retry: false), .settled, mayBeThere: true))
        }
        #expect(verdict(refused(409, "maybe_sent", "")).bar == .back(words: FarSendRules.maybeSent, retry: false))
    }

    @Test func noAnswerFromTheFarMachineOrTheReaderKeepsTheIdAsUnansweredAndOffersRetry() {
        let far = refused(504, "peer_unconfirmed", "Not confirmed: sigma-1 did not answer. It may have been sent.")
        #expect(verdict(far) == FarVerdict(.back(words: "Not confirmed: sigma-1 did not answer. It may have been sent.", retry: true), .unanswered))
        #expect(verdict(.noAnswer) == FarVerdict(.back(words: "Not confirmed: the reader did not answer. It may have been sent.", retry: true), .unanswered))
        let again = FarVerdict(.back(words: "Not confirmed: the first try may have been sent. No answer came back this time either.", retry: true), .unanswered)
        #expect(verdict(far, retry: true, unanswered: true) == again)
        #expect(verdict(.noAnswer, retry: true, unanswered: true) == again)
    }

    @Test func aRefusalWithNothingInDoubtSaysTheReasonAndOffersNoRetry() {
        let down = "sigma-1 is not reachable, so nothing was sent. Nothing is queued for a machine that is down."
        #expect(verdict(refused(503, "peer_down", down)) == FarVerdict(.back(words: down, retry: false), .kept))
        #expect(verdict(refused(409, "agent_blocked", "The agent is waiting.")) == FarVerdict(.back(words: "The agent is waiting.", retry: false), .kept))
        // The far ledger files these two as maybe: the words may be in the pane.
        #expect(verdict(refused(500, "internal", "")) == FarVerdict(.back(words: "The reader said no (internal). Look at the pane before you send it again.", retry: false), .kept, mayBeThere: true))
        #expect(verdict(refused(502, "herdr_failed", "Herdr did not answer in time.")) == FarVerdict(.back(words: "Herdr did not answer in time.", retry: false), .kept, mayBeThere: true))
        #expect(verdict(.notSent("Not sent: the reader could not be reached.")) == FarVerdict(.back(words: "Not sent: the reader could not be reached.", retry: false), .kept))
    }

    @Test func aRefusalAfterAnUnansweredTrySaysTheFirstMayHaveBeenSentAndKeepsRetry() {
        // By Retry or by a plain Send of the same words: the doubt belongs to the id.
        for retry in [true, false] {
            #expect(verdict(refused(503, "peer_down", "sigma-1 is not reachable, so nothing was sent."), retry: retry, unanswered: true)
                    == FarVerdict(.back(words: "Not confirmed: the first try may have been sent. sigma-1 is not reachable now.", retry: true), .kept))
            #expect(verdict(refused(409, "busy", "Another message is still being sent."), retry: retry, unanswered: true)
                    == FarVerdict(.back(words: "Not confirmed: the first try may have been sent. Another message is still being sent.", retry: true), .kept))
            #expect(verdict(.notSent("Not sent: the reader could not be reached."), retry: retry, unanswered: true)
                    == FarVerdict(.back(words: "Not confirmed: the first try may have been sent. Not sent: the reader could not be reached.", retry: true), .kept))
        }
    }

    @Test func aPhotoLostBeforeARetryIsForgottenAndTheDoubtStays() async {
        let kept = KeptSends(storage: MemoryDraftStorage())
        let far = await unheard()
        let gone = "A photo is no longer on the laptop, so nothing was sent. Add it again."
        let photo = [KeptSends.PhotoName(name: "a.png", size: 1)]
        let m = message("look", images: ["x"])
        _ = await deliver(kept, m, photos: photo, to: far)
        await far.answerFar { _ in .refused(status: 409, code: "image_gone", message: gone) }
        let out = await deliver(kept, m, photos: photo, retry: true, to: far)
        #expect(out == FarVerdict(.back(words: "Not confirmed: the first try may have been sent. \(gone)", retry: true), .kept, photosGone: true))
        #expect(kept.images(m.sendID) == nil, "Retry must not name the dead ids again")
    }

    // MARK: The app's sender against the stand-in

    func uploader(_ server: FakeReaderServer) -> HTTPPhotoUploader { HTTPPhotoUploader(writer: HTTPReaderWriter(connection: ReaderConnection(base: server.base))) }
    /// Saves a one-byte photo on the far machine and answers the id it gave.
    func saved(_ server: FakeReaderServer, on machine: String = "sigma") async throws -> String {
        try await uploader(server).upload(name: "a.png", data: Data([1]), machine: machine).id
    }
    /// Kept sends whose clock stands a minute after the far node typed, so an "Already sent" is of today.
    func keptThen(_ storage: DraftStorage = MemoryDraftStorage()) -> KeptSends { KeptSends(storage: storage, now: { FakeFarNode.typedAt + 60 }) }

    func makeServer() async throws -> FakeReaderServer {
        try await FakeReaderServer.start(folder: FileManager.default.temporaryDirectory.appendingPathComponent("reader-far-\(UUID().uuidString)"))
    }
    func sender(_ server: FakeReaderServer, omitOrigin: Bool = false) -> HTTPReaderSender {
        var w = HTTPReaderWriter(connection: ReaderConnection(base: server.base))
        w.omitsOrigin = omitOrigin
        return HTTPReaderSender(writer: w)
    }
    func message(_ text: String = "hello", id: String = FarSend.newID(), machine: String = "sigma", images: [String] = []) -> FarSend {
        FarSend(session: Self.sid, machine: machine, sendID: id, text: text, images: images)
    }
    /// A far sender that hears no answer, so every id stays kept.
    func unheard() async -> FixtureSender {
        let sender = FixtureSender()
        await sender.answerFar { _ in .noAnswer }
        return sender
    }
    func deliver(_ kept: KeptSends, _ message: FarSend, photos: [KeptSends.PhotoName] = [], retry: Bool = false, to sender: FarReaderSending) async -> FarVerdict {
        await kept.deliver(message, photos: photos, retry: retry, machine: "sigma-1", using: sender, timeZone: Self.utc)
    }

    @Test func theRequestCarriesTheMachineAndTheSendIdAndNothingElse() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let kept = KeptSends(storage: MemoryDraftStorage())
        let out = await deliver(kept, message("hi", id: "0000000000000001"), to: sender(server))
        #expect(out == FarVerdict(.sent(SentInfo(label: "alpha", agent: "idle", delivery: .delivered), note: nil), .settled))
        let post = try #require(server.posts.first)
        #expect(server.posts.count == 1 && post.path == "/api/transcript-reader/send" && post.tokenOK && post.originOK)
        #expect(String(decoding: try #require(server.postBodies.first), as: UTF8.self) == #"{"machine":"sigma","send_id":"0000000000000001","session_id":"\#(Self.sid)","text":"hi"}"#)
        #expect(server.farTyped == [FakeFarNode.Typed(machine: "sigma", session: Self.sid, text: "hi", images: [])])
        #expect(kept.entry("0000000000000001") == nil, "a sent message is not kept")
        let photo = try await saved(server)
        _ = await deliver(kept, message("look", id: "0000000000000002", images: [photo]), to: sender(server))
        #expect(String(decoding: try #require(server.postBodies.last), as: UTF8.self).contains(#""images":["\#(photo)"]"#))
        #expect(server.farTyped.last?.images == [photo])
    }

    @Test func aSendWithNoMachineIsNeverPosted() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        for machine in ["", "Sigma", "sigma/x", "a-machine-id-that-is-too-long"] {
            let reply = await sender(server).send(message(machine: machine))
            #expect(reply == .notSent("Not sent: no machine is named for this conversation."), "\(machine)")
        }
        #expect(server.seen.isEmpty)
    }

    @Test func anAnswerCutAfterTypingThenRetryTypesOnce() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.farFates([.cutAfterTyping])
        let kept = keptThen()
        let m = message("once only")
        let first = await deliver(kept, m, to: sender(server))
        #expect(first.bar == .back(words: "Not confirmed: sigma-1 did not answer. It may have been sent.", retry: true))
        #expect(kept.entry(m.sendID)?.unanswered == true)
        #expect(kept.find(session: Self.sid, machine: "sigma", text: "once only", photos: [])?.sendID == m.sendID, "a Send of the same words carries it too")
        let second = await deliver(kept, m, retry: true, to: sender(server))
        #expect(second.bar == .sent(SentInfo(label: "alpha", agent: "idle", delivery: .delivered), note: "Already sent at 14:02: the first try reached sigma-1. Nothing was typed again."))
        #expect(server.farTyped.count == 1 && kept.entry(m.sendID) == nil)
    }

    @Test func aPlainSendThatFindsItLandedTypesNothingUntilTheNextSend() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.farFates([.cutAfterTyping])
        let kept = keptThen()
        _ = await deliver(kept, message("again"), to: sender(server))
        let found = try #require(kept.find(session: Self.sid, machine: "sigma", text: "again", photos: []))
        let second = await deliver(kept, message("again", id: found.sendID), to: sender(server))
        #expect(second == FarVerdict(.back(words: "Already sent at 14:02: nothing was typed. Press Send again to send it once more.", retry: false), .settled, mayBeThere: true))
        #expect(server.farTyped.count == 1 && kept.find(session: Self.sid, machine: "sigma", text: "again", photos: []) == nil)
        _ = await deliver(kept, message("again"), to: sender(server))
        #expect(server.farTyped.count == 2, "only the next Send, with a new id, types it again")
    }

    @Test func aRetryWithPhotosIsToldWhatWasTyped() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.farFates([.cutAfterTyping])
        let kept = keptThen(), photo = [KeptSends.PhotoName(name: "a.png", size: 1)]
        let id = try await saved(server)
        let m = message("look", images: [id])
        _ = await deliver(kept, m, photos: photo, to: sender(server))
        let second = await deliver(kept, m, photos: photo, retry: true, to: sender(server))
        guard case .sent(let info, _) = second.bar else { Issue.record("\(second)"); return }
        #expect(info.text == "look\n\nAttached image: /far/uploads/\(id)" && server.farTyped.count == 1)
    }

    @Test func aPhotoTheMachineLostIsForgottenSoItGoesUpAgain() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let kept = KeptSends(storage: MemoryDraftStorage()), photo = [KeptSends.PhotoName(name: "a.png", size: 1)]
        let first = try await saved(server)
        let m = message("look", images: [first])
        server.farLosesPhotos("sigma")
        let out = await deliver(kept, m, photos: photo, to: sender(server))
        #expect(out.photosGone && out.bar == .back(words: "A photo is no longer on the laptop, so nothing was sent. Add it again.", retry: false))
        #expect(kept.images(m.sendID) == nil && server.farTyped.isEmpty, "the dead ids are not sent again")
        let second = try await saved(server)
        let again = await deliver(kept, message("look", id: m.sendID, images: [second]), photos: photo, to: sender(server))
        #expect(again.fate == .settled && !again.photosGone && server.farTyped.map(\.images) == [[second]])
    }

    @Test func aDroppedConnectionIsNoAnswerAndRetryTypesOnce() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.farFates([.dropped])
        let kept = KeptSends(storage: MemoryDraftStorage())
        let m = message()
        let first = await deliver(kept, m, to: sender(server))
        #expect(first == FarVerdict(.back(words: "Not confirmed: the reader did not answer. It may have been sent.", retry: true), .unanswered))
        #expect(server.posts.count == 1, "nothing retries by itself")
        let second = await deliver(kept, m, retry: true, to: sender(server))
        #expect(second.fate == .settled && server.farTyped.count == 1)
    }

    @Test func aMachineThatIsDownKeepsTheIdForALaterSendOfTheSameWords() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.farFates([.machineDown])
        let kept = KeptSends(storage: MemoryDraftStorage())
        let m = message("later")
        let first = await deliver(kept, m, to: sender(server))
        #expect(first == FarVerdict(.back(words: "sigma is not reachable, so nothing was sent. Nothing is queued for a machine that is down.", retry: false), .kept))
        let found = try #require(kept.find(session: Self.sid, machine: "sigma", text: "later", photos: []))
        #expect(found.sendID == m.sendID && !found.unanswered && server.farTyped.isEmpty)
        let second = await deliver(kept, message("later", id: found.sendID), to: sender(server))
        #expect(second.fate == .settled && server.farTyped.count == 1)
    }

    @Test func aRetryWhileTheLinkIsStillDownKeepsTheDoubtAndALaterOneTypesNothingAgain() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.farFates([.cutAfterTyping, .machineDown])
        let kept = KeptSends(storage: MemoryDraftStorage())
        let m = message()
        _ = await deliver(kept, m, to: sender(server))
        let down = await deliver(kept, m, retry: true, to: sender(server))
        #expect(down == FarVerdict(.back(words: "Not confirmed: the first try may have been sent. sigma-1 is not reachable now.", retry: true), .kept))
        #expect(kept.entry(m.sendID)?.unanswered == true, "the refusal does not clear the doubt")
        let back = await deliver(kept, m, retry: true, to: sender(server))
        #expect(back.fate == .settled && server.farTyped.count == 1)
    }

    @Test func aSilentFarHerdrEndsAsMaybeSentAndOnlyANewSendTypes() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.farFates([.herdrSilent])
        let kept = KeptSends(storage: MemoryDraftStorage())
        let m = message("slow")
        let first = await deliver(kept, m, to: sender(server))
        #expect(first == FarVerdict(.back(words: "Herdr did not answer in time; check the pane before sending again.", retry: false), .kept, mayBeThere: true))
        let second = await deliver(kept, m, to: sender(server))
        guard case .back(let words, let retry) = second.bar else { Issue.record("\(second)"); return }
        #expect(words.hasPrefix("A message with this id was being typed") && !retry && second.fate == .settled)
        #expect(kept.find(session: Self.sid, machine: "sigma", text: "slow", photos: []) == nil && server.farTyped.isEmpty)
    }

    @Test func aRefusedSendFreesItsIdAndAnUntakenOneEndsIt() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.farFates([.refused(status: 409, code: "agent_blocked", message: "The agent is waiting."), .delivered, .notDelivered])
        let kept = KeptSends(storage: MemoryDraftStorage())
        let m = message()
        let blocked = await deliver(kept, m, to: sender(server))
        #expect(blocked.bar == .back(words: "The agent is waiting.", retry: false) && server.farTyped.isEmpty)
        #expect(await deliver(kept, m, to: sender(server)).fate == .settled)
        let untaken = await deliver(kept, message("second"), to: sender(server))
        #expect(untaken.bar == .back(words: SendRefusal.notTaken("alpha"), retry: false) && untaken.fate == .settled && server.farTyped.count == 2)
    }

    @Test func theSamePhotosUploadedAgainAfterARestartAreRefusedNotTypedAgain() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.farFates([.cutAfterTyping])
        let storage = MemoryDraftStorage(), photo = [KeptSends.PhotoName(name: "a.png", size: 10)]
        let first = try await saved(server), second = try await saved(server)
        let m = message("look", images: [first])
        _ = await deliver(KeptSends(storage: storage), m, photos: photo, to: sender(server))
        let after = KeptSends(storage: storage)
        let found = try #require(after.find(session: Self.sid, machine: "sigma", text: "look", photos: photo))
        #expect(found.sendID == m.sendID && found.unanswered && after.images(found.sendID) == nil, "the photo ids do not outlive the app")
        let out = await deliver(after, message("look", id: found.sendID, images: [second]), photos: photo, to: sender(server))
        #expect(out.bar == .back(words: FarSendRules.lookFirst, retry: false) && out.fate == .settled && server.farTyped.count == 1)
    }

    @Test func theSameWordsForTwoMachinesAreTwoMessages() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.farFates([.cutAfterTyping, .cutAfterTyping])
        let kept = KeptSends(storage: MemoryDraftStorage())
        let sigma = message("both"), mini = message("both", machine: "mini")
        _ = await deliver(kept, sigma, to: sender(server))
        _ = await deliver(kept, mini, to: sender(server))
        #expect(kept.find(session: Self.sid, machine: "sigma", text: "both", photos: [])?.sendID == sigma.sendID)
        #expect(kept.find(session: Self.sid, machine: "mini", text: "both", photos: [])?.sendID == mini.sendID)
        #expect(server.farTyped.map(\.machine) == ["sigma", "mini"])
    }

    @Test func aGuardRefusalIsNotSentAndKeepsTheIdWithNoDoubt() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        let kept = KeptSends(storage: MemoryDraftStorage())
        let m = message()
        let out = await deliver(kept, m, to: sender(server, omitOrigin: true))
        guard case .back(let words, let retry) = out.bar else { Issue.record("\(out)"); return }
        #expect(words.contains("refused") && !retry && out.fate == .kept && kept.entry(m.sendID)?.unanswered == false && server.farTyped.isEmpty)
    }

    @Test func aSuccessThatIsNotJsonSaysNothingAboutWhatHappened() async throws {
        let server = try await makeServer()
        defer { server.stop() }
        server.answerPost("send", status: 200, body: "<html>proxy</html>")
        #expect(await sender(server).send(message()) == .noAnswer)
    }

    @Test func aFarSendWaitsLongerThanTheLinkAndTheWriter() async throws {
        let writer = WaitWriter()
        _ = await HTTPReaderSender(writer: writer).send(message())
        _ = await HTTPReaderSender(writer: writer).send(session: Self.sid, text: "x", images: [])
        _ = try await HTTPPhotoUploader(writer: writer).upload(name: "a.png", data: Data([1]), machine: "sigma")
        _ = try await HTTPPhotoUploader(writer: writer).upload(name: "a.png", data: Data([1]), machine: nil)
        #expect(writer.waits == ["far send": 75, "send": 45, "far upload": 130, "upload": 60])
    }

    // MARK: The kept ids

    @Test func theIdIsKeptAsUnansweredBeforeTheMessageLeaves() async throws {
        let storage = MemoryDraftStorage(), seen = Noted()
        let m = message()
        _ = await deliver(KeptSends(storage: storage), m, to: Looking { seen.unanswered = KeptSends(storage: storage).entry(m.sendID)?.unanswered })
        #expect(seen.unanswered == true, "an app that quits mid-send still knows the words may be there")
    }

    @Test func otherPhotosWithTheSameWordsAreNoticedWhileTheDoubtLasts() async throws {
        let kept = KeptSends(storage: MemoryDraftStorage())
        let silent = await unheard()
        let photo = [KeptSends.PhotoName(name: "a.png", size: 10)], other = [KeptSends.PhotoName(name: "b.png", size: 10)]
        _ = await deliver(kept, message("look", images: ["x"]), photos: photo, to: silent)
        #expect(kept.otherPhotos(session: Self.sid, machine: "sigma", text: "look", photos: other))
        #expect(!kept.otherPhotos(session: Self.sid, machine: "sigma", text: "look", photos: photo))
        #expect(!kept.otherPhotos(session: Self.sid, machine: "mini", text: "look", photos: other))
        let entry = try #require(kept.find(session: Self.sid, machine: "sigma", text: "look", photos: photo))
        #expect(kept.images(entry.sendID) == ["x"], "Retry sends the same ids")
        let calls = await silent.farCalls
        #expect(calls.map(\.images) == [["x"]])
    }

    @Test func atMostTwentyAreKeptForSevenDays() async throws {
        var now = 1_000_000.0
        let kept = KeptSends(storage: MemoryDraftStorage(), now: { now })
        let silent = await unheard()
        for n in 1...21 { _ = await deliver(kept, message("m\(n)"), to: silent) }
        #expect(kept.find(session: Self.sid, machine: "sigma", text: "m1", photos: []) == nil, "the oldest goes")
        let second = try #require(kept.find(session: Self.sid, machine: "sigma", text: "m2", photos: []))
        now += 6 * 86_400
        _ = await deliver(kept, message("m2", id: second.sendID), retry: true, to: silent)
        #expect(kept.entry(second.sendID)?.at == 1_000_000, "a later try does not make the first one younger")
        now += 1 * 86_400
        #expect(kept.entry(second.sendID) == nil && kept.find(session: Self.sid, machine: "sigma", text: "m21", photos: []) == nil)
    }

    @Test func theSevenDaysCountFromTheFirstTryThatMayBeThere() async {
        var now = 1_000_000.0
        let kept = KeptSends(storage: MemoryDraftStorage(), now: { now })
        let far = FixtureSender()
        await far.answerFar { _ in .refused(status: 503, code: "peer_down", message: "sigma is not reachable, so nothing was sent.") }
        let m = message()
        _ = await deliver(kept, m, to: far)
        now += 6.9 * 86_400
        await far.answerFar { _ in .noAnswer }
        _ = await deliver(kept, m, to: far)
        now += 86_400
        #expect(kept.entry(m.sendID)?.unanswered == true, "the far ledger still knows it: its days began with that try")
    }

    @Test func aRetryWhoseKeptSendHasGoneSendsNothing() async {
        var now = 1_000_000.0
        let kept = KeptSends(storage: MemoryDraftStorage(), now: { now })
        let far = await unheard()
        let m = message()
        _ = await deliver(kept, m, to: far)
        now += 8 * 86_400
        let out = await deliver(kept, m, retry: true, to: far)
        #expect(out == FarVerdict(.back(words: FarSendRules.lookFirst, retry: false), .settled, mayBeThere: true))
        let tries = await far.farCalls.count
        #expect(tries == 1 && kept.entry(m.sendID) == nil, "the far ledger may have forgotten the id too")
    }

    @Test func aKeptIdKeepsThePhotoNamesItStartedWith() async {
        let kept = KeptSends(storage: MemoryDraftStorage())
        let far = await unheard()
        let photo = [KeptSends.PhotoName(name: "a.png", size: 10)]
        let m = message("look", images: ["x"])
        _ = await deliver(kept, m, photos: photo, to: far)
        _ = await deliver(kept, m, photos: [], retry: true, to: far)
        #expect(kept.find(session: Self.sid, machine: "sigma", text: "look", photos: photo)?.sendID == m.sendID, "a Send of the same photos still carries it")
    }

    @Test func aMessageOlderThanSevenDaysLeavesTheStorage() async {
        var now = 1_000_000.0
        let storage = MemoryDraftStorage()
        _ = await deliver(KeptSends(storage: storage, now: { now }), message(), to: await unheard())
        #expect(!storage.items.isEmpty)
        now += 8 * 86_400
        _ = KeptSends(storage: storage, now: { now })
        #expect(storage.items.isEmpty)
    }

    @Test func aWordsOnlySendHasNoPhotosToLoseInARestart() async {
        let storage = MemoryDraftStorage()
        let m = message()
        _ = await deliver(KeptSends(storage: storage), m, to: await unheard())
        #expect(KeptSends(storage: storage).images(m.sendID) == [])
    }

    @Test func aStorageThatRefusesStillRemembersWhileTheAppRuns() async throws {
        let storage = MemoryDraftStorage()
        storage.refuses = true
        let kept = KeptSends(storage: storage)
        let m = message()
        _ = await deliver(kept, m, to: await unheard())
        #expect(kept.entry(m.sendID)?.unanswered == true && storage.items.isEmpty)
    }

    @Test func aNewSendIdIsOneTheLedgerTakes() {
        let a = FarSend.newID(), b = FarSend.newID()
        #expect(a != b && a.range(of: "^[0-9A-Za-z_-]{16,64}\\z", options: .regularExpression) != nil)
    }
}
