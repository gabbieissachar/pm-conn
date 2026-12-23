// The replacement table: how it applies, how it learns from an edit, and how it is kept.
import Testing
import Foundation
@testable import ConnDictation

private final class MemorySettings: DictationSettings {
    var values: [String: Data] = [:]
    func settingData(forKey key: String) -> Data? { values[key] }
    func setSettingData(_ data: Data?, forKey key: String) { values[key] = data }
}

private func table(_ pairs: [(String, String)]) -> ReplacementTable {
    var t = ReplacementTable()
    for (r, to) in pairs { t.learn(raw: r, to: to) }
    return t
}

@Suite("Replacement table: applying") struct ReplacementTableTests {
    @Test func aPhraseIsReplacedWholeAndCaseInsensitively() {
        let t = table([("FM send", "fm-send")])
        #expect(t.apply(to: "ask FM send to run").text == "ask fm-send to run")
        #expect(t.apply(to: "ask fm SEND to run").text == "ask fm-send to run")
        #expect(t.apply(to: "ask FM send to run").applied == [ReplacementTable.Applied(raw: "fm send", to: "fm-send")])
    }

    @Test func onlyWholeWordsMatch() {
        let t = table([("send", "fm-send")])
        #expect(t.apply(to: "resend it, sender, sending").text == "resend it, sender, sending")
        #expect(t.apply(to: "send it").text == "fm-send it")
    }

    @Test func theMarksAroundAMatchStayAndAMarkInsideBreaksIt() {
        let t = table([("FM send", "fm-send")])
        #expect(t.apply(to: "use (FM send), then stop.").text == "use (fm-send), then stop.")
        // A comma is not a break (the recognizer writes "leader, he seem" for a split name); the end of a sentence is.
        #expect(t.apply(to: "FM, send it").text == "fm-send it")
        #expect(t.apply(to: "FM. Send it").text == "FM. Send it")
        #expect(t.apply(to: "FM? send it").text == "FM? send it")
        #expect(t.apply(to: "Did you FM send?").text == "Did you fm-send?")
    }

    @Test func theLongestPhraseWins() {
        let t = table([("leader he", "leader-x"), ("leader he seem", "leader-seam")])
        #expect(t.apply(to: "ask leader he seem now").text == "ask leader-seam now")
        #expect(t.apply(to: "ask leader he now").text == "ask leader-x now")
    }

    @Test func spacingAndLineBreaksAreKept() {
        let t = table([("key note", "keynote")])
        #expect(t.apply(to: "  ask key note \n and  key note").text == "  ask keynote \n and  keynote")
    }

    @Test func aReplacementIsNotReplacedAgain() {
        let t = table([("a", "b b"), ("b", "c")])
        #expect(t.apply(to: "a").text == "b b")
    }

    @Test func anEmptyTableChangesNothing() {
        let r = ReplacementTable().apply(to: "any text")
        #expect(r.text == "any text" && r.applied.isEmpty)
    }

    @Test func learnRefusesWhatIsNotAReplacement() {
        var t = ReplacementTable()
        var results: [Bool] = []
        results.append(t.learn(raw: "", to: "x"))
        results.append(t.learn(raw: "x", to: ""))
        results.append(t.learn(raw: "same", to: "same"))
        results.append(t.learn(raw: "one two three four", to: "x"))
        results.append(t.learn(raw: "x", to: "a b c d e"))
        results.append(t.learn(raw: "x", to: "line\nbreak"))
        results.append(t.learn(raw: "x", to: String(repeating: "y", count: 81)))
        #expect(results == [Bool](repeating: false, count: 7))
        #expect(t.count == 0)
        let ok = t.learn(raw: "readme dot md", to: "README.md")
        #expect(ok)
        #expect(t.count == 1)
    }

    @Test func theTableHasARoofAndTheLastCorrectionOfAPhraseWins() {
        var t = ReplacementTable()
        var allLearned = true
        for i in 0..<ReplacementTable.maxEntries { allLearned = t.learn(raw: "word\(i)x", to: "w\(i)") && allLearned }
        #expect(allLearned)
        let overflow = t.learn(raw: "one more", to: "x")
        #expect(!overflow)
        let changed = t.learn(raw: "word0x", to: "changed")
        #expect(changed)
        #expect(t.apply(to: "word0x").text == "changed")
        #expect(t.count == ReplacementTable.maxEntries)
    }

