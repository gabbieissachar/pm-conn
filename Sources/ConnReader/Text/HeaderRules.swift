// The header's rules (parity slice Q4), ported from the reader page (`prototype/template.html`: `setBarOpen`, `paintSync`, `renderReader`,
// `paintTasksLink`, `homeName`). Pure functions, so the unit tests run them without a view. Foundation only: macOS and iOS.
import Foundation

/// One pill of the open header, in the page's words.
public struct HeaderPill: Equatable, Sendable {
    public enum Kind: String, Sendable { case previous, next, nextAsk, wakes, byTask, pins, queue, hidden, copyOnSelect, close, follow }
    public let kind: Kind
    public let label: String
    public let help: String
    /// Whether a toggle is on; nil for a button that is no toggle.
    public let pressed: Bool?
    public init(kind: Kind, label: String, help: String, pressed: Bool? = nil) { self.kind = kind; self.label = label; self.help = help; self.pressed = pressed }
}

/// What the pills are drawn from.
public struct HeaderPillState: Equatable, Sendable {
    /// The folded wake-ups are on show in full (the Wake-ups pill is pressed).
    public var wakesShown = false
    /// The conversation has tasks, so By task is offered (it opens the web page).
    public var hasTasks = false
    /// The reader has the marks (`ReaderModel`'s `withMarks`).
    public var marks = false
    public var pins = 0
    public var queued = 0
    public var hidden = 0
    public var pinsOpen = false
    public var queueOpen = false
    /// The hidden parts are on show in the text.
    public var hiddenShown = false
    public var canClose = false
    /// Follow Herdr, on or off; nil where there is no such switch (a Watch column, the iPhone).
    public var follow: Bool?
    /// Copy on select, on or off; nil where there is no mouse selection.
    public var copyOnSelect: Bool?
    public init() {}
}

/// The boards the reader's `state` route names: the Tasks page's path, and which board reads which conversation.
public struct HeaderBoards: Equatable, Sendable {
    public let page: String
    public let boards: [String: String]
    public init(page: String, boards: [String: String]) { self.page = page; self.boards = boards }
}

public struct HeaderTab: Equatable, Sendable {
    public enum Kind: String, Sendable { case conversation, documents, tasks, allTasks }
    public let kind: Kind
    public let label: String
    public let help: String
    public let selected: Bool
    public init(kind: Kind, label: String, help: String, selected: Bool = false) { self.kind = kind; self.label = label; self.help = help; self.selected = selected }
}

public enum HeaderRules {
    /// The page starts its header folded at this width or less.
    public static let foldWidth: Double = 440
    /// Above this width the folded header's buttons are one line, and the Synced line shows under them.
    public static let oneLineWidth: Double = 640
    /// What the Follow switch does here (the page's follows Herdr's focused pane, so its words are not used).
    public static let followHelp = "Show the conversation of the agent selected in Conn"

    /// Open or folded: what the person chose with the chevron wins over the width.
    public static func open(width: Double, chosen: Bool?) -> Bool { chosen ?? (width > foldWidth) }

    /// What shows over the text under a folded header.
    public enum FoldedNote: Equatable, Sendable { case copied, status }
    /// The open header says both itself (the count line's place, the Copy on select pill). A copy goes first: it shows for about a second.
    public static func foldedNote(open: Bool, copied: Bool, hasStatus: Bool) -> FoldedNote? {
        if open { return nil }
        return copied ? .copied : hasStatus ? .status : nil
    }

    // MARK: The pills

    /// What By task says under the pointer: it is a link to the web page, where the task menu is (decision E15).
    public static let byTaskHelp = "Opens the web page: By task works there"

