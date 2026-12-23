// The result accumulator, the push-to-talk machine, and the page wire.
import Testing
import Foundation
import ConnCore
@testable import ConnDictation

@Suite("Result accumulator: the recognizer's words so far") struct AccumulatorTests {
    @Test func volatileTextGrowsThenBecomesFinal() {
        var a = ResultAccumulator()
        a.add(text: "ask", isFinal: false, start: 0, end: 0.5)
        #expect(a.snapshot() == ("", "ask"))
        a.add(text: "ask leader", isFinal: false, start: 0, end: 1.0)
        #expect(a.snapshot() == ("", "ask leader"))
        a.add(text: "ask leader-demo. ", isFinal: true, start: 0, end: 1.6)
        #expect(a.snapshot() == ("ask leader-demo.", ""))
        a.add(text: "to rebase", isFinal: false, start: 1.6, end: 2.2)
        #expect(a.snapshot() == ("ask leader-demo.", " to rebase"))
    }

    @Test func aFinalCoversTheVolatileTextBeforeIt() {
        var a = ResultAccumulator()
        a.add(text: "hello wor", isFinal: false, start: 0, end: 1.2)
        a.add(text: "hello", isFinal: true, start: 0, end: 0.8)
        #expect(a.snapshot() == ("hello", ""))
    }

    @Test func aLateVolatileResultForFinalAudioIsIgnored() {
        var a = ResultAccumulator()
        a.add(text: "one two", isFinal: true, start: 0, end: 1.5)
        a.add(text: "one", isFinal: false, start: 0, end: 0.7)
        #expect(a.snapshot() == ("one two", ""))
    }

    @Test func aNewVolatileResultReplacesTheOldOne() {
        var a = ResultAccumulator()
        a.add(text: "good", isFinal: false, start: 0, end: 1)
        a.add(text: "good morning", isFinal: false, start: 0, end: 2)
        #expect(a.snapshot().volatile == "good morning")
    }

    @Test func aFinalAtTheSameStartIsNotReplacedByALaterVolatileOne() {
        var a = ResultAccumulator()
        a.add(text: "done", isFinal: true, start: 0, end: 1)
        a.add(text: "dun", isFinal: false, start: 0, end: 1)
        #expect(a.snapshot() == ("done", ""))
    }

    @Test func settleMakesTheLastVolatileWordsFinalAndKeepsReadingOrder() {
        var a = ResultAccumulator()
        a.add(text: "second part", isFinal: true, start: 2, end: 3)
        a.add(text: "first part", isFinal: true, start: 0, end: 1)
        a.add(text: "and the tail", isFinal: false, start: 3, end: 4)
        #expect(a.settle() == "first part second part and the tail")
        #expect(a.snapshot().volatile == "")
    }

    @Test func piecesJoinWithOneSpaceAndNoSpaceBeforeAMark() {
        #expect(ResultAccumulator.join(["Hello", "world"]) == "Hello world")
        #expect(ResultAccumulator.join(["Hello ", " world"]) == "Hello world")
        #expect(ResultAccumulator.join(["Hello", ", world", "!"]) == "Hello, world!")
        #expect(ResultAccumulator.join(["see (", "this)"]) == "see (this)")
        #expect(ResultAccumulator.join(["", "only"]) == "only")
    }
}

@Suite("Push to talk and hands-free: the press machine") struct PushToTalkTests {
    private let chord: PushToTalkModifiers = [.command, .shift]
    private let tap = PushToTalk.tapSeconds

    private func down(_ t: Double, isRepeat: Bool = false) -> PushToTalkInput { .keyDown(key: "space", modifiers: chord, isRepeat: isRepeat, at: t) }
    private func up(_ t: Double) -> PushToTalkInput { .keyUp(key: "space", modifiers: chord, at: t) }
    private func escape(_ t: Double, _ mods: PushToTalkModifiers = []) -> PushToTalkInput { .keyDown(key: "escape", modifiers: mods, isRepeat: false, at: t) }

    /// A machine whose chord was tapped once: hands-free is on and the press is still starting up.
    private func handsFree() -> PushToTalk {
        var p = PushToTalk()
        _ = p.handle(down(0))
        _ = p.handle(up(0.1))
        return p
    }

    private func out(_ command: PushToTalkCommand, _ consume: Bool) -> PushToTalkOutcome { PushToTalkOutcome(command, consume: consume) }

    // MARK: tap or hold

