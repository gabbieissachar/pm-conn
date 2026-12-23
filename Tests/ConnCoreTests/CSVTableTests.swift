import Testing
import Foundation
@testable import ConnCore

/// The rows of a table as the file wrote them: every row with the number of fields it has (a short row is not padded here).
private func rows(_ t: CSVTable) -> [[String]] {
    (0..<t.rowCount).map { r in (0..<t.fieldCount(row: r)).map { t.field(r, $0) } }
}

private func csv(_ text: String) -> [[String]] { rows(CSVParser.parse(text)) }
private func tsv(_ text: String) -> [[String]] { rows(CSVParser.parse(text, delimiter: .tab)) }

@Suite("CSV table: fields and quoting") struct CSVQuotingTests {
    @Test func plainFieldsAreSplitAtCommasAndRowsAtLineBreaks() {
        #expect(csv("id,name\n1,Ada\n2,Grace\n") == [["id", "name"], ["1", "Ada"], ["2", "Grace"]])
    }

    @Test func aQuotedFieldMayHoldTheDelimiterAndLineBreaks() {
        #expect(csv("a,\"b,c\",d\n\"line one\nline two\",x,y\n") == [["a", "b,c", "d"], ["line one\nline two", "x", "y"]])
        #expect(csv("\"a\r\nb\",c") == [["a\r\nb", "c"]])
    }

    @Test func aDoubledQuoteInsideAQuotedFieldIsOneQuote() {
        #expect(csv("\"she said \"\"hi\"\"\",2\n\"\"\"\",\"\"\"x\"\"\"") == [["she said \"hi\"", "2"], ["\"", "\"x\""]])
    }

    @Test func anEmptyQuotedFieldAndEmptyFieldsAreEmptyCells() {
        #expect(csv("a,\"\",,d\n,,\n") == [["a", "", "", "d"], ["", "", ""]])
    }

    @Test func aQuoteInTheMiddleOfAnUnquotedFieldIsAnOrdinaryCharacter() {
        #expect(csv("5\" pipe,say \"hi\"\n") == [["5\" pipe", "say \"hi\""]])
    }

    @Test func aQuotedFieldWithTextAfterItsClosingQuoteIsKeptAsWritten() {
        // The file's own mistake shows, quotes and all, instead of being repaired in silence.
        #expect(csv("\"ab\"cd,e\n\"x\" ,y\n") == [["\"ab\"cd", "e"], ["\"x\" ", "y"]])
    }

    @Test func aQuoteThatIsNeverClosedRunsToTheEndAndTheRowIsRemembered() {
        let t = CSVParser.parse("a,b\nc,\"d,e\nf,g\n")
        #expect(rows(t) == [["a", "b"], ["c", "d,e\nf,g\n"]])
        #expect(t.unterminatedQuoteRow == 1)
        #expect(CSVParser.parse("a,b\nc,d\n").unterminatedQuoteRow == nil)
    }

    @Test func aFieldThatStartsWithASpaceBeforeItsQuoteIsNotQuoted() {
        #expect(csv("a, \"b,c\"\n") == [["a", " \"b", "c\""]])
    }

    @Test func tabSeparatedFilesUseTheSameRules() {
        #expect(tsv("id\tname\n1\tAda, the first\n2\t\"Grace\tHopper\"\n3\t\"say \"\"hi\"\"\"\n") == [["id", "name"], ["1", "Ada, the first"], ["2", "Grace\tHopper"], ["3", "say \"hi\""]])
        #expect(tsv("a,b\tc\n") == [["a,b", "c"]])
    }

    @Test func textInOtherAlphabetsComesBackWhole() {
        #expect(csv("名前,café,🙂\n\"日本語\",é,\"😀,😀\"\n") == [["名前", "café", "🙂"], ["日本語", "é", "😀,😀"]])
    }
}

@Suite("CSV table: line breaks, blank lines, the start and end of the file") struct CSVLinesTests {
    @Test func lfCrlfAndALoneCrEachEndARow() {
        #expect(csv("a,b\nc,d") == [["a", "b"], ["c", "d"]])
        #expect(csv("a,b\r\nc,d\r\n") == [["a", "b"], ["c", "d"]])
        #expect(csv("a,b\rc,d\r") == [["a", "b"], ["c", "d"]])
        #expect(csv("a\r\n\r\nb") == [["a"], [], ["b"]])
    }

