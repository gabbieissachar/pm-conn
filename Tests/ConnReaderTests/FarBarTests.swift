import Testing
import Foundation
import ConnDictation
@testable import ConnReader

/// A far sender that answers nothing until the test lets it: a message on its way while the person writes, or when the app quits. Then it gives
/// `replies` in order; the last one stays.
private actor Hanging: ReaderSending, FarReaderSending {
    private(set) var sent: [FarSend] = []
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let replies: Script
    init(_ replies: [FarReply] = [.noAnswer]) { self.replies = Script(replies) }
    func send(_ message: FarSend) async -> FarReply {
        sent.append(message)
        await withCheckedContinuation { waiting.append($0) }
        return replies.next()
    }
    func send(session: String, text: String, images: [String]) async -> SendOutcome { .notSent("Not used.") }
    func release() { waiting.forEach { $0.resume() }; waiting = [] }
}

/// The far answers a test gives, in order; the last one stays.
private final class Script: @unchecked Sendable {
    private let lock = NSLock()
    private var replies: [FarReply]
    init(_ replies: [FarReply]) { self.replies = replies }
    func next() -> FarReply { lock.withLock { replies.count > 1 ? replies.removeFirst() : replies[0] } }
}

private final class Uploads: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    var fails: Set<Int> = []
    func answer(_ name: String, _ size: Int) throws -> UploadedPhoto {
        let n = lock.withLock { count += 1; return count }
        if fails.contains(n) { throw PhotoUploadError(words: "sigma-1 is not reachable, so \(name) was not saved.") }
        return UploadedPhoto(id: "saved-\(n)", bytes: size, type: "image/png")
    }
}

/// A dictation host that only records what the model asks of it.
@MainActor private final class QuietHost: DictationHost {
    var sent: [DictationPageMessage] = []
    func send(_ message: DictationPageMessage) { sent.append(message) }
}

/// An upload that is still running: it ends only when the test lets it, and fails unless `saves`.
private actor SlowUploader: PhotoUploading {
    private(set) var started = 0
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private let saves: Bool
    init(saves: Bool = false) { self.saves = saves }
    func upload(name: String, data: Data, machine: String?) async throws -> UploadedPhoto {
        started += 1
        await withCheckedContinuation { waiting.append($0) }
        guard saves else { throw PhotoUploadError(words: "The test ended.") }
        return UploadedPhoto(id: "saved-\(name)", bytes: data.count, type: "image/png")
    }
    func release() { waiting.forEach { $0.resume() }; waiting = [] }
}

/// The message bar on a conversation of a linked machine (multi-machine slice X2): where a message goes, what an answer leaves in the box, Retry,
/// a restart, two bars and photos. The senders are stand-ins, or the app's own against the stand-in reader: nothing reaches a real reader, machine
/// or pane.
@MainActor @Suite("Message bar: another machine's conversation", .serialized) struct FarBarTests {
    nonisolated static let sid = FakeFarNode.session
    static let localID = BarFixtures.other
    static let otherFar = "cccccccc-0000-4000-8000-000000000003"

    func far(_ id: String = sid, machine: String = "sigma", pane: String? = "far-review", live: Bool = true, status: String? = "working",
             ids: [String]? = nil) -> LiveIndex.Entry {
        LiveIndex.Entry(id: id, ids: ids ?? [id], object: "m/\(machine)/s/\(id).json", stamp: "1", pane: pane, paneLive: live, machine: machine, paneStatus: status)
    }
    var local: LiveIndex.Entry { BarFixtures.entry(Self.localID) }

    nonisolated static func machines(sigma: MachineStatus.Status = .up, caps: [String] = ["send", "upload"]) -> [MachineStatus] {
        [MachineStatus(id: "here", isSelf: true),
         MachineStatus(id: "sigma", label: "sigma-1", status: sigma, since: sigma == .up ? nil : 1_800_000_000, caps: caps),
         MachineStatus(id: "lab-2", caps: ["send", "upload"])]
    }

    func bar(_ sender: ReaderSending? = FixtureSender(), clock: ManualClock? = nil, storage: DraftStorage = MemoryDraftStorage(),
             entry: LiveIndex.Entry? = nil, gate: SendGate = OpenSendGate()) -> (MessageBarModel, ManualClock) {
        let (bar, clock) = BarFixtures.bar(sender: sender, clock: clock, gate: gate, storage: storage, entry: entry ?? far())
        bar.machines = Self.machines()
        return (bar, clock)
    }

    /// Types, presses Send, ends the window and lets the request finish.
    func send(_ bar: MessageBarModel, _ clock: ManualClock, _ text: String? = nil) async throws {
        if let text { bar.text = text }
        bar.press()
        clock.advance(5)
        try await BarFixtures.settle(bar)
    }
    func retry(_ bar: MessageBarModel) async throws {
        bar.retry()
        try await BarFixtures.settle(bar)
    }
    func answering(_ replies: [FarReply]) async -> FixtureSender {
        let sender = FixtureSender(), script = Script(replies)
        await sender.answerFar { _ in script.next() }
        return sender
    }
    static let delivered = FarReply.answered(SentInfo(label: "far-review", agent: "working", delivery: .delivered), already: false, at: nil)

    func server() async throws -> FakeReaderServer {
        try await FakeReaderServer.start(folder: FileManager.default.temporaryDirectory.appendingPathComponent("reader-farbar-\(UUID().uuidString)"))
    }
    func writer(_ server: FakeReaderServer) -> HTTPReaderWriter { HTTPReaderWriter(connection: ReaderConnection(base: server.base)) }

    func photos(_ bar: MessageBarModel) -> PhotosExtension { bar.extensions.compactMap { $0 as? PhotosExtension }.first! }
    func add(_ bar: MessageBarModel, _ name: String = "a.png") -> Bool {
        photos(bar).add([PickedFile(name: name, type: "image/png", data: Data([1, 2, 3]))])
    }

    // MARK: Where it goes

    @Test func aSendNamesItsMachineAndASendID() async throws {
        let sender = await answering([Self.delivered])
        let (bar, clock) = bar(sender)
        #expect(bar.disabledReason == nil && bar.boxEnabled && bar.toLine == "To far-review on sigma-1 \u{00B7} working")
        bar.text = "hello"
        bar.press()
        #expect(bar.dockStatus()?.words == "Sending in 5 s \u{00B7} Undo takes it back")
        #expect(await sender.farCalls.isEmpty, "nothing leaves inside the window")
        clock.advance(5)
        try await BarFixtures.settle(bar)
        let calls = await sender.farCalls
        #expect(calls.count == 1 && calls.first?.machine == "sigma" && calls.first?.session == Self.sid && calls.first?.text == "hello")
        #expect((calls.first?.sendID.count ?? 0) >= 16)
        #expect(await sender.calls.isEmpty, "nothing goes to this Mac's route")
        #expect(bar.text == "" && bar.dockStatus()?.words.hasPrefix("Sent to far-review at ") == true && !bar.canRetry)
        #expect(bar.pendingCopies(turns: []).count == 1)
    }

