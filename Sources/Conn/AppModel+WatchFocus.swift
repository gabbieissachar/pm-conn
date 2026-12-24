// Watch focus (README "Watch view", "Hiding a column"): what the column model needs from the app to tell that a hidden session's turn has ended.
// The rule itself is `WatchAttention` (ConnCore); what is kept is `WatchModel.attention`.
import SwiftUI
import ConnCore

extension AppModel {
    /// A session's state as Conn already shows it: the agent's (Herdr's, with a permission prompt Herdr did not call blocked shown as needing you) for a reader session,
    /// the extension's for a column of its own. Nil when there is none to go by: such a column never raises a cue.
    func wireWatchFocus() {
        watch.stateOf = { [weak self] session in
            guard let self = self else { return nil }
            if self.ext.ownsColumn(session) { return self.ext.columnState(session) }
            return self.agent(forSession: session)?.state
        }
        // What began the run a hidden session finished: a watcher alert's turn is not a reply waiting. The reader's glance feed says (an extension's column is not in it); it is read afresh, because
        // the feed is rebuilt a moment after a log changes and the end of a run is looked at once a second while it has not caught up.
        watch.startedBy = { [weak self] session, since in
            guard let self = self, !self.ext.ownsColumn(session), self.farSessions.conversation(session) == nil else { return .unknown }
            self.stars.refresh()
            return self.stars.starts.start(of: session, since: since)
        }
    }
}
