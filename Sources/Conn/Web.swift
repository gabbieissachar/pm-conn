// Web panes: the Conn repo's transcript reader (:8768) and Herdr organizer (:8767) shown in WKWebView.
// With --fixture the same two slots load invented local pages instead, so nothing private reaches a screenshot.
// Conn only loads these pages. It never serves them, restarts their servers or writes to them.
import SwiftUI
import WebKit
import ConnCore

enum WebKind: String, CaseIterable, Identifiable {
    case reader = "Reader"
    case organizer = "Organizer"
    var id: String { rawValue }
    var symbol: String { self == .reader ? "text.bubble" : "square.grid.2x2" }
}

final class WebBox: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    enum Phase: Equatable { case idle, loading, ready, failed(String) }

    let kind: WebKind
    let webView: WKWebView
    let baseURL: URL
    let fixtureDir: URL?
    @Published private(set) var phase: Phase = .idle
    @Published private(set) var title = ""
    @Published private(set) var loadSeconds: Double?
    /// The session the page's address names (`#s=<id or its first eight characters>`), which is how the Reader pane's row of
    /// starred sessions knows which chip is on screen. The reader rewrites its address when it picks a session itself, so
    /// this follows its own picker too.
    @Published private(set) var shownSession: String?
    private var urlObservation: NSKeyValueObservation?
    private var loadStart: Date?
    private var pinCounter = 0
    private var pendingHash: String?
    /// A Watch column: the reader's lite page, one conversation per page (see `WatchModel`). It shows its own address, never the
    /// reader's, and tells the model when the person uses it.
    let lite: Bool
    /// What a lite box opens on, as the address fragment (`s=<session>` or `s=<session>&m=<turn id>`), until it has loaded once.
    private(set) var startFragment: String?
    /// The column's content is hidden (Watch focus): the page is blurred and takes no click or key. A lite box only; set by `setContentHidden`.
    @Published private(set) var contentHidden = false
    /// False from the moment a hidden page starts loading until its blur is in place, so a page that is about to be hidden is never drawn readable first.
    @Published private(set) var hideApplied = true
    /// How many times the page was landed on its last reply, and the reply it went to (test hooks).
    private(set) var landings = 0
    private(set) var lastLanded: String?
    /// The person clicked, scrolled, typed or focused inside the page (lite boxes only).
    var onUse: (() -> Void)?
    /// The person clicked a session link in the page (`a[data-session]`, which the reader draws where a reply names another session, and
    /// the Tasks board where a thread links to a reply): the session it names, the reply it names (`data-message`, when it carries a valid
    /// one), and whether the click was a Cmd-click (open it in the normal reader instead of another column).
    /// Lite boxes only; the full reader page keeps its own behaviour for the same link.
    var onSessionLink: ((String, String?, Bool) -> Void)?
    /// The links of a lite page that go to an optional part (`ConnExtension.links`) in place of leaving Conn.
    let links: [ExtensionLinkRule]
    var onExtensionLink: ((_ url: URL, _ command: Bool) -> Void)?
    /// The person clicked a file in the page (`.file-ref[data-path]`, in a reply or in the Documents view): the path the page gave, unchecked. Reader pages only (the full
    /// Reader and the Watch columns); the app opens it in the Editor view (`ReaderFileRef`).
    var onFileRef: ((String) -> Void)?
    /// The person opened the original reply in an answer sheet (the sheet's "Original reply" button): what the page drew, handed over after the page's own panel was closed again
    /// (`replyScript`, README "The original reply panel"). Reader pages only; the app shows it in the native panel.
    var onReplyPanel: ((ReplyPanelContent) -> Void)?
    private var replyProxy: ReplyPanelProxy?
    /// Dictation (README "Dictation in the reader's message box"): the controller that listens to this page's mic, set by `attachDictation`. Reader pages only.
    weak var dictation: DictationController?
    private var dictationProxy: DictationProxy?
    private var useProxy: UseMessageProxy?
    private var linkProxy: SessionLinkProxy?
    private var fileProxy: FileRefProxy?
    /// How many page loads this web view has finished (a test hook: a switch between the Herdr client view and Watch must not add one, README "Both views stay alive").
    private(set) var loads = 0
    /// Set by `release()`: a released box never loads or shows anything again.
    private(set) var released = false
    /// The addresses of Conn's panes by name, so a link between them can be told from one that leaves Conn.
    var paneAddresses: () -> [String: URL] = { [:] }
    /// A link that points at another Conn pane: switch to it and show that address.
    var showInPane: ((WebKind, URL) -> Void)?
    /// How an address handed to `show(address:)` is shown. The Reader pane with the live-page flag on turns the embedded page's address into the live page's (hash kept), so a link in the
    /// organizer or the Tasks board does not load the 86 MB page the flag is there to avoid; every other box shows the address as given.
    var addressMap: (URL) -> URL = { $0 }
    /// The Reader pane with the live-page flag on: a move to another conversation loads the page at its address instead of changing the address in place (`ReaderPage.movesInPlace`), so the page lets go of the conversation it showed before,
    /// except for a move made while the page says it holds a send or photos (`loadFragment`).
    var reloadsOnMove = false
    /// The Reader pane on the live page: a page Conn loaded for a pin (`?conn=<n>`) is still the page an address of the same conversation is shown on, in place.
    var samePageIgnoringPin = false
    /// A link that leaves Conn. A test replaces it with a recorder so a check never opens a browser.
    var openInBrowser: (URL) -> Void = { NSWorkspace.shared.open($0) }

    init(kind: WebKind, baseURL: URL, fixtureDir: URL?, lite: Bool = false, startFragment: String? = nil, links: [ExtensionLinkRule] = []) {
        self.links = links
        self.kind = kind
        self.baseURL = baseURL
        self.fixtureDir = fixtureDir
        self.lite = lite
        self.startFragment = startFragment
        let cfg = WKWebViewConfiguration()
        if kind == .reader { cfg.userContentController.addUserScript(WKUserScript(source: WebBox.listenerWatch, injectionTime: .atDocumentStart, forMainFrameOnly: true)) }
        if kind == .reader { cfg.userContentController.addUserScript(WKUserScript(source: WebBox.hideMachineLine, injectionTime: .atDocumentStart, forMainFrameOnly: true)) }
        let proxy = lite ? UseMessageProxy() : nil
        if let proxy = proxy {
            cfg.userContentController.addUserScript(WKUserScript(source: WebBox.useWatch, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            cfg.userContentController.add(proxy, name: WebBox.useMessage)
        }
        let sessionLinks = lite ? SessionLinkProxy() : nil
        if let sessionLinks {
            cfg.userContentController.addUserScript(WKUserScript(source: WebBox.sessionLinkScript(links), injectionTime: .atDocumentStart, forMainFrameOnly: true))
            cfg.userContentController.add(sessionLinks, name: WebBox.sessionLinkMessage)
        }
        let files = kind == .reader ? FileRefProxy() : nil
        if let files = files {
            cfg.userContentController.addUserScript(WKUserScript(source: WebBox.fileRefScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
            cfg.userContentController.add(files, name: WebBox.fileRefMessage)
        }
        let replies = kind == .reader ? ReplyPanelProxy() : nil
        if let replies = replies {
            // A content world of its own: the page's scripts cannot see the script's variables or post to its handler; it still reads the page's DOM and its events reach it.
            cfg.userContentController.addUserScript(WKUserScript(source: WebBox.replyScript, injectionTime: .atDocumentStart, forMainFrameOnly: true, in: WebBox.replyWorld))
            cfg.userContentController.add(replies, contentWorld: WebBox.replyWorld, name: WebBox.replyMessage)
        }
        webView = WKWebView(frame: .zero, configuration: cfg)
        super.init()
        replies?.box = self
        replyProxy = replies
        proxy?.box = self
        useProxy = proxy
        sessionLinks?.box = self
        linkProxy = sessionLinks
        files?.box = self
        fileProxy = files
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        urlObservation = webView.observe(\.url, options: [.initial, .new]) { [weak self] web, _ in
            let shown = StarSelection.sessionPrefix(inFragment: web.url?.fragment)
            DispatchQueue.main.async { if let self = self, self.shownSession != shown { self.shownSession = shown } }
        }
    }

    var pid: Int32? { (webView.value(forKey: "_webProcessIdentifier") as? Int).map { Int32($0) } }

    /// The address a load without a fragment starts at. A Watch column's page (`lite`) carries `watch=1`, which tells it that the column's own
    /// header already names the session (see `WatchAddress.columnFlag`); every other page is loaded at its plain base.
    private var startURL: URL {
        lite ? (WatchAddress.pageURL(base: baseURL, fragment: nil, pin: nil, column: true) ?? baseURL) : baseURL
    }

    func loadIfNeeded() {
        guard phase == .idle, !released else { return }
        if let f = startFragment { loadFragment(f) } else { load(startURL) }
    }

    func load(_ url: URL) {
        moveSeq += 1
        phase = .loading
        if contentHidden { hideApplied = false }
        loadStart = Date()
        if let dir = fixtureDir, url.isFileURL { webView.loadFileURL(url, allowingReadAccessTo: dir) } else { webView.load(URLRequest(url: url)) }
    }

    func reload() {
        moveSeq += 1
        phase = .loading; loadStart = Date()
        if webView.url == nil { if let f = startFragment { loadFragment(f) } else { load(startURL) } } else { webView.reload() }
    }

    // MARK: a Watch column

    static let useMessage = "connUse"
    /// Tells Conn that the person used the page: a click, a wheel or trackpad scroll, a key, or focus moving into it. Events the
    /// page makes itself (a scroll to a reply) are none of these. At most one message every 200 ms.
    static let useWatch = """
    (function () {
      if (window.__connUse) return;
      window.__connUse = true;
      var last = 0;
      function used() {
        var now = Date.now();
        if (now - last < 200) return;
        last = now;
        try { window.webkit.messageHandlers.\(useMessage).postMessage(1); } catch (e) {}
      }
      ['pointerdown', 'wheel', 'keydown', 'focusin'].forEach(function (t) { window.addEventListener(t, used, { capture: true, passive: true }); });
    })();
    """

    static let sessionLinkMessage = "connSession"
    /// A click on a session link (`a[data-session="<reader session id>"]`, with `data-message="<turn id>"` when it names one reply) is taken before the page
    /// sees it: the page does not navigate, and Conn is told which session (and reply) the link names and whether Cmd was held. Capture phase on the window, so no handler of
    /// the page runs for that click and the page itself is not edited. The keyboard (Enter on a focused link) and a middle click arrive
    /// the same way. Only the Watch columns get this script; the full reader page is left alone.
    static let sessionLinkWatch = sessionLinkScript([])

    /// The same handler also takes a link that `links` matches: the page does not navigate, and Conn is told the address and whether Cmd was held. Conn checks the address again
    /// before it hands it on.
    static func sessionLinkScript(_ links: [ExtensionLinkRule]) -> String {
        let rules = (try? JSONSerialization.data(withJSONObject: links.map { ["host": $0.host, "path": $0.path] })).map { String(decoding: $0, as: UTF8.self) } ?? "[]"
        return """
        (function () {
          if (window.__connSessionLinks) return;
          window.__connSessionLinks = true;
          var LINKS = \(rules);
          function taken(e) {
            var t = e.target;
            var a = t && t.closest ? t.closest('a[data-session]') : null;
            var s = a && a.getAttribute('data-session');
            if (s) {
              e.preventDefault();
              e.stopImmediatePropagation();
              var m = a.getAttribute('data-message');
              try { window.webkit.messageHandlers.\(sessionLinkMessage).postMessage({ session: s, message: typeof m === 'string' ? m : '', reader: !!e.metaKey }); } catch (x) {}
              return;
            }
            if (!LINKS.length) return;
            var l = t && t.closest ? t.closest('a[href]') : null;
            if (!l) return;
            var u; try { u = new URL(l.href, location.href); } catch (x) { return; }
            if (!LINKS.some(function (r) { return u.hostname === r.host && new RegExp(r.path).test(u.pathname); })) return;
            e.preventDefault();
            e.stopImmediatePropagation();
            try { window.webkit.messageHandlers.\(sessionLinkMessage).postMessage({ link: u.href, reader: !!e.metaKey }); } catch (x) {}
          }
          window.addEventListener('click', function (e) { if (e.button === 0) taken(e); }, true);
          window.addEventListener('auxclick', function (e) { if (e.button === 1) taken(e); }, true);
        })();
        """
    }

    static let fileRefMessage = "connFile"
    /// A click on a file the reader names (`a.file-ref[data-path]` in a reply, `button.file-ref[data-path]` in the Documents view, the path absolute) is taken before the
    /// page sees it: the page does not navigate or run its own handler, and Conn is told the path. Capture phase on the window, so the page itself is not edited. The
    /// keyboard (Enter or Space on a focused button or link) and a middle click arrive the same way. The Reader column and the Watch columns both get it; the
    /// Organizer does not. Conn checks the path again (`ReaderFileRef`) before it opens anything. An element that carries `data-machine` names a file of another machine and is never taken.
    static let fileRefScript = """
    (function () {
      if (window.__connFileRefs) return;
      window.__connFileRefs = true;
      function taken(e) {
        var t = e.target;
        var el = t && t.closest ? t.closest('.file-ref[data-path]') : null;
        // A file of another machine is not a file of this Mac, whatever path it has: the page gives such a reference no data-path, and this leaves one that does alone (slice S3).
        if (el && el.hasAttribute('data-machine')) return;
        var p = el && el.getAttribute('data-path');
        if (!el || typeof p !== 'string') return;
        e.preventDefault();
        e.stopImmediatePropagation();
        try { window.webkit.messageHandlers.\(fileRefMessage).postMessage({ path: p }); } catch (x) {}
      }
      window.addEventListener('click', function (e) { if (e.button === 0) taken(e); }, true);
      window.addEventListener('auxclick', function (e) { if (e.button === 1) taken(e); }, true);
    })();
    """

    static let replyMessage = "connReply"
    static let replyWorld = WKContentWorld.world(name: "conn-reply")
    /// The answer sheet's "Original reply" button opens a panel inside the page (`#reply-panel`), which cannot leave the web view it is in. In the same click, after the page's own handler
    /// has drawn the reply into `#reply-body`, this reads it (the HTML the reader's markdown code made, and the page's styles), closes the page's panel again with the page's own Close
    /// (so the sheet does not move aside and no panel flashes), and hands the reply to Conn, which shows it in a native panel that floats over the whole window. A click that closed the page's
    /// panel, or a page without the sheet's elements, is left alone. The page's remembered "open" is reset at load so the next sheet does not open its own panel by itself. The page is not edited.
    static let replyScript = """
    (function () {
      if (window.__connReply) return;
      window.__connReply = true;
      try { sessionStorage.setItem('tr-q-reply', '0'); } catch (e) {}
      function styles() {
        var out = [];
        try {
          Array.prototype.forEach.call(document.styleSheets, function (s) {
            try { Array.prototype.forEach.call(s.cssRules, function (r) { out.push(r.cssText); }); } catch (e) {}
          });
        } catch (e) {}
        return out.join('\\n');
      }
      window.addEventListener('click', function (e) {
        var t = e.target;
        var b = t && t.closest ? t.closest('#reply-open') : null;
        if (!b) return;
        var panel = document.getElementById('reply-panel'), body = document.getElementById('reply-body');
        if (!panel || panel.hidden || !body || !body.innerHTML) return;
        var meta = document.getElementById('reply-meta'), close = document.getElementById('reply-close'), pick = document.getElementById('pick');
        var head = panel.querySelector('.rp-head span');
        var source = '';
        try { var o = pick && pick.selectedOptions && pick.selectedOptions[0]; source = o ? o.text.split(' \\u00b7 ')[0] : ''; } catch (x) {}
        var msg = { title: head ? head.textContent : '', meta: meta ? meta.textContent : '', source: source, html: body.innerHTML, css: styles() };
        if (close) close.click();
        try { window.webkit.messageHandlers.\(replyMessage).postMessage(msg); } catch (x) {}
      }, false);
    })();
    """

    /// Gives this reader page a mic: the dictation script goes in at the end of every document this box loads, in a content world of its own, with one message handler. A page that
    /// has no `#dock-text` is left alone by the script. Nothing is added on a system without the speech API, or when the bundle has no script (a build without `Resources/dictation`).
    func attachDictation(_ controller: DictationController) {
        guard kind == .reader, dictationProxy == nil, controller.supported, let source = DictationPage.script else { return }
        let proxy = DictationProxy()
        proxy.box = self
        dictationProxy = proxy
        dictation = controller
        let ucc = webView.configuration.userContentController
        ucc.addUserScript(WKUserScript(source: source, injectionTime: .atDocumentEnd, forMainFrameOnly: true, in: DictationPage.world))
        ucc.add(proxy, contentWorld: DictationPage.world, name: DictationPage.handlerName)
        controller.register(self)
    }

    /// Tells the page's dictation script something (`DictationPageEvent.json`).
    func sendDictation(_ event: [String: Any]) {
        guard dictationProxy != nil, !released else { return }
        webView.callAsyncJavaScript("if (window.__connDictation) window.__connDictation.event(e)", arguments: ["e": event], in: nil, in: DictationPage.world, completionHandler: nil)
    }

    /// Show a conversation in this column: at its newest turn, or at one turn (the lite page scrolls to that reply and outlines it).
    /// With `reload` false and the page already showing, only the address changes (the page follows it in place, so the column keeps
    /// its scroll in everything else). With `reload` true, or when the page is not ready or does not follow an address change, the
    /// page loads again: a column that moves to another session must not keep the old conversation in memory.
    func showConversation(_ sid: String, message: String?, reload: Bool) {
        guard let frag = WatchAddress.fragment(session: sid, message: message) else { return }
        if phase == .idle { startFragment = frag; return }
        moveSeq += 1
        guard !reload, phase == .ready, WebLinkPolicy.isPage(baseURL, webView.url) else { loadFragment(frag); return }
        changeAddressInPlace(frag) { [weak self] in self?.loadFragment($0) }
    }

    /// Let go of the page: stop loading, drop the delegates and take the web view out of its window, so the web content process
    /// can end. The box is not used again.
    func release() {
        released = true
        urlObservation?.invalidate(); urlObservation = nil
        webView.stopLoading()
        webView.navigationDelegate = nil
        webView.uiDelegate = nil
        webView.removeFromSuperview()
        if lite {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: WebBox.useMessage)
            webView.configuration.userContentController.removeScriptMessageHandler(forName: WebBox.sessionLinkMessage)
        }
        if fileProxy != nil { webView.configuration.userContentController.removeScriptMessageHandler(forName: WebBox.fileRefMessage) }
        if replyProxy != nil { webView.configuration.userContentController.removeScriptMessageHandler(forName: WebBox.replyMessage, contentWorld: WebBox.replyWorld) }
        if dictationProxy != nil {
            webView.configuration.userContentController.removeScriptMessageHandler(forName: DictationPage.handlerName, contentWorld: DictationPage.world)
            dictation?.unregister(self)
        }
        dictationProxy = nil
        dictation = nil
        replyProxy = nil
        onReplyPanel = nil
        useProxy = nil
        linkProxy = nil
        fileProxy = nil
        onFileRef = nil
        onUse = nil
        onSessionLink = nil
        onExtensionLink = nil
    }

    /// Written into the reader page before its own scripts run: it records that the page listens for an address change
    /// (`hashchange`), which is how Conn tells a reader that follows `#s=` while open from an older one that reads it only
    /// at load. Nothing in the page is edited; the page's own `addEventListener` still runs.
    static let listenerFlag = "__connFollowsAddress"
    /// The reader page's linked-machines line is in Conn's toolbar (`AppModel+LinkedMachines.swift`), so a page inside Conn does not draw
    /// its own under the conversation's header. The page opened in a browser keeps it.
    static let hideMachineLine = """
    (function () {
      var style = document.createElement('style');
      style.textContent = '#machines { display: none !important; }';
      document.documentElement.appendChild(style);
    })();
    """

    static let listenerWatch = """
    (function () {
      if (window.\(listenerFlag) !== undefined) return;
      window.\(listenerFlag) = false;
      var add = window.addEventListener;
      window.addEventListener = function (type) { if (type === 'hashchange') window.\(listenerFlag) = true; return add.apply(this, arguments); };
    })();
    """

    /// How many pins were answered by changing the address in place, and how many by loading the page (test hooks).
    private(set) var pinsInPlace = 0
    private(set) var pinsLoaded = 0

    /// Open the reader on one conversation, or on one reply in it (`message`: the reader's address `#s=<session>&m=<reply>`, which
    /// scrolls to that reply and flashes it once). When the page on screen is the reader and it follows an address change while open
    /// (it says so by listening for `hashchange`), only the address fragment changes and the reader switches in place: no page
    /// load, no 19 MB download, the scroll place of the others kept. Otherwise the page is loaded: the first load, another
    /// page or server, an older reader that reads `#s=` only at load, or an in-place change that fails.
    func pin(sessionID: String?, message: String? = nil) {
        guard kind == .reader, let sid = sessionID, sid.range(of: "^[A-Za-z0-9-]{1,64}$", options: .regularExpression) != nil else { return }
        // A reply id that is not one the reader would follow is left out: the session still opens, at its newest turn.
        let reply = message.flatMap { OpenAsk.validMessage($0) ? $0 : nil }
        let fragment = "s=\(sid)" + (reply.map { "&m=\($0)" } ?? "")
        moveSeq += 1
        guard phase == .ready, WebLinkPolicy.isPage(baseURL, webView.url) else { loadFragment(fragment); return }
        guard ReaderPage.movesInPlace(live: reloadsOnMove, shown: shownSession, to: fragment) else { loadFragment(fragment); return }
        changeAddressInPlace(fragment) { [weak self] in self?.loadFragment($0) }
    }

    /// Change the address of the page on screen in place, when it follows an address change (`hashchange`, `listenerFlag`); `fallback` gets the fragment when it does not, when the page started another
    /// load while the question was in flight, or when the change fails. The fragment is data for the page's address, never part of a script.
    private func changeAddressInPlace(_ fragment: String, orElse fallback: @escaping (String) -> Void) {
        webView.evaluateJavaScript("window.\(WebBox.listenerFlag) === true") { [weak self] follows, _ in
            guard let self = self else { return }
            guard (follows as? Bool) == true, self.phase == .ready, WebLinkPolicy.isPage(self.baseURL, self.webView.url) else { fallback(fragment); return }
            // The fragment goes in as an argument, never into the script's text: a move reaches here from `show(address:)` with the fragment of a link (an organizer or Tasks board link, a click on one in the
            // page), which is not checked the way a pin's session and reply ids are.
            self.webView.callAsyncJavaScript("location.hash = fragment", arguments: ["fragment": fragment], in: nil, in: .page) { [weak self] result in
                guard let self = self else { return }
                if case .failure = result { fallback(fragment) } else { self.pinsInPlace += 1 }
            }
        }
    }

    /// The pin as a page load. A live page gets a `?conn=<n>` query so WKWebView treats it as a new document and not as a
    /// fragment jump (a Watch column's page also `watch=1`, see `startURL`); a fixture file takes the hash once it has loaded.
    /// With the live-page flag on, a move first asks the page on screen whether it holds something a load would lose (`window.__connBusy`, the reader's page code: a message held in its 5-second Undo window or on
    /// its way, or photos waiting in a box; a photo is uploaded and the message sent only after the window ends, and a load cancels both). When it does, the address changes in place for that one move, which keeps
    /// the send and the photos (the page's own session switching does), and the next move asks again and loads once the page is free. Nothing waits: the newest move is the only one asked about
    /// (`moveSeq`: a move that began after this one, in place or by a load, takes its place), and a page that has no such question (anything but the reader's lite page) is loaded as before.
    private var moveSeq = 0
    private func loadFragment(_ fragment: String) {
        moveSeq += 1
        guard reloadsOnMove, phase == .ready, fixtureDir == nil, !released else { loadFragmentNow(fragment); return }
        let seq = moveSeq
        webView.evaluateJavaScript("typeof window.__connBusy === 'function' && window.__connBusy() === true") { [weak self] busy, _ in
            guard let self = self, !self.released, self.moveSeq == seq else { return }   // a newer move took over
            if (busy as? Bool) == true { self.changeAddressInPlace(fragment) { [weak self] in self?.loadFragmentNow($0) } } else { self.loadFragmentNow(fragment) }
        }
    }

    private func loadFragmentNow(_ fragment: String) {
        pinsLoaded += 1
        if fixtureDir != nil { pendingHash = fragment; load(startURL); return }
        pinCounter += 1
        if let url = WatchAddress.pageURL(base: baseURL, fragment: fragment, pin: pinCounter, column: lite) { load(url) }
    }

    /// Ask the reader for its open asks from inside the page. The reader's routes need the per-start token, which the reader writes
    /// into the page it serves to a browser tab (`<meta name="reader-token">`) and hands out nowhere else, so the question goes
    /// out the way the page's own scripts send theirs: same origin, token header. nil when the reader page is not loaded (or is
    /// not the reader's), carries no token, or answers anything but 200 (404 `not_built` before the first build, an older reader,
    /// 403, 5xx), when the answer is not JSON, or after 3 seconds. Never throws.
    static let openAsksScript = """
    const meta = document.querySelector('meta[name="reader-token"]');
    const token = meta && meta.content;
    if (!token || token === '__READER_TOKEN__') return null;
    const ctl = new AbortController();
    const timer = setTimeout(() => ctl.abort(), 3000);
    try {
      const r = await fetch(path, { headers: { 'x-transcript-reader-token': token, 'Accept': 'application/json' }, cache: 'no-store', credentials: 'omit', signal: ctl.signal });
      return r.status === 200 ? await r.text() : null;
    } catch (e) { return null; } finally { clearTimeout(timer); }
    """

    /// The question put to one web view that shows a page of the reader's server (the full page, or any page on that origin: the
    /// reader's lite pages carry the same token meta). nil when the view is loading, shows nothing or another origin's page,
    /// or the script finds no token or no good answer.
    @MainActor
    static func readOpenAsks(from web: WKWebView, readerBase: URL) async -> OpenAsksFeed? {
        guard !web.isLoading, let shown = web.url, WebLinkPolicy.sameOrigin(readerBase, shown) else { return nil }
        let result = try? await web.callAsyncJavaScript(WebBox.openAsksScript, arguments: ["path": OpenAsksSource.path], in: nil, contentWorld: .page)
        return (result as? String).flatMap { $0.data(using: .utf8) }.flatMap(OpenAsksFeed.parse)
    }

    @MainActor
    func fetchOpenAsks() async -> OpenAsksFeed? {
        guard kind == .reader, fixtureDir == nil, phase == .ready else { return nil }
        return await WebBox.readOpenAsks(from: webView, readerBase: baseURL)
    }

    /// A new document is on its way in (a load, a move to another conversation): a dictation press the old page started has no button left to be let go of.
    func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        MainActor.assumeIsolated { dictation?.pageChanged(self) }
    }

    /// The page's web process ended: the same.
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        MainActor.assumeIsolated { dictation?.pageChanged(self) }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loads += 1
        phase = .ready
        title = webView.title ?? ""
        if let s = loadStart { loadSeconds = Date().timeIntervalSince(s) }
        if let h = pendingHash { pendingHash = nil; webView.evaluateJavaScript("location.hash='\(h)'", completionHandler: nil) }
        if kind == .organizer { showContextView() }
        if contentHidden { applyHidden() }
    }

    // MARK: hiding a column's content (Watch focus)

    /// Blur the page and make it take no click, key or focus (`on`), or give it back. The blur is a style the page is given (the page's own code and files are not edited), put
    /// in again whenever the page loads anew while the column stays hidden. The page keeps running behind it, so it is current the moment it is shown.
    /// The page's message bar is left out of the blur and takes clicks and keys, so a hidden column can be sent a message without showing it (`hideLiteScript`).
    func setContentHidden(_ on: Bool) {
        guard lite, !released, contentHidden != on else { return }
        contentHidden = on
        applyHidden()
    }

    private func applyHidden() {
        guard contentHidden else {
            hideApplied = true
            if phase == .ready { webView.evaluateJavaScript(WebBox.showScript, completionHandler: nil) }
            return
        }
        hideApplied = false
        guard phase == .ready else { return }      // the load that is on its way puts it in (didFinish)
        webView.evaluateJavaScript(WebBox.hideLiteScript) { [weak self] _, _ in self?.hideApplied = true }
    }

    /// The blur of a reader column's lite page (the owner, 2026-11-27). The lite
    /// page keeps its message bar (`#dock`: the box, Send, Undo, the mention list) as a child of `body`, beside the header and the conversation, so each of the other children is blurred
    /// and made inert on its own and the bar is left as it is: sharp, taking clicks and keys, and its Send is the page's own (every check the reader's server makes, the Undo window, the
    /// reply that comes back counted by the cue strip). A child the page adds later (a toast, a menu) is covered as it appears. A page with no `#dock` that is a child of `body` gets the
    /// whole-page blur, as before. The style is set through the style object (not a style sheet or attribute the page would have to allow), so a page with a strict content policy takes it too.
    static let hideLiteScript = """
    (function () {
      var d = document, b = d.body, bar = d.getElementById('dock');
      if (!b || !bar || bar.parentNode !== b) {
        var h = d.documentElement;
        h.style.setProperty('filter', 'blur(9px) saturate(.7)', 'important');
        h.style.setProperty('pointer-events', 'none', 'important');
        h.style.setProperty('user-select', 'none', 'important');
        try { if (b) { b.inert = true; if (d.activeElement && d.activeElement.blur) d.activeElement.blur(); } } catch (e) {}
        return 'hidden';
      }
      var watch = null;
      function covered(el) { return el.inert && el.hasAttribute('data-conn-hidden') && el.style.getPropertyValue('filter') && el.style.getPropertyValue('pointer-events') === 'none'; }
      function cover(el) {
        if (el === bar || !el.style || /^(SCRIPT|STYLE|LINK|META|NOSCRIPT|TEMPLATE)$/.test(el.tagName) || covered(el)) return;
        el.style.setProperty('filter', 'blur(9px) saturate(.7)', 'important');
        el.style.setProperty('pointer-events', 'none', 'important');
        el.style.setProperty('user-select', 'none', 'important');
        el.setAttribute('data-conn-hidden', '');
        try { el.inert = true; } catch (e) {}
        // The page opens and closes its own menus and sheets by setting inert (and a style) on these elements: what it undoes is put back.
        try { if (watch) watch.observe(el, { attributes: true, attributeFilter: ['inert', 'style', 'data-conn-hidden'] }); } catch (e) {}
      }
      try {
        if (window.__connHideWatch) window.__connHideWatch.disconnect();
        watch = window.__connHideWatch = new MutationObserver(function (list) {
          list.forEach(function (m) {
            if (m.type === 'childList') Array.prototype.forEach.call(m.addedNodes, function (n) { if (n.nodeType === 1) cover(n); });
            else if (m.target !== bar) cover(m.target);
          });
        });
        watch.observe(b, { childList: true });
      } catch (e) {}
      Array.prototype.forEach.call(b.children, cover);
      try { var a = d.activeElement; if (a && a !== b && !bar.contains(a) && a.blur) a.blur(); } catch (e) {}
      return 'hidden';
    })()
    """

    static let showScript = """
    (function () {
      var d = document, h = d.documentElement;
      try { if (window.__connHideWatch) { window.__connHideWatch.disconnect(); window.__connHideWatch = null; } } catch (e) {}
      ['filter', 'pointer-events', 'user-select'].forEach(function (p) { h.style.removeProperty(p); });
      Array.prototype.forEach.call(d.querySelectorAll('[data-conn-hidden]'), function (el) {
        ['filter', 'pointer-events', 'user-select'].forEach(function (p) { el.style.removeProperty(p); });
        el.removeAttribute('data-conn-hidden');
        try { el.inert = false; } catch (e) {}
      });
      try { if (d.body) d.body.inert = false; } catch (e) {}
      return 'shown';
    })()
    """

    /// The id of the newest reply in the conversation the page shows, as the reader names a reply in an address (`&m=<turn id>`). The reader puts the turn's id on every
    /// reply card as `data-turn` (the reader's README "A reply card names its turn"; a message of yours has none), so the newest reply is the last `.reply[data-turn]`. A reader that
    /// does not carry it yet marks the card `data-msg="<turn id>:reply"` instead, which is read when no card has `data-turn`. Empty when the page draws no reply.
    static let lastReplyScript = """
    (function () {
      var t = document.querySelectorAll('.reply[data-turn]');
      if (t.length) return t[t.length - 1].getAttribute('data-turn') || '';
      var n = document.querySelectorAll('[data-msg$=":reply"]');
      if (!n.length) return '';
      var k = n[n.length - 1].getAttribute('data-msg') || '';
      return k.slice(0, k.length - 6);
    })()
    """

    /// Put the page on its newest reply (the one a finished turn ended with): scrolled to just under the header and outlined once, by the reader's own landing for `&m=<turn id>`,
    /// so a clipped reply is opened too. A page that is not drawn yet is tried again for a few seconds. `then` runs when it has landed (or gave up), and is where the blur is lifted:
    /// the page moves while it is still blurred, so the person never sees it jump.
    func landOnLastReply(session sid: String, attempt: Int = 0, then: @escaping () -> Void) {
        guard !released else { then(); return }
        func again() {
            guard attempt < 12 else { then(); return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in self?.landOnLastReply(session: sid, attempt: attempt + 1, then: then) ?? then() }
        }
        guard phase == .ready, WebLinkPolicy.isPage(baseURL, webView.url) else { again(); return }
        webView.evaluateJavaScript(WebBox.lastReplyScript) { [weak self] result, _ in
            guard let self = self else { then(); return }
            guard let uid = result as? String, WatchAddress.validTurn(uid) else { again(); return }
            self.landings += 1
            self.lastLanded = uid
            self.showConversation(sid, message: uid, reload: false)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { then() }
        }
    }

    // MARK: the organizer opens on its Context view

    /// The organizer page starts on its Restart view and has no memory of a chosen view, so Conn selects the Context view
    /// (the button `data-view="context"`) every time the Organizer pane opens or its page loads. The page builds its views
    /// from data it fetches, so the click is checked and repeated a few times until the Context view is the selected one.
    /// Nothing is edited in the page's source; this is one click on its own button.
    func showContextView(attempts: Int = 5) {
        guard kind == .organizer, phase == .ready else { return }
        let script = """
        (function () {
          var b = document.querySelector('[data-view="context"]');
          if (!b) return 'none';
          if (b.getAttribute('aria-selected') !== 'true') b.click();
          return b.getAttribute('aria-selected') === 'true' ? 'selected' : 'clicked';
        })()
        """
        webView.evaluateJavaScript(script) { [weak self] result, _ in
            guard let self = self else { return }
            if (result as? String) == "selected" || attempts <= 1 { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.showContextView(attempts: attempts - 1) }
        }
    }

    /// Which view the organizer shows (test hook): the label of the selected view button, or nil if there is none.
    func selectedOrganizerView(_ done: @escaping (String?) -> Void) {
        webView.evaluateJavaScript("(function(){var b=document.querySelector('[data-view][aria-selected=\"true\"]');return b?b.getAttribute('data-view'):null;})()") { r, _ in done(r as? String) }
    }

    // MARK: links between Conn's panes

    /// Show this exact address in the pane (the reader keeps its `#s=` hash). If the pane already shows that page, only the
    /// hash changes, so nothing reloads.
    func show(address url: URL) {
        let url = addressMap(url)
        moveSeq += 1
        // A fixture page is a file, and a file load takes no fragment: the page is loaded, then the fragment is put in its address, as a pin does (`loadFragmentNow`).
        if fixtureDir != nil, url.isFileURL, let fragment = url.fragment {
            var c = URLComponents(url: url.absoluteURL, resolvingAgainstBaseURL: true)
            c?.fragment = nil
            pendingHash = fragment
            load(c?.url ?? url)
            return
        }
        if fixtureDir == nil, (samePageIgnoringPin ? WebLinkPolicy.samePageIgnoringFragmentAndPin(url, webView.url) : WebLinkPolicy.samePageIgnoringFragment(url, webView.url)), phase == .ready {
            if !ReaderPage.movesInPlace(live: reloadsOnMove, shown: shownSession, to: url.fragment) { loadFragment(url.fragment ?? ""); return }
            let h = (url.fragment ?? "").replacingOccurrences(of: "'", with: "")
            webView.evaluateJavaScript("location.hash='\(h)'", completionHandler: nil)
            return
        }
        load(url)
    }

    private func handle(_ route: WebLinkRoute) {
        switch route {
        case .allow: break
        case .showInPane(let name, let url):
            if let k = WebKind(rawValue: name) { showInPane?(k, url) }
        case .openInBrowser(let url): openInBrowser(url)
        }
    }

    /// `target=_blank` and `window.open` ask for a new window; Conn has none, so the link is routed like any other and no
    /// web view is created (returning nil refuses the new window).
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url {
            let route = WebLinkPolicy.route(for: url, ownBase: baseURL, panes: paneAddresses())
            handle(route == .allow ? (url.scheme == "http" || url.scheme == "https" ? .showInPane(pane: kind.rawValue, url: url) : .allow) : route)
        }
        return nil
    }

    /// A load that another load replaced (a pin right after the page opened, a column moving to another session) reports "cancelled".
    /// That is not a failure: the page that replaced it is on its way, and showing "not reachable" in between would be wrong (ROADMAP N2).
    private func failed(_ error: Error) {
        let e = error as NSError
        if e.domain == NSURLErrorDomain && e.code == NSURLErrorCancelled { return }
        phase = .failed(error.localizedDescription)
    }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { failed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { failed(error) }

    /// A link to the other Conn pane switches to it (exact address, hash kept); any other link that leaves the page opens in
    /// the default browser instead of replacing the pane. Links inside the page, and everything that is not a click, load as usual.
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        // The Reader pane on the live page: a click on a link to the embedded page's address (the Tasks board's reply links, a message link) shows the live page at that hash, in place when it can.
        if kind == .reader, !lite, action.navigationType == .linkActivated, let url = action.request.url, addressMap(url) != url, WebLinkPolicy.sameOrigin(url, baseURL) {
            decisionHandler(.cancel)
            show(address: url)
            return
        }
        if lite, action.navigationType == .linkActivated, let url = action.request.url, links.contains(where: { $0.matches(url) }) {
            decisionHandler(.cancel)
            let command = action.modifierFlags.contains(.command)
            DispatchQueue.main.async { [weak self] in MainActor.assumeIsolated { self?.onExtensionLink?(url, command) } }
            return
        }
        if action.navigationType == .linkActivated, let url = action.request.url {
            let route = WebLinkPolicy.route(for: url, ownBase: baseURL, panes: paneAddresses())
            if route != .allow { handle(route); decisionHandler(.cancel); return }
        }
        decisionHandler(.allow)
    }

    /// DOM probe used by the self test: ready state and element count.
    func probe(_ done: @escaping (String) -> Void) {
        webView.evaluateJavaScript("JSON.stringify({ready:document.readyState,nodes:document.getElementsByTagName('*').length})") { r, e in
            done((r as? String) ?? "error: \(e?.localizedDescription ?? "nil")")
        }
    }
}

