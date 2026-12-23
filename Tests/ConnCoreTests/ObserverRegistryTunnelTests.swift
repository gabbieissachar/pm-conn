import Testing
import Foundation
import Darwin
@testable import ConnCore

/// Tunnel receipts (`kind` tunnel) in the observer registry: an `ssh -N` of a dead Conn is ended by the same four conditions as an observer, and only when its command line is `-N` with the
/// receipt's own `-L` socket and its own executable. Real processes, no mocks: a script called `ssh` that only sleeps stands in for the tunnel (never the real ssh), orphaned the way `kill -9` of
/// the app leaves one. Every test names its own receipt folder.
private enum Tunnels {
    static func scratch() -> URL {
        let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("conn-tunnel-reg-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try? FileManager.default.createDirectory(at: u, withIntermediateDirectories: true)
        return u
    }

    /// A script named `ssh` that sleeps, run as `sh <dir>/ssh -N -T -L <socket>:<far> alias`, started so that launchd adopts it (the outer shell prints its pid and exits).
    static func orphanTunnel(in dir: URL, socket: String, ignoringSigterm: Bool = false) throws -> Int32 {
        let marker = dir.appendingPathComponent("ready-\(UUID().uuidString.prefix(6))").path
        let script = dir.appendingPathComponent("ssh")
        let body = "#!/bin/sh\n" + (ignoringSigterm ? "trap '' TERM\n" : "") + ": > '\(marker)'\nsleep 30\ntrue\n"
        try body.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "'\(script.path)' -N -T -L '\(socket):/far/herdr.sock' alias >/dev/null 2>&1 </dev/null & echo $!"]
        let out = Pipe()
        p.standardOutput = out
        try p.run()
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard let pid = Int32(String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) else { throw CocoaError(.fileReadCorruptFile) }
        guard waitUntil(60, { ProcessProbe.info(pid)?.ppid == 1 && FileManager.default.fileExists(atPath: marker) && ProcessProbe.arguments(pid)?.contains("-N") == true }) else {
            throw CocoaError(.fileReadUnknown, userInfo: [NSLocalizedDescriptionKey: "the orphan tunnel did not come up"])
        }
        return pid
    }

    static func runningInstance() throws -> (Process, ProcessStamp) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sleep")
        p.arguments = ["30"]
        try p.run()
        guard let i = ProcessProbe.info(p.processIdentifier) else { throw CocoaError(.fileReadUnknown) }
        return (p, ProcessStamp(pid: p.processIdentifier, startedAtMicros: i.startedAtMicros))
    }

    static func deadInstance() throws -> ProcessStamp {
        let (p, stamp) = try runningInstance()
        p.terminate(); p.waitUntilExit()
        return stamp
    }

    static func receipt(_ pid: Int32, owner: ProcessStamp, kind: String? = ObserverReceipt.tunnelKind, socket: String?, command: String? = "ssh") throws -> ObserverReceipt {
        guard let i = ProcessProbe.info(pid) else { throw CocoaError(.fileReadUnknown) }
        return ObserverReceipt(pid: pid, startedAtMicros: i.startedAtMicros, ownerPid: owner.pid, ownerStartedAtMicros: owner.startedAtMicros, kind: kind, socket: socket, command: command)
    }

    static func write(_ r: ObserverReceipt, in dir: URL) throws {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(r).write(to: dir.appendingPathComponent("\(r.pid).json"))
    }

    static func exists(_ pid: Int32, in dir: URL) -> Bool { FileManager.default.fileExists(atPath: dir.appendingPathComponent("\(pid).json").path) }

    /// What a killed launch leaves: its folder under `<support>/Conn/tunnels` with a socket file in it. The support folder is short, under /tmp, for the socket path limit. The caller keeps
    /// the listener (closing it would unlink the file); the reaper asks nothing of it.
    static func leftovers(under parent: String = "Conn/tunnels", session: String = "mbp-0a1b2c") throws -> (folder: String, socket: String, listener: UnixListener) {
        let folder = "\(shortSocketDir())/\(parent)/\(session)"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let socket = folder + "/herdr.sock"
        guard let listener = UnixListener(path: socket) else { throw CocoaError(.fileWriteUnknown) }
        return (folder, socket, listener)
    }

    /// A receipt of a child that has already exited: nothing to signal, only what it left behind.
    static func goneChild(owner: ProcessStamp, socket: String) throws -> ObserverReceipt {
        let (p, stamp) = try runningInstance()
        p.terminate(); p.waitUntilExit()
        return ObserverReceipt(pid: stamp.pid, startedAtMicros: stamp.startedAtMicros, ownerPid: owner.pid, ownerStartedAtMicros: owner.startedAtMicros,
                               kind: ObserverReceipt.tunnelKind, socket: socket, command: "ssh")
    }

    static func there(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
}

