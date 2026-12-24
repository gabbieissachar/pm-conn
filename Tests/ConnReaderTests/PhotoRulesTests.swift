import Testing
import Foundation
@testable import ConnReader

/// The page's `attach.test.js`: what may be picked, the limits, the store, the refusal sentence, and the upload that runs before the send.
/// A switch a stand-in closure reads.
final class TestFlag: @unchecked Sendable { var fail = true }

/// The answers a stand-in sender gives, one for each send.
final class TestQueue: @unchecked Sendable {
    private var items: [SendOutcome]
    init(_ items: [SendOutcome]) { self.items = items }
    func next() -> SendOutcome { items.isEmpty ? .sent(SentInfo(label: "fixture agent")) : items.removeFirst() }
}

@MainActor @Suite("Message bar: the photo rules") struct PhotoRulesTests {
    static let MB = 1024 * 1024
    /// The bytes are a stand-in: the rules read the size they are given, so a 12 MB case does not need 12 MB of memory.
    func file(_ name: String, _ size: Int = 1000, _ type: String = "") -> PickedFile { PickedFile(name: name, size: size, type: type, data: Data([1])) }
    let MB = PhotoRulesTests.MB

    @Test func photosArePngJpegGifWebpAndHeicByTypeOrByNameWhenThereIsNoType() {
        let store = PhotoStore()
        let picked = [file("a.png", 10, "image/png"), file("b.jpg", 10, "image/jpeg"), file("c.gif", 10, "image/gif"), file("d.webp", 10, "image/webp"),
                      file("e.heic", 10, "image/heic"), file("f.HEIC", 10, ""), file("g.JPEG", 10, "")]
        let r = store.add("s1", Array(picked.prefix(6)))
        #expect(r.added == 6 && r.refused.isEmpty)
        #expect(store.list("s1").map(\.name) == ["a.png", "b.jpg", "c.gif", "d.webp", "e.heic", "f.HEIC"])
        #expect(store.list("s1").allSatisfy { $0.id == nil && $0.error == "" })
        #expect(Set(store.list("s1").map(\.key)).count == 6, "each photo has its own key")
        #expect(PhotoRules.looksLikePhoto(name: "g.JPEG", type: ""))
        #expect(!PhotoRules.looksLikePhoto(name: "g.JPEG", type: "application/pdf"), "a type that says no wins over the name")
    }

    @Test func whatIsNotAPhotoIsEmptyOrDoesNotFitIsLeftOutWithTheReason() {
        let store = PhotoStore()
        let r = store.add("s1", [file("a.png", 10, "image/png"), file("scan.pdf", 10, "application/pdf"), file("logo.svg", 10, "image/svg+xml"),
                                 file("movie.mov", 10, "video/quicktime"), file("empty.png", 0, "image/png"), file("huge.jpg", 12 * MB + 1, "image/jpeg"),
                                 file("notes", 10, ""), file("b.png", 10, "image/png")])
        #expect(r.added == 2)
        #expect(r.refused.map(\.name) == ["scan.pdf", "logo.svg", "movie.mov", "empty.png", "huge.jpg", "notes"])
        #expect(r.refused[0].why == "is not a PNG, JPEG, GIF, WebP or HEIC photo")
        #expect(r.refused[3].why == "is empty")
        #expect(r.refused[4].why == "is 12 MB, and a photo can be at most 12 MB")
        #expect(PhotoRules.refusal(r.refused) == "scan.pdf is not a PNG, JPEG, GIF, WebP or HEIC photo; logo.svg is not a PNG, JPEG, GIF, WebP or HEIC photo; and 4 more were left out.")
        #expect(PhotoRules.refusal(Array(r.refused.prefix(1))) == "scan.pdf is not a PNG, JPEG, GIF, WebP or HEIC photo.")
        #expect(PhotoRules.refusal([]) == "")
        #expect(PhotoRules.mb(12 * MB) == "12 MB" && PhotoRules.mb(Int(3.44 * Double(MB))) == "3.4 MB")
        #expect([PhotoRules.size(900), PhotoRules.size(4510), PhotoRules.size(Int(1.5 * Double(MB))), PhotoRules.size(12 * MB)] == ["900 B", "4 KB", "1.5 MB", "12 MB"])
    }

    @Test func aMessageTakesAtMostSixPhotosAndThirtyMbCountedAcrossPicks() {
        #expect(PhotoRules.maxPhotos == 6 && PhotoRules.maxPhotoBytes == 12 * MB && PhotoRules.maxPhotosBytes == 30 * MB)
        let store = PhotoStore()
        #expect(store.add("s1", (0..<4).map { file("p\($0).jpg", MB, "image/jpeg") }).added == 4)
        let second = store.add("s1", (0..<4).map { file("q\($0).jpg", MB, "image/jpeg") })
        #expect(second.added == 2, "two more fit, the rest are over 6")
        #expect(second.refused.map(\.why) == ["does not fit: a message carries at most 6 photos", "does not fit: a message carries at most 6 photos"])
        #expect(store.bytes("s1") == 6 * MB)
        let heavy = PhotoStore()
        #expect(heavy.add("s1", [file("a.jpg", 11 * MB, "image/jpeg"), file("b.jpg", 11 * MB, "image/jpeg"), file("c.jpg", 11 * MB, "image/jpeg")]).added == 2)
        let left = heavy.add("s1", [file("d.jpg", 9 * MB, "image/jpeg")])
        #expect(left.added == 0 && left.refused[0].why == "does not fit: a message carries at most 30 MB of photos")
        #expect(heavy.add("s1", [file("e.jpg", 8 * MB, "image/jpeg")]).added == 1, "30 MB exactly is taken")
    }

