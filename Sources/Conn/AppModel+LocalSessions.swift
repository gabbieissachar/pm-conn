// Several sessions of this Mac at once (multi-machine slice H3d; README "Choosing the Herdr session"). The session Conn shows stays the first machine; each session ticked in the chooser is a
// machine of its own (`Machine.Kind.local`), added and removed while Conn runs. Its panes are read as text and the Herdr client view does not show it, as for any machine but the first; its
// sending is its own, off until turned on for it (`AppModel+Sending.swift`). The pure rules and the saved list are ConnCore's (`LoadedSessions`, `SessionMemory`).
import SwiftUI
import ConnCore

extension AppModel {
    /// The sessions of this Mac loaded beside the one shown, in the order they were ticked.
    var tickedSessions: [String] { machines.filter { $0.kind == .local }.map { $0.endpoint.session } }

    /// What the window counts the fleet in: with a session of this Mac ticked they are sessions, not computers.
    var fleetNoun: String { tickedSessions.isEmpty ? "machines" : "sessions" }

    /// The sessions a stand-in machine of a fixture launch already shows: they are loaded, and are not loaded a second time.
    var standInSessions: [String] { machines.dropFirst().filter { $0.kind == .standIn }.map { $0.endpoint.session } }

    /// How many sessions can be ticked: the fleet holds `Fleet.maxMachines`, and the first machine and the other computers come first.
    var tickedSessionLimit: Int { Fleet.maxMachines - machines.filter { $0.kind != .local }.count }

    /// Load exactly `names` beside the session shown. A session that stays keeps its machine, store and id; a new one starts; the others stop.
    func setTickedSessions(_ names: [String]) {
        guard !endpoint.isRemote else { return }          // a `--remote` copy has one endpoint and shows no session of this Mac
        let taken = [endpoint.session] + standInSessions
        let (want, leftOut) = LoadedSessions.fitting(SessionMemory.clean(names).filter { !taken.contains($0) }, limit: tickedSessionLimit)
        // Only a saved list can be too long (a tick past the limit is refused): the next save drops what is not loaded, so say it.
        if !leftOut.isEmpty { toast("Conn shows at most \(Fleet.maxMachines) sessions and machines together", detail: "Not loaded: \(leftOut.joined(separator: ", "))") }
        let old = machines.filter { $0.kind == .local }
        guard old.map({ $0.endpoint.session }) != want else { return }
        let others = machines.filter { $0.kind != .local }
        let staying = old.filter { want.contains($0.endpoint.session) }
        var ids = Set((others + staying).map(\.id))
        var added: [Machine] = []
        let ticked: [Machine] = want.map { name in
            if let m = staying.first(where: { $0.endpoint.session == name }) { return m }
            let id = Fleet.localMachineID(forSession: name, taken: ids)
            ids.insert(id)
            let m = Machine(id: id, label: name, order: 0, kind: .local, endpoint: config.endpoint(forSession: name), tunnel: nil)
            added.append(m)
            return m
        }
        for m in old where !ticked.contains(where: { $0 === m }) { unload(m) }
        // The first machine, then this Mac's ticked sessions, then the other computers.
        let all = Array(others.prefix(1)) + ticked + Array(others.dropFirst())
        for (i, m) in all.enumerated() { m.order = i }
        machines = all
        // `setUpSending` ran before these machines were there: a choice remembered for one of them comes back here.
        for m in added { watchMachine(m); restoreSending(m); startMachine(m) }
    }

    /// Stop a ticked session's machine and let go of everything that read it: a machine loaded later can take the same id.
    private func unload(_ m: Machine) {
        m.subscriptions.removeAll()
        m.stop()
        forgetMachine(m.id)
        for (slot, pane) in [(PaneSlot.primary, primary), (.secondary, secondary)] where paneSlotMachine[slot] == m.id {
            pane.configure(pane: nil, size: nil)
            paneSlotMachine[slot] = primaryMachineID
            pane.replaceSource(makeSource())
        }
        for slot in [PaneSlot.primary, .secondary] where history(for: slot)?.ref.machine == m.id { closeHistory(slot) }
    }

    /// A tick in the chooser: a person's choice, saved with the session shown.
    func setSessionTicked(_ name: String, _ on: Bool) {
        guard sessionPhase == .connected, !endpoint.isRemote, name != endpoint.session else { return }
        var names = tickedSessions
        if on {
            guard !names.contains(name), !standInSessions.contains(name) else { return }
            guard HerdrSessions.usableName(name), sessionRows.first(where: { $0.name == name })?.selectable != false else { toast("Session \(name) is not running"); return }
            guard names.count < tickedSessionLimit else { toast("Conn shows at most \(Fleet.maxMachines) sessions and machines together"); return }
            names.append(name)
        } else {
            names.removeAll { $0 == name }
        }
        setTickedSessions(names)
        rememberSessions(shown: endpoint.session)
        snapshotChanged()                                 // the selection, the counts and the panes follow at once
    }

    /// Save the session shown and the ticked ones. With a shown name that cannot be saved nothing is saved, or the first ticked one would be read as the shown one.
    func rememberSessions(shown: String) {
        guard HerdrSessions.usableName(shown) else { return }
        SessionMemory.save([shown] + tickedSessions, to: Self.defaults, key: sessionMemoryKey)
    }
}