    @Test func aFinalLineBreakDoesNotMakeAnEmptyRowButABlankLineInTheMiddleDoes() {
        #expect(csv("a\nb\n").count == 2)
        #expect(csv("a\nb\n\n") == [["a"], ["b"], []])
        #expect(csv("a\n\nb") == [["a"], [], ["b"]])
        #expect(csv("\n\n") == [[], []])
    }

    @Test func aLastFieldAfterTheDelimiterIsAnEmptyCell() {
        #expect(csv("a,b,") == [["a", "b", ""]])
        #expect(csv("a,b,\nc,d,\n") == [["a", "b", ""], ["c", "d", ""]])
    }

    @Test func aByteOrderMarkIsNotPartOfTheFirstField() {
        let t = CSVParser.parse(Data([0xEF, 0xBB, 0xBF] + Array("id,name\n1,Ada\n".utf8)))
        #expect(rows(t) == [["id", "name"], ["1", "Ada"]])
        #expect(CSVParser.parse("\u{FEFF}id,name\n1,Ada\n").field(0, 0) == "id")
        // A quoted first field after the mark is still quoted.
        #expect(CSVParser.parse("\u{FEFF}\"a,b\",c\n").field(0, 0) == "a,b")
    }

    @Test func anEmptyFileHasNoRowsAndNoColumns() {
        let t = CSVParser.parse("")
        #expect(t.rowCount == 0 && t.columnCount == 0 && t.dataRowCount == 0 && t.isEmpty)
        #expect(t.field(0, 0) == "" && t.header == [])
        #expect(CSVParser.parse("\u{FEFF}").isEmpty)
    }

    @Test func aHeaderOnlyFileHasNoDataRows() {
        let t = CSVParser.parse("id,name\n")
        #expect(t.rowCount == 1 && t.dataRowCount == 0 && t.columnCount == 2 && t.header == ["id", "name"])
    }

    @Test func aSingleFieldWithNoDelimiterIsOneColumn() {
        let t = CSVParser.parse("one\ntwo\nthree")
        #expect(t.columnCount == 1 && t.rowCount == 3)
    }
}

@Suite("CSV table: ragged rows") struct CSVRaggedTests {
    @Test func theTableIsAsWideAsItsWidestRowAndAShortRowReadsAsEmptyCells() {
        let t = CSVParser.parse("a,b,c\n1,2\n1,2,3,4,5\n\n")
        #expect(t.columnCount == 5 && t.rowCount == 4)
        #expect((0..<t.rowCount).map { t.fieldCount(row: $0) } == [3, 2, 5, 0])
        #expect(t.field(1, 2) == "" && t.field(1, 4) == "" && t.field(2, 4) == "5" && t.field(3, 0) == "")
        #expect(t.header == ["a", "b", "c", "", ""])
    }

    @Test func aFieldPastTheEndOfTheTableIsEmptyAndNothingCrashes() {
        let t = CSVParser.parse("a,b\n1,2\n")
        #expect(t.field(-1, 0) == "" && t.field(0, -1) == "" && t.field(9, 0) == "" && t.field(0, 9) == "")
        #expect(t.fieldCount(row: -1) == 0 && t.fieldCount(row: 9) == 0)
    }
}

@Suite("CSV table: a file that was cut short") struct CSVCutTests {
    @Test func aLastRowWithNoLineBreakAfterItIsLeftOutWhenTheInputWasCut() {
        let t = CSVParser.parse("id,name\n1,Ada\n2,Gra", isCut: true)
        #expect(rows(t) == [["id", "name"], ["1", "Ada"]] && t.isCut)
        #expect(CSVParser.parse("id,name\n1,Ada\n", isCut: true).rowCount == 2)
        #expect(CSVParser.parse("id,name\n1,Ada\n2,Gra", isCut: false).rowCount == 3)
    }

    @Test func aRowCutInsideAQuoteIsLeftOutAndTheWarningWithIt() {
        let t = CSVParser.parse("a,b\nc,\"d\ne", isCut: true)
        #expect(rows(t) == [["a", "b"]] && t.unterminatedQuoteRow == nil && t.columnCount == 2)
    }

