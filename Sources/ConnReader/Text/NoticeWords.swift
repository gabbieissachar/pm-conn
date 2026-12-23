// What the column says when it has no conversation to draw (parity slice Q9, ledger row 30): the web page's words where the state is the
// same as the page's, the app's own where the page has no such state or names a tool the app does not have. One line is borrowed: the page
// says "Connecting to the local server…" as the reason Send is off, and the column says it until its first read of the list (`plan-q9.md`).

public enum NoticeWords {
    public static let idle = "Pick an agent to read its conversation."
    public static let connecting = "Connecting to the local server\u{2026}"
    public static let loading = "Loading\u{2026}"
    public static let noTranscript = "No transcript yet for this session."
    /// The app's own line under the one above, where the page tells how to add a conversation with a command.
    public static let opensLater = "It opens here as soon as there is one."
    public static let noTurns = "No turns in this session."
    /// The picker's one line when the list is empty.
    public static let pickerEmpty = "No conversation on the reader"
    public static func listFailed(_ why: String) -> String { "Could not load the transcripts: \(why)" }
    public static func conversationFailed(_ why: String) -> String { "Could not load this: \(why)" }
}

/// What is drawn over the text for a state of the model, or nothing.
public struct ReaderNotice: Equatable, Sendable {
    public var lines: [String]
    public var spinner = false
    public var retry = false

    /// `indexRead`: the reader's list has been read at least once. `whole`: every turn is in the text.
    public static func of(phase: ReaderModel.Phase, indexRead: Bool, turns: Int, whole: Bool) -> ReaderNotice? {
        switch phase {
        case .idle: return ReaderNotice(lines: [NoticeWords.idle])
        case .loading: return ReaderNotice(lines: [indexRead ? NoticeWords.loading : NoticeWords.connecting], spinner: true)
        case .missing: return ReaderNotice(lines: [NoticeWords.noTranscript, NoticeWords.opensLater])
        case .failed(let why): return ReaderNotice(lines: [why], retry: true)
        case .ready: return turns == 0 && whole ? ReaderNotice(lines: [NoticeWords.noTurns]) : nil
        }
    }
}
