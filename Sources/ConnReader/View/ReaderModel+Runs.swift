// What the message bar's session chip says (parity row 83), handed to the bar's `SessionChipExtension`; the page's rules (`paintRuns`). The values are the
// entry's `runs_on` and, for a session running in a pane of this machine, the config folder the reader's `state` route names for that pane. Whether a pane
// runs the session is the route's to say too; a source with no routes, and another machine's conversation, go by the entry. Asking `state` is also what
// keeps the reader's server watching the Firstmate home records, where a new percentage or roll-over arrives with no log changing. A Watch column has no
// chip, as the web page's embed column has none.
import Foundation

extension ReaderModel {
    /// What the chip says of the conversation on screen, or nil for no chip.
    var runsSaid: SessionChip.Said? {
        guard hasPicker, let e = entry else { return nil }
        var live = e.pane != nil && e.paneLive
        var folder = "", far = ""
        if let machine = e.machine {
            live = live && FarRules.isUp(machine, in: machines)
            far = FarRules.label(of: machine, in: machines)
        } else if let panes = paneFolders {
            live = panes[e.id] != nil
            folder = panes[e.id] ?? ""
        }
        return SessionChip.view(runsOn: e.runsOn, folder: folder, live: live, far: far)
    }

    /// Hands the chip what it says now.
    func paintRuns() {
        guard let chip = bar?.extensions.lazy.compactMap({ $0 as? SessionChipExtension }).first else { return }
        chip.show(runsSaid, of: entry?.id)
    }

    /// Asks the `state` route, one read at a time and beside the look at the index, so a slow answer never holds the turns back.
    func beatPanes() {
        guard !readingPanes, hasPicker, bar != nil, entry != nil, source is ReaderRouteSource else { return }
        readingPanes = true
        Task { [weak self] in
            await self?.readPanes()
            self?.readingPanes = false
        }
    }

    /// The panes the reader's `state` route lists. A source with no routes has none; a failed read keeps what was known.
    public func readPanes() async {
        guard let routes = source as? ReaderRouteSource, let data = try? await routes.route("/api/transcript-reader/state") else { return }
        notePanes(data)
    }

    /// The config folder of each listed session's live pane, by the session's id ("" where the answer names none), from the answer of `state`.
    func notePanes(_ state: Data) {
        guard let answer = (try? JSONSerialization.jsonObject(with: state)) as? [String: Any] else { return }
        let fresh = (answer["panes"] as? [String: Any] ?? [:]).mapValues { ($0 as? [String: Any])?["folder"] as? String ?? "" }
        if paneFolders != fresh { paneFolders = fresh }
    }
}
