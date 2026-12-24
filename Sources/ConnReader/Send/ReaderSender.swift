// The send itself: one POST to the reader's `/send` route through W's writer, so the reader's own checks stay the reader's (the agent is in the
// foreground of its pane, one send at a time, the input box emptied first, the session's log confirms the message arrived). The body is exactly
// `{session_id, text}` (and `images` when photos go with it): any other key is a 400. A send for a session of another machine adds `machine` and
// `send_id` (`MachineSend.swift`). A send is made once: a handler's answer, a timeout and a dropped connection are never sent again (the writer's
// rule), and a drop is `mayHaveRun`, which tells the person to check the pane. Nothing here logs the text. Foundation only: macOS and iOS.
import Foundation

/// What the route said about the delivery after it typed the message (`sendconfirm.js`).
public enum SendDelivery: String, Equatable, Sendable {
    case delivered, queued
    case answeredDialog = "answered_dialog"
    case notDelivered = "not_delivered"
}

public struct SentInfo: Equatable, Sendable {
    /// The pane's name, as the reader gives it.
    public var label: String
    /// What Herdr said the agent was doing (`idle`, `working`, `done`).
    public var agent: String?
    public var delivery: SendDelivery?
    /// With photos, what the reader typed: the words with the saved photos' paths.
    public var text: String?
    public init(label: String, agent: String? = nil, delivery: SendDelivery? = nil, text: String? = nil) {
        self.label = label; self.agent = agent; self.delivery = delivery; self.text = text
    }
}

public enum SendOutcome: Equatable, Sendable {
    /// The reader typed the message into the pane.
    case sent(SentInfo)
    /// The reader looked and said no (the agent is blocked, the pane is closed, ...): nothing was sent, the text goes back in the box.
    case refused(code: String, message: String)
    /// The request never reached the reader or its guard stopped it: nothing was sent, the text goes back in the box.
    case notSent(String)
    /// The request left and no answer came: the message may be in the pane. Never sent again; the text is shown, not put back.
    case mayHaveRun(String)
}

public protocol ReaderSending: Sendable {
    func send(session: String, text: String, images: [String]) async -> SendOutcome
}

/// The reader's own words for each refusal code, for an answer that carries none (`api.js` `sendPrompt`).
public enum SendRefusal {
    /// The reader typed the message and the session's log never took it.
    public static func notTaken(_ label: String) -> String {
        "\(label) did not take that message. \(backInBox)"
    }
    static let backInBox = "It is back in your box: check the pane before you send it again."

    public static func words(code: String, message: String) -> String {
        if !message.isEmpty { return message }
        switch code {
        case "too_long": return "The message is over \(SendRules.maxLength) characters."
        case "command_with_photos": return "A command goes on its own, so it cannot carry photos."
        case "not_listed": return "That session is not on the reading list."
        case "no_pane": return "No live Herdr pane is running that session, so nothing was sent."
        case "several_panes": return "Several Herdr panes show that session, so nothing was sent."
        case "agent_blocked": return "The agent is waiting at a permission prompt or question, so nothing was sent. Answer it in Herdr first."
        case "agent_unknown": return "Herdr cannot tell what the agent is doing (it may be suspended to a shell), so nothing was sent. Check the pane first."
        case "other_session": return "The pane now runs another session, so nothing was sent. Reload."
        case "agent_not_foreground": return "The agent is not in the foreground of its pane (it may be suspended to a shell), so nothing was sent. Check the pane first."
        case "busy": return "Another message is still being sent."
        case "herdr_failed": return "Herdr did not accept the message. Check the pane before sending again."
        case "image_gone": return "A photo is no longer on the laptop, so nothing was sent. Add it again."
        case "copilot_send_unsupported": return "Sending to Copilot is not supported yet."
        default: return "The reader said no (\(code)). Nothing was sent."
        }
    }
}

public struct HTTPReaderSender: ReaderSending {
    /// How long a send waits for the route's answer. The route answers only at the end: after a fresh scan, the foreground check, the screen
    /// read, the input box emptied, Herdr's prompt call (15 s at most) and up to 10 s of reading the log, about 45 s at worst. A shorter wait
    /// would report "may have been sent" for a message the reader says it did not take.
    public static let timeout: TimeInterval = 45

    public let writer: ReaderWriter
    public init(writer: ReaderWriter) { self.writer = writer }

