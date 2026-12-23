import Foundation
import ConnCore
import FakeHerdrKit

/// A short, unique socket directory: a Unix socket path is limited to 104 bytes, so it cannot live in a deep temp path.
func shortSocketDir() -> String {
    let d = "/tmp/hf-\(getpid())-\(UInt32.random(in: 0..<1_000_000))"
    try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
    return d
}

/// Where the tests that block run. Swift Testing runs a synchronous test on the concurrency pool, which has one thread for each core and serves all the async work of the run. Tests that block
/// there (a wait, a socket call, a child process) can hold every one of them while they wait for work that then gets no thread: the whole run stops until a timeout (three minutes, seen in
/// process samples of a full run). This actor runs its tests on a serial queue of its own, outside the pool, one at a time. Put it on every suite with a synchronous test that blocks, and
/// never start a `Task {}` in such a test and then wait for it: that task needs this actor.
@globalActor actor BlockingTests {
    static let shared = BlockingTests()
    private let queue = DispatchSerialQueue(label: "conn.blocking-tests")
    nonisolated var unownedExecutor: UnownedSerialExecutor { queue.asUnownedSerialExecutor() }
}

/// How long a test waits for something to happen, in seconds. A wait that succeeds returns the moment its condition holds, so the number costs nothing when things work and only a failing
/// wait pays it. It is long because a test process that shares a machine with builds and other work can go a minute without a turn: with 64 busy loops beside the suite (2026-11-27), tests
/// that waited 30 seconds failed at 32 to 41 seconds, and a run that began right after a build took 44 seconds where the same run takes 20. A wait that a test needs to be SHORT (the time
/// a person has to undo, how long a request may take) is not made longer here: such a test sets the window so large that no starvation can reach it (see `testWindow`).
let testPatience: TimeInterval = 180

/// A window a test sets so that it never ends by itself within the test: where a test means "nobody would sit this out" (the time a person has to undo a message, the budget of a request that
/// should be answered at once), a window of seconds is a race against the scheduler on a loaded machine, and this one is an hour.
let testWindow: TimeInterval = 3600

/// It blocks its thread. A suite that waits with it, or blocks in any other way, is therefore `@BlockingTests`, so that the thread is not one of Swift's concurrency pool.
///
/// Polls `condition` until it holds. The default is generous on purpose: a wait that succeeds returns at once, and a 5-second bound failed whenever the machine was busy
/// (several agents building at once), which showed up as a different timing test failing on each full run (`testPatience`).
func waitUntil(_ timeout: TimeInterval = testPatience, _ condition: () -> Bool) -> Bool {
    let end = Date().addingTimeInterval(timeout)
    while Date() < end {
        if condition() { return true }
        let next = Date().addingTimeInterval(0.02)
        RunLoop.current.run(until: next)
        // On a test's thread the run loop often has nothing to wait for and returns at once: sleep out the slice, or every wait spins a core.
        Thread.sleep(until: next)
    }
    return condition()
}

func makeServer(session: String = "fake1", agents: Int = 6, dir: String? = nil, configure: ((inout FakeHerdrServer.Config) -> Void)? = nil) throws -> (FakeHerdrServer, HerdrEndpoint) {
    let d = dir ?? shortSocketDir()
    var cfg = FakeHerdrServer.Config(directory: d, session: session)
    cfg.agents = agents
    configure?(&cfg)
    let server = FakeHerdrServer(config: cfg)
    try server.start()
    return (server, HerdrEndpoint(session: session, socketDirectory: d, binaryPath: ""))
}

/// Streams frames straight from the stand-in's stream socket (the real source is a child process; this skips the shim).
final class DirectStreamSource: PaneStreamSource {
    let endpoint: HerdrEndpoint
    private var sock: UnixLineSocket?
    var processID: Int32? { nil }
    init(endpoint: HerdrEndpoint) { self.endpoint = endpoint }

    func start(pane: String, cols: Int, rows: Int, queue: DispatchQueue,
               onFrame: @escaping (TerminalFrame, UInt64) -> Void, onEnd: @escaping (StreamEnd) -> Void) {
        guard let s = UnixLineSocket(path: endpoint.fakeStreamSocketPath) else { queue.async { onEnd(.failedToStart("no stream socket")) }; return }
        sock = s
        s.writeLine(["pane": pane, "cols": cols, "rows": rows])
        Thread.detachNewThread {
            while let line = s.readLine() {
                let arrived = monotonicNanos()
                if let f = FrameCodec.decode(line) { queue.async { onFrame(f, arrived) } }
            }
            queue.async { onEnd(.exited(status: 0, stderr: "")) }
        }
    }

    func stop() { sock?.shutdown(); sock = nil }
}

/// The main queue does not run under the test runner; sessions and stores report on this one instead.
let testQueue = DispatchQueue(label: "conn.tests")
