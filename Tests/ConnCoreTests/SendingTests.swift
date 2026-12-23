// Sending per machine (multi-machine slice H3c): a policy, a gate and a ledger that belong to one machine, the remembered choice bound to what the machine is, and the working-folder rule.
// Stand-ins only: a UserDefaults suite of the test's own, the stand-in Herdr and the stand-in ssh.
import Testing
import Foundation
@testable import ConnCore
import FakeHerdrKit

private let far = MachineID("mbp")!
private let other = MachineID("mac2")!

private func agent(_ pane: String = "w1:p1", machine: MachineID = .local, state: AgentState = .working, cwd: String = "/tmp") -> Agent {
    Agent(pane: pane, machine: machine, name: "a-\(pane)", harness: "claude", state: state, workspaceID: "w1", tabID: "w1:t1", sessionID: nil, cwd: cwd)
}

/// A preferences domain of one test's own, emptied before and after.
private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let name = "conn.test.sending.\(UUID().uuidString)"
    let defaults = try #require(UserDefaults(suiteName: name))
    defer { defaults.removePersistentDomain(forName: name) }
    try body(defaults)
}

@Suite("Sending per machine: the policy, the gate and the ledger") @BlockingTests struct PerMachineWriteTests {
    @Test func whatIsOnForOneMachineIsNeverOnForAnother() {
        let onFar = WritePolicy(writableSessions: ["work"], machine: far)
        #expect(onFar.allowsWrites(to: AgentRef(machine: far, pane: "w1:p1"), session: "work"))
        #expect(!onFar.allowsWrites(to: .local("w1:p1"), session: "work"))
        #expect(!onFar.allowsWrites(to: AgentRef(machine: other, pane: "w1:p1"), session: "work"))
        #expect(!WritePolicy(machine: far).allowsWrites(to: AgentRef(machine: far, pane: "w1:p1"), session: "work"))        // nothing is on until it is turned on
    }

    @Test func theGateRefusesAnAgentOfAMachineThePolicyIsNotFor() throws {
        let onFar = WritePolicy(writableSessions: ["work"], machine: far)
        let ok = ControlGate.check(.interrupt, agent: agent(machine: far), session: "work", policy: onFar, pending: nil, name: "work on mbp")
        #expect((try? ok.get()) != nil)
        for stranger in [MachineID.local, other, MachineID("unknown")!] {
            let r = ControlGate.check(.interrupt, agent: agent(machine: stranger), session: "work", policy: onFar, pending: nil, name: "work on mbp")
            #expect(r == .failure(ControlRefusal("Sending to work on mbp is off. Turn it on from the status bar to send keys.")), "\(stranger)")
        }
    }

    @Test func theSamePaneOnTwoMachinesHasTwoReceiptsAndADownMachineIsNotReachable() {
        var ledger = ControlLedger()
        let t = Date(timeIntervalSince1970: 1_000_000)
        let here = agent(), there = agent(machine: far)
        ledger.begin(.interrupt, agent: here, session: "work", presses: [.esc], now: t, id: "ctl-here")
        ledger.begin(.interrupt, agent: there, session: "mbp-0a1b2c", presses: [.esc], now: t, id: "ctl-there")
        ledger.finishDelivery("ctl-here", .delivered, now: t)
        ledger.finishDelivery("ctl-there", .delivered, now: t)
        var stopped = here
        stopped.state = .idle
        ledger.observe([stopped, there], now: t.addingTimeInterval(1))
        guard case .resolved? = ledger.record("ctl-here")?.status else { Issue.record("the local control should resolve"); return }
        #expect(ledger.pending(for: there.id) != nil)
        ledger.advance(now: t.addingTimeInterval(60), down: [far])
        guard case .unresolved(.linkDown, _)? = ledger.record("ctl-there")?.status else { Issue.record("a down machine is not reachable: \(String(describing: ledger.record("ctl-there")?.status))"); return }
    }

    @Test func aResultNamesThePaneOnlyWhenThereIsMoreThanOneMachine() throws {
        var ledger = ControlLedger()
        let t = Date(timeIntervalSince1970: 1_000_000)
        let there = agent("w1:p3", machine: far)
        ledger.begin(.interrupt, agent: there, session: "work", presses: [.esc], now: t, id: "ctl-1")
        ledger.finishDelivery("ctl-1", .delivered, now: t)
        var idle = there
        idle.state = .idle
        ledger.observe([idle], now: t.addingTimeInterval(1))
        let r = try #require(ledger.record("ctl-1"))
        #expect(ControlReceiptText.line(for: r, now: t).title == "Stopped: was working, now idle.")
        #expect(ControlReceiptText.line(for: r, now: t, target: "\(r.agent)").title == "Stopped mbp/w1:p3: was working, now idle.")
    }

