// Which page of the transcript reader the Reader view loads: the embedded page (every listed conversation in one page, 86 MB on the owner's data) or the
// reader's lite page, the "live page" (the same code, one conversation loaded at a time, 0.1 to 15 MB). The live page is behind a flag, on by default only when
// the reader has a link to another machine (README "The Reader view on the live page"); this is the rule that flag and the addresses follow, pure so it has unit tests.
import Foundation

public enum ReaderPage {
    /// Where the reader's server serves the embedded page, the address every link into the reader has (the Tasks board's reply links, a message link, `address.js`).
    public static let embeddedPath = "/setup/transcript-reader/out/prototype.html"
    /// Where it serves the lite page. It takes the same address forms (`#s=<session>`, `#s=<session>&m=<turn>`, `#s=<session>&d=<document>`).
    public static let livePath = "/setup/transcript-reader/out/live/index.html"
    /// The saved preference (`defaults write dev.local.conn conn.reader.livePage -bool YES`).
    public static let defaultsKey = "conn.reader.livePage"

    /// What a launch was told about the flag. First that is set wins: the launch (`--reader-live-page`, `--no-reader-live-page`), the environment (`CONN_READER_LIVE_PAGE`,
    /// 1/true/yes/on or 0/false/no/off), the saved preference (`conn.reader.livePage`). nil: none of the three says.
    public static func setting(launch: Bool?, environment: String?, saved: Bool?) -> Bool? {
        if let l = launch { return l }
        switch environment?.lowercased() {
        case "1", "true", "yes", "on": return true
        case "0", "false", "no", "off": return false
        default: return saved
        }
    }

    /// The flag for a launch: what it was told (`setting`), and with nothing told `linked` (`hasLinks`): the live page when the reader has a link to another
    /// machine, else the embedded page.
    public static func flag(launch: Bool?, environment: String?, saved: Bool?, linked: Bool) -> Bool {
        setting(launch: launch, environment: environment, saved: saved) ?? linked
    }