    @Test func theAppHoldsAtMostNinetyMbOfWaitingPhotosAcrossConversations() {
        let store = PhotoStore()
        for sid in ["a", "b", "c"] { #expect(store.add(sid, [file("\(sid)1.jpg", 11 * MB, "image/jpeg"), file("\(sid)2.jpg", 11 * MB, "image/jpeg")]).added == 2) }
        let r = store.add("d", [file("d1.jpg", 11 * MB, "image/jpeg"), file("d2.jpg", 11 * MB, "image/jpeg")])
        #expect(r.added == 2 && store.add("e", [file("e1.jpg", 11 * MB, "image/jpeg")]).refused.first?.why.hasPrefix("does not fit: the app holds at most 90 MB") == true)
    }

    @Test func aPhotoWhoseBytesWereNotReadIsRefusedNotKept() {
        let store = PhotoStore()
        let r = store.add("s1", [PickedFile(name: "a.png", size: 10, type: "image/png", data: nil)])
        #expect(r.added == 0 && r.refused.map(\.why) == ["could not be read"])
    }

    @Test func eachConversationKeepsItsOwnAndASendRemovesOnlyWhatItCarried() {
        let store = PhotoStore()
        store.add("s1", [file("a.png", 10, "image/png"), file("b.png", 10, "image/png")])
        store.add("s2", [file("c.png", 10, "image/png")])
        #expect(store.list("s2").map(\.name) == ["c.png"])
        let ab = store.list("s1")
        store.remove("s1", key: ab[0].key)
        #expect(store.list("s1").map(\.name) == ["b.png"])
        store.add("s1", [file("late.png", 10, "image/png")])
        store.drop("s1", keys: [ab[1].key])
        #expect(store.list("s1").map(\.name) == ["late.png"], "a photo added while the send ran stays")
        store.move(from: "s2", to: "s1")
        #expect(store.list("s1").map(\.name) == ["c.png", "late.png"] && store.list("s2").isEmpty)
        store.move(from: "s1", to: "s1")
        #expect(store.list("s1").count == 2 && store.list("nobody").isEmpty)
    }

    @Test func waitingCountsThePhotosInEveryBox() {
        let store = PhotoStore()
        #expect(store.waiting == 0)
        store.add("s1", [file("a.png", 10, "image/png"), file("b.png", 10, "image/png")])
        store.add("s2", [file("c.png", 10, "image/png")])
        #expect(store.waiting == 3)
        let ab = store.list("s1")
        store.remove("s1", key: ab[0].key)
        #expect(store.waiting == 2)
        store.drop("s1", keys: [ab[1].key])
        #expect(store.waiting == 1)
        store.move(from: "s2", to: "s1")
        #expect(store.waiting == 1, "a /clear moves them, it does not add or lose any")
        store.remove("s1", key: store.list("s1")[0].key)
        #expect(store.waiting == 0)
        store.add("s3", [file("huge.jpg", 12 * MB + 1, "image/jpeg")])
        #expect(store.waiting == 0, "a photo that was refused is not waiting")
    }

    @Test func aTileWithNoPictureNamesItsKind() {
        #expect(PhotoRules.kind(of: "IMG_4021.HEIC") == "HEIC" && PhotoRules.kind(of: "weird") == "PHOTO" && PhotoRules.kind(of: "a.png") == "PNG")
    }

    // MARK: The upload before the send

    func photos(_ names: String...) -> (PhotoStore, [Photo]) {
        let store = PhotoStore()
        store.add("s1", names.map { file($0, 10, "image/png") })
        return (store, store.list("s1"))
    }


    @Test func eachPhotoIsUploadedInOrderThenTheSendCarriesTheirIds() async throws {
        let (store, list) = photos("a.png", "b.png", "c.png")
        let up = FixtureUploader { name, _ in UploadedPhoto(id: name.replacingOccurrences(of: ".png", with: "") + ".id") }
        var steps: [String] = []
        let ids = try await store.uploadAll("s1", keys: list.map(\.key), machine: nil, using: up, step: { steps.append("step \($0)/\($1)") })
        let awaited1 = await up.uploads
        #expect(awaited1 == ["a.png", "b.png", "c.png"])
        #expect(steps == ["step 1/3", "step 2/3", "step 3/3", "step 0/3"], "step 0 says the uploads are done before the send starts")
        #expect(ids == ["a.id", "b.id", "c.id"] && store.list("s1").map(\.id) == ["a.id", "b.id", "c.id"])
    }

    @Test func withNoPhotosNothingIsUploaded() async throws {
        let store = PhotoStore()
        let up = FixtureUploader()
        var steps = 0
        let ids = try await store.uploadAll("s1", keys: [], machine: nil, using: up, step: { _, _ in steps += 1 })
        let awaited2 = await up.uploads
        #expect(ids.isEmpty && steps == 0 && awaited2.isEmpty)
    }

    @Test func aPhotoTheReaderRefusesStopsEverythingAndTheRetryUploadsOnlyWhatIsLeft() async throws {
        let (store, list) = photos("a.png", "bad.png", "c.png")
        let flag = TestFlag()
        let up = FixtureUploader { name, _ in
            if flag.fail && name == "bad.png" { throw PhotoUploadError(code: "not_image", words: "bad.png is not a PNG, JPEG, GIF, WebP or HEIC image, so it was not saved.") }
            return UploadedPhoto(id: name + ".id")
        }
        let keys = list.map(\.key)
        do { _ = try await store.uploadAll("s1", keys: keys, machine: nil, using: up, step: { _, _ in }); Issue.record("should have thrown") } catch let e as PhotoUploadError { #expect(e.words.hasPrefix("bad.png is not a PNG")) }
        let awaited3 = await up.uploads
        #expect(awaited3 == ["a.png", "bad.png"], "the third waits and nothing is sent")
        let held = store.list("s1")
        #expect(held[0].id == "a.png.id" && held[1].id == nil && held[1].error.contains("not saved"))
        flag.fail = false
        let ids = try await store.uploadAll("s1", keys: keys, machine: nil, using: up, step: { _, _ in })
        let awaited4 = await up.uploads
        #expect(awaited4 == ["a.png", "bad.png", "bad.png", "c.png"], "a.png is not uploaded twice")
        #expect(ids == ["a.png.id", "bad.png.id", "c.png.id"] && store.list("s1")[1].error == "")
    }

    @Test func idsAreKeptForARetryAndForgottenWhenThePhotoIsGone() async throws {
        let (store, list) = photos("a.png", "b.png")
        let up = FixtureUploader()
        let keys = list.map(\.key)
        _ = try await store.uploadAll("s1", keys: keys, machine: nil, using: up, step: { _, _ in })
        _ = try await store.uploadAll("s1", keys: keys, machine: nil, using: up, step: { _, _ in })
        let awaited5 = await up.uploads
        #expect(awaited5 == ["a.png", "b.png"], "the retry uploads nothing again")
        store.forgetIDs("s1", keys: keys)
        #expect(store.list("s1").map(\.id) == [nil, nil])
        _ = try await store.uploadAll("s1", keys: keys, machine: nil, using: up, step: { _, _ in })
        let awaited6 = await up.uploads
        #expect(awaited6 == ["a.png", "b.png", "a.png", "b.png"], "so the next try uploads them again")
    }

    // MARK: A photo for another machine

    @Test func anIdSavedOnOneMachineIsNeverNamedToAnother() async throws {
        let (store, list) = photos("a.png")
        let up = FixtureUploader()
        let keys = list.map(\.key)
        _ = try await store.uploadAll("s1", keys: keys, machine: nil, using: up, step: { _, _ in })
        #expect(store.list("s1")[0].savedOn == nil)
        _ = try await store.uploadAll("s1", keys: keys, machine: "sigma", using: up, step: { _, _ in })
        _ = try await store.uploadAll("s1", keys: keys, machine: "sigma", using: up, step: { _, _ in })
        #expect(store.list("s1")[0].savedOn == "sigma")
        _ = try await store.uploadAll("s1", keys: keys, machine: nil, using: up, step: { _, _ in })
        let machines = await up.machines
        #expect(machines == [nil, "sigma", nil], "kept for its machine, uploaded again for another")
        store.forgetIDs("s1", keys: keys)
        #expect(store.list("s1")[0].id == nil && store.list("s1")[0].savedOn == nil)
    }

    @Test func aFarUploadNamesItsMachine() async throws {
        let writer = FixtureReaderWriter { _, _ in ReaderReply(status: 200, body: Data(#"{"status":"ok","id":"f.png","bytes":1,"type":"image/png","machine":"sigma"}"#.utf8)) }
        let up = HTTPPhotoUploader(writer: writer)
        #expect(try await up.upload(name: "a.png", data: Data([1]), machine: "sigma") == UploadedPhoto(id: "f.png", bytes: 1, type: "image/png"))
        _ = try await up.upload(name: "a.png", data: Data([1]), machine: nil)
        do { _ = try await up.upload(name: "a.png", data: Data([1]), machine: ""); Issue.record("should have thrown") } catch let e as PhotoUploadError {
            #expect(e.words == "a.png was not uploaded: no machine is named for this conversation.")
        }
        let calls = await writer.calls
        #expect(calls.count == 2, "a machine that is no id is never posted, and never saved here instead")
        #expect(calls.map { $0.json?["machine"] as? String } == ["sigma", nil])
    }
}