    /// The open header's pills, in the page's order.
    public static func pills(_ s: HeaderPillState) -> [HeaderPill] {
        var out = [
            HeaderPill(kind: .previous, label: "Your previous", help: "Previous message from you (k)"),
            HeaderPill(kind: .next, label: "Your next \u{2193}", help: "Next message from you (j)"),
            HeaderPill(kind: .nextAsk, label: "Next ask \u{2193}", help: "Next reply that needs you (n)"),
            HeaderPill(kind: .wakes, label: "Wake-ups", help: "Show or fold wake-ups (w)", pressed: s.wakesShown),
        ]
        if s.hasTasks { out.append(HeaderPill(kind: .byTask, label: "By task", help: byTaskHelp)) }
        if s.marks {
            out.append(HeaderPill(kind: .pins, label: counted("Pins", s.pins), help: "Pinned messages: this conversation's, or every conversation's", pressed: s.pinsOpen))
            out.append(HeaderPill(kind: .queue, label: counted("Queue", s.queued), help: "Replies you set aside to go through: this conversation's, oldest first", pressed: s.queueOpen))
            if s.hidden > 0 || s.hiddenShown {
                out.append(HeaderPill(kind: .hidden, label: counted("Hidden", s.hidden), help: s.hiddenShown ? "Hide the hidden messages again" : "Show the messages and replies hidden from this conversation, each with Show again", pressed: s.hiddenShown))
            }
        }
        if let on = s.copyOnSelect {
            out.append(HeaderPill(kind: .copyOnSelect, label: "Copy on select", help: on ? "Copy selected text to the clipboard" : "Do not copy selected text to the clipboard", pressed: on))
        }
        if s.canClose {
            out.append(HeaderPill(kind: .close, label: "Close", help: "Take this closed pane's session off the reader; it stays under Closed panes in the picker"))
        }
        if let on = s.follow {
            out.append(HeaderPill(kind: .follow, label: "Follow Herdr", help: followHelp, pressed: on))
        }
        return out
    }

    static func counted(_ word: String, _ n: Int) -> String { n > 0 ? "\(word) \u{00B7} \(n)" : word }

    // MARK: The tabs

    /// The conversation's own board, by any id it has had.
    public static func board(of e: LiveIndex.Entry, in boards: HeaderBoards?) -> String? {
        guard let boards else { return nil }
        return (e.ids + [e.id]).lazy.compactMap { boards.boards[$0] }.first
    }

    /// "Documents (3)": the tab's text, and the name of the folded header's Documents icon.
    public static func documentsLabel(_ count: Int) -> String { count > 0 ? "Documents (\(count))" : "Documents" }

    /// The tabs in the page's order. Tasks only for a conversation a board reads, All tasks only while a board is served.
    public static func tabs(entry: LiveIndex.Entry?, boards: HeaderBoards?, documents: Int = 0, viewing: HeaderTab.Kind = .conversation) -> [HeaderTab] {
        var out = [
            HeaderTab(kind: .conversation, label: "Conversation", help: "", selected: viewing == .conversation),
            HeaderTab(kind: .documents, label: documentsLabel(documents), help: "", selected: viewing == .documents),
        ]
        guard let boards else { return out }
        if let e = entry, board(of: e, in: boards) != nil {
            out.append(HeaderTab(kind: .tasks, label: "Tasks", help: "Tasks: the board of this session's open items and calls"))
        }
        out.append(HeaderTab(kind: .allTasks, label: "All tasks", help: "All tasks: the board of every session"))
        return out
    }

