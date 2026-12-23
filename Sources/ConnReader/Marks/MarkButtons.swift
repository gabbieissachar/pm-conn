// The per-turn buttons of the marks (slice C3): Pin and Hide on a message and on a reply, Queue on a reply. Each is a `TurnButton` whose label is a
// function of the turn's open keys (`pinned:<part>`, `hidden:<part>`, `hiddenshown:<part>`, `queued:reply`, set by `MarksModel`), so the same entry
// reads "Pin" or "Pinned" (the page's words). A hidden part that is not drawn has no buttons (an empty label leaves one out). A turn whose id is not one the reader's
// stores take has none either. The handlers are registered by `MarksModel.attach`. Foundation only: macOS and iOS.
import Foundation

enum MarkButtons {
    /// The names of the marks' buttons, the handlers `MarksModel.attach` registers: a reader without the marks leaves these out of its turns.
    static let names = ["pin", "hide", "queue"]

    private static func hasMessage(_ t: Turn) -> Bool { !t.message.isEmpty && MarksStore.validUID(t.uid) }
    private static func hasReply(_ t: Turn) -> Bool { !t.reply.isEmpty && MarksStore.validUID(t.uid) }

    static func pinLabel(_ part: MarkPart) -> (Set<String>) -> String {
        { open in open.contains("hidden:" + part.rawValue) ? "" : open.contains("pinned:" + part.rawValue) ? "Pinned" : "Pin" }
    }

    static func pinLook(_ part: MarkPart) -> (Set<String>) -> PillKind { { open in open.contains("pinned:" + part.rawValue) ? .pressed : .plain } }
    static func hideLook(_ part: MarkPart) -> (Set<String>) -> PillKind { { open in open.contains("hiddenshown:" + part.rawValue) ? .pressed : .plain } }
    static let queueLook: (Set<String>) -> PillKind = { open in open.contains("queued:reply") ? .filled : .plain }

    static func hideLabel(_ part: MarkPart) -> (Set<String>) -> String {
        { open in open.contains("hidden:" + part.rawValue) ? "" : open.contains("hiddenshown:" + part.rawValue) ? "Show again" : "Hide" }
    }

    static let queueLabel: (Set<String>) -> String = { open in open.contains("hidden:reply") ? "" : open.contains("queued:reply") ? "Done" : "Queue" }

    /// Pin and Hide, the message's then the reply's, in the slice map's order.
    static let pinAndHide: [TurnButton] = [
        TurnButton(name: "pin", arg: MarkPart.message.rawValue, part: .message, label: pinLabel(.message), shows: hasMessage, look: pinLook(.message)),
        TurnButton(name: "hide", arg: MarkPart.message.rawValue, part: .message, label: hideLabel(.message), shows: hasMessage, look: hideLook(.message)),
        TurnButton(name: "pin", arg: MarkPart.reply.rawValue, part: .reply, label: pinLabel(.reply), shows: hasReply, look: pinLook(.reply)),
        TurnButton(name: "hide", arg: MarkPart.reply.rawValue, part: .reply, label: hideLabel(.reply), shows: hasReply, look: hideLook(.reply)),
    ]

    /// The reply's Queue (Done once it is queued).
    static let queue: [TurnButton] = [
        TurnButton(name: "queue", arg: MarkPart.reply.rawValue, part: .reply, label: queueLabel, shows: hasReply, look: queueLook),
    ]
}