    @Test func theWidthIsThatOfTheRowsThatStay() {
        let t = CSVParser.parse("a,b\nc,d,e,f,g", isCut: true)
        #expect(t.columnCount == 2 && t.rowCount == 1)
    }

    @Test func aCutInputThatHasNoCompleteRowIsEmpty() {
        #expect(CSVParser.parse("id,na", isCut: true).isEmpty)
    }
}

@Suite("CSV table: where rows are in the text") struct CSVOffsetsTests {
    @Test func everyRowKnowsWhereItStartsAndABytePlaceKnowsItsRow() {
        let text = "id,name\n1,\"A\nB\"\n2,C\n"
        let t = CSVParser.parse(text)
        #expect((0..<t.rowCount).map { t.byteOffset(ofRow: $0) } == [0, 8, 16])
        #expect(t.row(atByteOffset: 0) == 0 && t.row(atByteOffset: 7) == 0 && t.row(atByteOffset: 8) == 1)
        #expect(t.row(atByteOffset: 12) == 1 && t.row(atByteOffset: 15) == 1 && t.row(atByteOffset: 16) == 2 && t.row(atByteOffset: 9999) == 2)
        #expect(CSVParser.parse("").row(atByteOffset: 5) == 0 && CSVParser.parse("").byteOffset(ofRow: 3) == 0)
    }

    @Test func aRowKnowsWhichLineOfTheTextItStartsOnAndALineKnowsItsRow() {
        // Lines end at LF, as the text view counts them; row 1 spans lines 1 and 2.
        let t = CSVParser.parse("id,name\n1,\"A\nB\"\n2,C\n3,D\n")
        #expect((0..<t.rowCount).map { t.line(ofRow: $0) } == [0, 1, 3, 4])
        #expect((0...5).map { t.row(atLine: $0) } == [0, 1, 1, 2, 3, 3])
        #expect(t.row(atLine: 99) == 3 && t.row(atLine: -4) == 0)
        #expect(CSVParser.parse("").line(ofRow: 4) == 0 && CSVParser.parse("").row(atLine: 4) == 0)
    }

    @Test func offsetsCountFromTheFirstByteAfterTheByteOrderMark() {
        let t = CSVParser.parse(Data([0xEF, 0xBB, 0xBF] + Array("a\nb\n".utf8)))
        #expect(t.byteOffset(ofRow: 1) == 2)
    }
}

/// A plainly written parser for the same rules, to check the fast one against on thousands of odd inputs.
private func reference(_ text: String, delimiter: UInt8) -> (rows: [[String]], starts: [Int], unterminated: Int?) {
    var b = Array(text.utf8)
    if b.starts(with: [0xEF, 0xBB, 0xBF]) { b.removeFirst(3) }
    let q: UInt8 = 0x22, lf: UInt8 = 0x0A, cr: UInt8 = 0x0D
    var out: [[String]] = [], starts: [Int] = []
    var unterminated: Int?
    var i = 0
    func str(_ x: [UInt8]) -> String { String(decoding: x, as: UTF8.self) }
    while i < b.count {
        starts.append(i)
        if b[i] == lf { i += 1; out.append([]); continue }
        if b[i] == cr { i += 1; if i < b.count, b[i] == lf { i += 1 }; out.append([]); continue }
        var row: [String] = []
        while true {
            var field: [UInt8] = []
            if i < b.count, b[i] == q {
                var j = i + 1
                var closed = false
                while j < b.count {
                    if b[j] == q {
                        if j + 1 < b.count, b[j + 1] == q { field.append(q); j += 2; continue }
                        closed = true
                        break
                    }
                    field.append(b[j]); j += 1
                }
                if !closed {
                    if unterminated == nil { unterminated = out.count }
                    i = b.count
                } else if j + 1 >= b.count || b[j + 1] == delimiter || b[j + 1] == lf || b[j + 1] == cr {
                    i = j + 1
                } else {
                    var k = j + 1
                    while k < b.count, b[k] != delimiter, b[k] != lf, b[k] != cr { k += 1 }
                    field = Array(b[i..<k])
                    i = k
                }
            } else {
                var j = i
                while j < b.count, b[j] != delimiter, b[j] != lf, b[j] != cr { j += 1 }
                field = Array(b[i..<j])
                i = j
            }
            row.append(str(field))
            if i < b.count, b[i] == delimiter {
                i += 1
                if i >= b.count { row.append(""); break }
                continue
            }
            if i < b.count {
                if b[i] == cr { i += 1; if i < b.count, b[i] == lf { i += 1 } } else { i += 1 }
            }
            break
        }
        out.append(row)
    }
    return (out, starts, unterminated)
}