/// Receives the page's "used" message without keeping the box alive (the user content controller holds its handlers strongly).
private final class UseMessageProxy: NSObject, WKScriptMessageHandler {
    weak var box: WebBox?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        DispatchQueue.main.async { [weak self] in self?.box?.onUse?() }
    }
}

/// Receives a session link click from a Watch column without keeping the box alive. A session id the lite page would not open is dropped.
private final class SessionLinkProxy: NSObject, WKScriptMessageHandler {
    weak var box: WebBox?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any] else { return }
        let reader = body["reader"] as? Bool ?? false
        if let href = body["link"] as? String {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated {
                    guard let box = self?.box, let url = URL(string: href), box.links.contains(where: { $0.matches(url) }) else { return }
                    box.onExtensionLink?(url, reader)
                }
            }
            return
        }
        guard let session = body["session"] as? String, WatchAddress.validSession(session) else { return }
        // A reply id the lite page would not follow is left off: the session still opens, at its newest turn.
        let message = (body["message"] as? String).flatMap { WatchAddress.validTurn($0) ? $0 : nil }
        DispatchQueue.main.async { [weak self] in self?.box?.onSessionLink?(session, message, reader) }
    }
}

/// Receives the original reply an answer sheet hands over, without keeping the box alive. What is not a reply Conn can show (no HTML, too big) is dropped.
private final class ReplyPanelProxy: NSObject, WKScriptMessageHandler {
    weak var box: WebBox?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        // Only the page's own top frame, from the address Conn loaded it from: the hand-off opens a panel over the whole window, so a frame or a page from elsewhere must not be able to.
        guard message.frameInfo.isMainFrame, let content = ReplyPanelContent.parse(message.body) else { return }
        let origin = message.frameInfo.securityOrigin
        let host = origin.host, scheme = origin.protocol.lowercased()
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated {
                guard let box = self?.box, ReplyPanelOrigin.allows(scheme: scheme, host: host, pageBase: box.baseURL) else { return }
                box.onReplyPanel?(content)
            }
        }
    }
}