    @Test func theTapThresholdIsOneNamedConstantAboutThreeHundredMilliseconds() {
        #expect(PushToTalk.tapSeconds == 0.3)
    }

    @Test func aHoldBeginsOnTheKeyDownAndEndsOnTheKeyUp() {
        var p = PushToTalk()
        #expect(p.handle(down(0)) == out(.begin, true))
        #expect(p.isDown)
        #expect(p.mode == .held(.chord) && p.stage == .preparing)
        #expect(p.handle(up(1.0)) == out(.end, true))
        #expect(!p.isDown)
        #expect(p.mode == .idle && p.stage == .finishing)
    }

    @Test func aTapUnderTheThresholdKeepsListeningAfterTheRelease() {
        for held in [0.0, 0.05, 0.2, tap - 0.001] {
            var p = PushToTalk()
            _ = p.handle(down(0))
            #expect(p.handle(up(held)) == out(.handsFreeOn, true), "held \(held)")
            #expect(p.mode == .handsFree && p.stage == .preparing && !p.isDown, "held \(held)")
        }
    }

    @Test func aReleaseAtTheThresholdOrLaterIsPushToTalk() {
        for held in [tap, tap + 0.001, 0.5, 30.0] {
            var p = PushToTalk()
            _ = p.handle(down(0))
            #expect(p.handle(up(held)) == out(.end, true), "held \(held)")
            #expect(p.mode == .idle && p.stage == .finishing, "held \(held)")
        }
    }

    @Test func aSecondTapStopsHandsFreeOnTheWayDownAndItsReleaseDoesNothing() {
        var p = handsFree()
        #expect(p.handle(down(5)) == out(.end, true))
        #expect(p.mode == .idle && p.stage == .finishing)
        #expect(p.handle(up(5.05)) == out(.none, true))
        #expect(!p.isDown)
        // A long second press stops it on the way down too, and the long release changes nothing.
        var q = handsFree()
        #expect(q.handle(down(5)) == out(.end, true))
        #expect(q.handle(up(9)) == out(.none, true))
        #expect(q.mode == .idle)
    }

    @Test func aTapAfterTheStopStartsAnewOnceThePressIsOver() {
        var p = handsFree()
        _ = p.handle(down(5)); _ = p.handle(up(5.05))
        _ = p.handle(.ended)
        #expect(p.mode == .idle && p.stage == .none)
        #expect(p.handle(down(8)) == out(.begin, true))
        #expect(p.handle(up(8.1)) == out(.handsFreeOn, true))
    }

    @Test func releasingAModifierFirstIsTheReleaseAndTheLaterKeyUpIsConsumed() {
        // A hold: Command goes first, so the press ends once and the space bar's key-up is consumed; the modifier change itself is not.
        var p = PushToTalk()
        _ = p.handle(down(0))
        #expect(p.handle(.flagsChanged(modifiers: [.command], at: 1.0)) == out(.end, false))
        #expect(p.handle(.keyUp(key: "space", modifiers: [.command], at: 1.1)) == out(.none, true))
        #expect(p.handle(.keyUp(key: "space", modifiers: [], at: 1.2)) == out(.none, false))
        // A tap the same way round is still a tap.
        var q = PushToTalk()
        _ = q.handle(down(0))
        #expect(q.handle(.flagsChanged(modifiers: [.shift], at: 0.1)) == out(.handsFreeOn, false))
        #expect(q.handle(.keyUp(key: "space", modifiers: [.shift], at: 0.15)) == out(.none, true))
        #expect(q.mode == .handsFree)
    }

    @Test func aMissingOrBrokenHoldTimeIsAHold() {
        for held in [nil, -1.0, Double.nan, Double.infinity] as [Double?] {
            var p = PushToTalk()
            _ = p.handle(.buttonDown)
            #expect(p.handle(.buttonUp(heldFor: held)).command == .end, "held \(String(describing: held))")
        }
    }

    // MARK: the key rules that were already there

    @Test func keyRepeatsAreSwallowedNotRestarted() {
        var p = PushToTalk()
        _ = p.handle(down(0))
        #expect(p.handle(down(0.5, isRepeat: true)) == out(.none, true))
        #expect(p.handle(down(0.6)) == out(.none, true))
        #expect(p.handle(up(1.0)).command == .end)
        // A repeat of a key that is not ours passes.
        #expect(p.handle(down(2, isRepeat: true)) == out(.none, false))
    }

