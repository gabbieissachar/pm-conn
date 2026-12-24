// What the bar says about a message at each step after Send (a port of `describeSend` and `makeCommandAsk`, `undosend.js`): in the Undo window,
// on its way, and after the route answered, from what the reader read in the session's log. The wording is the page's, where it means the same
// ("this page" is "this app"). Foundation only: macOS and iOS.
import Foundation

/// The record of a message that left: when, to whom, what the agent was doing and what the reader found in the log.
public struct SentRecord: Equatable, Sendable {
    public var at: Double
    public var label: String
    /// What Herdr said the agent was doing when the message went in (`working` means Claude Code may keep it as a queued message).
    public var agent: String?
    /// The reader's finding in the log: `delivered`, `queued`, `answered_dialog`, or nil when it could not read it.
    public var delivered: String?
    /// Said instead of "Sent to …": a Retry that found the first try had reached the pane.
    public var note: String?
    public init(at: Double, label: String, agent: String? = nil, delivered: String? = nil, note: String? = nil) {
        self.at = at; self.label = label; self.agent = agent; self.delivered = delivered; self.note = note
    }
}

public struct SendStatusLine: Equatable, Sendable {
    public enum Stage: String, Sendable { case window, flying, answered, heldByAgent = "held-by-agent", delivered, stuck }
    public enum Action: String, Sendable { case undo, now, dismiss }
    public var stage: Stage
    public var say: String
    public var hint: String
    public var actions: [Action]
}

public enum SendStatus {
    /// After this many seconds the line drops its hint, and offers Dismiss.
    public static let lateAfter: Double = 60

    /// `time` writes a time of day; `now` is the clock in seconds. `hold` is the whole seconds left while the message is in its window;
    /// `flight` is true from the end of the window until the route has answered.
    public static func describe(_ p: SentRecord, hold: Int? = nil, flight: Bool = false, now: Double, time: (Double) -> String) -> SendStatusLine {
        if flight { return SendStatusLine(stage: .flying, say: "Sending to \(p.label) now \u{00B7} too late to undo", hint: "", actions: []) }
        if let left = hold { return SendStatusLine(stage: .window, say: "Sending in \(left) s \u{00B7} nothing has left this app yet", hint: "", actions: [.undo, .now]) }
        let late = now - p.at > lateAfter
        let by = "Sent \(time(p.at))"
        let holdHint = "\(p.label) was working, so Claude Code may hold this as a queued message until its turn ends. Press \u{2191} in the pane to take it back."
        switch p.delivered {
        case "answered_dialog":
            return SendStatusLine(stage: .answered, say: "\(by) \u{00B7} it went in as the answer to a question \(p.label) was asking, not as a new message", hint: "", actions: [.dismiss])
        case "queued":
            return SendStatusLine(stage: .heldByAgent, say: "\(by) \u{00B7} \(p.label) was working and has it \u{00B7} too late to undo here", hint: late ? "" : holdHint, actions: late ? [.dismiss] : [])
        case "delivered":
            return SendStatusLine(stage: .delivered, say: "\(by) \u{00B7} \(p.label) has it \u{00B7} too late to undo here", hint: "", actions: late ? [.dismiss] : [])
        default:
            // The reader did not read the log (a command, a log that is not Claude Code's, one it could not read): the faded copy waits for the
            // conversation to show the message, and after a minute says it has not (the page's words) and offers Dismiss (the page draws no button).
            let working = p.agent == "working"
            let say = late ? "\(by) \u{00B7} not in the log yet; check the pane \u{00B7} too late to undo here"
                : working ? "\(by) \u{00B7} \(p.label) was working \u{00B7} too late to undo here" : "\(by) \u{00B7} waiting for \(p.label) \u{00B7} too late to undo here"
            return SendStatusLine(stage: late ? .stuck : working ? .heldByAgent : .delivered, say: say, hint: !late && working ? holdHint : "", actions: late ? [.dismiss] : [])
        }
    }
}

/// The six commands that end, reset, shrink or sign out the session on the other end ask first (`SESSION_COMMANDS`): the question is the app's own.
public enum SessionCommand {
    public static let says: [String: String] = [
        "/clear": "starts that session over", "/exit": "ends that session", "/quit": "ends that session",
        "/compact": "replaces that session's earlier turns with a summary", "/logout": "signs that agent out",
        "/rewind": "opens a menu in the pane to roll that session back",
    ]

    /// The command a text starts with when it is one of the six (`/clear`, then a space or the end), else nil. A skill or any other command is nil.
    public static func of(_ text: String) -> (command: String, says: String)? {
        guard text.hasPrefix("/") else { return nil }
        let word = text.prefix(while: { !$0.isWhitespace })
        guard let says = says[String(word)] else { return nil }
        return (String(word), says)
    }
}

/// The question a command asks before it goes (`makeCommandAsk`): the first press opens it for exactly this text in exactly this conversation
/// (Send reads "Confirm /clear"), the second sends. Other words, another conversation, Keep, Esc or `seconds` without an answer close it.
@MainActor public final class CommandAsk {
    public static let seconds: Double = 6
    private struct Asked { let sid: String; let text: String; var timer: Int; let token: Int }
    private let clock: SendClock
    private var asked: Asked?
    private var counter = 0
    /// Runs when the question closes by itself (the bar paints again).
    public var changed: () -> Void = {}

    public init(clock: SendClock) { self.clock = clock }

    public enum Press: Equatable, Sendable { case send, ask }

    /// What pressing Send does with this text in this conversation: send, or ask (the question has just been opened).
    public func press(sid: String, text: String) -> Press {
        guard SessionCommand.of(text) != nil else { close(); return .send }
        if let a = asked, a.sid == sid, a.text == text { close(); return .send }
        close()
        counter += 1
        let token = counter
        let timer = clock.after(Self.seconds) { [weak self] in
            guard let self, self.asked?.token == token else { return }
            self.asked = nil
            self.changed()
        }
        asked = Asked(sid: sid, text: text, timer: timer, token: token)
        return .ask
    }

    /// Called as the bar paints: a question about other words, or in another conversation, is over.
    public func sync(sid: String, text: String) { if let a = asked, a.sid != sid || a.text != text { close() } }

    /// The command being asked about for exactly this text in this conversation, else "".
    public func open(sid: String, text: String) -> String {
        guard let a = asked, a.sid == sid, a.text == text else { return "" }
        return SessionCommand.of(text)?.command ?? ""
    }

    @discardableResult public func close() -> Bool {
        guard let a = asked else { return false }
        clock.cancel(a.timer)
        asked = nil
        return true
    }

    /// The question, in words, for the status line.
    nonisolated public static func words(name: String, text: String) -> String {
        guard let c = SessionCommand.of(text) else { return "" }
        return "Send \(c.command) to \(name)? It \(c.says). Press Confirm, or Keep to leave it."
    }
}