/// Receives a file click from a reader page without keeping the box alive. Only a string path is passed on; the app checks it.
private final class FileRefProxy: NSObject, WKScriptMessageHandler {
    weak var box: WebBox?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any], let path = body["path"] as? String else { return }
        DispatchQueue.main.async { [weak self] in self?.box?.onFileRef?(path) }
    }
}

final class WebHub {
    let fixture: Bool
    let resourceDir: URL?
    private(set) var readerBox: WebBox?
    private(set) var organizerBox: WebBox?
    private var madeFarReaderBox: WebBox?
    /// The Reader column's second view: the lite page, for a conversation of another machine, which the embedded page does not list (README "Machines"). Made when one is first shown.
    var farReaderBox: WebBox {
        if let b = madeFarReaderBox { return b }
        let b = make(.reader, far: true); madeFarReaderBox = b; return b
    }
    /// A link in one pane points at the other: the app switches tabs and has the box show the address.
    var onShowPane: ((WebKind, URL) -> Void)?
    /// A click on a file in a reader page (the Reader column or a Watch column): the page's `data-path`, unchecked.
    var onFileRef: ((String) -> Void)?
    /// The original reply an answer sheet in a reader page handed over (the Reader column or a Watch column).
    var onReplyPanel: ((ReplyPanelContent) -> Void)?

