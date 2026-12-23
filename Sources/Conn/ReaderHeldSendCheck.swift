// The Reader view on the live page with a message on its way: Conn's own `WebBox` (flag on, `pin()`, the page's `window.__connBusy`) on the reader's real lite page, in a lab copy of the reader with the fake Herdr
// of `e2e/pane_lab.py` (never a real pane, never the owner's reader). Run only when asked for, never in the full `--ui-check`, by `e2e/held-conn.js`:
//
//   CONN_UI_CHECK_ONLY=reader-held CONN_HELD_PAGE=<the lab reader's prototype.html address> CONN_HELD_LOG=<the fake Herdr's log> CONN_HELD_IDS=<A>,<B> \
//   [CONN_HELD_SCENARIOS=text,small,big,heic,upload-big,upload-heic,back,draft,free] [CONN_HELD_ROUNDS=1] [CONN_HELD_BIG_MB=9] [CONN_HELD_HEIC=<a HEIC file>] [CONN_HELD_PICK_AFTER=0.6] ./run.sh --fixture --ui-check
//
// What it reproduces is the person's own path: type in the message bar, drop a photo, press Send, and a moment later pick another agent (the Reader view loads the live page for a move to another conversation, which
// cancels a photo that is uploading and drops photos waiting in a box). The page says it holds a send or photos (`__connBusy`), so Conn changes the address in place for that one move, and the next move, once nothing is held,
// loads. A stand-in page cannot show this (`ReaderLivePageCheck` does, with a stand-in): the upload runs after the Undo window and takes longer the bigger the photo, so the photos here are a 9 MB PNG and a 12 MP HEIC
// (what an iPhone gives; the reader converts it), and the pane must get the message once, with the photo's path.
import SwiftUI
import WebKit
import ConnCore