    @Test func otherKeysAndChordsPassThrough() {
        var p = PushToTalk()
        #expect(p.handle(.keyDown(key: "space", modifiers: [], isRepeat: false, at: 0)) == out(.none, false))
        #expect(p.handle(.keyDown(key: "space", modifiers: [.command], isRepeat: false, at: 0)) == out(.none, false))
        #expect(p.handle(.keyDown(key: "space", modifiers: [.command, .shift, .option], isRepeat: false, at: 0)) == out(.none, false))
        #expect(p.handle(.keyDown(key: "k", modifiers: chord, isRepeat: false, at: 0)) == out(.none, false))
        #expect(p.handle(.keyUp(key: "space", modifiers: [], at: 0)) == out(.none, false))
        #expect(p.handle(.flagsChanged(modifiers: [.command], at: 0)) == out(.none, false))
        #expect(!p.isDown && p.mode == .idle && p.stage == .none)
    }

    @Test func escapeCancelsAHeldChordAndOnlyAPress() {
        var p = PushToTalk()
        #expect(p.handle(escape(0)) == out(.none, false))
        _ = p.handle(down(0))
        #expect(p.handle(escape(0.5, chord)) == out(.cancel, true))
        #expect(!p.isDown && p.mode == .idle && p.stage == .none)
        #expect(p.handle(up(0.6)) == out(.none, true))
    }

    // MARK: hands-free

    @Test func escapeCancelsHandsFreeButNotWithAModifierAndNotAHeldButton() {
        var p = handsFree()
        #expect(p.handle(escape(3, [.option])) == out(.none, false))
        #expect(p.handle(escape(3)) == out(.cancel, true))
        #expect(p.mode == .idle && p.stage == .none)
        // A press the mic button holds has its own Escape, in the page.
        var b = PushToTalk()
        _ = b.handle(.buttonDown)
        #expect(b.handle(escape(1)) == out(.none, false))
        #expect(b.mode == .held(.button))
    }

    @Test func theButtonTapGoesHandsFreeAndTheNextClickStopsIt() {
        var p = PushToTalk()
        #expect(p.handle(.buttonDown) == out(.begin, false))
        #expect(p.mode == .held(.button) && p.stage == .preparing)
        #expect(p.handle(.buttonUp(heldFor: 0.08)) == out(.handsFreeOn, false))
        #expect(p.mode == .handsFree)
        #expect(p.handle(.buttonDown) == out(.end, false))
        #expect(p.mode == .idle && p.stage == .finishing)
        #expect(p.handle(.buttonUp(heldFor: 0.05)) == out(.none, false))
        // A held button is push to talk.
        var q = PushToTalk()
        _ = q.handle(.buttonDown)
        #expect(q.handle(.buttonUp(heldFor: 0.9)) == out(.end, false))
    }

    @Test func theChordAndTheButtonShareOnePress() {
        // Hands-free by the chord, stopped by the button.
        var p = handsFree()
        #expect(p.handle(.buttonDown).command == .end)
        #expect(p.handle(.buttonUp(heldFor: 0.05)).command == .none)
        // Hands-free by the button, stopped by the chord.
        var q = PushToTalk()
        _ = q.handle(.buttonDown); _ = q.handle(.buttonUp(heldFor: 0.05))
        #expect(q.handle(down(4)).command == .end)
        #expect(q.handle(up(4.05)) == out(.none, true))
        // A press the button holds is not the chord's, and the other way round.
        var held = PushToTalk()
        _ = held.handle(.buttonDown)
        #expect(held.handle(down(1)) == out(.none, false))
        #expect(!held.isDown && held.mode == .held(.button))
        var chordHeld = PushToTalk()
        _ = chordHeld.handle(down(0))
        #expect(chordHeld.handle(.buttonDown) == out(.none, false))
        #expect(chordHeld.mode == .held(.chord))
    }

    @Test func theMenuStartsAndStopsHandsFree() {
        var p = PushToTalk()
        #expect(p.handle(.toggleHandsFree) == out(.begin, false))
        #expect(p.mode == .handsFree && p.stage == .preparing)
        #expect(p.handle(.toggleHandsFree) == out(.end, false))
        #expect(p.mode == .idle && p.stage == .finishing)
        // Not while words are being finished, and not over a press somebody holds.
        #expect(p.handle(.toggleHandsFree).command == .none)
        var held = PushToTalk()
        _ = held.handle(down(0))
        #expect(held.handle(.toggleHandsFree).command == .none)
        #expect(held.mode == .held(.chord))
    }

