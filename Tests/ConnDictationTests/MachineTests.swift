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

@Suite("The right Command key alone: the gate and the machine") struct LoneKeyTests {
    private let wait = LoneKeyGate.waitSeconds
    private let tap = PushToTalk.tapSeconds
    private func out(_ command: PushToTalkCommand, _ consume: Bool = false) -> PushToTalkOutcome { PushToTalkOutcome(command, consume: consume) }

    /// A machine with the right Command key chosen, driven by a gate the way the controller drives it: every input with its own time, a tick when the wait is over.
    private struct Rig {
        var gate = LoneKeyGate()
        var machine: PushToTalk = { var m = PushToTalk(); m.key = .rightCommand; return m }()
        var commands: [PushToTalkCommand] = []
        mutating func apply(_ events: [LoneKeyEvent]) {
            for e in events {
                switch e {
                case .down(let at): commands.append(machine.handle(.loneKeyDown(at: at)).command)
                case .up(let at): commands.append(machine.handle(.loneKeyUp(at: at)).command)
                case .interrupted: commands.append(machine.handle(.loneKeyInterrupted).command)
                }
            }
        }
        mutating func down(_ t: Double) { apply(gate.keyDown(at: t)) }
        mutating func up(_ t: Double) { apply(gate.keyUp(at: t)) }
        mutating func other(_ t: Double) { apply(gate.otherInput(at: t)) }
        mutating func tick(_ t: Double) { apply(gate.tick(at: t)) }
    }

    // MARK: the gate

    @Test func theWaitIsShorterThanTheTapEdge() {
        #expect(LoneKeyGate.waitSeconds == 0.25)
        #expect(LoneKeyGate.waitSeconds < PushToTalk.tapSeconds, "a hold is never a tap because of the wait")
    }

    @Test func aKeyAloneForTheWholeWaitIsBelievedAtItsRealDownTime() {
        var g = LoneKeyGate()
        #expect(g.keyDown(at: 10) == [])
        #expect(g.deadline == 10 + wait && g.isWaiting)
        #expect(g.tick(at: 10 + wait - 0.001) == [], "not yet")
        #expect(g.tick(at: 10 + wait) == [.down(at: 10)])
        #expect(g.deadline == nil && !g.isWaiting)
        #expect(g.tick(at: 11) == [], "believed once")
        #expect(g.keyUp(at: 12) == [.up(at: 12)])
    }

    @Test func aKeyThatGoesUpInsideTheWaitWithNothingElseIsATapReportedWhole() {
        for held in [0.0, 0.05, wait - 0.001, wait, wait + 0.001] {
            var g = LoneKeyGate()
            _ = g.keyDown(at: 5)
            #expect(g.keyUp(at: 5 + held) == [.down(at: 5), .up(at: 5 + held)], "held \(held)")
            #expect(!g.isWaiting)
        }
    }

    @Test func anyOtherInputInsideTheWaitMakesTheKeyAShortcutAndTheGateSaysNothing() {
        for hold in [0.05, wait - 0.001] {
            var g = LoneKeyGate()
            _ = g.keyDown(at: 0)
            #expect(g.otherInput(at: hold) == [])       // Cmd+C, Cmd+L, a Cmd-click, Cmd+Shift
            #expect(g.tick(at: 5) == [], "the wait ending later changes nothing")
            #expect(g.keyUp(at: 6) == [])
            // and the next press is judged on its own
            #expect(g.keyDown(at: 7) == [])
            #expect(g.tick(at: 7 + wait) == [.down(at: 7)])
        }
    }

    @Test func anotherInputAfterTheKeyWasBelievedTakesThePressBack() {
        var g = LoneKeyGate()
        _ = g.keyDown(at: 0)
        _ = g.tick(at: wait)
        #expect(g.otherInput(at: 0.4) == [.interrupted])
        #expect(g.otherInput(at: 0.5) == [], "once")
        #expect(g.keyUp(at: 1) == [], "the key's release is part of the shortcut")
    }

    @Test func inputWithNoKeyDownIsNothing() {
        var g = LoneKeyGate()
        #expect(g.otherInput(at: 1) == [] && g.keyUp(at: 2) == [] && g.tick(at: 3) == [])
        _ = g.keyDown(at: 4)
        #expect(g.keyDown(at: 4.1) == [], "a second down while one is being judged is ignored")
        g.reset()
        #expect(!g.isWaiting)
    }

