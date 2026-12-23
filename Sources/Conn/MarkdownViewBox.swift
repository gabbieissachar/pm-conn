// The web view behind the Editor's rendered markdown view (README "Markdown files in the Editor"). One box serves the whole Editor: it draws whichever markdown file is on screen, so ten open
// markdown tabs cost one web process, and it remembers where each file was scrolled to. The page (Resources/markdown/page.html) has no file or network access of its own: it is loaded from a
// string on an opaque origin under a strict content policy with every network load blocked, and what a document may show from outside goes through Conn's own `conn-doc:` scheme (a local
// picture, checked and served by this class) or comes only after a click on a remote image's Load button (fetched here, not by the page).
import SwiftUI
import WebKit
import ConnCore

/// The page's web view. A right click keeps the copy items and loses the ones that would navigate a page that must never navigate.
final class MarkdownWebView: WKWebView {
    var onAppearanceChange: (() -> Void)?

    /// A web view takes a dropped file for itself (it would try to open it as a page, which is never allowed here). This one takes no drop, so a file dropped on the page reaches the window,
    /// which opens it in the Editor as a drop anywhere else does.
    override func registerForDraggedTypes(_ newTypes: [NSPasteboard.PasteboardType]) {}

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        onAppearanceChange?()
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        let drop: Set<String> = ["WKMenuItemIdentifierReload", "WKMenuItemIdentifierGoBack", "WKMenuItemIdentifierGoForward", "WKMenuItemIdentifierOpenLink", "WKMenuItemIdentifierOpenLinkInNewWindow",
                                 "WKMenuItemIdentifierDownloadLinkedFile", "WKMenuItemIdentifierOpenImageInNewWindow", "WKMenuItemIdentifierDownloadImage", "WKMenuItemIdentifierOpenFrameInNewWindow",
                                 "WKMenuItemIdentifierInspectElement", "WKMenuItemIdentifierShareMenu", "WKMenuItemIdentifierSpeechMenu"]
        for item in menu.items where drop.contains(item.identifier?.rawValue ?? "") { menu.removeItem(item) }
    }
}

/// What the page asks of Conn. The user content controller holds its handlers strongly, so this one holds the box weakly.
private final class MarkdownMessageProxy: NSObject, WKScriptMessageHandlerWithReply {
    weak var box: MarkdownViewBox?
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage, replyHandler: @escaping (Any?, String?) -> Void) {
        // Only the page's own top frame.
        guard message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { replyHandler(nil, nil); return }
        DispatchQueue.main.async { [weak self] in
            MainActor.assumeIsolated { replyHandler(self?.box?.handle(body) ?? false, nil) }
        }
    }
}

/// Serves the page's `conn-doc:` addresses. WebKit calls both methods on the main thread.
private final class MarkdownSchemeHandler: NSObject, WKURLSchemeHandler {
    weak var box: MarkdownViewBox?
    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) { MainActor.assumeIsolated { box?.serve(urlSchemeTask) ?? urlSchemeTask.didFailWithError(URLError(.cancelled)) } }
    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) { MainActor.assumeIsolated { box?.stopped(urlSchemeTask) } }
}

/// A remote picture a person asked for with a click. No cookies, no cache, no credentials, a size and a type limit, and the answer is held to a picture.
/// The address, and every address a redirect leads to, must be a public internet address (`RemoteImagePolicy`): a file cannot use a public host to make Conn send a request into the person's own network.
enum RemoteImage {
    struct Failure: Error, CustomStringConvertible {
        let description: String
        /// Conn refused the address on purpose (not a public address, a redirect it does not follow), so the person is told why.
        var refused = false
    }