    @Test func sendingToOneStandInTypesNothingIntoTheOther() throws {
        let (first, one) = try makeServer(agents: 2)
        defer { first.stop() }
        let (second, two) = try makeServer(agents: 2)
        defer { second.stop() }
        func typed(_ e: HerdrEndpoint) throws -> [String] {
            let r = try HerdrClient(endpoint: e).rawCall(method: "fake.dump", params: ["pane_id": "w01:p1"])
            return ((r["result"] as? [String: Any])?["sent"] as? [String]) ?? []
        }
        // Both stand-ins may be called the same: only the policy of the machine that was turned on allows its session.
        let onlySecond = WritePolicy(writableSessions: [two.session], machine: far)
        let toSecond = HerdrClient(endpoint: two, writePolicy: onlySecond)
        let toFirst = HerdrClient(endpoint: one, writePolicy: WritePolicy(machine: .local))
        let before = try typed(one)
        try toSecond.sendInput(pane: "w01:p1", text: "to the second")
        #expect(throws: HerdrError.self) { try toFirst.sendInput(pane: "w01:p1", text: "to the first") }
        #expect(try typed(two).contains { $0.contains("to the second") })
        #expect(try typed(one) == before)
    }
}

@Suite("Sending per machine: the remembered choice") struct SendingMemoryTests {
    private let spec = RemoteMachineSpec(id: "mbp", alias: "my-macbook", farSession: "work")
    private let destination = RemoteDestination(user: "standin", host: "one.invalid", port: "22")

    private func identity(_ host: String? = "host-a", machine: MachineID = MachineID("mbp")!, spec: RemoteMachineSpec? = nil, destination: RemoteDestination? = nil) -> String? {
        SendingIdentity.remote(host: host, machine: machine, spec: spec ?? self.spec, destination: destination ?? self.destination)
    }

    @Test func nothingIsOnUntilItIsRememberedAndTheChoiceSurvivesALaterRead() throws {
        try withDefaults { d in
            let mine = try #require(identity())
            #expect(SendingMemory.load(from: d).isEmpty)
            #expect(!SendingMemory.isOn(far, identity: mine, in: d))
            SendingMemory.remember(mine, for: far, in: d)
            // A later launch computes the identity again and reads the saved value.
            #expect(SendingMemory.isOn(far, identity: identity(), in: d))
        }
    }

    @Test func turningItOnOrOffActsOnOneMachineOnly() throws {
        try withDefaults { d in
            let a = try #require(identity()), b = try #require(SendingIdentity.local(host: "host-a", machine: .fallback, socketPath: "/tmp/s/work/herdr.sock"))
            SendingMemory.remember(a, for: far, in: d)
            SendingMemory.remember(b, for: .fallback, in: d)
            SendingMemory.forget(far, in: d)
            #expect(!SendingMemory.isOn(far, identity: a, in: d))
            #expect(SendingMemory.isOn(.fallback, identity: b, in: d))
        }
    }

    @Test func aChoiceIsNeverCarriedToSomethingElseThatReusesTheNameOrTheId() throws {
        try withDefaults { d in
            SendingMemory.remember(identity(), for: far, in: d)
            var alias = spec, session = spec, socket = spec
            alias.alias = "other-macbook"
            session.farSession = "play"
            socket.farSocket = "/tmp/other/herdr.sock"
            var moved = destination, user = destination, port = destination, jump = destination, command = destination, key = destination
            moved.host = "two.invalid"; user.user = "someone"; port.port = "2222"; jump.proxyJump = "via.invalid"; command.proxyCommand = "relay %h"; key.hostKeyAlias = "other"
            var others: [(String, String?)] = [("another Mac's preferences", identity("host-b")), ("another alias", identity(spec: alias)), ("another far session", identity(spec: session)),
                                               ("another far socket", identity(spec: socket))]
            for (what, dest) in [("the alias now leads elsewhere", moved), ("another user", user), ("another port", port), ("a jump host", jump), ("a proxy command", command), ("another host key alias", key)] {
                others.append((what, identity(destination: dest)))
            }
            others.append(("a session of this Mac under the same id", SendingIdentity.local(host: "host-a", machine: far, socketPath: "/tmp/s/work/herdr.sock")))
            for (what, id) in others {
                #expect(id != nil, "\(what)")
                #expect(!SendingMemory.isOn(far, identity: id, in: d), "\(what)")
            }
            #expect(!SendingMemory.isOn(other, identity: identity(), in: d))        // and never to another id
        }
    }

    @Test func aSessionOfThisMacIsToldApartByItsSocket() throws {
        try withDefaults { d in
            SendingMemory.remember(SendingIdentity.local(host: "h", machine: .fallback, socketPath: "/tmp/s/work/herdr.sock"), for: .fallback, in: d)
            #expect(SendingMemory.isOn(.fallback, identity: SendingIdentity.local(host: "h", machine: .fallback, socketPath: "/tmp/s/./work/herdr.sock"), in: d))
            #expect(!SendingMemory.isOn(.fallback, identity: SendingIdentity.local(host: "h", machine: .fallback, socketPath: "/tmp/s/play/herdr.sock"), in: d))
        }
    }

