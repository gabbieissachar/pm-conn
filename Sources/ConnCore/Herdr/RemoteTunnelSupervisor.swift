// Starts and keeps the `ssh -N` of one remote machine (multi-machine slice H1). The rules it applies are in RemoteTunnel.swift; this file is the process, the clock and the loop.
//
//   - It builds the command line with `RemoteTunnelArguments` only, starts it with `SpawnedChild` (`posix_spawn`, never a shell: the child inherits no descriptor of Conn's), with no stdin, and reads its stderr.
//   - "Up" is decided by a JSON `ping` on a fresh connection through the tunnel socket, then a snapshot that has `panes`: what a Herdr answer looks like is what counts, not that ssh is alive.
//   - A child that ends is classified from its stderr (`RemoteStderrClass`) and restarted with the backoff 1, 2, 4, 8, 15, 30 s; a sign-in need is retried every 30 s and never prompted; a host
//     key problem stops until the person asks again (Reconnect), because Conn never accepts a key and never edits `known_hosts`.
//   - "Herdr is not running there" is a tunnel that is up whose far end closes every connection at once, three pings in a row.
//   - `restartNow()` (a wake from sleep, the Reconnect button) ends the child and starts over without waiting.
//   - The child gets a receipt (`ObserverRegistry`, kind `tunnel`) so a crashed Conn's tunnel is ended by the next launch, and `stop()` leaves no process and no socket behind.
//   - The private folder is made here (mode 0700, owned by this user); only this file writes into it.
import Foundation
import Darwin

public final class RemoteTunnelSupervisor: @unchecked Sendable {
    public struct Config: @unchecked Sendable {
        public var spec: RemoteMachineSpec
        public var place: RemoteTunnelPlace
        /// The executable that plays `ssh`: `/usr/bin/ssh` for a person's own launch; the stand-in in a scripted launch and in the tests.
        public var executable: String = "/usr/bin/ssh"
        public var environment: [String: String]
        public var backoff: [TimeInterval] = [1, 2, 4, 8, 15, 30]
        public var signInRetry: TimeInterval = 30
        /// How long a tunnel may take to answer its first ping before it counts as not reachable.
        public var connectingLimit: TimeInterval = 20
        public var pingInterval: TimeInterval = 5
        /// Pings while the tunnel is not up yet (so "up" shows within a moment of the socket appearing).
        public var connectPoll: TimeInterval = 0.25
        /// Pings while the tunnel is up but the far Herdr says nothing useful (not running, an unknown shape): each one opens a channel to the far machine, so they are slower than the first ones.
        public var idlePoll: TimeInterval = 2
        public var pingTimeout: TimeInterval = 3
        /// Pings in a row whose connection closes at once before the state is "Herdr is not running there".
        public var closedPings = 3
        public var discoveryTimeout: TimeInterval = 15
        /// How long a child gets to exit on SIGTERM before SIGKILL.
        public var termGrace: TimeInterval = 1.0
        public var registry: ObserverRegistry?
        public var now: @Sendable () -> Date = { Date() }
        public var log: @Sendable (String) -> Void = { _ in }

        public init(spec: RemoteMachineSpec, place: RemoteTunnelPlace, environment: [String: String]? = nil) {
            self.spec = spec
            self.place = place
            self.environment = environment ?? RemoteTunnelSupervisor.childEnvironment(from: ProcessInfo.processInfo.environment, keepAgent: true)
        }
    }

    /// The environment an ssh child gets: a short allow list, never the whole of Conn's. `keepAgent` keeps `SSH_AUTH_SOCK`, so a key held by the person's agent signs in under BatchMode
    /// (ForwardAgent is off, so the agent is used here and never offered to the far machine); the stand-in's launch and the tests drop it. `FAKE_SSH_*` passes for the stand-in.
    public static func childEnvironment(from base: [String: String], keepAgent: Bool) -> [String: String] {
        var env: [String: String] = [:]
        for (k, v) in base where ["PATH", "HOME", "USER", "LOGNAME", "LANG", "LC_ALL", "TMPDIR"].contains(k) || k.hasPrefix("FAKE_SSH_") { env[k] = v }
        if keepAgent, let a = base["SSH_AUTH_SOCK"] { env["SSH_AUTH_SOCK"] = a }
        if env["PATH"] == nil { env["PATH"] = "/usr/bin:/bin" }
        return env
    }

