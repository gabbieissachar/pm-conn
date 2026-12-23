import Testing
import Foundation
import Darwin
import FakeHerdrKit
@testable import ConnCore

/// The tunnel supervisor against the stand-in ssh (`tools/fake-ssh-relay.py`) and the stand-in Herdr. No real `ssh` is ever started: every supervisor here is given the stand-in as its
/// executable, and the child's environment has no `SSH_AUTH_SOCK`. Sockets are bound in short folders under /tmp (a worktree path is over the 100 byte limit).
private enum Rig {
    static var repoRoot: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent() }
    static var standIn: String { repoRoot.appendingPathComponent("tools/fake-ssh-relay.py").path }

    final class States: @unchecked Sendable {
        private let l = NSLock(); private var all: [RemoteTunnelState] = []; private var atSignIn: [Int32?] = []
        weak var supervisor: RemoteTunnelSupervisor?
        func add(_ s: RemoteTunnelState) {
            let child = supervisor?.childProcessID
            l.lock(); all.append(s); if s == .signInNeeded { atSignIn.append(child) }; l.unlock()
        }
        /// The child running at each change to "sign in needed". Read at the change, because the retry starts another a moment later.
        var childrenAtSignIn: [Int32?] { l.lock(); defer { l.unlock() }; return atSignIn }
        var history: [RemoteTunnelState] { l.lock(); defer { l.unlock() }; return all }
        var last: RemoteTunnelState? { history.last }
        func has(_ match: (RemoteTunnelState) -> Bool) -> Bool { history.contains(where: match) }
    }

    struct Setup {
        var farDir: String
        var tunnelDir: String
        var place: RemoteTunnelPlace
        var modeFile: String
        var argvFile: String
        var states = States()
        var supervisor: RemoteTunnelSupervisor
    }

    static func make(session: String = "work", farSocket: String? = "default", mode: String = "ok", farDir: String? = nil, tweak: (inout RemoteTunnelSupervisor.Config) -> Void = { _ in },
                     alias: String = "stand-in", registry: ObserverRegistry? = nil) -> Setup {
        let far = farDir ?? shortSocketDir()
        let tun = shortSocketDir()
        let place = RemoteTunnelPlace(directory: tun, session: "mbp-0a1b2c")
        let modeFile = tun + "/mode.txt", argvFile = tun + "/argv.json"
        try? mode.write(toFile: modeFile, atomically: true, encoding: .utf8)
        let farPath: String? = farSocket == "default" ? "\(far)/\(session)/herdr.sock" : farSocket
        let spec = RemoteMachineSpec(id: "mbp", alias: alias, farSession: session, farSocket: farPath)
        let env = RemoteTunnelSupervisor.childEnvironment(from: ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory(), "SSH_AUTH_SOCK": "/nonexistent/agent",
                                                                 "FAKE_SSH_FAR_DIR": far, "FAKE_SSH_MODE_FILE": modeFile, "FAKE_SSH_ARGV_FILE": argvFile], keepAgent: false)
        var cfg = RemoteTunnelSupervisor.Config(spec: spec, place: place, environment: env)
        cfg.executable = standIn
        cfg.backoff = [0.1, 0.1, 0.2]
        cfg.signInRetry = 0.3
        // No test is about how long the stand-in takes to answer, except one that sets its own limit. A short limit turns a slow start on a loaded machine into "not
        // reachable", and where a test makes the backoff an hour, into a tunnel that does not come back within the test.
        cfg.connectingLimit = testPatience
        cfg.pingTimeout = testPatience
        cfg.discoveryTimeout = testPatience
        cfg.connectPoll = 0.05
        cfg.pingInterval = 0.2
        cfg.idlePoll = 0.1
        cfg.termGrace = 0.5
        cfg.registry = registry
        tweak(&cfg)
        let states = States()
        let sup = RemoteTunnelSupervisor(config: cfg) { states.add($0) }
        states.supervisor = sup
        return Setup(farDir: far, tunnelDir: tun, place: place, modeFile: modeFile, argvFile: argvFile, states: states, supervisor: sup)
    }

    static func setMode(_ s: Setup, _ mode: String) { try? mode.write(toFile: s.modeFile, atomically: true, encoding: .utf8) }
    static func isUp(_ s: Setup) -> Bool { s.supervisor.state.isUp }
    static func alive(_ pid: Int32) -> Bool { ProcessProbe.isAlive(pid) }
}