    /// Follows a redirect only when the address it leads to passes the same rule as the first one; otherwise the fetch stops there and says why.
    private final class RedirectGuard: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let resolve: RemoteImagePolicy.Resolver
        private let connectedAddressIsPublic: @Sendable (String) -> Bool
        private var hops = 0
        private var current: URL
        private var refusal: String?
        private var measured = false
        init(start: URL, resolve: @escaping RemoteImagePolicy.Resolver, connectedAddressIsPublic: @escaping @Sendable (String) -> Bool) {
            current = start; self.resolve = resolve; self.connectedAddressIsPublic = connectedAddressIsPublic
        }
        var refusedBecause: String? { lock.lock(); defer { lock.unlock() }; return refusal }
        /// The session has reported which addresses its connections landed on.
        var addressesKnown: Bool { lock.lock(); defer { lock.unlock() }; return measured }

        /// The second look. The address was judged by name before the request; this is the address each connection (the first and each redirect hop) really reached, which a name that
        /// answers differently the second time (DNS rebinding) would make a private one. The request has gone by then, so this keeps the answer from being used and tells the person;
        /// it does not unsend the request. A connection through a proxy shows the proxy's address, not the picture's, so it is not judged.
        func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
            var why: String?
            for m in metrics.transactionMetrics where !m.isProxyConnection {
                guard let address = m.remoteAddress else { continue }
                if !connectedAddressIsPublic(address) { why = "it connected to a private address (\(address))"; break }
            }
            lock.lock(); measured = true; if refusal == nil { refusal = why }; lock.unlock()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            lock.lock()
            hops += 1
            let (from, n) = (current, hops)
            lock.unlock()
            guard let to = request.url else { completionHandler(nil); return }
            // This runs on the session's own queue, so resolving the name here blocks nothing the person sees.
            switch RemoteImagePolicy.checkRedirect(from: from, to: to, hops: n, resolve: resolve) {
            case .allowed:
                lock.lock(); current = to; lock.unlock()
                var next = request
                next.httpShouldHandleCookies = false
                completionHandler(next)
            case .refused(let why):
                lock.lock(); refusal = why; lock.unlock()
                completionHandler(nil)
            }
        }
    }

    /// `resolve` is how a host name becomes addresses and `connectedAddressIsPublic` how the address a connection landed on is judged: the system's and the policy's, except in a check that stands in for them.
    static func fetch(_ url: URL, resolve: @escaping RemoteImagePolicy.Resolver = RemoteImagePolicy.system,
                      connectedAddressIsPublic: @escaping @Sendable (String) -> Bool = RemoteImagePolicy.connectedCheck) async throws -> (Data, mimeType: String) {
        // The first address is judged before anything is sent. Resolving a name blocks, so it is done off the main actor and off the cooperative pool.
        let first: RemoteImagePolicy.Verdict = await withCheckedContinuation { c in
            DispatchQueue.global(qos: .userInitiated).async { c.resume(returning: RemoteImagePolicy.check(url, resolve: resolve)) }
        }
        if case .refused(let why) = first { throw Failure(description: why, refused: true) }
        let cfg = URLSessionConfiguration.ephemeral
        cfg.httpCookieAcceptPolicy = .never
        cfg.httpShouldSetCookies = false
        cfg.urlCache = nil
        cfg.timeoutIntervalForRequest = 15
        cfg.timeoutIntervalForResource = 40
        cfg.httpAdditionalHeaders = ["Accept": "image/*", "User-Agent": "Conn"]
        let session = URLSession(configuration: cfg)
        defer { session.finishTasksAndInvalidate() }
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        let redirects = RedirectGuard(start: url, resolve: resolve, connectedAddressIsPublic: connectedAddressIsPublic)
        let (bytes, response) = try await session.bytes(for: request, delegate: redirects)
        if let why = redirects.refusedBecause { throw Failure(description: why, refused: true) }
        guard let http = response as? HTTPURLResponse else { throw Failure(description: "no answer") }
        guard (200..<300).contains(http.statusCode) else { throw Failure(description: "the server answered \(http.statusCode)") }
        let mime = (http.mimeType ?? "").lowercased()
        guard mime.hasPrefix("image/") else { throw Failure(description: "the address is not a picture") }
        if http.expectedContentLength > Int64(MarkdownLinks.maxRemoteImageBytes) { throw Failure(description: "the picture is too big") }
        var data = Data()
        for try await b in bytes {
            data.append(b)
            if data.count > MarkdownLinks.maxRemoteImageBytes { throw Failure(description: "the picture is too big") }
        }
        // The answer is used only once the address it came from is known, and a private one is refused (DNS rebinding: see the delegate).
        var waited = 0
        while !redirects.addressesKnown && waited < 200 { try? await Task.sleep(nanoseconds: 10_000_000); waited += 1 }
        guard redirects.addressesKnown else { throw Failure(description: "it could not confirm which address the picture came from", refused: true) }
        if let why = redirects.refusedBecause { throw Failure(description: why, refused: true) }
        return (data, mime)
    }
}