    private let config: Config
    private let onState: @Sendable (RemoteTunnelState) -> Void
    private let lock = NSCondition()
    private var generation = 0
    private var running = false
    private var stopped = true
    private var restartRequested = false
    private var child: SpawnedChild?
    /// The `ssh -G` asked before each tunnel child, while it runs.
    private var probe: SpawnedChild?
    private var childDestination: RemoteDestination?
    private var currentState: RemoteTunnelState = .connecting
    private var farSocket: String?
    private var done = DispatchSemaphore(value: 0)
    private var worker: Thread?

    public init(config: Config, onState: @escaping @Sendable (RemoteTunnelState) -> Void = { _ in }) {
        self.config = config
        self.onState = onState
        self.farSocket = config.spec.farSocket
    }

    public var state: RemoteTunnelState { lock.lock(); defer { lock.unlock() }; return currentState }
    public var localSocketPath: String { config.place.socketPath }
    /// The pid of the running ssh (or its stand-in), nil when none runs. For a check that kills it.
    public var childProcessID: Int32? { lock.lock(); defer { lock.unlock() }; return child.flatMap { $0.isRunning ? $0.pid : nil } }
    /// Where ssh said the alias leads when the running tunnel child was started: what that child reaches for its whole life, whatever the ssh config says later. nil with no tunnel child, or when
    /// ssh gave no answer. The remembered sending choice is bound to it.
    public var destination: RemoteDestination? { lock.lock(); defer { lock.unlock() }; return childDestination }
    /// The endpoint the store and the client use for this tunnel: the tunnel's folder plays Herdr's session folder, the session is `<machine>-<instance>`, and there is no local `herdr`.
    public var endpoint: HerdrEndpoint { HerdrEndpoint.remote(machine: config.spec.id, place: config.place) }

    // MARK: control

    /// Check the configuration, make the private folder, start the loop. A configuration that is not allowed starts nothing and ends in `refused`.
    public func start() {
        lock.lock()
        guard stopped else { lock.unlock(); return }
        stopped = false; restartRequested = false; generation += 1
        let g = generation
        lock.unlock()
        do {
            _ = try config.spec.validated()
            _ = try RemoteTunnelArguments.discovery(spec: config.spec)
            try prepareFolder()
        } catch {
            set(.refused("\(error)"))
            lock.lock(); stopped = true; lock.unlock()
            return
        }
        set(.connecting)
        done = DispatchSemaphore(value: 0)
        let finished = done
        let t = Thread { [weak self] in self?.loop(generation: g); finished.signal() }
        t.name = "conn-remote-tunnel"
        lock.lock(); worker = t; lock.unlock()
        t.start()
    }

    /// Ends the loop, the child and its socket. When it returns, no process of this tunnel is left (unless it was called from the loop's own callback).
    public func stop() {
        lock.lock()
        guard !stopped else { lock.unlock(); return }
        stopped = true; generation += 1
        let w = worker
        lock.broadcast()
        lock.unlock()
        killChild()
        if w == nil || Thread.current !== w { _ = done.wait(timeout: .now() + 5) }
        removeSocket()
        rmdir(config.place.directory + "/" + config.place.session)           // only an empty folder goes; nothing else is ever removed here
    }

    /// A wake from sleep or the Reconnect button: end the child and start over without waiting out a backoff.
    public func restartNow() {
        lock.lock(); restartRequested = true; lock.broadcast(); lock.unlock()
    }

    // MARK: the loop

    private enum Outcome { case stopped, restart, exited(RemoteStderrClass) }

