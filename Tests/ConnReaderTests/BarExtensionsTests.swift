import Testing
import Foundation
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import ConnReader

/// A made-up picture, drawn in memory: no file, nothing from the Photos library.
enum TestImages {
    static func png(_ side: Int = 8) -> Data {
        let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        let out = NSMutableData()
        let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }
}

/// An uploader that runs a closure on the main actor while it "uploads", so a test can move the conversation (a `/clear`) in the middle of an upload.
final class MovingUploader: PhotoUploading, @unchecked Sendable {
    let during: @MainActor () -> Void
    init(during: @escaping @MainActor () -> Void) { self.during = during }
    func upload(name: String, data: Data, machine: String?) async throws -> UploadedPhoto {
        await MainActor.run { during() }
        return UploadedPhoto(id: "saved-" + name)
    }
}

/// The box as an extension sees it: a string, a selection, an insert that works as the real text view does (it tells the bar).
@MainActor final class FakeBarTextView: BarTextView {
    weak var bar: MessageBarModel?
    var string = ""
    /// As in NSTextView and UITextView, setting the selection tells the bar at once.
    var selection = NSRange(location: 0, length: 0) { didSet { if reports { bar?.selectionChanged() } } }
    private var reports = true
    var hasFocus = true
    func insert(_ text: String) {
        let ns = string as NSString
        string = ns.replacingCharacters(in: selection, with: text)
        bar?.text = string
        selection = NSRange(location: selection.location + (text as NSString).length, length: 0)
    }
    func caretRect() -> CGRect? { nil }
    /// Typing: the text, then the caret at its end, as a person's keys leave them.
    func type(_ s: String) {
        string = s
        reports = false; selection = NSRange(location: (s as NSString).length, length: 0); reports = true
        bar?.text = s
    }
}

@MainActor @Suite("Message bar: batch, photos and the @ list") struct BarExtensionsTests {
    typealias F = BarFixtures
    static let at: Double = 1_800_000_000
    let now = Date(timeIntervalSince1970: BarExtensionsTests.at)

    func target(_ name: String, reply: String, passage: String = "") -> DraftTarget {
        DraftTarget(title: "Reply to Atlas", pointer: BarPointer.reply(at: Self.at, reply: reply, passage: passage, now: now), passage: passage,
                    bare: BarPointer.reply(at: Self.at, reply: reply, now: now))
    }
    func batch(_ bar: MessageBarModel) -> BatchExtension { bar.extensions.compactMap { $0 as? BatchExtension }.first! }
    func photos(_ bar: MessageBarModel) -> PhotosExtension { bar.extensions.compactMap { $0 as? PhotosExtension }.first! }
    func mention(_ bar: MessageBarModel) -> MentionExtension { bar.extensions.compactMap { $0 as? MentionExtension }.first! }
    func sender(_ bar: MessageBarModel) -> FixtureSender { bar.sender as! FixtureSender }
    func png(_ name: String, _ side: Int = 8) -> PickedFile { PickedFile(name: name, type: "image/png", data: TestImages.png(side)) }

    func goes(_ bar: MessageBarModel, _ clock: ManualClock) async throws { bar.press(); clock.advance(5.1); try await F.settle(bar) }

    @Test func anEditedCommentKeepsItsPlaceWhileAnotherConversationsBatchChanges() {
        let (bar, _) = F.bar()
        bar.text = "one"; batch(bar).add()
        bar.text = "two"; batch(bar).add()
        batch(bar).edit(at: 0)
        bar.setConversation(F.entry(F.other, pane: "Beta"))
        bar.text = "elsewhere"; batch(bar).add()
        batch(bar).edit(at: 0)
        bar.text = ""
        bar.setConversation(F.entry())
        #expect(bar.text == "one" && batch(bar).boxNumber == 1)
        batch(bar).add()
        #expect(batch(bar).items.map(\.typed) == ["one", "two"])
    }

    @Test func editPutsACommentBackInTheBoxAndAddPutsItBackWhereItWas() {
        let (bar, _) = F.bar()
        bar.point(target("one", reply: "First reply.")); bar.text = "one"; batch(bar).add()
        bar.text = "two"; batch(bar).add()
        #expect(batch(bar).boxNumber == 3, "a new comment goes last")
        bar.text = "busy"
        batch(bar).edit(at: 0)
        #expect(batch(bar).items.map(\.typed) == ["one", "two"] && bar.text == "busy", "words in the box are not written over")
        #expect(bar.notice?.words == "Add or clear what is in the box first.")
        bar.text = ""
        batch(bar).edit(at: 0)
        #expect(batch(bar).items.map(\.typed) == ["two"] && bar.text == "one" && bar.target?.pointer == target("one", reply: "First reply.").pointer)
        #expect(bar.outgoing.range(of: "one")!.lowerBound < bar.outgoing.range(of: "two")!.lowerBound, "it goes in its old place")
        #expect(batch(bar).boxNumber == 1, "and the chip numbers it by that place")
        bar.text = "one, better"
        batch(bar).add()
        #expect(batch(bar).items.map(\.typed) == ["one, better", "two"])
        #expect(batch(bar).canEdit)
        bar.text = "three"
        bar.press()
        #expect(!batch(bar).canEdit, "not while a message is held")
        batch(bar).edit(at: 0)
        #expect(batch(bar).items.count == 2)
        bar.undo()
    }

