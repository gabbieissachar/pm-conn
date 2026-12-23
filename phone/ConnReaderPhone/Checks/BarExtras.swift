// The phone check's steps for the bar's batch, photos and @ list (slice D2): the same behaviour as Conn's `native-reader-bar-extras` check on made-up
// conversations, with recording stand-ins for the send, the upload and the names (no pane, no reader, no network). The pictures are drawn in memory; the
// Photos library is never opened. The steps drive the models the buttons call, since a SwiftUI button cannot be pressed through an accessibility lookup
// in a headless launch.
import SwiftUI
import UIKit
import ImageIO
import UniformTypeIdentifiers

extension PhoneCheck {
    func barExtrasSteps() async {
        let r = store.reader
        let saved = (bar: r.bar, source: r.source)
        defer { r.bar = saved.bar; r.source = saved.source }
        let dir = store.folder.deletingLastPathComponent().appendingPathComponent("bar-extras-live")
        try? FakeReaderData.write(FakeReaderData.barConversations(), to: dir)
        r.source = FolderReaderSource(folder: dir)
        let sent = FixtureSender()
        let up = FixtureUploader()
        let bar = MessageBarModel(drafts: DraftStore(storage: MemoryDraftStorage()), sender: sent, gate: OpenSendGate())
        bar.holdSeconds = 0.3
        bar.uploader = up
        bar.registered = FixtureRegisteredSessions([MentionSession(name: "camper", harness: "conn", live: true), MentionSession(name: "teach-camper", live: true), MentionSession(name: "research")])
        r.bar = bar
        let a = FakeReaderData.barSessions[0]
        r.show(session: a)
        await until(15) { r.phase == .ready && r.whole && r.session == a && bar.conversation == a }
        r.controller.settle(); await wait(0.5)
        guard let batch = bar.extensions.compactMap({ $0 as? BatchExtension }).first, let photos = bar.extensions.compactMap({ $0 as? PhotosExtension }).first,
              let mention = bar.extensions.compactMap({ $0 as? MentionExtension }).first else { report("the bar has the batch, the photos and the @ list", false, "extensions=\(bar.extensions.count)"); return }
        func settled() async { await until(10) { !bar.flight && !bar.isHeld } }

        // The batch: two comments, one message.
        bar.text = "First comment"; batch.add()
        bar.text = "Second comment"; batch.add()
        batch.open = true
        await wait(0.5); shot("phone-bar-batch")
        report("Add puts two comments into the batch and empties the box", batch.items.count == 2 && bar.text.isEmpty && bar.canSend, "items=\(batch.items.count)")
        bar.press()
        await settled()
        var calls = await sent.calls
        report("the batch goes once as one numbered message and leaves the list", calls.last?.text == "2 comments:\n\n1. First comment\n\n2. Second comment" && batch.items.isEmpty, "last=\(calls.last?.text ?? "none")")
        bar.dismissResult()

        // Photos, drawn from made-up bytes and named in the send after the window.
        func png(_ side: Int) -> Data {
            guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return Data() }
            ctx.setFillColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1); ctx.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let out = NSMutableData()
            guard let img = ctx.makeImage(), let dest = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return Data() }
            CGImageDestinationAddImage(dest, img, nil); CGImageDestinationFinalize(dest)
            return out as Data
        }
        photos.add([PickedFile(name: "front.png", type: "image/png", data: png(128))])
        // The thumbnail is made off the main thread at utility priority (`PhotosExtension.makeThumbnails`), so on a busy Mac it can take longer than any fixed wait:
        // wait for the picture itself, and say how long it took.
        let addedAt = Date()
        await until(10) { photos.photos.count == 1 && photos.photos.allSatisfy { photos.thumbnail(for: $0) != nil } }
        let thumbMs = ms(Date().timeIntervalSince(addedAt))
        await wait(0.5); shot("phone-bar-photos")
        report("a photo is added and its thumbnail is drawn from the picked bytes", photos.photos.count == 1 && photos.photos.allSatisfy { photos.thumbnail(for: $0) != nil }, "photos=\(photos.photos.count) thumbnail after \(thumbMs)")
        bar.press()
        await wait(0.1)
        let early = await up.uploads.count
        await settled()
        calls = await sent.calls
        report("the photo is uploaded after the window and the send names it", early == 0 && calls.last?.images == ["saved-front.png"] && photos.photos.isEmpty, "early=\(early) images=\(calls.last?.images ?? [])")
        bar.dismissResult()
        photos.add([PickedFile(name: "huge.png", size: 13 * 1024 * 1024, type: "image/png", data: nil)])
        report("a 13 MB photo is refused with the page's words", bar.notice?.words == "huge.png is 13 MB, and a photo can be at most 12 MB." && photos.photos.isEmpty, "notice=\(bar.notice?.words ?? "none")")

        // The @ list: opened by typing in the real text view when it has the keyboard.
        bar.text = ""
        bar.textView.map { _ = ($0 as? UITextView)?.becomeFirstResponder() }
        await wait(0.3)
        if bar.textView?.hasFocus == true {
            bar.textView?.insert("ask @cam")
            await mention.settle(); await wait(0.4); shot("phone-bar-mention")
            report("typing @cam opens the list with the matching names", mention.isOpen && mention.rows.map(\.name) == ["camper", "teach-camper"], "rows=\(mention.rows.map(\.name))")
            mention.pick(1)
            await wait(0.2)
            report("a tap picks a name and puts @name and a space in the box", bar.text == "ask @teach-camper " && !mention.isOpen, "text=\(bar.text)")
        } else {
            line("SKIP the @ list: the box did not take the keyboard in this headless launch")
        }
        bar.text = ""
    }
}