    private func current(_ g: Int) -> Bool { lock.lock(); defer { lock.unlock() }; return !stopped && generation == g }

    private func set(_ s: RemoteTunnelState) {
        lock.lock()
        let changed = currentState != s
        currentState = s
        lock.unlock()
        if changed { config.log("state: \(RemoteStatusText.reason(for: s))"); onState(s) }
    }

    /// Sleeps up to `seconds` or until stopped or asked to restart. True if it ended early for a restart request.
    private func sleep(_ seconds: TimeInterval?, generation g: Int) -> Bool {
        let end = seconds.map { Date().addingTimeInterval($0) }
        lock.lock(); defer { lock.unlock() }
        while !stopped, generation == g, !restartRequested {
            if let end = end { if !lock.wait(until: end) { return false } } else { lock.wait() }
        }
        let r = restartRequested
        restartRequested = false
        return r
    }

    private func loop(generation g: Int) {
        var attempt = 0
        var failingSince: Date?
        while current(g) {
            // 1. Where the far socket is.
            if farSocket == nil {
                switch discover() {
                case .found(let path): farSocket = path
                case .herdrNotRunning:
                    set(.herdrNotRunning)
                    _ = sleepForBackoff(&attempt, generation: g)
                    continue
                case .failed(let klass):
                    if !handle(klass, attempt: &attempt, failingSince: &failingSince, generation: g) { return }
                    continue
                }
            }
            guard let far = farSocket else { continue }
            // 2. The tunnel.
            switch runTunnel(far: far, generation: g) {
            case .stopped: return
            case .restart:
                attempt = 0; failingSince = nil
                farSocket = config.spec.farSocket            // a Reconnect asks the far machine again when the spec gave no socket
                continue
            case .exited(let klass):
                if case .farSocketMissing = klass { farSocket = config.spec.farSocket; set(.herdrNotRunning); _ = sleepForBackoff(&attempt, generation: g); continue }
                if state.isUp { attempt = 0; failingSince = nil }
                if !handle(klass, attempt: &attempt, failingSince: &failingSince, generation: g) { return }
            }
        }
    }

    /// Waits the next backoff step. True when a restart request cut it short.
    private func sleepForBackoff(_ attempt: inout Int, generation g: Int) -> Bool {
        let wait = config.backoff[min(attempt, config.backoff.count - 1)]
        attempt += 1
        return sleep(wait, generation: g)
    }

    /// Sets the state for a failure and waits as that state says. False when the loop should end.
    private func handle(_ klass: RemoteStderrClass, attempt: inout Int, failingSince: inout Date?, generation g: Int) -> Bool {
        switch klass {
        case .hostKeyProblem:
            set(.hostKeyProblem)
            _ = sleep(nil, generation: g)                                  // only Reconnect (or stop) moves on
        case .signInNeeded:
            set(.signInNeeded)
            _ = sleep(config.signInRetry, generation: g)
        case .farSocketMissing:
            set(.herdrNotRunning)
            _ = sleepForBackoff(&attempt, generation: g)
        case .other(let detail):
            if failingSince == nil { failingSince = config.now() }
            set(.notReachable(since: failingSince ?? config.now(), detail: detail.isEmpty ? "the tunnel ended" : detail))
            _ = sleepForBackoff(&attempt, generation: g)
        }
        return current(g)
    }

    // MARK: discovery

    private enum Discovery { case found(String), herdrNotRunning, failed(RemoteStderrClass) }