    /// Whether this Mac's reader has a link to another machine, from the two files it reads when it starts (`~/.config/fleet/machine.json` and `links.json`).
    /// Only the live page lists a linked machine's sessions. Of the reader's rules (`setup/node/machine.js`, `links.js`) these decide it here: this
    /// machine's file says "private" and names an id, and an entry of the links file has "tier": "shared", an id of its own and exactly one of `ssh`
    /// (a plain alias) or `socket` (an absolute path). A file that is missing or cannot be read is no link. The reader's other checks are not repeated
    /// (the labels, `home_aliases`, `dest`, `node_dir`, `ssh_config`, the socket path's length, the caps on the number of entries): a file that breaks
    /// only those gets the live page with this Mac's sessions alone.
    public static func hasLinks(machineFile: Data?, linksFile: Data?) -> Bool {
        func object(_ data: Data?) -> [String: Any]? { data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } }
        guard let machine = object(machineFile), machine["tier"] as? String == "private", let own = machine["id"] as? String, MachineID.valid(own),
              let entries = object(linksFile)?["links"] as? [Any] else { return false }
        return entries.contains { entry in
            guard let link = entry as? [String: Any], link["tier"] as? String == "shared", let id = link["id"] as? String, MachineID.valid(id), id != own else { return false }
            switch (link["ssh"], link["socket"]) {
            case let (alias?, nil): return (alias as? String).map(RemoteTunnel.validAlias) ?? false
            case let (nil, socket?): return (socket as? String)?.hasPrefix("/") ?? false
            default: return false
            }
        }
    }

    /// The address of the live page on the server `url` is the embedded page of: same scheme, host, port, query and fragment, the live page's path.
    /// Any other address (a test's stand-in page, another server, a file) is returned as it is.
    public static func live(_ url: URL) -> URL {
        guard url.path == embeddedPath, var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        c.path = livePath
        return c.url ?? url
    }

    /// The answer sheet page that sits beside a reader page, at one conversation's sheets (`#s=` and the first eight characters of the session, as the page's own link to its sheet has them).
    /// The lite page's sheet is `sheet.html`, the embedded page's `questionnaire.html`, and the invented fixture reader has a small one of its own. nil for any other page, and for a session id the reader would not follow.
    public static func sheetAddress(besides page: URL, session: String) -> URL? {
        guard OpenAsk.validSession(session) else { return nil }
        let sheet: String
        switch page.lastPathComponent {
        case "index.html": sheet = "sheet.html"
        case "prototype.html": sheet = "questionnaire.html"
        case "fixture-reader.html": sheet = "fixture-sheet.html"
        default: return nil
        }
        // The bundle's resource URLs are relative to the app's own address: the answer is made from the whole address, or it would name no scheme.
        guard var c = URLComponents(url: page.absoluteURL, resolvingAgainstBaseURL: true) else { return nil }
        c.path = (c.path as NSString).deletingLastPathComponent + "/" + sheet
        c.query = nil
        c.fragment = "s=" + String(session.prefix(8))
        return c.url
    }

    /// An address the Reader view is asked to show (a link in the organizer or the Tasks board, a message link, a pin), as the view shows it: with the flag on, the embedded
    /// page's address is the live page's, hash kept, so no link loads the 86 MB page behind the flag's back; with it off, the address is exactly as given.
    public static func shown(_ url: URL, live isLive: Bool) -> URL { isLive ? live(url) : url }

    /// The saved preference that names the footprint log (`defaults write dev.local.conn conn.reader.footprintLog -string ~/conn-reader-footprint.log`), for an app opened from the Dock or
    /// Finder, which carries no shell variable.
    public static let footprintLogKey = "conn.reader.footprintLog"

    /// The footprint log's file: `CONN_FOOTPRINT_LOG` when it names one, else the saved preference; `~` is the home folder. nil: the log is off. It does not depend on the live-page flag: the week's trial also
    /// needs a day on the embedded page (`--no-reader-live-page`) in the same log, to compare the two. A scripted launch (a test) writes none.
    public static func footprintLogPath(environment: String?, saved: String?, scripted: Bool = false) -> String? {
        if scripted { return nil }
        for value in [environment, saved] {
            if let v = value?.trimmingCharacters(in: .whitespaces), !v.isEmpty { return (v as NSString).expandingTildeInPath }
        }
        return nil
    }

    /// What the status bar says about the footprint log: the file it writes, when one is named. With none named it says the log is off only when the live page was asked
    /// for (`setting` is true), so a week's trial is not spent with no log. A live page that is on only because the reader has links says nothing, and nor does a
    /// scripted launch.
    public static func footprintStatus(logPath: String?, setting: Bool?, scripted: Bool) -> String? {
        if let logPath { return "footprint log " + URL(fileURLWithPath: logPath).lastPathComponent }
        return setting == true && !scripted ? "footprint log off (\(footprintLogKey))" : nil
    }

    /// Whether the Reader view moves to another conversation by loading the page at its address (a new document, which lets go of the one before) instead of changing the address in place.
    /// The live page keeps every conversation it was moved to (the loader holds one parsed object for each, `hosted.js`), so with the flag on a move to another session loads: one object, not
    /// the sum of every conversation shown since the page opened (a tour of 18 conversations in place left 302 MB against 145 MB with a load for each move, in a lab). A move within the session
    /// already shown (a message in it) stays in place. With the flag off a move is in place whenever the page follows an address change, as before.
    public static func movesInPlace(live isLive: Bool, shown: String?, to fragment: String?) -> Bool {
        guard isLive else { return true }
        guard let target = StarSelection.sessionPrefix(inFragment: fragment) else { return true }
        return StarSelection.matches(conv: target, shown: shown)
    }

    /// Appends one line to the footprint log. The file is made readable by its owner alone (0600) whether it was made now or was there already; a log that cannot be written is skipped, never an error for Conn.
    public static func appendFootprint(_ line: String, to path: String) {
        let fm = FileManager.default
        if !fm.fileExists(atPath: path) { fm.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        guard let handle = try? FileHandle(forWritingTo: URL(fileURLWithPath: path)) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data((line + "\n").utf8))
    }

    /// One line of the Reader view's footprint log (`CONN_FOOTPRINT_LOG=<file>` or the saved preference `conn.reader.footprintLog`, README "The Reader view on the live page", the week's trial): when, which page the view
    /// loads, the Reader web process (its pid, its physical footprint, the number Activity Monitor shows, and the CPU time it has used in all, in seconds) and the rest of Conn's web content. `reader_mb=-` when the
    /// view is not loaded.
    public static func footprintLine(epoch: Int, live: Bool, readerPID: Int32?, readerBytes: UInt64?, readerCPUNanos: UInt64?, webBytes: UInt64, appBytes: UInt64, shownSession: String?) -> String {
        func mb(_ bytes: UInt64) -> String { String(Int((Double(bytes) / 1_048_576).rounded())) }
        return "\(epoch) page=\(live ? "live" : "embedded") reader_pid=\(readerPID.map(String.init) ?? "-") reader_mb=\(readerBytes.map(mb) ?? "-") reader_cpu_s=\(readerCPUNanos.map { String(Int(($0 / 1_000_000_000))) } ?? "-") web_mb=\(mb(webBytes)) app_mb=\(mb(appBytes)) session=\(shownSession.map { String($0.prefix(8)) } ?? "-")"
    }
}