    // MARK: the machine with the key

    @Test func aTapOfTheKeyKeepsListeningAndTheNextTapStopsIt() {
        var r = Rig()
        r.down(0); r.up(0.1)
        #expect(r.commands == [.begin, .handsFreeOn])
        #expect(r.machine.mode == .handsFree)
        r.commands = []
        r.down(5); r.up(5.08)
        #expect(r.commands == [.end, .none], "the tap that stops acts on the way down; its release does nothing")
        #expect(r.machine.mode == .idle && r.machine.stage == .finishing)
    }

    @Test func aHoldIsPushToTalkWithTheKeysOwnLength() {
        var r = Rig()
        r.down(0)
        r.tick(wait)
        #expect(r.commands == [.begin])
        #expect(r.machine.mode == .held(.loneKey) && r.machine.stage == .preparing)
        r.up(1.5)
        #expect(r.commands == [.begin, .end])
        #expect(r.machine.mode == .idle && r.machine.stage == .finishing)
    }

    @Test func theEdgeOfATapIsTheMachinesAndTheWaitMovesNothing() {
        // Up at 249 ms and at 251 ms with no tick in between: both are taps (under 300 ms), as the chord's are.
        for held in [0.249, 0.251, tap - 0.001] {
            var r = Rig()
            r.down(0); r.up(held)
            #expect(r.commands == [.begin, .handsFreeOn], "held \(held)")
        }
        // With the tick at 250 ms before an up at 251 ms the answer is the same: the machine times the key from its real down.
        var r = Rig()
        r.down(0); r.tick(wait); r.up(0.251)
        #expect(r.commands == [.begin, .handsFreeOn])
        // At 300 ms it is a hold.
        var h = Rig()
        h.down(0); h.tick(wait); h.up(tap)
        #expect(h.commands == [.begin, .end])
    }

    @Test func aShortcutWithTheKeyNeverStartsAPress() {
        var r = Rig()
        r.down(0); r.other(0.05); r.tick(0.3); r.up(0.4)            // Cmd+C
        #expect(r.commands.isEmpty && r.machine.mode == .idle && r.machine.stage == .none)
        r.down(1); r.other(1.2); r.up(1.3)                           // Cmd+L, a Cmd-click
        #expect(r.commands.isEmpty && r.machine.mode == .idle)
    }

    @Test func aPressThatEndedWhileTheKeyWasStillDownDoesNotSwallowTheNextTap() {
        // The page cancels the press right after it began (a read-only box) while the key is down; then another key comes. The gate calls the key a shortcut and never reports its release.
        var r = Rig()
        r.down(0); r.tick(wait)
        #expect(r.commands == [.begin])
        _ = r.machine.handle(.ended)
        r.other(0.4); r.up(0.6)
        r.commands = []
        r.down(5); r.up(5.08)
        #expect(r.commands == [.begin, .handsFreeOn], "the next tap starts a press")
        // The same after the tap that stops hands-free: it acts on the way down, and a key typed under it leaves no release to clear it.
        var h = Rig()
        h.down(0); h.up(0.1)
        h.down(5); h.tick(5 + wait)
        _ = h.machine.handle(.ended)                         // the words were finished
        h.other(5.4); h.up(5.6)
        h.commands = []
        h.down(9); h.up(9.08)
        #expect(h.commands == [.begin, .handsFreeOn], "the next tap starts a press")
    }

    @Test func anotherKeyAfterTheHoldBeganCancelsItAndPassesTheKeyOn() {
        var r = Rig()
        r.down(0); r.tick(wait)
        r.other(0.4)
        #expect(r.commands == [.begin, .cancel])
        #expect(r.machine.mode == .idle && r.machine.stage == .none)
        r.up(0.6)
        #expect(r.commands == [.begin, .cancel], "the key's release is the shortcut's")
        // The keys of a shortcut are never taken.
        var m = PushToTalk(); m.key = .rightCommand
        _ = m.handle(.loneKeyDown(at: 0))
        #expect(m.handle(.loneKeyInterrupted) == out(.cancel, false))
    }

    @Test func handsFreeIsNotCancelledByOtherKeysAndEscapeStillCancelsIt() {
        var r = Rig()
        r.down(0); r.up(0.1)
        r.commands = []
        // Typing elsewhere while it listens changes nothing (the gate is idle, and the machine ignores a stray interruption).
        r.other(2)
        #expect(r.commands.isEmpty && r.machine.mode == .handsFree)
        #expect(r.machine.handle(.loneKeyInterrupted) == out(.none, false))
        #expect(r.machine.handle(.keyDown(key: "escape", modifiers: [], isRepeat: false, at: 3)) == out(.cancel, true))
        #expect(r.machine.mode == .idle && r.machine.stage == .none)
    }