private struct SeededRandom: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}

@Suite("CSV table: the fast parser against a plain one") struct CSVDifferentialTests {
    @Test func thousandsOfOddInputsGiveTheSameRowsFieldsAndOffsets() {
        var rng = SeededRandom(state: 20261203)
        let pieces = ["a", "b", "cd", "1", "2.5", " ", ",", ",", "\"", "\"", "\"\"", "\n", "\n", "\r", "\r\n", "é", "日", "😀", "\t", "x,y", "\"q\""]
        for delimiter in [CSVDelimiter.comma, .tab] {
            for _ in 0..<4000 {
                let length = Int.random(in: 0...24, using: &rng)
                var text = (0..<length).map { _ in pieces.randomElement(using: &rng)! }.joined()
                if Bool.random(using: &rng), Int.random(in: 0..<10, using: &rng) == 0 { text = "\u{FEFF}" + text }
                let want = reference(text, delimiter: delimiter.rawValue)
                let got = CSVParser.parse(text, delimiter: delimiter)
                #expect(rows(got) == want.rows, "delimiter \(delimiter) text \(text.debugDescription)")
                #expect((0..<got.rowCount).map { got.byteOffset(ofRow: $0) } == want.starts, "offsets of \(text.debugDescription)")
                #expect(got.unterminatedQuoteRow == want.unterminated, "unterminated quote of \(text.debugDescription)")
                #expect(got.columnCount == (want.rows.map(\.count).max() ?? 0), "width of \(text.debugDescription)")
            }
        }
    }

    @Test func aTableOfFiftyThousandRowsComesBackRowForRow() {
        var text = "id,name,amount,note\n"
        for n in 1...50_000 { text += "\(n),\"Name, \(n)\",\(n * 3).50,\(n % 7 == 0 ? "\"line\nbreak\"" : "plain")\n" }
        let t = CSVParser.parse(text)
        #expect(t.rowCount == 50_001 && t.dataRowCount == 50_000 && t.columnCount == 4)
        #expect(t.field(1, 1) == "Name, 1" && t.field(50_000, 0) == "50000" && t.field(50_000, 2) == "150000.50")
        #expect(t.field(7, 3) == "line\nbreak" && t.field(8, 3) == "plain")
    }
}

@Suite("CSV table: which columns hold numbers") struct CSVNumberTests {
    @Test func numbersInTheFormsFilesWriteThemAreNumbers() {
        for s in ["0", "42", "-7", "+7", "3.14", ".5", "-.5", "1,234", "1,234,567.89", "$12", "-$12.50", "€1,000", "£3", "¥500", "45%", "12.5%", "1e9", "1E-9", "2.5e+3", " 12 ", "007"] {
            #expect(CSVColumns.isNumber(s), "\(s.debugDescription)")
        }
    }

    @Test func everythingElseIsNot() {
        for s in ["", " ", "abc", "12abc", "1,23", "1234,567", "1,2345", "0x1F", "3.", "1.2.3", "--1", "1e", "1e+", "%", "$", ".", "-", "1 2", "12 apples", "N/A", "2024-01-05", "1/2", "5,"] {
            #expect(!CSVColumns.isNumber(s), "\(s.debugDescription)")
        }
    }

    @Test func aColumnOfNumbersIsNumericAndTextIsNot() {
        var text = "id,amount,name,mixed,empty\n"
        for n in 1...40 { text += "\(n),\(n * 2).5,item \(n),\(n % 2 == 0 ? "\(n)" : "x\(n)"),\n" }
        let t = CSVParser.parse(text)
        #expect(CSVColumns.numericColumns(of: t) == [true, true, false, false, false])
    }

