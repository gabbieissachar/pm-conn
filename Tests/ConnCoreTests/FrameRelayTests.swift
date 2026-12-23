import Testing
import Foundation
@testable import ConnCore

/// The bound on decoded frames waiting for the queue that applies them (ROADMAP L21, `FrameRelay`): while that queue is stalled the pile stops at a limit, and once it is
/// reached the stream ends as `.fellBehind` and the pile is skipped instead of applied.
@Suite("Frame backlog") @BlockingTests struct FrameRelayTests {
    private func frame(_ seq: UInt64, bytes: Int = 100, full: Bool = false) -> TerminalFrame {
        TerminalFrame(full: full, width: 20, height: 5, seq: seq, bytes: [UInt8](repeating: 0x61, count: bytes))
    }

    /// A serial queue that does nothing until `release()`: the main thread of the app, stalled.
    private final class Stalled {
        let queue = DispatchQueue(label: "stalled")
        private let gate = DispatchSemaphore(value: 0)
        init() { queue.async { [gate] in gate.wait() } }
        func release() { gate.signal() }
    }

    /// Everything the relay delivered, read and written on the relay's queue.
    private final class Log: @unchecked Sendable {
        var frames: [UInt64] = []
        var ends: [StreamEnd] = []
    }

    private func relay(_ q: DispatchQueue, _ log: Log, frames: Int = 1000, bytes: Int = 8 << 20) -> FrameRelay {
        FrameRelay(queue: q, limits: .init(frames: frames, bytes: bytes), onFrame: { f, _ in log.frames.append(f.seq) }, onEnd: { log.ends.append($0) })
    }