@Suite("Observer registry: tunnel receipts", .serialized) @BlockingTests struct ObserverRegistryTunnelTests {
    @Test func aReceiptWrittenBeforeTunnelsExistedStillReadsAsAnObserver() throws {
        let old = #"{"pid":123,"startedAtMicros":456,"ownerPid":7,"ownerStartedAtMicros":89}"#
        let r = try JSONDecoder().decode(ObserverReceipt.self, from: Data(old.utf8))
        #expect(r.kind == nil && !r.isTunnel && r.socket == nil && r.command == nil && r.pid == 123)
        let tunnel = ObserverReceipt(pid: 1, startedAtMicros: 2, ownerPid: 3, ownerStartedAtMicros: 4, kind: ObserverReceipt.tunnelKind, socket: "/t/s.sock", command: "ssh")
        let back = try JSONDecoder().decode(ObserverReceipt.self, from: JSONEncoder().encode(tunnel))
        #expect(back == tunnel && back.isTunnel)
    }

    @Test func aTunnelCommandLineMustBeNOurSocketAndOurExecutable() {
        let socket = "/Users/x/Library/Application Support/Conn/tunnels/mbp-0a1b2c/herdr.sock"
        let ours = ["ssh", "-N", "-T", "-o", "BatchMode=yes", "-L", "\(socket):/far/herdr.sock", "alias"]
        #expect(ObserverRegistry.looksLikeOurTunnel(ours, socket: socket, command: "ssh"))
        // A script run by an interpreter: the executable is the second word.
        #expect(ObserverRegistry.looksLikeOurTunnel(["/usr/bin/python3", "/r/tools/fake-ssh-relay.py"] + ours.dropFirst(), socket: socket, command: "fake-ssh-relay.py"))
        #expect(ObserverRegistry.looksLikeOurTunnel(["/usr/bin/ssh"] + ours.dropFirst(), socket: socket, command: "ssh"))
        // Each condition alone is enough to refuse.
        #expect(!ObserverRegistry.looksLikeOurTunnel(ours.filter { $0 != "-N" }, socket: socket, command: "ssh"))
        #expect(!ObserverRegistry.looksLikeOurTunnel(ours, socket: "/other/herdr.sock", command: "ssh"))
        #expect(!ObserverRegistry.looksLikeOurTunnel(ours, socket: socket + "2", command: "ssh"))               // a longer path is not ours
        #expect(!ObserverRegistry.looksLikeOurTunnel(["sleep", "-N", "-L", "\(socket):/f"], socket: socket, command: "ssh"))
        #expect(!ObserverRegistry.looksLikeOurTunnel(["sh", "-c", "ssh", "-N", "-L", "\(socket):/f"], socket: socket, command: "ssh"))   // the name is not in the first two words
        #expect(!ObserverRegistry.looksLikeOurTunnel(["ssh", "-N", "-L"], socket: socket, command: "ssh"))
        #expect(!ObserverRegistry.looksLikeOurTunnel(ours, socket: nil, command: "ssh"))
        #expect(!ObserverRegistry.looksLikeOurTunnel(ours, socket: socket, command: nil))
        #expect(!ObserverRegistry.looksLikeOurTunnel(ours, socket: "", command: ""))
    }

