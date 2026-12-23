// The @ list of the message box in a real WKWebView (the engine and the font rendering of Conn's Reader column and Watch columns).
// Run by mention-wk-check.js, which starts the lab; not meant to be run by hand:
//
//   wk-mention <page url> <screenshots folder> <width> <height> <light|dark> <full|lite> <name prefix>
//
// A window of that size holds one WKWebView on the lab's reader page (nothing real is read; the window is never shown or made key). The page's
// own script is driven: keys are KeyboardEvents sent to the message box (what the list's handler reads: key, shiftKey, isComposing), characters
// go in with the page's own insertText edit (so the box's input events and caret are real), a row is clicked with a real click event. It prints
// PASS / FAIL lines and writes snapshots of the web view. Synthetic events are the limit here: real key presses in WKWebView are the
// hand check (ROADMAP N56 in Conn).
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count >= 8, let width = Double(args[3]), let height = Double(args[4]) else { print("usage: wk-mention <url> <shots> <w> <h> <light|dark> <full|lite> <prefix>"); exit(2) }
let url = URL(string: args[1])!, shots = URL(fileURLWithPath: args[2]), dark = args[5] == "dark", lite = args[6] == "lite", prefix = args[7]

var failed = 0, passed = 0
func check(_ ok: Bool, _ what: String, _ detail: String = "") {
    if ok { passed += 1 } else { failed += 1 }
    print("\(ok ? "PASS" : "FAIL")  \(what)\(detail.isEmpty ? "" : "  " + detail)")
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
let config = WKWebViewConfiguration()
// Nothing kept between runs: the reader keeps an unsent message per conversation in localStorage, and a run that began with the last run's words in the box was not a clean run.
config.websiteDataStore = WKWebsiteDataStore.nonPersistent()
let web = WKWebView(frame: NSRect(x: 0, y: 0, width: width, height: height), configuration: config)
// A window WebKit counts as on screen (an off-screen or ordered-out one makes the page hidden: its timers slow down, its polls stop and typed
// edits are late), yet nobody sees it or touches it: 2 % opaque, ignoring the mouse, never key.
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

let helpers = """
window.__b = () => document.getElementById('dock-text');
window.__rows = () => [...document.querySelectorAll('#dock-mention-list li[role=option]')];
window.__key = (key, extra) => { const e = new KeyboardEvent('keydown', Object.assign({ key, bubbles: true, cancelable: true }, extra || {})); window.__b().dispatchEvent(e); return e.defaultPrevented; };
window.__type = text => { const b = window.__b(); b.focus(); if (!document.execCommand('insertText', false, text)) { b.setRangeText(text, b.selectionStart, b.selectionEnd, 'end'); b.dispatchEvent(new Event('input', { bubbles: true })); } };
window.__held = () => /^Undo/.test(document.getElementById('dock-send').textContent) && window.__b().readOnly;
window.__set = (text, caret) => { const b = window.__b(); b.focus(); b.value = text; b.setSelectionRange(caret, caret); b.dispatchEvent(new Event('input', { bubbles: true })); };
window.__state = () => { const p = document.getElementById('dock-mention'), b = window.__b(), l = document.getElementById('dock-mention-list'), rows = window.__rows(),
  a = rows.findIndex(r => r.getAttribute('aria-selected') === 'true'), pr = p.getBoundingClientRect(), br = b.getBoundingClientRect(), lr = l.getBoundingClientRect(), ar = a >= 0 ? rows[a].getBoundingClientRect() : null;
  const m = rows[0] ? getComputedStyle(rows[0].querySelector('.mname')) : null, h = rows[0] && rows[0].querySelector('b') ? getComputedStyle(rows[0].querySelector('b')) : null;
  return JSON.stringify({ hidden: p.hidden, hasFocus: document.hasFocus(), docHidden: document.hidden, open: !p.hidden, n: rows.length, active: a, activeName: a >= 0 ? rows[a].querySelector('.mname').textContent : '', value: b.value, caret: b.selectionStart, focus: document.activeElement.id,
    above: pr.bottom <= br.top + 1, inside: pr.left >= 0 && pr.right <= innerWidth && pr.top >= 0, noScrollX: document.documentElement.scrollWidth <= innerWidth, inView: !ar || (ar.top >= lr.top - 1 && ar.bottom <= lr.bottom + 1),
    scrolls: l.scrollHeight > l.clientHeight, listH: Math.round(lr.height), names: rows.slice(0, 4).map(r => r.querySelector('.mname').textContent), weight: m ? Number(m.fontWeight) : 0, hit: h ? Number(h.fontWeight) : 0, empty: (l.querySelector('.mention-empty') || {}).textContent || '' }); };
true
"""
struct S: Decodable { var open: Bool; var n: Int; var active: Int; var activeName: String; var value: String; var caret: Int; var focus: String; var above: Bool; var inside: Bool; var noScrollX: Bool; var inView: Bool; var scrolls: Bool; var listH: Int; var names: [String]; var weight: Int; var hit: Int; var empty: String }
@MainActor func state() async -> S {
    let text = await js("window.__state()") as? String ?? "{}"
    if ProcessInfo.processInfo.environment["WK_DEBUG"] != nil { print("  state \(text.prefix(420))") }
    return (try? JSONDecoder().decode(S.self, from: Data(text.utf8))) ?? S(open: false, n: -1, active: -1, activeName: "", value: "", caret: 0, focus: "", above: false, inside: false, noScrollX: false, inView: false, scrolls: false, listH: 0, names: [], weight: 0, hit: 0, empty: "(no state)")
}
@MainActor func key(_ k: String, _ extra: String = "{}") async -> Bool { let r = await js("window.__key('\(k)', \(extra))") as? Bool ?? false; await nap(150); return r }
/// The state once `ok` holds (a page in a web view that is not the front app answers a little late), or after 6 seconds what it is. `lag` is how long it took.
var lag = 0
@MainActor func settle(_ ok: (S) -> Bool) async -> S {
    var s = await state(); var waited = 0
    while !ok(s) && waited < 6000 { await nap(100); waited += 100; s = await state() }
    lag = waited
    return s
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
        _ = await js("(() => { const sel = document.querySelector('select[name=session]'); const o = [...sel.options].find(x => x.text.endsWith('cp-calendar-search')); sel.value = o.value; sel.dispatchEvent(new Event('change', { bubbles: true })); return true; })()")
    }
    guard await waitFor("document.getElementById('dock') && !document.getElementById('dock').hidden", "the message box") else { exit(1) }
    await nap(1500)
    _ = await js(helpers)
    let scheme = dark ? "dark" : "light", size = "\(Int(width))px"
    let dim = (await js("matchMedia('(prefers-color-scheme: dark)').matches") as? Bool) == dark
    check(dim, "WKWebView follows the window's appearance (\(scheme))")
    check((await js("document.hidden") as? Bool) == false, "the page counts as visible (its polls and timers run)")

    _ = await js("window.__b().focus(); window.__type('@'); true")
    var s = await settle { $0.open && $0.n >= 42 }
    check(s.open && s.n >= 42 && s.above && s.inside && s.noScrollX && s.scrolls, "[\(size) \(scheme)] typing @ opens the list above the box, inside the window, scrolling (n=\(s.n))", "listH \(s.listH), \(lag) ms")
    check(s.focus == "dock-text" && s.active == 0, "the caret stays in the box and the first row is chosen", "\(s.focus) \(s.activeName)")
    check(s.weight <= 500 && s.hit == 0, "names are regular weight until letters match", "weight \(s.weight)")
    await shot("-1-open-\(scheme)")

    _ = await js("window.__type('cam'); true")
    s = await settle { $0.names.first == "camper" && $0.n == 2 }
    check(s.names.first == "camper" && s.n == 2 && s.hit >= 700 && s.weight <= 500, "more letters narrow the list and mark the match in bold, the rest regular", "\(s.names) weight \(s.weight)/\(s.hit), \(lag) ms")
    let down = await key("ArrowDown"); s = await settle { $0.active == 1 }
    check(down && s.active == 1, "ArrowDown chooses the next row, and the list stops the key (default prevented)", "\(s.active) prevented \(down)")
    await shot("-2-filtered-\(scheme)")
    _ = await key("ArrowUp"); _ = await key("ArrowUp"); s = await state()
    check(s.active == 1 && s.inView, "ArrowUp twice from the second row goes to the first and round to the last (2 rows)", "\(s.active) of \(s.n)")
    let enter = await key("Enter", "{ shiftKey: true }")
    check(!enter, "Shift+Enter is left to the box (the list does not stop it)")
    _ = await js("window.__set('', 0); true"); s = await settle { !$0.open }
    _ = await js("window.__set('@cam', 4); true"); s = await settle { $0.open && $0.active == 0 && $0.n == 2 }
    let stopped = await key("Enter")
    check(stopped, "Enter is stopped by the list while it is open (so the box does not send)")
    s = await settle { !$0.open }
    check(s.value == "@camper " && s.caret == 8 && !s.open && s.focus == "dock-text", "Enter inserts @camper and a space, closes the list, keeps the focus", "\"\(s.value)\" caret \(s.caret)")
    _ = await js("window.__set('ask  about the plan', 4); window.__type('@te'); true")
    s = await settle { $0.open && $0.n == 2 }
    _ = await js("window.__rows()[1].click(); true")
    s = await settle { !$0.open }
    check(s.value == "ask @teach-onboarding about the plan" && !s.open, "a click on a row inserts it in place and closes the list", "\"\(s.value)\"")
    _ = await js("window.__set('@on', 3); true"); s = await settle { $0.open }
    _ = await key("Escape"); s = await settle { !$0.open }
    check(!s.open && s.value == "@on", "Esc closes the list and keeps the words", "open \(s.open)")
    _ = await js("window.__set('@zzz', 4); true")
    s = await settle { $0.open && $0.n == 0 }
    check(s.open && s.n == 0 && s.empty.contains("No registered session matches"), "a word that matches nothing says so", s.empty)
    _ = await key("Enter")
    var held = false
    for _ in 0..<30 { if (await js("window.__held()") as? Bool) == true { held = true; break }; await nap(100) }
    check(held, "and then Enter reaches the box, which sends (the message is in its Undo window)")
    _ = await key("Escape"); await nap(300)
    _ = await js("window.__set('write to jordan@acmecorp.example', 33); true"); await nap(600)
    check(!(await state()).open, "an address does not open the list")
    _ = await js("window.__set('', 0); window.__type('@'); true")
    s = await settle { $0.open && $0.n >= 42 }
    await shot("-3-reopened-\(scheme)")
    print("\n\(passed) passed, \(failed) failed")
    exit(failed == 0 ? 0 : 1)
}
app.run()