@MainActor
final class MarkdownViewBox: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    enum Phase: Equatable { case idle, loading, ready, failed(String) }

    /// A link to a web or mail address opens here. A check replaces it with a recorder so it never opens a browser.
    static var openExternal: (URL) -> Void = { NSWorkspace.shared.open($0) }
    /// Where Copy on a code block writes. A check points it at a private pasteboard so it never replaces the person's clipboard.
    static var pasteboard: NSPasteboard = .general
    /// How a remote picture is fetched after a click. A check replaces it with a stand-in, so nothing reaches the network.
    static var fetchRemote: (URL) async throws -> (Data, mimeType: String) = { try await RemoteImage.fetch($0) }

    let webView: MarkdownWebView
    @Published private(set) var phase = Phase.idle
    @Published private(set) var headings: [MarkdownHeading] = []
    /// The heading at the top of the page (nil above the first one). The contents list marks it.
    @Published private(set) var currentHeading: String?
    @Published private(set) var truncated = false
    /// The document whose page is on screen now. nil while another is being drawn, so a view can cover the old page meanwhile.
    @Published private(set) var displayedDoc: ObjectIdentifier?
    /// The Find bar over the page. WebKit's own find bar is not available in a web view of an app (the web view takes no text finder action), so Conn has a small one: the page's text is searched
    /// with `WKWebView.find`, which selects the match and scrolls to it.
    @Published private(set) var findShown = false
    @Published var findText = ""
    /// The last search found nothing.
    @Published private(set) var findMissing = false
    /// Counts up to ask the Find field for the keyboard.
    @Published private(set) var findFocusToken = 0
    /// A link to another file in the document: its resolved address and the fragment, if any. The Editor opens it.
    var onOpenFile: ((URL, String?) -> Void)?
    /// A short notice (title, detail) for the window's toast.
    var onNotice: ((String, String?) -> Void)?

    // For the checks: what the page last said and how often things happened.
    private(set) var scrollY = 0.0
    private(set) var topLine = 0
    private(set) var atBottom = false
    private(set) var contentHeight = 0.0
    private(set) var shows = 0
    private(set) var remoteAllowed: [String] = []
    private(set) var servedPaths: [String] = []
    private(set) var refusedPaths: [String] = []
    private(set) var lastError: String?

    private struct Session {
        let token: String
        let directory: URL?
        var allowedRemote: Set<String> = []
    }
    private var session: Session?
    private var renderer: MarkdownRenderer?
    private var generation = 0
    private var docID: ObjectIdentifier?
    private var scrollPositions: [ObjectIdentifier: Double] = [:]
    private var pendingAnchors: [ObjectIdentifier: String] = [:]
    private var pendingLines: [ObjectIdentifier: Int] = [:]
    private var pageWaiters: [CheckedContinuation<Bool, Never>] = []
    private var loadingPage = false
    private var activeTasks: Set<ObjectIdentifier> = []
    private var tokenCounter = 0
    private let proxy = MarkdownMessageProxy()
    private let schemeHandler = MarkdownSchemeHandler()
    private var resourceDirectory: URL?

    init(resourceDirectory: URL? = MarkdownRenderer.locate()) {
        self.resourceDirectory = resourceDirectory
        let cfg = WKWebViewConfiguration()
        cfg.setURLSchemeHandler(schemeHandler, forURLScheme: MarkdownLinks.scheme)
        webView = MarkdownWebView(frame: .zero, configuration: cfg)
        super.init()
        proxy.box = self
        schemeHandler.box = self
        webView.configuration.userContentController.addScriptMessageHandler(proxy, contentWorld: .page, name: "mdHost")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.allowsBackForwardNavigationGestures = false
        webView.allowsMagnification = true
        webView.unregisterDraggedTypes()
        webView.setValue(false, forKey: "drawsBackground")
        webView.onAppearanceChange = { [weak self] in Task { @MainActor in await self?.applyTheme() } }
    }

    // MARK: showing a document

    /// Draws `doc`. `anchor` (a heading id or the words of a link) and `line` (from 0) say where to land; without either the page lands where this file was last left. Calling it again for the
    /// file on screen draws the new text and keeps the place.
    func show(_ doc: TextFile, anchor: String? = nil, line: Int? = nil) {
        generation += 1
        let gen = generation
        let same = docID == doc.id
        docID = doc.id
        if !same { displayedDoc = nil; headings = []; currentHeading = nil; truncated = false }
        tokenCounter += 1
        let token = "d\(tokenCounter)"
        session = Session(token: token, directory: doc.url?.deletingLastPathComponent())
        let text = doc.text
        let wantedAnchor = anchor ?? pendingAnchors.removeValue(forKey: doc.id)
        let wantedLine = line ?? pendingLines.removeValue(forKey: doc.id)
        let place = same ? scrollY : (scrollPositions[doc.id] ?? 0)
        Task { [weak self] in
            guard let self = self else { return }
            do {
                let renderer = try self.loadRenderer()
                let rendered = try await Task.detached(priority: .userInitiated) { try renderer.render(text, token: token) }.value
                guard await self.ensurePage(), gen == self.generation else { return }
                self.shows += 1
                var payload: [String: Any] = ["html": rendered.html, "truncated": rendered.truncated, "scrollTop": place]
                if let a = wantedAnchor { payload["anchor"] = a } else if let l = wantedLine { payload["line"] = l }
                await self.applyTheme()
                let state = try await self.webView.callAsyncJavaScript("return mdPage.show(p)", arguments: ["p": payload], in: nil, contentWorld: .page) as? [String: Any]
                guard gen == self.generation else { return }
                self.headings = rendered.headings
                self.truncated = rendered.truncated
                self.displayedDoc = doc.id
                self.lastError = nil
                // Where the page landed (the page's reports of its own landing came before the document counted as shown).
                self.applyView(state ?? [:])
            } catch {
                guard gen == self.generation else { return }
                self.lastError = "\(error)"
                self.phase = .failed("\(error)")
                self.displayedDoc = doc.id
            }
        }
    }

    /// A new text for the file on screen (an edit saved elsewhere, a reload): drawn again in place.
    func refresh(_ doc: TextFile) {
        guard docID == doc.id else { return }
        show(doc)
    }

    /// The page should land on `anchor` the next time `doc` is drawn, or now if it is on screen.
    func request(anchor: String, for docID: ObjectIdentifier) {
        if displayedDoc == docID, case .ready = phase { jump(to: anchor) } else { pendingAnchors[docID] = anchor }
    }

    /// The Source view's top line, to land on when the page is next drawn for this document.
    func request(line: Int, for docID: ObjectIdentifier) { pendingLines[docID] = line }

    /// The document was closed: its place is forgotten, and if it is the one on screen the page lets go of its text.
    func forget(_ id: ObjectIdentifier) {
        scrollPositions[id] = nil; pendingAnchors[id] = nil; pendingLines[id] = nil
        if docID == id {
            generation += 1
            docID = nil; displayedDoc = nil; headings = []; currentHeading = nil; session = nil
            if phase == .ready { Task { _ = try? await webView.callAsyncJavaScript("mdPage.show({html: ''})", arguments: [:], in: nil, contentWorld: .page) } }
        }
    }

    /// Scroll to a heading (a click on the contents list). The heading is marked at once; the page keeps it marked until the person scrolls.
    func jump(to id: String) {
        currentHeading = id
        Task { _ = try? await webView.callAsyncJavaScript("return mdPage.jump(id)", arguments: ["id": id], in: nil, contentWorld: .page) }
    }

    func scrollToLine(_ line: Int) {
        Task { _ = try? await webView.callAsyncJavaScript("return mdPage.toLine(line, false)", arguments: ["line": line], in: nil, contentWorld: .page) }
    }

    /// The heading the page is at, as the Source view needs it to land on the same place.
    var currentLine: Int { topLine }

    func focus() { webView.window?.makeFirstResponder(webView) }

    // MARK: find

    func showFind() { findShown = true; findFocusToken += 1 }

    /// The bar goes away with the page (the file is shown as text, or another view is chosen); the keyboard is not moved.
    func closeFindQuietly() { findShown = false; findMissing = false }

    func hideFind() {
        findShown = false; findMissing = false
        Task { _ = try? await webView.callAsyncJavaScript("window.getSelection().removeAllRanges()", arguments: [:], in: nil, contentWorld: .page) }
        focus()
    }

    /// Selects the next (or previous) match of the Find field's text, wrapping round the page. True when there is one.
    @discardableResult
    func find(backwards: Bool = false) async -> Bool {
        guard phase == .ready, !findText.isEmpty else { findMissing = false; return false }
        let cfg = WKFindConfiguration()
        cfg.backwards = backwards; cfg.wraps = true; cfg.caseSensitive = false
        let found = (try? await webView.find(findText, configuration: cfg))?.matchFound ?? false
        findMissing = !found
        return found
    }

    /// The text selected in the page (for a check, and for Copy).
    func selectedText() async -> String {
        (try? await webView.callAsyncJavaScript("return String(window.getSelection())", arguments: [:], in: nil, contentWorld: .page) as? String) ?? ""
    }

    /// What the page says it shows (a check's view of it).
    func pageState() async -> [String: Any] {
        guard phase == .ready else { return [:] }
        return (try? await webView.callAsyncJavaScript("return mdPage.state()", arguments: [:], in: nil, contentWorld: .page) as? [String: Any]) ?? [:]
    }

    // MARK: the page

    private func loadRenderer() throws -> MarkdownRenderer {
        if let r = renderer { return r }
        guard let dir = resourceDirectory else { throw MarkdownRenderError.scriptsMissing("Contents/Resources/\(MarkdownRenderer.resourceFolder)") }
        let r = try MarkdownRenderer(directory: dir)
        renderer = r
        return r
    }

    /// The page, loaded once. True when it is ready.
    private func ensurePage() async -> Bool {
        switch phase {
        case .ready: return true
        case .failed: return false
        case .idle:
            guard let dir = resourceDirectory, let html = Self.compose(dir) else { phase = .failed("the page's files are missing"); return false }
            phase = .loading
            loadingPage = true
            // The page is read by Conn and handed over as text with no base address: an opaque origin of its own, no file access.
            let rules = try? await Self.noNetworkRules()
            webView.configuration.userContentController.removeAllContentRuleLists()
            if let rules = rules { webView.configuration.userContentController.add(rules) }
            webView.loadHTMLString(html, baseURL: nil)
        case .loading: break
        }
        return await withCheckedContinuation { pageWaiters.append($0) }
    }

    /// page.html with its style and script inlined and one nonce for both (the policy lets nothing else run).
    static func compose(_ dir: URL) -> String? {
        func read(_ n: String) -> String? { try? String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) }
        guard let page = read("page.html"), let css = read("page.css"), let js = read("page.js") else { return nil }
        let nonce = (0..<18).map { _ in String(UInt8.random(in: 0...255), radix: 16) }.joined()
        return page.replacingOccurrences(of: "{{NONCE}}", with: nonce).replacingOccurrences(of: "{{CSS}}", with: css).replacingOccurrences(of: "{{JS}}", with: js)
    }

    /// Blocks every load of the page from the network, whatever the page says (the policy says the same; this is the second lock).
    static func noNetworkRules() async throws -> WKContentRuleList? {
        let json = "[" + ["http", "https", "ftp", "ws", "wss"].map { #"{"trigger":{"url-filter":"^\#($0)://.*"},"action":{"type":"block"}}"# }.joined(separator: ",") + "]"
        return try await WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "conn.markdown.no-network", encodedContentRuleList: json)
    }

    /// Hands the page the Editor's own text background and text colour for the web view's appearance (the page's palette is the fallback and matches them today). The text colour has some
    /// transparency in AppKit; it is laid over the background here, so the page gets two plain opaque colours.
    func applyTheme() async {
        guard phase == .ready else { return }
        var bg = (r: 1.0, g: 1.0, b: 1.0), fg = (r: 0.0, g: 0.0, b: 0.0)
        webView.effectiveAppearance.performAsCurrentDrawingAppearance {
            if let c = NSColor.textBackgroundColor.usingColorSpace(.sRGB) { bg = (c.redComponent, c.greenComponent, c.blueComponent) }
            if let c = NSColor.labelColor.usingColorSpace(.sRGB) {
                let a = c.alphaComponent
                fg = (c.redComponent * a + bg.r * (1 - a), c.greenComponent * a + bg.g * (1 - a), c.blueComponent * a + bg.b * (1 - a))
            }
        }
        func hex(_ c: (r: Double, g: Double, b: Double)) -> String { String(format: "#%02x%02x%02x", Int((c.r * 255).rounded()), Int((c.g * 255).rounded()), Int((c.b * 255).rounded())) }
        _ = try? await webView.callAsyncJavaScript("mdPage.theme(bg, fg)", arguments: ["bg": hex(bg), "fg": hex(fg)], in: nil, contentWorld: .page)
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        loadingPage = false
        phase = .ready
        let waiting = pageWaiters; pageWaiters = []
        for w in waiting { w.resume(returning: true) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { pageFailed(error) }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { pageFailed(error) }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The page's process is gone (memory pressure): load the page again and draw what was on screen again.
        phase = .idle
        loadingPage = false
        let waiting = pageWaiters; pageWaiters = []
        for w in waiting { w.resume(returning: false) }
        let id = displayedDoc ?? docID
        displayedDoc = nil
        if id != nil { onProcessLost?() }
    }
    /// The page's web process ended; whoever shows a document draws it again.
    var onProcessLost: (() -> Void)?

    /// The page's own load failed. A navigation Conn cancelled on purpose (a link, a dropped file) is not a failure of the page.
    private func pageFailed(_ error: Error) {
        guard loadingPage, (error as NSError).code != NSURLErrorCancelled else { return }
        loadingPage = false
        phase = .failed(error.localizedDescription)
        let waiting = pageWaiters; pageWaiters = []
        for w in waiting { w.resume(returning: false) }
    }

    /// The page is loaded once from a string; nothing navigates it afterwards (a click on a link is taken by the page's script and handed to Conn).
    func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        decisionHandler(loadingPage ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for navigationAction: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

    // MARK: messages from the page

    /// One message of the page. The answer is true when the page's request was granted (only a remote picture asks).
    func handle(_ body: [String: Any]) -> Bool {
        switch body["type"] as? String {
        case "view":
            // A report from a page that is about to be replaced is ignored.
            guard let id = docID, displayedDoc == id else { return false }
            applyView(body)
        case "theme": Task { await applyTheme() }
        case "link": openLink(body)
        case "copy":
            guard let text = body["text"] as? String, text.utf8.count <= 4 << 20 else { return false }
            Self.pasteboard.clearContents()
            Self.pasteboard.setString(text, forType: .string)
            onNotice?("Copied the code", "\(text.count) characters")
        case "allowRemote":
            guard let address = body["url"] as? String, MarkdownLinks.remoteImageURL(address) != nil, session != nil else { return false }
            session?.allowedRemote.insert(address)
            remoteAllowed.append(address)
            return true
        default: break
        }
        return false
    }

    /// Where the page is: how far it is scrolled, the line at its top, the heading it is at.
    private func applyView(_ v: [String: Any]) {
        scrollY = (v["y"] as? Double) ?? scrollY
        topLine = (v["line"] as? Int) ?? topLine
        atBottom = (v["bottom"] as? Bool) ?? atBottom
        contentHeight = ((v["height"] as? Double) ?? contentHeight)
        if let id = docID { scrollPositions[id] = scrollY }
        let cur = v["current"] as? String
        if cur != currentHeading { currentHeading = cur }
    }

    private func openLink(_ body: [String: Any]) {
        guard let kind = body["kind"] as? String else { return }
        switch kind {
        case "web", "mail":
            if let href = body["href"] as? String, let url = MarkdownLinks.externalURL(href, kind: kind) { Self.openExternal(url) }
        case "file":
            guard let path = body["path"] as? String else { return }
            guard let url = MarkdownLinks.resolve(path: path, documentDirectory: session?.directory) else {
                onNotice?("Conn could not follow that link", "Save this file first: the link is relative to its folder")
                return
            }
            let frag = (body["frag"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            onOpenFile?(url, frag)
        default: break
        }
    }

    // MARK: the conn-doc: scheme

    func stopped(_ task: any WKURLSchemeTask) { activeTasks.remove(ObjectIdentifier(task as AnyObject)) }

    private func finish(_ task: any WKURLSchemeTask, url: URL, data: Data, mime: String) {
        guard activeTasks.remove(ObjectIdentifier(task as AnyObject)) != nil else { return }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": mime, "Content-Length": "\(data.count)", "Cache-Control": "no-store"])
            ?? URLResponse(url: url, mimeType: mime, expectedContentLength: data.count, textEncodingName: nil)
        task.didReceive(response)
        task.didReceive(data)
        task.didFinish()
    }

    private func fail(_ task: any WKURLSchemeTask, _ code: URLError.Code = .fileDoesNotExist) {
        guard activeTasks.remove(ObjectIdentifier(task as AnyObject)) != nil else { return }
        task.didFailWithError(URLError(code))
    }

    func serve(_ task: any WKURLSchemeTask) {
        activeTasks.insert(ObjectIdentifier(task as AnyObject))
        guard let url = task.request.url, let address = MarkdownLinks.parse(url), let s = session else { fail(task); return }
        switch address {
        case .file(let token, let path):
            guard token == s.token else { fail(task); return }
            switch MarkdownLinks.localImage(path: path, documentDirectory: s.directory) {
            case .refused: if refusedPaths.count < 200 { refusedPaths.append(path) }; fail(task)
            case .serve(let file, let mime):
                if servedPaths.count < 200 { servedPaths.append(path) }
                Task { [weak self] in
                    let data = await Task.detached(priority: .userInitiated) { MarkdownLinks.readImage(file) }.value
                    guard let self = self else { return }
                    if let data = data { self.finish(task, url: url, data: data, mime: mime) } else { self.fail(task) }
                }
            }
        case .remote(let token, let address):
            // Only an address the person clicked Load on (the page asked, and Conn agreed, before it set the picture's address).
            guard token == s.token, s.allowedRemote.contains(address), let remote = MarkdownLinks.remoteImageURL(address) else { fail(task); return }
            Task { [weak self] in
                do {
                    let (data, mime) = try await Self.fetchRemote(remote)
                    self?.finish(task, url: url, data: data, mime: mime)
                } catch {
                    // A refusal of Conn's own (a private address, a redirect it does not follow) is said, so a picture that stays a note is not a mystery.
                    if let f = error as? RemoteImage.Failure, f.refused { self?.onNotice?("Conn did not load that picture", f.description) }
                    self?.fail(task, .cannotLoadFromNetwork)
                }
            }
        }
    }
}