    public func send(session: String, text: String, images: [String]) async -> SendOutcome {
        var body: [String: Any] = ["session_id": session, "text": text]
        if !images.isEmpty { body["images"] = images }
        do {
            let reply = try await writer.post("send", json: body, timeout: Self.timeout)
            return Self.outcome(of: reply)
        } catch let e as ReaderWriteError {
            switch e {
            case .mayHaveRun: return .mayHaveRun(e.plain)
            case .rejected(_, let code, let message): return .refused(code: code, message: SendRefusal.words(code: code, message: message))
            case .tooLarge: return .refused(code: "too_large", message: e.plain)
            case .writesOff, .notLoopback, .refused, .notSent: return .notSent(e.plain)
            }
        } catch {
            return .notSent("Not sent: \(error.localizedDescription).")
        }
    }

    static func outcome(of reply: ReaderReply) -> SendOutcome { .sent(sentInfo(reply.json ?? [:])) }

    static func sentInfo(_ o: [String: Any]) -> SentInfo {
        let delivery = ((o["delivery"] as? [String: Any])?["state"] as? String).flatMap(SendDelivery.init(rawValue:))
        let label = (o["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "the agent"
        let text = (o["text"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return SentInfo(label: label, agent: o["status"] as? String, delivery: delivery, text: text)
    }
}

extension HTTPReaderSender: FarReaderSending {
    /// A far send crosses the link, which gives up after 60 s (`peers.js`): the app waits longer, so it hears what the near node says.
    public static let farTimeout: TimeInterval = 75

    public func send(_ message: FarSend) async -> FarReply {
        // With no machine the route would type into a pane of this Mac.
        guard ObjectPath.validMachine(message.machine) else { return .notSent("Not sent: no machine is named for this conversation.") }
        var body: [String: Any] = ["session_id": message.session, "text": message.text, "machine": message.machine, "send_id": message.sendID]
        if !message.images.isEmpty { body["images"] = message.images }
        do {
            let reply = try await writer.post("send", json: body, timeout: Self.farTimeout)
            return Self.farReply(of: reply)
        } catch let e as ReaderWriteError {
            switch e {
            case .mayHaveRun: return .noAnswer
            case .rejected(let status, let code, let message): return .refused(status: status, code: code, message: message)
            case .writesOff, .notLoopback, .tooLarge, .refused, .notSent: return .notSent(e.plain)
            }
        } catch {
            // Nothing says whether the request left: the safe reading is that it may have.
            return .noAnswer
        }
    }

    /// A 2xx that is a JSON object is a success. Its `status` is not looked at: the far answer is spread after the route's `ok`, so it holds the
    /// agent's state there.
    static func farReply(of reply: ReaderReply) -> FarReply {
        guard let o = reply.json else { return .noAnswer }
        return .answered(sentInfo(o), already: (o["already"] as? Bool) == true, at: (o["at"] as? NSNumber)?.doubleValue)
    }
}

/// A sender that sends nothing: it records each call and answers from a closure. A fixture launch, the iPhone app's check and the tests use it,
/// so no check ever reaches a pane.
public actor FixtureSender: ReaderSending, FarReaderSending {
    public struct Call: Equatable, Sendable {
        public let session: String
        public let text: String
        public let images: [String]
        public init(session: String, text: String, images: [String] = []) { self.session = session; self.text = text; self.images = images }
    }
    public private(set) var calls: [Call] = []
    public private(set) var farCalls: [FarSend] = []
    private let answer: @Sendable (Call) -> SendOutcome
    private var farAnswer: @Sendable (FarSend) -> FarReply = { _ in .answered(SentInfo(label: "fixture agent", agent: "idle", delivery: .delivered), already: false, at: nil) }

    public init(answer: @escaping @Sendable (Call) -> SendOutcome = { _ in .sent(SentInfo(label: "fixture agent", agent: "idle", delivery: .delivered)) }) { self.answer = answer }

    /// Not a second `init` parameter: `.notSent` is in both answers, so Swift 5 would give a bare trailing closure to the later one.
    public func answerFar(_ answer: @escaping @Sendable (FarSend) -> FarReply) { farAnswer = answer }

    public func send(_ message: FarSend) async -> FarReply {
        farCalls.append(message)
        return farAnswer(message)
    }

    public func send(session: String, text: String, images: [String]) async -> SendOutcome {
        let call = Call(session: session, text: text, images: images)
        calls.append(call)
        return answer(call)
    }
}
