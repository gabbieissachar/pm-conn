// The web page's label and control manifest against the native reader (parity slice Q0, the planning notes).
//
// `ParityManifestData` is what the page builds (`tools/parity-manifest.js`). `ParityWords` is what the native reader words the same way. `parity-exceptions.md` lists the
// rest. These tests fail for a page control that is in neither list, for a native word that differs from the page's, and for a native word that is no longer in its source
// file. The checks are plain functions of made-up input as well as of the real lists, so each failing direction is tested without editing the real registry.
import Foundation
import Testing
@testable import ConnReader

/// One control of the web page, as `tools/parity-manifest.js` reads it.
struct PageControl: Decodable, Equatable {
    let id: String
    let kind: String
    let text: String
    let title: String
    let aria: String
    let key: String
    let from: String
    let order: Int

    init(id: String, kind: String = "button", text: String = "", title: String = "", aria: String = "", key: String = "", from: String = "dock", order: Int = 1) {
        self.id = id; self.kind = kind; self.text = text; self.title = title; self.aria = aria; self.key = key; self.from = from; self.order = order
    }

    /// What a person calls it in a message: its words, else its tooltip, else its accessibility label (the first form of each).
    var label: String { [text, title, aria].first { !$0.isEmpty }.map { $0.components(separatedBy: " | ")[0] } ?? id }
}

private struct PageManifest: Decodable { let controls: [PageControl] }

/// One line of `parity-exceptions.md`.
struct ParityException: Equatable {
    let id: String
    let status: String
    let row: String
    var isPending: Bool { status.hasPrefix("pending ") }
    /// The word after "pending": `Q10`, `D2`, `unowned`.
    var slice: String { status.split(separator: " ").dropFirst().joined(separator: " ") }
}

/// The repository files the parity tests read, found from this file's own path (the tests run in the repository they were compiled in).
enum ParityFiles {
    static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    static let exceptionsPath = "docs/parity-exceptions.md"

    static func read(_ path: String) -> String? { try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }

    /// The lines inside the file's ```text fence.
    static func exceptions(in text: String) -> [ParityException] {
        guard let open = text.range(of: "```text\n"), let close = text.range(of: "\n```", range: open.upperBound..<text.endIndex) else { return [] }
        return text[open.upperBound..<close.lowerBound].split(separator: "\n").map { line in
            let f = line.components(separatedBy: " | ")
            return ParityException(id: f[0], status: f.count > 1 ? f[1] : "", row: f.count > 2 ? f[2] : "")
        }
    }
}

/// The checks, as functions of lists, so a test can feed them made-up ones.
enum ParityCheck {
    /// The mark the page's manifest writes for a number or name the page puts into its words at run time.
    static let pageHole = "{\u{2026}}"
    /// The mark `stringLiterals` leaves for an interpolation.
    static let hole = "\u{FFFC}"

    static func alternatives(_ s: String) -> Set<String> { Set(s.components(separatedBy: " | ").filter { !$0.isEmpty }) }

    struct Field: Equatable { let name: String; let native: String; let page: String }

    /// The fields of one control that must be the same: text, tooltip and key; the accessibility label only for a control that has neither text nor tooltip.
    static func compared(page c: PageControl, native w: ParityWord) -> [Field] {
        var out = [Field(name: "text", native: w.text, page: c.text), Field(name: "title", native: w.title, page: c.title), Field(name: "key", native: w.key, page: c.key)]
        if c.text.isEmpty && c.title.isEmpty { out.append(Field(name: "aria", native: w.aria, page: c.aria)) }
        return out
    }

