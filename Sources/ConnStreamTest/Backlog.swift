// The backlog measurement (ROADMAP L21): what happens to decoded pane frames while the queue that applies them is stalled.
// In the app that queue is the main queue, so a stalled main thread is exactly this. The harness blocks a serial queue for `stallSeconds` while a pane streams,
// reads this process's footprint at the start, the middle and the end of the stall, then releases the queue and times how long the pile takes to run.
// It observes one pane and writes nothing to it.
import Foundation
import ConnCore
import Darwin

extension LiveTests {
    static func backlog(_ endpoint: HerdrEndpoint, pane: Agent, size: PaneSize, stallSeconds: Double, label: String, limits: FrameRelay.Limits? = nil) -> [String: Any] {
        let q = DispatchQueue(label: "backlog")
        let engine = GridEngine()
        let source = ObserveProcessSource(endpoint: endpoint)
        if let limits { source.frameLimits = limits }
        let session = PaneSession(engine: engine, source: source, queue: q)
        func footprintMB() -> Double { Double(ProcessUsage.read(getpid())?.footprint ?? 0) / ProcessUsage.mebibyte }
        q.sync { session.configure(pane: pane.pane, size: size) }
        guard sleepUntil(10, { q.sync { session.state == .live } }) else {
            q.sync { session.stop() }
            return ["error": "no first frame", "label": label]
        }
        // Let the stream settle, then take the baseline the stall is measured against.
        Thread.sleep(forTimeInterval: 1.5)
        let loadBefore = loadAverage()
        let framesBefore = q.sync { session.stats.frames }, bytesBefore = q.sync { session.stats.bytes }
        let startMB = footprintMB()
        // The stalled queue: one block that does not return until the release.
        let release = DispatchSemaphore(value: 0)
        let stalledAt = monotonicNanos()
        q.async { release.wait() }
        Thread.sleep(forTimeInterval: stallSeconds / 2)
        let midMB = footprintMB()
        Thread.sleep(forTimeInterval: stallSeconds / 2)
        let endMB = footprintMB()
        let stalledFor = Double(monotonicNanos() - stalledAt) / 1e9
        // The release: everything queued during the stall runs now. `q.sync {}` returns after the last block that was queued before it.
        let releasedAt = monotonicNanos()
        release.signal()
        q.sync {}
        let drainMillis = Double(monotonicNanos() - releasedAt) / 1e6
        let drainedMB = footprintMB()
        let (applied, appliedBytes, restarts, stats) = q.sync { (session.stats.frames - framesBefore, session.stats.bytes - bytesBefore, session.stats.reconnects, session.stats) }
        _ = stats
        // Does the screen end up right? Compare with the server's own view once the stream is live again.
        let client = HerdrClient(endpoint: endpoint)
        var matches = false
        let deadline = Date().addingTimeInterval(8)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.1)
            if let text = try? client.readPane(pane.pane, source: .visible, ansi: false), normalizedText(text) == q.sync(execute: { normalizedScreen(engine) }) { matches = true; break }
        }
        var out: [String: Any] = [
            "label": label, "paneSize": "\(size.cols)x\(size.rows)", "stallSeconds": (stalledFor * 10).rounded() / 10,
            "framesRunAfterRelease": applied, "bytesRunAfterRelease": appliedBytes,
            "framesPerSecondDuringStall": (Double(applied) / stalledFor * 10).rounded() / 10, "bytesPerSecondDuringStall": Int(Double(appliedBytes) / stalledFor),
            "footprintMB": ["start": r2(startMB), "middle": r2(midMB), "endOfStall": r2(endMB), "afterDrain": r2(drainedMB)],
            "footprintGrowthMBPerSecond": r2((endMB - startMB) / stalledFor),
            "drainMillis": r2(drainMillis), "reconnectsDuringRun": restarts,
            "screenMatchesPaneReadAfterwards": matches, "loadAverage": ["before": loadBefore, "after": loadAverage()],
        ]
        out.merge(backlogExtras(session, q)) { a, _ in a }
        q.sync { session.stop() }
        return out
    }

    private static func r2(_ v: Double) -> Double { (v * 100).rounded() / 100 }

    private static func loadAverage() -> Double {
        var l = [Double](repeating: 0, count: 1)
        getloadavg(&l, 1)
        return r2(l[0])
    }

    /// What the bound did: restarts for falling behind, and what was queued when the last began.
    private static func backlogExtras(_ session: PaneSession, _ q: DispatchQueue) -> [String: Any] {
        q.sync { ["restartsWhenBehind": session.stats.restartsWhenBehind, "lastBehindFrames": session.stats.lastBehindFrames, "lastBehindBytes": session.stats.lastBehindBytes] }
    }
}
