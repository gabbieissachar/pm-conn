import Testing
import Foundation
import ConnCore

/// The system-wide key to the newest ask (README "A key that works from any app"): the key as a value, the rules for it, and which ask it opens.
@Suite("Newest ask key") struct NewestAskKeyTests {
    private func key(_ code: Int, _ name: String, _ mods: KeyModifiers) -> NewestAskKey { NewestAskKey(keyCode: code, name: name, modifiers: mods) }
    private let jCode = 38

    @Test func aKeyIsShownInTheSystemsOwnOrderOfModifiers() {
        #expect(key(jCode, "j", [.command, .option, .control]).display == "Control Option Command J")
        #expect(key(jCode, "j", [.command, .shift]).display == "Shift Command J")
        #expect(key(49, "space", [.command, .option]).display == "Option Command Space")
        #expect(key(96, "f5", [.command]).display == "Command F5")
        #expect(key(123, "left", [.command, .control]).display == "Control Command Left Arrow")
    }

    @Test func aKeySavesAndReadsBack() throws {
        for k in [key(jCode, "j", [.command, .option, .control]), key(49, "space", [.command, .shift]), key(96, "f5", [.command]), key(43, ",", [.command, .option])] {
            #expect(NewestAskKey(defaultsString: k.defaultsString) == k, "\(k.defaultsString)")
        }
        #expect(key(jCode, "j", [.command, .option]).defaultsString == "38|j|5")
    }

    @Test func aSavedStringThatIsNotAKeyIsNothing() {
        for bad in ["", "38", "38|j", "x|j|1", "38|j|x", "200|j|1", "-1|j|1", "38|j|0", "38|j|16", "38|abcdefghijklmnopq|1"] {
            #expect(NewestAskKey(defaultsString: bad) == nil, "\(bad)")
        }
        // The backslash key is kept as it is.
        #expect(NewestAskKey(defaultsString: "42|\\|1")?.name == "\\")
    }