    @Test func thePageCanOnlyStopHandsFree() {
        var idle = PushToTalk()
        #expect(idle.handle(.stopHandsFree).command == .none)
        var held = PushToTalk()
        _ = held.handle(.buttonDown)
        #expect(held.handle(.stopHandsFree).command == .none)
        #expect(held.mode == .held(.button))
        var free = handsFree()
        #expect(free.handle(.stopHandsFree).command == .end)
        #expect(free.mode == .idle && free.stage == .finishing)
        #expect(free.handle(.stopHandsFree).command == .none)
    }

    // MARK: start-up and the recognizer becoming ready

    @Test func aTapDuringStartUpKeepsTheStartUpGoingAndTheRecognizerThenSaysListening() {
        var p = PushToTalk()
        #expect(p.handle(down(0)).command == .begin)
        // The release comes while the recognizer is still getting ready.
        #expect(p.handle(up(0.08)).command == .handsFreeOn)
        #expect(p.mode == .handsFree && p.stage == .preparing)
        #expect(p.handle(.ready) == out(.listening, false))
        #expect(p.stage == .listening && p.mode == .handsFree)
    }

    @Test func aStopBeforeTheRecognizerIsReadyEndsAndALateReadyShowsNothing() {
        var p = handsFree()
        #expect(p.stage == .preparing)
        #expect(p.handle(down(0.3)).command == .end)
        #expect(p.stage == .finishing)
        // The recognizer becomes ready just after the stop: the page must not be told it is listening again.
        #expect(p.handle(.ready) == out(.none, false))
        #expect(p.stage == .finishing && p.mode == .idle)
        _ = p.handle(.ended)
        #expect(p.stage == .none)
    }

    @Test func aStopAfterTheRecognizerIsReadyEndsAndASecondReadyShowsNothing() {
        var p = handsFree()
        #expect(p.handle(.ready).command == .listening)
        #expect(p.handle(down(6)).command == .end)
        #expect(p.handle(.ready).command == .none)
    }

    @Test func twoQuickTapsStartAndStopWithoutWaitingForTheRecognizer() {
        var p = PushToTalk()
        var commands: [PushToTalkCommand] = []
        for input in [down(0), up(0.05), down(0.25), up(0.3)] { commands.append(p.handle(input).command) }
        #expect(commands == [.begin, .handsFreeOn, .end, .none])
        #expect(p.mode == .idle && p.stage == .finishing)
    }

    @Test func aHeldPressLetGoBeforeTheRecognizerIsReadyStillEnds() {
        var p = PushToTalk()
        _ = p.handle(down(0))
        #expect(p.handle(up(1.0)).command == .end)
        #expect(p.handle(.ready).command == .none)
    }

    @Test func readyOnlyCountsWhileThePressIsStartingUp() {
        var p = PushToTalk()
        #expect(p.handle(.ready).command == .none)
        _ = p.handle(.buttonDown)
        #expect(p.handle(.ready).command == .listening)
        #expect(p.handle(.ready).command == .none)
    }

    @Test func nothingStartsWhileWordsAreBeingFinishedAndEverythingDoesOnceItIsOver() {
        var p = handsFree()
        _ = p.handle(down(1)); _ = p.handle(up(1.05))
        #expect(p.stage == .finishing)
        #expect(p.handle(down(2)) == out(.none, false))
        #expect(p.handle(.buttonDown).command == .none)
        #expect(p.handle(.toggleHandsFree).command == .none)
        #expect(p.mode == .idle && p.stage == .finishing)
        _ = p.handle(.ended)
        #expect(p.handle(.buttonDown).command == .begin)
    }

    @Test func aBeginTheAppRefusedIsUndoneByEndedAndTheKeyStillBehaves() {
        var p = PushToTalk()
        #expect(p.handle(down(0)).command == .begin)
        _ = p.handle(.ended)
        #expect(p.mode == .idle && p.stage == .none)
        // The key is still down: its release is the chord's (consumed) and does nothing; the next chord begins.
        #expect(p.handle(up(0.4)) == out(.none, true))
        #expect(p.handle(down(1)).command == .begin)
    }

    // MARK: the automatic stops

    @Test func theAppGoingInactiveCancelsAHeldPressAndStopsHandsFreeKeepingItsWords() {
        var held = PushToTalk()
        _ = held.handle(down(0))
        #expect(held.handle(.appInactive).command == .cancel)
        #expect(!held.isDown && held.mode == .idle && held.stage == .none)
        // No key-up will come for what was held while the app was away; the one that does come later is not consumed.
        #expect(held.handle(up(9)) == out(.none, false))
        var free = handsFree()
        #expect(free.handle(.appInactive).command == .end)
        #expect(free.mode == .idle && free.stage == .finishing)
        var quiet = PushToTalk()
        #expect(quiet.handle(.appInactive).command == .none)
    }

