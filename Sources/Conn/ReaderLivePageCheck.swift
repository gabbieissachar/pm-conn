// `--ui-check` steps for the Reader view on the reader's live page (README "The Reader view on the live page"): the flag's two states against two invented pages
// served from a throwaway local server at the reader's own paths (the embedded page's and the live page's), so which page Conn loads is read from what the server was asked
// for, never from the owner's reader. Flag off is the rollback: the embedded page's address is loaded and the live page is never asked for. Flag on: the live page is loaded,
// the embedded page never is, a move to another conversation (a pin, a link into the old address, a click on one) loads the live page at it so the page lets go of the one before, a move within the conversation shown stays in place, a move made while the page says it holds a send or photos is in place too (the next one loads), and no move loads the old page.
import SwiftUI
import WebKit
import ConnCore

@MainActor
enum ReaderLivePageCheck {
    static let embeddedPath = ReaderPage.embeddedPath
    static let livePath = ReaderPage.livePath

    /// A reader stand-in that shows the address's hash and redraws on `hashchange`, as the reader does; `name` says which page it stands in for.
    static func page(_ name: String) -> String {
        """
        <!doctype html><meta charset="utf-8"><title>\(name)</title>
        <p id="name">\(name)</p><p id="now"></p>
        <script>
          function show() { document.getElementById('now').textContent = location.hash; }
          window.addEventListener('hashchange', show); show();
          window.__connBusy = function () { return window.__busy === true; };   // what the reader's page says while it holds a send (in its Undo window or on its way) or photos waiting in a box
        </script>
        """
    }

    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard let server = PinPageServer(pages: [embeddedPath: page("EMBEDDED"), livePath: page("LIVE")]) else {
            report("a scratch local server for the reader pages starts", false, "could not listen"); return
        }
        defer { server.stop() }
        let root = "http://127.0.0.1:\(server.port)"
        let old = URL(string: root + embeddedPath)!
        func which(_ box: WebBox) async -> String { await ReaderPinCheck.js(box, "document.getElementById('name') ? document.getElementById('name').textContent : ''") }
        func hash(_ box: WebBox) async -> String { await ReaderPinCheck.js(box, "document.getElementById('now') ? document.getElementById('now').textContent : ''") }

        // 1. The flag off (the default, and the rollback): the embedded page's address, as always; the live page is never asked for.
        let off = WebHub(fixture: false, resourceDir: nil, readerURL: old, livePage: false)
        let offBox = off.box(.reader)
        offBox.loadIfNeeded(); await ReaderPinCheck.settled(offBox, wait: wait)
        let offName = await which(offBox)
        report("with the live-page flag off the Reader view loads the embedded page's address and the live page is never asked for",
               off.baseURL(.reader) == old && offName == "EMBEDDED" && !server.requested().contains(livePath), "base=\(off.baseURL(.reader).path) shows=\(offName) requested=\(server.requested())")
        let marker = "marker-\(Int.random(in: 100000...999999))"
        _ = await ReaderPinCheck.js(offBox, "window.__liveMarker='\(marker)'")
        offBox.pin(sessionID: "11111111-aaaa")
        let pinned = await ReaderPinCheck.until("#s=11111111-aaaa", wait: wait) { await hash(offBox) }
        offBox.show(address: URL(string: root + embeddedPath + "#s=22222222-bbbb&m=abc-def")!)
        let linked = await ReaderPinCheck.until("#s=22222222-bbbb&m=abc-def", wait: wait) { await hash(offBox) }
        let keptOff = await ReaderPinCheck.js(offBox, "window.__liveMarker || 'gone'")
        report("flag off: a pin and a link into the old address change the address in place, as before (no load, and still no live page)",
               pinned.value == "#s=11111111-aaaa" && linked.value == "#s=22222222-bbbb&m=abc-def" && keptOff == marker && offBox.pinsLoaded == 0 && !server.requested().contains(livePath),
               "pin=\(pinned.value) link=\(linked.value) marker=\(keptOff == marker ? "kept" : keptOff) loads=\(offBox.pinsLoaded) requested=\(server.requested())")
        offBox.webView.stopLoading()