    @Test func theKeysOfTheRecordersDialogPassToItWhenNothingIsHeldWithThem() {
        for code in [53, 36, 76, 49, 48] { #expect(NewestAskKey.belongsToDialog(keyCode: code, modifiers: []), "key \(code)") }
        // With a modifier they are keys to record (and are refused or taken by the rules), and any other plain key is recorded and refused as "needs Command".
        for code in [53, 36, 76, 49, 48] { #expect(!NewestAskKey.belongsToDialog(keyCode: code, modifiers: [.command]), "key \(code)") }
        #expect(!NewestAskKey.belongsToDialog(keyCode: jCode, modifiers: []))
        // None of the dialog's keys could be the system-wide key anyway.
        for code in [53, 36, 76, 49, 48] { #expect(key(code, "x", []).validate(system: [], conn: []) == .needsCommand) }
    }

    @Test func aKeyNeedsCommandAndAModifierKeyAloneIsNotAKey() {
        #expect(key(jCode, "j", []).validate(system: [], conn: []) == .needsCommand)
        #expect(key(jCode, "j", [.control, .option]).validate(system: [], conn: []) == .needsCommand)
        #expect(key(jCode, "j", [.shift]).validate(system: [], conn: []) == .needsCommand)
        for modifierKey in [54, 55, 56, 57, 58, 59, 60, 61, 62, 63] {
            #expect(key(modifierKey, "", [.command]).validate(system: [], conn: []) == .modifierOnly, "key \(modifierKey)")
        }
        #expect(key(jCode, "j", [.command, .control, .option]).validate(system: [], conn: []) == .ok)
        #expect(key(jCode, "j", [.command]).validate(system: [], conn: []) == .ok, "Command alone with a key is enough: the other lists do the refusing")
    }

    @Test func theSystemsKeysAreRefusedByKeyCodeAndExactModifiers() {
        let spotlight = KeyCombo(49, [.command])
        #expect(key(49, "space", [.command]).validate(system: [spotlight], conn: []) == .system)
        #expect(key(49, "space", [.command, .option]).validate(system: [spotlight], conn: []) == .ok, "another set of modifiers is another key")
        #expect(key(50, "`", [.command]).validate(system: [spotlight], conn: []) == .ok)
    }

    @Test func connsOwnKeysAreRefusedByName() {
        let own = [KeyChord("j", [.command]), KeyChord("space", [.command, .shift]), KeyChord("1", [.command, .option])]
        #expect(key(jCode, "j", [.command]).validate(system: [], conn: own) == .conn, "Next Agent Waiting on You")
        #expect(key(49, "space", [.command, .shift]).validate(system: [], conn: own) == .conn, "dictation's chord")
        #expect(key(18, "1", [.command, .option]).validate(system: [], conn: own) == .conn)
        #expect(key(jCode, "J", [.command]).validate(system: [], conn: own) == .conn, "a capital is the same key")
        #expect(key(jCode, "j", [.command, .control]).validate(system: [], conn: own) == .ok)
    }

    @Test func theRefusalsAreInPlainWords() {
        #expect(NewestAskKey.Verdict.ok.refusal == nil)
        for v in [NewestAskKey.Verdict.modifierOnly, .needsCommand, .system, .conn] {
            let text = v.refusal ?? ""
            #expect(!text.isEmpty && !text.contains("\u{2014}"), "\(v)")
        }
        #expect(NewestAskKey.Verdict.ok.isOK && !NewestAskKey.Verdict.system.isOK)
    }

    @Test func keyNamesFollowTheChordRule() {
        #expect(KeyNames.name(keyCode: 49, typed: " ") == "space")
        #expect(KeyNames.name(keyCode: 36, typed: "\r") == "return")
        #expect(KeyNames.name(keyCode: 96, typed: "") == "f5")
        #expect(KeyNames.name(keyCode: jCode, typed: "J") == "j")
        #expect(KeyNames.name(keyCode: 18, typed: "1") == "1")
        #expect(KeyNames.name(forMenuKey: " ") == "space")
        #expect(KeyNames.name(forMenuKey: "\r") == "return")
        #expect(KeyNames.name(forMenuKey: "\u{F700}") == "up")
        #expect(KeyNames.name(forMenuKey: "\u{F708}") == "f5")
        #expect(KeyNames.name(forMenuKey: "K") == "k")
        #expect(KeyNames.name(forMenuKey: "[") == "[")
        #expect(KeyNames.isModifierKey(55) && !KeyNames.isModifierKey(49))
    }
}

@Suite("Newest ask: which ask the key opens") struct NewestAskPickTests {
    private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
    private func ask(_ pane: String, minutesAgo: Double?, tags: [String] = []) -> OpenAsk {
        OpenAsk(paneID: pane, session: "00000000-0000-4000-8000-000000000001", message: "turn-aaaa01", at: minutesAgo.map { t0.addingTimeInterval(-$0 * 60) }, tags: tags)
    }
    private func visible(_ asks: [OpenAsk]) -> [AgentRef: OpenAsk] { Dictionary(uniqueKeysWithValues: asks.map { ($0.ref, $0) }) }
    private func live(_ panes: String...) -> Set<AgentRef> { Set(panes.map { AgentRef.local($0) }) }

    @Test func theNewestAskOfALivePaneWins() {
        let v = visible([ask("w1:p2", minutesAgo: 30), ask("w1:p4", minutesAgo: 5), ask("w2:p1", minutesAgo: 90)])
        #expect(NewestAsk.pick(v, livePanes: live("w1:p2", "w1:p4", "w2:p1"))?.paneID == "w1:p4")
    }

    @Test func anAskOfAPaneThatIsGoneIsNeverPicked() {
        let v = visible([ask("w9:p9", minutesAgo: 1), ask("w1:p2", minutesAgo: 30)])
        #expect(NewestAsk.pick(v, livePanes: live("w1:p2"))?.paneID == "w1:p2")
        #expect(NewestAsk.pick(v, livePanes: []) == nil)
    }

    @Test func aPaneOfAnotherMachineIsNotTheLivePaneWithItsNumberHere() {
        var far = ask("w1:p2", minutesAgo: 1)
        far.machine = MachineID("mbp")!
        let v = visible([far, ask("w1:p4", minutesAgo: 30)])
        #expect(NewestAsk.pick(v, livePanes: live("w1:p2", "w1:p4"))?.paneID == "w1:p4")
    }

    @Test func nothingIsNothing() {
        #expect(NewestAsk.pick([:], livePanes: live("w1:p2")) == nil)
    }

    @Test func anAskWithNoTimeIsTheOldestAndEqualTimesGoToTheFirstPane() {
        let v = visible([ask("w1:p2", minutesAgo: nil), ask("w1:p4", minutesAgo: 600)])
        #expect(NewestAsk.pick(v, livePanes: live("w1:p2", "w1:p4"))?.paneID == "w1:p4")
        let tie = visible([ask("w3:p1", minutesAgo: 10), ask("w1:p3", minutesAgo: 10), ask("w2:p2", minutesAgo: 10)])
        for _ in 0..<5 { #expect(NewestAsk.pick(tie, livePanes: live("w3:p1", "w1:p3", "w2:p2"))?.paneID == "w1:p3") }
    }

    @Test func anAnswerSheetIsKnownByItsTag() {
        #expect(ask("w1:p2", minutesAgo: 1, tags: ["Answer sheet \u{b7} 4 questions"]).hasAnswerSheet)
        #expect(ask("w1:p2", minutesAgo: 1, tags: ["+2 earlier", "answer sheet \u{b7} 2 questions"]).hasAnswerSheet)
        #expect(!ask("w1:p2", minutesAgo: 1, tags: ["+2 earlier"]).hasAnswerSheet)
        #expect(!ask("w1:p2", minutesAgo: 1).hasAnswerSheet)
    }
}

@Suite("Reader page: the answer sheet beside it") struct SheetAddressTests {
    private let session = "0a1b2c3d-0000-4000-8000-000000000001"

    @Test func theLivePagesSheetIsSheetHtmlBesideIt() throws {
        let page = URL(string: "http://localhost:8768/setup/transcript-reader/out/live/index.html?conn=3#s=ffffffff&m=turn-9f8e7d")!
        let sheet = try #require(ReaderPage.sheetAddress(besides: page, session: session))
        #expect(sheet.absoluteString == "http://localhost:8768/setup/transcript-reader/out/live/sheet.html#s=0a1b2c3d")
    }

    @Test func theEmbeddedPagesSheetIsQuestionnaireHtml() throws {
        let page = URL(string: "http://localhost:8768/setup/transcript-reader/out/prototype.html")!
        #expect(ReaderPage.sheetAddress(besides: page, session: session)?.absoluteString == "http://localhost:8768/setup/transcript-reader/out/questionnaire.html#s=0a1b2c3d")
    }

    @Test func theFixturesReaderHasItsOwnSheet() throws {
        let page = URL(fileURLWithPath: "/Apps/Conn.app/Contents/Resources/fixture/fixture-reader.html")
        let sheet = try #require(ReaderPage.sheetAddress(besides: page, session: session))
        #expect(sheet.isFileURL && sheet.path == "/Apps/Conn.app/Contents/Resources/fixture/fixture-sheet.html" && sheet.fragment == "s=0a1b2c3d")
    }

    @Test func aBundleResourceAddressIsRelativeToTheAppAndTheSheetIsStillWhole() throws {
        // `Bundle.main.resourceURL?.appendingPathComponent("fixture")` is relative to the app's folder; a load of a relative address cannot be shown.
        let app = URL(fileURLWithPath: "/Apps/Conn.app/", isDirectory: true)
        let page = URL(string: "Contents/Resources/fixture/fixture-reader.html", relativeTo: app)!
        let sheet = try #require(ReaderPage.sheetAddress(besides: page, session: session))
        #expect(sheet.baseURL == nil && sheet.scheme == "file" && sheet.path == "/Apps/Conn.app/Contents/Resources/fixture/fixture-sheet.html" && sheet.fragment == "s=0a1b2c3d", "\(sheet)")
    }

    @Test func anyOtherPageOrASessionTheReaderWouldNotFollowHasNoSheet() {
        #expect(ReaderPage.sheetAddress(besides: URL(string: "http://localhost:8768/other.html")!, session: session) == nil)
        #expect(ReaderPage.sheetAddress(besides: URL(string: "http://localhost:8768/a/index.html")!, session: "bad session!") == nil)
        #expect(ReaderPage.sheetAddress(besides: URL(string: "http://localhost:8768/a/index.html")!, session: "") == nil)
        // A short session id is kept whole.
        #expect(ReaderPage.sheetAddress(besides: URL(string: "http://localhost:8768/a/index.html")!, session: "abc")?.fragment == "s=abc")
    }
}