    /// A test's stand-in reader: the address the Reader pane (and the asks) use instead of `CONN_READER_URL`.
    private let readerURL: URL?

    /// The app's dictation controller: every reader page this hub makes (the Reader pane, a Watch column) gets a mic from it. nil: none (a check's own hub).
    var dictation: DictationController?

    /// The Reader view on the reader's live page (the lite page: one conversation loaded at a time) instead of the 86 MB embedded page. With nothing set it is on only when the reader has links
    /// (`ReaderPage.flag`, README "The Reader view on the live page"); read once at launch. With it off nothing here changes: the Reader pane loads the embedded page's address, as ever, and a link into it is shown as given.
    let livePage: Bool

    init(fixture: Bool, resourceDir: URL?, readerURL: URL? = nil, livePage: Bool = false) { self.fixture = fixture; self.resourceDir = resourceDir; self.readerURL = readerURL; self.livePage = livePage }

    /// Where each pane's page lives (the same addresses `make` loads).
    func baseURL(_ kind: WebKind) -> URL {
        if fixture, let dir = resourceDir { return dir.appendingPathComponent(kind == .reader ? "fixture-reader.html" : "fixture-organizer.html") }
        if kind == .reader, let u = readerURL { return ReaderPage.shown(u, live: livePage) }
        let env = ProcessInfo.processInfo.environment
        let reader = env["CONN_READER_URL"] ?? "http://localhost:8768/\(ReaderPage.embeddedPath.dropFirst())"
        let organizer = env["CONN_ORGANIZER_URL"] ?? "http://localhost:8767/apps/wip-herdr-workspace-organizer.html"
        return kind == .reader ? ReaderPage.shown(URL(string: reader)!, live: livePage) : URL(string: organizer)!
    }

