// SUPERSEDED by reader-tour.js (Conn's own web view, with conversations whose ids differ in their first eight characters). Kept for a raw WKWebView probe; its ids must differ in their first eight characters
// (pane_lab's crew ids and fillers do not: a move between two of them is never waited for).
// What a tour of conversations costs one reader page, in a real WKWebView (the engine of Conn's Reader view): the page is opened on the first conversation and moved to each of the others, then
// left to settle on the last, and the web process's physical footprint (the number Activity Monitor shows) is read. Run by live-page-measure.js (--tour); not meant to be run by hand:
//
//   wk-tour <inplace|load> <page url> <settle seconds> <width> <height> <session id> <session id> ...
//
// inplace: a move is `location.hash = "s=<id>"`, as Conn's Reader view moved the page before the live-page flag (and still does for the embedded page). load: a move is a page load at
// `?conn=<n>#s=<id>`, as `WebBox.loadFragment` does and the Reader view does with the flag on. Prints `MOVE <n> <footprint MB>` after each move, then `SAMPLE <footprint MB>` three times, 5 s apart.
import AppKit
import WebKit
import Darwin

let args = CommandLine.arguments
guard args.count >= 8, let settle = Double(args[3]), let width = Double(args[4]), let height = Double(args[5]) else { print("usage: wk-tour <inplace|load> <url> <settle> <w> <h> <id>..."); exit(2) }
let mode = args[1], base = args[2], ids = Array(args[6...])
guard mode == "inplace" || mode == "load" else { print("mode is inplace or load"); exit(2) }

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let config = WKWebViewConfiguration()
config.websiteDataStore = WKWebsiteDataStore.nonPersistent()
config.userContentController.addUserScript(WKUserScript(source: "try { localStorage.setItem('tr-follow', '0') } catch (e) {}", injectionTime: .atDocumentStart, forMainFrameOnly: true))
let web = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
window.contentView = web
window.alphaValue = 0.02
window.ignoresMouseEvents = true
window.isOpaque = false
window.orderFrontRegardless()

@MainActor func js(_ code: String) async -> Any? {
    await withCheckedContinuation { c in web.evaluateJavaScript(code) { result, _ in c.resume(returning: result) } }
}
func nap(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }

@MainActor func footprintMB() -> Double {
    guard let pid = (web.value(forKey: "_webProcessIdentifier") as? Int).map({ Int32($0) }), pid > 0 else { return -1 }
    var info = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return ok == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : -1
}

/// True once the page shows the conversation whose id starts as `id` does (the reader rewrites its address to the first eight characters of the session it selected) and has drawn it.
@MainActor func shows(_ id: String) async -> Bool {
    let prefix = String(id.prefix(8))
    return (await js("location.hash.indexOf('#s=\(prefix)') === 0 && Boolean(document.getElementById('main') && document.getElementById('main').children.length > 0 && / · Reader$/.test(document.title))") as? Bool) == true
}

@MainActor func waitFor(_ id: String) async -> Bool {
    for _ in 0..<(300 * 4) { if await shows(id) { return true }; await nap(250) }
    return false
}

Task { @MainActor in
    var n = 0
    web.load(URLRequest(url: URL(string: "\(base)#s=\(ids[0])")!))
    var ok = await waitFor(ids[0])
    for id in ids.dropFirst() {
        n += 1
        if mode == "inplace" {
            _ = await js("location.hash = 's=\(id)'")
        } else {
            web.load(URLRequest(url: URL(string: "\(base)?conn=\(n)#s=\(id)")!))
        }
        await nap(500)
        if !(await waitFor(id)) { ok = false }
        await nap(1500)
        print(String(format: "MOVE %d %.0f", n, footprintMB()))
        fflush(stdout)
    }
    print(ok ? "TOUR-DONE" : "TOUR-INCOMPLETE")
    await nap(UInt64(settle * 1000))
    for _ in 0..<3 {
        print(String(format: "SAMPLE %.0f", footprintMB()))
        fflush(stdout)
        await nap(5000)
    }
    exit(0)
}
app.run()
