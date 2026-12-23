// What a recording of Herdr traffic must not hold (ROADMAP L20, `ConnStreamTest record`). A recording is made in a throwaway lab session whose pane runs a fixed script, so its
// text is made up, but a shell prompt, a terminal title or a folder can still name the person who ran it. This is the net: it looks for the login name, the host name and the
// home folder, reports WHICH kind it found (never the value, so a log of the finding holds nothing either), and for the structured files (status, snapshot, events) it can
// replace them with neutral words (and this Mac's temporary folder, which names nobody but is not worth keeping). Frames are never rewritten: a changed byte moves a cursor, so a frame that names anyone makes the recorder refuse to write.
import Foundation

public enum RecordingScrub {
    public struct Identity: Equatable, Sendable {
        public var login: String
        public var host: String
        public var home: String
        public init(login: String, host: String, home: String) { self.login = login; self.host = host; self.home = home }

        /// Who is running now.
        public static var current: Identity { Identity(login: NSUserName(), host: ProcessInfo.processInfo.hostName, home: NSHomeDirectory()) }
    }

    public static let neutralHome = "/lab/home", neutralLogin = "lab", neutralHost = "lab-host", neutralTemp = "/lab/tmp"

    /// A value shorter than this is not searched for: two letters would match half the alphabet and say nothing.
    private static let shortest = 3

    private static func needles(_ id: Identity) -> [(kind: String, value: String, caseInsensitive: Bool)] {
        var out: [(String, String, Bool)] = []
        if id.home.count >= shortest, id.home != "/" { out.append(("home folder", id.home, false)) }
        if id.login.count >= shortest { out.append(("login name", id.login, true)) }
        let short = id.host.split(separator: ".").first.map(String.init) ?? id.host
        // The full name first: replacing the short one first would leave ".local" behind.
        for h in Set([id.host, short]).sorted(by: { $0.count > $1.count }) where h.count >= shortest { out.append(("host name", h, true)) }
        return out
    }

    /// The kinds of personal text found in `text`, in a fixed order, each once. Never the text itself.
    public static func findings(in text: String, identity: Identity = .current) -> [String] {
        var kinds: [String] = []
        for n in needles(identity) where text.range(of: n.value, options: n.caseInsensitive ? [.caseInsensitive] : []) != nil {
            if !kinds.contains(n.kind) { kinds.append(n.kind) }
        }
        return kinds
    }

    /// The same for one line of a pane stream: the line as it is, and, for a frame, the screen text its bytes hold (base64 hides it from the first look).
    public static func findings(inStreamLine line: Data, identity: Identity = .current) -> [String] {
        var kinds = findings(in: String(decoding: line, as: UTF8.self), identity: identity)
        if let frame = FrameCodec.decode(line) {
            for k in findings(in: String(decoding: frame.bytes, as: UTF8.self), identity: identity) where !kinds.contains(k) { kinds.append(k) }
        }
        return kinds
    }

    /// `text` with the home folder, the login name and the host name replaced by neutral words. For files whose structure survives a changed string (status, snapshot, events),
    /// never for a frame.
    public static func scrubbed(_ text: String, identity: Identity = .current) -> String {
        var s = text
        for n in needles(identity) {
            let by = n.kind == "home folder" ? neutralHome : (n.kind == "login name" ? neutralLogin : neutralHost)
            s = s.replacingOccurrences(of: n.value, with: by, options: n.caseInsensitive ? [.caseInsensitive] : [])
        }
        // The per-user temporary folder (`/private/var/folders/<two hashes>/T`) is not a name, but it is this Mac's: a recording does not need it.
        s = s.replacingOccurrences(of: "/(?:private/)?var/folders/[A-Za-z0-9_]+/[A-Za-z0-9_]+/T", with: neutralTemp, options: .regularExpression)
        return s
    }
}