    /// Web views are created the first time a layout shows them, so a layout without them never pays for WebKit.
    func box(_ kind: WebKind) -> WebBox {
        switch kind {
        case .reader:
            if let b = readerBox { return b }
            let b = make(.reader); readerBox = b; return b
        case .organizer:
            if let b = organizerBox { return b }
            let b = make(.organizer); organizerBox = b; return b
        }
    }

    /// The web view of this kind if one was already made, else nil. It never makes one: the link ladder asks about a page without loading it.
    func existingBox(_ kind: WebKind) -> WebBox? { kind == .reader ? readerBox : organizerBox }

    private func make(_ kind: WebKind, far: Bool = false) -> WebBox {
        let box = WebBox(kind: kind, baseURL: far ? liteBaseURL : baseURL(kind), fixtureDir: fixture ? resourceDir : nil)
        box.paneAddresses = { [weak self] in
            guard let self = self else { return [:] }
            return Dictionary(uniqueKeysWithValues: WebKind.allCases.map { ($0.rawValue, self.baseURL($0)) })
        }
        box.showInPane = { [weak self] k, url in self?.onShowPane?(k, url) }
        if kind == .reader, livePage || far { box.addressMap = { ReaderPage.live($0) }; box.reloadsOnMove = true; box.samePageIgnoringPin = true }
        box.onFileRef = { [weak self] path in self?.onFileRef?(path) }
        box.onReplyPanel = { [weak self] c in self?.onReplyPanel?(c) }
        if kind == .reader, let d = dictation { box.attachDictation(d) }
        return box
    }