    @Test func theTimeLimitCancelsAHeldPressAndStopsHandsFreeKeepingItsWords() {
        var held = PushToTalk()
        _ = held.handle(down(0))
        #expect(held.handle(.timeLimit).command == .cancel)
        #expect(held.isDown, "the key may still be down; its key-up is the chord's")
        #expect(held.handle(up(130)) == out(.none, true))
        var button = PushToTalk()
        _ = button.handle(.buttonDown)
        #expect(button.handle(.timeLimit).command == .cancel)
        var free = handsFree()
        #expect(free.handle(.timeLimit).command == .end)
        #expect(free.stage == .finishing)
        // A stop that was already asked for is not turned into a cancel by the limit: its words are being finished (a finish that never ends is the controller's to give up on).
        #expect(free.handle(.timeLimit).command == .none)
        #expect(free.stage == .finishing)
        var quiet = PushToTalk()
        #expect(quiet.handle(.timeLimit).command == .none)
    }

    @Test func anAutomaticStopNeverThrowsAwayWordsThatAreAlreadyBeingFinished() {
        // Tap to stop hands-free, and the app goes to the background (or the limit passes) before the recognizer has finished: the words still land.
        for input in [PushToTalkInput.appInactive, .timeLimit] {
            var p = handsFree()
            #expect(p.handle(down(5)).command == .end)
            #expect(p.handle(input).command == .none, "\(input)")
            #expect(p.stage == .finishing && p.mode == .idle, "\(input)")
            // A held press let go and being finished is the same.
            var held = PushToTalk()
            _ = held.handle(down(0)); _ = held.handle(up(2))
            #expect(held.handle(input).command == .none, "held \(input)")
            #expect(held.stage == .finishing)
        }
    }

    @Test func aPressThatEndsByItselfLeavesNoModeBehind() {
        var p = handsFree()
        _ = p.handle(.ended)
        #expect(p.mode == .idle && p.stage == .none)
        // The next tap is a start again, not a stop.
        #expect(p.handle(down(20)).command == .begin)
    }

    @Test func theChordIsAnAppChordUnderTheKeyRule() {
        var mods: KeyModifiers = []
        if PushToTalk.chordModifiers.contains(.command) { mods.insert(.command) }
        if PushToTalk.chordModifiers.contains(.shift) { mods.insert(.shift) }
        #expect(KeyRule.route(KeyChord(PushToTalk.chordKey, mods)) == .app)
        #expect(KeyRule.isAppChord(mods))
        #expect(PushToTalk.chordModifiers.contains(.command))
    }
}

@Suite("Dictation wire: what a page may say and what Conn tells it") struct WireTests {
    @Test func theListedMessagesDecode() {
        #expect(DictationPageMessage.decode(["type": "hello"]) == .hello)
        #expect(DictationPageMessage.decode(["type": "start"]) == .start)
        #expect(DictationPageMessage.decode(["type": "stop"]) == .stop(heldFor: nil))
        #expect(DictationPageMessage.decode(["type": "stop", "held": 120]) == .stop(heldFor: 0.12))
        #expect(DictationPageMessage.decode(["type": "stop", "held": 0]) == .stop(heldFor: 0))
        #expect(DictationPageMessage.decode(["type": "finish"]) == .finish)
        #expect(DictationPageMessage.decode(["type": "cancel"]) == .cancel)
        #expect(DictationPageMessage.decode(["type": "lang", "lang": "vi"]) == .language(.vietnamese))
        #expect(DictationPageMessage.decode(["type": "names", "names": ["a", "b", 3]]) == .names(["a", "b"]))
    }