@Suite("Remote tunnel supervisor", .serialized) @BlockingTests struct RemoteTunnelSupervisorTests {
    @Test func theStandInKnowsTheListItIsGivenAndRefusesAnythingElse() throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: Rig.standIn)
        p.arguments = ["-N", "-R", "/tmp/x:/tmp/y", "alias"]
        let err = Pipe()
        p.standardError = err
        try p.run(); p.waitUntilExit()
        #expect(p.terminationStatus == 255)
        #expect(String(decoding: err.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).contains("bad option"))
    }

    @Test func aTunnelCarriesTheJSONSocketAndTheClientAndStoreRunUnchangedOverIt() throws {
        let rig = Rig.make(farSocket: nil)
        let (server, _) = try makeServer(session: "work", agents: 4, dir: rig.farDir)
        defer { server.stop() }
        rig.supervisor.start()
        defer { rig.supervisor.stop() }
        #expect(waitUntil { Rig.isUp(rig) })
        // The state names what the far Herdr said about itself.
        if case .up(let info) = rig.supervisor.state { #expect(info.protocolVersion == 22 && info.version == "fake" && info.endpointGeneration == 1) } else { Issue.record("not up") }
        // The folder is private and the socket path is short.
        for dir in [rig.place.directory, rig.place.directory + "/" + rig.place.session] {
            var s = stat()
            #expect(lstat(dir, &s) == 0 && (s.st_mode & 0o777) == 0o700 && s.st_uid == getuid(), "mode of \(dir)")
        }
        #expect(rig.place.socketPath.utf8.count <= 100)
        // Conn's own client and store run unchanged over the tunnel.
        let endpoint = rig.supervisor.endpoint
        #expect(endpoint.isRemote && endpoint.remoteMachine == "mbp" && !endpoint.isStandIn)
        let client = HerdrClient(endpoint: endpoint)
        _ = try client.call(.ping)
        let snap = try client.snapshot()
        try #require(snap.agents.count == 4)
        // A write is refused by Conn's own policy, before any request leaves.
        #expect(throws: HerdrError.self) { try client.sendInput(pane: snap.agents[0].pane, text: "hi") }
        let store = HerdrStore(client: HerdrClient(endpoint: endpoint), queue: testQueue)
        store.backoffInitial = 0.1; store.backoffMax = 0.4; store.pingInterval = 0.3
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live && store.snapshot.agents.count == 4 })
        // The stand-in was given exactly the builder's list.
        let argv = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: rig.argvFile))) as? [String]
        let far = "\(rig.farDir)/work/herdr.sock"
        #expect(argv == (try RemoteTunnelArguments.tunnel(spec: RemoteMachineSpec(id: "mbp", alias: "stand-in", farSession: "work"), localSocket: rig.place.socketPath, farSocket: far)))
    }

    @Test func aKilledTunnelShowsReconnectingAndComesBackLiveWithTheStateThatChangedMeanwhile() throws {
        let rig = Rig.make()
        let (server, endpoint) = try makeServer(session: "work", agents: 3, dir: rig.farDir)
        defer { server.stop() }
        rig.supervisor.start()
        defer { rig.supervisor.stop() }
        #expect(waitUntil { Rig.isUp(rig) })
        let store = HerdrStore(client: HerdrClient(endpoint: rig.supervisor.endpoint), queue: testQueue)
        store.backoffInitial = 0.05; store.backoffMax = 0.2; store.pingInterval = 0.3
        store.start()
        defer { store.stop() }
        try #require(waitUntil { store.link == .live && store.snapshot.agents.count == 3 })
        let pane = store.snapshot.agents[0].pane
        guard let pid = rig.supervisor.childProcessID else { Issue.record("no child"); return }
        // The restarts fail until the mode is set back, so "down" lasts as long as the test looks at it instead of being a moment it has to catch.
        Rig.setMode(rig, "unknown")
        kill(pid, SIGKILL)
        #expect(waitUntil { if case .reconnecting = store.link { return true } else { return false } })
        #expect(waitUntil { !Rig.isUp(rig) })
        // The far Herdr's state changes while the tunnel is down (a direct call on the far socket, not through the tunnel).
        _ = try HerdrClient(endpoint: endpoint).rawCall(method: "fake.set_state", params: ["pane_id": pane, "state": "blocked"])
        Rig.setMode(rig, "ok")
        #expect(waitUntil { Rig.isUp(rig) && store.link == .live && store.snapshot.agent(pane)?.state == .blocked })
        #expect(store.reconnectCount >= 1)
        #expect(rig.states.has { if case .notReachable = $0 { return true } else { return false } })
        if let new = rig.supervisor.childProcessID { #expect(new != pid) } else { Issue.record("no new child") }
    }

    @Test func aPermissionMessageIsSignInNeededRetriedOnTheSlowScheduleAndNeverPrompted() throws {
        // The backoff is an hour: only the sign-in schedule (0.3 s here) can bring the tunnel back, which proves it is the one used.
        let rig = Rig.make(mode: "permission", tweak: { $0.backoff = [3600] })
        let (server, _) = try makeServer(session: "work", agents: 2, dir: rig.farDir)
        defer { server.stop() }
        rig.supervisor.start()
        defer { rig.supervisor.stop() }
        // Waits on what the callback recorded: `state` changes before the callback runs, and a retry can add a second entry before the test looks.
        #expect(waitUntil { !rig.states.childrenAtSignIn.isEmpty })
        #expect(rig.states.childrenAtSignIn.allSatisfy { $0 == nil })
        Rig.setMode(rig, "ok")
        #expect(waitUntil { Rig.isUp(rig) })
        // BatchMode is in every list it started with: ssh never gets to ask a question.
        let argv = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: rig.argvFile))) as? [String] ?? []
        #expect(argv.contains("BatchMode=yes") && argv.contains("StrictHostKeyChecking=yes"))
    }

    @Test func aHostKeyMessageStopsUntilThePersonAsksAgain() throws {
        let rig = Rig.make(mode: "hostkey")
        let (server, _) = try makeServer(session: "work", agents: 2, dir: rig.farDir)
        defer { server.stop() }
        rig.supervisor.start()
        defer { rig.supervisor.stop() }
        #expect(waitUntil { rig.supervisor.state == .hostKeyProblem })
        Rig.setMode(rig, "ok")
        Thread.sleep(forTimeInterval: 1.0)                       // several backoffs and sign-in periods
        #expect(rig.supervisor.state == .hostKeyProblem)          // never retried on its own
        #expect(rig.supervisor.childProcessID == nil)
        rig.supervisor.restartNow()
        #expect(waitUntil { Rig.isUp(rig) })
    }

    @Test func aMissingFarSocketIsHerdrNotRunningThereAfterThreeClosedPingsAndRecovers() throws {
        let rig = Rig.make()
        rig.supervisor.start()
        defer { rig.supervisor.stop() }
        #expect(waitUntil { rig.supervisor.state == .herdrNotRunning })
        #expect(rig.supervisor.childProcessID != nil)             // the tunnel itself is up
        let (server, _) = try makeServer(session: "work", agents: 2, dir: rig.farDir)
        defer { server.stop() }
        #expect(waitUntil { Rig.isUp(rig) })
    }

    @Test func theDestinationIsTheOneTheRunningChildWasStartedWithHoweverTheAliasChangesMeanwhile() throws {
        let hostFile = shortSocketDir() + "/host.txt"
        try "one.invalid".write(toFile: hostFile, atomically: true, encoding: .utf8)
        let rig = Rig.make(tweak: { $0.environment["FAKE_SSH_HOSTNAME_FILE"] = hostFile })
        rig.supervisor.start()
        defer { rig.supervisor.stop() }
        #expect(waitUntil { rig.supervisor.state == .herdrNotRunning })
        let first = rig.supervisor.childProcessID
        #expect(first != nil && rig.supervisor.destination?.host == "one.invalid")
        // The alias is repointed, then Herdr starts on the far machine: the same child comes up, and it still leads where it did.
        try "two.invalid".write(toFile: hostFile, atomically: true, encoding: .utf8)
        let (server, _) = try makeServer(session: "work", agents: 2, dir: rig.farDir)
        defer { server.stop() }
        #expect(waitUntil(20) { Rig.isUp(rig) })
        #expect(rig.supervisor.childProcessID == first && rig.supervisor.destination?.host == "one.invalid")
        // A new child reads the config as it is then.
        rig.supervisor.restartNow()
        #expect(waitUntil(20) { Rig.isUp(rig) && rig.supervisor.childProcessID != first })
        #expect(rig.supervisor.destination?.host == "two.invalid")
        rig.supervisor.stop()
        #expect(rig.supervisor.destination == nil)
    }

    @Test func aSnapshotWithoutPanesIsAnUnknownReply() throws {
        let rig = Rig.make()
        let (server, endpoint) = try makeServer(session: "work", agents: 2, dir: rig.farDir)
        defer { server.stop() }
        _ = try HerdrClient(endpoint: endpoint).rawCall(method: "fake.set_snapshot_shape", params: ["without_panes": true])
        rig.supervisor.start()
        defer { rig.supervisor.stop() }
        #expect(waitUntil { rig.supervisor.state == .unknownReply })
        _ = try HerdrClient(endpoint: endpoint).rawCall(method: "fake.set_snapshot_shape", params: ["without_panes": false])
        #expect(waitUntil { Rig.isUp(rig) })
    }

    @Test func aFarHerdrThatRefusesTheSnapshotIsAnUnknownReplyNotAnEndlessConnecting() throws {
        let rig = Rig.make()
        let (server, endpoint) = try makeServer(session: "work", agents: 2, dir: rig.farDir)
        defer { server.stop() }
        _ = try HerdrClient(endpoint: endpoint).rawCall(method: "fake.set_snapshot_shape", params: ["reject": true])
        rig.supervisor.start()
        defer { rig.supervisor.stop() }
        #expect(waitUntil { rig.supervisor.state == .unknownReply })
        #expect(rig.supervisor.state.offersReconnect)
        _ = try HerdrClient(endpoint: endpoint).rawCall(method: "fake.set_snapshot_shape", params: ["reject": false])
        #expect(waitUntil { Rig.isUp(rig) })
    }

    @Test func aTunnelThatNeverBindsIsNotReachableWithTheLimitInItsReason() throws {
        let rig = Rig.make(mode: "nobind", tweak: { $0.connectingLimit = 1; $0.backoff = [0.1] })
        rig.supervisor.start()
        defer { rig.supervisor.stop() }
        #expect(waitUntil {
            if case .notReachable(_, let detail) = rig.supervisor.state { return detail.contains("no answer within 1 s") } else { return false }
        })
        #expect(rig.supervisor.state.offersReconnect)
    }

    @Test func anUnrecognisedMessageIsNotReachableWithItsLastLineSanitised() throws {
        let rig = Rig.make(mode: "unknown")
        rig.supervisor.start()
        defer { rig.supervisor.stop() }
        #expect(waitUntil {
            if case .notReachable(let since, let detail) = rig.supervisor.state { return detail == "ssh: something went wrong that no pattern knows" && since <= Date() } else { return false }
        })
    }

    @Test func theFarSocketIsLearnedByTheDiscoveryCommandWhenTheSpecHasNone() throws {
        let rig = Rig.make(farSocket: nil)
        let (server, _) = try makeServer(session: "work", agents: 2, dir: rig.farDir)
        defer { server.stop() }
        rig.supervisor.start()
        defer { rig.supervisor.stop() }
        #expect(waitUntil { Rig.isUp(rig) })
        // A session the far machine does not run (or a name it does not have) is "Herdr is not running there", and no tunnel is started for it.
        let rig2 = Rig.make(session: "absent", farSocket: nil, farDir: rig.farDir, tweak: { $0.backoff = [3600] })   // no second discovery, so no child, while the test looks
        rig2.supervisor.start()
        defer { rig2.supervisor.stop() }
        #expect(waitUntil { rig2.supervisor.state == .herdrNotRunning })
        #expect(rig2.supervisor.childProcessID == nil)
    }

    @Test func aConfigurationThatIsNotAllowedStartsNothing() throws {
        for alias in ["-oProxyCommand=evil", "a b", "x;y", "$(id)"] {
            let rig = Rig.make(alias: alias)
            rig.supervisor.start()
            defer { rig.supervisor.stop() }
            if case .refused(let why) = rig.supervisor.state { #expect(!why.isEmpty) } else { Issue.record("alias \(alias) was not refused: \(rig.supervisor.state)") }
            #expect(rig.supervisor.childProcessID == nil)
            #expect(!FileManager.default.fileExists(atPath: rig.argvFile))      // the stand-in never ran
            #expect(!FileManager.default.fileExists(atPath: rig.place.directory + "/" + rig.place.session))
        }
    }

    @Test func aStopLeavesNoProcessAndNoSocketAndTheReceiptIsGone() throws {
        let regDir = URL(fileURLWithPath: shortSocketDir() + "/observers", isDirectory: true)
        let registry = ObserverRegistry(directory: regDir)
        let rig = Rig.make(registry: registry)
        let (server, _) = try makeServer(session: "work", agents: 2, dir: rig.farDir)
        defer { server.stop() }
        rig.supervisor.start()
        defer { rig.supervisor.stop() }
        #expect(waitUntil { Rig.isUp(rig) })
        guard let pid = rig.supervisor.childProcessID else { Issue.record("no child"); return }
        let receipts = registry.receipts()
        try #require(receipts.count == 1)
        #expect(receipts[0].pid == pid && receipts[0].isTunnel && receipts[0].socket == rig.place.socketPath && receipts[0].command == "fake-ssh-relay.py")
        #expect(receipts[0].ownerPid == getpid())
        rig.supervisor.stop()
        #expect(waitUntil { !Rig.alive(pid) })
        #expect(!FileManager.default.fileExists(atPath: rig.place.socketPath))
        #expect(!FileManager.default.fileExists(atPath: rig.place.directory + "/" + rig.place.session))      // the empty folder of this launch goes too
        #expect(registry.receipts().isEmpty)
        #expect(rig.supervisor.childProcessID == nil)
        // A second stop is harmless, and the tunnel can be started again.
        rig.supervisor.stop()
    }

    @Test func aWakeSignalStartsOverWithoutWaitingOutTheBackoff() throws {
        let rig = Rig.make(tweak: { $0.backoff = [3600] })
        let (server, _) = try makeServer(session: "work", agents: 2, dir: rig.farDir)
        defer { server.stop() }
        rig.supervisor.start()
        defer { rig.supervisor.stop() }
        #expect(waitUntil { Rig.isUp(rig) })
        guard let pid = rig.supervisor.childProcessID else { Issue.record("no child"); return }
        rig.supervisor.restartNow()
        #expect(waitUntil { Rig.isUp(rig) && rig.supervisor.childProcessID != nil && rig.supervisor.childProcessID != pid })
        #expect(waitUntil { !Rig.alive(pid) })
    }

    @Test func theChildGetsAShortEnvironmentWithoutTheAgentUnlessAskedTo() {
        let base = ["PATH": "/usr/bin", "HOME": "/h", "SSH_AUTH_SOCK": "/a", "SECRET_THING": "x", "FAKE_SSH_MODE": "ok", "USER": "u"]
        let stand = RemoteTunnelSupervisor.childEnvironment(from: base, keepAgent: false)
        #expect(stand["SSH_AUTH_SOCK"] == nil && stand["SECRET_THING"] == nil && stand["FAKE_SSH_MODE"] == "ok" && stand["HOME"] == "/h")
        let own = RemoteTunnelSupervisor.childEnvironment(from: base, keepAgent: true)
        #expect(own["SSH_AUTH_SOCK"] == "/a" && own["SECRET_THING"] == nil)
        #expect(RemoteTunnelSupervisor.childEnvironment(from: [:], keepAgent: false)["PATH"] == "/usr/bin:/bin")
    }
}