    @Test func aTunnelOfADeadOwnerIsEndedAndItsReceiptDeleted() throws {
        let dir = Tunnels.scratch(), reg = dir.appendingPathComponent("observers", isDirectory: true)
        let socket = dir.appendingPathComponent("mbp-0a1b2c").appendingPathComponent("herdr.sock").path
        let pid = try Tunnels.orphanTunnel(in: dir, socket: socket)
        try Tunnels.write(try Tunnels.receipt(pid, owner: try Tunnels.deadInstance(), socket: socket), in: reg)
        let report = ObserverRegistry(directory: reg).reapOrphans(grace: 5)
        #expect(report.reaped == [pid] && report.terminated == [pid])
        #expect(waitUntil(10) { !ProcessProbe.isAlive(pid) })
        #expect(!Tunnels.exists(pid, in: reg))
    }

    @Test func aTunnelThatIgnoresSigtermIsKilled() throws {
        let dir = Tunnels.scratch(), reg = dir.appendingPathComponent("observers", isDirectory: true)
        let socket = dir.appendingPathComponent("mbp-0a1b2c").appendingPathComponent("herdr.sock").path
        let pid = try Tunnels.orphanTunnel(in: dir, socket: socket, ignoringSigterm: true)
        try Tunnels.write(try Tunnels.receipt(pid, owner: try Tunnels.deadInstance(), socket: socket), in: reg)
        let report = ObserverRegistry(directory: reg).reapOrphans(grace: 0.3)
        #expect(report.killed == [pid])
        #expect(waitUntil(10) { !ProcessProbe.isAlive(pid) })
    }

    @Test func aTunnelOfALiveOwnerIsNotTouched() throws {
        let dir = Tunnels.scratch(), reg = dir.appendingPathComponent("observers", isDirectory: true)
        let socket = dir.appendingPathComponent("mbp-0a1b2c").appendingPathComponent("herdr.sock").path
        let pid = try Tunnels.orphanTunnel(in: dir, socket: socket)
        defer { kill(pid, SIGKILL) }
        let (owner, stamp) = try Tunnels.runningInstance()
        defer { owner.terminate() }
        try Tunnels.write(try Tunnels.receipt(pid, owner: stamp, socket: socket), in: reg)
        let report = ObserverRegistry(directory: reg).reapOrphans(grace: 0.2)
        #expect(report.keptForLiveOwner == 1 && report.reaped.isEmpty)
        #expect(ProcessProbe.isAlive(pid) && Tunnels.exists(pid, in: reg))
    }

    @Test func aChildWhoseCommandLineIsNotOursIsNeverSignalled() throws {
        let dir = Tunnels.scratch(), reg = dir.appendingPathComponent("observers", isDirectory: true)
        let socket = dir.appendingPathComponent("mbp-0a1b2c").appendingPathComponent("herdr.sock").path
        let pid = try Tunnels.orphanTunnel(in: dir, socket: socket)
        defer { kill(pid, SIGKILL) }
        let dead = try Tunnels.deadInstance()
        // The receipt names a different socket (a reused pid, a hand-edited file): the process is left alone and the stale receipt goes.
        try Tunnels.write(try Tunnels.receipt(pid, owner: dead, socket: dir.path + "/someone-else/herdr.sock"), in: reg)
        var report = ObserverRegistry(directory: reg).reapOrphans(grace: 0.2)
        #expect(report.reaped.isEmpty && report.discarded == 1)
        #expect(ProcessProbe.isAlive(pid) && !Tunnels.exists(pid, in: reg))
        // The same for another executable name, and for a receipt with no socket at all.
        try Tunnels.write(try Tunnels.receipt(pid, owner: dead, socket: socket, command: "scp"), in: reg)
        report = ObserverRegistry(directory: reg).reapOrphans(grace: 0.2)
        #expect(report.reaped.isEmpty && ProcessProbe.isAlive(pid) && !Tunnels.exists(pid, in: reg))
        try Tunnels.write(try Tunnels.receipt(pid, owner: dead, socket: nil), in: reg)
        report = ObserverRegistry(directory: reg).reapOrphans(grace: 0.2)
        #expect(report.reaped.isEmpty && ProcessProbe.isAlive(pid) && !Tunnels.exists(pid, in: reg))
    }