    @Test func aHoldTimeThatIsNotAPlainSmallNumberIsNoHoldTime() {
        // The page is outside Conn's trust: a time that is negative, huge, not finite or not a number says nothing, and nothing is a hold.
        for bad in [-5, 3_600_001, 1e12] as [Double] { #expect(DictationPageMessage.decode(["type": "stop", "held": bad]) == .stop(heldFor: nil), "\(bad)") }
        #expect(DictationPageMessage.decode(["type": "stop", "held": Double.nan]) == .stop(heldFor: nil))
        #expect(DictationPageMessage.decode(["type": "stop", "held": Double.infinity]) == .stop(heldFor: nil))
        #expect(DictationPageMessage.decode(["type": "stop", "held": "120"]) == .stop(heldFor: nil))
        #expect(DictationPageMessage.decode(["type": "stop", "held": 3_600_000]) == .stop(heldFor: 3600))
    }

    @Test func settleCarriesBothTextsAndTheDictatedRange() {
        let m = DictationPageMessage.decode(["type": "settle", "landed": "ask FM send", "final": "ask fm-send", "start": 4, "end": 11, "cleaned": true, "edited": true])
        #expect(m == .settle(landed: "ask FM send", final: "ask fm-send", start: 4, end: 11, cleaned: true, edited: true))
        // Without the page's word that a person edited, nothing is taken as an edit.
        let bare = DictationPageMessage.decode(["type": "settle", "landed": "a", "final": "b", "start": 0, "end": 1])
        #expect(bare == .settle(landed: "a", final: "b", start: 0, end: 1, cleaned: false, edited: false))
    }

    @Test func aMalformedOrUnknownMessageIsRefused() {
        #expect(DictationPageMessage.decode(nil) == nil)
        #expect(DictationPageMessage.decode("start") == nil)
        #expect(DictationPageMessage.decode(["type": "open-file", "path": "/etc/hosts"]) == nil)
        #expect(DictationPageMessage.decode(["type": "lang", "lang": "fr"]) == nil)
        #expect(DictationPageMessage.decode(["type": "names"]) == nil)
        #expect(DictationPageMessage.decode(["type": "settle", "landed": "a", "final": "b", "start": 5, "end": 2]) == nil)
        #expect(DictationPageMessage.decode(["type": "settle", "landed": "ab", "final": "b", "start": 0, "end": 9]) == nil)
        #expect(DictationPageMessage.decode(["type": "settle", "landed": String(repeating: "x", count: 20_001), "final": "b", "start": 0, "end": 1]) == nil)
        #expect(DictationPageMessage.decode(["type": "settle", "landed": "a", "final": "b"]) == nil)
    }

    @Test func theNamesAreCapped() {
        let many = (0..<500).map { "n\($0)" }
        guard case let .names(list)? = DictationPageMessage.decode(["type": "names", "names": many]) else { Issue.record("not names"); return }
        #expect(list.count == DictationPageMessage.maxNames)
        guard case let .names(long)? = DictationPageMessage.decode(["type": "names", "names": [String(repeating: "z", count: 500)]]) else { Issue.record("not names"); return }
        #expect(long[0].count == DictationNames.maxLength * 2)
    }

    @Test func eventsEncodeToPlainDictionaries() {
        let e = DictationPageEvent.proposal(pass: "apple", title: "Apple", cleaned: "run ./run.sh", diff: [DiffSegment(.keep, "run"), DiffSegment(.add, "./run.sh")]).json
        #expect(e["e"] as? String == "proposal")
        #expect((e["diff"] as? [[String: String]])?.last == ["op": "add", "text": "./run.sh"])
        #expect(DictationPageEvent.state(.listening, note: nil, warn: false).json["s"] as? String == "listening")
        #expect(DictationPageEvent.state(.listening, note: nil, warn: false).json["hands"] as? Bool == false)
        #expect(DictationPageEvent.state(.listening, note: nil, warn: false, handsFree: true).json["hands"] as? Bool == true)
        #expect(DictationPageEvent.state(.idle, note: "Nothing heard", warn: false).json["note"] as? String == "Nothing heard")
        #expect(DictationPageEvent.text(settled: "a", live: " b").json["live"] as? String == " b")
        #expect(DictationPageEvent.config(language: .english, chord: "x").json["lang"] as? String == "en")
        #expect(DictationPageEvent.config(language: .english, chord: "x").json["synthetic"] as? Bool == false)
        #expect(DictationPageEvent.config(language: .english, chord: "x", synthetic: true).json["synthetic"] as? Bool == true)
        #expect(DictationPageEvent.done(text: "t").json["text"] as? String == "t")
        #expect(DictationPageEvent.done(text: "t", press: 7).json["press"] as? Int == 7)
        #expect(DictationPageEvent.proposal(pass: "a", title: "A", cleaned: "c", diff: [], press: 3).json["press"] as? Int == 3)
        #expect(DictationPageEvent.note("n", warn: true).json["warn"] as? Bool == true)
    }
}