    /// Words that differ from the page's, entries for a control the page lost, repeated ids, and page controls that are in neither the registry nor the exceptions.
    static func problems(controls: [PageControl], words: [ParityWord], exceptions: Set<String>) -> [String] {
        var out: [String] = []
        let page = Dictionary(controls.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let registered = Set(words.map(\.id))
        let repeated = Dictionary(grouping: words, by: \.id).filter { $0.value.count > 1 }.keys.sorted()
        if !repeated.isEmpty { out.append("ParityWords has more than one entry for: \(repeated.joined(separator: ", "))") }
        for c in controls where !registered.contains(c.id) && !exceptions.contains(c.id) {
            out.append("page control \"\(c.label)\" (\(c.from)) has no native counterpart and no line in parity-exceptions.md")
        }
        for w in words {
            guard let c = page[w.id] else {
                out.append("\(w.id): ParityWords has an entry for a control the page no longer has; use its new id from ParityManifestData")
                continue
            }
            for f in compared(page: c, native: w) where alternatives(f.native) != alternatives(f.page) {
                out.append("\(w.id): the native \(f.name) reads \"\(f.native)\", the page's reads \"\(f.page)\"")
            }
        }
        return out
    }

    /// Entries of one page function that have an order must be in the page's order. The page's own numbers also count controls the native reader lacks, so only the
    /// sequence is compared.
    static func orderProblems(controls: [PageControl], words: [ParityWord]) -> [String] {
        let page = Dictionary(controls.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var out: [String] = []
        let ranked = words.filter { $0.order != nil && page[$0.id] != nil }
        for (from, group) in Dictionary(grouping: ranked, by: { page[$0.id]?.from ?? "" }).sorted(by: { $0.key < $1.key }) {
            let ranks = group.compactMap(\.order)
            if Set(ranks).count != ranks.count { out.append("\(from): two entries of ParityWords have the same order"); continue }
            let native = group.sorted { ($0.order ?? 0) < ($1.order ?? 0) }.map(\.id)
            let theirs = group.sorted { (page[$0.id]?.order ?? 0) < (page[$1.id]?.order ?? 0) }.map(\.id)
            if native != theirs { out.append("\(from): the native reader draws \(native.joined(separator: ", ")) in this order; the page's order is \(theirs.joined(separator: ", "))") }
        }
        return out
    }

    // MARK: The source check

    /// What a native source file holds: its string literals (an interpolation is `hole`) and its code with the comments left out.
    struct Source {
        let literals: [String]
        let code: String
        init(text: String) {
            let stripped = ParityCheck.withoutComments(text)
            code = stripped
            literals = ParityCheck.stringLiterals(inCode: stripped)
        }
        init(literals: [String], code: String = "") { self.literals = literals; self.code = code }
    }

    /// The Swift spelling of the keys the page names with words.
    static let keyTokens: [String: [String]] = ["Escape": [".escape", ".cancelAction", "onExitCommand"], "Enter": [".enter", ".return"], "ArrowLeft": [".leftArrow"], "ArrowRight": [".rightArrow"]]

    /// Each registered word with a `source` must still be a string literal in one of its files (or, for a key, the key's Swift name must be in the code).
    static func sourceProblems(words: [ParityWord], source: (String) -> Source?) -> [String] {
        var out: [String] = []
        for w in words where !w.source.isEmpty {
            var literals: [String] = [], code = "", readable = true
            for file in w.source {
                guard let s = source(file) else { out.append("\(w.id): Sources/ConnReader/\(file) cannot be read"); readable = false; continue }
                literals += s.literals
                code += s.code + "\n"
            }
            guard readable else { continue }
            var fields = [("text", w.text), ("title", w.title), ("key", w.key)]
            // An icon with no words and no tooltip is compared by its accessibility label alone, so that label is looked for too.
            if w.text.isEmpty && w.title.isEmpty { fields.append(("aria", w.aria)) }
            for (field, value) in fields {
                for alt in alternatives(value).sorted() where !found(alt, field: field, literals: literals, code: code) {
                    out.append("\(w.id): the \(field) \"\(alt)\" is not in \(w.source.joined(separator: " or ")) any more; the native control was reworded or moved")
                }
            }
        }
        return out
    }

    /// Whether the page's words are in the native source files of their entry. What it proves is that a literal of the right shape is still there, not that it is
    /// still on the right control: the files of one entry are pooled (`dock.add` holds Add, Now and Keep from two files), a word that native code puts into a hole
    /// (the noun of "Show full reply", "the last" of the copy note) is not compared, and a one-letter key is found if the letter is a literal in the file.
    /// A key by its Swift name. Else, in this order: a literal equal to the words (white space at the ends aside); equal once a key hint the code adds at run time,
    /// ` (k)`, is taken off; for a key, a literal that holds it; a literal with interpolation that the words fit and that has most of its own words (`matches`); and for
    /// `{…} word{…}`, which a plural helper builds, a literal that is exactly the word.
    static func found(_ alt: String, field: String = "text", literals: [String], code: String) -> Bool {
        // A whole name: `.escape` is not found in a method that is only called `.escapeCloses`.
        if let tokens = keyTokens[alt] { return tokens.contains { code.range(of: NSRegularExpression.escapedPattern(for: $0) + "(?![A-Za-z])", options: .regularExpression) != nil } }
        let whole = literals.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        if whole.contains(alt) { return true }
        if let hint = alt.range(of: " \\([^()]{1,5}\\)$", options: .regularExpression), whole.contains(String(alt[..<hint.lowerBound])) { return true }
        if field == "key" && alt.count >= 5 && literals.contains(where: { $0.contains(alt) }) { return true }
        let needle = alt.replacingOccurrences(of: pageHole, with: "0")
        if literals.contains(where: { matches($0, needle) }) { return true }
        if alt.hasPrefix(pageHole + " "), alt.hasSuffix(pageHole) {
            let core = String(alt.dropFirst(pageHole.count + 1).dropLast(pageHole.count)).trimmingCharacters(in: .whitespaces)
            return !core.isEmpty && !core.contains(pageHole) && whole.contains(core)
        }
        return false
    }

    static func letters(_ s: String) -> Int { s.filter { $0.isLetter || $0.isNumber }.count }

    /// A literal with interpolations fits a text when the text is the literal with something in each hole, and the literal's own words are at least half of the text's
    /// letters and digits: `"\(a) (\(b))"` fits nothing, and `"Send \(n)"` is not a stand-in for a whole sentence that starts with Send.
    static func matches(_ literal: String, _ needle: String) -> Bool {
        let parts = literal.components(separatedBy: hole)
        guard parts.count > 1 else { return literal == needle }
        let own = letters(parts.joined())
        guard own >= 3, own * 2 >= letters(needle) else { return false }
        let pattern = "^" + parts.map { NSRegularExpression.escapedPattern(for: $0) }.joined(separator: "[\\s\\S]*?") + "$"
        return needle.range(of: pattern, options: .regularExpression) != nil
    }

    // MARK: Reading Swift source (single-line string literals only)

    /// The source with each line's `//` comment cut off (a `//` inside a string stays).
    static func withoutComments(_ source: String) -> String {
        source.components(separatedBy: "\n").map { line -> String in
            let chars = Array(line)
            var inString = false, i = 0
            while i < chars.count {
                if chars[i] == "\\" && inString { i += 2; continue }
                if chars[i] == "\"" { inString.toggle() }
                if !inString && chars[i] == "/" && i + 1 < chars.count && chars[i + 1] == "/" { return String(chars[..<i]) }
                i += 1
            }
            return line
        }.joined(separator: "\n")
    }

    /// Every string literal of the code, with a `hole` for each interpolation; a literal inside an interpolation is one of its own.
    static func stringLiterals(inCode code: String) -> [String] {
        var out: [String] = []
        _ = scanCode(Array(code), 0, &out, inner: false)
        return out
    }

    private static func scanCode(_ s: [Character], _ start: Int, _ out: inout [String], inner: Bool) -> Int {
        var j = start, depth = 1
        while j < s.count {
            let c = s[j]
            if c == "\"" { j = readLiteral(s, j, &out); continue }
            if inner {
                if c == "(" { depth += 1 } else if c == ")" { depth -= 1; if depth == 0 { return j + 1 } }
            }
            j += 1
        }
        return j
    }

    private static func readLiteral(_ s: [Character], _ start: Int, _ out: inout [String]) -> Int {
        var j = start + 1, buf = ""
        while j < s.count, s[j] != "\"", s[j] != "\n" {
            if s[j] == "\\", j + 1 < s.count, s[j + 1] == "(" {
                j = scanCode(s, j + 2, &out, inner: true)
                buf += hole
            } else if s[j] == "\\", j + 1 < s.count {
                buf.append(s[j]); buf.append(s[j + 1]); j += 2
            } else {
                buf.append(s[j]); j += 1
            }
        }
        out.append(decode(buf))
        return j + 1
    }

    /// `\u{...}`, `\n`, `\t`, `\"`, `\\` and `\'` as the characters they stand for.
    static func decode(_ s: String) -> String {
        let chars = Array(s)
        var out = "", i = 0
        while i < chars.count {
            if chars[i] == "\\", i + 1 < chars.count {
                let n = chars[i + 1]
                if n == "u", i + 2 < chars.count, chars[i + 2] == "{", let close = chars[(i + 3)...].firstIndex(of: "}"),
                   let value = UInt32(String(chars[(i + 3)..<close]), radix: 16), let scalar = Unicode.Scalar(value) {
                    out.unicodeScalars.append(scalar)
                    i = close + 1
                    continue
                }
                switch n {
                case "n": out += "\n"
                case "t": out += "\t"
                default: out.append(n)
                }
                i += 2
                continue
            }
            out.append(chars[i])
            i += 1
        }
        return out
    }
}

@Suite("Parity: the page's controls against the native reader") struct ParityManifestTests {
    static let controls: [PageControl] = (try? JSONDecoder().decode(PageManifest.self, from: Data(ParityManifestData.json.utf8)).controls) ?? []
    static let exceptionLines: [ParityException] = ParityFiles.read(ParityFiles.exceptionsPath).map(ParityFiles.exceptions(in:)) ?? []
    static let exceptionIDs = Set(exceptionLines.map(\.id))

    /// The native source files the registry names, read once.
    static let sources: [String: ParityCheck.Source] = {
        var out: [String: ParityCheck.Source] = [:]
        for file in Set(ParityWords.all.flatMap(\.source)) {
            guard let text = try? String(contentsOf: ParityFiles.root.appendingPathComponent("Sources/ConnReader/" + file), encoding: .utf8) else { continue }
            out[file] = ParityCheck.Source(text: text)
        }
        return out
    }()

    // MARK: The real lists

    @Test func theManifestAndTheExceptionsAreRead() {
        #expect(Self.controls.count >= 380, "ParityManifestData holds \(Self.controls.count) controls: regenerate it with node tools/parity-manifest.js \"$(git rev-parse --show-toplevel)\" --swift")
        // No count floor: slices retire their lines, and the gate wants none left.
        #expect(!Self.exceptionLines.isEmpty, "\(ParityFiles.exceptionsPath) has no lines inside its ```text fence")
        #expect(Self.exceptionLines.allSatisfy { !$0.status.isEmpty }, "a line of \(ParityFiles.exceptionsPath) has no status")
        #expect(Set(Self.exceptionLines.map(\.id)).count == Self.exceptionLines.count, "\(ParityFiles.exceptionsPath) has two lines for one control")
        #expect(!ParityWords.all.isEmpty)
    }

    @Test func everyPageControlIsInTheRegistryOrTheExceptionsAndTheRegistryAgreesWithThePage() {
        let problems = ParityCheck.problems(controls: Self.controls, words: ParityWords.all, exceptions: Self.exceptionIDs)
        #expect(problems.isEmpty, "\(problems.count) problems:\n\(problems.joined(separator: "\n"))")
    }

    @Test func theRegistryKeepsThePagesOrder() {
        let problems = ParityCheck.orderProblems(controls: Self.controls, words: ParityWords.all)
        #expect(problems.isEmpty, "\(problems.joined(separator: "\n"))")
    }

    @Test func theRegistrysWordsAreStillInTheirSourceFiles() {
        let problems = ParityCheck.sourceProblems(words: ParityWords.all) { Self.sources[$0] }
        #expect(problems.isEmpty, "\(problems.count) problems:\n\(problems.joined(separator: "\n"))")
    }

    @Test func aControlIsInTheRegistryOrTheExceptionsNotBoth() {
        let both = Set(ParityWords.all.map(\.id)).intersection(Self.exceptionIDs).sorted()
        #expect(both.isEmpty, "in ParityWords and in parity-exceptions.md: \(both.joined(separator: ", ")); a control the native reader words as the page does has no exception line")
    }

    // MARK: The failing directions, with made-up lists

    private func page(_ list: PageControl...) -> [PageControl] { list }

    @Test func aPageControlInNeitherListFailsWithTheChecklistsMessage() {
        let controls = page(PageControl(id: "dock.send", text: "Send", from: "dock"), PageControl(id: "dock.retry", text: "Retry | Try again", from: "dock", order: 2))
        let words = [ParityWord("dock.send", text: "Send")]
        #expect(ParityCheck.problems(controls: controls, words: words, exceptions: []) == ["page control \"Retry\" (dock) has no native counterpart and no line in parity-exceptions.md"])
        #expect(ParityCheck.problems(controls: controls, words: words, exceptions: ["dock.retry"]).isEmpty, "an exception line is enough")
        // Taking the registry line away makes the control fail, which is how a removed word shows.
        #expect(ParityCheck.problems(controls: controls, words: [], exceptions: ["dock.retry"]) == ["page control \"Send\" (dock) has no native counterpart and no line in parity-exceptions.md"])
    }

    @Test func aControlWithOnlyATooltipIsNamedByItsTooltip() {
        let c = PageControl(id: "header.search", title: "Search the conversation", aria: "Search")
        #expect(c.label == "Search the conversation")
        #expect(PageControl(id: "header.session", aria: "Session").label == "Session")
    }

    @Test func aWordThatDiffersFromThePagesFails() {
        let controls = page(PageControl(id: "dock.send", text: "Send", title: "Send it now (Enter)", key: "Enter"))
        #expect(ParityCheck.problems(controls: controls, words: [ParityWord("dock.send", text: "Send", title: "Send it now (Enter)", key: "Enter")], exceptions: []).isEmpty)
        #expect(ParityCheck.problems(controls: controls, words: [ParityWord("dock.send", text: "Send", title: "Send now (Enter)", key: "Enter")], exceptions: [])
                == ["dock.send: the native title reads \"Send now (Enter)\", the page's reads \"Send it now (Enter)\""])
        #expect(ParityCheck.problems(controls: controls, words: [ParityWord("dock.send", text: "Post", title: "Send it now (Enter)", key: "Return")], exceptions: []).count == 2)
        // A tooltip the native control lacks is a difference too.
        #expect(ParityCheck.problems(controls: controls, words: [ParityWord("dock.send", text: "Send", key: "Enter")], exceptions: []).count == 1)
    }

    @Test func theFormsOfAWordMayComeInAnyOrder() {
        let controls = page(PageControl(id: "dock.add", text: "Add | Now | Keep"))
        #expect(ParityCheck.problems(controls: controls, words: [ParityWord("dock.add", text: "Keep | Add | Now")], exceptions: []).isEmpty)
        #expect(ParityCheck.problems(controls: controls, words: [ParityWord("dock.add", text: "Add | Now")], exceptions: []).count == 1, "a form the native control lacks is a difference")
    }

    @Test func theAccessibilityLabelCountsOnlyForAControlWithNoTextAndNoTooltip() {
        let icon = page(PageControl(id: "header.star", aria: "Star this session"))
        #expect(ParityCheck.problems(controls: icon, words: [ParityWord("header.star", aria: "Star this conversation")], exceptions: []).count == 1)
        #expect(ParityCheck.problems(controls: icon, words: [ParityWord("header.star", aria: "Star this session")], exceptions: []).isEmpty)
        let labelled = page(PageControl(id: "dock.add", text: "Add", aria: "Add to the batch"))
        #expect(ParityCheck.problems(controls: labelled, words: [ParityWord("dock.add", text: "Add")], exceptions: []).isEmpty)
    }

    @Test func anEntryForAControlThePageLostAndTwoEntriesForOneIdFail() {
        let controls = page(PageControl(id: "dock.send", text: "Send"))
        let lost = ParityCheck.problems(controls: controls, words: [ParityWord("dock.send", text: "Send"), ParityWord("dock.gone", text: "Gone")], exceptions: [])
        #expect(lost == ["dock.gone: ParityWords has an entry for a control the page no longer has; use its new id from ParityManifestData"])
        let twice = ParityCheck.problems(controls: controls, words: [ParityWord("dock.send", text: "Send"), ParityWord("dock.send", text: "Send")], exceptions: [])
        #expect(twice == ["ParityWords has more than one entry for: dock.send"])
    }

    @Test func entriesOfOnePageFunctionKeepThePagesSequence() {
        // The page's numbers have gaps: the controls the native reader lacks. Only the sequence matters.
        let controls = page(PageControl(id: "h.a", from: "h", order: 3), PageControl(id: "h.b", from: "h", order: 7), PageControl(id: "h.c", from: "h", order: 12), PageControl(id: "x.a", from: "x", order: 1))
        #expect(ParityCheck.orderProblems(controls: controls, words: [ParityWord("h.a", order: 1), ParityWord("h.b", order: 2), ParityWord("h.c", order: 3)]).isEmpty)
        #expect(ParityCheck.orderProblems(controls: controls, words: [ParityWord("h.a", order: 1), ParityWord("h.b", order: 3), ParityWord("h.c", order: 2)])
                == ["h: the native reader draws h.a, h.c, h.b in this order; the page's order is h.a, h.b, h.c"])
        #expect(ParityCheck.orderProblems(controls: controls, words: [ParityWord("h.a", order: 1), ParityWord("h.b", order: 1)]) == ["h: two entries of ParityWords have the same order"])
        #expect(ParityCheck.orderProblems(controls: controls, words: [ParityWord("h.c"), ParityWord("h.a", order: 1), ParityWord("x.a", order: 9)]).isEmpty, "no order, one entry: nothing to compare")
    }

