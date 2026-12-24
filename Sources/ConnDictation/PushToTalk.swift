// How a press starts and stops: one pure machine for the chord, the mic button and the Dictation menu (README "Dictation in the reader's message box").
//
// Two ways to talk. **Push to talk:** hold Cmd+Shift+Space (or hold the mic button) and let go to stop. **Hands-free:** tap the chord (or click the button) and it keeps
// listening after the tap; the next tap stops it. A press that goes up in under `tapSeconds` is a tap, one held that long or longer is a hold, and a hold that has no honest
// length (a lost pointer, a missing number) counts as a hold, which is what a press did before hands-free existed.
//
// A menu shortcut fires once on the key going down, so a held or tapped chord is read by a key monitor that feeds this machine the events it sees, with their timestamps.
// The mic button lives in a web page: the page measures how long the button was down and Conn feeds the machine that. The machine returns what to do (`command`) and
// whether a key event is consumed; the app only carries the command out. It has no clock, no window and no microphone, so every race is a test.
//
// The chord carries Command, as Conn's key rule asks of every app chord (README "Keyboard ownership").
//
// A second key can stand in for the chord (the owner's call I4): the right Command key alone. A modifier key is also the first half of every shortcut, so it is believed only after it
// has been down for `LoneKeyGate.waitSeconds` with no other key or click (the gate is its own pure type); it then feeds this machine with the key's own down and up times, so tap and hold
// keep one rule. One key at a time: the chord does nothing while the lone key is chosen, and the lone key does nothing while the chord is.
import Foundation

public struct PushToTalkModifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let command = PushToTalkModifiers(rawValue: 1)
    public static let shift = PushToTalkModifiers(rawValue: 2)
    public static let option = PushToTalkModifiers(rawValue: 4)
    public static let control = PushToTalkModifiers(rawValue: 8)
}

public enum PushToTalkSource: Equatable, Sendable {
    case chord
    case button
    /// The right Command key alone (`DictationKey.rightCommand`).
    case loneKey
}

/// Which key starts a press from the keyboard. One at a time; the chord is the default.
public enum DictationKey: String, CaseIterable, Sendable {
    case chord
    case rightCommand

    /// What a page and the menu call the key.
    public var label: String {
        switch self {
        case .chord: return PushToTalk.chordLabel
        case .rightCommand: return "Right \u{2318}"
        }
    }

    /// The choice as the Dictation menu says it.
    public var menuName: String {
        switch self {
        case .chord: return "Command+Shift+Space"
        case .rightCommand: return "Right Command key alone"
        }
    }
}

/// What the person is doing with the press.
public enum PushToTalkMode: Equatable, Sendable {
    case idle
    /// The chord or the button is down: the press ends when it goes up, unless it was a tap.
    case held(PushToTalkSource)
    /// Listening goes on with nothing held, until a tap, a click, the menu or Escape stops it.
    case handsFree
}

/// What the press itself is doing (the recognizer's progress), as far as the machine needs it.
public enum PushToTalkStage: Equatable, Sendable {
    /// No press.
    case none
    /// Begun; the recognizer is getting ready (audio is already being kept).
    case preparing
    case listening
    /// A stop was asked for: the words are being finished. Nothing starts again until the press is over.
    case finishing
}

public enum PushToTalkInput: Equatable, Sendable {
    /// `key` is the key's character without modifiers, lowercased ("space" for the space bar, "escape" for Esc). `at` is the event's own time in seconds (`NSEvent.timestamp`).
    case keyDown(key: String, modifiers: PushToTalkModifiers, isRepeat: Bool, at: TimeInterval)
    case keyUp(key: String, modifiers: PushToTalkModifiers, at: TimeInterval)
    case flagsChanged(modifiers: PushToTalkModifiers, at: TimeInterval)
    /// The right Command key, believed by the gate to be meant for dictation, went down (at the time it really went down) and up. Only read while `key` is `.rightCommand`.
    case loneKeyDown(at: TimeInterval)
    case loneKeyUp(at: TimeInterval)
    /// Another key, a click or another modifier came while the lone key was held after the gate believed it: it was the start of a shortcut after all.
    case loneKeyInterrupted
    /// The mic button (or its key) went down on the page.
    case buttonDown
    /// It went up. `heldFor` is how long it was down, in seconds, as the page measured it; nil when the page cannot say (a lost pointer), which counts as a hold.
    case buttonUp(heldFor: TimeInterval?)
    /// The Dictation menu: switch hands-free on, or off when it is on.
    case toggleHandsFree
    /// The page asked to stop hands-free and keep its words (Enter or Send in the box while it is on).
    case stopHandsFree
    /// The recognizer is listening.
    case ready
    /// The app is no longer the active app: no key-up or pointer-up will come for anything held.
    case appInactive
    /// The press has run as long as one may.
    case timeLimit
    /// The press is over, by whatever route: its words landed, it failed, it was cancelled, its page went away, or a begin was refused.
    case ended
}

