// ConnStreamTest: the read-only Herdr stream test (decision D2) and its stand-in twin.
//   compat      --session S
//   lag         --session S [--pane ID] --seconds N
//   coldstart   --session S --rounds N
//   fleet       --session S --observers N --seconds N [--server-pid PID]
//   slow        --session S [--pane ID] --pause N
//   backlog     --session S [--pane ID] --stall N [--label TEXT] [--limit-frames N --limit-bytes N]   (L21: queue stalled for N seconds while a pane streams)
//   record      --session fm-lab-... --pane ID --out DIR --go FILE --done FILE   (L20: record a lab session for HerdrReplayTests)
//   fake-suite  --fake-bin PATH [--out DIR]       (stand-in Herdr: latency, reconnect, mismatch, 32-pane load)
// Results are JSON on stdout. Nothing here sends text, keys, resize or lifecycle calls to Herdr; `record` only reports a new state for a lab agent.
import Foundation
import ConnCore

setvbuf(stdout, nil, _IOLBF, 0)
var args = Array(CommandLine.arguments.dropFirst())
guard let cmd = args.first else { log("usage: ConnStreamTest compat|lag|coldstart|fleet|slow|backlog|record|fake-suite ..."); exit(2) }
args.removeFirst()

let session = option("--session", args) ?? "demo"
let endpoint = HerdrEndpoint(session: session)

func liveSnapshot() -> Snapshot {
    do { return try HerdrClient(endpoint: endpoint).snapshot() } catch { log("cannot read session \(session): \(error)"); exit(1) }
}

func chosenPane(_ snap: Snapshot) -> Agent {
    if let id = option("--pane", args), let a = snap.agent(id) { return a }
    let n = Int(option("--index", args) ?? "0") ?? 0
    let picks = LiveTests.pickPanes(snap, count: n + 1)
    guard n < picks.count else { log("no pane at index \(n)"); exit(1) }
    return picks[n]
}

switch cmd {
case "compat":
    emit(LiveTests.compat(endpoint))
case "lag":
    let snap = liveSnapshot()
    let pane = chosenPane(snap)
    emit(LiveTests.lag(endpoint, pane: pane, size: snap.paneSizes[pane.pane] ?? PaneSize(cols: 66, rows: 59), seconds: Double(option("--seconds", args) ?? "60") ?? 60))
case "coldstart":
    let snap = liveSnapshot()
    emit(LiveTests.coldStart(endpoint, panes: LiveTests.pickPanes(snap, count: 8, workingFirst: false), sizes: snap.paneSizes, rounds: Int(option("--rounds", args) ?? "12") ?? 12))
case "fleet":
    emit(LiveTests.fleet(endpoint, observers: Int(option("--observers", args) ?? "1") ?? 1, seconds: Double(option("--seconds", args) ?? "60") ?? 60,
                         serverPID: option("--server-pid", args).flatMap { Int32($0) }, label: option("--label", args) ?? "fleet"))
case "slow":
    let snap = liveSnapshot()
    let pane = chosenPane(snap)
    emit(LiveTests.slowConsumer(endpoint, pane: pane, size: snap.paneSizes[pane.pane] ?? PaneSize(cols: 66, rows: 59), pausedSeconds: Double(option("--pause", args) ?? "20") ?? 20))
case "backlog":
    let snap = liveSnapshot()
    let pane = chosenPane(snap)
    emit(LiveTests.backlog(endpoint, pane: pane, size: snap.paneSizes[pane.pane] ?? PaneSize(cols: 66, rows: 59), stallSeconds: Double(option("--stall", args) ?? "20") ?? 20, label: option("--label", args) ?? "backlog",
                         limits: option("--limit-frames", args).flatMap { f in option("--limit-bytes", args).flatMap(Int.init).flatMap { b in Int(f).map { FrameRelay.Limits(frames: $0, bytes: b) } } }))
case "record":
    guard let pane = option("--pane", args), let out = option("--out", args), let go = option("--go", args), let done = option("--done", args) else { log("record needs --pane, --out, --go and --done"); exit(2) }
    do { emit(try Recorder.record(endpoint: endpoint, pane: pane, outParent: URL(fileURLWithPath: out), goFile: go, doneFile: done)) }
    catch { log("record: \(error)"); exit(1) }
case "rowdiff":
    let snap = liveSnapshot()
    let pane = chosenPane(snap)
    emit(LiveTests.rowDiff(endpoint, pane: pane, size: snap.paneSizes[pane.pane] ?? PaneSize(cols: 66, rows: 59)))
case "fake-suite":
    guard let bin = option("--fake-bin", args) else { log("--fake-bin required"); exit(2) }
    emit(FakeSuite.run(fakeBin: bin))
default:
    log("unknown command \(cmd)"); exit(2)
}
