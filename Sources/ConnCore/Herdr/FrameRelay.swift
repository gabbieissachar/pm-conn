// Hands decoded frames from the thread that reads a stream to the queue that applies them, and counts what the queue has not run yet (ROADMAP L21).
//
// Before this, every decoded frame got its own `queue.async` and nothing counted them: while the queue was stalled (in the app it is the main queue, so a stalled main
// thread) the reader kept draining the pipe and the frames piled up without limit. Measured 2026-12 on a lab flood pane (120 by 40, about 70 frames and 1.5 MB a second):
// 30 MB queued and about 20 MB of footprint over a 20 s stall, and 16 s more to apply the pile afterwards, on top of the stall. The pile grew in a straight line with the stall.
//
// A frame after the first is a changed-row update, so the pile cannot be thinned: a changed row applied to a screen it was not computed for is wrong. The only safe
// catch-up is a restart, whose first frame is a full one. So past the limits the relay does three things, once: it refuses further frames (`push` returns false, the reader stops
// the child), it queues one `.fellBehind` end, and every frame already queued skips itself when the queue gets to it (the restart replaces the screen anyway).
// The reader thread is the only place that can act while the queue is stalled; the session's own state lives on that queue.
import Foundation

public final class FrameRelay: @unchecked Sendable {
    public struct Limits: Equatable, Sendable {
        public var frames: Int
        public var bytes: Int
        public init(frames: Int, bytes: Int) { self.frames = frames; self.bytes = bytes }
        /// Set from the measurement: a worst-case flood queues about 70 frames and 1.5 MB a second, so these trip after about 5 s of stall there and after much longer on an
        /// ordinary busy pane. Applying a pile that size takes seconds; a restart takes one full frame (about 80 ms). The bytes limit is well above the largest sane
        /// single frame of a 500 by 300 pane, so one frame alone never trips it (and an empty queue accepts any frame).
        public static let standard = Limits(frames: 1000, bytes: 8 << 20)
    }

    private let queue: DispatchQueue
    private let limits: Limits
    private let onFrame: (TerminalFrame, UInt64) -> Void
    private let onEnd: (StreamEnd) -> Void
    private let lock = NSLock()
    private var pendingFrames = 0
    private var pendingBytes = 0
    private var behindNow = false
    private var closedNow = false

    /// `onFrame` and `onEnd` run on `queue`.
    public init(queue: DispatchQueue, limits: Limits = .standard, onFrame: @escaping (TerminalFrame, UInt64) -> Void, onEnd: @escaping (StreamEnd) -> Void) {
        self.queue = queue; self.limits = limits; self.onFrame = onFrame; self.onEnd = onEnd
    }

    /// Frames and bytes handed to the queue and not yet run.
    public var pending: (frames: Int, bytes: Int) { lock.lock(); defer { lock.unlock() }; return (pendingFrames, pendingBytes) }
    public var isBehind: Bool { lock.lock(); defer { lock.unlock() }; return behindNow }

    /// Called from the reading thread. True if the frame was queued; false once the relay is behind or closed (the caller stops the stream).
    @discardableResult
    public func push(_ frame: TerminalFrame, arrivedAt: UInt64) -> Bool {
        let size = frame.bytes.count
        lock.lock()
        if behindNow || closedNow { lock.unlock(); return false }
        if pendingFrames > 0, pendingFrames + 1 > limits.frames || pendingBytes + size > limits.bytes {
            behindNow = true
            let (f, b) = (pendingFrames, pendingBytes)
            lock.unlock()
            queue.async { [onEnd] in onEnd(.fellBehind(frames: f, bytes: b)) }
            return false
        }
        pendingFrames += 1; pendingBytes += size
        lock.unlock()
        queue.async { [self] in
            lock.lock()
            pendingFrames -= 1; pendingBytes -= size
            let skip = behindNow || closedNow
            lock.unlock()
            if !skip { onFrame(frame, arrivedAt) }
        }
        return true
    }

    /// The stream was stopped: frames still queued skip themselves, and later pushes are refused.
    public func close() { lock.lock(); closedNow = true; lock.unlock() }
}