public enum PushToTalkCommand: Equatable, Sendable {
    case none
    /// Start a press (hands-free when `mode` is `handsFree`).
    case begin
    /// A tap let the press go on: tell the page it is hands-free now.
    case handsFreeOn
    /// The recognizer is listening: tell the page (not sent once a stop was asked for).
    case listening
    /// Stop listening and use what was heard.
    case end
    /// Stop listening and throw it away.
    case cancel
}

public struct PushToTalkOutcome: Equatable, Sendable {
    public var command: PushToTalkCommand
    /// For a key event: true keeps it from the app (a nil from the monitor); false lets it pass on.
    public var consume: Bool
    public init(_ command: PushToTalkCommand, consume: Bool) { self.command = command; self.consume = consume }
}

public struct PushToTalk: Sendable {
    public static let chordKey = "space"
    public static let chordModifiers: PushToTalkModifiers = [.command, .shift]
    /// What the menu and the page call it.
    public static let chordLabel = "\u{2318}\u{21E7}Space"
    /// A chord or a button that goes up in under this many seconds is a tap (hands-free on or off); held this long or longer it is push to talk. The one place the number lives.
    public static let tapSeconds: TimeInterval = 0.3

    /// Which key the keyboard half of the machine listens to. Set by the controller (it cancels a press first); the chord's rules and the lone key's never run together.
    public var key = DictationKey.chord
    public private(set) var mode = PushToTalkMode.idle
    public private(set) var stage = PushToTalkStage.none
    /// The chord's space bar is down, as far as the machine has seen.
    public private(set) var isDown = false
    private var downAt: TimeInterval = 0
    /// The chord's space bar goes up after the press ended by a modifier or Escape: that key-up is still the chord's, so it is consumed.
    private var swallowKeyUp = false
    /// The lone key is down, as far as the machine has been told, and since when.
    private var loneDown = false
    private var loneDownAt: TimeInterval = 0

    public init() {}

    private static let pass = PushToTalkOutcome(.none, consume: false)
    private static let swallow = PushToTalkOutcome(.none, consume: true)

