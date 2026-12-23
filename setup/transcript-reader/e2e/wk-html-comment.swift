// A passage selected inside an HTML file's frame, in a real WKWebView (the engine of Conn's Reader column and Watch columns, and of iOS Safari's rules for frames).
// Run by html-comment-wk-check.js, which starts the lab; not meant to be run by hand:
//
//   wk-html-comment <page url> <screenshots folder> <width> <height> <light|dark> <full|lite> <name prefix>
//
// A window of that size holds one WKWebView on the lab's reader page (nothing real is read; the window is never shown or made key). The lab's HTML file (html-comment-pages.js)
// selects a phrase with the Selection API when the page asks it to, as in html-comment-check.js: the page's own script is driven (a click is a click event on the button), and
// what is looked at is what WebKit does with the frame: the sandboxed frame, the script the server added to it, postMessage, event.source, selectionchange, and the button's place.
// It prints PASS / FAIL lines and writes snapshots of the web view. Real touch selection on a phone is the hand check (ROADMAP, N83).
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count >= 8, let width = Double(args[3]), let height = Double(args[4]) else { print("usage: wk-html-comment <url> <shots> <w> <h> <light|dark> <full|lite> <prefix>"); exit(2) }
let url = URL(string: args[1])!, shots = URL(fileURLWithPath: args[2]), dark = args[5] == "dark", lite = args[6] == "lite", prefix = args[7]

var failed = 0, passed = 0
func check(_ ok: Bool, _ what: String, _ detail: String = "") {
    if ok { passed += 1 } else { failed += 1 }
    print("\(ok ? "PASS" : "FAIL")  \(what)\(detail.isEmpty ? "" : "  " + detail)")
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let config = WKWebViewConfiguration()
// Nothing kept between runs: the reader keeps an unsent message per conversation in localStorage.
config.websiteDataStore = WKWebsiteDataStore.nonPersistent()
let web = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
// A window WebKit counts as on screen (an off-screen one makes the page hidden and its timers slow), yet nobody sees it or touches it: 2 % opaque, ignoring the mouse, never key.
let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
window.contentView = web
window.alphaValue = 0.02
window.ignoresMouseEvents = true
window.isOpaque = false
window.orderFrontRegardless()

@MainActor func js(_ code: String) async -> Any? {
    await withCheckedContinuation { c in web.evaluateJavaScript(code) { result, _ in c.resume(returning: result) } }
}
func nap(_ ms: UInt64) async { try? await Task.sleep(nanoseconds: ms * 1_000_000) }
@MainActor func waitFor(_ expr: String, _ what: String, seconds: Int = 60) async -> Bool {
    for _ in 0..<(seconds * 4) { if (await js("Boolean(\(expr))") as? Bool) == true { return true }; await nap(250) }
    check(false, "waiting for \(what)"); return false
}
@MainActor func shot(_ name: String) async {
    await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
        web.takeSnapshot(with: nil) { image, _ in
            if let image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: shots.appendingPathComponent("\(prefix)\(name).png"))
            }
            c.resume()
        }
    }
}

let helpers = #"""
window.__fr = () => document.querySelector('.htmlframe iframe');
window.__heard = [];
addEventListener('message', e => { const f = window.__fr(); if (f && e.source === f.contentWindow) window.__heard.push(e.data); });
window.__say = c => { window.__fr().contentWindow.postMessage(c, '*'); return true; };
window.__drain = () => { const m = window.__heard; window.__heard = []; return JSON.stringify(m); };
window.__where = () => { const f = window.__fr(), b = document.getElementById('float-comment'), q = x => x.getBoundingClientRect(), fr = q(f), br = q(b), e = document.elementFromPoint((br.left + br.right) / 2, (br.top + br.bottom) / 2);
  return JSON.stringify({ hidden: b.hidden, frame: [fr.left, fr.top, fr.right, fr.bottom], button: [br.left, br.top, br.right, br.bottom], hit: e === b || b.contains(e), sw: document.documentElement.scrollWidth, vw: innerWidth, sandbox: f.getAttribute('sandbox') }); };