    @Test func thisMacsGateIsNotAskedAboutAnotherMachinesConversation() async throws {
        struct No: SendGate {
            func readiness(for entry: LiveIndex.Entry) -> SendReadiness { .refused("This Mac's agent is busy.") }
            func stateWord(for entry: LiveIndex.Entry) -> String? { "blocked" }
        }
        let (bar, _) = bar(entry: far(status: "idle"), gate: No())
        #expect(bar.disabledReason == nil && bar.toLine == "To far-review on sigma-1 \u{00B7} idle")
        bar.setConversation(local)
        #expect(bar.disabledReason == "This Mac's agent is busy.")
    }

    @Test func movingToAnotherConversationDuringTheWindowDoesNotRedirect() async throws {
        let sender = await answering([Self.delivered])
        let (bar, clock) = bar(sender)
        bar.text = "for the far one"
        bar.press()
        bar.setConversation(local)
        clock.advance(5)
        try await BarFixtures.settle(bar)
        #expect(await sender.farCalls.map(\.machine) == ["sigma"])
        #expect(await sender.calls.isEmpty)
        // And a message of this Mac stays here when the box moves to a far conversation.
        bar.text = "for this Mac"
        bar.press()
        bar.setConversation(far())
        clock.advance(5)
        try await BarFixtures.settle(bar)
        #expect(await sender.calls.map(\.session) == [Self.localID])
        #expect(await sender.farCalls.count == 1)
    }

    @Test func aConversationThatMovesMachineDuringTheWindowDoesNotRedirect() async throws {
        let sender = await answering([Self.delivered])
        let (bar, clock) = bar(sender)
        bar.text = "where I pressed"
        bar.press()
        bar.setConversation(far(machine: "lab-2"))
        clock.advance(5)
        try await BarFixtures.settle(bar)
        #expect(await sender.farCalls.map(\.machine) == ["sigma"])
    }

    @Test func aMachineThatDropsDuringTheWindowStillGetsTheMessageAndItsNo() async throws {
        let words = "sigma is not reachable, so nothing was sent. Nothing is queued for a machine that is down."
        let sender = await answering([.refused(status: 503, code: "peer_down", message: words)])
        let (bar, clock) = bar(sender)
        bar.text = "are you there"
        bar.press()
        bar.machines = Self.machines(sigma: .down)
        clock.advance(5)
        try await BarFixtures.settle(bar)
        #expect(await sender.farCalls.map(\.machine) == ["sigma"])
        #expect(bar.text == "are you there" && bar.resultText == words && !bar.canRetry)
    }

    @Test func twoSendsToTwoMachinesKeepTheirOwnMachineAndID() async throws {
        let sender = await answering([.noAnswer])
        let (bar, clock) = bar(sender)
        try await send(bar, clock, "one")
        bar.setConversation(far(Self.otherFar, machine: "lab-2", pane: "far-build"))
        try await send(bar, clock, "two")
        let calls = await sender.farCalls
        #expect(calls.map(\.machine) == ["sigma", "lab-2"] && calls.map(\.text) == ["one", "two"] && calls.first?.sendID != calls.last?.sendID)
        #expect(bar.text == "two" && bar.canRetry)
        bar.setConversation(far())
        #expect(bar.text == "one" && bar.canRetry, "each conversation keeps its own words and Retry")
    }

    // MARK: Retry

    @Test func anUnconfirmedSendPutsTheWordsBackAndRetryTypesOnce() async throws {
        let server = try await server()
        defer { server.stop() }
        server.farFates([.cutAfterTyping])
        let (bar, clock) = bar(HTTPReaderSender(writer: writer(server)))
        try await send(bar, clock, "once")
        #expect(bar.text == "once" && bar.resultText == "Not confirmed: sigma-1 did not answer. It may have been sent.")
        #expect(bar.canRetry && bar.dockStatus()?.bad == true)
        bar.retry()
        #expect(bar.sendingHere && bar.text == "" && !bar.canRetry, "no second Undo window: it leaves at once")
        try await BarFixtures.settle(bar)
        #expect(server.farTyped.count == 1 && server.posts.count == 2)
        #expect(bar.text == "" && !bar.canRetry)
        #expect(bar.dockStatus()?.words.hasPrefix("Already sent") == true)
        #expect(bar.dockStatus()?.words.hasSuffix(": the first try reached sigma-1. Nothing was typed again.") == true)
        #expect(bar.pendingCopies(turns: []).isEmpty, "the copy would be matched by a time after the first try")
    }

    @Test func aReplyToAFarTurnCarriesItsPointerThroughTheSendAndItsRetry() async throws {
        let sender = await answering([.noAnswer, Self.delivered])
        let (bar, clock) = bar(sender)
        #expect(bar.pointAtReply(turn: Turn(uid: "u1", at: 1_800_000_000, message: "Raise it?", reply: "The retry count is 3.", replyAt: 1_800_000_000)))
        let pointer = try #require(bar.target?.pointer)
        try await send(bar, clock, "make it 5")
        var calls = await sender.farCalls
        #expect(calls.count == 1 && calls.first?.machine == "sigma" && calls.first?.session == Self.sid)
        #expect(!pointer.isEmpty && calls.first?.text.hasPrefix(pointer) == true && calls.first?.text.hasSuffix("make it 5") == true, "\(calls.first?.text ?? "none")")
        // No answer: the words and the pointer are back, and Retry is the same send.
        #expect(bar.text == "make it 5" && bar.target?.pointer == pointer && bar.canRetry)
        try await retry(bar)
        calls = await sender.farCalls
        #expect(calls.count == 2 && calls.last?.sendID == calls.first?.sendID && calls.last?.text == calls.first?.text && calls.last?.machine == "sigma")
        #expect(bar.text == "" && bar.target == nil)
        #expect(await sender.calls.isEmpty, "nothing goes to this Mac's route")
    }

    @Test func aRetryThatFailsPutsTheWordsBackAndStays() async throws {
        let sender = await answering([.noAnswer])
        let (bar, clock) = bar(sender)
        try await send(bar, clock, "again")
        try await retry(bar)
        #expect(bar.text == "again" && bar.canRetry)
        #expect(bar.resultText == "Not confirmed: the first try may have been sent. No answer came back this time either.")
        let calls = await sender.farCalls
        #expect(calls.count == 2 && calls[0].sendID == calls[1].sendID && calls[0].text == calls[1].text)
    }

    @Test func typingPutsRetryAwayAndTheSameWordsStillCarryTheID() async throws {
        let sender = await answering([.noAnswer])
        let (bar, clock) = bar(sender)
        try await send(bar, clock, "once")
        bar.text = "once more"
        #expect(!bar.canRetry && bar.resultText == nil)
        bar.retry()
        try await send(bar, clock, "once")
        try await send(bar, clock, "something else")
        let calls = await sender.farCalls
        #expect(calls.map(\.text) == ["once", "once", "something else"], "Retry with no offer sends nothing")
        #expect(calls[0].sendID == calls[1].sendID && calls[2].sendID != calls[0].sendID)
    }