    @Test func aReceiptOfAKindThisVersionDoesNotKnowIsNeverSignalled() throws {
        let dir = Tunnels.scratch(), reg = dir.appendingPathComponent("observers", isDirectory: true)
        let socket = dir.appendingPathComponent("mbp-0a1b2c").appendingPathComponent("herdr.sock").path
        let pid = try Tunnels.orphanTunnel(in: dir, socket: socket)
        defer { kill(pid, SIGKILL) }
        try Tunnels.write(try Tunnels.receipt(pid, owner: try Tunnels.deadInstance(), kind: "future-kind", socket: socket), in: reg)
        let report = ObserverRegistry(directory: reg).reapOrphans(grace: 0.2)
        #expect(report.reaped.isEmpty && ProcessProbe.isAlive(pid))
    }

    @Test func aTunnelAndAnObserverOfTheSameDeadOwnerAreEachJudgedByTheirOwnRule() throws {
        let dir = Tunnels.scratch(), reg = dir.appendingPathComponent("observers", isDirectory: true)
        let socket = dir.appendingPathComponent("mbp-0a1b2c").appendingPathComponent("herdr.sock").path
        let tunnel = try Tunnels.orphanTunnel(in: dir, socket: socket)
        defer { kill(tunnel, SIGKILL) }
        let dead = try Tunnels.deadInstance()
        // An observer receipt pointing at the tunnel's pid: the observer rule (our observe command line) does not hold, so nothing is signalled.
        try Tunnels.write(try Tunnels.receipt(tunnel, owner: dead, kind: nil, socket: nil, command: nil), in: reg)
        let report = ObserverRegistry(directory: reg).reapOrphans(grace: 0.2)
        #expect(report.reaped.isEmpty && ProcessProbe.isAlive(tunnel))
    }

    @Test func theSocketAndFolderOfADeadOwnersTunnelAreRemovedOnceItHasEnded() throws {
        let dir = Tunnels.scratch(), reg = dir.appendingPathComponent("observers", isDirectory: true)
        let left = try Tunnels.leftovers()
        defer { left.listener.close() }
        let pid = try Tunnels.orphanTunnel(in: dir, socket: left.socket, ignoringSigterm: true)
        defer { kill(pid, SIGKILL) }
        try Tunnels.write(try Tunnels.receipt(pid, owner: try Tunnels.deadInstance(), socket: left.socket), in: reg)
        let report = ObserverRegistry(directory: reg).reapOrphans(grace: 0.3)
        #expect(report.killed == [pid])
        #expect(!Tunnels.there(left.socket) && !Tunnels.there(left.folder) && !Tunnels.exists(pid, in: reg))
    }

    @Test func theSocketAndFolderGoWhenTheTunnelHadAlreadyEnded() throws {
        let reg = Tunnels.scratch().appendingPathComponent("observers", isDirectory: true)
        let left = try Tunnels.leftovers()
        defer { left.listener.close() }
        let receipt = try Tunnels.goneChild(owner: try Tunnels.deadInstance(), socket: left.socket)
        try Tunnels.write(receipt, in: reg)
        let report = ObserverRegistry(directory: reg).reapOrphans(grace: 0.2)
        #expect(report.discarded == 1 && report.reaped.isEmpty)
        #expect(!Tunnels.there(left.socket) && !Tunnels.there(left.folder) && !Tunnels.exists(receipt.pid, in: reg))
    }

    @Test func aLiveOwnerKeepsItsSocketAndFolder() throws {
        let reg = Tunnels.scratch().appendingPathComponent("observers", isDirectory: true)
        let left = try Tunnels.leftovers()
        defer { left.listener.close() }
        let (owner, stamp) = try Tunnels.runningInstance()
        defer { owner.terminate() }
        // Between two ssh children of a running instance: the child is gone, the folder is still in use.
        try Tunnels.write(try Tunnels.goneChild(owner: stamp, socket: left.socket), in: reg)
        let report = ObserverRegistry(directory: reg).reapOrphans(grace: 0.2)
        #expect(report.keptForLiveOwner == 1)
        #expect(Tunnels.there(left.socket))
    }

