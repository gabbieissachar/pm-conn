// `--ui-check` steps for the message bar's batch, photos and @ list (slice D2, README "The native reader"):
//   CONN_UI_CHECK_ONLY=native-reader-bar-extras CONN_TEST_DEFAULTS=<id> ./run.sh --fixture --ui-check
//   CONN_UI_CHECK_SHOT_DIR=<folder>     pictures of the batch list, the photo strip and the @ list, light and dark
// Everything runs in this process on made-up conversations in a temporary folder. Every send goes to a recording stand-in (`FixtureSender`), every
// upload to `FixtureUploader` and every list of names to `FixtureRegisteredSessions`: no pane, no reader route and no network is ever reached. The
// pictures are drawn in memory; no file is written for them and the Photos library is never opened.
import SwiftUI
import AppKit
import ImageIO
import UniformTypeIdentifiers
import ConnCore
import ConnReader

@MainActor
enum NativeReaderBarExtrasCheck {
    private static func shot(_ model: AppModel, _ name: String) async {
        guard model.config.fixture, let dir = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"] else { return }
        try? FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        await Capture.window(to: URL(fileURLWithPath: dir).appendingPathComponent(name))
    }

    /// A picture of the given size and colour, drawn in memory and encoded as PNG.
    private static func png(_ side: Int, red: CGFloat) -> Data {
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Data() }
        ctx.setFillColor(red: red, green: 0.5, blue: 0.9, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
        ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
        ctx.fillEllipse(in: CGRect(x: side / 4, y: side / 4, width: side / 2, height: side / 2))
        let out = NSMutableData()
        guard let img = ctx.makeImage(), let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return Data() }
        CGImageDestinationAddImage(dest, img, nil)
        CGImageDestinationFinalize(dest)
        return out as Data
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the bar's batch, photos and @ list (made-up conversations only; run with --fixture)"); return }
        let reader = model.nativeReader
        let c = reader.controller
        let saved = (on: model.nativeReaderOn, web: model.showWeb, tab: model.webTab, appearance: model.appearance, bar: reader.bar, source: reader.source)
        defer { reader.bar = saved.bar; reader.source = saved.source }
        let until = NativeReaderCheck.until