    // MARK: The batch

    @Test func addMovesTheBoxIntoTheBatchAndTheMessageIsTheBatchJoinedThenTheBox() async throws {
        let (bar, clock) = F.bar()
        let b = batch(bar)
        bar.point(target("a", reply: "First reply.\n\n- Which?"))
        bar.text = "about the first"
        #expect(b.add() && bar.text.isEmpty && bar.target == nil && b.items.count == 1)
        bar.point(target("a", reply: "First reply.\n\n- Which?", passage: "Which"))
        bar.text = "the question"
        b.add()
        bar.point(target("b", reply: "Second reply."))
        bar.text = "on the second"
        #expect(b.items.count == 2 && bar.canSend && bar.text == "on the second")
        let head = BarPointer.reply(at: Self.at, reply: "First reply.\n\n- Which?", now: now).dropLast(2)
        #expect(bar.outgoing.hasPrefix("3 comments:\n\n\(head), comments 1 to 2:\n\n1. The reply as a whole: about the first\n\n2. The part \"Which\": the question\n\n"))
        #expect(bar.outgoing.hasSuffix("3. \(BarPointer.reply(at: Self.at, reply: "Second reply.", now: now))on the second"))
        try await goes(bar, clock)
        let calls = await sender(bar).calls
        #expect(calls.count == 1 && calls[0].text.hasPrefix("3 comments:") && calls[0].images.isEmpty)
        #expect(b.items.isEmpty && bar.text.isEmpty && bar.target == nil, "the batch, the box and the pointer left with the message")
    }

    @Test func twoBarsOnOneConversationShareTheBatchSoNothingIsLostOrSentTwice() async throws {
        let shared = MemoryDraftStorage()
        let (reader, _) = F.bar(storage: shared)
        let (watch, watchClock) = F.bar(storage: shared)
        let rb = batch(reader), wb = batch(watch)
        reader.point(target("a", reply: "First reply."))
        reader.text = "one"; rb.add()
        reader.text = "two"; rb.add()
        #expect(rb.items.count == 2 && wb.items.isEmpty, "the other bar has not looked at the store yet")
        // The other bar's message is made from what the store holds, not from its own stale list, and its send takes exactly that.
        watch.text = "alone"
        #expect(watch.outgoing.hasPrefix("3 comments:") && watch.outgoing.hasSuffix("3. alone"))
        try await goes(watch, watchClock)
        let calls = await sender(watch).calls
        #expect(calls.count == 1 && calls[0].text.hasPrefix("3 comments:") && calls[0].text.contains("one") && calls[0].text.contains("two") && calls[0].text.hasSuffix("3. alone"))
        // The first bar still lists the two comments from before; they are gone from the store, so its next message is only its own words.
        reader.text = "later"
        #expect(reader.outgoing == "later" && !reader.composed.text.contains("one"), "a sent batch is not sent again")
        #expect(!rb.carriesContent(in: reader))
    }

    @Test func aCommentAnotherBarAddsDuringTheUndoWindowIsNotSentAndIsNotLost() async throws {
        let shared = MemoryDraftStorage()
        let (reader, readerClock) = F.bar(storage: shared)
        let (watch, _) = F.bar(storage: shared)
        let rb = batch(reader), wb = batch(watch)
        reader.text = "one"; rb.add()
        reader.text = "two"; rb.add()
        reader.press()
        #expect(reader.isHeld)
        watch.text = "three"; #expect(wb.add())
        readerClock.advance(5.1); try await F.settle(reader)
        let calls = await sender(reader).calls
        #expect(calls.count == 1 && calls[0].text.hasPrefix("2 comments:") && !calls[0].text.contains("three"), "the message is what Send was pressed on")
        #expect(rb.items.map(\.typed) == ["three"], "the added comment stays in the list")
        reader.text = ""
        #expect(rb.carriesContent(in: reader), "and it can be sent on its own")
    }

    @Test func removeAndClearActOnWhatThePersonPointedAtEvenWhenAnotherBarChangedTheList() async {
        let shared = MemoryDraftStorage()
        let (reader, _) = F.bar(storage: shared)
        let (watch, _) = F.bar(storage: shared)
        let rb = batch(reader), wb = batch(watch)
        reader.text = "one"; rb.add()
        reader.text = "two"; rb.add()
        wb.boxChanged(in: watch)
        #expect(wb.items.map(\.typed) == ["one", "two"])
        wb.remove(at: 0)
        #expect(rb.items.map(\.typed) == ["one", "two"], "the first bar still draws the list from before")
        rb.remove(at: 0)
        #expect(rb.items.map(\.typed) == ["two"], "removing a comment that is already gone removes nothing else")
        // Clear all asks about "two"; a comment the other bar adds before the second press stays.
        rb.clear()
        watch.text = "three"; wb.boxChanged(in: watch); #expect(wb.add())
        rb.clear()
        #expect(rb.items.map(\.typed) == ["three"], "only what was asked about is cleared")
    }