    @Test func framesUnderTheLimitAreDeliveredInOrderAndTheCountsReturnToZero() {
        let q = DispatchQueue(label: "t1"), log = Log()
        let r = relay(q, log, frames: 10)
        for i in 1...50 { #expect(r.push(frame(UInt64(i)), arrivedAt: 0)); q.sync {} }       // the queue keeps up: never more than one pending
        q.sync {}
        #expect(q.sync { log.frames } == Array(1...50).map(UInt64.init))
        #expect(r.pending.frames == 0 && r.pending.bytes == 0)
        #expect(q.sync { log.ends }.isEmpty && !r.isBehind)
    }

    @Test func aStalledQueueStopsTheBacklogAtTheFrameLimitAndEndsTheStreamOnce() {
        let s = Stalled(), log = Log()
        let r = relay(s.queue, log, frames: 10)
        var accepted = 0, refused = 0
        for i in 1...200 { if r.push(frame(UInt64(i)), arrivedAt: 0) { accepted += 1 } else { refused += 1 } }
        #expect(accepted == 10 && refused == 190)
        #expect(r.pending.frames == 10 && r.pending.bytes == 1000)           // the pile is the limit, not the 200 that came
        #expect(r.isBehind)
        s.release()
        s.queue.sync {}
        // One end, and none of the queued frames is applied: the restart replaces the screen, and a changed-row frame is never applied to a screen it does not match.
        #expect(s.queue.sync { log.ends } == [.fellBehind(frames: 10, bytes: 1000)])
        #expect(s.queue.sync { log.frames }.isEmpty)
        #expect(r.pending.frames == 0)
    }

    @Test func theByteLimitTripsToo() {
        let s = Stalled(), log = Log()
        let r = relay(s.queue, log, frames: 1000, bytes: 1000)
        for i in 1...20 { r.push(frame(UInt64(i), bytes: 300), arrivedAt: 0) }
        #expect(r.pending.frames == 3 && r.pending.bytes == 900)
        #expect(r.isBehind)
        s.release()
        s.queue.sync {}
        #expect(s.queue.sync { log.ends } == [.fellBehind(frames: 3, bytes: 900)])
    }

    @Test func anEmptyQueueAcceptsAFrameLargerThanTheByteLimit() {
        // One frame alone is never "behind": otherwise a pane whose single full frame is bigger than the limit would restart for ever.
        let q = DispatchQueue(label: "t4"), log = Log()
        let r = relay(q, log, frames: 10, bytes: 100)
        #expect(r.push(frame(1, bytes: 5000, full: true), arrivedAt: 0))
        q.sync {}
        #expect(q.sync { log.frames } == [1] && !r.isBehind)
    }

    @Test func aClosedRelayRefusesFramesAndSkipsTheOnesStillQueued() {
        let s = Stalled(), log = Log()
        let r = relay(s.queue, log)
        r.push(frame(1), arrivedAt: 0)
        r.close()
        #expect(!r.push(frame(2), arrivedAt: 0))
        s.release()
        s.queue.sync {}
        #expect(s.queue.sync { log.frames }.isEmpty && s.queue.sync { log.ends }.isEmpty)   // a stop is not an end
    }

    // MARK: through the real source

    /// A `herdr` that prints `count` frames at once and then waits, as a stream does while its pane is busy.
    private func floodingHerdr(count: Int) throws -> (HerdrEndpoint, String) {
        let dir = shortSocketDir()
        let lines = (1...count).map { i -> String in
            String(decoding: FrameCodec.encode(TerminalFrame(full: i == 1, width: 20, height: 5, seq: UInt64(i), bytes: Array("frame \(i)".utf8))), as: UTF8.self)
        }
        try (lines.joined(separator: "\n") + "\n").write(toFile: dir + "/frames.jsonl", atomically: true, encoding: .utf8)
        let shim = dir + "/herdr"
        try "#!/bin/sh\ncat '\(dir)/frames.jsonl'\nexec sleep 60\n".write(toFile: shim, atomically: true, encoding: .utf8)
        chmod(shim, 0o755)
        return (HerdrEndpoint(session: "fake1", socketDirectory: dir, binaryPath: shim), dir)
    }

    @Test func theRealSourceStopsItsChildAndReportsFellBehindWhenTheQueueIsStalled() throws {
        let (endpoint, _) = try floodingHerdr(count: 400)
        let source = ObserveProcessSource(endpoint: endpoint)
        source.frameLimits = .init(frames: 25, bytes: 8 << 20)
        let s = Stalled(), log = Log()
        source.start(pane: "w1:p1", cols: 20, rows: 5, queue: s.queue, onFrame: { f, _ in log.frames.append(f.seq) }, onEnd: { log.ends.append($0) })
        #expect(waitUntil(20) { source.processID == nil })      // the child was ended by the source, not left to sleep for a minute
        s.release()
        #expect(waitUntil(20) { s.queue.sync { !log.ends.isEmpty } })
        let ends = s.queue.sync { log.ends }
        #expect(ends.count == 1)
        if case .fellBehind(let frames, _)? = ends.first { #expect(frames == 25) } else { Issue.record("expected fellBehind, got \(ends)") }
        #expect(s.queue.sync { log.frames }.isEmpty)
        source.stop()
    }

    @Test func aStreamThatKeepsUpIsNeverRestartedAndNoFrameIsDropped() throws {
        let (endpoint, dir) = try floodingHerdr(count: 40)
        // The same frames, paced: a queue that is not stalled runs each one as it comes, so the pile stays under the limit.
        try "#!/bin/sh\nwhile read -r line; do printf '%s\\n' \"$line\"; sleep 0.01; done < '\(dir)/frames.jsonl'\nexec sleep 60\n".write(toFile: dir + "/herdr", atomically: true, encoding: .utf8)
        let source = ObserveProcessSource(endpoint: endpoint)
        source.frameLimits = .init(frames: 25, bytes: 8 << 20)
        let q = DispatchQueue(label: "keeps-up"), log = Log()
        source.start(pane: "w1:p1", cols: 20, rows: 5, queue: q, onFrame: { f, _ in log.frames.append(f.seq) }, onEnd: { log.ends.append($0) })
        #expect(waitUntil(30) { q.sync { log.frames.count } == 40 })
        #expect(q.sync { log.frames } == Array(1...40).map(UInt64.init))
        #expect(q.sync { log.ends }.isEmpty)
        source.stop()
    }
}