    @Test func aSocketOutsideTheTunnelLayoutIsNeverRemoved() throws {
        let reg = Tunnels.scratch().appendingPathComponent("observers", isDirectory: true)
        let left = try Tunnels.leftovers(under: ".config/herdr/sessions", session: "work-0a1b2c")
        defer { left.listener.close() }
        try Tunnels.write(try Tunnels.goneChild(owner: try Tunnels.deadInstance(), socket: left.socket), in: reg)
        let report = ObserverRegistry(directory: reg).reapOrphans(grace: 0.2)
        #expect(report.discarded == 1)
        #expect(Tunnels.there(left.socket))
    }

    @Test func onlyTheSocketGoesAndAFolderWithAnythingElseStays() throws {
        let reg = Tunnels.scratch().appendingPathComponent("observers", isDirectory: true)
        let left = try Tunnels.leftovers()
        defer { left.listener.close() }
        let other = left.folder + "/notes.txt"
        try "kept".write(toFile: other, atomically: true, encoding: .utf8)
        try Tunnels.write(try Tunnels.goneChild(owner: try Tunnels.deadInstance(), socket: left.socket), in: reg)
        _ = ObserverRegistry(directory: reg).reapOrphans(grace: 0.2)
        #expect(!Tunnels.there(left.socket) && Tunnels.there(other))
    }

    @Test func aPlainFileNamedLikeTheSocketStays() throws {
        let reg = Tunnels.scratch().appendingPathComponent("observers", isDirectory: true)
        let folder = shortSocketDir() + "/Conn/tunnels/mbp-0a1b2c"
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let socket = folder + "/herdr.sock"
        try "not a socket".write(toFile: socket, atomically: true, encoding: .utf8)
        try Tunnels.write(try Tunnels.goneChild(owner: try Tunnels.deadInstance(), socket: socket), in: reg)
        _ = ObserverRegistry(directory: reg).reapOrphans(grace: 0.2)
        #expect(Tunnels.there(socket))
    }

    @Test func aLaunchFolderThatIsALinkIsLeftAlone() throws {
        let reg = Tunnels.scratch().appendingPathComponent("observers", isDirectory: true)
        let elsewhere = try Tunnels.leftovers(under: "elsewhere")
        defer { elsewhere.listener.close() }
        let tunnels = shortSocketDir() + "/Conn/tunnels"
        try FileManager.default.createDirectory(atPath: tunnels, withIntermediateDirectories: true)
        let link = tunnels + "/mbp-0a1b2c"
        try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: elsewhere.folder)
        try Tunnels.write(try Tunnels.goneChild(owner: try Tunnels.deadInstance(), socket: link + "/herdr.sock"), in: reg)
        let report = ObserverRegistry(directory: reg).reapOrphans(grace: 0.2)
        #expect(report.discarded == 1)
        #expect(Tunnels.there(elsewhere.socket) && Tunnels.there(link))
    }

    @Test func recordTunnelWritesAReceiptNamingItsKindSocketAndExecutable() throws {
        let dir = Tunnels.scratch(), reg = dir.appendingPathComponent("observers", isDirectory: true)
        let (child, _) = try Tunnels.runningInstance()
        defer { child.terminate() }
        let registry = ObserverRegistry(directory: reg)
        registry.recordTunnel(child.processIdentifier, socket: "/t/mbp-0a1b2c/herdr.sock", command: "ssh")
        let rs = registry.receipts()
        #expect(rs.count == 1 && rs[0].isTunnel && rs[0].socket == "/t/mbp-0a1b2c/herdr.sock" && rs[0].command == "ssh" && rs[0].ownerPid == getpid())
        registry.forget(child.processIdentifier)
        #expect(registry.receipts().isEmpty)
    }
}