        // 2. The flag on: the live page is the Reader view's page; the embedded page is not asked for by a load, a pin, a link or a click.
        let before = server.requested().filter { $0 == embeddedPath }.count
        let on = WebHub(fixture: false, resourceDir: nil, readerURL: old, livePage: true)
        let onBox = on.box(.reader)
        let liveURL = URL(string: root + livePath)!
        onBox.loadIfNeeded(); await ReaderPinCheck.settled(onBox, wait: wait)
        let onName = await which(onBox)
        report("with the flag on the Reader view loads the live page, on the same server, and the embedded page is not asked for",
               on.baseURL(.reader) == liveURL && onName == "LIVE" && server.requested().filter { $0 == embeddedPath }.count == before, "base=\(on.baseURL(.reader).path) shows=\(onName) embeddedAsked=\(server.requested().filter { $0 == embeddedPath }.count - before)")
        func embeddedAsked() -> Int { server.requested().filter { $0 == embeddedPath }.count - before }
        func markerKept() async -> Bool { await ReaderPinCheck.js(onBox, "window.__liveMarker || 'gone'") == marker }
        _ = await ReaderPinCheck.js(onBox, "window.__liveMarker='\(marker)'")
        // A move to another conversation loads the page at its address: the live page keeps every conversation it was moved to, so a tour of conversations in place held them all (a lab's
        // 18-conversation tour: 302 MB in place, 145 MB with a load for each move). The load is one object, never the 86 MB page.
        onBox.pin(sessionID: "33333333-cccc")
        let pin = await ReaderPinCheck.until("#s=33333333-cccc", wait: wait) { await hash(onBox) }
        await ReaderPinCheck.settled(onBox, wait: wait)
        let gone1 = !(await markerKept())
        report("flag on: a pin to another conversation loads the live page at its address (a new document: the window marker is gone) and not the old page",
               pin.value == "#s=33333333-cccc" && gone1 && onBox.pinsLoaded == 1 && onBox.pinsInPlace == 0 && onBox.shownSession == "33333333-cccc" && embeddedAsked() == 0,
               "shows=\(pin.value) markerGone=\(gone1) inPlace=\(onBox.pinsInPlace) loads=\(onBox.pinsLoaded) shownSession=\(onBox.shownSession ?? "nil") embeddedAsked=\(embeddedAsked())")
        // While the page says it holds a send (held in its Undo window or on its way) or photos waiting in a box, a load would cancel the upload and drop the photos: the move changes the address in place instead,
        // and so does the next one while the page still says so. Nothing waits, so nothing can be lost or end on a stale move.
        _ = await ReaderPinCheck.js(onBox, "window.__liveMarker='\(marker)'; window.__busy = true")
        let loadsBeforeBusy = onBox.pinsLoaded, inPlaceBeforeBusy = onBox.pinsInPlace
        onBox.pin(sessionID: "66666666-ffff")
        let busy1 = await ReaderPinCheck.until("#s=66666666-ffff", wait: wait) { await hash(onBox) }
        onBox.pin(sessionID: "77777777-0000")
        let busy2 = await ReaderPinCheck.until("#s=77777777-0000", wait: wait) { await hash(onBox) }
        let busyKept = await markerKept()
        report("flag on: a move to another conversation while the page says it holds a send or photos changes the address in place, and so does the next one (the page stays, nothing loads)",
               busy1.value == "#s=66666666-ffff" && busy2.value == "#s=77777777-0000" && busyKept && onBox.pinsLoaded == loadsBeforeBusy && onBox.pinsInPlace == inPlaceBeforeBusy + 2 && onBox.shownSession == "77777777-0000" && embeddedAsked() == 0,
               "shows=\(busy2.value) marker=\(busyKept ? "kept" : "gone") loads=\(onBox.pinsLoaded - loadsBeforeBusy) inPlace=\(onBox.pinsInPlace - inPlaceBeforeBusy)")
        // The page is free again (the send went, the photos were sent or removed): the next move loads the page at it, and the conversations the page was moved to are let go.
        _ = await ReaderPinCheck.js(onBox, "window.__busy = false")
        onBox.pin(sessionID: "88888888-1111")
        let freed = await ReaderPinCheck.until("#s=88888888-1111", wait: wait) { await hash(onBox) }
        await ReaderPinCheck.settled(onBox, wait: wait)
        let keptAfter = await markerKept()
        report("flag on: when the page says it holds nothing again the next move loads the live page once, at that move (a new document)",
               freed.value == "#s=88888888-1111" && !keptAfter && onBox.pinsLoaded == loadsBeforeBusy + 1 && embeddedAsked() == 0,
               "shows=\(freed.value) marker=\(keptAfter ? "kept" : "gone") loads=\(onBox.pinsLoaded - loadsBeforeBusy) embeddedAsked=\(embeddedAsked())")
        // The newest move wins: a move to another conversation (the page is asked first) and straight back to a message of the one on screen (in place) ends on the one on screen, and nothing loads afterwards.
        _ = await ReaderPinCheck.js(onBox, "window.__liveMarker='\(marker)'")
        let loadsBeforeBack = onBox.pinsLoaded
        onBox.pin(sessionID: "99999999-2222")
        onBox.pin(sessionID: "88888888-1111", message: "5e6f7a8b-9c0d")
        let back = await ReaderPinCheck.until("#s=88888888-1111&m=5e6f7a8b-9c0d", wait: wait) { await hash(onBox) }
        await wait(1.5)
        let backEnd = await hash(onBox), backKept = await markerKept()
        report("flag on: a move to another conversation followed at once by one back into the conversation on screen ends there, in place, and the first move never loads",
               back.value == "#s=88888888-1111&m=5e6f7a8b-9c0d" && backEnd == back.value && backKept && onBox.pinsLoaded == loadsBeforeBack,
               "shows=\(backEnd) marker=\(backKept ? "kept" : "gone") loads=\(onBox.pinsLoaded - loadsBeforeBack)")
        // A link's fragment is data, never script: while the page is busy, a link (one in a conversation can say anything) whose fragment tries to break out of a script string changes the address and runs nothing.
        // The quote is written raw: `URL.fragment` keeps `%27` encoded, and an encoded quote cannot break out of a string even in the script that pasted the fragment in (the step then passes on the vulnerable code).
        _ = await ReaderPinCheck.js(onBox, "window.__busy = true; window.__injected = 'no'")
        let loadsBeforeHostile = onBox.pinsLoaded
        onBox.show(address: URL(string: root + embeddedPath + "#s=99999999-2222&m=x';window.__injected='yes';'")!)
        await wait(1.0)
        let injected = await ReaderPinCheck.js(onBox, "String(window.__injected)"), hostileHash = await hash(onBox)
        _ = await ReaderPinCheck.js(onBox, "window.__busy = false")
        report("flag on: a link whose fragment tries to break out of a script string, followed while the page is busy, changes the address in place and runs nothing",
               injected == "no" && hostileHash.hasPrefix("#s=99999999-2222") && onBox.pinsLoaded == loadsBeforeHostile, "injected=\(injected) shows=\(hostileHash) loads=\(onBox.pinsLoaded - loadsBeforeHostile)")
        onBox.pin(sessionID: "33333333-cccc")
        _ = await ReaderPinCheck.until("#s=33333333-cccc", wait: wait) { await hash(onBox) }
        await ReaderPinCheck.settled(onBox, wait: wait)
        _ = await ReaderPinCheck.js(onBox, "window.__liveMarker='\(marker)'")
        // A move within the conversation on screen (a message in it) stays in place.
        _ = await ReaderPinCheck.js(onBox, "window.__liveMarker='\(marker)'")
        let inPlaceBeforeWithin = onBox.pinsInPlace, loadsBeforeWithin = onBox.pinsLoaded
        onBox.pin(sessionID: "33333333-cccc", message: "5e6f7a8b-9c0d")
        let within = await ReaderPinCheck.until("#s=33333333-cccc&m=5e6f7a8b-9c0d", wait: wait) { await hash(onBox) }
        let keptWithin = await markerKept()
        report("flag on: a pin to a message of the conversation on screen changes the address in place (marker kept, no load)",
               within.value == "#s=33333333-cccc&m=5e6f7a8b-9c0d" && keptWithin && onBox.pinsInPlace == inPlaceBeforeWithin + 1 && onBox.pinsLoaded == loadsBeforeWithin,
               "shows=\(within.value) inPlace=\(onBox.pinsInPlace - inPlaceBeforeWithin) loads=\(onBox.pinsLoaded - loadsBeforeWithin)")
        // A link from the organizer or the Tasks board names the old address: it is shown on the live page with the hash kept, by a load when it is another conversation.
        onBox.show(address: URL(string: root + embeddedPath + "#s=44444444-dddd&m=5e6f7a8b-9c0d")!)
        let link = await ReaderPinCheck.until("#s=44444444-dddd&m=5e6f7a8b-9c0d", wait: wait) { await hash(onBox) }
        await ReaderPinCheck.settled(onBox, wait: wait)
        let keptLink = await markerKept()
        report("flag on: a link into the old address for another conversation (hash and message kept) loads the live page at it, and the old page is not asked for",
               link.value == "#s=44444444-dddd&m=5e6f7a8b-9c0d" && !keptLink && onBox.webView.url?.path == livePath && embeddedAsked() == 0,
               "shows=\(link.value) path=\(onBox.webView.url?.path ?? "-") loads=\(onBox.pinsLoaded) embeddedAsked=\(embeddedAsked())")
        // The page on screen comes from a pin (its address carries Conn's own `?conn=<n>`), not from the link above: the rule that a message link still names the same page is what this step reads.
        onBox.pin(sessionID: "aaaaaaaa-1111")
        _ = await ReaderPinCheck.until("#s=aaaaaaaa-1111", wait: wait) { await hash(onBox) }
        await ReaderPinCheck.settled(onBox, wait: wait)
        let pinnedQuery = onBox.webView.url?.query ?? ""
        _ = await ReaderPinCheck.js(onBox, "window.__liveMarker='\(marker)'")
        onBox.show(address: URL(string: root + embeddedPath + "#s=aaaaaaaa-1111&m=feed-beef")!)
        let sameLink = await ReaderPinCheck.until("#s=aaaaaaaa-1111&m=feed-beef", wait: wait) { await hash(onBox) }
        let keptSame = await markerKept()
        report("flag on: a link into the old address for a message of the conversation on screen (a page loaded for a pin) is shown in place", pinnedQuery.contains("conn=") && sameLink.value == "#s=aaaaaaaa-1111&m=feed-beef" && keptSame && embeddedAsked() == 0,
               "query=\(pinnedQuery) shows=\(sameLink.value) marker=\(keptSame ? "kept" : "gone") loads=\(onBox.pinsLoaded) embeddedAsked=\(embeddedAsked())")
        // A click on such a link inside the page (the Tasks board's reply link, as a reader in this view meets it) is taken, not followed.
        _ = await ReaderPinCheck.js(onBox, "(function(){var a=document.createElement('a');a.href='\(root + embeddedPath)#s=55555555-eeee&m=feed-beef';document.body.appendChild(a);a.click();a.remove();})()")
        let click = await ReaderPinCheck.until("#s=55555555-eeee&m=feed-beef", wait: wait) { await hash(onBox) }
        await ReaderPinCheck.settled(onBox, wait: wait)
        report("flag on: a click on a link to the old address shows the live page at that hash and does not load the old page",
               click.value == "#s=55555555-eeee&m=feed-beef" && onBox.webView.url?.path == livePath && embeddedAsked() == 0,
               "shows=\(click.value) path=\(onBox.webView.url?.path ?? "-") loads=\(onBox.pinsLoaded) embeddedAsked=\(embeddedAsked())")
        // The pane's own links and the answer from the page are unchanged by the flag: it names the same pane addresses for the organizer.
        report("flag on: the Organizer's address is not touched", on.baseURL(.organizer) == off.baseURL(.organizer), "\(on.baseURL(.organizer).absoluteString)")
        onBox.webView.stopLoading()
    }
}
