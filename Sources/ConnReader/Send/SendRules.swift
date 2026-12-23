// What the reader's send route accepts, checked here first so a message the route would refuse never leaves the app (`api.js` `checkText`):
// at most 4000 characters, no control character other than a tab or a new line, no leading dash (Herdr would read it as an option), and a
// message that starts with a slash goes alone (a command, never with a pointer, a batch or photos). Foundation only.
import Foundation

public enum SendRules {
    public static let maxLength = 4000

    public enum Problem: Equatable, Sendable {
        case empty, tooLong, controlCharacters, leadingDash

        /// The reader's own words for it.
        public var plain: String {
            switch self {
            case .empty: return "Write a message first."
            case .tooLong: return "The message is over \(SendRules.maxLength) characters."
            case .controlCharacters: return "The message contains control characters."
            case .leadingDash: return "The message cannot start with a dash."
            }
        }
    }

    /// The text as the route reads it: new lines made `\n`, trimmed.
    public static func normalised(_ text: String) -> String {
        text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The first problem the route would find in `text`, or nil. A message with photos may have no words.
    public static func problem(_ text: String, hasImages: Bool = false) -> Problem? {
        let t = normalised(text)
        if t.isEmpty { return hasImages ? nil : .empty }
        if t.utf16.count > maxLength { return .tooLong }
        if t.unicodeScalars.contains(where: { ($0.value <= 0x08) || ($0.value >= 0x0B && $0.value <= 0x1F) || $0.value == 0x7F }) { return .controlCharacters }
        if t.hasPrefix("-") { return .leadingDash }
        return nil
    }

    /// A slash message goes alone: no pointer, no batch, no photos.
    public static func isCommand(_ text: String) -> Bool { normalised(text).hasPrefix("/") }

    /// The message that goes out: the pointer then the words, except a command, which goes exactly as typed.
    public static func outgoing(pointer: String, typed: String) -> String {
        let t = normalised(typed)
        return isCommand(t) ? t : pointer + t
    }
}
