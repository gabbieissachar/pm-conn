// `--ui-check` steps for sending per machine (multi-machine slice H3c; README "Safety model"), on the fleet's stand-ins only.
//
//   CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=fleet ./run.sh --fixture --fixture-machines 2 --ui-check               (the steps below run as part of the fleet check)
//   CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=sending-write ./run.sh --fixture --fixture-machines 2 --ui-check       then, a second launch from the same checkout:
//   CONN_TEST_DEFAULTS=NAME CONN_UI_CHECK_ONLY=sending-read ./run.sh --fixture --fixture-machines 2 --ui-check        (it restores the choice, then forgets it)
//
// What it proves: the dialog names the machine and keeps it while the selection moves; turning sending on for the second machine types into that machine's stand-in and never the first's;
// turning it off stops it and forgets it; the choice comes back at the next launch, for the very machine it was given for and no other.
import SwiftUI
import ConnCore

@MainActor
enum FleetSendingCheck {
    private static func typed(_ machine: Machine, _ pane: String) -> [String] {
        guard let sock = UnixLineSocket(path: machine.endpoint.socketPath) else { return ["<no socket>"] }
        defer { sock.close() }
        guard sock.writeLine(["id": "sending-check", "method": "fake.dump", "params": ["pane_id": pane]]), let reply = sock.readJSON(timeout: 5),
              let sent = (reply["result"] as? [String: Any])?["sent"] as? [String] else { return ["<no reply>"] }
        return sent
    }

    private static func saved(_ model: AppModel) -> [String: String] { SendingMemory.load(from: AppModel.defaults, key: model.sendingMemoryKey) }