window.__type = text => { const t = document.getElementById('dock-text'); t.value = text; t.dispatchEvent(new Event('input', { bubbles: true })); return true; };
window.__dock = () => JSON.stringify({ chip: document.getElementById('dock-chip').hidden ? '' : document.getElementById('dock-chip-title').textContent.trim(), passage: document.getElementById('dock-passage').hidden ? '' : document.getElementById('dock-passage-text').textContent.trim() });
true
"""#
struct Where: Decodable { var hidden: Bool; var frame: [Double]; var button: [Double]; var hit: Bool; var sw: Double; var vw: Double; var sandbox: String? }
struct Heard: Decodable { var reader: String?; var text: String?; var section: String?; var labReply: String?; var found: Bool?; var probe: String?; var rect: [Double]? }
@MainActor func where_() async -> Where? {
    guard let text = await js("window.__where()") as? String else { return nil }
    return try? JSONDecoder().decode(Where.self, from: Data(text.utf8))
}
@MainActor func drain() async -> [Heard] {
    guard let text = await js("window.__drain()") as? String else { return [] }
    return (try? JSONDecoder().decode([Heard].self, from: Data(text.utf8))) ?? []
}
// Asks the file to select this phrase (scrolled to the middle when `scroll` is set); returns what the frame said about it and what the file said it did.
@MainActor func pickWords(_ find: String, scroll: Bool = false) async -> (said: Heard?, lab: Heard?) {
    _ = await js("window.__say({ labCommand: 'clear' }); true"); await nap(500); _ = await drain()
    let extra = scroll ? ", scroll: 'center'" : ""
    _ = await js("window.__say({ labCommand: 'select', find: \"\(find)\"\(extra) }); true")
    var all: [Heard] = []
    for _ in 0..<40 { await nap(250); all += await drain(); if all.contains(where: { $0.reader == "reader-html-selection" && !($0.text ?? "").isEmpty }) { break } }
    _ = await waitFor("!document.getElementById('float-comment').hidden", "the Comment on this button", seconds: 8)
    return (all.last(where: { $0.reader == "reader-html-selection" && !($0.text ?? "").isEmpty }), all.first(where: { $0.labReply == "select" }))
}

final class Nav: NSObject, WKNavigationDelegate {}
let nav = Nav()
web.navigationDelegate = nav

Task { @MainActor in
    web.load(URLRequest(url: url))
    guard await waitFor("document.getElementById('main') && document.getElementById('main').children.length > 0", "the page") else { exit(1) }
    if !lite {
        _ = await js("localStorage.setItem('tr-follow', '0'); true")
        web.reload(); await nap(2500)
        guard await waitFor("document.getElementById('main') && document.getElementById('main').children.length > 0", "the page again") else { exit(1) }
        _ = await js("(() => { const sel = document.querySelector('select[name=session]'); const o = [...sel.options].find(x => x.text.endsWith('crew-1')); sel.value = o.value; sel.dispatchEvent(new Event('change', { bubbles: true })); return true; })()")
    }
    guard await waitFor("document.getElementById('dock') && !document.getElementById('dock').hidden", "the message box") else { exit(1) }
    await nap(1500)
    _ = await js(helpers)
    let scheme = dark ? "dark" : "light", size = "\(Int(width))px"
    // WebKit counts the window as on screen a moment after it is ordered front, and now and then later (the Mac's display waking): wait up to 10 seconds for it.
    var visible = false
    for _ in 0..<40 { if (await js("document.hidden") as? Bool) == false { visible = true; break }; await nap(250) }
    check(visible, "the page counts as visible (its polls and timers run)")
    _ = await js("(() => { const t = document.getElementById('tab-doc'); (t.offsetParent ? t : document.getElementById('view-doc')).click(); return true; })()"); await nap(900)
    _ = await js("(() => { const g = document.querySelector('.ghead'); if (g && g.getAttribute('aria-expanded') !== 'true') g.click(); return true; })()"); await nap(300)
    guard await waitFor("(() => { const r = [...document.querySelectorAll('.frow')].find(x => x.title.endsWith('/plan.html')); if (!r) return false; r.click(); return true; })()", "the row of plan.html") else { exit(1) }
    guard await waitFor("document.querySelector('.htmlframe iframe')", "the frame") else { exit(1) }
    // the file answers when its script has run (and, for this file, its probe of what it can reach)
    var probe = ""
    for _ in 0..<60 {
        _ = await js("window.__say({ labCommand: 'ping' }); true"); await nap(450)
        if let pong = (await drain()).first(where: { $0.labReply == "ping" }), let p = pong.probe, !p.contains("has not run") { probe = p; break }
    }
    let refused = ["parent.document", "parent.location.href", "localStorage", "document.cookie", "fetch"].allSatisfy { probe.contains("\($0): refused") }
    check(refused && probe.contains("origin: reached null"), "[\(size) \(scheme)] the file is sandboxed in WebKit: it reaches nothing of the reader", probe.replacingOccurrences(of: "\n", with: " | "))
    check((await where_())?.sandbox == "allow-scripts", "the frame carries sandbox=\"allow-scripts\" and nothing more")

    let first = await pickWords("Which corner shows the Bookmark list first?")
    var w = await where_()
    check(first.said?.section == "Open questions" && first.said?.text == "Which corner shows the Bookmark list first?", "[\(size) \(scheme)] the frame names the words and the heading above them (selectionchange, postMessage, event.source in WebKit)", "\(first.said?.section ?? "none")")
    if let w, let rect = first.lab?.rect {
        let below = abs(w.button[1] - (w.frame[1] + rect[3] + 6)) <= 2.5 && w.button[0] >= w.frame[0] - 0.5 && w.button[2] <= w.vw && w.button[3] <= w.frame[3]
        check(!w.hidden && below && w.hit && w.sw <= w.vw, "[\(size) \(scheme)] the button is under the words, inside the frame, nothing over it, nothing off the side", "frame \(w.frame) button \(w.button) rect \(rect)")
    } else { check(false, "the button's place could not be read") }
    await shot("-1-button-\(scheme)")
    _ = await js("document.getElementById('float-comment').click(); true"); await nap(500)
    let d = (await js("window.__dock()") as? String) ?? ""
    check(d.contains("Comment on plan.html to crew-1") && d.contains("Which corner shows the Bookmark list first?"), "the click puts the pointer on the message bar", d)
    _ = await js("window.__type('which corner is first?'); document.getElementById('dock-add').click(); true"); await nap(400)
    let second = await pickWords("The reading notes block stays as drawn.", scroll: true)
    w = await where_()
    check(second.said?.section == "Decisions" && !(w?.hidden ?? true) && (w?.hit ?? false), "[\(size) \(scheme)] a second passage, scrolled into view, under another heading", "\(second.said?.section ?? "none")")
    _ = await js("document.getElementById('float-comment').click(); true"); await nap(400)
    _ = await js("window.__type('keep the picture dropped'); document.getElementById('dock-add').click(); true"); await nap(400)
    _ = await js("(() => { const t = document.getElementById('dock-preview-toggle'); if (document.getElementById('dock-preview').hidden) t.click(); return true; })()"); await nap(400)
    let exact = (await js("document.getElementById('dock-preview-text').textContent") as? String) ?? ""
    let expected = "Re the file ~/lab-docs/plan.html, 2 comments:\n\n1. Section \"Open questions\", the part \"Which corner shows the Bookmark list first?\": which corner is first?\n\n2. Section \"Decisions\", the part \"The reading notes block stays as drawn.\": keep the picture dropped"
    check(exact == expected, "[\(size) \(scheme)] \"Exact text\" names the file once with both sections and parts", exact)
    await shot("-2-batch-\(scheme)")
    print("\n\(passed) passed, \(failed) failed")
    exit(failed == 0 ? 0 : 1)
}
app.run()