    @Test func aColumnNeedsNineCellsInTenToBeNumbers() {
        func column(numbers: Int, words: Int) -> Bool {
            let text = "n\n" + (0..<numbers).map { "\($0)\n" }.joined() + (0..<words).map { _ in "word\n" }.joined()
            return CSVColumns.numericColumns(of: CSVParser.parse(text))[0]
        }
        #expect(column(numbers: 9, words: 1) && column(numbers: 90, words: 10))
        #expect(!column(numbers: 8, words: 2) && !column(numbers: 0, words: 5))
        #expect(column(numbers: 1, words: 0))
    }

    @Test func placeholdersAndEmptyCellsDoNotCountAgainstAColumn() {
        let t = CSVParser.parse("a,b\n1,x\nN/A,y\n-,z\n,w\n4,v\nnull,u\n6,t\n")
        #expect(CSVColumns.numericColumns(of: t) == [true, false])
    }

    @Test func aColumnOfOnlyPlaceholdersIsNotNumeric() {
        #expect(CSVColumns.numericColumns(of: CSVParser.parse("a\nN/A\n-\n\n")) == [false])
    }

    @Test func aQuotedNumberCountsAsANumberAndAQuoteInsideDoesNot() {
        let t = CSVParser.parse("a,b\n\"1,234\",\"1\"\"2\"\n\"5,000\",\"3\"\"4\"\n")
        #expect(CSVColumns.numericColumns(of: t) == [true, false])
    }

    @Test func aTableWithNoDataRowsHasNoNumericColumns() {
        #expect(CSVColumns.numericColumns(of: CSVParser.parse("1,2\n")) == [false, false])
        #expect(CSVColumns.numericColumns(of: CSVParser.parse("")) == [])
    }

    @Test func onlyTheFirstRowsAreRead() {
        // The header is never read; rows past the sample do not change the answer.
        var text = "n\n"
        for n in 1...1000 { text += "\(n)\n" }
        for _ in 0..<2000 { text += "word\n" }
        #expect(CSVColumns.numericColumns(of: CSVParser.parse(text)) == [true])
        #expect(CSVColumns.numericColumns(of: CSVParser.parse(text), sampleRows: 1500) == [false])
    }

    @Test func aRaggedRowDoesNotCrashTheScan() {
        #expect(CSVColumns.numericColumns(of: CSVParser.parse("a,b,c\n1\n1,2,3,4\n")) == [true, true, true, true])
    }
}

@Suite("CSV table: which rows are measured and how wide a column is") struct CSVSizingTests {
    @Test func aSmallTableIsMeasuredWholeAndABigOneByAHeadAndAnEvenSpread() {
        #expect(CSVColumns.sampledRows(rowCount: 4) == [1, 2, 3])
        #expect(CSVColumns.sampledRows(rowCount: 1) == [] && CSVColumns.sampledRows(rowCount: 0) == [])
        let big = CSVColumns.sampledRows(rowCount: 50_001, limit: 500)
        #expect(big.count == 500 && Array(big.prefix(250)) == Array(1...250))
        #expect(big == big.sorted() && Set(big).count == big.count && big.last == 50_000 && big.allSatisfy { $0 >= 1 && $0 <= 50_000 })
        #expect(CSVColumns.sampledRows(rowCount: 501, limit: 500).count == 500)
        #expect(CSVColumns.sampledRows(rowCount: 502, limit: 500).count == 500)
    }

    @Test func aColumnFitsItsTextAndStaysBetweenTheLimits() {
        #expect(CSVColumns.fittedWidth(measured: 100, padding: 8) == 116)
        #expect(CSVColumns.fittedWidth(measured: 100.2, padding: 8) == 117)
        #expect(CSVColumns.fittedWidth(measured: 4, padding: 8) == CSVColumns.minAutoWidth)
        #expect(CSVColumns.fittedWidth(measured: 900, padding: 8) == CSVColumns.maxAutoWidth)
    }
}

@Suite("CSV table: the layout of the columns") struct CSVLayoutTests {
    @Test func columnsStartWhereThePreviousOnesEndAndWidthsAreWholePoints() {
        let l = CSVColumnLayout(widths: [100, 50.4, 80])
        #expect(l.widths == [100, 50, 80] && l.offsets == [0, 100, 150, 230] && l.totalWidth == 230 && l.count == 3)
    }