    @Test func whatCannotBeReadIsOff() throws {
        #expect(identity(nil) == nil)
        #expect(identity("") == nil)
        #expect(SendingIdentity.remote(host: "h", machine: far, spec: spec, destination: nil) == nil)
        #expect(SendingIdentity.local(host: nil, machine: far, socketPath: "/tmp/x") == nil)
        #expect(SendingIdentity.local(host: "h", machine: far, socketPath: "") == nil)
        try withDefaults { d in
            #expect(!SendingMemory.isOn(far, identity: nil, in: d))
            for junk in ["on" as Any, true, 1, ["mbp"], ["mbp": true], ["mbp": ""], ["Not An Id": "x"]] {
                d.set(junk, forKey: SendingMemory.defaultsKey)
                #expect(SendingMemory.load(from: d).isEmpty, "\(junk)")
                #expect(!SendingMemory.isOn(far, identity: identity(), in: d), "\(junk)")
            }
        }
    }

    @Test func turningOnWithNoIdentityForgetsTheOlderChoice() throws {
        try withDefaults { d in
            SendingMemory.remember(identity(), for: far, in: d)
            SendingMemory.remember(nil, for: far, in: d)
            #expect(!SendingMemory.isOn(far, identity: identity(), in: d))
        }
    }

    @Test func thisMacHasAHardwareID() throws {
        let id = try #require(HostIdentity.current())
        #expect(id.count == 32 && id == HostIdentity.current())
    }
}

@Suite("Sending per machine: where ssh says the alias goes") @BlockingTests struct RemoteDestinationTests {
    private let spec = RemoteMachineSpec(id: "mbp", alias: "my-macbook", farSession: "work")

    @Test func theConfigQuestionHasTheTunnelsOptionsAndNoForward() throws {
        let args = try RemoteTunnelArguments.configDump(spec: spec)
        #expect(args.first == "-G" && args.last == "my-macbook" && !args.contains("-L") && !args.contains("-R") && !args.contains("-N"))
        let discovery = try RemoteTunnelArguments.discovery(spec: spec)
        #expect(Array(args.dropFirst().dropLast()) == Array(discovery.dropFirst().prefix(args.count - 2)))      // the same options
        #expect(throws: RemoteTunnelRefusal.self) { try RemoteTunnelArguments.configDump(spec: RemoteMachineSpec(id: "mbp", alias: "-oProxyCommand", farSession: "work")) }
    }

    @Test func theAnswerIsReadAndAnAnswerThatCannotBeIsNone() {
        let full = "user someone\nhostname one.invalid\nport 2222\nproxyjump via.invalid\nhostkeyalias box\nforwardagent no\n"
        #expect(RemoteDestination.parse(configDump: Data(full.utf8)) == RemoteDestination(user: "someone", host: "one.invalid", port: "2222", proxyJump: "via.invalid", hostKeyAlias: "box"))
        for bad in ["", "hostname one.invalid\nport 22\n", "user a\nport 22\n", "user a\nhostname h\n", "nonsense"] {
            #expect(RemoteDestination.parse(configDump: Data(bad.utf8)) == nil, "\(bad)")
        }
    }

    @Test func theStandInAnswersItAndARepointedAliasIsAnotherDestination() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func ask(_ host: String) throws -> RemoteDestination? {
            let p = Process()
            p.executableURL = root.appendingPathComponent("tools/fake-ssh-relay.py")
            p.arguments = try RemoteTunnelArguments.configDump(spec: spec)
            p.environment = ["PATH": "/usr/bin:/bin", "FAKE_SSH_HOSTNAME": host, "FAKE_SSH_MODE": "hostkey"]       // a mode never applies to the config question
            let out = Pipe()
            p.standardOutput = out
            try p.run()
            let data = out.fileHandleForReading.readDataToEndOfFile()
            p.waitUntilExit()
            #expect(p.terminationStatus == 0)
            return RemoteDestination.parse(configDump: data)
        }
        let one = try ask("one.invalid"), two = try ask("two.invalid")
        #expect(one == RemoteDestination(user: "standin", host: "one.invalid", port: "22"))
        #expect(two != nil && two != one)
    }
}

@Suite("A remote agent's working folder") struct AgentFolderTests {
    @Test func onlyAnAgentOnThisMacHasAFolderToOpen() {
        #expect(agent(cwd: "/tmp/work").localFolder(onThisMac: true) == "/tmp/work")
        #expect(agent(cwd: "/tmp/work").localFolder(onThisMac: false) == nil)        // even when the same path exists here
        #expect(agent(cwd: "").localFolder(onThisMac: true) == nil)
    }
}