    var allBoxes: [WebBox] { [readerBox, madeFarReaderBox, organizerBox].compactMap { $0 } }

    /// The web views of the lite pages (a Watch view's columns) that show pages of the reader's server while Watch is on. nil: Watch is
    /// off, so Conn may load the full Reader page itself to ask. A list, even an empty one: Watch is on, and Conn asks these views (and
    /// the full page if it is already loaded) and never loads the full page just to ask.
    var extraReaderPages: () -> [WKWebView]? = { nil }

    /// The reader's open asks, asked from whichever web view of the reader's server is loaded: the full Reader page first, then
    /// `extraReaderPages` (with Watch on, the columns' pages first and the kept, out of sight full page after them). The first good answer wins. With none loaded and Watch off, the full page is loaded in the background
    /// (asked again on the next beat): a live Conn has to hold a reader page to hold its token. nil: no asks.
    /// `loadIfNeeded` false asks only a page that is already loaded and never loads one: what the store flag's fallback does, because a feed that is stale for one beat (a daemon
    /// restart, a wake from sleep) must not load the 86 MB page and leave it loaded after the feed is fresh again.
    @MainActor
    func fetchOpenAsks(loadIfNeeded: Bool = true) async -> OpenAsksFeed? {
        let base = baseURL(.reader)
        let extra = extraReaderPages()
        // Watch on (`extra` is a list): the columns' pages are on screen, so they answer first, and the full page (kept, out of sight) after them.
        var views = extra ?? []
        if let box = readerBox, box.phase == .ready { if extra == nil { views.insert(box.webView, at: 0) } else { views.append(box.webView) } }
        for v in views { if let feed = await WebBox.readOpenAsks(from: v, readerBase: base) { return feed } }
        if extra == nil && loadIfNeeded { box(.reader).loadIfNeeded() }
        return nil
    }

