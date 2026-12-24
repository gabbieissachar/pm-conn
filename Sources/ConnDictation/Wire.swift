// The messages between a page's message box and Conn, as plain dictionaries (a WKScriptMessage's body and the arguments of a script call). This is only the
// shape of the conversation: the engine does not know a page exists. The page is outside Conn's trust, so every message type is listed, every string is
// capped and anything else is refused.
import Foundation

public enum DictationPageMessage: Equatable, Sendable {
    /// The script loaded in a box.
    case hello
    /// The mic button went down. While hands-free is on, the same click is what stops it.
    case start
    /// The mic button went up. `heldFor` is how long it was down in seconds, as the page measured it (a tap is under `PushToTalk.tapSeconds`); nil when the page cannot say, which is a hold.
    case stop(heldFor: TimeInterval?)
    /// Enter or Send in the box while hands-free is on: stop it and keep its words.
    case finish
    /// Escape during a press.
    case cancel
    /// The EN/VI chip was clicked: the language the next press uses.
    case language(DictationLanguage)
    /// The registered session names the page read from its server (`fm-session list`).
    case names([String])
    /// An edit of dictated text settled (Send, leaving the box, the next press): see `ReplacementLearner`.
    /// `edited` is true only when the box got real keyboard or pointer input since the words landed (the page's script checks `isTrusted`), so a page's own script cannot teach the table.
    case settle(landed: String, final: String, start: Int, end: Int, cleaned: Bool, edited: Bool)
    /// Whether a press on this page has a box to go into (the page's own message box, or a registered box that has the keyboard focus). The chord starts the microphone only for a page that said yes.
    case target(Bool)
    /// The "Open System Settings" button on the "cannot use the microphone" note.
    case openSettings

    public static let maxText = 20_000
    public static let maxNames = 200
    /// The longest hold the page may report, in milliseconds: anything above is taken as no number at all.
    public static let maxHeldMilliseconds = 3_600_000.0

    public static func decode(_ body: Any?) -> DictationPageMessage? {
        guard let d = body as? [String: Any], let type = d["type"] as? String else { return nil }
        switch type {
        case "hello": return .hello
        case "start": return .start
        case "stop":
            // The page is outside Conn's trust: a hold time that is not a plain, finite, small number is no hold time (a hold).
            let ms = (d["held"] as? NSNumber)?.doubleValue
            return .stop(heldFor: ms.flatMap { $0.isFinite && $0 >= 0 && $0 <= maxHeldMilliseconds ? $0 / 1000 : nil })
        case "finish": return .finish
        case "cancel": return .cancel
        case "lang":
            guard let raw = d["lang"] as? String, let l = DictationLanguage(rawValue: raw) else { return nil }
            return .language(l)
        case "names":
            guard let list = d["names"] as? [Any] else { return nil }
            return .names(list.prefix(maxNames).compactMap { ($0 as? String).map { String($0.prefix(DictationNames.maxLength * 2)) } })
        case "settle":
            guard let landed = d["landed"] as? String, let final = d["final"] as? String, landed.utf16.count <= maxText, final.utf16.count <= maxText,
                  let start = (d["start"] as? NSNumber)?.intValue, let end = (d["end"] as? NSNumber)?.intValue,
                  start >= 0, end >= start, end <= landed.utf16.count else { return nil }
            return .settle(landed: landed, final: final, start: start, end: end, cleaned: (d["cleaned"] as? Bool) ?? false, edited: (d["edited"] as? Bool) ?? false)
        case "target":
            guard let on = d["on"] as? Bool else { return nil }
            return .target(on)
        case "openSettings": return .openSettings
        default: return nil
        }
    }
}

public enum DictationPageState: String, Sendable, Equatable {
    case idle, preparing, listening, finishing, cleaning
}

public enum DictationPageEvent: Equatable, Sendable {
    /// What the page needs to draw its controls.
    /// `synthetic`: a check's own events (made by script, so not "trusted" by the browser) are accepted. Always false in a person's launch.
    case config(language: DictationLanguage, chord: String, synthetic: Bool = false)
    /// `handsFree`: the press in this state is hands-free (listening goes on until it is stopped), so the page shows it and says how to stop.
    /// `settings`: the note is about the microphone being off for Conn, so the page adds an "Open System Settings" button and keeps the note until it is cleared.
    case state(DictationPageState, note: String?, warn: Bool, handsFree: Bool = false, settings: Bool = false)
    /// The words so far: `settled` will not change, `live` may.
    case text(settled: String, live: String)
    /// The press is over and this is what was heard, after the replacement table. `press` numbers the press, so a cleanup's answer that comes after the next press began is told from this one's.
    case done(text: String, press: Int = 0)
    /// A cleanup pass's answer, as a word diff of the dictated words (`cleaned` is the full replacement text).
    case proposal(pass: String, title: String, cleaned: String, diff: [DiffSegment], press: Int = 0)
    case note(String, warn: Bool)

    /// The dictionary a script call receives (`callAsyncJavaScript` converts it to a JavaScript object).
    public var json: [String: Any] {
        switch self {
        case let .config(language, chord, synthetic):
            return ["e": "config", "lang": language.rawValue, "chord": chord, "synthetic": synthetic]
        case let .state(state, note, warn, handsFree, settings):
            var d: [String: Any] = ["e": "state", "s": state.rawValue, "warn": warn, "hands": handsFree]
            if settings { d["settings"] = true }
            if let note = note { d["note"] = note }
            return d
        case let .text(settled, live):
            return ["e": "text", "settled": settled, "live": live]
        case let .done(text, press):
            return ["e": "done", "text": text, "press": press]
        case let .proposal(pass, title, cleaned, diff, press):
            return ["e": "proposal", "pass": pass, "title": title, "cleaned": cleaned, "diff": diff.map { ["op": $0.op.rawValue, "text": $0.text] }, "press": press]
        case let .note(text, warn):
            return ["e": "note", "text": text, "warn": warn]
        }
    }
}