    @Test func aPointIsInTheColumnThatHoldsIt() {
        let l = CSVColumnLayout(widths: [100, 50, 80])
        #expect(l.column(atX: 0) == 0 && l.column(atX: 99.9) == 0 && l.column(atX: 100) == 1 && l.column(atX: 149) == 1 && l.column(atX: 229.9) == 2)
        #expect(l.column(atX: -1) == nil && l.column(atX: 230) == nil && CSVColumnLayout(widths: []).column(atX: 0) == nil)
    }

    @Test func theColumnsInAWindowAreExactlyTheOnesThatShow() {
        let l = CSVColumnLayout(widths: [100, 50, 80, 60])
        #expect(l.columns(from: 0, to: 100) == 0..<1)
        #expect(l.columns(from: 0, to: 100.5) == 0..<2)
        #expect(l.columns(from: 120, to: 235) == 1..<4)
        #expect(l.columns(from: 230, to: 400) == 3..<4)
        #expect(l.columns(from: 290, to: 400) == 0..<0)
        #expect(l.columns(from: 500, to: 600) == 0..<0 && l.columns(from: 10, to: 10) == 0..<0)
        #expect(l.columns(from: -50, to: 20) == 0..<1)
    }

    @Test func aBorderIsFoundWithinTheGrabDistanceAndTheNearestWins() {
        let l = CSVColumnLayout(widths: [100, 50, 80])
        #expect(l.borderColumn(nearX: 100, tolerance: 4) == 0 && l.borderColumn(nearX: 103, tolerance: 4) == 0 && l.borderColumn(nearX: 97, tolerance: 4) == 0)
        #expect(l.borderColumn(nearX: 150, tolerance: 4) == 1 && l.borderColumn(nearX: 230, tolerance: 4) == 2)
        #expect(l.borderColumn(nearX: 120, tolerance: 4) == nil && l.borderColumn(nearX: 0, tolerance: 4) == nil)
        let narrow = CSVColumnLayout(widths: [32, 32, 32])
        #expect(narrow.borderColumn(nearX: 33, tolerance: 4) == 0 && narrow.borderColumn(nearX: 63, tolerance: 4) == 1)
    }

    @Test func aWidthIsHeldBetweenTheLimits() {
        var l = CSVColumnLayout(widths: [100, 50])
        let narrowed = l.setWidth(10, at: 0)
        #expect(narrowed && l.widths[0] == CSVColumns.minWidth)
        let widened = l.setWidth(99_999, at: 1)
        #expect(widened && l.widths[1] == CSVColumns.maxWidth)
        let unchanged = l.setWidth(10, at: 0)
        let missing = l.setWidth(10, at: 7)
        #expect(!unchanged && !missing)
        #expect(l.offsets == [0, 32, 2032])
    }
}

@Suite("CSV table: selection and copy") struct CSVSelectionTests {
    private let table = CSVParser.parse("id,name,note\n1,Ada,\"a\tb\"\n2,Grace,\"say \"\"hi\"\"\"\n3,Edsger,\"x\ny\"\n4,Alan,plain\n")

    @Test func aSelectionIsTheRectangleBetweenItsTwoCorners() {
        let s = CSVSelection.cell(row: 2, column: 1).extended(toRow: 0, column: 2)
        #expect(s.rows == 0...2 && s.columns == 1...2 && s.cellCount == 6 && !s.isSingleCell)
        #expect(CSVSelection.cell(row: 3, column: 3).isSingleCell)
        #expect(CSVSelection.rows(from: 1, to: 2, columns: 4).columns == 0...3)
        #expect(CSVSelection.columns(from: 1, to: 1, rows: 10).rows == 0...9)
        #expect(CSVSelection.all(rows: 5, columns: 3).cellCount == 15)
    }

    @Test func anArrowMovesTheCornerAndShiftKeepsTheOtherOne() {
        let s = CSVSelection.cell(row: 1, column: 1)
        #expect(s.moved(rows: 1, columns: 0, extending: false, rowCount: 4, columnCount: 3) == .cell(row: 2, column: 1))
        #expect(s.moved(rows: 0, columns: 5, extending: false, rowCount: 4, columnCount: 3) == .cell(row: 1, column: 2))
        #expect(s.moved(rows: -9, columns: -9, extending: false, rowCount: 4, columnCount: 3) == .cell(row: 0, column: 0))
        let e = s.moved(rows: 2, columns: 1, extending: true, rowCount: 4, columnCount: 3)
        #expect(e.rows == 1...3 && e.columns == 1...2 && e.anchorRow == 1 && e.focusRow == 3)
        #expect(s.moved(rows: 1, columns: 1, extending: false, rowCount: 0, columnCount: 0) == s)
    }

