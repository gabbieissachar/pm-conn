// What a click on the reader's own text means. The built text holds a few links of the reader's own (`conn-reader:`): a fold's "Show full
// reply", a code box's "Copy" and a file path. This is the one place that makes them and the one place that reads them back. A reply's
// markdown can never make one (only web addresses become links, `Markdown.swift`), and anything that does not read back exactly gives nil,
// so a hostile or damaged link does nothing. Foundation only: macOS and iOS.
import Foundation

enum ReaderAction: Equatable {
    /// Fold or unfold a part of the turn under the click: its key (`reply`, `message`, `run:3`, `run:3:all`, `note:1`, `earlier`).
    case toggle(String)
    /// Copy the code of the box under the click.
    case copyCode
    /// Open this absolute path in the Editor.
    case file(String)
    /// Open the sheet of this step (its number in the turn) in the turn under the click.
    case step(Int)
    /// A per-turn button a slice added (`TurnButtons`): its name and, when it has one, its argument. The one case for every such button: a
    /// slice registers a handler for its name (`ReaderModel.register(turnAction:_:)`) and adds no case here.
    case turn(String, String?)
    /// A button on the faded copy of a sent message at the end of the conversation (ROADMAP N174): what it does, and the copy's number.
    case sent(SendStatusLine.Action, Int)

    static let scheme = "conn-reader"
    static let maxKeyLength = 64
    /// PATH_MAX on macOS: a longer path is never taken.
    static let maxPathBytes = 1024
    static let maxTurnArgBytes = 128

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~/")

    /// The link text for the text view's `link` attribute.
    var link: String {
        switch self {
        case .toggle(let key): return "\(Self.scheme):toggle?k=\(key)"
        case .copyCode: return "\(Self.scheme):copy"
        case .file(let path): return "\(Self.scheme):file?p=" + (path.addingPercentEncoding(withAllowedCharacters: Self.unreserved) ?? "")
        case .step(let i): return "\(Self.scheme):step?i=\(i)"
        case .turn(let name, let arg): return "\(Self.scheme):turn?a=\(name)" + (arg.map { "&v=\($0)" } ?? "")
        case .sent(let action, let id): return "\(Self.scheme):sent?a=\(action.rawValue)&n=\(id)"
        }
    }

    static func validKey(_ k: String) -> Bool {
        !k.isEmpty && k.utf8.count <= maxKeyLength && k.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x3A || $0 == 0x5F || $0 == 0x2D }
    }

    /// A turn action's name: a lower-case letter, then up to 23 lower-case letters, digits and hyphens.
    static func validTurnName(_ n: String) -> Bool {
        guard let first = n.utf8.first, first >= 0x61 && first <= 0x7A, n.utf8.count <= 24 else { return false }
        return n.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x2D }
    }

    /// A turn action's argument: at most 128 bytes of letters, digits and `:` `_` `.` `-` (an id, a key, a mark's name), never empty.
    static func validTurnArg(_ v: String) -> Bool {
        !v.isEmpty && v.utf8.count <= maxTurnArgBytes && v.utf8.allSatisfy { ($0 >= 0x61 && $0 <= 0x7A) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x30 && $0 <= 0x39) || $0 == 0x3A || $0 == 0x5F || $0 == 0x2E || $0 == 0x2D }
    }

    /// An absolute path, bounded, with no control character. Whether the file is there is the Editor's check, at the click.
    static func validPath(_ p: String) -> Bool {
        p.hasPrefix("/") && p.utf8.count <= maxPathBytes && !p.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F }
    }

    init?(_ url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let c = URLComponents(url: url, resolvingAgainstBaseURL: false), c.host == nil, c.fragment == nil else { return nil }
        let items = c.queryItems ?? []
        func only(_ name: String) -> String? { items.count == 1 && items[0].name == name ? items[0].value : nil }
        switch c.path {
        case "toggle": if let k = only("k"), Self.validKey(k) { self = .toggle(k) } else { return nil }
        case "copy": if items.isEmpty { self = .copyCode } else { return nil }
        case "file": if let p = only("p"), Self.validPath(p) { self = .file(p) } else { return nil }
        case "step": if let v = only("i"), v.utf8.count <= 6, v.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let i = Int(v) { self = .step(i) } else { return nil }
        case "sent":
            // `a=<undo|now|dismiss>&n=<the copy's number>`, in that order.
            guard items.count == 2, items[0].name == "a", items[1].name == "n", let a = items[0].value.flatMap(SendStatusLine.Action.init(rawValue:)),
                  let v = items[1].value, v.utf8.count <= 6, v.utf8.allSatisfy({ $0 >= 0x30 && $0 <= 0x39 }), let n = Int(v) else { return nil }
            self = .sent(a, n)
        case "turn":
            // `a=<name>` alone, or `a=<name>&v=<arg>` in that order: nothing else is a turn action.
            guard (items.count == 1 || items.count == 2), items[0].name == "a", let name = items[0].value, Self.validTurnName(name) else { return nil }
            if items.count == 1 { self = .turn(name, nil) }
            else if items[1].name == "v", let v = items[1].value, Self.validTurnArg(v) { self = .turn(name, v) }
            else { return nil }
        default: return nil
        }
    }
}
