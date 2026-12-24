// A Send to a conversation that runs on another machine (multi-machine slice X2, ROADMAP N153). The reader's `/send` route forwards it to that
// machine's node, which types it once and keeps its send id in a ledger (`sendledger.js`), so a retry after a cut link types nothing twice. This
// file is what the app sends, what can come back and what each answer means for the bar and the id, ported from the page (`prototype/machines.js`,
// `template.html` `deliverDock`) so the two say the same words for the same thing. Nothing here retries by itself, and nothing logs the text.
// Foundation only: macOS and iOS.
import Foundation

/// One try of a message for a session of another machine: `POST send {session_id, text, images?, machine, send_id}`.
public struct FarSend: Equatable, Sendable {
    /// The session's id as its machine lists it.
    public let session: String
    /// The machine's id. A send with none is typed into a pane of this Mac, so it is not optional.
    public let machine: String
    /// Made once for a message and sent with every try of it: what keeps the far node from typing it twice.
    public let sendID: String
    public let text: String
    /// Photo ids saved on that machine.
    public let images: [String]

    public init(session: String, machine: String, sendID: String, text: String, images: [String] = []) {
        self.session = session; self.machine = machine; self.sendID = sendID; self.text = text; self.images = images
    }

    /// A new send id (the ledger takes 16 to 64 letters, digits, `_` or `-`).
    public static func newID() -> String { UUID().uuidString }
}

/// What came of asking the route for one try.
public enum FarReply: Equatable, Sendable {
    /// The far node typed it, now or on an earlier try of the same id (`already`, with when in seconds since the epoch).
    case answered(SentInfo, already: Bool, at: Double?)
    /// The route or the far node said no, in their words.
    case refused(status: Int, code: String, message: String)
    /// Nothing left the app: writes are off, the reader's guard refused or the reader could not be reached. A photo that did not upload is this too.
    case notSent(String)
    /// The request left and no answer that says what happened came back.
    case noAnswer
}

public protocol FarReaderSending: Sendable {
    func send(_ message: FarSend) async -> FarReply
}

/// What one try means: what the bar does with the words, and what becomes of the send id.
public struct FarVerdict: Equatable, Sendable {
    public enum Bar: Equatable, Sendable {
        /// It is in the pane. `note` is said instead of the usual "Sent" line: a Retry found that the first try had landed.
        case sent(SentInfo, note: String?)
        /// The words go back in the box with `words` under them; `retry` is whether the bar offers Retry.
        case back(words: String, retry: Bool)
    }

    public enum Fate: Equatable, Sendable {
        /// The message's story is over: the next Send of these words is a new message.
        case settled
        /// This try told nothing new: the same words carry this id again.
        case kept
        /// This try got no answer: the words may be in the far pane.
        case unanswered
    }

    public let bar: Bar
    public let fate: Fate
    /// The machine no longer has a saved photo the message named (`image_gone`): they are uploaded again before the next try.
    public let photosGone: Bool
    /// The words may be in the far pane, or are there: brought back beside something written since, they are kept apart from it. A verdict that
    /// offers Retry is always one of these.
    public let mayBeThere: Bool
    /// The far node typed it and the far agent never took it: the answer sheet says so and offers Send again, as for a pane of this Mac.
    public let notTaken: Bool

    public init(_ bar: Bar, _ fate: Fate, photosGone: Bool = false, mayBeThere: Bool? = nil, notTaken: Bool = false) {
        self.bar = bar; self.fate = fate; self.photosGone = photosGone; self.notTaken = notTaken
        if case .back(_, let retry) = bar { self.mayBeThere = mayBeThere ?? retry } else { self.mayBeThere = mayBeThere ?? false }
    }
}