@MainActor
enum ReaderHeldSendCheck {
    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        let env = ProcessInfo.processInfo.environment
        guard let page = env["CONN_HELD_PAGE"], let url = URL(string: page), let log = env["CONN_HELD_LOG"],
              let ids = env["CONN_HELD_IDS"]?.split(separator: ",").map(String.init), ids.count >= 2,
              String(ids[0].prefix(8)) != String(ids[1].prefix(8)) else {
            print("ui-check: SKIP the held-send steps (CONN_HELD_PAGE, CONN_HELD_LOG and CONN_HELD_IDS name a lab reader, its fake Herdr's log and two conversations that start with different eight characters)")
            return
        }
        let scenarios = (env["CONN_HELD_SCENARIOS"].flatMap { $0.isEmpty ? nil : $0 } ?? "text,small,big,heic,upload-big,upload-heic,back,draft,free").split(separator: ",").map(String.init)
        let rounds = Int(env["CONN_HELD_ROUNDS"] ?? "") ?? 1
        let bigMB = Int(env["CONN_HELD_BIG_MB"] ?? "") ?? 9
        let pickAfter = Double(env["CONN_HELD_PICK_AFTER"] ?? "") ?? 0.6
        let heic = env["CONN_HELD_HEIC"].flatMap { FileManager.default.contents(atPath: $0) }
        let A = ids[0], B = ids[1]
        let hub = WebHub(fixture: false, resourceDir: nil, readerURL: url, livePage: true)
        let box = hub.box(.reader)
        // The check's web view is in no window, so WebKit calls the page hidden and the page's poll (`live.js`) never starts: in Conn the Reader pane is on screen.
        box.webView.configuration.userContentController.addUserScript(WKUserScript(source: "Object.defineProperty(document,'hidden',{get:function(){return false}});Object.defineProperty(document,'visibilityState',{get:function(){return 'visible'}});", injectionTime: .atDocumentStart, forMainFrameOnly: true))
        let liveBase = ReaderPage.live(url).absoluteString
        func js(_ s: String) async -> String { await ReaderPinCheck.js(box, s) }
        // What the fake Herdr was typed, one entry for each message the pane got (`PROMPT` and the lines after it).
        func prompts() -> [String] {
            var out: [String] = []
            for line in ((try? String(contentsOfFile: log, encoding: .utf8)) ?? "").components(separatedBy: "\n") {
                if line.hasPrefix("PROMPT") { out.append(line) } else if !out.isEmpty { out[out.count - 1] += "\n" + line }
            }
            return out
        }
        func shows(_ id: String) async -> Bool {
            await js("String(location.hash.indexOf('#s=\(id.prefix(8))') === 0 && !!document.getElementById('dock-text') && !document.getElementById('dock').hidden && document.getElementById('main').children.length > 0)") == "true"
        }
        func drawn(_ id: String, _ secs: Double = 30) async -> Bool {
            for _ in 0..<Int(secs / 0.1) { if await shows(id) { return true }; await wait(0.1) }
            return false
        }
        func status() async -> String { await js("(document.getElementById('dock-status')||{}).textContent||''") }
        func busy() async -> String { await js("String(typeof window.__connBusy==='function' ? window.__connBusy() : 'none')") }
        func thumbs() async -> Int { Int(await js("String(document.querySelectorAll('#dock-thumbs .thumb').length)")) ?? -1 }
        func type(_ words: String) async { _ = await js("(function(){var b=document.getElementById('dock-text'); b.value=\(String(reflecting: words)); b.dispatchEvent(new Event('input',{bubbles:true})); return true;})()") }
        // A conversation opened as a fresh page (the first load of a pick), its storage cleared so no earlier draft or photo is in it, and the page connected to the reader (its Send is off until it is).
        var fresh = 9000
        func openFresh(_ id: String) async -> Bool {
            fresh += 1
            box.load(URL(string: "\(liveBase)?conn=\(fresh)#s=\(id)")!)
            await ReaderPinCheck.settled(box, wait: wait)
            _ = await drawn(id)
            _ = await js("localStorage.clear(); sessionStorage.clear(); localStorage.setItem('tr-follow','0'); true")
            fresh += 1
            box.load(URL(string: "\(liveBase)?conn=\(fresh)#s=\(id)")!)
            await ReaderPinCheck.settled(box, wait: wait)
            let ok = await drawn(id)
            var n = 0
            while n < 300 { let st = await status(); if !st.contains("Connecting") && !st.isEmpty { break }; await wait(0.1); n += 1 }
            await wait(0.5)
            return ok
        }
        // A photo dropped on the page: the 1x1 PNG of `held-send-move-check.js`, a big one (a PNG header with its size, then zeros: the laptop checks the header only), or a HEIC file. 0: not added; 1: dropped; 2: by the file input.
        func addPhoto(kind: String) async -> Int {
            let make: String
            switch kind {
            case "heic": make = "var s=atob('\(heic?.base64EncodedString() ?? "")'); var b=new Uint8Array(s.length); for (var i=0;i<s.length;i++) b[i]=s.charCodeAt(i); var f=new File([b],'IMG_0001.HEIC',{type:'image/heic'});"
            case "big": make = "var n=\(bigMB * 1024 * 1024); var b=new Uint8Array(n); b.set([0x89,0x50,0x4e,0x47,0x0d,0x0a,0x1a,0x0a,0,0,0,13,0x49,0x48,0x44,0x52,0,0,0x0f,0xa0,0,0,0x0b,0xb8,8,6,0,0,0]); var f=new File([b],'big.png',{type:'image/png'});"
            default: make = "var b=Uint8Array.from(atob('iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='),function(c){return c.charCodeAt(0)}); var f=new File([b],'held.png',{type:'image/png'});"
            }
            _ = await js("(function(){\(make) var dt=new DataTransfer(); dt.items.add(f); document.dispatchEvent(new DragEvent('drop',{dataTransfer:dt,bubbles:true,cancelable:true})); return true;})()")
            for _ in 0..<30 { if await thumbs() == 1 { return 1 }; await wait(0.1) }
            _ = await js("(function(){\(make) var dt=new DataTransfer(); dt.items.add(f); var i=document.getElementById('dock-file'); i.files=dt.files; i.dispatchEvent(new Event('change')); return true;})()")
            for _ in 0..<30 { if await thumbs() == 1 { return 2 }; await wait(0.1) }
            return 0
        }
        // The page says it holds nothing again: the send was answered (or never was) and no photo waits. The fake Herdr presses 25 keys, one process each, before it takes a prompt, so a send takes 20 to 40 s of a busy machine's time.
        func free(_ secs: Double = 120) async -> Bool {
            for _ in 0..<Int(secs / 0.2) { if await busy() == "false" { return true }; await wait(0.2) }
            return false
        }

