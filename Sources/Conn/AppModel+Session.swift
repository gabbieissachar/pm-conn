// Which Herdr session Conn shows: the launch rule, the chooser's list and a person's pick (README "Choosing the Herdr session"). The pure rules, the words and the saved list are
// ConnCore's (`SessionChoice`, `SessionAskReason`, `SessionMemory`, `HerdrSessions`); the switch itself, which resets everything tied to one session's pane ids, is
// `connectSession` in AppModel.swift, because it reaches that file's private state.
import SwiftUI
import ConnCore

/// What Conn is doing about its Herdr session.
enum SessionPhase: Equatable {
    /// The launch rule is reading Herdr's list.
    case resolving
    /// A session is connected (`AppModel.endpoint`).
    case connected
    /// None is: the status bar and the Herdr client view say why and offer the chooser.
    case choosing(SessionAskReason)
}

extension AppModel {
    /// Why Conn is asking, when it is.
    var sessionReason: SessionAskReason? {
        if case .choosing(let why) = sessionPhase { return why }
        return nil
    }

    /// The rows of the chooser: Herdr's own list, running sessions first. Empty until the first reading comes in.
    var sessionRows: [HerdrSessionInfo] {
        if case .sessions(let all)? = sessionListing { return all }
        return []
    }

    /// Why the list could not be read, when it could not.
    var sessionListFailure: String? {
        if case .failed(let why)? = sessionListing { return why }
        return nil
    }

    /// The launch rule for a launch with no `--session` (`SessionChoice.start`): read Herdr's list off the main thread, then connect to the session chosen last time if it is running, else
    /// to the only running one, else ask. An automatic pick is not remembered; only a person's pick is.
    func resolveSession() {
        sessionPhase = .resolving
        readSessionList { [weak self] listing in
            guard let self = self, self.sessionPhase == .resolving else { return }
            self.applyLaunchRule(listing)
        }
    }

    private func applyLaunchRule(_ listing: SessionListing) {
        switch SessionChoice.start(explicit: nil, remembered: SessionMemory.load(from: Self.defaults, key: sessionMemoryKey), listing: listing) {
        case .use(let name): connectSession(name, remember: false)
        case .ask(let why): sessionPhase = .choosing(why)
        }
    }

    /// Read Herdr's list again (the chooser opening, its refresh button). While Conn is asking, the launch rule is applied to the new reading, so a session that has started since, and
    /// is the only one or the one chosen last time, is picked up, and the words always say what the list says.
    func refreshSessionList() {
        readSessionList { [weak self] listing in
            guard let self = self, case .choosing = self.sessionPhase else { return }
            self.applyLaunchRule(listing)
        }
    }

    /// One reading of the list, off the main thread, one at a time. `then` runs on the main thread with the reading, after it is stored.
    private func readSessionList(then done: @escaping @MainActor (SessionListing) -> Void) {
        guard !sessionListLoading, !endpoint.isRemote else { return }       // a remote copy has one endpoint and never asks this Mac's Herdr what it runs
        sessionListLoading = true
        let endpoint = config.endpoint(forSession: "")
        let lister = sessionLister
        Task { [weak self] in
            let listing = await Task.detached(priority: .userInitiated) { lister(endpoint) }.value
            guard let self = self else { return }
            self.sessionListLoading = false
            self.sessionListing = listing
            done(listing)
        }
    }

    /// A person's pick: a row of the chooser, a Cmd+K row, the menu. Connects to that session (moving the Herdr client pane if it is running) and remembers it for the next launch.
    /// A stopped session and a name Conn cannot hand to Herdr are not switched to. The session already shown is not reconnected, but the pick still counts: it is remembered, so a launch
    /// that opened it by a rule or by `--session` can be made the one to open next time. Returns whether Conn is on that session now.
    @discardableResult
    func chooseSession(_ name: String) -> Bool {
        // A remote copy has one endpoint, the tunnel: it never switches to a session of this Mac.
        guard !endpoint.isRemote else { toast("This copy shows the machine \(endpointName); it does not switch sessions"); return false }
        if sessionPhase == .connected, name == endpoint.session {
            sessionChooserShown = false
            let saved = SessionMemory.load(from: Self.defaults, key: sessionMemoryKey)
            if HerdrSessions.usableName(name), saved != [name] + tickedSessions {
                rememberSessions(shown: name)
                if saved.first != name { toast("Session \(name) will open next time") }
            }
            return true
        }
        guard HerdrSessions.usableName(name) else { toast("Conn cannot use a session named \(name)"); return false }
        if let row = sessionRows.first(where: { $0.name == name }), !row.selectable { toast("Session \(name) is not running"); return false }
        let switching = sessionPhase == .connected
        let restoredHeld = connectSession(name, remember: true)
        toast(switching ? "Switched to session \(name)" : "Opened session \(name)", detail: restoredHeld ? "The message you were sending is back in the box" : nil)
        return true
    }

    /// The Cmd+K rows for Herdr sessions: the running ones other than the one shown, when the text asks for sessions ("session", "herdr") or names one, and, while no session is
    /// connected, all of them (the switcher would otherwise have nothing to show).
    func switcherSessions(matching query: String) -> [HerdrSessionInfo] {
        let others = sessionRows.filter { $0.selectable && !(sessionPhase == .connected && $0.name == endpoint.session) }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        if q.isEmpty { return sessionPhase == .connected ? [] : others }
        let asksForSessions = q.count >= 3 && ("session".hasPrefix(q) || "herdr session".hasPrefix(q) || q.hasPrefix("session") || q.hasPrefix("herdr"))
        return others.filter { asksForSessions || (q.count >= 2 && $0.name.lowercased().contains(q)) }
    }

    /// The scripted launch's hook (`--session-pick`): each name through `chooseSession`, as a click would, two seconds apart, with a line per pick on standard output.
    func runSessionPicks(_ names: [String]) async {
        for name in names {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            refreshSessionList()
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let ok = chooseSession(name)
            print("session-pick: \(name) -> \(ok ? "now on \(endpoint.session)" : "refused")")
        }
    }
}