    @Test func removingTheLastOfTwoEqualCommentsKeepsTheFirstWhereItWas() async {
        let (bar, _) = F.bar()
        let b = batch(bar)
        bar.text = "ok"; b.add()
        bar.text = "other"; b.add()
        bar.text = "ok"; b.add()
        #expect(b.items.map(\.typed) == ["ok", "other", "ok"])
        b.remove(at: 2)
        #expect(b.items.map(\.typed) == ["ok", "other"], "row 3 goes, not the equal comment in row 1")
    }

    @Test func aBatchAloneSendsWithNothingInTheBox() async throws {
        let (bar, clock) = F.bar()
        let b = batch(bar)
        bar.text = "one"; b.add(); bar.text = "two"; b.add()
        #expect(bar.text.isEmpty && bar.canSend)
        try await goes(bar, clock)
        let awaited1 = await sender(bar).calls.map(\.text)
        #expect(awaited1 == ["2 comments:\n\n1. one\n\n2. two"])
    }

    @Test func undoGivesBackTheBatchTheBoxAndThePointer() async {
        let (bar, clock) = F.bar()
        let b = batch(bar)
        bar.text = "one"; b.add()
        bar.text = "two"
        bar.press()
        #expect(bar.isHeld && b.items.count == 1 && !b.canAdd, "nothing can change in the window")
        bar.undo()
        clock.advance(60)
        let awaited2 = await sender(bar).calls.isEmpty
        #expect(awaited2 && b.items.count == 1 && bar.text == "two")
    }

    @Test func addIsOffWhileAnotherConversationsMessageIsHeld() {
        let (bar, _) = F.bar()
        let b = batch(bar)
        bar.text = "for atlas"
        bar.press()
        bar.setConversation(F.entry(F.other, pane: "Bravo"))
        bar.text = "for bravo"
        #expect(bar.boxEnabled && !b.canAdd)
        bar.undo()
        #expect(b.canAdd)
    }

    @Test func aFailedSendPutsTheWholeMessageBackAndNeverDropsAnItem() async throws {
        let refuse = FixtureSender { _ in .refused(code: "busy", message: "Another message is still being sent.") }
        let (bar, clock) = F.bar(sender: refuse)
        let b = batch(bar)
        bar.text = "one"; b.add(); bar.text = "two"; b.add()
        bar.text = "three"
        bar.press(); clock.advance(5.1)
        #expect(b.items.isEmpty && bar.text.isEmpty, "the message left the box and the batch when the send began")
        try await F.settle(bar)
        #expect(b.items.map(\.typed) == ["one", "two"] && bar.text == "three" && bar.resultText == "Another message is still being sent.")
    }