    @Test func aNoticeDoesNotTakeRetryAway() async throws {
        let (bar, clock) = bar(await answering([.noAnswer]))
        try await send(bar, clock, "once")
        bar.notify("Copied.")
        #expect(bar.canRetry && bar.dockStatus()?.words == "Copied.")
        clock.advance(5)
        #expect(bar.dockStatus()?.words.hasPrefix("Not confirmed") == true)
    }

    @Test func noRetryOnceTheConversationHasANewSessionID() async throws {
        let (bar, clock) = bar(await answering([.noAnswer]))
        try await send(bar, clock, "once")
        #expect(bar.canRetry)
        bar.setConversation(far(Self.otherFar, ids: [Self.otherFar, Self.sid]))
        #expect(bar.text == "once" && !bar.canRetry)
    }

    @Test func aPlainSendThatFindsItLandedPutsTheWordsBackWithNoRetry() async throws {
        let (bar, clock) = bar(await answering([.answered(SentInfo(label: "far-review"), already: true, at: nil), Self.delivered]))
        try await send(bar, clock, "once")
        #expect(bar.text == "once" && !bar.canRetry)
        #expect(bar.resultText == "Already sent: nothing was typed. Press Send again to send it once more.")
    }

    @Test func maybeSentAndNotTakenPutTheWordsBackWithNoRetry() async throws {
        let ledger = "A message with this id was being typed at 14:02 UTC and it is not known whether it reached the pane, so nothing was typed again."
        for reply in [FarReply.refused(status: 409, code: "maybe_sent", message: ledger), .answered(SentInfo(label: "far-review", delivery: .notDelivered), already: false, at: nil)] {
            let (bar, clock) = bar(await answering([reply]))
            try await send(bar, clock, "careful")
            #expect(bar.text == "careful" && !bar.canRetry && bar.resultText != nil)
        }
    }

    // MARK: A restart