        // Made-up conversations and a bar of this check's own: a short window, memory drafts, and stand-ins for the send, the upload and the names.
        model.nativeReaderOn = true
        if model.watchOn { model.watchOn = false }
        model.showWeb = true; model.webTab = .reader
        await wait(1.0)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-extras-\(UUID().uuidString)")
        try? FakeReaderData.write(FakeReaderData.barConversations(), to: dir.appendingPathComponent("live"))
        reader.source = FolderReaderSource(folder: dir.appendingPathComponent("live"))
        var sent = FixtureSender()
        let up = FixtureUploader()
        let bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: sent, gate: OpenSendGate())
        bar.holdSeconds = 0.3
        bar.uploader = up
        bar.registered = FixtureRegisteredSessions(AppModel.fixtureRegisteredSessions)
        reader.bar = bar
        let a = FakeReaderData.barSessions[0]
        reader.show(session: a)
        _ = await until(wait, 15) { reader.phase == .ready && reader.whole && reader.session == a && bar.conversation == a }
        c.settle(); await wait(0.5)
        guard let batch = bar.extensions.compactMap({ $0 as? BatchExtension }).first, let photos = bar.extensions.compactMap({ $0 as? PhotosExtension }).first,
              let mention = bar.extensions.compactMap({ $0 as? MentionExtension }).first else {
            report("bar extras: the bar has the batch, the photos and the @ list", false, "extensions=\(bar.extensions.count)"); return
        }
        report("bar extras: the bar has the batch, the photos and the @ list, and the launch's own bar gets stand-ins", bar.extensions.count >= 3 && saved.bar?.uploader is FixtureUploader && saved.bar?.registered is FixtureRegisteredSessions,
               "uploader=\(saved.bar?.uploader.map { "\(type(of: $0))" } ?? "none") registered=\(saved.bar?.registered.map { "\(type(of: $0))" } ?? "none")")

        func settled() async { _ = await until(wait, 10) { !bar.flight && !bar.isHeld } }
        func both(_ name: String) async {
            await wait(0.4); await shot(model, name + "-light.png")
            model.appearance = .dark; await wait(0.6)
            await shot(model, name + "-dark.png")
            model.appearance = saved.appearance; await wait(0.4)
        }
        let replyZero = "## Plan for the cart\n\nWe ship the new totals on Friday, after the review.\n\n- Check the rounding\n- Check the refunds"
        let replyTwo = "Done. The totals match to the cent."
        func pointer(_ n: Int, _ text: String, passage: String = "") -> DraftTarget {
            let at = FakeReaderData.barStart + Double(n) * 600
            return DraftTarget(title: "Reply to Cart agent \u{00B7} turn \(n)", pointer: BarPointer.reply(at: at, reply: text, passage: passage), passage: passage, bare: BarPointer.reply(at: at, reply: text))
        }

        // 1. The batch: three comments on two replies.
        bar.point(pointer(0, replyZero)); bar.text = "Check the rounding on carts over 100"; batch.add()
        bar.point(pointer(0, replyZero, passage: "Check the refunds")); bar.text = "Refunds too"; batch.add()
        bar.point(pointer(2, replyTwo)); bar.text = "Thanks"; batch.add()
        batch.open = true
        c.settle(); await wait(0.5)
        report("bar extras: Add puts three comments on two replies into the batch and empties the box", batch.items.count == 3 && bar.text.isEmpty && bar.target == nil && bar.canSend && bar.notice != nil,
               "items=\(batch.items.count) box=\(bar.text.count) chars")
        await both("native-reader-bar-extras-batch")
        report("bar extras: the batch list shows the first reply once above its two comments", batch.rows().compactMap(\.heading).count == 1 && batch.rows().map(\.index) == [0, 1, 2], "rows=\(batch.rows().map { $0.heading ?? "-" })")

        // 2. Undo inside the window gives everything back; the same message then goes once, joined as the page joins it.
        let want = DocBatch.join(batch.items.map(\.part))
        bar.press()
        await wait(0.05)
        let heldItems = batch.items.count
        bar.undo()
        await wait(0.5)
        var calls = await sent.calls
        report("bar extras: Undo inside the window sends nothing and the batch is still there", calls.isEmpty && batch.items.count == 3 && heldItems == 3, "calls=\(calls.count) items=\(batch.items.count)")
        bar.press()
        await settled()
        calls = await sent.calls
        report("bar extras: when the window ends the batch goes once as one message that names a reply once, and the batch is empty",
               calls.count == 1 && calls[0].text == want && want.hasPrefix("3 comments:") && want.contains(", comments 1 to 2:") && batch.items.isEmpty,
               "calls=\(calls.count) joined=\(want.prefix(60))")
        bar.dismissResult()

        // 3. A failed send puts the whole message back.
        sent = FixtureSender { _ in .refused(code: "busy", message: "Another message is still being sent.") }
        bar.sender = sent
        bar.text = "one"; batch.add(); bar.text = "two"; batch.add(); bar.text = "three"
        bar.press()
        await settled()
        report("bar extras: a refused send puts the batch and the box back, nothing dropped", batch.items.map(\.typed) == ["one", "two"] && bar.text == "three" && bar.resultText == "Another message is still being sent.",
               "items=\(batch.items.map(\.typed)) box=\(bar.text)")
        bar.dismissResult(); batch.clear(); batch.clear(); bar.text = ""
        sent = FixtureSender()
        bar.sender = sent

        // 4. Photos: picked from made-up bytes, drawn, uploaded after the window, named in the send.
        let before = await up.uploads.count
        bar.text = "Here are the two screens"
        photos.add([PickedFile(name: "front.png", type: "image/png", data: png(160, red: 0.2)), PickedFile(name: "back.png", type: "image/png", data: png(96, red: 0.8))])
        c.settle(); await wait(0.5)
        report("bar extras: two photos are added and their thumbnails are drawn from the picked bytes", photos.photos.count == 2 && photos.photos.allSatisfy { photos.thumbnail(for: $0) != nil } && bar.notice?.words == "Added 2 photos.",
               "photos=\(photos.photos.count) notice=\(bar.notice?.words ?? "none")")
        await both("native-reader-bar-extras-photos")
        bar.press()
        await wait(0.1)
        let uploadedEarly = await up.uploads.count - before
        await settled()
        calls = await sent.calls
        let uploadedAfter = await up.uploads.count - before
        report("bar extras: nothing is uploaded while the message is held; after the window both are uploaded once and the send names their ids",
               uploadedEarly == 0 && uploadedAfter == 2 && calls.last?.images == ["saved-front.png", "saved-back.png"] && calls.last?.text == "Here are the two screens" && photos.photos.isEmpty,
               "early=\(uploadedEarly) after=\(uploadedAfter) images=\(calls.last?.images ?? [])")
        bar.dismissResult()

        // 5. The limits say why: a 13 MB photo and the seventh photo.
        photos.add([PickedFile(name: "big.png", size: 13 * 1024 * 1024, type: "image/png", data: nil)])
        let bigWords = bar.notice?.words ?? ""
        photos.add((0..<7).map { PickedFile(name: "p\($0).png", type: "image/png", data: png(16, red: CGFloat($0) / 8)) })
        report("bar extras: a 13 MB photo is refused with the page's words and the seventh photo does not fit",
               bigWords == "big.png is 13 MB, and a photo can be at most 12 MB." && photos.photos.count == 6 && bar.notice?.words.contains("p6.png does not fit: a message carries at most 6 photos") == true,
               "big=\(bigWords) photos=\(photos.photos.count)")
        await wait(0.3); await shot(model, "native-reader-bar-extras-photos-limit-light.png")
        for p in photos.photos { photos.remove(key: p.key) }
        bar.text = ""

        // 6. The @ list: typed in the real text view, ranked, picked with the keys.
        bar.point(pointer(2, replyTwo)); bar.dropPointer()
        _ = await until(wait, 5) { bar.textView?.hasFocus == true }
        let focused = bar.textView?.hasFocus == true
        bar.textView?.insert("ask @")
        await mention.settle(); c.settle(); await wait(0.4)
        let all = mention.rows.map(\.name)
        report("bar extras: typing @ opens the list with every registered name, live ones first", focused && mention.isOpen && all.first == "camera" && all.count == AppModel.fixtureRegisteredSessions.count, "focused=\(focused) open=\(mention.isOpen) rows=\(all)")
        bar.textView?.insert("cam")
        await mention.settle(); c.settle(); await wait(0.4)
        report("bar extras: the list narrows as the name is typed", mention.rows.map(\.name) == ["camera", "teach-camera"], "rows=\(mention.rows.map(\.name))")
        await both("native-reader-bar-extras-mention")
        let down = bar.handle(.down), picked = bar.handle(.enter)
        await wait(0.3)
        report("bar extras: Down and Enter pick the second name and put @name and a space in the box; the message is not sent", down && picked && bar.text == "ask @teach-camera " && !mention.isOpen && !bar.isHeld,
               "text=\(bar.text) open=\(mention.isOpen)")
        bar.text = ""
        bar.textView?.insert("mail me at someone@host.example")
        await mention.settle()
        report("bar extras: an address does not open the list", !mention.isOpen, "open=\(mention.isOpen)")
        bar.text = ""

        // 7. A reader that cannot read the names says why, in the list.
        let bar2 = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: FixtureSender(), gate: OpenSendGate())
        bar2.registered = FixtureRegisteredSessions { _ in RegisteredAnswer(available: false, reason: "fm-session is not installed here.") }
        reader.bar = bar2
        _ = await until(wait, 5) { bar2.conversation == a && bar2.textView != nil }
        bar2.point(pointer(2, replyTwo)); bar2.dropPointer()
        _ = await until(wait, 5) { bar2.textView?.hasFocus == true }
        bar2.textView?.insert("@x")
        if let m2 = bar2.extensions.compactMap({ $0 as? MentionExtension }).first {
            await m2.settle(); c.settle(); await wait(0.4)
            report("bar extras: when the names cannot be read the list says why", m2.isOpen && m2.rows.isEmpty && m2.emptyLine == "fm-session is not installed here.", "line=\(m2.emptyLine)")
            await shot(model, "native-reader-bar-extras-mention-unavailable-light.png")
        }
        bar2.text = ""
        reader.bar = bar

        // 8. Writes off: no photo can be added and the list stays shut.
        bar.sender = nil
        report("bar extras: with writes off the photo button is off and says so", !photos.canAdd && photos.offReason?.hasPrefix("Writes are off") == true, "reason=\(photos.offReason ?? "none")")
        bar.sender = sent
        model.appearance = saved.appearance
        bar.text = ""
        try? FileManager.default.removeItem(at: dir)
        model.nativeReaderOn = saved.on; model.showWeb = saved.web; model.webTab = saved.tab
    }
}
