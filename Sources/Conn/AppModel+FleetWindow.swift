// The fleet in the window (multi-machine slice H3b; README "Machines"): what the views read to draw machine groups, chips, dimmed rows and a status segment per machine. The rules are ConnCore's
// `FleetPresentation`; this file only supplies the facts (each machine's link, its words, when it last answered) and the two actions the lists need (open a space of a machine, open a row).
import SwiftUI
import ConnCore

extension Machine {
    /// This machine's facts for the window: how its link is doing, in one level and a few words.
    func facts() -> MachineFacts {
        var level: MachineLevel
        var reason: String
        var fixture = false
        switch link {
        case .live: (level, reason) = (.up, "")
        case .fixture: (level, reason, fixture) = (.up, "fixture data", true)
        case .connecting: (level, reason) = (.connecting, "connecting")
        case .reconnecting(let why): (level, reason) = (.down, "reconnecting (\(why))")
        }
        if let t = tunnel {
            // A machine of another computer: the tunnel's state comes first, and the Herdr link says the rest once the tunnel is up.
            let tunnelWords = RemoteStatusText.reason(for: t.state, alias: t.alias)
            if t.state.isUp {
                switch link {
                case .live: reason = tunnelWords
                case .connecting: reason = "tunnel up, connecting to Herdr"
                case .reconnecting(let why): reason = "tunnel up, Herdr: reconnecting (\(why))"
                case .fixture: reason = tunnelWords
                }
            } else {
                if case .connecting = t.state { level = .connecting } else { level = .down }
                reason = tunnelWords
            }
        }
        // A machine whose Herdr answers takes part in the order, so it is shown as up; the words above still say what the tunnel reports.
        if isLive { level = .up }
        return MachineFacts(id: id, label: label, level: level, reason: reason, lastSeen: isLive ? nil : lastSeen, fixture: fixture)
    }

    /// Whether the machine offers a Reconnect: its tunnel does, or, with no tunnel, its Herdr link is not answering.
    var offersReconnect: Bool {
        if let t = tunnel { return t.state.offersReconnect }
        return !isLive
    }

    func reconnect() {
        if let t = tunnel { t.reconnect() } else { store.reconnectNow() }
    }
}

extension AppModel {
    /// The fleet as the window shows it. Pass the `FleetView` a view already built to save building it twice. With one machine no facts are read: nothing in the window shows them.
    func presentation(_ view: FleetView? = nil) -> FleetPresentation {
        let f = view ?? fleet
        return FleetPresentation(view: f, facts: machines.count > 1 ? machines.map { $0.facts() } : [], collapsed: collapsedMachines)
    }

    /// The words the window knows a machine by: its label, else its id.
    func machineLabel(_ id: MachineID) -> String { machine(id)?.label ?? id.rawValue }

    /// Fold or unfold a machine's group in the SPACES list; the choice is kept.
    func toggleFold(_ id: MachineID) {
        if collapsedMachines.contains(id) { collapsedMachines.remove(id) } else { collapsedMachines.insert(id) }
        MachineFolds.save(collapsedMachines, to: Self.defaults)
    }

    /// The entries of the links file that were skipped (`MachineList.problems`), for the status bar's notice.
    var machineProblems: [String] { machineList.problems }

    // MARK: opening

    /// A click on a space in the grouped SPACES list. A machine that is down says why it cannot open. The selected machine's own spaces behave as they always did (including moving the Herdr
    /// client); another machine's space selects its agent by the same rule.
    func sidebarOpenWorkspace(_ id: String, on machine: MachineID) {
        let p = presentation()
        if p.isDown(machine) { toast(p.whyCannotOpen(machine)); return }
        if machine == selectedMachine.id { sidebarOpenWorkspace(id); return }
        selectWorkspace(id, on: machine)
    }

    /// `selectWorkspace` for a space of a machine other than the selected agent's. A workspace id is only unique inside one Herdr session, so the machine is part of the address. A space with no agent opens nothing.
    func selectWorkspace(_ id: String, on machineID: MachineID) {
        guard let m = machine(machineID) else { return }
        if machineID == selectedMachine.id { selectedWorkspaceID = id }
        if watchOn { return }     // a space is not a conversation: Watch keeps its columns
        let agents = m.shownSnapshot.agents(in: id)
        if let a = agents.first(where: { $0.id == selectedRef }) ?? agents.first { select(a.id) }
    }

    /// A click on a row of the AGENTS list. A machine that is down says why it cannot open and the row does nothing else; every other row does what it always did.
    func openAgentRow(_ a: Agent) {
        let p = presentation()
        if p.isDown(a.machine) { toast(p.whyCannotOpen(a.machine)); return }
        sidebarOpenAgent(a)
    }
}