    static func run(model: AppModel, second: Machine, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        func until(_ timeout: Double = 30, _ done: () -> Bool) async -> Bool { var t = 0.0; while !done() && t < timeout { await wait(0.1); t += 0.1 }; return done() }
        let first = model.primaryMachine
        let pane = "w01:p2"
        let there = AgentRef(machine: second.id, pane: pane), here = AgentRef(machine: first.id, pane: pane)
        let firstWasOn = first.sendingOn
        let savedMode = model.mode

        // The dialog names the machine it was asked for, and keeps it.
        model.askToTurnOnSending(second.id)
        model.select(here); await wait(0.3)
        report("the dialog names the machine and keeps it when the selection moves to another machine",
               model.sendingDialogShown && model.confirmSendingTo == second.id && model.sendingDialogTitle.hasSuffix("on \(second.id.rawValue)?"), model.sendingDialogTitle)
        model.sendingDialogShown = false
        report("closing the dialog turns nothing on", !second.sendingOn && saved(model)[second.id.rawValue] == nil, "on=\(second.sendingOn)")

        // On, for the second machine only.
        model.enableWrites(second.id)
        report("turning sending on for the second machine turns it on there only, and remembers it", second.sendingOn && first.sendingOn == firstWasOn && saved(model)[second.id.rawValue] != nil,
               "second=\(second.sendingOn) first=\(first.sendingOn) saved=\(saved(model).keys.sorted())")
        model.agentViewEnabled = true; model.mode = .agent
        model.select(there); await wait(0.5)
        report("the compose box names the machine", model.selectedAgent.map { model.composePlaceholder(for: $0).hasSuffix("on \(second.id.rawValue)") } == true, model.selectedAgent.map { model.composePlaceholder(for: $0) } ?? "-")
        let firstBefore = typed(first, pane)
        let text = "sending check: to the second machine"
        model.compose = text
        model.send()
        let arrived = await until { typed(second, pane).contains { $0.contains(text) } }
        report("the text is typed into the second machine's pane and not into the first machine's pane of the same id", arrived && typed(first, pane) == firstBefore,
               "second=\(typed(second, pane)) first=\(typed(first, pane))")

        // A key goes the same way: the second machine's agent that needs you takes it, the first machine's pane of the same id does not.
        let asking = AgentRef(machine: second.id, pane: "w01:p1")
        if let agent = model.fleet.agent(asking), agent.state == .blocked {
            let firstKeys = typed(first, "w01:p1")
            model.requestKey(.down, for: agent)
            let pressed = await until { typed(second, "w01:p1").contains("<down>") }
            report("an answer key is pressed in the second machine's pane only", pressed && typed(first, "w01:p1") == firstKeys, "second=\(typed(second, "w01:p1")) first=\(typed(first, "w01:p1"))")
        } else {
            report("an answer key is pressed in the second machine's pane only", false, "the second machine's w01:p1 is not waiting")
        }

        // Off: it stops, and it is forgotten.
        model.disableWrites(second.id)
        var refused = false
        do { try second.client.sendInput(pane: pane, text: "x") } catch HerdrError.writeRefused { refused = true } catch {}
        report("turning it off refuses the next write to that machine, forgets the choice and leaves the first machine as it was",
               refused && !model.writesEnabled(for: there) && saved(model)[second.id.rawValue] == nil && first.sendingOn == firstWasOn, "refused=\(refused) saved=\(saved(model).keys.sorted())")

        // Turned off during the undo window: nothing is typed, and the refusal names the machine.
        model.enableWrites(second.id)
        model.select(there); await wait(0.3)
        let beforeRefused = typed(second, pane)
        model.compose = "sending check: taken back"
        model.send()
        model.disableWrites(second.id)
        _ = await until { if case .failed = model.held?.phase { return true }; return false }
        var why = ""
        if case .failed(let reason)? = model.held?.phase { why = reason }
        report("a message held while sending is turned off is not typed, and the refusal names the machine",
               why == "sending to \(model.sendingName(second.id)) is off" && typed(second, pane) == beforeRefused, why)
        model.compose = ""

        // What a launch does: a client with sending off, then the remembered choice.
        model.enableWrites(second.id)
        let identity = model.sendingIdentity(second)
        second.setSending(false)
        model.restoreSending(second)
        report("the remembered choice comes back for the same machine", second.sendingOn && identity != nil, "on=\(second.sendingOn)")
        second.setSending(false)
        SendingMemory.remember((identity ?? "") + " another machine", for: second.id, in: AppModel.defaults, key: model.sendingMemoryKey)
        model.restoreSending(second)
        report("a choice saved for something else under the same id is not used", !second.sendingOn, "on=\(second.sendingOn)")
        report("a saved choice that is not in force is offered to be forgotten", model.savedSendingNotInForce.contains(second.id), "\(model.savedSendingNotInForce)")
        model.disableWrites(second.id)
        report("and forgetting it removes it", !model.savedSendingNotInForce.contains(second.id) && saved(model)[second.id.rawValue] == nil, "\(model.savedSendingNotInForce)")
        model.mode = savedMode
    }

    /// The first of two launches: leave sending on for the second machine.
    static func writeLaunch(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.machines.count > 1 else { print("ui-check: SKIP sending-write (needs --fixture --fixture-machines 2)"); return }
        let second = model.machines[1]
        model.enableWrites(second.id)
        report("sending is left on for the second machine for the next launch", second.sendingOn && saved(model)[second.id.rawValue] != nil, "saved=\(saved(model).keys.sorted())")
    }

    /// The second launch: the choice is back with nothing clicked. It forgets it afterwards.
    static func readLaunch(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        guard model.config.fixture, model.machines.count > 1 else { print("ui-check: SKIP sending-read (needs --fixture --fixture-machines 2)"); return }
        let second = model.machines[1]
        report("after a relaunch sending is on again for the second machine", second.sendingOn && model.writesEnabled(for: AgentRef(machine: second.id, pane: "w01:p1")), "on=\(second.sendingOn) saved=\(saved(model).keys.sorted())")
        model.disableWrites(second.id)
        report("and turning it off forgets it", !second.sendingOn && saved(model)[second.id.rawValue] == nil, "saved=\(saved(model).keys.sorted())")
    }
}