    @Test func wordsOnTheirWayWhenTheAppQuitComeBackWithRetry() async throws {
        let storage = MemoryDraftStorage(), hanging = Hanging()
        let (first, clock) = bar(hanging, storage: storage)
        first.text = "do not lose me"
        first.press()
        clock.advance(5)
        for _ in 0..<500 { if await hanging.sent.count == 1 { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        let id = try #require(await hanging.sent.first?.sendID)
        #expect(first.text == "")
        // A new launch on the same storage.
        let sender = await answering([Self.delivered])
        let (again, _) = bar(sender, clock: clock, storage: storage)
        #expect(again.text == "do not lose me" && again.canRetry)
        #expect(again.resultText == "Not confirmed: an earlier try of this message may have been sent.")
        try await retry(again)
        let calls = await sender.farCalls
        #expect(calls.map(\.sendID) == [id] && calls.map(\.text) == ["do not lose me"] && again.text == "")
        await hanging.release()
    }

    @Test func wordsAreGivenBackOnce() async throws {
        let storage = MemoryDraftStorage(), hanging = Hanging()
        let (first, clock) = bar(hanging, storage: storage)
        first.text = "once"
        first.press()
        clock.advance(5)
        for _ in 0..<500 { if await hanging.sent.count == 1 { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        let (again, _) = bar(FixtureSender(), clock: clock, storage: storage)
        #expect(again.text == "once")
        again.text = ""
        again.setConversation(local)
        again.setConversation(far())
        #expect(again.text == "" && !again.canRetry && again.resultText == nil, "words the person removed stay removed")
        await hanging.release()
    }

    @Test func wordsComeBackBesideADraftWrittenMeanwhile() async throws {
        let storage = MemoryDraftStorage(), hanging = Hanging()
        let (first, clock) = bar(hanging, storage: storage)
        first.text = "the sent one"
        first.press()
        clock.advance(5)
        for _ in 0..<500 { if await hanging.sent.count == 1 { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        first.text = "the next one"
        let sender = await answering([Self.delivered])
        let (again, _) = bar(sender, clock: clock, storage: storage)
        #expect(again.text == "the next one" && batch(again).items.isEmpty, "they do not join what was written since")
        #expect(again.uncertainText == "the sent one" && again.canRetry, "nothing typed is lost")
        try await retry(again)
        let ids = await hanging.sent.map(\.sendID)
        #expect(await sender.farCalls.map(\.sendID) == ids)
        #expect(await sender.farCalls.map(\.text) == ["the sent one"])
        #expect(again.text == "the next one" && again.uncertainText == nil)
        await hanging.release()
    }

    @Test func aFailedSendKeepsItsRetryAcrossARestartWhileTheBoxHoldsIt() async throws {
        let storage = MemoryDraftStorage()
        let (first, clock) = bar(await answering([.noAnswer]), storage: storage)
        try await send(first, clock, "once")
        let (again, _) = bar(FixtureSender(), clock: clock, storage: storage)
        #expect(again.text == "once" && again.canRetry, "not put in the box twice")
        let (edited, _) = bar(FixtureSender(), clock: clock, storage: storage)
        edited.text = "other words"
        edited.setConversation(local)
        let (later, _) = bar(FixtureSender(), clock: clock, storage: storage)
        #expect(later.text == "other words" && !later.canRetry && later.resultText == nil)
    }

    @Test func aPhotoMessageGetsNoRetryAfterARestart() async throws {
        let storage = MemoryDraftStorage()
        let (first, clock) = bar(await answering([.noAnswer]), storage: storage)
        first.uploader = FixtureUploader()
        #expect(add(first))
        try await send(first, clock, "look")
        #expect(first.canRetry)
        let (again, _) = bar(FixtureSender(), clock: clock, storage: storage)
        #expect(again.text == "look" && !again.canRetry && photos(again).photos.isEmpty)
        #expect(again.resultText == "Not confirmed: an earlier try of this message may have been sent. Its photos are no longer held: look at the pane before you send it again.")
    }

    // MARK: Writes off, and two bars

    @Test func withWritesOffTheBoxTakesADraftAndNothingLeaves() async throws {
        let sender = await answering([Self.delivered])
        let (bar, clock) = bar(nil)
        bar.onTurnOn = {}
        bar.text = "later"
        #expect(bar.boxEnabled && bar.canTurnOn && !bar.canSend && bar.disabledReason == WritesWords.barOff && !bar.canRetry)
        bar.press()
        bar.sender = sender
        bar.press()
        bar.sender = nil   // Writes off inside the window.
        clock.advance(10)
        #expect(bar.text == "later" && bar.resultText == WritesWords.heldAndOff)
        #expect(await sender.farCalls.isEmpty)
    }

    @Test func aWatchColumnSeesTheSendAndItsRetry() async throws {
        let sender = await answering([.noAnswer, Self.delivered])
        let (reader, clock) = bar(sender)
        let column = MessageBarModel(clock: clock, drafts: reader.drafts, sender: nil, hold: reader.hold)
        column.followSender(of: reader)
        column.machines = Self.machines()
        column.setConversation(far())
        reader.text = "from the reader"
        reader.press()
        #expect(column.heldHere && !column.canSend)
        clock.advance(5)
        try await BarFixtures.settle(reader)
        #expect(column.text == "from the reader" && column.canRetry && column.resultText == reader.resultText)
        column.retry()
        #expect(reader.sendingHere && !reader.canRetry, "one message of a conversation at a time")
        try await BarFixtures.settle(column)
        let calls = await sender.farCalls
        #expect(calls.count == 2 && calls[0].sendID == calls[1].sendID)
        #expect(reader.text == "" && !reader.canRetry && !column.canRetry)
    }

    // MARK: Why Send is off

    @Test func theMachineAndItsPaneSayWhySendIsOff() async throws {
        let sender = await answering([Self.delivered])
        let (bar, clock) = bar(sender)
        bar.text = "kept"
        func reason(_ entry: LiveIndex.Entry, _ machines: [MachineStatus] = FarBarTests.machines()) -> String? {
            bar.machines = machines
            bar.setConversation(entry)
            return bar.disabledReason
        }
        #expect(reason(far(machine: "ghost")) == "This session runs on ghost, which this reader does not list. Copy still works.")
        #expect(reason(far(), Self.machines(sigma: .needsUpdate)) == "sigma-1 needs an update before it can take a Send from here. Copy still works.")
        #expect(reason(far(), Self.machines(sigma: .down)) == "sigma-1 is not reachable since \(MachineLine.clock(1_800_000_000, timeZone: .current)): Send is off, nothing is queued.")
        #expect(reason(far(), Self.machines(caps: ["files"])) == "sigma-1's copy of the node is older than this one and cannot take a Send yet: copy it again. Copy still works.")
        #expect(reason(far(live: false)) == "No live Herdr pane of sigma-1 runs this session. Copy still works.")
        #expect(reason(far(pane: nil)) == "No live Herdr pane of sigma-1 runs this session. Copy still works.")
        #expect(reason(far(status: "blocked")) == "far-review is at a permission prompt or question. Answer it in Herdr first.")
        bar.permissionOpen = { true }
        #expect(bar.disabledReason == SendNames.askBlockedReason("far-review", open: true))
        bar.permissionOpen = { false }
        #expect(reason(far(status: "unknown")) == "Herdr cannot tell what far-review is doing (it may be suspended to a shell). Check the pane first.")
        #expect(reason(far(status: nil)) == reason(far(status: "unknown")))
        #expect(bar.boxEnabled && bar.text == "kept" && !bar.canSend)
        bar.press()
        clock.advance(10)
        #expect(await sender.farCalls.isEmpty)
        for status in ["idle", "working", "done"] { #expect(reason(far(status: status)) == nil, "\(status)") }
    }

    @Test func aCommandsQuestionNamesTheMachine() async throws {
        let (bar, _) = bar()
        bar.text = "/clear"
        bar.press()
        #expect(bar.commandQuestion.hasPrefix("Send /clear to far-review on sigma-1?"))
    }

    // MARK: Photos

    @Test func photosAreSavedOnTheMachineOfTheHeldMessage() async throws {
        let sender = await answering([Self.delivered]), uploader = FixtureUploader()
        let (bar, clock) = bar(sender)
        bar.uploader = uploader
        #expect(add(bar))
        bar.press()
        bar.setConversation(local)
        clock.advance(5)
        try await BarFixtures.settle(bar)
        #expect(await uploader.machines == ["sigma"])
        #expect(await sender.farCalls.map(\.images) == [["saved-a.png"]])
        #expect(await sender.farCalls.map(\.text) == [""], "a message of photos alone")
    }

    @Test func aRetryNamesTheSavedPhotosAndUploadsNothing() async throws {
        let server = try await server()
        defer { server.stop() }
        server.farFates([.cutAfterTyping])
        let (bar, clock) = bar(HTTPReaderSender(writer: writer(server)))
        bar.uploader = HTTPPhotoUploader(writer: writer(server))
        #expect(add(bar))
        try await send(bar, clock, "look")
        #expect(bar.canRetry && photos(bar).photos.count == 1)
        try await retry(bar)
        #expect(server.posts.filter { $0.path.hasSuffix("/upload") }.count == 1)
        #expect(server.farTyped.count == 1 && photos(bar).photos.isEmpty && bar.text == "")
    }

    @Test func theSameFilesPickedAgainGoUnderTheSameIDs() async throws {
        let sender = await answering([.noAnswer]), uploader = FixtureUploader()
        let (bar, clock) = bar(sender)
        bar.uploader = uploader
        #expect(add(bar))
        try await send(bar, clock, "look")
        photos(bar).remove(key: try #require(photos(bar).photos.first?.key))
        #expect(!bar.canRetry, "a photo less is another message")
        #expect(add(bar))
        try await send(bar, clock)
        #expect(await uploader.uploads == ["a.png"], "nothing is uploaded again")
        let calls = await sender.farCalls
        #expect(calls.count == 2 && calls[0].sendID == calls[1].sendID && calls[0].images == calls[1].images)
    }

    @Test func aPhotoTheMachineLostGoesUpAgain() async throws {
        let gone = "A photo is no longer on the laptop, so nothing was sent. Add it again."
        let sender = await answering([.refused(status: 409, code: "image_gone", message: gone), Self.delivered])
        let uploads = Uploads()
        let (bar, clock) = bar(sender)
        bar.uploader = FixtureUploader { try uploads.answer($0, $1) }
        #expect(add(bar))
        try await send(bar, clock, "look")
        #expect(bar.text == "look" && bar.resultText == gone && photos(bar).photos.count == 1)
        try await send(bar, clock)
        #expect(await sender.farCalls.map(\.images) == [["saved-1"], ["saved-2"]])
    }

    @Test func aFailedUploadAfterAnUnconfirmedTryKeepsRetry() async throws {
        let gone = "A photo is no longer on the laptop, so nothing was sent. Add it again."
        let sender = await answering([.noAnswer, .refused(status: 409, code: "image_gone", message: gone), Self.delivered])
        let uploads = Uploads()
        uploads.fails = [2]
        let (bar, clock) = bar(sender)
        bar.uploader = FixtureUploader { try uploads.answer($0, $1) }
        #expect(add(bar))
        try await send(bar, clock, "look")
        try await retry(bar)
        #expect(bar.resultText == "Not confirmed: the first try may have been sent. \(gone)" && bar.canRetry)
        try await retry(bar)
        #expect(bar.resultText == "Not confirmed: the first try may have been sent. sigma-1 is not reachable, so a.png was not saved.")
        #expect(bar.canRetry && bar.text == "look" && photos(bar).photos.count == 1)
        #expect(await sender.farCalls.count == 2, "a photo that did not upload stops the send")
        try await retry(bar)
        let calls = await sender.farCalls
        #expect(calls.count == 3 && Set(calls.map(\.sendID)).count == 1 && calls[2].images == ["saved-3"])
        #expect(bar.text == "" && photos(bar).photos.isEmpty)
    }

    @Test func aMachineThatTakesNoPhotosSaysSo() async throws {
        let (bar, _) = bar()
        bar.uploader = FixtureUploader()
        let why = "sigma-1's copy of the node is older than this one and cannot take photos yet: copy it again."
        #expect(add(bar))
        bar.machines = Self.machines(caps: ["send"])
        #expect(bar.disabledReason == why && !bar.canSend)
        #expect(!photos(bar).canAdd && photos(bar).offReason == why && !add(bar, "b.png"))
        photos(bar).remove(key: try #require(photos(bar).photos.first?.key))
        bar.text = "words go"
        #expect(bar.disabledReason == nil && bar.canSend)
    }

    // MARK: Dictation, the batch and the @ list

    @Test func dictationDuringTheWindowDoesNotRedirect() async throws {
        let sender = await answering([Self.delivered])
        let (bar, clock) = bar(sender)
        let host = QuietHost(), dictation = try #require(bar.dictation).model
        dictation.host = host
        func dictate(_ words: String) {
            dictation.receive(.state(.preparing, note: nil, warn: false, handsFree: false))
            dictation.receive(.state(.listening, note: nil, warn: false, handsFree: false))
            dictation.receive(.text(settled: words, live: ""))
            dictation.receive(.done(text: words, press: 1))
        }
        bar.text = "pressed on sigma"
        bar.press()
        // The held box takes no press.
        dictate("not into a held message")
        #expect(bar.text == "pressed on sigma" && !bar.dictating && host.sent.contains(.cancel))
        // The box moves to this Mac inside the window, and dictation writes there.
        bar.setConversation(local)
        dictate("words for this Mac")
        #expect(bar.text == "words for this Mac")
        clock.advance(5)
        try await BarFixtures.settle(bar)
        let calls = await sender.farCalls
        #expect(calls.map(\.machine) == ["sigma"] && calls.map(\.text) == ["pressed on sigma"])
        #expect(await sender.calls.isEmpty)
        #expect(bar.text == "words for this Mac", "and the far send leaves this box as it is")
    }

    @Test func theAtListWorksInAFarConversationAndItsEnterDoesNotSend() async throws {
        let sender = await answering([Self.delivered])
        let (bar, clock) = bar(sender)
        bar.registered = FixtureRegisteredSessions([MentionSession(name: "bravo", live: true)])
        let view = FakeBarTextView()
        view.bar = bar
        bar.textView = view
        let mention = try #require(bar.extensions.compactMap { $0 as? MentionExtension }.first)
        view.type("ask @br")
        await mention.settle()
        #expect(mention.rows.map(\.name) == ["bravo"])
        #expect(bar.handle(.enter) && bar.text == "ask @bravo ")
        clock.advance(10)
        #expect(await sender.farCalls.isEmpty)
    }

    @Test func aBatchOnItsWayWhenTheAppQuitComesBackWithRetry() async throws {
        let storage = MemoryDraftStorage(), hanging = Hanging()
        let (first, clock) = bar(hanging, storage: storage)
        let batch = try #require(first.extensions.compactMap { $0 as? BatchExtension }.first)
        first.text = "the first comment"
        #expect(batch.add())
        first.text = "and the second"
        first.press()
        clock.advance(5)
        for _ in 0..<500 { if await hanging.sent.count == 1 { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        let message = try #require(await hanging.sent.first)
        #expect(message.machine == "sigma" && message.text.contains("the first comment") && message.text.contains("and the second"))
        let sender = await answering([Self.delivered])
        let (again, _) = bar(sender, clock: clock, storage: storage)
        let left = try #require(again.extensions.compactMap { $0 as? BatchExtension }.first)
        #expect(again.text == message.text && left.items.isEmpty && again.canRetry, "the comments come back once, as one message")
        try await retry(again)
        let calls = await sender.farCalls
        #expect(calls.map(\.sendID) == [message.sendID] && calls.map(\.text) == [message.text])
        await hanging.release()
    }

    // MARK: A quit while the photos upload

    @Test func wordsStillUploadingWhenTheAppQuitComeBackAsNotSent() async throws {
        let storage = MemoryDraftStorage(), slow = SlowUploader()
        let (first, clock) = bar(await answering([Self.delivered]), storage: storage)
        first.uploader = slow
        #expect(add(first))
        first.text = "with a picture"
        first.press()
        clock.advance(5)
        for _ in 0..<500 { if await slow.started == 1 { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        #expect(await slow.started == 1 && first.text == "")
        let sender = await answering([Self.delivered])
        let (again, _) = bar(sender, clock: clock, storage: storage)
        #expect(again.text == "with a picture" && !again.canRetry)
        #expect(again.resultText == "Not sent: the app closed before this message left. Add its photos again.")
        let (later, _) = bar(FixtureSender(), clock: clock, storage: storage)
        #expect(later.resultText == nil, "it is said once")
        #expect(await sender.farCalls.isEmpty)
        await slow.release()
    }

    // MARK: Words that may be in the pane, beside what was written since

    func batch(_ bar: MessageBarModel) -> BatchExtension { bar.extensions.compactMap { $0 as? BatchExtension }.first! }

    /// Waits until the sender has been asked `n` times.
    private func arrived(_ hanging: Hanging, _ n: Int) async throws {
        for _ in 0..<500 { if await hanging.sent.count >= n { return }; try await Task.sleep(nanoseconds: 10_000_000) }
        Issue.record("the sender was not asked \(n) times")
    }

    /// Sends `words`, lets `write` put something in the box while the try is out, then lets the try end.
    private func sendWhileWriting(_ words: String, _ hanging: Hanging, _ write: (MessageBarModel) -> Void) async throws -> (MessageBarModel, ManualClock) {
        let (bar, clock) = bar(hanging)
        bar.text = words
        bar.press()
        clock.advance(5)
        try await arrived(hanging, 1)
        write(bar)
        await hanging.release()
        try await BarFixtures.settle(bar)
        return (bar, clock)
    }

    @Test func wordsInDoubtStayOutOfWhatWasTypedSince() async throws {
        let hanging = Hanging()
        let (bar, clock) = try await sendWhileWriting("the first", hanging) { $0.text = "the second" }
        #expect(bar.text == "the second" && bar.uncertainText == "the first" && bar.canRetry)
        #expect(bar.resultText == "Not confirmed: the reader did not answer. It may have been sent. Your message is below until your next Send.")
        #expect(bar.dockStatus()?.bad == true && batch(bar).items.isEmpty)
        bar.text = "the second, changed"
        #expect(bar.uncertainText == "the first" && bar.canRetry, "typing does not put it away")
        bar.press()
        clock.advance(5)
        try await arrived(hanging, 2)
        #expect(await hanging.sent.map(\.text) == ["the first", "the second, changed"])
        await hanging.release()
        try await BarFixtures.settle(bar)
    }

    @Test func retryOfKeptWordsSendsThemAloneAndLeavesTheBox() async throws {
        let hanging = Hanging([.noAnswer, .noAnswer, .answered(SentInfo(label: "far-review"), already: true, at: nil)])
        let (bar, _) = try await sendWhileWriting("the first", hanging) { $0.text = "the second" }
        for n in 2...3 {
            bar.retry()
            #expect(bar.sendingHere && bar.text == "the second" && !bar.canRetry)
            bar.retry()   // a second press while the first is out sends nothing: the count below would show it
            try await arrived(hanging, n)
            await hanging.release()
            try await BarFixtures.settle(bar)
            if n == 2 { #expect(bar.uncertainText == "the first" && bar.canRetry, "still in doubt") }
        }
        let calls = await hanging.sent
        #expect(calls.map(\.text) == ["the first", "the first", "the first"] && Set(calls.map(\.sendID)).count == 1)
        #expect(bar.text == "the second" && bar.uncertainText == nil && !bar.canRetry)
        #expect(bar.dockStatus()?.words == "Already sent: the first try reached sigma-1. Nothing was typed again.")
    }

    @Test func wordsAlreadyThereOrMaybeSentStayOutWithNoRetry() async throws {
        let ledger = "A message with this id was being typed at 14:02 UTC and it is not known whether it reached the pane, so nothing was typed again."
        let cases: [(FarReply, String)] = [
            (.answered(SentInfo(label: "far-review"), already: true, at: nil), "Already sent: nothing was typed. Your message is below until your next Send."),
            (.refused(status: 409, code: "maybe_sent", message: ledger), "\(ledger) Your message is below until your next Send."),
        ]
        for (reply, words) in cases {
            let (bar, _) = try await sendWhileWriting("once", Hanging([reply])) { $0.text = "next" }
            #expect(bar.text == "next" && bar.uncertainText == "once" && !bar.canRetry && batch(bar).items.isEmpty)
            #expect(bar.resultText == words)
            bar.dismissResult()
            #expect(bar.uncertainText == nil && bar.text == "next")
        }
    }

    @Test func keptWordsThatWereNotTakenDoNotSayTheyAreInTheBox() async throws {
        let notTaken = FarReply.answered(SentInfo(label: "far-review", delivery: .notDelivered), already: false, at: nil)
        let hanging = Hanging([.noAnswer, notTaken])
        let (bar, _) = try await sendWhileWriting("the first", hanging) { $0.text = "the second" }
        bar.retry()
        try await arrived(hanging, 2)
        await hanging.release()
        try await BarFixtures.settle(bar)
        #expect(bar.text == "the second" && bar.uncertainText == "the first" && !bar.canRetry && batch(bar).items.isEmpty)
        #expect(bar.resultText == "far-review did not take that message. Check the pane before you send it again. Your message is below until your next Send.")
    }

    @Test func aMessageThatWasRefusedStillJoinsTheBatch() async throws {
        let down = FarReply.refused(status: 503, code: "peer_down", message: "sigma is not reachable, so nothing was sent.")
        let (bar, _) = try await sendWhileWriting("the first", Hanging([down])) { $0.text = "the second" }
        #expect(bar.text == "the second" && bar.uncertainText == nil && batch(bar).items.map(\.typed) == ["the first"])
    }

    @Test func aCommentOrPhotoAddedWhileTheMessageWasOutDoesNotCarryItsWords() async throws {
        let comment = try await sendWhileWriting("the first", Hanging()) { bar in
            bar.text = "a comment"
            #expect(batch(bar).add())
        }.0
        #expect(comment.text == "" && comment.uncertainText == "the first" && comment.canRetry)
        #expect(batch(comment).items.map(\.typed) == ["a comment"] && !comment.outgoing.contains("the first"))
        let photo = try await sendWhileWriting("the first", Hanging()) { bar in
            _ = bar.hold.photos.add(bar.home ?? "", [PickedFile(name: "late.png", type: "image/png", data: Data([4]))])
        }.0
        #expect(photo.text == "" && photo.uncertainText == "the first" && photos(photo).photos.map(\.name) == ["late.png"])
    }

    @Test func aRetryInOneBarTakesTheKeptWordsFromTheOther() async throws {
        let hanging = Hanging([.noAnswer, Self.delivered])
        let (reader, clock) = bar(hanging)
        let column = MessageBarModel(clock: clock, drafts: reader.drafts, sender: nil, hold: reader.hold)
        column.followSender(of: reader)
        column.machines = Self.machines()
        column.setConversation(far())
        reader.text = "the first"
        reader.press()
        clock.advance(5)
        try await arrived(hanging, 1)
        reader.text = "the second"
        await hanging.release()
        try await BarFixtures.settle(reader)
        #expect(column.uncertainText == "the first" && column.canRetry && column.text == "the second")
        column.retry()
        #expect(reader.uncertainText == nil, "the words are on their way again")
        try await arrived(hanging, 2)
        await hanging.release()
        try await BarFixtures.settle(column)
        #expect(reader.uncertainText == nil && column.uncertainText == nil && column.text == "the second")
    }

    // MARK: What is offered after a quit

    @Test func wordsWaitingOnAnUploadAreOfferedBeforeAnOlderDoubt() async throws {
        let storage = MemoryDraftStorage(), first = KeptSends(storage: storage)
        let picture = [KeptSends.PhotoName(name: "a.png", size: 3)]
        func one(_ id: String, _ text: String) -> FarSend { FarSend(session: Self.sid, machine: "sigma", sendID: id, text: text) }
        let refused = await answering([.refused(status: 503, code: "peer_down", message: "Not sent.")]), silent = await answering([.noAnswer])
        _ = await first.deliver(one("send-id-of-a-0000", "A"), photos: picture, machine: "sigma-1", using: refused)
        _ = await first.deliver(one("send-id-of-b-0000", "B"), photos: [], machine: "sigma-1", using: silent)
        // A bar has had the words of both back in its box.
        first.returned("send-id-of-a-0000")
        first.returned("send-id-of-b-0000")
        // A goes again, and the app quits during its upload.
        first.leaving("send-id-of-a-0000", session: Self.sid, machine: "sigma", text: "A", photos: picture)
        let next = KeptSends(storage: storage)
        #expect(next.leftOver(sessions: [Self.sid], machine: "sigma")?.text == "A")
        next.returned("send-id-of-a-0000")
        #expect(next.leftOver(sessions: [Self.sid], machine: "sigma")?.text == "B")
    }

    // MARK: Writes, photos and machines

    @Test func writesTurnedOffDuringAFarUploadStopTheMessage() async throws {
        let sender = await answering([Self.delivered]), slow = SlowUploader(saves: true)
        let (bar, clock) = bar(sender)
        bar.uploader = slow
        #expect(add(bar))
        bar.text = "with a picture"
        bar.press()
        clock.advance(5)
        for _ in 0..<500 { if await slow.started == 1 { break }; try await Task.sleep(nanoseconds: 10_000_000) }
        bar.sender = nil
        await slow.release()
        try await BarFixtures.settle(bar)
        #expect(await sender.farCalls.isEmpty, "nothing was typed yet, so nothing is")
        #expect(bar.text == "with a picture" && photos(bar).photos.count == 1 && bar.resultText == WritesWords.heldAndOff)
    }

    @Test func theHeldLineSaysWhenTheWordsMayBeThereWithOtherPhotos() async throws {
        let (bar, clock) = bar(await answering([.noAnswer]))
        bar.uploader = FixtureUploader()
        #expect(add(bar))
        try await send(bar, clock, "look")
        let warned = "Sending in 5 s \u{00B7} these words may already be there with other photos \u{00B7} Undo takes it back"
        bar.press()
        #expect(bar.dockStatus()?.words == "Sending in 5 s \u{00B7} Undo takes it back", "the same photos go under the same id")
        bar.undo()
        photos(bar).remove(key: try #require(photos(bar).photos.first?.key))
        #expect(add(bar, "other.png"))
        bar.press()
        #expect(bar.dockStatus()?.words == warned && bar.dockSay() == warned)
        bar.undo()
    }

    @Test func retryIsNotOfferedOnceTheConversationIsOnAnotherMachine() async throws {
        let sender = await answering([.noAnswer])
        let (bar, clock) = bar(sender)
        try await send(bar, clock, "once")
        #expect(bar.canRetry)
        bar.setConversation(far(machine: "lab-2"))
        #expect(bar.text == "once" && !bar.canRetry)
        bar.retry()
        #expect(await sender.farCalls.count == 1)
    }

    @Test func aMessageLeftOverIsNotOfferedOnAnotherMachine() async throws {
        let storage = MemoryDraftStorage(), hanging = Hanging()
        let (first, clock) = bar(hanging, storage: storage)
        first.text = "for sigma alone"
        first.press()
        clock.advance(5)
        try await arrived(hanging, 1)
        let (again, _) = bar(FixtureSender(), clock: clock, storage: storage, entry: far(machine: "lab-2"))
        #expect(again.text == "" && again.resultText == nil && again.uncertainText == nil)
        await hanging.release()
    }

    // MARK: Answers that leave it open whether the words arrived

    @Test(arguments: [FarReply.answered(SentInfo(label: "far-review", delivery: .notDelivered), already: false, at: nil),
                      FarReply.refused(status: 502, code: "herdr_failed", message: "Herdr did not answer in time; check the pane before sending again."),
                      FarReply.refused(status: 500, code: "internal", message: "")])
    func anAnswerThatMayHaveTypedKeepsTheWordsOutOfTheNextMessage(_ reply: FarReply) async throws {
        let hanging = Hanging([reply, Self.delivered])
        let (bar, clock) = try await sendWhileWriting("the first", hanging) { $0.text = "the second" }
        #expect(bar.uncertainText == "the first" && !bar.canRetry && bar.text == "the second" && batch(bar).items.isEmpty)
        #expect(bar.resultText?.contains("It is back in your box") == false)
        bar.press()
        clock.advance(5)
        try await arrived(hanging, 2)
        #expect(await hanging.sent.map(\.text) == ["the first", "the second"])
        await hanging.release()
        try await BarFixtures.settle(bar)
    }

    // MARK: Words kept apart are kept until Dismiss

    /// A later launch of Conn on the same storage.
    private func launch(_ storage: DraftStorage, _ clock: ManualClock, _ sender: ReaderSending = FixtureSender()) -> MessageBarModel {
        bar(sender, clock: clock, storage: storage).0
    }

    /// A first launch that sends "the first", writes "the second" while it is out, and takes the answer.
    private func keptApart(_ storage: DraftStorage, _ hanging: Hanging) async throws -> ManualClock {
        let (first, clock) = bar(hanging, storage: storage)
        first.text = "the first"
        first.press()
        clock.advance(5)
        try await arrived(hanging, 1)
        first.text = "the second"
        await hanging.release()
        try await BarFixtures.settle(first)
        return clock
    }

    @Test func wordsKeptApartAreOfferedByEveryLaunchUntilDismiss() async throws {
        let storage = MemoryDraftStorage()
        let clock = try await keptApart(storage, Hanging())
        for _ in 0..<2 {
            let next = launch(storage, clock)
            #expect(next.uncertainText == "the first" && next.text == "the second" && next.canRetry)
        }
        let dismissing = launch(storage, clock)
        dismissing.dismissResult()
        #expect(dismissing.uncertainText == nil)
        let after = launch(storage, clock)
        #expect(after.uncertainText == nil && after.text == "the second")
    }

    @Test func wordsWhoseIdIsFinishedAreOfferedApartAndSentAgainUnderANewOne() async throws {
        let notTaken = FarReply.answered(SentInfo(label: "far-review", delivery: .notDelivered), already: false, at: nil)
        let storage = MemoryDraftStorage(), hanging = Hanging([notTaken])
        let clock = try await keptApart(storage, hanging)
        let sender = await answering([Self.delivered])
        let next = launch(storage, clock, sender)
        #expect(next.uncertainText == "the first" && next.text == "the second" && !next.canRetry)
        next.text = "the first"
        try await send(next, clock)
        let old = await hanging.sent.map(\.sendID), new = await sender.farCalls.map(\.sendID)
        #expect(new.count == 1 && new != old, "a Send by the person is a new message")
        let dismissing = launch(storage, clock)
        #expect(dismissing.uncertainText == "the first", "a Send is not a Dismiss")
        dismissing.dismissResult()
        #expect(launch(storage, clock).uncertainText == nil)
    }

    @Test func aLeftOverShownApartDoesNotComeBackAfterASendInTheSameLaunch() async throws {
        let storage = MemoryDraftStorage()
        let clock = try await keptApart(storage, Hanging())
        let next = launch(storage, clock, await answering([Self.delivered]))
        #expect(next.uncertainText == "the first")
        try await send(next, clock)
        // Writing puts "sent" away, so the conversation is looked at afresh when it is opened again.
        next.text = "x"
        next.text = ""
        next.setConversation(local)
        next.setConversation(far())
        #expect(next.uncertainText == nil && next.text == "")
    }

    // MARK: Photos, Copy and dictation

    @Test func photosOfWordsKeptApartLeaveTheBarAndRetryNamesTheSavedOnes() async throws {
        let hanging = Hanging([.noAnswer, Self.delivered])
        let (bar, clock) = bar(hanging)
        bar.uploader = FixtureUploader()
        #expect(add(bar))
        bar.text = "look"
        bar.press()
        clock.advance(5)
        try await arrived(hanging, 1)
        bar.text = "the second"
        await hanging.release()
        try await BarFixtures.settle(bar)
        #expect(bar.uncertainText == "look\n\n+ 1 photo" && photos(bar).photos.isEmpty && bar.canRetry)
        #expect(bar.uncertainCopy == "look", "Copy takes the words the person wrote")
        bar.retry()
        try await arrived(hanging, 2)
        let sent = await hanging.sent
        #expect(sent.count == 2 && !sent[0].images.isEmpty && sent[0].images == sent[1].images && sent[0].sendID == sent[1].sendID)
        await hanging.release()
        try await BarFixtures.settle(bar)
        #expect(bar.uncertainText == nil && bar.text == "the second")
    }

    @Test func wordsAreKeptApartWhileDictationIsWritingIntoTheBox() async throws {
        let host = QuietHost()
        let (bar, _) = try await sendWhileWriting("the first", Hanging()) { bar in
            let dictation = bar.dictation?.model
            dictation?.host = host
            dictation?.receive(.state(.preparing, note: nil, warn: false, handsFree: false))
            dictation?.receive(.state(.listening, note: nil, warn: false, handsFree: false))
        }
        #expect(bar.dictating && bar.text == "")
        #expect(bar.uncertainText == "the first" && batch(bar).items.isEmpty)
    }

    // MARK: What a message carries, and what a restart says of it

    @Test func afterARestartWordsWhoseIdIsFinishedSayToLookAtThePane() async throws {
        let notTaken = FarReply.answered(SentInfo(label: "far-review", delivery: .notDelivered), already: false, at: nil)
        let storage = MemoryDraftStorage()
        let clock = try await keptApart(storage, Hanging([notTaken]))
        let next = launch(storage, clock)
        #expect(next.uncertainText == "the first" && !next.canRetry)
        #expect(next.resultText == "Not confirmed: the first try may have been sent. Look at the pane before you send it again. Your message is below until your next Send.")
    }

    @Test func undoOfTheNextMessageLeavesTheWordsKeptApartAndTheirRetry() async throws {
        let hanging = Hanging()
        let (bar, clock) = try await sendWhileWriting("the first", hanging) { $0.text = "the second" }
        bar.press()
        #expect(bar.heldHere && bar.uncertainText == "the first" && !bar.canRetry, "no second message beside a held one")
        bar.retry()
        #expect(bar.heldHere)
        bar.undo()
        #expect(bar.text == "the second" && bar.uncertainText == "the first" && bar.canRetry)
        #expect(bar.dockStatus()?.words == "Undone: it was never sent. Your message is still in the box.")
        clock.advance(5)
        #expect(bar.dockStatus()?.words.hasPrefix("Not confirmed") == true)
        let sender = bar.sender
        bar.press()
        bar.sender = nil
        #expect(bar.uncertainText == "the first" && bar.text == "the second" && bar.dockStatus()?.words == WritesWords.heldAndOff)
        bar.sender = sender
        #expect(await hanging.sent.map(\.text) == ["the first"])
        bar.press()
        clock.advance(5)
        #expect(bar.uncertainText == nil, "the next message has left")
        try await arrived(hanging, 2)
        #expect(await hanging.sent.map(\.text) == ["the first", "the second"])
        await hanging.release()
        try await BarFixtures.settle(bar)
    }

    /// Picks a file and presses Send before it has been read, then waits for it to be in the conversation's photos.
    private func pressBeforeThePhotoLoads(_ bar: MessageBarModel, moveTo other: LiveIndex.Entry?) async throws {
        let home = try #require(bar.home), file = FileManager.default.temporaryDirectory.appendingPathComponent("late-\(UUID().uuidString).png")
        try Data([4, 5]).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        photos(bar).add(urls: [file])
        bar.press()
        #expect(bar.heldHere && bar.hold.photos.list(home).count == 1)
        if let other { bar.setConversation(other) }
        for _ in 0..<500 { if bar.hold.photos.list(home).count == 2 { return }; try await Task.sleep(nanoseconds: 10_000_000) }
        Issue.record("the late photo did not stay")
    }

    @Test(arguments: [false, true]) func aPhotoThatLoadsAfterThePressStaysForTheNextMessageAndRetryKeepsItsID(_ moves: Bool) async throws {
        let hanging = Hanging([.noAnswer, Self.delivered])
        let (bar, clock) = bar(hanging)
        bar.uploader = FixtureUploader()
        #expect(add(bar))
        bar.text = "look"
        try await pressBeforeThePhotoLoads(bar, moveTo: moves ? local : nil)
        clock.advance(5)
        try await arrived(hanging, 1)
        await hanging.release()
        try await BarFixtures.settle(bar)
        bar.setConversation(far())
        #expect(bar.uncertainText == "look\n\n+ 1 photo" && bar.canRetry)
        #expect(photos(bar).photos.count == 1 && photos(bar).photos.first?.name.hasPrefix("late-") == true)
        bar.retry()
        try await arrived(hanging, 2)
        let sent = await hanging.sent
        #expect(sent.map(\.images) == [["saved-a.png"], ["saved-a.png"]] && sent[0].sendID == sent[1].sendID)
        await hanging.release()
        try await BarFixtures.settle(bar)
        #expect(bar.uncertainText == nil && photos(bar).photos.count == 1)
    }

    @Test(arguments: [false, true]) func onThisMacAPhotoThatLoadsAfterThePressStaysForTheNextMessage(_ moves: Bool) async throws {
        let sender = FixtureSender()
        let (bar, clock) = bar(sender, entry: local)
        bar.uploader = FixtureUploader()
        #expect(add(bar))
        try await pressBeforeThePhotoLoads(bar, moveTo: moves ? far() : nil)
        clock.advance(5)
        try await BarFixtures.settle(bar)
        #expect(await sender.calls.map(\.images) == [["saved-a.png"]])
        bar.setConversation(local)
        #expect(photos(bar).photos.count == 1 && photos(bar).photos.first?.name.hasPrefix("late-") == true)
    }

    @Test(arguments: [false, true]) func aMessageOfPhotosAloneIsReportedOnceInALaunch(_ answered: Bool) async throws {
        let storage = MemoryDraftStorage(), hanging = Hanging()
        let (first, clock) = bar(hanging, storage: storage)
        first.uploader = FixtureUploader()
        #expect(add(first))
        first.press()
        clock.advance(5)
        try await arrived(hanging, 1)
        if answered {
            await hanging.release()
            try await BarFixtures.settle(first)
        }
        let next = launch(storage, clock)
        #expect(next.resultText?.hasSuffix("Its photos are no longer held: look at the pane before you send it again.") == true)
        next.text = "x"
        next.text = ""
        next.setConversation(local)
        next.setConversation(far())
        #expect(next.resultText == nil && next.text == "")
        await hanging.release()
    }
}