    /// The reader's lite page, which a Watch column shows one conversation on (reader README, "The lite page"). `CONN_LITE_URL` names
    /// another address; a fixture launch loads an invented page instead.
    var liteBaseURL: URL {
        if fixture, let dir = resourceDir { return dir.appendingPathComponent("fixture-lite.html") }
        let env = ProcessInfo.processInfo.environment
        return URL(string: env["CONN_LITE_URL"] ?? "http://localhost:8768/setup/transcript-reader/out/live/index.html")!
    }

    /// The links of a Watch column that go to an optional part (`ConnExtension.links`).
    var links: [ExtensionLinkRule] = []

    /// A web view for one Watch column. It is not one of the two panes: a link that leaves the page goes to the browser (a column
    /// has no pane to switch to), and the box is dropped when Watch ends.
    func makeLiteBox(startFragment: String?) -> WebBox {
        let box = WebBox(kind: .reader, baseURL: liteBaseURL, fixtureDir: fixture ? resourceDir : nil, lite: true, startFragment: startFragment, links: links)
        box.onFileRef = { [weak self] path in self?.onFileRef?(path) }
        box.onReplyPanel = { [weak self] c in self?.onReplyPanel?(c) }
        if let d = dictation { box.attachDictation(d) }
        return box
    }
}

