// The small decisions behind copy on select: a port of the reader page's `prototype/selectcopy.js` (its tests are
// `setup/transcript-reader/selectcopy.test.js`), without the browser's clipboard and DOM parts. Pure, so a test drives them with a clock of
// its own. The view's side (the mouse hook, the pasteboard, the toggle) is `View/CopyOnSelect.swift`. Foundation only: macOS and iOS.
//
// Not ported: `hold`, `release`, `soon` and the countdown chip's words. They serve the page's "Comment on this" button (a comment begun in
// the wait leaves the clipboard as it was), which the native reader gets with the message bar's pointer chip (slice D1).
import Foundation

enum SelectCopyRules {
    enum Reason: Equatable { case empty, editable, outside, repeated }

    enum Decision: Equatable {
        case skip(Reason)
        case copy(text: String, signature: String)
    }

    /// Whether a selection that ended is copied. `signature` names the selection (its place and words); the same unchanged selection is
    /// copied once: `previous` is the signature of the last copy.
    static func decide(text: String = "", collapsed: Bool = false, editable: Bool = false, eligible: Bool = true, signature: String = "", previous: String? = nil) -> Decision {
        if collapsed || text.isEmpty || text.allSatisfy(\.isWhitespace) { return .skip(.empty) }
        if editable { return .skip(.editable) }
        if !eligible { return .skip(.outside) }
        if !signature.isEmpty, signature == previous { return .skip(.repeated) }
        return .copy(text: text, signature: signature.isEmpty ? text : signature)
    }

    /// The real timers: a dispatch item on the main queue per timer, kept by number so it can be cancelled.
    @MainActor enum RealTimers {
        private static var items: [Int: DispatchWorkItem] = [:]
        private static var next = 1
        static func set(_ seconds: Double, _ fn: @escaping @MainActor () -> Void) -> Int {
            let id = next; next += 1
            let item = DispatchWorkItem { MainActor.assumeIsolated { items[id] = nil; fn() } }
            items[id] = item
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: item)
            return id
        }
        static func clear(_ id: Int) { items[id]?.cancel(); items[id] = nil }
    }

    /// A copy that waits a moment after the selection, so that a second selection or a click elsewhere in that moment leaves the clipboard
    /// as it was: nothing was written, so there is nothing to take back. One pending job at a time; a new selection replaces it. The
    /// timer and the clock are injected so a test runs it without waiting. Main actor only, as the view that uses it.
    @MainActor final class Wait<Job> {
        /// A timer that was set, to be cleared.
        typealias TimerID = Int

        let delay: Double
        private let setTimer: @MainActor (Double, @escaping @MainActor () -> Void) -> TimerID
        private let clearTimer: @MainActor (TimerID) -> Void
        private let now: @MainActor () -> Double
        private let run: @MainActor (Job) -> Void
        private var job: Job?
        private var timer: TimerID?
        private var due = 0.0
        private var held = false

        init(delay: Double = 0.8,
             setTimer: @escaping @MainActor (Double, @escaping @MainActor () -> Void) -> TimerID = RealTimers.set,
             clearTimer: @escaping @MainActor (TimerID) -> Void = RealTimers.clear,
             now: @escaping @MainActor () -> Double = { Date().timeIntervalSinceReferenceDate },
             run: @escaping @MainActor (Job) -> Void) {
            self.delay = delay; self.setTimer = setTimer; self.clearTimer = clearTimer; self.now = now; self.run = run
        }

        private func stop() { if let t = timer { clearTimer(t) }; timer = nil }
        private func fire() {
            let next = job
            job = nil; timer = nil
            if let next { run(next) }
        }

        /// Waits `delay`, then runs `next`: any job waiting is replaced.
        func arm(_ next: Job) {
            stop(); job = next; held = false
            due = now() + delay
            timer = setTimer(delay) { [weak self] in self?.fire() }
        }
        /// Drops the job. true when there was one.
        @discardableResult func cancel() -> Bool { let had = job != nil; stop(); job = nil; return had }
        /// Stops the clock and keeps the job (the page's `hold`). true when there was one.
        @discardableResult func hold() -> Bool { guard job != nil else { return false }; stop(); held = true; return true }
        /// Starts a held job's wait again, from the whole delay (the page's `release`). true when one was held.
        @discardableResult func release() -> Bool { guard held, let next = job else { return false }; arm(next); return true }
        /// Runs the job now. true when there was one.
        @discardableResult func flush() -> Bool { guard job != nil else { return false }; stop(); fire(); return true }
        var pending: Bool { job != nil }
        /// What is left of the wait in seconds (0 when none is running).
        var remaining: Double { job == nil || timer == nil ? 0 : max(0, due - now()) }
    }
}
