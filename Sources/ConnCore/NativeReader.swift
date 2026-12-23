// The native reader (ROADMAP L2) in the Reader column, behind a setting that is off by default (the owner's answer at plan review:
// a setting in the Reader column; the web page stays the default and the Watch columns stay web). Its writes setting is on by default
// when the native reader is on (the owner's call E13, 2026-12-19, which reversed O1) and stays as an off switch. This is the rule the
// settings and the background cache follow, pure so it has unit tests.
import Foundation

public enum NativeReader {
    /// The saved preference (`defaults write dev.local.conn conn.reader.native -bool YES`).
    public static let defaultsKey = "conn.reader.native"
    /// The saved preference for writing through the reader's own routes (`defaults write dev.local.conn conn.reader.native.writes -bool YES`): pins,
    /// stars, hidden turns, the read-later queue, task marks, photos and sends, as the reader's page does (ROADMAP N132; on by default since E13).
    public static let writesKey = "conn.reader.native.writes"
    /// The saved choice of copy on select (slice C5): `defaults write dev.local.conn conn.reader.native.copyOnSelect -bool NO` turns it off. On when unset; the
    /// toggle in the reader's header writes it.
    public static let copyOnSelectKey = "conn.reader.native.copyOnSelect"
    /// What the header's chevron was last set to (slice Q4); absent until it is pressed, and then the column's width decides.
    public static let headerOpenKey = "conn.reader.native.headerOpen"
    /// How the Documents view is browsed (slice Q10): Groups or Folder, the grouping and the pinned folders' fold, as JSON.
    public static let documentsChoiceKey = "conn.reader.native.documents"
    /// How a table draws (`defaults write dev.local.conn conn.reader.tables -string drawn` for the CoreText table; anything else is the grid).
    public static let tablesKey = "conn.reader.tables"
    /// At most this many conversations are kept warm in the build cache.
    public static let warmLimit = 20

    /// The setting for a launch. First that is set wins: the launch (`--native-reader`, `--no-native-reader`), the environment
    /// (`CONN_NATIVE_READER`, 1/true/yes/on or 0/false/no/off), the saved preference; otherwise off.
    public static func flag(launch: Bool?, environment: String?, saved: Bool?) -> Bool {
        ReaderSwitchReading.read(launch: launch, environment: environment, saved: saved).value   // the rule is written once, in `ReaderSettings.swift`, where Settings also asks what decided
    }

    /// The writes setting for a launch, by the same rule as `flag`: the launch (`--native-reader-writes`, `--no-native-reader-writes`), the
    /// environment (`CONN_NATIVE_READER_WRITES`), the saved preference; otherwise **on** (E13: the page always sends, so the native reader does
    /// too). Off means the model holds no writer at all. A scripted launch that is not a fixture launch is guarded by `writesReading`.
    public static func writesFlag(launch: Bool?, environment: String?, saved: Bool?) -> Bool {
        ReaderSwitchReading.read(.writes, launch: launch, environment: environment, saved: saved).value
    }

    /// The writes switch as one launch reads it, with the guard that keeps an agent's scripted run from the owner's real reader now that the standard
    /// value is on: a scripted launch that is not a fixture launch gets writes only when the launch option or the environment variable asks for them
    /// (the built-in default and a saved value, which a test domain may hold from an earlier run, do not count). The answer is off, decided by the
    /// standard value, so what Settings says is what runs. A fixture launch holds a writer that sends nothing and is not guarded.
    public static func writesReading(launch: Bool?, environment: String?, saved: Bool?, scripted: Bool, fixture: Bool) -> ReaderSwitchReading {
        let reading = ReaderSwitchReading.read(.writes, launch: launch, environment: environment, saved: saved)
        guard scripted, !fixture, reading.value, reading.decider != .launchOption, reading.decider != .environment else { return reading }
        return ReaderSwitchReading(value: false, decider: .standard)
    }

    /// Whether this launch may build a real writer for the live switch (Turn on, the menu, Settings): a person's launch and a fixture launch always (a fixture's writer sends nothing), a
    /// scripted launch that is not a fixture launch only when the guarded reading (`writesReading`) is on, which only the launch option or the environment variable can make it.
    public static func mayBuildWriter(fixture: Bool, scripted: Bool, reading: ReaderSwitchReading) -> Bool { fixture || !scripted || reading.value }

    /// Which writer the native reader's model holds at launch (the app turns this into a `ReaderWriter`): none when the writes setting is off; when it is on, a fixture launch
    /// the one that sends nothing, so a check never touches a network, and any other launch the real one. A fixture launch is never `.reader`, whatever the setting says.
    public enum WriterKind: Equatable { case none, fixture, reader }
    public static func writerKind(fixture: Bool, writes: Bool) -> WriterKind { writes ? (fixture ? .fixture : .reader) : .none }

    /// The sessions whose conversations the build cache keeps warm (the owner's answer K4): the sidebar's agents in its order, then
    /// the starred ones, each once, at most `limit`. Empty and malformed ids are left out.
    public static func warmList(agents: [String?], starred: [String], limit: Int = warmLimit) -> [String] {
        var out: [String] = []
        var seen = Set<String>()
        for s in agents.compactMap({ $0 }) + starred where OpenAsk.validSession(s) && !seen.contains(s) {
            seen.insert(s); out.append(s)
            if out.count == limit { break }
        }
        return out
    }
}