    public mutating func handle(_ input: PushToTalkInput) -> PushToTalkOutcome {
        switch input {
        case let .keyDown(key, modifiers, isRepeat, at):
            if self.key == .chord, key == Self.chordKey, modifiers == Self.chordModifiers {
                if isRepeat { return isDown || swallowKeyUp ? Self.swallow : Self.pass }
                if isDown { return Self.swallow }
                switch mode {
                case .idle:
                    // Words are still being finished: the chord is not ours until that press is over.
                    guard stage == .none else { return Self.pass }
                    isDown = true; downAt = at; swallowKeyUp = false
                    mode = .held(.chord); stage = .preparing
                    return PushToTalkOutcome(.begin, consume: true)
                case .handsFree:
                    // The tap that stops hands-free acts on the way down; its release does nothing.
                    isDown = true; downAt = at; swallowKeyUp = false
                    return stopHandsFree(consume: true)
                case .held:
                    // The mic button holds the press: not ours.
                    return Self.pass
                }
            }
            if key == "escape" {
                if isDown, mode == .held(.chord), modifiers.isEmpty || modifiers == Self.chordModifiers { isDown = false; swallowKeyUp = true; return cancel(consume: true) }
                if mode == .handsFree, modifiers.isEmpty { return cancel(consume: true) }
            }
            return Self.pass
        case let .keyUp(key, _, at):
            guard self.key == .chord, key == Self.chordKey else { return Self.pass }
            if isDown { isDown = false; return release(.chord, heldFor: at - downAt, consume: true) }
            if swallowKeyUp { swallowKeyUp = false; return Self.swallow }
            return Self.pass
        case let .flagsChanged(modifiers, at):
            // A modifier let go before the space bar is the release; the space bar's own key-up that follows is consumed. The modifier change itself is never consumed.
            if self.key == .chord, isDown, !modifiers.isSuperset(of: Self.chordModifiers) {
                isDown = false; swallowKeyUp = true
                return release(.chord, heldFor: at - downAt, consume: false)
            }
            return Self.pass
        case let .loneKeyDown(at):
            guard key == .rightCommand, !loneDown else { return Self.pass }
            switch mode {
            case .idle:
                // Words are still being finished: the key is not ours until that press is over.
                guard stage == .none else { return Self.pass }
                loneDown = true; loneDownAt = at
                mode = .held(.loneKey); stage = .preparing
                return PushToTalkOutcome(.begin, consume: false)
            case .handsFree:
                // The tap that stops hands-free acts on the way down; its release does nothing.
                loneDown = true; loneDownAt = at
                return stopHandsFree(consume: false)
            case .held:
                return Self.pass
            }
        case let .loneKeyUp(at):
            guard key == .rightCommand, loneDown else { return Self.pass }
            loneDown = false
            return release(.loneKey, heldFor: at - loneDownAt, consume: false)
        case .loneKeyInterrupted:
            guard key == .rightCommand else { return Self.pass }
            // The gate calls the key a shortcut from here and never reports its release, so nothing else will clear this: a press that ended while the key was down (the page took it back) would otherwise leave
            // the next tap ignored.
            loneDown = false
            // Only a press this key holds is taken back; hands-free is on until a tap, a click, the menu or Escape, whatever else is typed meanwhile.
            guard mode == .held(.loneKey) else { return Self.pass }
            return cancel(consume: false)
        case .buttonDown:
            switch mode {
            case .idle:
                guard stage == .none else { return Self.pass }
                mode = .held(.button); stage = .preparing
                return PushToTalkOutcome(.begin, consume: false)
            case .handsFree: return stopHandsFree(consume: false)
            case .held: return Self.pass
            }
        case let .buttonUp(heldFor):
            return release(.button, heldFor: heldFor, consume: false)
        case .toggleHandsFree:
            switch mode {
            case .idle:
                guard stage == .none else { return Self.pass }
                mode = .handsFree; stage = .preparing
                return PushToTalkOutcome(.begin, consume: false)
            case .handsFree: return stopHandsFree(consume: false)
            case .held: return Self.pass
            }
        case .stopHandsFree:
            return mode == .handsFree ? stopHandsFree(consume: false) : Self.pass
        case .ready:
            guard stage == .preparing else { return Self.pass }
            stage = .listening
            return PushToTalkOutcome(.listening, consume: false)
        case .appInactive:
            isDown = false; swallowKeyUp = false; loneDown = false
            return automaticStop()
        case .timeLimit:
            return automaticStop()
        case .ended:
            mode = .idle; stage = .none
            return Self.pass
        }
    }

    /// The chord or the button went up. Only the source that holds the press can end or latch it; anything else (the up of a tap that just stopped hands-free) does nothing.
    private mutating func release(_ source: PushToTalkSource, heldFor: TimeInterval?, consume: Bool) -> PushToTalkOutcome {
        guard mode == .held(source) else { return PushToTalkOutcome(.none, consume: consume) }
        if let held = heldFor, held >= 0, held < Self.tapSeconds {
            mode = .handsFree
            return PushToTalkOutcome(.handsFreeOn, consume: consume)
        }
        mode = .idle; stage = .finishing
        return PushToTalkOutcome(.end, consume: consume)
    }

    private mutating func stopHandsFree(consume: Bool) -> PushToTalkOutcome {
        mode = .idle; stage = .finishing
        return PushToTalkOutcome(.end, consume: consume)
    }

    private mutating func cancel(consume: Bool) -> PushToTalkOutcome {
        mode = .idle; stage = .none
        return PushToTalkOutcome(.cancel, consume: consume)
    }

    /// The app went inactive or the limit passed. Hands-free keeps the words it has (up to two minutes of speech is not thrown away for the app losing the keyboard); a held press has
    /// no one holding it any more and is cancelled, as it always was. A press whose stop was already asked for is left alone: its words are being finished, and throwing them away
    /// because the app went to the background a moment after a tap would lose what the tap was meant to keep. A finish that never ends is the controller's to give up on (`DictationController.finishGraceSeconds`).
    private mutating func automaticStop() -> PushToTalkOutcome {
        switch mode {
        case .handsFree: return stopHandsFree(consume: false)
        case .held: return cancel(consume: false)
        case .idle: return Self.pass
        }
    }
}
