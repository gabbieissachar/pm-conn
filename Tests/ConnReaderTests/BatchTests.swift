import Testing
import Foundation
@testable import ConnReader

/// Every case of the page's `docbatch.test.js`, on the same invented files, replies and words.
@Suite("Message bar: the batch of comments") struct BatchTests {
    typealias D = DocBatch
    static let A = "/work/plans/launch.md", B = "/work/plans/risks.md"
    static let clip: (String, Int) -> String = { BarPointer.clip($0, $1) }

    func on(_ file: String, _ section: String, _ passage: String, _ typed: String) -> BatchPart {
        BatchPart(pointer: D.pointer(file: file, section: section, passage: passage, clip: Self.clip), typed: typed)
    }
    func reply(_ typed: String) -> BatchPart { BatchPart(pointer: "Re your reply at 10:04 (\"Three things.\"): ", typed: typed) }
    func plain(_ typed: String) -> BatchPart { BatchPart(pointer: "", typed: typed) }
    let A = BatchTests.A, B = BatchTests.B

    @Test func aPointerReadsAsItAlwaysDid() {
        #expect(D.pointer(file: A, section: "", passage: "", clip: Self.clip) == "Re the file /work/plans/launch.md: ")
        #expect(D.pointer(file: A, section: "Goals", passage: "", clip: Self.clip) == "Re the file /work/plans/launch.md, section \"Goals\": ")
        #expect(D.pointer(file: A, section: "", passage: "ship in May", clip: Self.clip) == "Re the file /work/plans/launch.md, the part \"ship in May\": ")
        #expect(D.pointer(file: A, section: "Goals", passage: "ship in May", clip: Self.clip) == "Re the file /work/plans/launch.md, section \"Goals\", the part \"ship in May\": ")
    }

    @Test func quotedWordsAreCleanedAndCut() {
        #expect(D.pointer(file: A, section: "Cost `$5`", passage: "a  b\nc", clip: Self.clip) == "Re the file /work/plans/launch.md, section \"Cost 5\", the part \"a b c\": ")
        let long = String(repeating: "word ", count: 40)
        let p = D.pointer(file: A, section: "", passage: long, clip: Self.clip)
        #expect(p.range(of: #"the part "(word ){19}word…": $"#, options: .regularExpression) != nil)
    }

    @Test func aPointerIsReadBackIntoItsFileAndWhatIsSaidAboutIt() {
        let a = D.parse(D.pointer(file: A, section: "Goals", passage: "ship in May", clip: Self.clip))
        #expect(a?.note == "" && a?.file == A && a?.detail == "section \"Goals\", the part \"ship in May\"")
        #expect(D.parse(D.pointer(file: A, section: "Goals", passage: "", clip: Self.clip))?.detail == "section \"Goals\"")
        #expect(D.parse(D.pointer(file: A, section: "", passage: "ship in May", clip: Self.clip))?.detail == "the part \"ship in May\"")
        let whole = D.parse(D.pointer(file: A, section: "", passage: "", clip: Self.clip))
        #expect(whole?.file == A && whole?.detail == "")
    }

    @Test func readingBackSurvivesQuotesCommasAndColons() {
        let odd = D.parse(D.pointer(file: "/work/my plans, v2: draft/launch.md", section: "Part \"A\", the part \"B\"", passage: "say \"no\": then, \"yes\"", clip: Self.clip))
        #expect(odd?.file == "/work/my plans, v2: draft/launch.md")
        #expect(odd?.detail == "section \"Part \"A\", the part \"B\"\", the part \"say \"no\": then, \"yes\"\"")
        #expect(D.parse(D.pointer(file: "/a/b: c.md", section: "", passage: "", clip: Self.clip))?.file == "/a/b: c.md")
    }

    @Test func aPathWithTheWordsOfAPointerInItsNameIsStillTheFile() {
        let tricky = "/notes/a, section \"x\".md"
        #expect(D.parse(D.pointer(file: tricky, section: "", passage: "", clip: Self.clip))?.file == tricky)
        let out = D.join([on(tricky, "", "", "one"), on(tricky, "", "", "two")])
        #expect(out.hasPrefix("Re the file /notes/a, section \"x\".md, 2 comments:\n"))
    }

