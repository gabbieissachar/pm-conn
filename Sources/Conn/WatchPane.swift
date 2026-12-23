// What a Watch column's content answers to (ROADMAP N140). A column shows one conversation: today on the reader's lite page (`WebBox`), and with the
// native reader's setting on in a native pane (`NativeColumnPane`). `WatchModel` asks a column only these things, so the placement rule, hide, the
// cue and the rest do not care which kind it holds.
import Foundation

@MainActor
protocol WatchPane: AnyObject {
    /// The session the column shows now (nil until it knows).
    var shownSession: String? { get }
    /// The person used the column (a click or a key in it): the model counts it for the least-recently-used order.
    var onUse: (() -> Void)? { get set }
    /// A link in the column named another session (session, reply, Cmd held). Only the web page draws such links today.
    var onSessionLink: ((String, String?, Bool) -> Void)? { get set }
    /// Show a conversation here, at its newest turn or at one turn. With `reload` the old conversation must not stay in memory.
    func show(session: String, message: String?, reload: Bool)
    /// Blur the content and take no click or key (or undo it).
    func setContentHidden(_ on: Bool)
    /// Put the column on its newest reply; `then` runs when it has landed (or gave up), where the blur is lifted.
    func landOnLastReply(session: String, then: @escaping () -> Void)
    func reload()
    /// Let go of the content. The pane is not used again.
    func letGo()
}

extension WebBox: WatchPane {
    func show(session: String, message: String?, reload: Bool) { showConversation(session, message: message, reload: reload) }
    func landOnLastReply(session: String, then: @escaping () -> Void) { landOnLastReply(session: session, attempt: 0, then: then) }
    func letGo() { release() }
}