    @Test func aSelectionIsHeldInsideATableThatShrank() {
        let s = CSVSelection.cell(row: 9, column: 7).extended(toRow: 2, column: 1)
        #expect(s.clamped(rows: 4, columns: 3) == CSVSelection(anchorRow: 3, anchorColumn: 2, focusRow: 2, focusColumn: 1))
        #expect(s.clamped(rows: 0, columns: 3) == nil)
    }

    @Test func oneCellIsCopiedAsItIsInTheFile() {
        #expect(CSVClipboard.text(of: table, selection: .cell(row: 1, column: 2)) == "say \"hi\"")
        #expect(CSVClipboard.text(of: table, selection: .cell(row: 0, column: 1)) == "Ada")
        #expect(CSVClipboard.text(of: table, selection: .cell(row: 2, column: 2)) == "x\ny")
    }

    @Test func severalCellsAreCopiedAsTabSeparatedRowsWithQuotesWhereNeeded() {
        let s = CSVSelection.cell(row: 0, column: 0).extended(toRow: 2, column: 2)
        #expect(CSVClipboard.text(of: table, selection: s) == "1\tAda\t\"a\tb\"\n2\tGrace\t\"say \"\"hi\"\"\"\n3\tEdsger\t\"x\ny\"")
        #expect(CSVClipboard.text(of: table, selection: .cell(row: 3, column: 0).extended(toRow: 3, column: 2)) == "4\tAlan\tplain")
        #expect(CSVClipboard.text(of: table, selection: .columns(from: 0, to: 0, rows: 4)) == "1\n2\n3\n4")
    }

    @Test func aSelectionPastTheEndOfTheTableCopiesWhatIsThere() {
        #expect(CSVClipboard.text(of: table, selection: .cell(row: 3, column: 0).extended(toRow: 99, column: 1)) == "4\tAlan")
        #expect(CSVClipboard.text(of: table, selection: .cell(row: 99, column: 0)) == "")
        #expect(CSVClipboard.text(of: CSVParser.parse(""), selection: .cell(row: 0, column: 0)) == "")
        #expect(CSVClipboard.text(of: CSVParser.parse("a,b\n"), selection: .cell(row: 0, column: 0)) == "")
    }

    @Test func aShortRowCopiesAsEmptyCells() {
        let t = CSVParser.parse("a,b,c\n1\n")
        #expect(CSVClipboard.text(of: t, selection: .rows(from: 0, to: 0, columns: 3)) == "1\t\t")
    }
}

@Suite("CSV and TSV files: which files are tables") struct CSVFileKindTests {
    @Test func aCsvOrTsvFileHasADelimiterInAnyCaseAndNothingElseDoes() {
        func delimiter(_ name: String) -> CSVDelimiter? { TextFile.tableDelimiter(forExtension: (name as NSString).pathExtension) }
        #expect(delimiter("a.csv") == .comma && delimiter("a.CSV") == .comma && delimiter("a.Tsv") == .tab && delimiter("a.tsv") == .tab)
        #expect(delimiter("a.txt") == nil && delimiter("csv") == nil && delimiter("a.csv.bak") == nil && delimiter("a.md") == nil && delimiter("a") == nil)
    }

    @Test func aDocumentKnowsItsDelimiterFromItsName() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("conn-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let csvURL = dir.appendingPathComponent("rows.csv"), tsvURL = dir.appendingPathComponent("rows.tsv"), txtURL = dir.appendingPathComponent("rows.txt")
        for u in [csvURL, tsvURL, txtURL] { try Data("a,b\n1,2\n".utf8).write(to: u) }
        #expect(try TextFile(opening: csvURL).tableDelimiter == .comma)
        #expect(try TextFile(opening: tsvURL).tableDelimiter == .tab)
        #expect(try TextFile(opening: txtURL).tableDelimiter == nil)
        #expect(TextFile(text: "a,b").tableDelimiter == nil)
    }
}
