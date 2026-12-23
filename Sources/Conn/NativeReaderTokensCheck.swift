// `--ui-check` steps of slice Q2 for the native reader (README "The native reader", *The page's palette and type*): the text view draws with the page's design tokens.
// A reader of its own (a folder of made-up files, a model, a window that is never shown) opens the "Palette and type" conversation (`FakeReaderData+Tokens.swift`) at 1,000,
// 480 and 300 pt, light and dark. The steps read what the real text view holds: the colour of each part in the storage (resolved for both appearances and compared with the
// page's own values in `tools/page-tokens.json` through `PageTokens`), the sizes, the side inset and the container's width at each window width, and how wide the longest line
// of a prose paragraph runs. Nothing is read from the reader's server, no pane and no network is reached, and nothing takes focus.
//   CONN_UI_CHECK_ONLY=native-reader-q2 CONN_TEST_DEFAULTS=<id> ./run.sh --fixture --native-reader --ui-check     these steps alone
//   CONN_UI_CHECK_SHOT_DIR=<folder>   pictures of the column at 480 pt (light and dark) and at 1,000 pt, and the conversation's files in `q2-data/` for the page to draw
import SwiftUI
import AppKit
import ConnCore
import ConnReader

@MainActor
enum NativeReaderTokensCheck {
    typealias FX = FakeReaderData