    @Test func theAddKeyWorksWhileASendIsOnItsWayThoughTheButtonIsOffAndTheSentItemsComeBackFirst() async throws {
        let held = HeldSender()
        let (bar, clock) = F.bar(sender: held)
        let b = batch(bar)
        bar.text = "one"; b.add()
        bar.press(); clock.advance(5.1)
        try await waitOnMain({ await held.isWaiting }, sourceLocation: #_sourceLocation)
        bar.text = "typed meanwhile"
        #expect(bar.flight && !b.canAdd)
        #expect(bar.handle(.addEnter) && bar.text.isEmpty && b.items.map(\.typed) == ["typed meanwhile"])
        await held.answer(.notSent("Not sent: the reader could not be reached."))
        try await F.settle(bar)
        #expect(b.items.map(\.typed) == ["one", "typed meanwhile"])
    }

    @Test func aReplyDuringASendFilesTheTypedCommentUnderItsOwnPointer() async throws {
        for edited in [false, true] {
            let shared = MemoryDraftStorage(), held = HeldSender()
            let (bar, clock) = F.bar(sender: held, storage: shared)
            let (watch, _) = F.bar(storage: shared)
            let b = batch(bar), wb = batch(watch)
            let first = target("a", reply: "First reply."), second = target("b", reply: "Second reply.")
            bar.text = "sent"; b.add()
            bar.press()
            if edited { watch.point(first); watch.text = "mine"; #expect(wb.add()) }
            clock.advance(5.1)
            try await waitOnMain({ await held.isWaiting }, sourceLocation: #_sourceLocation)
            if edited { b.edit(at: 0) } else { bar.point(first); bar.text = "mine" }
            #expect(bar.flight && bar.text == "mine" && bar.target?.pointer == first.pointer)
            bar.point(second)
            #expect(bar.text.isEmpty && bar.target?.pointer == second.pointer, "edited: \(edited)")
            #expect(b.items.map(\.typed) == ["mine"] && b.items.first?.pointer == first.pointer, "edited: \(edited)")
            await held.answer(.notSent("Not sent: the reader could not be reached."))
            try await F.settle(bar)
            #expect(b.items.map(\.typed) == ["sent", "mine"] && bar.text.isEmpty && bar.target?.pointer == second.pointer, "edited: \(edited)")
        }
    }

    @Test func editWorksWhileASendIsOnItsWay() async throws {
        let shared = MemoryDraftStorage(), held = HeldSender()
        let (reader, clock) = F.bar(sender: held, storage: shared)
        let (watch, _) = F.bar(storage: shared)
        let rb = batch(reader), wb = batch(watch)
        reader.text = "one"; rb.add()
        reader.press()
        watch.text = "two"; #expect(wb.add())
        clock.advance(5.1)
        try await waitOnMain({ await held.isWaiting }, sourceLocation: #_sourceLocation)
        #expect(reader.flight && rb.canEdit && rb.items.map(\.typed) == ["two"])
        rb.edit(at: 0)
        #expect(reader.text == "two" && rb.items.isEmpty)
        await held.answer(.notSent("Not sent: the reader could not be reached."))
        try await F.settle(reader)
        #expect(rb.items.map(\.typed) == ["one"] && reader.text == "two")
    }

    @Test func aFailedSendWithOtherWordsInTheBoxFilesTheBoxCommentAfterTheSentOnes() async throws {
        for leave in [false, true] {
            let held = HeldSender()
            let (bar, clock) = F.bar(sender: held)
            let b = batch(bar)
            bar.text = "one"; b.add(); bar.text = "two"; b.add()
            bar.point(target("a", reply: "A reply."))
            bar.text = "three"
            bar.press(); clock.advance(5.1)
            try await waitOnMain({ await held.isWaiting }, sourceLocation: #_sourceLocation)
            bar.text = "typed meanwhile"
            if leave { bar.setConversation(F.entry(F.other, pane: "Bravo")) }
            await held.answer(.notSent("Not sent: the reader could not be reached."))
            try await F.settle(bar)
            bar.setConversation(F.entry())
            #expect(b.items.map(\.typed) == ["one", "two", "three"], "left the conversation: \(leave)")
            #expect(b.items.last == BatchItem(typed: "three"), "no pointer")
            #expect(bar.text == "typed meanwhile" && bar.target == nil)
        }
    }

    @Test func aFailedSendGivesAnEditedCommentItsWordsAndItsPlaceBackWhenTheBoxIsEmpty() async throws {
        let refuse = FixtureSender { _ in .notSent("Not sent: the reader could not be reached.") }
        let (bar, clock) = F.bar(sender: refuse)
        let b = batch(bar)
        bar.text = "one"; b.add(); bar.text = "two"; b.add()
        b.edit(at: 0)
        try await goes(bar, clock)
        #expect(bar.text == "one" && b.items.map(\.typed) == ["two"] && b.boxNumber == 1)
    }

    @Test func aMessageThatMayHaveGoneIsNotPutBack() async throws {
        let lost = FixtureSender { _ in .mayHaveRun("No answer from the reader (it took too long).") }
        let (bar, clock) = F.bar(sender: lost)
        let b = batch(bar)
        bar.text = "one"; b.add(); bar.text = "two"
        try await goes(bar, clock)
        #expect(b.items.isEmpty && bar.uncertainText == "2 comments:\n\n1. one\n\n2. two")
    }

    @Test func aCommandCannotJoinABatchAndABatchCannotGoWithOne() {
        let (bar, _) = F.bar()
        let b = batch(bar)
        bar.text = "/clear"
        #expect(!b.canAdd && !b.add() && bar.notice?.words == "A command goes on its own, so it cannot join a batch.")
        bar.text = "one"; b.add()
        bar.text = "/clear"
        #expect(!bar.canSend && bar.disabledReason == "A command goes on its own: send the batch first, or clear it.")
        bar.text = "two"
        #expect(bar.canSend)
    }

    @Test func pointingAtAnotherReplyTakesTheTypedCommentIntoTheBatchFirst() {
        let (bar, _) = F.bar()
        let b = batch(bar)
        bar.point(target("a", reply: "First reply."))
        bar.text = "my words on the first"
        bar.point(target("b", reply: "Second reply."))
        #expect(b.items.map(\.typed) == ["my words on the first"] && bar.text.isEmpty && bar.target?.pointer.contains("Second reply") == true)
        #expect(bar.dockStatus()?.words == "The last comment went into the batch (1).")
        bar.text = "/clear"
        bar.point(target("c", reply: "Third."))
        #expect(b.items.count == 1, "a command is not taken")
    }

    @Test func clearAllAsksOnceKeepLeavesItAndTheAskTimesOut() {
        let (bar, clock) = F.bar()
        let b = batch(bar)
        bar.text = "one"; b.add(); bar.text = "two"; b.add()
        b.clear()
        #expect(b.clearArmed && b.items.count == 2)
        b.disarm()
        #expect(!b.clearArmed && b.items.count == 2)
        b.clear(); clock.advance(BatchExtension.clearAskSeconds + 0.1)
        #expect(!b.clearArmed && b.items.count == 2, "an ask nobody answered goes away")
        b.clear(); b.clear()
        #expect(b.items.isEmpty && !bar.canSend)
        bar.text = "x"; b.add(); b.remove(at: 0)
        #expect(b.items.isEmpty)
    }

    @Test func theBatchIsKeptPerConversationAndMovesOnAClear() {
        let storage = MemoryDraftStorage()
        let (bar, _) = F.bar(storage: storage)
        let b = batch(bar)
        bar.text = "in the first"; b.add()
        bar.setConversation(F.entry(F.other, pane: "Bravo"))
        #expect(b.items.isEmpty)
        bar.text = "in the other"; b.add()
        bar.setConversation(F.entry())
        #expect(b.items.map(\.typed) == ["in the first"])
        // after a /clear the conversation's newest id changes: what was kept under the old id moves
        let newer = "cccccccc-0000-4000-8000-000000000003"
        bar.setConversation(F.entry(newer, ids: [newer, F.conv]))
        #expect(b.items.map(\.typed) == ["in the first"] && BatchStore(storage: storage).items(F.conv).isEmpty)
        // a new bar on the same storage (a restart) reads it
        let (again, _) = F.bar(storage: storage, entry: F.entry(newer, ids: [newer]))
        #expect(batch(again).items.map(\.typed) == ["in the first"])
    }

    @Test func fiftyItemsAndTwentyThousandCharactersAreKept() {
        let (bar, _) = F.bar()
        let b = batch(bar)
        for i in 0..<50 { bar.text = String(repeating: "x", count: 400) + "\(i)"; b.add() }
        #expect(b.items.count == 50 && b.items.reduce(0) { $0 + $1.typed.utf16.count } > 20_000)
        bar.text = "last"
        #expect(bar.overLimit, "the count is of the joined message")
        bar.press()
        #expect(!bar.isHeld && bar.resultText == "The message is over 4000 characters.")
    }

    // MARK: Photos

    @Test func aPhotoAloneGoesAfterTheWindowAndIsUploadedOnlyThen() async throws {
        let up = FixtureUploader()
        let (bar, clock) = F.bar()
        bar.uploader = up
        let p = photos(bar)
        #expect(p.add([png("a.png")]) && p.photos.count == 1 && bar.notice?.words == "Added 1 photo.")
        #expect(bar.canSend && bar.outgoing.isEmpty)
        bar.press()
        clock.advance(4)
        let awaited3 = await up.uploads.isEmpty
        let awaited4 = await sender(bar).calls.isEmpty
        #expect(awaited3 && awaited4, "nothing leaves while the message is held")
        clock.advance(1.1)
        try await F.settle(bar)
        let awaited5 = await up.uploads
        #expect(awaited5 == ["a.png"])
        let awaited6 = await sender(bar).calls
        #expect(awaited6 == [FixtureSender.Call(session: F.conv, text: "", images: ["saved-a.png"])])
        #expect(p.photos.isEmpty)
    }

    @Test func removingAPhotoPutsTheLastFailureAway() async throws {
        let (bar, clock) = F.bar(sender: FixtureSender { _ in .notSent("Not sent: the reader could not be reached.") })
        bar.uploader = FixtureUploader()
        let p = photos(bar)
        p.add([png("a.png")])
        try await goes(bar, clock)
        #expect(bar.resultText == "Not sent: the reader could not be reached.")
        p.remove(key: p.photos[0].key)
        #expect(bar.resultText == nil)
    }

    @Test func wordsAndPhotosGoTogetherAndAPointerWithNoWordsIsNotSent() async throws {
        let (bar, clock) = F.bar()
        bar.uploader = FixtureUploader()
        let p = photos(bar)
        p.add([png("a.png"), png("b.png")])
        bar.point(target("a", reply: "A reply."))
        #expect(bar.outgoing.isEmpty, "a pointer alone is not a message")
        bar.text = "look"
        try await goes(bar, clock)
        let calls = await sender(bar).calls
        #expect(calls.count == 1 && calls[0].text.hasSuffix("look") && calls[0].images == ["saved-a.png", "saved-b.png"])
    }

    @Test func aPhotoTheReaderRefusesStopsTheSendKeepsEverythingAndNamesThePhoto() async throws {
        let flag = TestFlag()
        let up = FixtureUploader { name, _ in
            if flag.fail && name == "bad.png" { throw PhotoUploadError(code: "not_image", words: "bad.png is not a PNG, JPEG, GIF, WebP or HEIC image, so it was not saved.") }
            return UploadedPhoto(id: name + ".id")
        }
        let (bar, clock) = F.bar()
        bar.uploader = up
        let p = photos(bar)
        p.add([png("a.png"), png("bad.png"), png("c.png")])
        bar.text = "look"
        try await goes(bar, clock)
        let awaited7 = await sender(bar).calls.isEmpty
        #expect(awaited7, "nothing is sent")
        #expect(bar.resultText == "bad.png is not a PNG, JPEG, GIF, WebP or HEIC image, so it was not saved.")
        #expect(bar.text == "look" && p.photos.count == 3 && p.photos[1].error.hasPrefix("bad.png is not"))
        flag.fail = false
        try await goes(bar, clock)
        let awaited8 = await up.uploads
        #expect(awaited8 == ["a.png", "bad.png", "bad.png", "c.png"], "a.png is not uploaded twice")
        let awaited9 = await sender(bar).calls.map(\.images)
        #expect(awaited9 == [["a.png.id", "bad.png.id", "c.png.id"]])
    }

    @Test func aSendThatFailsAfterTheUploadKeepsTheIdsUnlessThePhotoIsGone() async throws {
        let queue = TestQueue([.refused(code: "herdr_failed", message: "Herdr did not accept the message."),
                                           .refused(code: "image_gone", message: "A photo is no longer on the laptop, so nothing was sent. Add it again."),
                                           .sent(SentInfo(label: "x", agent: "idle", delivery: .delivered))])
        let (bar, clock) = F.bar(sender: FixtureSender { _ in queue.next() })
        let up = FixtureUploader()
        bar.uploader = up
        photos(bar).add([png("a.png"), png("b.png")])
        bar.text = "hi"
        try await goes(bar, clock)
        #expect(photos(bar).photos.map(\.id) == ["saved-a.png", "saved-b.png"])
        try await goes(bar, clock)
        let awaited10 = await up.uploads
        #expect(awaited10 == ["a.png", "b.png"], "the retry uploaded nothing again")
        #expect(photos(bar).photos.map(\.id) == [nil, nil], "the reader said a saved photo is gone: the ids are forgotten")
        try await goes(bar, clock)
        let awaited11 = await up.uploads
        #expect(awaited11 == ["a.png", "b.png", "a.png", "b.png"])
        #expect(photos(bar).photos.isEmpty)
    }

    @Test func aCommandCannotCarryPhotos() {
        let (bar, _) = F.bar()
        bar.uploader = FixtureUploader()
        photos(bar).add([png("a.png")])
        bar.text = "/clear"
        #expect(!bar.canSend && bar.disabledReason == "A command goes on its own: remove the photos first.")
    }

    @Test func theLimitsAreThePagesAndThePicksSayWhy() {
        let (bar, _) = F.bar()
        bar.uploader = FixtureUploader()
        let p = photos(bar)
        p.add((0..<7).map { png("p\($0).png") })
        #expect(p.photos.count == 6 && bar.notice == BarNotice(words: "Added 6 photos. p6.png does not fit: a message carries at most 6 photos.", isError: true))
        let (other, _) = F.bar()
        other.uploader = FixtureUploader()
        photos(other).add([PickedFile(name: "huge.png", size: 13 * 1024 * 1024, type: "image/png", data: nil), PickedFile(name: "notes.txt", type: "text/plain", data: Data([1])), png("ok.png")])
        #expect(photos(other).photos.map(\.name) == ["ok.png"] && other.notice?.words.hasPrefix("Added 1 photo. huge.png is 13 MB, and a photo can be at most 12 MB; notes.txt is not a PNG") == true)
        #expect(PhotoRules.maxUploadBody == Int((12.0 * 1024 * 1024 * 4 / 3).rounded(.up)) + 4096)
    }

    @Test func photosStayWithTheirConversationAndMoveOnAClear() {
        let (bar, _) = F.bar()
        bar.uploader = FixtureUploader()
        let p = photos(bar)
        p.add([png("a.png")])
        bar.setConversation(F.entry(F.other, pane: "Bravo"))
        #expect(p.photos.isEmpty && !bar.canSend)
        bar.setConversation(F.entry())
        #expect(p.photos.map(\.name) == ["a.png"])
        let newer = "cccccccc-0000-4000-8000-000000000003"
        bar.setConversation(F.entry(newer, ids: [newer, F.conv]))
        #expect(p.photos.map(\.name) == ["a.png"] && p.store.list(F.conv).isEmpty)
    }

    @Test func photosCannotBeAddedOrRemovedWhileTheMessageIsHeldAndAreOffWithWritesOff() async {
        let (bar, _) = F.bar()
        bar.uploader = FixtureUploader()
        let p = photos(bar)
        p.add([png("a.png")])
        bar.press()
        p.remove(key: p.photos[0].key)
        #expect(p.photos.count == 1, "a tile cannot be removed once the message is held")
        #expect(!p.add([png("b.png")]) && bar.notice?.words == "A message is on its way. Add photos once it has gone.")
        bar.undo()
        bar.uploader = nil
        #expect(!p.canAdd && p.offReason?.hasPrefix("Writes are off") == true)
    }

    @Test func aThumbnailIsDrawnFromThePickedBytes() {
        #expect(PhotoThumb.make(TestImages.png(300), maxPixel: 120).map { max($0.width, $0.height) } == 120)
        #expect(PhotoThumb.make(Data([1, 2, 3]), maxPixel: 120) == nil, "bytes the system cannot draw: the tile names its kind")
    }

    // MARK: The @ list

    func listBar(_ sessions: [MentionSession] = [MentionSession(name: "camper", live: true), MentionSession(name: "teach-camper", live: true), MentionSession(name: "research")],
                 source: RegisteredSessionsSource? = nil) -> (MessageBarModel, FakeBarTextView, ManualClock) {
        let (bar, clock) = F.bar()
        bar.registered = source ?? FixtureRegisteredSessions(sessions)
        let tv = FakeBarTextView(); tv.bar = bar; bar.textView = tv
        return (bar, tv, clock)
    }

    @Test func anAtOpensTheListRanksAsTheNameIsTypedAndAPickInsertsTheName() async {
        let (bar, tv, _) = listBar()
        let m = mention(bar)
        tv.type("ask @")
        await m.settle()
        #expect(m.isOpen && m.rows.map(\.name) == ["camper", "teach-camper", "research"])
        tv.type("ask @cam"); await m.settle()
        #expect(m.rows.map(\.name) == ["camper", "teach-camper"] && m.token?.query == "cam")
        #expect(bar.handle(.down) && m.active == 1 && bar.handle(.controlP) && m.active == 0 && bar.handle(.controlN) && m.active == 1 && bar.handle(.up) && m.active == 0)
        #expect(bar.handle(.down)); #expect(bar.handle(.enter), "Enter picks and does not send")
        #expect(bar.text == "ask @teach-camper " && !m.isOpen && !bar.isHeld)
    }

    @Test func aPickKeepsTheListShutForTheWordItWroteEvenWithTextAfterTheCaret() async {
        let (bar, tv, _) = listBar()
        let m = mention(bar)
        tv.type("hi @re there")
        tv.selection = NSRange(location: 6, length: 0); bar.selectionChanged(); await m.settle()
        #expect(m.isOpen && m.rows.map(\.name) == ["research"])
        #expect(bar.handle(.enter) && bar.text == "hi @research there" && !m.isOpen)
        // The caret moves inside the word the pick wrote: the page keeps the list shut for it, so does this.
        tv.selection = NSRange(location: 9, length: 0); bar.selectionChanged(); await m.settle()
        #expect(!m.isOpen, "the list does not come back for the word a pick wrote")
        tv.type("hi @resea there"); tv.selection = NSRange(location: 9, length: 0); bar.selectionChanged(); await m.settle()
        #expect(m.isOpen, "a different word opens it again")
    }

    @Test func tabPicksAndEscapeClosesAndStaysClosedForThatWord() async {
        let (bar, tv, _) = listBar()
        let m = mention(bar)
        tv.type("@res"); await m.settle()
        #expect(bar.handle(.escape) && !m.isOpen)
        tv.selection = NSRange(location: 3, length: 0); bar.selectionChanged()
        #expect(!m.isOpen, "the caret moves inside the same word: the list stays shut")
        tv.type("@rese"); await m.settle()
        #expect(m.isOpen, "a typed letter opens it again")
        #expect(bar.handle(.tab) && bar.text == "@research " && !m.isOpen)
    }

    @Test func anAddressACommandOrNoSourceNeverOpensTheList() async {
        let (bar, tv, _) = listBar()
        let m = mention(bar)
        for t in ["mail me at someone@host.example", "git@github.com:org/repo", "@@cam", "x@"] { tv.type(t); await m.settle(); #expect(!m.isOpen, "\(t)") }
        bar.registered = nil
        tv.type("@cam")
        #expect(!m.isOpen)
    }

    @Test func aListWithNoRowOnlyAnswersEscapeSoEnterStillSends() async {
        let (bar, tv, _) = listBar()
        let m = mention(bar)
        tv.type("hello @zzz"); await m.settle()
        #expect(m.isOpen && m.rows.isEmpty && m.emptyLine == "No registered session matches @zzz.")
        #expect(!bar.handle(.down) && bar.handle(.escape))
        tv.type("hello @zzzz"); await m.settle()
        #expect(bar.handle(.enter), "Enter with the list shut sends: the bar presses")
        #expect(bar.isHeld)
    }

    @Test func theReadersReasonShowsWhenTheNamesCannotBeRead() async {
        let (bar, tv, _) = listBar(source: FixtureRegisteredSessions { _ in RegisteredAnswer(available: false, reason: "fm-session is not installed here.") })
        let m = mention(bar)
        tv.type("@a"); await m.settle()
        #expect(m.isOpen && m.rows.isEmpty && m.emptyLine == "fm-session is not installed here.")
        struct Down: Error {}
        let (bar2, tv2, _) = listBar(source: FixtureRegisteredSessions { _ in throw Down() })
        tv2.type("@a"); await mention(bar2).settle()
        #expect(mention(bar2).emptyLine == "The registered sessions could not be loaded from the reader.")
    }

    @Test func aLoadingAnswerIsAskedAgainAtMostFiveTimes() async {
        let src = FixtureRegisteredSessions { _ in RegisteredAnswer(loading: true) }
        let (bar, tv, clock) = listBar(source: src)
        let m = mention(bar)
        tv.type("@a"); await m.settle()
        #expect(m.emptyLine == "Still reading the registered sessions, fm-session is slow right now\u{2026}")
        for _ in 0..<10 { clock.advance(1.1); await m.settle() }
        let awaited12 = await src.reads
        #expect(awaited12 == 1 + BarExtensionsTests.loadingAsks)
    }
    static let loadingAsks = MentionExtension.loadingAsks

    @Test func theNamesAreReusedForAFewSecondsAndReadAgainAfter() async {
        let src = FixtureRegisteredSessions([MentionSession(name: "camper")])
        let (bar, tv, clock) = listBar(source: src)
        let m = mention(bar)
        tv.type("@c"); await m.settle(); tv.type("@ca"); await m.settle()
        let awaited13 = await src.reads
        #expect(awaited13 == 1)
        clock.advance(MentionExtension.refreshSeconds + 0.5)
        tv.type("@cam"); await m.settle()
        let awaited14 = await src.reads
        #expect(awaited14 == 2)
    }

    @Test func theListIsNotOpenedByAUnfocusedBoxOrALockedOne() async {
        let (bar, tv, _) = listBar()
        let m = mention(bar)
        tv.hasFocus = false
        tv.type("@c"); await m.settle()
        #expect(!m.isOpen)
        tv.hasFocus = true
        bar.sender = nil
        tv.type("@ca"); await m.settle()
        #expect(!m.isOpen, "writes off: the box takes a draft but the list stays shut")
    }

    @Test func theRegisteredAnswerIsReadFromTheReadersJson() {
        let json = #"{"status":"ok","available":true,"sessions":[{"name":"camper","harness":"conn","live":true,"pending":2},{"name":""},{"x":1}],"reading":true}"#
        let a = RegisteredAnswer.parse(Data(json.utf8))
        #expect(a == RegisteredAnswer(sessions: [MentionSession(name: "camper", harness: "conn", live: true, pending: 2)], available: true, reason: "", reading: true, loading: false))
        #expect(RegisteredAnswer.parse(Data(#"{"available":false,"reason":"nope","sessions":[]}"#.utf8))?.available == false)
        #expect(RegisteredAnswer.parse(Data("[]".utf8)) == nil)
    }

    // MARK: Found by the review

    @Test func aClearDuringAnUploadStillSendsTheMessageWithItsPhotos() async throws {
        let (bar, clock) = F.bar()
        let newer = "cccccccc-0000-4000-8000-000000000003"
        bar.uploader = MovingUploader { bar.setConversation(F.entry(newer, ids: [newer, F.conv])) }
        let p = photos(bar)
        p.add([png("a.png")])
        bar.text = "look"
        try await goes(bar, clock)
        let calls = await sender(bar).calls
        #expect(calls.count == 1 && calls[0].text == "look" && calls[0].images == ["saved-a.png"], "the message went with its photo")
        #expect(p.photos.isEmpty && p.store.list(F.conv).isEmpty && p.store.list(newer).isEmpty)
    }

    @Test func aMessageNeverGoesWithoutAPhotoItNames() async {
        let store = PhotoStore()
        store.add("s1", [png("a.png")])
        let key = store.list("s1")[0].key
        do { _ = try await store.uploadAll("s1", keys: [key, 999], machine: nil, using: FixtureUploader(), step: { _, _ in }); Issue.record("should have stopped") }
        catch let e as PhotoUploadError { #expect(e.words.hasPrefix("A photo went missing")) } catch { Issue.record("wrong error") }
    }

    @Test func aBatchHoldsAtMostFiftyComments() {
        let (bar, _) = F.bar()
        let b = batch(bar)
        for i in 0..<BatchExtension.maxItems { bar.text = "c\(i)"; #expect(b.add()) }
        bar.text = "one too many"
        #expect(!b.add() && b.items.count == 50 && bar.text == "one too many" && bar.notice?.isError == true)
        bar.point(target("a", reply: "First reply."))
        bar.point(target("b", reply: "Second reply."))
        #expect(bar.notice?.words == "A batch holds at most 50 comments. Send them, or remove some.")
    }

    @Test func photosPickedForAnotherConversationStayWithIt() {
        let (bar, _) = F.bar()
        bar.uploader = FixtureUploader()
        let p = photos(bar)
        p.add([png("a.png")], to: F.other)
        #expect(p.photos.isEmpty && p.store.list(F.other).map(\.name) == ["a.png"] && bar.notice?.words.hasSuffix("They wait in the conversation you picked them for.") == true)
    }
}
