// How much memory a reader page costs its web process over time, in a real WKWebView (the engine of Conn's Reader column and Watch columns).
// Run by memory-check.js, which starts the lab and writes new turns while this runs; not meant to be run by hand:
//
//   wk-memory <page url> <seconds> <interval seconds> <width> <height>
//
// A window of that size holds one WKWebView on the lab's reader page (nothing real is read; the window is never shown or made key). Every interval it prints one line:
//
//   SAMPLE <seconds since the page was ready> <footprint MB> <elements>
//
// The footprint is the web process's physical footprint (`ri_phys_footprint` of proc_pid_rusage), the number Activity Monitor shows as Memory (compressed pages included), not the
// resident size, which a busy machine's swapping makes meaningless.
import AppKit
import WebKit
import Darwin

let args = CommandLine.arguments
guard args.count >= 6, let seconds = Double(args[2]), let interval = Double(args[3]), let width = Double(args[4]), let height = Double(args[5]) else { print("usage: wk-memory <url> <seconds> <interval> <w> <h>"); exit(2) }
let url = URL(string: args[1])!

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let config = WKWebViewConfiguration()
config.websiteDataStore = WKWebsiteDataStore.nonPersistent()
// Follow Herdr off, as the Watch column starts it: the Reader column's page would otherwise move itself to the pane the lab's Herdr has in focus.
config.userContentController.addUserScript(WKUserScript(source: "try { localStorage.setItem('tr-follow', '0') } catch (e) {}", injectionTime: .atDocumentStart, forMainFrameOnly: true))
let web = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
// A window WebKit counts as on screen (an off-screen one makes the page hidden and its timers slow), yet nobody sees it or touches it: 2 % opaque, ignoring the mouse, never key.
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

/// The web process's physical footprint in MB, or -1 when it cannot be read.
@MainActor func footprintMB() -> Double {
    guard let pid = (web.value(forKey: "_webProcessIdentifier") as? Int).map({ Int32($0) }), pid > 0 else { return -1 }
    var info = rusage_info_v4()
    let ok = withUnsafeMutablePointer(to: &info) { p in
        p.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
    }
    return ok == 0 ? Double(info.ri_phys_footprint) / 1_048_576 : -1
}

Task { @MainActor in
    web.load(URLRequest(url: url))
    // The page is ready when its conversation is on screen.
    var ready = false
    for _ in 0..<(240 * 4) {
        if (await js("Boolean(document.getElementById('main') && document.getElementById('main').children.length > 0 && / · Reader$/.test(document.title))") as? Bool) == true { ready = true; break }
        await nap(250)
    }
    print(ready ? "READY" : "NOT READY (sampling anyway)")
    fflush(stdout)
    let start = Date()
    while Date().timeIntervalSince(start) < seconds {
        let elements = (await js("document.getElementsByTagName('*').length") as? Int) ?? -1
        print(String(format: "SAMPLE %.0f %.0f %d", Date().timeIntervalSince(start), footprintMB(), elements))
        fflush(stdout)
        await nap(UInt64(interval * 1000))
    }
    exit(0)
}
app.run()