    /// A colour as the platform gives it in one appearance, 0xRRGGBB in sRGB.
    static func hex(_ color: NSColor, dark: Bool) -> UInt32 {
        var out: UInt32 = 0
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            guard let s = color.usingColorSpace(.sRGB) else { return }
            func b(_ v: CGFloat) -> UInt32 { UInt32((v * 255).rounded()) }
            out = b(s.redComponent) << 16 | b(s.greenComponent) << 8 | b(s.blueComponent)
        }
        return out
    }

    /// Whether a stored text colour is the page's token, in both appearances (a token is a custom dynamic colour, so it is never `==` to a system colour).
    static func isToken(_ color: NSColor?, _ name: String) -> Bool {
        guard let color, let l = PageTokens.hex(name, dark: false), let d = PageTokens.hex(name, dark: true) else { return false }
        return hex(color, dark: false) == l && hex(color, dark: true) == d
    }

    /// A reader of its own on the conversation, in a borderless window at `width` by `height` that is never shown.
    private static func open(_ folder: URL, width: CGFloat, height: CGFloat = 1000, dark: Bool, wait: NativeReaderCheck.Wait) async -> (model: ReaderModel, window: NSWindow)? {
        let m = ReaderModel(source: FolderReaderSource(folder: folder), cacheDir: nil)
        let win = NSWindow(contentRect: NSRect(x: -3000, y: -3000, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
        win.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        win.contentView = m.controller.container
        m.controller.container.frame = NSRect(x: 0, y: 0, width: width, height: height)
        m.setVisible(true)
        m.show(session: FX.tokensSession)
        _ = await NativeReaderCheck.until(wait, 15) { m.phase == .ready && m.whole && m.turnCount == 6 }
        guard m.phase == .ready, m.turnCount == 6 else { m.release(); return nil }
        m.controller.container.layoutSubtreeIfNeeded()
        m.controller.scrollToTurn(uid: FX.uid(FX.tokensSession, 0)); m.controller.settle()
        await wait(0.3)
        m.controller.container.layoutSubtreeIfNeeded(); m.controller.settle()
        return (m, win)
    }

    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader's palette and type (made-up conversations only; run with --fixture)"); return }
        setvbuf(stdout, nil, _IOLBF, 0)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-native-reader-q2-\(getpid())")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let folder = dir.appendingPathComponent("live")
        do { try FX.write([FX.tokensConversation()], to: folder) } catch { report("native reader palette and type: the made-up files are written", false, "\(error)"); return }
        let shots = ProcessInfo.processInfo.environment["CONN_UI_CHECK_SHOT_DIR"].map { URL(fileURLWithPath: $0) }
        if let shots {
            try? FileManager.default.createDirectory(at: shots, withIntermediateDirectories: true)
            try? FX.write([FX.tokensConversation()], to: shots.appendingPathComponent("q2-data"))
        }
        func shot(_ win: NSWindow, _ name: String) async {
            guard let shots else { return }
            await Capture.window(to: shots.appendingPathComponent(name), webSnapshots: false, of: win)
        }

        // 1. A column of 480 pt, light: the colours of each part of the stored text, for both appearances.
        guard let (m, win) = await open(folder, width: 480, dark: false, wait: wait) else {
            report("native reader palette and type: the Palette and type conversation opens in a reader of its own", false, "it did not open in 15 s"); return
        }
        let c = m.controller
        report("native reader palette and type: the Palette and type conversation opens in a reader of its own", m.turnCount == 6 && m.title == FX.tokensLabel, "turns=\(m.turnCount) title=\(m.title)")
        func attribute(_ key: NSAttributedString.Key, of word: String, turn n: Int) -> Any? {
            let r = c.range(ofTurns: n, through: n)
            let found = (c.storage.string as NSString).range(of: word, range: r)
            guard found.location != NSNotFound else { return nil }
            return c.storage.attribute(key, at: found.location, effectiveRange: nil)
        }
        /// Whether a part of the text is the page's token in both appearances.
        func token(_ key: NSAttributedString.Key, _ word: String, turn n: Int, is name: String) -> Bool {
            isToken(attribute(key, of: word, turn: n) as? NSColor, name)
        }
        report("native reader palette and type: your name on a header is the page's blue, Firstmate's is its purple and a peer's is the ink",
               token(.foregroundColor, "You", turn: 0, is: "you") && token(.foregroundColor, "Firstmate", turn: 1, is: "mate") && token(.foregroundColor, "worker-alpha", turn: 2, is: "ink"),
               "you=\(token(.foregroundColor, "You", turn: 0, is: "you")) mate=\(token(.foregroundColor, "Firstmate", turn: 1, is: "mate")) peer=\(token(.foregroundColor, "worker-alpha", turn: 2, is: "ink"))")
        report("native reader palette and type: \"Needs you\" is the page's yellow on its wash, \"Answered\" is the grey chip",
               token(.foregroundColor, "Needs you", turn: 0, is: "ask") && token(.backgroundColor, "Needs you", turn: 0, is: "ask-wash")
               && token(.foregroundColor, "Answered", turn: 1, is: "muted") && token(.backgroundColor, "Answered", turn: 1, is: "code"),
               "needs=\(token(.foregroundColor, "Needs you", turn: 0, is: "ask")) wash=\(token(.backgroundColor, "Needs you", turn: 0, is: "ask-wash")) answered=\(token(.foregroundColor, "Answered", turn: 1, is: "muted"))")
        report("native reader palette and type: a failed step is the page's red, and the reply's words are the ink",
               token(.foregroundColor, "failed", turn: 2, is: "open") && token(.foregroundColor, "What I found", turn: 0, is: "ink") && token(.foregroundColor, "This paragraph", turn: 5, is: "ink"),
               "failed=\(token(.foregroundColor, "failed", turn: 2, is: "open")) heading=\(token(.foregroundColor, "What I found", turn: 0, is: "ink"))")
        func size(_ word: String, turn n: Int) -> CGFloat { (attribute(.font, of: word, turn: n) as? NSFont)?.pointSize ?? -1 }
        report("native reader palette and type: the body is 16 pt, a heading 15, a code span 13 and a code block 12",
               size("This paragraph", turn: 5) == 16 && size("What I found", turn: 0) == 15 && size("make check", turn: 2) == 13 && size("swift build", turn: 1) == 12,
               "body=\(size("This paragraph", turn: 5)) heading=\(size("What I found", turn: 0)) code=\(size("make check", turn: 2)) block=\(size("swift build", turn: 1))")
        report("native reader palette and type: the asks box is the page's wash and the dates read like the page's (\"Mon, Nov 30 08:03\", in this Mac's zone)",
               c.askBoxFragmentCount() >= 1 && c.turnText(FX.uid(FX.tokensSession, 0)).range(of: #"[A-Z][a-z]{2}, [A-Z][a-z]{2} \d{1,2} \d{2}:\d{2}"#, options: .regularExpression) != nil,
               "askBoxes=\(c.askBoxFragmentCount())")

        // 2. The width: the inset, the container and the longest line of a prose paragraph, at three window widths.
        func geometry(_ m: ReaderModel) -> (inset: CGFloat, container: CGFloat, line: CGFloat)? {
            guard let tv = m.controller.hostedTextView, let tlm = tv.textLayoutManager, let tcm = tlm.textContentManager else { return nil }
            let r = m.controller.range(ofTurns: 5, through: 5)
            guard let start = tcm.location(tcm.documentRange.location, offsetBy: r.location), let end = tcm.location(start, offsetBy: r.length),
                  let range = NSTextRange(location: start, end: end) else { return nil }
            tlm.ensureLayout(for: range)
            var widest: CGFloat = 0
            tlm.enumerateTextLayoutFragments(from: start, options: [.ensuresLayout]) { fragment in
                guard fragment.rangeInElement.location.compare(end) == .orderedAscending else { return false }
                let text = (fragment.textElement as? NSTextParagraph)?.attributedString.string ?? ""
                if text.hasPrefix("This paragraph") { for l in fragment.textLineFragments { widest = max(widest, l.typographicBounds.width) } }
                return true
            }
            return (tv.textContainerInset.width, tv.textContainer?.size.width ?? -1, widest)
        }
        c.scrollToTurn(uid: FX.uid(FX.tokensSession, 5)); c.settle()
        let narrow = geometry(m)
        report("native reader palette and type: in a column of 480 pt the cards keep the page's side padding and the prose fills the card's line",
               narrow.map { $0.inset == 12 && $0.container == 456 && $0.line > 380 && $0.line <= 431 } ?? false, "geometry=\(String(describing: narrow))")
        if let (wide, wideWin) = await open(folder, width: 1000, dark: false, wait: wait) {
            wide.controller.scrollToTurn(uid: FX.uid(FX.tokensSession, 5)); wide.controller.settle(); await wait(0.3)
            let g = geometry(wide)
            report("native reader palette and type: in a window of 1,000 pt the column is 680 pt, centred, and a prose line stops at 560 pt",
                   g.map { $0.inset == 160 && $0.container == 680 && $0.line > 500 && $0.line <= 561 } ?? false, "geometry=\(String(describing: g))")
            wide.controller.scrollToTurn(uid: FX.uid(FX.tokensSession, 0)); wide.controller.settle(); await wait(0.3)
            await shot(wideWin, "native-reader-q2-1000-light.png")
            wide.release()
        } else { report("native reader palette and type: a reader of 1,000 pt opens", false, "it did not open") }
        if let (thin, thinWin) = await open(folder, width: 300, height: 600, dark: false, wait: wait) {
            thin.controller.scrollToTurn(uid: FX.uid(FX.tokensSession, 5)); thin.controller.settle()
            let g = geometry(thin)
            report("native reader palette and type: in a column of 300 pt the text keeps the gutter and no prose line is cut short of the width",
                   g.map { $0.inset == 12 && $0.container == 276 && $0.line > 200 && $0.line <= 251 } ?? false, "geometry=\(String(describing: g))")
            _ = thinWin
            thin.release()
        } else { report("native reader palette and type: a reader of 300 pt opens", false, "it did not open") }

        // 3. Pictures of the column at 480 pt: the page's own pair is made from the same files (README "Test notes").
        c.scrollToTurn(uid: FX.uid(FX.tokensSession, 0)); c.settle(); await wait(0.4)
        await shot(win, "native-reader-q2-480-light.png")
        m.release()
        if let (dark, darkWin) = await open(folder, width: 480, dark: true, wait: wait) {
            let back = dark.controller.hostedTextView.map { hex($0.backgroundColor, dark: true) }
            report("native reader palette and type: in the dark appearance the text area is the page's dark wash (the cards are the paper on it), and the window is dark",
                   back == PageTokens.hex("wash", dark: true) && darkWin.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, "paper=\(back.map { String($0, radix: 16) } ?? "none")")
            await shot(darkWin, "native-reader-q2-480-dark.png")
            dark.release()
        } else { report("native reader palette and type: a dark reader of 480 pt opens", false, "it did not open") }
        win.contentView = nil
    }
}