public enum FarSendRules {
    static let firstTry = "Not confirmed: the first try may have been sent."
    static let noAnswerAgain = "\(firstTry) No answer came back this time either."
    static let noAnswerFromReader = "Not confirmed: the reader did not answer. It may have been sent."
    static let lookFirst = "\(firstTry) Look at the pane before you send it again."
    /// What a bar says of a message an earlier launch sent and never heard about.
    static let leftOver = "Not confirmed: an earlier try of this message may have been sent."
    static let leftOverPhotos = "\(leftOver) Its photos are no longer held: look at the pane before you send it again."
    /// And of one that was still being made ready when the app closed: nothing was asked of any pane.
    static let neverLeft = "Not sent: the app closed before this message left."
    static let neverLeftPhotos = "\(neverLeft) Add its photos again."
    static let maybeSent = "It may have been sent. Look at the pane; send it again only if it is not there."
    static let pressAgain = " Press Send again to send it once more."
    /// A verdict's words as a bar says them of text it keeps apart from the box: what speaks of the box is left out.
    static func apartFromBox(_ words: String) -> String {
        words.replacingOccurrences(of: pressAgain, with: "").replacingOccurrences(of: SendRefusal.backInBox, with: "Check the pane before you send it again.")
    }

    static func alreadySent(_ machine: String, at: Double?, now: Double, retry: Bool, timeZone: TimeZone) -> String {
        // An id is kept for days, so the time of another day is said with its date: alone it reads as today's.
        let when = at.map { at -> String in
            guard at > 0 else { return "" }
            let day = RunRows.shortDay(at, timeZone)
            return (day == RunRows.shortDay(now, timeZone) ? "" : " on \(day)") + " at " + MachineLine.clock(at, timeZone: timeZone)
        } ?? ""
        let what = retry ? "the first try reached \(machine). Nothing was typed again." : "nothing was typed.\(pressAgain)"
        return "Already sent\(when): \(what)"
    }

    /// `machine` is the machine's name, `retry` whether this try was made with Retry, and `unanswered` whether an earlier try of the same id got
    /// no answer. That belongs to the id and not to the button: a plain Send of the same words carries the id too. `now` is this moment, in
    /// seconds since the epoch.
    public static func verdict(_ reply: FarReply, machine: String, retry: Bool, unanswered: Bool, now: Double,
                               timeZone: TimeZone = .current) -> FarVerdict {
        // This try added no doubt. An earlier unanswered try keeps it, and Retry.
        func saidNo(_ reason: String, again: String? = nil, photosGone: Bool = false, mayBeThere: Bool = false) -> FarVerdict {
            unanswered ? FarVerdict(.back(words: "\(firstTry) \(again ?? reason)", retry: true), .kept, photosGone: photosGone)
                       : FarVerdict(.back(words: reason, retry: false), .kept, photosGone: photosGone, mayBeThere: mayBeThere)
        }
        func silent(_ words: String) -> FarVerdict { FarVerdict(.back(words: unanswered ? noAnswerAgain : words, retry: true), .unanswered) }

        switch reply {
        case .answered(let info, let already, let at):
            // Typed, and the agent's log never took it: the far ledger files that as maybe.
            if info.delivery == .notDelivered { return FarVerdict(.back(words: SendRefusal.notTaken(info.label), retry: false), .settled, mayBeThere: true, notTaken: true) }
            guard already else { return FarVerdict(.sent(info, note: nil), .settled) }
            let words = alreadySent(machine, at: at, now: now, retry: retry, timeZone: timeZone)
            return FarVerdict(retry ? .sent(info, note: words) : .back(words: words, retry: false), .settled, mayBeThere: !retry)
        case .refused(_, let code, let message):
            switch code {
            // The ledger's own words: it knows when the message was being typed.
            case "maybe_sent": return FarVerdict(.back(words: message.isEmpty ? maybeSent : message, retry: false), .settled, mayBeThere: true)
            case "send_id_reused": return FarVerdict(.back(words: lookFirst, retry: false), .settled, mayBeThere: true)
            // The near node asked the far one and heard nothing.
            case "peer_unconfirmed": return silent("Not confirmed: \(machine) did not answer. It may have been sent.")
            default:
                return saidNo(message.isEmpty ? "The reader said no (\(code)). Look at the pane before you send it again." : message,
                              again: code == "peer_down" ? "\(machine) is not reachable now." : nil, photosGone: code == "image_gone",
                              // The far ledger files these two as maybe too: Herdr may have typed before it went quiet or failed.
                              mayBeThere: code == "herdr_failed" || code == "internal")
            }
        case .notSent(let why):
            return saidNo(why)
        case .noAnswer:
            return silent(noAnswerFromReader)
        }
    }
}
