import Testing
import Foundation
#if os(macOS)
import AppKit
#endif
@testable import ConnReader

/// The page's design tokens held in the native reader (slice Q2). `tools/page-tokens.json` is what `tools/page-tokens.js` reads from the page
/// (`tools/page-tokens.test.js` fails when the page and the file differ); these tests fail when a native colour, size, width or the date
/// format differs from that file, and check that what the text draws is made from the tokens.
@Suite("Native reader: the page's tokens") struct PageTokensTests {
    /// The committed manifest, read by its path from this file (the tests run in the repository they were compiled in).
    /// A missing or damaged file is nil, never a crash: `theManifestIsThere` says so, and the tests that read it fail one by one.
    static let manifest: [String: Any]? = {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        guard let data = try? Data(contentsOf: root.appendingPathComponent("tools/page-tokens.json")) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }()
    static var colors: [String: [String: String]] { manifest?["colors"] as? [String: [String: String]] ?? [:] }
    static var type: [String: [String: Double]] { manifest?["type"] as? [String: [String: Double]] ?? [:] }
    static var widths: [String: Double] { manifest?["widths"] as? [String: Double] ?? [:] }
    static var date: [String: Any] { manifest?["date"] as? [String: Any] ?? [:] }

    static func hex(_ s: String) -> UInt32 { UInt32(s.dropFirst(), radix: 16)! }