/// SwiftUI owns this container; the long-lived WKWebView is moved into whichever container is on screen,
/// so layouts can switch without SwiftUI ever managing one NSView in two places at once.
/// The Reader and Organizer tabs share one container (the tab swaps the box under the same SwiftUI view), so it holds
/// exactly one web view at a time: attaching one takes the other out. Left in, the web view attached first would sit
/// behind the one attached second, and its tab would show the other page.
final class WebHostView: NSView {
    func attach(_ web: WKWebView) {
        for other in subviews where other !== web { other.removeFromSuperview() }
        guard web.superview !== self else { return }
        web.removeFromSuperview()
        web.frame = bounds
        web.autoresizingMask = [.width, .height]
        addSubview(web)
    }
}

struct WebPaneRep: NSViewRepresentable {
    let box: WebBox
    func makeNSView(context: Context) -> WebHostView {
        let v = WebHostView()
        v.attach(box.webView)
        // Loading publishes box.phase, so it must not happen while SwiftUI is still computing the view update.
        DispatchQueue.main.async { box.loadIfNeeded() }
        return v
    }
    func updateNSView(_ v: WebHostView, context: Context) {
        v.attach(box.webView)
        // Switching the tab swaps the box under the same view, so makeNSView does not run again: load here too
        // (loadIfNeeded only acts on a box that has never loaded).
        DispatchQueue.main.async { box.loadIfNeeded() }
    }
}
