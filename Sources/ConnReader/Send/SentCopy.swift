// The faded copy of a message this bar sent (ROADMAP N174): the page's `sentOpening` and `sentLanded` (`prototype/undosend.js`), the record of a sent
// message its conversation does not hold yet, what one faded block says (`pendingNode`, `template.html`) and what the line of actions says.
// Foundation only: macOS and iOS.
import Foundation

public enum SentMatch {
    /// The words a sent message is known by: its first 80 characters after the rewrite Claude Code applies before it logs a message (no pasted-text
    /// tags, no format characters such as a zero-width space, NFC), with the white space collapsed. Counted in UTF-16 units, as the page counts.
    public static func opening(_ text: String) -> String {
        let untagged = text.replacingOccurrences(of: "</?pasted_content\\b[^>]*>", with: "", options: [.regularExpression, .caseInsensitive])
        let visible = String(String.UnicodeScalarView(untagged.unicodeScalars.filter { $0.properties.generalCategory != .format }))
        let words = visible.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        return String(decoding: Array(words.utf16.prefix(80)), as: UTF16.self)
    }

    /// The conversation holds the message: one of your messages from after the send starts with the same words (a command, by its time alone).
    public static func landed(text: String, at: Double, in turns: [Turn]) -> Bool {
        let command = text.hasPrefix("/")
        let want = opening(text)
        return turns.contains { $0.source == "captain" && ($0.at ?? 0) >= at - 2 && (command || opening($0.message) == want) }
    }
}

/// A message the reader typed into a pane that its conversation does not hold yet.
struct SentCopy: Equatable {
    let id: Int
    /// The conversation it was typed in.
    var conversation: String
    /// What was typed (with photos, the reader's own text with their paths).
    let text: String
    /// Sent as a reply to something: the window keeps its place instead of going to the end.
    let pointed: Bool
    let record: SentRecord
}

/// One faded block at the end of the conversation.
public struct PendingCopy: Equatable, Sendable {
    /// The message still in its window, and the one on its way. A sent message's number starts at 1.
    public static let held = 0
    public static let flying = -1

    public let id: Int
    public let line: SendStatusLine
    public let text: String
    public let pointed: Bool

    public init(id: Int, line: SendStatusLine, text: String, pointed: Bool) {
        self.id = id; self.line = line; self.text = text; self.pointed = pointed
    }

    /// How strongly it reads (the page's opacity): faded, but at full strength while it can still be taken back, and a little less faded while
    /// there is a hint to read.
    public var strength: Double { line.actions.contains(.undo) ? 1 : line.hint.isEmpty ? 0.6 : 0.85 }

    /// The words of a message not yet answered: what was typed, and how many photos go with it (`holdMessage`).
    static func words(of message: OutgoingMessage) -> String {
        let photos = max(message.photoCount, message.images.count)
        return [message.text, photos > 0 ? "+ " + PhotoRules.photos(photos) : ""].filter { !$0.isEmpty }.joined(separator: "\n\n")
    }
}

/// What the status line of the bar says.
public struct DockStatus: Equatable, Sendable {
    public var words: String
    /// A failure, drawn in red.
    public var bad: Bool
    public init(words: String, bad: Bool = false) { self.words = words; self.bad = bad }
}