    @Test func theManifestIsThere() {
        #expect(Self.manifest != nil && !Self.colors.isEmpty && !Self.type.isEmpty && !Self.widths.isEmpty && !Self.date.isEmpty,
                "tools/page-tokens.json is missing or not the shape tools/page-tokens.js writes")
    }

    // MARK: Colours

    @Test func everyNativeColourIsThePagesInBothSchemes() {
        #expect(!PageTokens.colors.isEmpty)
        for c in PageTokens.colors {
            guard let page = Self.colors[c.name] else { Issue.record("the page has no colour named \(c.name)"); continue }
            #expect(c.light == Self.hex(page["light"]!), "\(c.name) light is \(String(c.light, radix: 16)), the page's \(page["light"]!)")
            #expect(c.dark == Self.hex(page["dark"]!), "\(c.name) dark is \(String(c.dark, radix: 16)), the page's \(page["dark"]!)")
        }
    }

    @Test func theColoursTheReaderDrawsWithAreAllThere() {
        let needed = ["ink", "muted", "faint", "line", "paper", "wash", "you", "you-wash", "mate", "mate-wash", "ask", "ask-wash", "ask-line", "ok", "ok-wash", "open", "code", "dim"]
        let have = Set(PageTokens.colors.map(\.name))
        for name in needed { #expect(have.contains(name), "the native reader lacks the page's --\(name)") }
        #expect(Set(PageTokens.colors.map(\.name)).count == PageTokens.colors.count, "no name twice")
    }

    #if os(macOS)
    /// A token's colour as the platform resolves it for one appearance: sRGB bytes, 0xRRGGBB.
    static func resolved(_ c: NSColor, dark: Bool) -> UInt32 {
        var out: UInt32 = 0
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            let s = c.usingColorSpace(.sRGB)!
            func b(_ v: CGFloat) -> UInt32 { UInt32((v * 255).rounded()) }
            out = b(s.redComponent) << 16 | b(s.greenComponent) << 8 | b(s.blueComponent)
        }
        return out
    }

    @Test func aTokenColourIsOneValueInLightAndAnotherInDark() {
        for name in ["ink", "you", "ask", "ask-wash", "open", "paper"] {
            let page = Self.colors[name]!
            #expect(Self.resolved(PageTokens.color(name), dark: false) == Self.hex(page["light"]!), "\(name) light")
            #expect(Self.resolved(PageTokens.color(name), dark: true) == Self.hex(page["dark"]!), "\(name) dark")
        }
    }

    @Test func theTextRolesAreThePagesColours() {
        let roles: [(ColorKey, String)] = [(.label, "ink"), (.secondary, "muted"), (.accent, "you"), (.ask, "ask"), (.ok, "ok"), (.mate, "mate"), (.open, "open"), (.faint, "faint"), (.dim, "dim"), (.line, "line")]
        for (key, name) in roles { #expect(Styles.color(key) == PageTokens.color(name), "\(key) is --\(name)") }
        #expect(Styles.tagBackground(.needs) == PageTokens.color("ask-wash"), "Needs you is the yellow wash")
        #expect(Styles.tagBackground(.typed) == PageTokens.color("you-wash") && Styles.tagBackground(.doc) == PageTokens.color("you-wash"))
        for kind in [TagKind.answered, .neutral, .picture] { #expect(Styles.tagBackground(kind) == PageTokens.color("code"), "the page's grey chip: \(kind)") }
        #expect(Styles.askBoxFill == PageTokens.color("ask-wash") && Styles.boxFill == PageTokens.color("code") && Styles.codeBack == PageTokens.color("code"))
        // Red is for failures only: nothing but `open` is red, and yellow is the asks' alone.
        #expect(Styles.color(.open) != Styles.color(.ask))
        #expect(SheetColors.ask == PageTokens.swiftUI("ask") && SheetColors.okWash == PageTokens.swiftUI("ok-wash") && SheetColors.open == PageTokens.swiftUI("open"))
    }
    #endif

    // MARK: Type and widths

    @Test func theTypeSizesAndLineHeightsAreThePages() {
        #expect(Set(PageTokens.Size.all.map(\.name)) == Set(Self.type.keys), "the same parts of the page")
        for (name, size, line) in PageTokens.Size.all {
            guard let page = Self.type[name] else { continue }
            #expect(Double(size) == page["size"], "\(name) is \(size), the page's \(page["size"] ?? -1)")
            // The line heights the native reader draws are the page's, the table's too (slice Q8); a permission card is one paragraph with one line
            // height for all of it (slice Q11).
            if !name.hasPrefix("ask-") { #expect(line == page["line"].map(Float.init), "\(name) line height") }
        }
        #expect(PageTokens.Size.body == 16 && TurnTextMaker.body.size == 16 && TableModel.fontSize == 14)
    }

    @Test func theWidthsAreThePages() {
        #expect(Double(PageTokens.Width.column) == Self.widths["col"] && Double(PageTokens.Width.measure) == Self.widths["measure"])
        #expect(Double(PageTokens.Width.gutter) == Self.widths["gutter"] && Double(PageTokens.Width.text) == Self.widths["text"])
        #expect(TurnTextMaker.measure == 560)
    }

    @Test func theColumnIsCentredAndNeverCloserToTheEdgeThanTheGutter() {
        // The text container is the cards' column: 680 pt at most (the page's 704 less its two side paddings).
        #expect(ReaderColumn.sideInset(width: 300, gutter: 12) == 12 && ReaderColumn.sideInset(width: 480, gutter: 12) == 12)
        #expect(ReaderColumn.sideInset(width: 704, gutter: 12) == 12 && ReaderColumn.sideInset(width: 710, gutter: 12) == 15)
        #expect(ReaderColumn.sideInset(width: 1000, gutter: 12) == 160)
        #expect(ReaderColumn.sideInset(width: 2000, gutter: 12) == 660)
        #expect(ReaderColumn.sideInset(width: 390) == 12 && ReaderColumn.sideInset(width: 932) == 126)
        // Centred: the same room on both sides leaves the column's width.
        let w: CGFloat = 1001, inset = ReaderColumn.sideInset(width: w, gutter: 12)
        #expect(w - 2 * inset - PageTokens.Width.text <= 1 && w - 2 * inset >= PageTokens.Width.text)
        #expect(PageTokens.linePadding == 12, "the card's padding: the page's .reply padding of 12")
    }

    // MARK: The date

    @Test func theDateIsThePagesFmtWhen() {
        let instant = Self.date["instant"] as? Double ?? 0
        #expect(Self.date["zone"] as? String == "UTC")
        #expect(TurnTextMaker.when(instant, timeZone: TimeZone(identifier: "UTC")!) == Self.date["example"] as? String)
        // Another zone, a single-digit day and a time past noon: the order and the 24-hour clock hold.
        #expect(TurnTextMaker.when(1_796_000_000 + 9 * 86_400 + 13 * 3_600 + 7 * 60, timeZone: TimeZone(identifier: "UTC")!) == "Wed, Dec 9 14:00")
        #expect(TurnTextMaker.when(nil) == "" && TurnTextMaker.when(0) == "")
    }
}

/// What the built text draws with: the tokens through `TurnTextMaker`, down to the attributes the text view gets.
@Suite("Native reader: the text is drawn with the page's tokens") struct PageTokenTextTests {
    func runs(_ t: TurnText) -> [(text: String, link: String?, style: StyleKey)] {
        let ns = t.text as NSString
        var at = 0
        return t.runs.map { r in
            defer { at += Int(r.length) }
            return (ns.substring(with: NSRange(location: at, length: Int(r.length))), r.link >= 0 ? t.links[Int(r.link)] : nil, t.styles[Int(r.style)])
        }
    }
    func turn(_ reply: String, input: String = "hi", _ f: (inout [String: Any]) -> Void = { _ in }) -> Turn {
        var o: [String: Any] = ["uid": "u1", "label": "You", "input": input, "reply": reply, "at": 1_796_000_000.0, "reply_at": 1_796_000_060.0]
        f(&o)
        return try! LiveConversation.decode(try! JSONSerialization.data(withJSONObject: ["id": "x", "exchanges": [o]])).turns[0]
    }
    func first(_ t: TurnText, _ text: String) -> (text: String, link: String?, style: StyleKey)? { runs(t).first { $0.text.contains(text) } }

    @Test func theNameOnTheHeaderIsColouredBySourceAsThePageDoes() {
        func colour(_ source: String?) -> ColorKey? {
            let t = TurnTextMaker.make(turn("r") { if let source { $0["source"] = source }; $0["label"] = "Someone" })
            return first(t, "Someone")?.style.color
        }
        // Your name on the page is always "You" (or "You ran /cmd"), whatever the label says.
        let you = TurnTextMaker.make(turn("r") { $0["source"] = "captain"; $0["label"] = "Someone" })
        #expect(first(you, "You")?.style.color == .accent && first(you, "Someone") == nil, "you are blue")
        #expect(colour("firstmate") == .mate, "Firstmate is purple")
        #expect(colour("peer") == .label && colour("wake") == .secondary, "anyone else is the ink; a wake-up has no name of its own, its line is muted words")
        #expect(colour(nil) == .accent, "an older object that kept no source is drawn as your message")
        #expect(first(you, "You")?.style.font.bold == true)
    }

    @Test func theTagsAreThePagesChipsAndNeedsYouIsTheOnlyYellowOne() {
        func tag(_ f: @escaping (inout [String: Any]) -> Void) -> (color: ColorKey, kind: TagKind)? {
            let t = TurnTextMaker.make(turn("r", f))
            return runs(t).first { $0.style.tag != .none }.map { ($0.style.color, $0.style.tag) }
        }
        let needs = tag { $0["verdict"] = "needs-you"; $0["ask_state"] = "open" }
        #expect(needs?.kind == .needs && needs?.color == .ask)
        let answered = tag { $0["verdict"] = "needs-you"; $0["ask_state"] = "settled" }
        #expect(answered?.kind == .answered && answered?.color == .secondary, "the page's Answered chip is grey: --muted on --code")
        let asked = tag { $0["verdict"] = "needs-you"; $0["ask_state"] = "quiet" }
        #expect(asked?.kind == .neutral && asked?.color == .secondary)
        #expect(TurnTags.color(.typed) == .accent && TurnTags.color(.picture) == .secondary)
        for k in [ColorKey.label, .secondary, .accent, .mate, .ok, .open, .faint, .dim, .line]  { #expect(TurnTags.color(.needs) != k, "yellow is the asks' alone") }
    }

    @Test func aFailedStepIsTheOnlyThingDrawnInRed() {
        let steps: [[String: Any]] = [["k": "ran", "s": "make test", "f": true], ["k": "ran", "s": "ls"]]
        let t = TurnTextMaker.make(turn("r") { $0["steps"] = steps; $0["tools"] = 2 }, open: ["run:0"])
        let red = runs(t).filter { $0.style.color == .open }
        #expect(red.map(\.text).contains { $0.contains("failed") }, "the failed word is red")
        #expect(runs(TurnTextMaker.make(turn("a\n\n- b\n\n> c") { $0["verdict"] = "needs-you" })).allSatisfy { $0.style.color != .open }, "nothing else is")
    }

    @Test func theTypeIsThePagesScale() {
        let t = TurnTextMaker.make(turn("Plain words, `a code span`, and a [link](https://example.com).\n\n## A heading\n\n```sh\nlscmd\n```\n\n- an item") { $0["verdict"] = "no-action" }, open: [])
        func size(_ text: String) -> Float? { first(t, text)?.style.font.size }
        #expect(size("Plain words") == 16, "body")
        #expect(size("a code span") == 13 && first(t, "a code span")?.style.font.mono == true, "a code span is 13 whatever is around it")
        #expect(size("A heading") == 15 && first(t, "A heading")?.style.font.bold == true, "every heading of a reply is the page's h4")
        #expect(size("lscmd") == 12 && first(t, "lscmd")?.style.font.mono == true, "a code block")
        #expect(size("an item") == 16)
        #expect(size("hi") == 16, "your message")
        #expect(runs(t).first { $0.text.contains("You") }?.style.font.size == 12, "the header's name")
    }

    @Test func aToolStepIsThePagesStepRow() {
        let steps: [[String: Any]] = [["k": "ran", "s": "make check"]]
        let t = TurnTextMaker.make(turn("r") { $0["steps"] = steps; $0["tools"] = 1 }, open: ["run:0"])
        let summary = first(t, "make check")
        #expect(summary?.style.font.size == 13 && summary?.style.font.mono == false && summary?.style.color == .label, "the summary is the page's .step: 13 in the ink")
        #expect(runs(t).contains { $0.link != nil && $0.style.font.size == 11 && $0.style.font.bold && $0.style.color == .secondary }, "the kind is the page's .step .k: 11, bold, muted")
    }

    @Test func theAgentsMessagesAreThePagesAgentMessageAndTheAsksBoxItsAsks() {
        let t = TurnTextMaker.make(turn("r") { $0["narration"] = ["Reading the log first."]; $0["steps"] = [["k": "ran", "s": "ls"]]; $0["tools"] = 1 })
        let note = first(t, "Reading the log")
        #expect(note?.style.font.size == 15 && note?.style.color == .label, "15 in the ink, not secondary")
        let spacing = note.map { ($0.style.para.line, Styles.attributes($0.style)) }
        #expect(spacing?.0 == 1.45, "the page's .agent-msg line height")
        if let attrs = spacing?.1, let ps = attrs[.paragraphStyle] as? NSParagraphStyle, let font = attrs[.font] as? PFont {
            #expect(abs(Styles.naturalLineHeight(font) + ps.lineSpacing - 15 * 1.45) <= 1)
        }
        let words = (1...120).map { "w\($0)" }.joined(separator: " ")
        let asking = TurnTextMaker.make(turn(words) { $0["verdict"] = "needs-you"; $0["ask_state"] = "open"; $0["sheet_cards"] = [["key": "E1", "q": "Which one?", "rec": "this"]]; $0["typed"] = ["id": "r1"] })
        let box = runs(asking).filter { $0.style.boxTint }
        #expect(!box.isEmpty && box.allSatisfy { $0.style.font.size == 15 || $0.style.font.size == 12 || $0.style.font.size == 13 }, "the box's words are the page's 15 (its code spans 13)")
    }

    @Test func proseStopsAtTheMeasureAndTablesAndCodeKeepTheWholeLine() {
        let t = TurnTextMaker.make(turn("A paragraph.\n\n- an item\n\n> a quote\n\n## A heading\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n```\ncode\n```"))
        for word in ["A paragraph", "an item", "a quote", "A heading"] { #expect(first(t, word)?.style.para.measure == 560, "\(word) stops at 560") }
        #expect(first(t, "code")?.style.para.measure == 0 && first(t, "code")?.style.box == true, "a code box keeps the whole line")
        #expect(t.runs.first { $0.table >= 0 }.map { t.styles[Int($0.style)].para.measure } == 0, "a table keeps the whole line")
        #expect(first(t, "hi")?.style.para.measure == 0, "your message is not capped, as the page's .input is not")
    }

    @Test func theParagraphStyleHasThePagesLineHeightAndTheCapAsATailIndent() {
        let body = Styles.attributes(StyleKey(font: TurnTextMaker.body, para: TurnTextMaker.p(measure: 560)))
        let ps = body[.paragraphStyle] as! NSParagraphStyle
        let font = body[.font] as! PFont
        #expect(abs(Styles.naturalLineHeight(font) + ps.lineSpacing - 24) <= 1, "16 over 1.5 is 24")
        #expect(ps.tailIndent == 560, "a positive tail indent, measured from where the text region starts, so a narrower container is not narrowed and the line is 560 wide")
        // The cap counts from the left edge of the card (1 pt in a reply card), not from a quote's or a list item's own indent: the page caps the block's box.
        let quote = Styles.attributes(StyleKey(font: TurnTextMaker.body, para: ParaKey(indent: 15, head: 15, measure: 560, capFrom: 1)))[.paragraphStyle] as! NSParagraphStyle
        #expect(abs(quote.tailIndent - 561) < 0.001, "\(quote.tailIndent)")
        let plain = Styles.attributes(StyleKey(font: TurnTextMaker.body, para: TurnTextMaker.p()))[.paragraphStyle] as! NSParagraphStyle
        #expect(plain.tailIndent == 0)
        let code = Styles.attributes(StyleKey(font: FontKey(size: 12, mono: true), para: TurnTextMaker.p(tail: 12), box: true))
        let cps = code[.paragraphStyle] as! NSParagraphStyle
        #expect(abs(Styles.naturalLineHeight(code[.font] as! PFont) + cps.lineSpacing - 12 * 1.45) <= 1 && cps.tailIndent == -12, "a code box: 12 over 1.45 and its own tail")
    }

    #if os(macOS)
    @MainActor @Test func theTextViewCentresTheColumnAndFillsANarrowOne() {
        let c = ReaderController()
        c.container.frame = NSRect(x: 0, y: 0, width: 1000, height: 600)
        c.install([TurnTextMaker.make(turn("hello"))])
        guard let tv = c.hostedTextView else { Issue.record("no text view"); return }
        // The text view's own width: on a Mac without a trackpad the scroll bar takes room beside it.
        tv.setFrameSize(NSSize(width: 1000, height: tv.frame.height))
        #expect(tv.textContainerInset.width == 160, "1,000 pt: a centred column of 680 pt (the cards)")
        #expect(tv.drawsBackground && tv.backgroundColor == PageTokens.color("wash"))
        tv.setFrameSize(NSSize(width: 480, height: tv.frame.height))
        #expect(tv.textContainerInset.width == 12, "480 pt: the page's side padding")
        tv.setFrameSize(NSSize(width: 2000, height: tv.frame.height))
        #expect(tv.textContainerInset.width == 660)
        #expect(tv.textContainer.map { abs($0.size.width - 680) < 1 && $0.lineFragmentPadding == PageTokens.linePadding } == true, "the container is the column of cards, with the card's padding")
    }
    #endif
}