    @Test func theChordIsOffWhileTheKeyIsChosenAndTheKeyIsOffWhileTheChordIs() {
        var r = Rig()
        let chordDown = PushToTalkInput.keyDown(key: "space", modifiers: [.command, .shift], isRepeat: false, at: 0)
        #expect(r.machine.handle(chordDown) == out(.none, false), "the chord passes through to the system")
        #expect(r.machine.mode == .idle && !r.machine.isDown)
        #expect(r.machine.handle(.keyUp(key: "space", modifiers: [.command, .shift], at: 1)) == out(.none, false))
        // And the other way round.
        var chord = PushToTalk()
        #expect(chord.key == .chord)
        #expect(chord.handle(.loneKeyDown(at: 0)) == out(.none, false))
        #expect(chord.handle(.loneKeyUp(at: 0.1)) == out(.none, false))
        #expect(chord.handle(.loneKeyInterrupted) == out(.none, false))
        #expect(chord.mode == .idle)
        #expect(chord.handle(chordDown) == out(.begin, true), "the chord works as before")
    }

    @Test func aReleaseWithNoKnownDownIsIgnoredAndTheAppGoingAwayClearsTheKey() {
        var m = PushToTalk(); m.key = .rightCommand
        #expect(m.handle(.loneKeyUp(at: 1)) == out(.none, false))
        _ = m.handle(.loneKeyDown(at: 2))
        #expect(m.handle(.appInactive) == out(.cancel, false))
        #expect(m.handle(.loneKeyUp(at: 3)) == out(.none, false), "no stale key-up ends a later press")
        #expect(m.mode == .idle && m.stage == .none)
    }

    @Test func wordsBeingFinishedKeepTheMicrophoneAndTheKeyIsNotOursUntilItIsOver() {
        var m = PushToTalk(); m.key = .rightCommand
        _ = m.handle(.loneKeyDown(at: 0)); _ = m.handle(.loneKeyUp(at: 0.5))     // a hold, ended: stage is finishing
        #expect(m.stage == .finishing)
        #expect(m.handle(.loneKeyDown(at: 1)) == out(.none, false))
        _ = m.handle(.ended)
        #expect(m.handle(.loneKeyDown(at: 2)) == out(.begin, false))
    }

    @Test func theKeysLabelsAreWhatThePagesAndTheMenuSay() {
        #expect(DictationKey.chord.label == PushToTalk.chordLabel)
        #expect(DictationKey.rightCommand.label == "Right \u{2318}")
        #expect(DictationKey.chord.menuName == "Command+Shift+Space" && DictationKey.rightCommand.menuName == "Right Command key alone")
        #expect(DictationKey(rawValue: "rightCommand") == .rightCommand && DictationKey(rawValue: "nonsense") == nil)
        #expect(DictationKey.allCases == [.chord, .rightCommand])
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

    @Test func theBoxReadinessAndTheSettingsButtonDecode() {
        #expect(DictationPageMessage.decode(["type": "target", "on": true]) == .target(true))
        #expect(DictationPageMessage.decode(["type": "target", "on": false]) == .target(false))
        #expect(DictationPageMessage.decode(["type": "openSettings"]) == .openSettings)
        // The page is outside Conn's trust: a readiness that is not a plain Bool says nothing, and a settings request carries no argument Conn would read.
        #expect(DictationPageMessage.decode(["type": "target"]) == nil)
        #expect(DictationPageMessage.decode(["type": "target", "on": "yes"]) == nil)
        #expect(DictationPageMessage.decode(["type": "openSettings", "url": "file:///etc/hosts"]) == .openSettings)
    }

    @Test func aNoteForADeniedMicrophoneAsksThePageForItsSettingsButton() {
        let plain = DictationPageEvent.state(.idle, note: "n", warn: true).json
        #expect(plain["settings"] == nil)
        let denied = DictationPageEvent.state(.idle, note: "Conn cannot use the microphone.", warn: true, settings: true).json
        #expect(denied["settings"] as? Bool == true)
        #expect(denied["note"] as? String == "Conn cannot use the microphone.")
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