    @Test func aPointerOfTheOlderPageIsReadTheSameWay() {
        #expect(D.parse("Re the file ~/data/x/plan.md, section \"Part 1 of notes 2\", the part \"paragraph of invented text in pa\": ")?.file == "~/data/x/plan.md")
        #expect(D.parse("Re the file ~/data/x/plan.md: ")?.detail == "")
    }

    @Test func aNoteForACommentWrittenBeforeAClearStaysWithIt() {
        let note = "[From session abcd1234, an earlier session in this pane; its log: /logs/abcd1234.jsonl] "
        let read = D.parse(note + D.pointer(file: A, section: "Goals", passage: "", clip: Self.clip))
        #expect(read?.note == note && read?.file == A && read?.detail == "section \"Goals\"")
    }

    @Test func whatIsNotACommentOnAFileIsNotReadAsOne() {
        for other in ["", "Re your reply at 10:04 (\"Three things.\"): ", "Re your step at 10:04 (Bash \"ls\"): ", "Re the file /a/b.md", "Re the file /a/b.md ", "[From session x] Re your reply: "] as [String?] + [nil] {
            #expect(D.parse(other) == nil, "\(other ?? "nil")")
        }
    }

    @Test func theFirstWordsOfACommentWithNoFileInFrontOfIt() {
        #expect(D.label("section \"Goals\"") == "Section \"Goals\"")
        #expect(D.label("section \"Goals\", the part \"ship in May\"") == "Section \"Goals\", the part \"ship in May\"")
        #expect(D.label("the part \"ship in May\"") == "The part \"ship in May\"")
        #expect(D.label("") == "The file as a whole")
    }

    @Test func noCommentAndOneCommentGoAsWritten() {
        #expect(D.join([]) == "")
        #expect(D.join([on(A, "Goals", "ship in May", "earlier please")]) == "Re the file /work/plans/launch.md, section \"Goals\", the part \"ship in May\": earlier please")
        #expect(D.join([reply("yes")]) == "Re your reply at 10:04 (\"Three things.\"): yes")
        #expect(D.join([plain("hello")]) == "hello")
    }