    private func discover() -> Discovery {
        guard let args = try? RemoteTunnelArguments.discovery(spec: config.spec) else { return .failed(.other("the configuration is not allowed")) }
        let p: SpawnedChild
        do { p = try SpawnedChild.launch(executable: config.executable, arguments: args, environment: config.environment, output: .both) }
        catch { return .failed(.other("ssh could not start")) }
        let outBox = Box(), errBox = Box()
        let group = DispatchGroup()
        group.enter(); Thread.detachNewThread { outBox.set(p.standardOutput?.readDataToEndOfFile() ?? Data()); group.leave() }
        group.enter(); Thread.detachNewThread { errBox.set(p.standardError?.readDataToEndOfFile() ?? Data()); group.leave() }
        lock.lock(); child = p; let stoppedAlready = stopped; lock.unlock()
        if stoppedAlready { terminate(p) }                     // a stop that came between the check and here has not seen this child
        let timedOut = group.wait(timeout: .now() + config.discoveryTimeout) == .timedOut
        if timedOut { terminate(p) ; _ = group.wait(timeout: .now() + 2) }
        p.wait()
        lock.lock(); if child === p { child = nil }; lock.unlock()
        if timedOut { return .failed(.other("no answer within \(Int(config.discoveryTimeout)) s")) }
        let lines = String(decoding: errBox.data, as: UTF8.self).split(whereSeparator: \.isNewline).map(String.init)
        if p.exitCode != 0 { return .failed(RemoteStderrClass.classify(lines)) }
        if let path = RemoteTunnelArguments.farSocket(fromSessionList: outBox.data, session: config.spec.farSession) { return .found(path) }
        // A list that parses but does not have the session running: Herdr (or that session) is not running there. A list that does not parse is a shape Conn does not know.
        if HerdrSessions.parse(outBox.data) != nil { return .herdrNotRunning }
        return .failed(.other("the far machine's session list could not be read"))
    }

    private final class Box: @unchecked Sendable {
        private let l = NSLock(); private var d = Data()
        var data: Data { l.lock(); defer { l.unlock() }; return d }
        func set(_ x: Data) { l.lock(); d = x; l.unlock() }
    }

    // MARK: one tunnel process

    private enum Ping { case answer([String: Any]), noSocket, closedAtOnce, timedOut, garbled }