    @Test func theGateSaysHowManyPendingLinesRemainForEachSlice() {
        let lines = [ParityException(id: "a", status: "pending Q4", row: "1"), ParityException(id: "b", status: "pending Q4", row: "2"),
                     ParityException(id: "c", status: "pending unowned", row: "-"), ParityException(id: "d", status: "pending D2", row: "22"),
                     ParityException(id: "e", status: "decided E15", row: "35")]
        #expect(ParityGate.summary(lines.filter(\.isPending)) == "4 pending lines remain in parity-exceptions.md: D2 1, Q4 2, unowned 1")
        #expect(ParityGate.summary(Array(lines.prefix(1))) == "1 pending line remains in parity-exceptions.md: Q4 1")
        #expect(lines.filter(\.isPending).count == 4, "a decided line is not pending")
    }

    // MARK: Reading the native source

    private let snippet = """
    Button("Show all \\(total) lines") { run() }   // "not this one"
    .help("Add to the batch (Cmd+Enter or Ctrl+Enter)")
    Text(plural(n, "more step") + " \\u{00B7} failed")
    let url = "https://example.test/a"
    let x = "a \\(flag ? "inner" : "other") z"
    """

    @Test func stringLiteralsAreReadWithInterpolationEscapesAndComments() {
        let code = ParityCheck.withoutComments(snippet)
        #expect(!code.contains("not this one"))
        #expect(code.contains("https://example.test/a"), "a // inside a string is not a comment")
        let h = ParityCheck.hole
        #expect(Set(ParityCheck.stringLiterals(inCode: code)) == ["Show all \(h) lines", "Add to the batch (Cmd+Enter or Ctrl+Enter)", "more step", " \u{B7} failed",
                                                                  "https://example.test/a", "inner", "other", "a \(h) z"])
        #expect(ParityCheck.decode("\\u{2193} \\\"q\\\" \\\\") == "\u{2193} \"q\" \\")
    }

    @Test func aPageWordFitsALiteralWithInterpolationButNotAReworded() {
        let h = ParityCheck.hole
        let source = ParityCheck.Source(literals: ["Show full \(h) (\(h) words)", "more step", "\(h) (\(h))", "Stopped before it finished.\n", "Previous message from you"])
        func found(_ alt: String) -> Bool { ParityCheck.found(alt, literals: source.literals, code: source.code) }
        #expect(found("Show full reply ({\u{2026}} words)"))
        #expect(found("{\u{2026}} more step{\u{2026}}"), "a word put together by a plural helper is read as the word between the holes")
        #expect(found("Stopped before it finished."))
        #expect(found("Previous message from you (k)"), "the key hint the code adds at run time is taken off")
        #expect(!found("Show every reply ({\u{2026}} words)"))
        #expect(!found("Next message from you"))
        #expect(!ParityCheck.matches("\(h) (\(h))", "anything (here)"), "a literal with no words of its own fits nothing")
    }

    /// The rewordings the code review made up (each passed the first version of the check).
    @Test func aRewordedNativeWordIsNotHiddenByAnUnrelatedLiteral() {
        let h = ParityCheck.hole
        func found(_ alt: String, _ literals: [String], field: String = "text") -> Bool { ParityCheck.found(alt, field: field, literals: literals, code: "") }
        let tip = "Send this message now (Enter; Cmd+Enter or Ctrl+Enter)"
        #expect(found(tip, [tip]))
        #expect(!found(tip, ["Send \(h)", "Send"]), "a literal that is `Send` and a hole is not a stand-in for a sentence")
        #expect(!ParityCheck.matches("Send \(h)", tip))
        #expect(ParityCheck.matches("Show all \(h) lines", "Show all 0 lines"))
        #expect(found("Add", ["Add"]))
        #expect(!found("Add", ["Add to the batch and write the next comment"]), "a word is not found inside another literal")
        #expect(found("{\u{2026}} earlier message{\u{2026}}", ["earlier message", "Hide earlier messages"]))
        #expect(!found("{\u{2026}} earlier message{\u{2026}}", ["Hide earlier messages"]), "a plural form needs its own literal")
        #expect(found("k", ["k"], field: "key"))
        #expect(!found("k", ["j"], field: "key"))
        #expect(found("Cmd+Enter or Ctrl+Enter", ["Add (Cmd+Enter or Ctrl+Enter)"], field: "key"), "a long key is found inside the tooltip that names it")
        #expect(!found("Cmd+Enter or Ctrl+Enter", ["Add (Cmd+Enter)"], field: "key"))
    }

    @Test func theExceptionsFenceIsReadWithItsNotes() {
        let text = "# Title\n\n`id | pending Q1 | 1` is the form\n\n```text\na.b | pending Q4 | 5\nc.d | decided E15 | 35 | a note | with a bar\ne.f | pending unowned | -\n```\nafter\n"
        let lines = ParityFiles.exceptions(in: text)
        #expect(lines.map(\.id) == ["a.b", "c.d", "e.f"])
        #expect(lines.map(\.isPending) == [true, false, true])
        #expect(lines.map(\.slice) == ["Q4", "E15", "unowned"])
        #expect(ParityFiles.exceptions(in: "no fence here\na.b | pending Q4 | 5\n").isEmpty, "a file with no fence has no lines, and the checks say so")
    }

    @Test func aKeyIsFoundByItsSwiftName() {
        #expect(ParityCheck.found("Escape", literals: [], code: "Button(\"Close\") {}.keyboardShortcut(.cancelAction)"))
        #expect(ParityCheck.found("ArrowLeft", literals: [], code: ".keyboardShortcut(.leftArrow, modifiers: [])"))
        #expect(!ParityCheck.found("ArrowRight", literals: [], code: ".keyboardShortcut(.leftArrow, modifiers: [])"))
        #expect(ParityCheck.found("Escape", literals: [], code: "self.onExitCommand(perform: close)"))
        #expect(!ParityCheck.found("Escape", literals: [], code: ".escapeCloses { close() }"), "a method's longer name is not the key")
    }

    @Test func aWordMissingFromItsSourceFails() {
        let words = [ParityWord("a.b", text: "Show all \(ParityCheck.pageHole) lines", title: "Take it back (Esc)", in: ["View/X.swift"])]
        let present = ParityCheck.Source(literals: ["Show all \(ParityCheck.hole) lines", "Take it back (Esc)"])
        #expect(ParityCheck.sourceProblems(words: words) { $0 == "View/X.swift" ? present : nil }.isEmpty)
        let reworded = ParityCheck.Source(literals: ["Show every \(ParityCheck.hole) lines", "Take it back (Esc)"])
        #expect(ParityCheck.sourceProblems(words: words) { _ in reworded }
                == ["a.b: the text \"Show all {\u{2026}} lines\" is not in View/X.swift any more; the native control was reworded or moved"])
        #expect(ParityCheck.sourceProblems(words: words) { _ in nil } == ["a.b: Sources/ConnReader/View/X.swift cannot be read"])
        // An icon's only words are its accessibility label: that one is looked for too.
        let icon = [ParityWord("a.d", aria: "Take it back (Esc)", in: ["View/X.swift"])]
        #expect(ParityCheck.sourceProblems(words: icon) { _ in present }.isEmpty)
        #expect(ParityCheck.sourceProblems(words: [ParityWord("a.d", aria: "Photos to send", in: ["View/X.swift"])]) { _ in present }
                == ["a.d: the aria \"Photos to send\" is not in View/X.swift any more; the native control was reworded or moved"])
        // An entry with no source file is read from native code and is not checked here.
        #expect(ParityCheck.sourceProblems(words: [ParityWord("a.c", text: "Anything")]) { _ in nil }.isEmpty)
    }
}