    @Test func severalCommentsOnOneFileNameItOnce() {
        let out = D.join([on(A, "Goals", "ship in May", "earlier please"), on(A, "Risks", "", "add the vendor delay"), on(A, "", "", "reads well")])
        #expect(out == [
            "Re the file /work/plans/launch.md, 3 comments:", "",
            "1. Section \"Goals\", the part \"ship in May\": earlier please", "",
            "2. Section \"Risks\": add the vendor delay", "",
            "3. The file as a whole: reads well",
        ].joined(separator: "\n"))
        #expect(out.components(separatedBy: "Re the file").count - 1 == 1)
    }

    @Test func twoCommentsOnOneFileAreTheSmallestBatchThatNamesItOnce() {
        #expect(D.join([on(A, "Goals", "", "one"), on(A, "Risks", "", "two")])
                == "Re the file /work/plans/launch.md, 2 comments:\n\n1. Section \"Goals\": one\n\n2. Section \"Risks\": two")
    }

    @Test func commentsOnTwoFilesKeepTheirPointers() {
        #expect(D.join([on(A, "Goals", "", "one"), on(B, "Risks", "", "two")])
                == "2 comments:\n\n1. Re the file /work/plans/launch.md, section \"Goals\": one\n\n2. Re the file /work/plans/risks.md, section \"Risks\": two")
    }

    @Test func aRunOnOneFileHasALineOfItsOwn() {
        let out = D.join([on(A, "Goals", "", "one"), on(A, "Risks", "", "two"), on(B, "Costs", "", "three")])
        #expect(out == [
            "3 comments:", "",
            "Re the file /work/plans/launch.md, comments 1 to 2:", "",
            "1. Section \"Goals\": one", "",
            "2. Section \"Risks\": two", "",
            "3. Re the file /work/plans/risks.md, section \"Costs\": three",
        ].joined(separator: "\n"))
    }

    @Test func eachFileInARowGetsItsOwnLineAndTheNumbersRunOn() {
        let out = D.join([on(A, "Goals", "", "one"), on(A, "Risks", "", "two"), on(B, "Costs", "", "three"), on(B, "", "", "four")])
        #expect(out == [
            "4 comments:", "",
            "Re the file /work/plans/launch.md, comments 1 to 2:", "",
            "1. Section \"Goals\": one", "",
            "2. Section \"Risks\": two", "",
            "Re the file /work/plans/risks.md, comments 3 to 4:", "",
            "3. Section \"Costs\": three", "",
            "4. The file as a whole: four",
        ].joined(separator: "\n"))
    }

    @Test func aReplyOrAPlainMessageBetweenCommentsEndsTheRun() {
        let out = D.join([on(A, "Goals", "", "one"), reply("two"), on(A, "Risks", "", "three"), on(A, "Costs", "", "four"), plain("five")])
        #expect(out == [
            "5 comments:", "",
            "1. Re the file /work/plans/launch.md, section \"Goals\": one", "",
            "2. Re your reply at 10:04 (\"Three things.\"): two", "",
            "Re the file /work/plans/launch.md, comments 3 to 4:", "",
            "3. Section \"Risks\": three", "",
            "4. Section \"Costs\": four", "",
            "5. five",
        ].joined(separator: "\n"))
    }

    @Test func aReplyThenCommentsOnAFile() {
        #expect(D.join([reply("first"), on(A, "Goals", "", "two"), on(A, "Risks", "", "three")])
                == "3 comments:\n\n1. Re your reply at 10:04 (\"Three things.\"): first\n\nRe the file /work/plans/launch.md, comments 2 to 3:\n\n2. Section \"Goals\": two\n\n3. Section \"Risks\": three")
    }

    @Test func aBatchWithNoFileInARowIsWordedAsItAlwaysWas() {
        let out = D.join([reply("one"), plain("two"), on(A, "Goals", "", "three"), reply("four")])
        #expect(out == [
            "4 comments:", "",
            "1. Re your reply at 10:04 (\"Three things.\"): one", "",
            "2. two", "",
            "3. Re the file /work/plans/launch.md, section \"Goals\": three", "",
            "4. Re your reply at 10:04 (\"Three things.\"): four",
        ].joined(separator: "\n"))
        let parts = [reply("a"), plain("b"), reply("c")]
        #expect(D.join(parts) == "3 comments:\n\n" + parts.enumerated().map { "\($0.offset + 1). \($0.element.pointer)\($0.element.typed)" }.joined(separator: "\n\n"))
    }

    @Test func commentsWrittenBeforeAClearKeepTheirNote() {
        let note = "[From session abcd1234, an earlier session in this pane; its log: /logs/abcd1234.jsonl] "
        func earlier(_ section: String, _ typed: String) -> BatchPart { BatchPart(pointer: note + D.pointer(file: A, section: section, passage: "", clip: Self.clip), typed: typed) }
        #expect(D.join([earlier("Goals", "one"), earlier("Risks", "two")])
                == "\(note)Re the file /work/plans/launch.md, 2 comments:\n\n1. Section \"Goals\": one\n\n2. Section \"Risks\": two")
        #expect(D.join([earlier("Goals", "one"), on(A, "Risks", "", "two")])
                == "2 comments:\n\n1. \(note)Re the file /work/plans/launch.md, section \"Goals\": one\n\n2. Re the file /work/plans/launch.md, section \"Risks\": two")
    }

    @Test func runsAreCommentsInARowAboutOneFile() {
        func spans(_ parts: [BatchPart]) -> [[String]] { D.runs(parts).map { ["\($0.from)", "\($0.to)", $0.file] } }
        #expect(D.runs([]).isEmpty)
        #expect(D.runs([on(A, "", "", "x")]).isEmpty)
        #expect(D.runs([on(A, "", "", "x"), on(B, "", "", "y")]).isEmpty)
        #expect(spans([on(A, "", "", "x"), on(A, "S", "", "y")]) == [["0", "1", A]])
        #expect(spans([plain("w"), on(A, "", "", "x"), on(A, "S", "", "y"), on(A, "T", "", "z"), reply("v"), on(B, "", "", "u"), on(B, "", "", "t")]) == [["1", "3", A], ["5", "6", B]])
        #expect(D.runs([on(A, "", "", "x"), reply("w"), on(A, "", "", "y")]).isEmpty)
    }

    @Test func theNumbersOfOneMessageAreTheBatchListsNumbers() {
        let out = D.join([reply("one"), on(A, "Goals", "", "two"), on(A, "Risks", "", "three"), plain("four"), on(B, "Costs", "", "five")])
        let numbered = out.split(separator: "\n").compactMap { l -> String? in
            guard let dot = l.firstIndex(of: "."), l.first?.isNumber == true, l[l.startIndex..<dot].allSatisfy(\.isNumber) else { return nil }
            return String(l[l.startIndex..<dot])
        }
        #expect(numbered == ["1", "2", "3", "4", "5"])
        #expect(out.split(separator: "\n").first == "5 comments:")
    }

    @Test func aLongFileNameMakesTheMessageShorter() {
        let file = "/Users/someone/projects/a-long-folder-name/with/more/folders/and-a-long-document-name.md"
        let parts = [on(file, "One", "", "a"), on(file, "Two", "", "b"), on(file, "Three", "", "c")]
        let old = "3 comments:\n\n" + parts.enumerated().map { "\($0.offset + 1). \($0.element.pointer)\($0.element.typed)" }.joined(separator: "\n\n")
        let now = D.join(parts)
        #expect(now.count < old.count - 2 * file.count)
        #expect(now.components(separatedBy: file).count - 1 == 1)
    }

    // MARK: Comments on a reply. The pointers are made by the bar's own `BarPointer.reply`, as the page's `live.pointer` makes them.

    static let at: Double = {
        var c = Calendar(identifier: .gregorian); c.timeZone = .current
        return c.date(bySettingHour: 10, minute: 4, second: 0, of: Date(timeIntervalSince1970: 1_800_000_000))!.timeIntervalSince1970
    }()
    static let note = "[From before this session's last compaction; its log: /logs/abcd1234.jsonl] "
    static let earlierNote = "[From session abcd1234, an earlier session in this pane; its log: /logs/abcd1234.jsonl] "
    static let three = "Three things.\n\n- Which room goes first?\n- Keep the old lamp?"
    static let asks = ["- Which room goes first?", "- Keep the old lamp?"]
    static let held = "Re your reply at 10:04 (\"Three things.\")"
    static let gone = "\(note)\(held), which asked: \"- Which room goes first? / - Keep the old lamp?\""

    func onReply(_ passage: String, _ typed: String, held: Bool = true, note: String = BatchTests.note, at: Double = BatchTests.at,
                 text: String = BatchTests.three, asks: [String] = BatchTests.asks) -> BatchPart {
        let earlier = held ? "" : note
        let now = Date(timeIntervalSince1970: Self.at)
        return BatchPart(pointer: earlier + BarPointer.reply(at: at, reply: text, passage: passage, unheld: !held, asks: asks, now: now),
                         bare: earlier + BarPointer.reply(at: at, reply: text, passage: "", unheld: !held, asks: asks, now: now), typed: typed)
    }

    @Test func aReplyTheSessionHoldsIsNamedOnce() {
        let out = D.join([onReply("Kitchen", "first"), onReply("the lamp", "second"), onReply("", "whole")])
        #expect(out == [
            "\(Self.held), 3 comments:", "",
            "1. The part \"Kitchen\": first", "",
            "2. The part \"the lamp\": second", "",
            "3. The reply as a whole: whole",
        ].joined(separator: "\n"))
    }

    @Test func aReplyTheSessionNoLongerHoldsIsNamedOnceWithItsNoteAndWhatItAsked() {
        let parts = [onReply("Kitchen", "first", held: false), onReply("the lamp", "second", held: false)]
        #expect(parts[0].pointer == "\(Self.gone), the part \"Kitchen\": ", "the pointer is the old one, byte for byte")
        let out = D.join(parts)
        #expect(out == "\(Self.gone), 2 comments:\n\n1. The part \"Kitchen\": first\n\n2. The part \"the lamp\": second")
        #expect(out.components(separatedBy: "[From before").count - 1 == 1)
        #expect(out.components(separatedBy: "which asked").count - 1 == 1)
        #expect(out.components(separatedBy: "Re your reply").count - 1 == 1)
        let began = [onReply("a", "one", held: false, asks: []), onReply("b", "two", held: false, asks: [])]
        let head = "\(Self.note)Re your reply at 10:04, which began: \"Three things. - Which room goes first? - Keep the old lamp?\""
        #expect(D.join(began) == "\(head), 2 comments:\n\n1. The part \"a\": one\n\n2. The part \"b\": two")
        #expect(D.join(began).components(separatedBy: "which began").count - 1 == 1)
    }

    @Test func aCommentWrittenBeforeAClearCarriesTheEarlierSessionNote() {
        func earlier(_ passage: String, _ typed: String) -> BatchPart { onReply(passage, typed, held: false, note: Self.earlierNote) }
        #expect(D.join([earlier("a", "one"), earlier("b", "two")])
                == "\(Self.earlierNote)\(Self.held), which asked: \"- Which room goes first? / - Keep the old lamp?\", 2 comments:\n\n1. The part \"a\": one\n\n2. The part \"b\": two")
        let out = D.join([earlier("a", "one"), onReply("b", "two", held: false)])
        #expect(out.range(of: #"^2 comments:\n\n1\. \[From session abcd1234[^\]]*\] Re your reply[^\n]*\n\n2\. \[From before[^\]]*\] Re your reply"#, options: .regularExpression) != nil)
        #expect(D.runs([earlier("a", "one"), onReply("b", "two", held: false)]).isEmpty)
    }

    @Test func commentsOnTwoRepliesInARowAreTwoRuns() {
        let other = (text: "Second reply.\n\n- Who signs off?", asks: ["- Who signs off?"], at: Self.at + 300)
        let out = D.join([onReply("a", "one", held: false), onReply("b", "two", held: false),
                          onReply("c", "three", held: false, at: other.at, text: other.text, asks: other.asks), onReply("d", "four", held: false, at: other.at, text: other.text, asks: other.asks)])
        #expect(out == [
            "4 comments:", "",
            "\(Self.gone), comments 1 to 2:", "",
            "1. The part \"a\": one", "",
            "2. The part \"b\": two", "",
            "\(Self.note)Re your reply at 10:09 (\"Second reply.\"), which asked: \"- Who signs off?\", comments 3 to 4:", "",
            "3. The part \"c\": three", "",
            "4. The part \"d\": four",
        ].joined(separator: "\n"))
    }

    @Test func aCommentOnOneReplyThenAnotherThenTheFirstAgainIsThreePointers() {
        let parts = [onReply("a", "one", held: false), onReply("b", "two", held: false, at: Self.at + 300, text: "Second reply.", asks: []), onReply("c", "three", held: false)]
        #expect(D.runs(parts).isEmpty)
        #expect(D.join(parts) == "3 comments:\n\n" + parts.enumerated().map { "\($0.offset + 1). \($0.element.pointer)\($0.element.typed)" }.joined(separator: "\n\n"))
    }

    @Test func oneCommentOnAReplyGoesAsItAlwaysDid() {
        #expect(D.join([onReply("Kitchen", "only", held: false)]) == "\(Self.gone), the part \"Kitchen\": only")
        #expect(D.join([onReply("", "whole")]) == "\(Self.held): whole")
    }

    @Test func aPlainMessageOrAStepBetweenCommentsOnAReplyEndsTheRun() {
        let step = BatchPart(pointer: "Re your step at 10:05 (Bash \"ls\"): ", bare: "Re your step at 10:05 (Bash \"ls\"): ", typed: "why this?")
        let out = D.join([onReply("a", "one"), onReply("b", "two"), step, onReply("c", "three"), plain("four"), onReply("d", "five")])
        #expect(out == [
            "6 comments:", "",
            "\(Self.held), comments 1 to 2:", "",
            "1. The part \"a\": one", "",
            "2. The part \"b\": two", "",
            "3. Re your step at 10:05 (Bash \"ls\"): why this?", "",
            "4. \(Self.held), the part \"c\": three", "",
            "5. four", "",
            "6. \(Self.held), the part \"d\": five",
        ].joined(separator: "\n"))
    }

    @Test func aReplyAndAFileInARowAreEachNamedOnce() {
        let out = D.join([onReply("a", "one", held: false), onReply("b", "two", held: false), on(A, "Goals", "", "three"), on(A, "Risks", "", "four")])
        #expect(out == [
            "4 comments:", "",
            "\(Self.gone), comments 1 to 2:", "",
            "1. The part \"a\": one", "",
            "2. The part \"b\": two", "",
            "Re the file /work/plans/launch.md, comments 3 to 4:", "",
            "3. Section \"Goals\": three", "",
            "4. Section \"Risks\": four",
        ].joined(separator: "\n"))
    }

    @Test func aReplyAndAFileAreNeverTakenForOneAnother() {
        #expect(D.target(onReply("a", "x"))?.kind == .reply)
        #expect(D.target(on(A, "Goals", "", "x"))?.kind == .file)
        #expect(D.target(plain("x")) == nil)
        #expect(D.target(BatchPart(pointer: "Re your step at 10:05 (Bash \"ls\"): ", typed: "x")) == nil)
        #expect(D.runs([onReply("a", "x"), on(A, "", "", "y")]).isEmpty)
    }

    @Test func theHeadOfAReplyComesFromThePointerKeptWithoutItsPart() {
        let text = "He said \"go, the part \"x\": now\"\n\n- Which \"one\", the part \"y\"?", asks = ["- Which \"one\", the part \"y\"?"]
        let parts = [onReply("say \"no\": then, \"yes\"", "one", held: false, text: text, asks: asks), onReply("", "two", held: false, text: text, asks: asks)]
        let head = String(parts[0].bare.dropLast(2))
        #expect(D.target(parts[0])?.head == head)
        #expect(D.target(parts[0])?.detail == "the part \"say \"no\": then, \"yes\"\"")
        #expect(D.target(parts[1])?.detail == "")
        #expect(D.join(parts) == "\(head), 2 comments:\n\n1. The part \"say \"no\": then, \"yes\"\": one\n\n2. The reply as a whole: two")
    }

    @Test func aCommentKeptByAnOlderPageIsReadFromItsPointer() {
        func kept(_ passage: String, _ typed: String) -> BatchPart { BatchPart(pointer: onReply(passage, typed, held: false).pointer, typed: typed) }
        #expect(D.join([kept("a", "one"), kept("", "two")]) == "\(Self.gone), 2 comments:\n\n1. The part \"a\": one\n\n2. The reply as a whole: two")
        let odd = D.target(BatchPart(pointer: "\(Self.held), the part \"a\": ", bare: "Re your reply at 11:00 (\"Other.\"): ", typed: "x"))
        #expect(odd?.head == Self.held && odd?.detail == "the part \"a\"")
    }

    @Test func theBatchListLineForAReplyIsShort() {
        let runs = D.runs([onReply("a", "one", held: false), onReply("b", "two", held: false)])
        #expect(runs.count == 1 && runs[0].kind == .reply && runs[0].text == Self.held && runs[0].title == Self.gone && runs[0].from == 0 && runs[0].to == 1)
        let file = D.runs([on(A, "Goals", "", "one"), on(A, "Risks", "", "two")])
        #expect(file[0].text == "Re the file \(A)" && file[0].title == A)
        #expect(D.label("", kind: .reply) == "The reply as a whole" && D.label("the part \"x\"", kind: .reply) == "The part \"x\"")
    }

    @Test func theSameCommentsAreShorterThanTheOldMessageByTheRepeatedHead() {
        let parts = [onReply("a", "x", held: false), onReply("b", "y", held: false), onReply("c", "z", held: false)]
        let old = "3 comments:\n\n" + parts.enumerated().map { "\($0.offset + 1). \($0.element.pointer)\($0.element.typed)" }.joined(separator: "\n\n")
        let now = D.join(parts)
        let head = String(parts[0].bare.dropLast(2))
        #expect(now.count < old.count - 2 * head.count)
        #expect(now.components(separatedBy: head).count - 1 == 1)
    }
}