    @Test func itSurvivesTheStoreAndRefusesWhatARulebreakerLeft() throws {
        let store = MemorySettings()
        ReplacementStore.save(table([("FM send", "fm-send"), ("key note", "keynote")]), to: store)
        let back = ReplacementStore.load(from: store)
        #expect(back.entries == ["fm send": "fm-send", "key note": "keynote"])
        // A hand-edited value with a line break is not taken.
        store.values[ReplacementStore.key] = Data(#"{"entries":{"ok":"fine","bad":"two\nlines","":"x"}}"#.utf8)
        #expect(ReplacementStore.load(from: store).entries == ["ok": "fine"])
        store.values[ReplacementStore.key] = Data("not json".utf8)
        #expect(ReplacementStore.load(from: store).count == 0)
        var empty = back
        empty.forgetAll()
        ReplacementStore.save(empty, to: store)
        #expect(store.values[ReplacementStore.key] == nil)
    }
}

@Suite("Replacement learner: from the owner's edit") struct ReplacementLearnerTests {
    /// The whole box as dictation landed it, with the dictated part marked by `[` and `]`.
    private func pairs(_ marked: String, _ final: String, applied: [ReplacementTable.Applied] = []) -> [ReplacementLearner.Pair] {
        let open = marked.range(of: "[")!, close = marked.range(of: "]")!
        let landed = marked.replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]", with: "")
        let start = marked.utf16.distance(from: marked.startIndex, to: open.lowerBound)
        let end = marked.utf16.distance(from: marked.startIndex, to: close.lowerBound) - 1
        return ReplacementLearner.pairs(landed: landed, final: final, dictated: start..<end, applied: applied)
    }

    @Test func fmSendBecomesFmSend() {
        #expect(pairs("[ask FM send to run]", "ask fm-send to run") == [.init(raw: "fm send", to: "fm-send")])
    }

    @Test func theMarksAtTheEndsOfTheEditedWordsAreLeftOut() {
        #expect(pairs("[use FM send, then stop]", "use fm-send, then stop") == [.init(raw: "fm send", to: "fm-send")])
    }

    @Test func aMultiWordMistakeMapsToOneName() {
        #expect(pairs("[ask leader he seem to rebase]", "ask leader-seam to rebase") == [.init(raw: "leader he seem", to: "leader-seam")])
    }

    @Test func aCaseChangeIsLearnedOnlyWhenItHasAnInnerCapitalOrASymbol() {
        #expect(pairs("[open readme.md now]", "open README.md now") == [.init(raw: "readme.md", to: "README.md")])
        #expect(pairs("[hello there]", "Hello there").isEmpty)
    }

    @Test func rewordingIsNotLearned() {
        #expect(pairs("[please fix the build]", "please repair the build").isEmpty)
        #expect(pairs("[please fix the build]", "please fix the build soon").isEmpty)
        #expect(pairs("[please fix the build]", "please fix build").isEmpty)
        #expect(pairs("[please fix the build]", "please fixed the build").isEmpty)
    }

    @Test func aOneOffEditThatOnlyContainsATokenMarkIsNotARule() {
        // Code review finding: any replacement with a dash, dot, slash or digit was learned, however unlike the heard words.
        #expect(pairs("[run the tests now]", "run pytest.ini now").isEmpty)
        #expect(pairs("[add it to the list]", "add it to-do the list").isEmpty)
        #expect(pairs("[merge main please]", "merge release/2.1 please").isEmpty)
        #expect(pairs("[merge main please]", "merge main-branch please").isEmpty)
        #expect(pairs("[ask the leader to wait]", "ask the leader-2 to wait").count == 1, "a digit joined to the same word is still near")
    }

    @Test func aChangedNumberIsAFactOfThatMessage() {
        #expect(pairs("[use port 8768]", "use port 8767").isEmpty)
    }

    @Test func anEditOutsideTheDictatedWordsIsLeftAlone() {
        #expect(pairs("typed FM send then [say hello]", "typed fm-send then say hello").isEmpty)
    }

    @Test func aWordThatSoundsNearIsLearned() {
        #expect(pairs("[ask hurt her to wait]", "ask Herdr to wait") == [.init(raw: "hurt her", to: "Herdr")])
    }

    @Test func tooLongARunIsNotAMistake() {
        #expect(pairs("[one two three four five]", "alpha beta").isEmpty)
        #expect(pairs("[one]", "a-b c-d e-f g-h i-j").isEmpty)
    }

    @Test func aCorrectionOfATableOutputCorrectsTheTablesOwnEntry() {
        // The table wrote "fm-send" for "FM send"; the owner wanted "fm-ask": the entry for the recognizer's words changes.
        let p = pairs("[ask fm-send to run]", "ask fm-ask to run", applied: [.init(raw: "fm send", to: "fm-send")])
        #expect(p == [.init(raw: "fm send", to: "fm-ask")])
    }

    @Test func noEditLearnsNothing() {
        #expect(pairs("[ask fm-send to run]", "ask fm-send to run").isEmpty)
    }

    @Test func learnedPairsGoStraightIntoTheTable() {
        var t = ReplacementTable()
        for p in pairs("[ask FM send to run]", "ask fm-send to run") { t.learn(raw: p.raw, to: p.to) }
        #expect(t.apply(to: "tell FM send now").text == "tell fm-send now")
    }
}
