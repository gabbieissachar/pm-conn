// N stand-in Herdr servers in one process, each on its own short socket folder, all holding the same pane ids (multi-machine slice H3a).
//
// A fleet test needs what a real fleet has and a single stand-in cannot give: two machines whose panes are both `w01:p1` and `w01:p2`. Each machine is one `FakeHerdrServer` with its own
// session folder under one short directory, so no path goes over the 100-byte socket limit and nothing touches a real Herdr. No ssh and no tunnel: the machines are plain local sockets.
import Foundation
import ConnCore

public final class FakeHerdrFleetRig: @unchecked Sendable {
    public struct Machine {
        public let id: MachineID
        public let server: FakeHerdrServer
        public let endpoint: HerdrEndpoint
    }

    public let directory: String
    public private(set) var machines: [Machine] = []

    /// Starts `ids.count` servers named `fake-<id>` under a fresh folder in /tmp. Each has `agents` panes with the same ids on every machine.
    public init(ids: [MachineID], agents: Int = 4) throws {
        directory = "/tmp/hfl-\(getpid())-\(UInt32.random(in: 0..<1_000_000))"
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        for id in ids {
            let session = "fake-\(id.rawValue)"
            var cfg = FakeHerdrServer.Config(directory: directory, session: session)
            cfg.agents = agents
            let server = FakeHerdrServer(config: cfg)
            try server.start()
            machines.append(Machine(id: id, server: server, endpoint: HerdrEndpoint(session: session, socketDirectory: directory, binaryPath: "")))
        }
    }

    public func machine(_ id: MachineID) -> Machine? { machines.first { $0.id == id } }

    /// A control call (`fake.set_state` ...) to one machine's server.
    @discardableResult
    public func control(_ id: MachineID, _ method: String, _ params: [String: Any] = [:]) -> [String: Any]? {
        guard let m = machine(id), let sock = UnixLineSocket(path: m.endpoint.socketPath) else { return nil }
        defer { sock.close() }
        guard sock.writeLine(["id": "rig", "method": method, "params": params]) else { return nil }
        return sock.readJSON(timeout: 5)
    }

    /// The machine goes away: its sockets close and its subscribers are cut.
    public func stop(_ id: MachineID) { machine(id)?.server.stop() }

    /// The machine comes back on the same sockets, with the panes it had.
    public func restart(_ id: MachineID) throws { try machine(id)?.server.start() }

    public func stopAll() { machines.forEach { $0.server.stop() } }
}
