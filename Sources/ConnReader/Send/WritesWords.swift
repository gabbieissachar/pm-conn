// The words of the native reader's writes switch and of the bar's one line above the box (slice Q1, README "The native reader"). Writes are on by default (the owner's call E13);
// when the switch is off, the bar says so in one line with a Turn on button and every other write control uses one sentence, so nothing in the reader points at a setting no screen
// shows. The "To <name> · state" line is the page's own (`renderDock`): its state words are the page's `PANE_STATES`, which are not the sidebar's. Foundation only: macOS and iOS.
import Foundation

public enum WritesWords {
    /// The bar's one line while sending is off. The box stays editable (the draft is kept) and a Turn on button sits beside it.
    public static let barOff = "Sending is off in the native reader"
    /// What every other write control says when writes are off: Pin, Hide, Queue, the star and the answer sheet's Send, as a tooltip or a note.
    public static let controlOff = "Writes are off in the native reader. Turn them on to send, star, pin, hide or queue."
    /// The button that turns writes on again.
    public static let turnOn = "Turn on"
    /// The result of a message that was held in its Undo window when writes were turned off: it did not leave, and its words stay in the box.
    public static let heldAndOff = "Sending was turned off before this message left. Nothing was sent."
    /// What the bar says when Turn on (or the menu, or Settings) cannot turn writes on: a scripted launch that is not a fixture launch never gets the owner's real reader by default.
    public static let cannotTurnOn = "Writes cannot be turned on in a scripted launch. Start Conn with --native-reader-writes to allow them."
    /// The badge's tooltip when it says `read-only`: the reason, in the one sentence.
    public static let readOnlyTip = controlOff
    /// The badge's tooltip in the other three states (the page's `renderLive` words for a copy that can write).
    public static let liveTip = "Refreshes itself, follows Herdr and can send replies"
}

/// The words the page writes for what a pane is doing (`PANE_STATES` in `template.html`, in lower case as the "To X" line uses them). The sidebar's own word for a blocked
/// agent is "needs you"; the page's is "waiting for you".
public enum StateWords {
    /// The page's word for Herdr's raw state, or nil when the app cannot tell which pane runs the conversation.
    public static func line(_ raw: String?) -> String? {
        guard let raw else { return nil }
        switch raw {
        case "working": return "working"
        case "blocked": return "waiting for you"
        case "done": return "done"
        case "idle": return "idle"
        default: return "unknown"
        }
    }
}

/// The bar's line above the box, in the page's words.
public enum BarLine {
    /// `To <name> · <state>`, then ` · N photos` and ` · sending…` while a send is under way (`renderDock`). A pane whose state the app cannot tell leaves the state out.
    public static func to(name: String, state: String?, photos: Int = 0, sending: Bool = false) -> String {
        var line = "To \(name)"
        if let state, !state.isEmpty { line += " \u{00B7} \(state)" }
        if photos > 0 { line += " \u{00B7} \(photos) \(photos == 1 ? "photo" : "photos")" }
        if sending { line += " \u{00B7} sending\u{2026}" }
        return line
    }

    /// While the message is in its Undo window, the dock says (`renderDock`): `Sending in 5 s · Undo takes it back`.
    public static func held(left: Int, otherPhotos: Bool = false) -> String {
        "Sending in \(left) s \u{00B7} \(otherPhotos ? "these words may already be there with other photos \u{00B7} " : "")Undo takes it back"
    }
}
