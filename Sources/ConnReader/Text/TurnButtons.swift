// The buttons a turn's text can carry (slice P0's seam). A slice that adds a per-turn button (pin, hide, reply, queue, sheet, ...) adds
// one entry to `TurnButtons.all` and registers the handler in its own file (`ReaderModel.register(turnAction:_:)`); it never edits
// `TurnTextMaker.make`. A button is drawn as a link of the reader's own (`ReaderAction.turn(name, arg)`) at the end of the turn's header
// line (a message's button) or of its "Reply" line (a reply's button). Foundation only: macOS and iOS.
import Foundation

/// How a button's capsule looks (the page's `.pin` and its kin; `.btn.sheet`), as the canvas draws it behind the label (slice Q3). The raw value is `StyleKey.pill`.
enum PillKind: UInt8 {
    case none = 0
    /// A pill at rest: muted words on the paper, a 1 px line border (`.pin`, `.hide-msg`, `.queue-btn`).
    case plain = 1
    /// Reply: the same pill in the blue (`.reply-to`).
    case reply = 2
    /// A pill that is switched on: the blue wash and border (`[aria-pressed="true"]`: Pinned, Show again).
    case pressed = 3
    /// The queue's Done: the one filled pill (`.queue-btn.done`).
    case filled = 4
    /// "Answer sheet →": the page's bordered button, blue, 8 px corners (`.btn.sheet`).
    case sheet = 5
    /// The same once the sheet is answered: muted (`.btn.sheet.done`).
    case sheetDone = 6

    var color: ColorKey {
        switch self {
        case .none, .plain, .sheetDone: return .secondary
        case .reply, .pressed, .sheet: return .accent
        case .filled: return .paper
        }
    }
    var bold: Bool { self == .filled || self == .sheet }
    /// The size of the words: a pill's 12, a button's 13 (`.btn`).
    var size: Float { self == .sheet || self == .sheetDone ? PageTokens.Size.more : PageTokens.Size.button }
    /// A capsule (full radius) for a pill, 8 pt corners for the sheet button.
    var isButton: Bool { self == .sheet || self == .sheetDone }
}

struct TurnButton {
    enum Part: Equatable { case message, reply, sheet }

    /// The action's name, `[a-z][a-z0-9-]{0,23}`; the handler registered under it runs on a click.
    let name: String
    /// The action's argument, when the button needs one (at most 128 bytes of `[A-Za-z0-9:_.-]`).
    let arg: String?
    /// The label, a function of the turn's open keys, so one entry can read "Pin" or "Unpin": a slice's state reaches the text through the
    /// same per-turn key set the folds use (a turn with any key open is never cached), as C3 carries its marks (`pinned:*`, `hidden:*`).
    let label: (Set<String>) -> String
    let part: Part
    /// Whether the turn has this button at all.
    let shows: (Turn) -> Bool
    /// The argument as a function of the turn, for a button whose argument is on the turn itself (the answer sheet's id, slice C4). When it is
    /// given it wins over `arg`; nil for every other button.
    let argFor: ((Turn) -> String?)?
    /// How the capsule looks, a function of the same open keys as the label (a pinned message's Pin is the pressed one).
    let look: (Set<String>) -> PillKind

    init(name: String, arg: String? = nil, part: Part, label: @escaping (Set<String>) -> String, shows: @escaping (Turn) -> Bool = { _ in true },
         argFor: ((Turn) -> String?)? = nil, look: @escaping (Set<String>) -> PillKind = { _ in .plain }) {
        self.name = name; self.arg = arg; self.part = part; self.label = label; self.shows = shows; self.argFor = argFor; self.look = look
    }
}

enum TurnButtons {
    /// One line per slice, in the page's order on a reply's header line: Queue, Pin, Hide, Reply, then Sheet (slice Q9). A message's
    /// line takes the Pin and Hide of the same list. "Answer sheet" is not a pill of the header: it is its own button under the asks box (`.sheet` part).
    static let all: [TurnButton] = {
        var list: [TurnButton] = []
        list += MarkButtons.queue   // C3: the reply's Queue (Done once it is queued)
        list += MarkButtons.pinAndHide   // C3: Pin and Hide, the message's then the reply's
        // D1: Reply, on a reply (as the page has it): the bar gets a pointer to it, with the passage selected in it.
        list += [TurnButton(name: "reply", part: .reply, label: { _ in "Reply" }, shows: { !$0.reply.isEmpty }, look: { _ in .reply })]
        list += SheetFix.buttons   // Q9: Sheet, after Reply
        list += TurnButton.sheet   // C4: "Answer sheet", which D4's native sheet opens
        return list
    }()

    /// A button as a line draws it: its words, its link and how its capsule looks.
    typealias Link = (label: String, link: String, kind: PillKind)

    /// The buttons of one part of a turn that it shows, as (label, link text) in list order. A button whose name is not a valid action
    /// (`ReaderAction` would not read its link back) is left out, so a bad entry never draws a dead link.
    static func links(_ t: Turn, part: TurnButton.Part, open: Set<String>, from list: [TurnButton] = all) -> [Link] {
        list.compactMap { b in
            guard b.part == part, b.shows(t) else { return nil }
            let arg = b.argFor?(t) ?? b.arg
            let link = ReaderAction.turn(b.name, arg).link
            guard let url = URL(string: link), ReaderAction(url) == .turn(b.name, arg) else { return nil }
            let label = b.label(open)
            return label.isEmpty ? nil : (label, link, b.look(open))
        }
    }

    static func messageButtons(_ t: Turn, open: Set<String>, from list: [TurnButton] = all) -> [Link] { links(t, part: .message, open: open, from: list) }
    static func replyButtons(_ t: Turn, open: Set<String>, from list: [TurnButton] = all) -> [Link] { links(t, part: .reply, open: open, from: list) }
    static func sheetButtons(_ t: Turn, open: Set<String>, from list: [TurnButton] = all) -> [Link] { links(t, part: .sheet, open: open, from: list) }
}