        box.loadIfNeeded(); await ReaderPinCheck.settled(box, wait: wait)
        for round in 1...rounds {
            for s in scenarios {
                let tag = "round \(round) \(s)"
                if s.hasSuffix("heic") && heic == nil { print("ui-check: SKIP \(tag) (CONN_HELD_HEIC names no file)"); continue }
                guard await openFresh(A) else { report("\(tag): the lite page drew \(A.prefix(8))", false, "title=\(await js("document.title"))"); continue }
                let before = prompts().count
                let words = "held \(s) \(round) \(Int(Date().timeIntervalSince1970 * 1000))"
                let loads0 = box.pinsLoaded, inPlace0 = box.pinsInPlace
                switch s {
                case "text", "small", "big", "heic", "upload-big", "upload-heic":
                    // Send, then pick another agent 0.6 s later, as a person does who has sent a message and moves on: the page holds the send (in its Undo window, then its upload), so the pick is in place.
                    // "upload-..." picks at the moment the page says it is uploading the photo, after the Undo window has ended: the moment a wait for the window alone would have loaded the page and cancelled the upload.
                    let kind = s.hasPrefix("upload-") ? String(s.dropFirst("upload-".count)) : s
                    await type(words)
                    if kind != "text" {
                        guard await addPhoto(kind: kind) > 0 else { report("\(tag): the photo was added", false, await status()); continue }
                    }
                    _ = await js("document.getElementById('dock-send').click(); true")
                    var sawUploading = false
                    if s.hasPrefix("upload-") {
                        for _ in 0..<(20 * 50) { if await status().contains("uploading") { sawUploading = true; break }; await wait(0.02) }
                    } else { await wait(pickAfter) }
                    let busyAtPick = await busy()
                    box.pin(sessionID: B)
                    let moved = await drawn(B)
                    let freed = await free()
                    let sent = Array(prompts().dropFirst(before))
                    let first = sent.first ?? ""
                    let withPhoto = kind == "text" || first.contains("Attached image") || first.contains("uploads")
                    let pickWhen = s.hasPrefix("upload-") ? "while the photo is uploading" : "0.6 s later"
                    print("ui-check: info held \(tag) busyAtPick=\(busyAtPick) uploadingSeen=\(sawUploading) movedToB=\(moved) loads=\(box.pinsLoaded - loads0) inPlace=\(box.pinsInPlace - inPlace0) prompts=\(sent.count)")
                    report("\(tag): Send, then an agent pick \(pickWhen): the pick is in place (no load), and the pane gets the message once\(kind == "text" ? "" : ", with the photo")",
                           busyAtPick == "true" && (sawUploading || !s.hasPrefix("upload-")) && moved && box.pinsLoaded == loads0 && box.pinsInPlace == inPlace0 + 1 && sent.count == 1 && first.contains(words) && withPhoto,
                           "busyAtPick=\(busyAtPick) uploadingSeen=\(sawUploading) moved=\(moved) loads=\(box.pinsLoaded - loads0) inPlace=\(box.pinsInPlace - inPlace0) prompts=\(sent.count) first='\(first.prefix(160).replacingOccurrences(of: "\n", with: " "))'")
                    // The send has left: the page is free, and the next pick loads the page (which lets go of both conversations).
                    box.pin(sessionID: A)
                    let back = await drawn(A)
                    report("\(tag): once the send has gone the next pick loads the page", freed && back && box.pinsLoaded == loads0 + 1, "free=\(freed) back=\(back) loads=\(box.pinsLoaded - loads0) inPlace=\(box.pinsInPlace - inPlace0)")
                case "back":
                    // Pick B and straight back to A inside the window: both in place, the page ends on A, and the message is sent once.
                    await type(words)
                    _ = await js("document.getElementById('dock-send').click(); true")
                    await wait(pickAfter)
                    box.pin(sessionID: B)
                    await wait(1.0)
                    let midShowsB = await shows(B)
                    box.pin(sessionID: A)
                    await wait(1.0)
                    let endA = await shows(A), endB = await shows(B)
                    _ = await free()
                    let sent = Array(prompts().dropFirst(before))
                    report("\(tag): pick B during a send, then back to A: the page ends on A, in place, and the message is sent once",
                           midShowsB && endA && !endB && box.pinsLoaded == loads0 && box.pinsInPlace == inPlace0 + 2 && sent.count == 1,
                           "midShowsB=\(midShowsB) endShowsA=\(endA) endShowsB=\(endB) loads=\(box.pinsLoaded - loads0) inPlace=\(box.pinsInPlace - inPlace0) prompts=\(sent.count) hash=\(await js("location.hash"))")
                case "draft":
                    // A photo attached and not sent lives in the page's memory only: Conn's picks to B and back keep it (in place), and once it is removed the next pick loads.
                    await type(words)
                    guard await addPhoto(kind: "small") > 0 else { report("\(tag): the photo was added", false, await status()); continue }
                    let busyWithPhoto = await busy()
                    box.pin(sessionID: B); _ = await drawn(B)
                    box.pin(sessionID: A); _ = await drawn(A)
                    await wait(1.0)
                    let kept = await thumbs()
                    let text = await js("document.getElementById('dock-text').value")
                    report("\(tag): a photo attached but not sent stays in A's box across Conn's picks to B and back, and the text with it",
                           busyWithPhoto == "true" && kept == 1 && text == words && box.pinsLoaded == loads0 && box.pinsInPlace == inPlace0 + 2,
                           "busyWithPhoto=\(busyWithPhoto) photos=\(kept) text=\(text == words ? "kept" : "lost") loads=\(box.pinsLoaded - loads0) inPlace=\(box.pinsInPlace - inPlace0)")
                    _ = await js("document.querySelector('#dock-thumbs .thumb-x').click(); true")
                    await wait(0.5)
                    let freed = await busy() == "false"
                    box.pin(sessionID: B)
                    let moved = await drawn(B)
                    await wait(1.0)
                    report("\(tag): with the photo removed the page holds nothing and the next pick loads",
                           freed && moved && box.pinsLoaded == loads0 + 1, "free=\(freed) moved=\(moved) loads=\(box.pinsLoaded - loads0) inPlace=\(box.pinsInPlace - inPlace0)")
                case "free":
                    // Nothing held (the baseline of the design): a pick to another agent loads the page, which is what keeps Conn's memory down.
                    box.pin(sessionID: B)
                    let moved = await drawn(B)
                    await wait(1.0)
                    report("\(tag): nothing held: a pick to another agent loads the page", moved && box.pinsLoaded == loads0 + 1 && box.pinsInPlace == inPlace0, "moved=\(moved) loads=\(box.pinsLoaded - loads0) inPlace=\(box.pinsInPlace - inPlace0)")
                default: break
                }
            }
        }
        box.webView.stopLoading()
    }
}