    /// The boards in the answer of `GET state`, or nil when it names none or its page is no plain path of the reader's server.
    public static func boards(fromState data: Data) -> HeaderBoards? {
        guard let state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], let board = state["board"] as? [String: Any],
              let page = board["page"] as? String, plainPath(page) else { return nil }
        var out: [String: String] = [:]
        for (id, value) in (board["boards"] as? [String: Any]) ?? [:] { if let name = value as? String { out[id] = name } }
        return HeaderBoards(page: page, boards: out)
    }

    static func plainPath(_ p: String) -> Bool {
        p.range(of: "^/[A-Za-z0-9._~/-]*\\z", options: .regularExpression) != nil && !p.hasPrefix("//") && !p.contains("..")
    }

    /// The web page's own view of a conversation: the reader's page, at the conversation (`#s=<id>`, the address the page follows in place).
    public static func conversationAddress(_ readerPage: URL, session id: String) -> URL? {
        // The page reads `#s=<id>&m=<turn>`: an id with anything but letters, digits, `_` and `-` (the reader's own rule, `PickerRules.validConv`) is no address.
        guard PickerRules.validConv(id), var c = URLComponents(url: readerPage, resolvingAgainstBaseURL: false) else { return nil }
        c.fragment = "s=" + id
        return c.url
    }

    /// The Tasks page on the reader's own server, of one board or of all. The path is the server's; the scheme, host and port stay the reader's.
    public static func boardAddress(_ readerPage: URL, path: String, board: String?) -> URL? {
        guard plainPath(path), var c = URLComponents(url: readerPage, resolvingAgainstBaseURL: false) else { return nil }
        c.path = path
        c.query = nil
        c.fragment = nil
        if let board { c.queryItems = [URLQueryItem(name: "session", value: board)] }
        return c.url
    }

    // MARK: The origin line

    /// A home's name, as the page writes it.
    public static func homeName(_ id: String) -> String {
        switch id {
        case "main": return "Main"
        case "captain": return "You"
        case "workspace": return "Your own sessions"
        case "craft-anything": return "Craft Anything"
        default:
            return id.replacingOccurrences(of: "^secondmate-", with: "", options: .regularExpression)
                .replacingOccurrences(of: " \u{00B7} \\d{4}-\\d{2}-\\d{2}-", with: " \u{00B7} ", options: .regularExpression)
        }
    }

    /// The days a conversation's turns span: "5 Dec", "5 Dec to 7 Dec", or "no turns".
    public static func span(first: Double?, last: Double?, timeZone: TimeZone = .current) -> String {
        guard let first, let last else { return "no turns" }
        let a = stamp(Date(timeIntervalSince1970: first), "d MMM", timeZone)
        let b = stamp(Date(timeIntervalSince1970: last), "d MMM", timeZone)
        return a == b ? a : "\(a) to \(b)"
    }

    /// Whether the conversation has a pane at all, and whether that pane runs it.
    static func hasPane(_ e: LiveIndex.Entry) -> Bool { e.pane?.isEmpty == false || e.herdr?.isEmpty == false }
    static func paneRuns(_ e: LiveIndex.Entry) -> Bool { hasPane(e) && e.paneLive }

    /// "Herdr <session> · <home> · <folder> · <days> · session <id>", as the page writes it under the pills.
    public static func originLine(_ e: LiveIndex.Entry, agent: String? = nil, first: Double?, last: Double?, timeZone: TimeZone = .current) -> String {
        var parts: [String] = []
        if let home = e.home, !home.isEmpty {
            parts.append(home == "workspace" ? "Your workspace" : home == "craft-anything" ? "Craft Anything build" : homeName(home) + " home")
        }
        if let folder = e.folder, !folder.isEmpty { parts.append(folder) }
        parts.append(span(first: first, last: last, timeZone: timeZone))
        parts.append("session " + String(e.id.prefix(8)))
        if agent == "copilot" { parts.append("Copilot, read only") }
        let place = parts.joined(separator: " \u{00B7} ")
        guard hasPane(e) else { return e.home == "craft-anything" ? place : "No Herdr pane found \u{00B7} " + place }
        var lead = paneRuns(e) ? "Herdr" : "Herdr pane closed, was in"
        if let session = e.herdr, !session.isEmpty { lead += " " + session }
        return lead + " \u{00B7} " + place
    }

    /// Close is for a closed pane's conversation that was opened again, on this machine (the close route is this machine's).
    public static func canClose(_ e: LiveIndex.Entry) -> Bool { e.reopened && e.machine == nil && !paneRuns(e) }

    // MARK: The Synced line

    /// "Synced 20:03", or since when and why it has not.
    public static func syncLine(syncedAt: Date?, failedSince: Date?, failure: String?, timeZone: TimeZone = .current) -> String {
        if let since = failedSince { return "Not syncing since \(stamp(since, "HH:mm:ss", timeZone)): \(failure ?? "")" }
        if let at = syncedAt { return "Synced \(stamp(at, "HH:mm", timeZone))" }
        return "Not synced yet"
    }

    /// The Synced line's tooltip: when the reader built what is read.
    public static func syncHelp(built: String) -> String {
        "Built \(built). Each sync lists live Claude panes not yet on the list, and reads the session list, each session's live or ended state and every session's newest turns again."
    }

    private static func stamp(_ date: Date, _ format: String, _ timeZone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_GB")
        f.timeZone = timeZone
        f.dateFormat = format
        return f.string(from: date)
    }
}