    private func ping() -> Ping {
        guard let s = UnixLineSocket(path: config.place.socketPath) else { return .noSocket }
        defer { s.close() }
        guard s.writeLine(["id": "conn_ping", "method": "ping", "params": [String: Any]()]) else { return .closedAtOnce }
        guard let line = s.readLine(timeout: config.pingTimeout) else { return s.timedOut ? .timedOut : .closedAtOnce }
        guard let obj = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any], let result = obj["result"] as? [String: Any] else { return .garbled }
        return .answer(result)
    }

    private func runTunnel(far: String, generation g: Int) -> Outcome {
        let args: [String]
        do { args = try RemoteTunnelArguments.tunnel(spec: config.spec, localSocket: config.place.socketPath, farSocket: far) }
        catch { set(.refused("\(error)")); return .exited(.other("\(error)")) }
        let destination = askDestination()                                   // just before the child starts, so both read the same ssh config
        if !current(g) { return .stopped }
        removeSocket()                                                       // a stale file of an earlier child; the folder is ours alone
        let lines = LineTail(keep: 20)
        let reader = DispatchGroup()
        let p: SpawnedChild
        do { p = try SpawnedChild.launch(executable: config.executable, arguments: args, environment: config.environment, output: .standardError) }
        catch { return .exited(.other("ssh could not start")) }
        reader.enter()
        // A thread of its own, not a dispatch worker: this read blocks for as long as the tunnel lives, and a pool of workers that long reads can fill would starve everything else that needs one.
        Thread.detachNewThread {
            var buffer = Data()
            guard let h = p.standardError else { reader.leave(); return }
            while true {
                let chunk = h.availableData
                if chunk.isEmpty { break }
                buffer.append(chunk)
                while let nl = buffer.firstIndex(of: 0x0a) {
                    lines.add(String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self))
                    buffer.removeSubrange(buffer.startIndex...nl)
                }
                if buffer.count > 4096 { buffer.removeAll() }
            }
            if !buffer.isEmpty { lines.add(String(decoding: buffer, as: UTF8.self)) }
            reader.leave()
        }
        lock.lock(); child = p; childDestination = destination; let stoppedAlready = stopped; lock.unlock()
        if stoppedAlready { terminate(p) }
        config.registry?.recordTunnel(p.pid, socket: config.place.socketPath, command: (config.executable as NSString).lastPathComponent)
        let started = Date()
        var closedStreak = 0, silentStreak = 0
        var reachedHerdr = false
        var nextPing = Date()
        defer {
            terminate(p)
            p.wait()
            _ = reader.wait(timeout: .now() + 1)
            lock.lock(); if child === p { child = nil; childDestination = nil }; lock.unlock()
            config.registry?.forget(p.pid)
            removeSocket()
        }
        while true {
            lock.lock(); let stop = stopped || generation != g; let restart = restartRequested; if restart { restartRequested = false }; lock.unlock()
            if stop { return .stopped }
            if restart { set(.connecting); return .restart }
            if !p.isRunning {
                // The child is gone, so its stderr ends at once; the generous limit is only for a reader thread that a busy machine has not run yet (a line missed here would read as "not reachable").
                _ = reader.wait(timeout: .now() + 5)
                return .exited(RemoteStderrClass.classify(lines.all))
            }
            if Date() >= nextPing {
                let up = state.isUp
                switch ping() {
                case .answer(let info):
                    closedStreak = 0; silentStreak = 0
                    if verifyAndSetUp(RemoteHerdrInfo(pingResult: info)) { reachedHerdr = true }
                case .noSocket:
                    if up { return .exited(.other("the tunnel's socket is gone")) }
                case .closedAtOnce:
                    closedStreak += 1; reachedHerdr = true
                    if closedStreak >= config.closedPings { set(.herdrNotRunning) }
                case .timedOut:
                    silentStreak += 1
                    if silentStreak >= 3 { return .exited(.other("no answer through the tunnel")) }
                case .garbled:
                    set(.unknownReply)
                }
                if !reachedHerdr, Date().timeIntervalSince(started) > config.connectingLimit { return .exited(.other("no answer within \(Int(config.connectingLimit)) s")) }
                let quiet: Bool = { switch state { case .herdrNotRunning, .unknownReply: return true; default: return false } }()
                nextPing = Date().addingTimeInterval(state.isUp ? config.pingInterval : quiet ? config.idlePoll : config.connectPoll)
            }
            // A short wait that a stop or a restart request cuts short.
            lock.lock()
            if !stopped, generation == g, !restartRequested { _ = lock.wait(until: Date().addingTimeInterval(0.05)) }
            lock.unlock()
        }
    }

    /// `ssh -G` for the tunnel child about to start. It connects to nothing. nil when there is no answer in time or it cannot be read.
    private func askDestination() -> RemoteDestination? {
        guard let args = try? RemoteTunnelArguments.configDump(spec: config.spec),
              let p = try? SpawnedChild.launch(executable: config.executable, arguments: args, environment: config.environment, output: .both) else { return nil }
        let outBox = Box()
        let group = DispatchGroup()
        group.enter(); Thread.detachNewThread { outBox.set(p.standardOutput?.readDataToEndOfFile() ?? Data()); group.leave() }
        group.enter(); Thread.detachNewThread { _ = p.standardError?.readDataToEndOfFile(); group.leave() }
        lock.lock(); probe = p; let stoppedAlready = stopped; lock.unlock()
        if stoppedAlready { terminate(p) }
        let timedOut = group.wait(timeout: .now() + config.discoveryTimeout) == .timedOut
        if timedOut { terminate(p); _ = group.wait(timeout: .now() + 2) }
        p.wait()
        lock.lock(); if probe === p { probe = nil }; lock.unlock()
        return !timedOut && p.exitCode == 0 ? RemoteDestination.parse(configDump: outBox.data) : nil
    }

    /// A ping was answered: the tunnel is up when a snapshot has the shape Conn knows, else the far Herdr speaks something else.
    /// True when the far Herdr's answer settled the question (up, or a shape Conn does not know); false when the snapshot could not be read yet, which leaves the connecting limit running.
    @discardableResult
    private func verifyAndSetUp(_ info: RemoteHerdrInfo) -> Bool {
        let client = HerdrClient(endpoint: endpoint)
        client.timeout = config.pingTimeout
        do {
            let obj = try client.call(.snapshot)
            if Snapshot(response: obj) == nil { set(.unknownReply) } else { set(.up(info)) }
            return true
        } catch HerdrError.malformed { set(.unknownReply); return true }
        catch HerdrError.rejected { set(.unknownReply); return true }       // it answered `ping` and refuses the snapshot call: not a Herdr Conn knows
        catch { return false }                                               // not answering yet: the next ping decides
    }

    // MARK: processes and files

    private final class LineTail: @unchecked Sendable {
        private let l = NSLock(); private var lines: [String] = []; private let keep: Int
        init(keep: Int) { self.keep = keep }
        func add(_ s: String) { l.lock(); lines.append(String(s.prefix(300))); if lines.count > keep { lines.removeFirst(lines.count - keep) }; l.unlock() }
        var all: [String] { l.lock(); defer { l.unlock() }; return lines }
    }

    /// SIGTERM, then SIGKILL after the grace period. Returns once the process is gone.
    private func terminate(_ p: SpawnedChild) {
        guard p.isRunning else { return }
        p.terminate()
        _ = p.wait(timeout: config.termGrace)
        p.killNow()
    }

    private func killChild() {
        lock.lock(); let running = [child, probe].compactMap { $0 }; lock.unlock()
        running.forEach { terminate($0) }
    }

    /// Only the socket of this tunnel, in the folder only Conn writes.
    private func removeSocket() { unlink(config.place.socketPath) }

    /// The tunnel folder and this tunnel's folder in it: made if missing, owned by this user, mode 0700, never a link. Throws a refusal rather than use a folder someone else could write.
    private func prepareFolder() throws {
        let fm = FileManager.default
        for path in [config.place.directory, config.place.directory + "/" + config.place.session] {
            var st = stat()
            if lstat(path, &st) != 0 {
                do { try fm.createDirectory(atPath: path, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]) }
                catch { throw RemoteTunnelRefusal("The private folder for the tunnel could not be made") }
                guard lstat(path, &st) == 0 else { throw RemoteTunnelRefusal("The private folder for the tunnel could not be made") }
            }
            guard (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else { throw RemoteTunnelRefusal("The private folder for the tunnel is not a folder of this user") }
            if (st.st_mode & 0o777) != 0o700 { guard chmod(path, 0o700) == 0 else { throw RemoteTunnelRefusal("The private folder for the tunnel could not be made private") } }
        }
    }
}

extension RemoteTunnelPlace {
    /// What a launch that never quit left here, for the next launch's reap: its socket, then its own folder. Only a socket is unlinked, only from a real folder of this user (not a link), and
    /// a folder that holds anything else stays.
    func removeLeftovers() {
        let folder = directory + "/" + session
        var st = stat()
        guard lstat(folder, &st) == 0, (st.st_mode & S_IFMT) == S_IFDIR, st.st_uid == getuid() else { return }
        if lstat(socketPath, &st) == 0, (st.st_mode & S_IFMT) == S_IFSOCK { unlink(socketPath) }
        rmdir(folder)
    }
}

extension HerdrEndpoint {
    /// The endpoint of a remote machine's tunnel: the tunnel's folder plays Herdr's session folder and the session is `<machine>-<instance>`. There is no local `herdr` (an empty path, never searched
    /// for), so nothing can attach a client or open an observe child, and the stand-in and real-session probes never apply.
    public static func remote(machine: String, place: RemoteTunnelPlace) -> HerdrEndpoint {
        HerdrEndpoint(session: place.session, socketDirectory: place.directory, binaryPath: "", remoteMachine: machine)
    }
}
