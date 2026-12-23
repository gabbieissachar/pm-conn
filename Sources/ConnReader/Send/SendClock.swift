// The clock the message bar's timers run on: the 5-second Undo window and the 6-second question a command asks. The app uses the system's;
// a test moves its own by hand, so no test waits for a real window. Foundation only: macOS and iOS.
import Foundation

@MainActor public protocol SendClock: AnyObject {
    /// Seconds since the epoch.
    func now() -> Double
    /// Runs `fn` once after `seconds`; the handle cancels it.
    func after(_ seconds: Double, _ fn: @escaping @MainActor () -> Void) -> Int
    func cancel(_ handle: Int)
}

@MainActor public final class SystemSendClock: SendClock {
    private var tasks: [Int: Task<Void, Never>] = [:]
    private var next = 0
    public init() {}
    public func now() -> Double { Date().timeIntervalSince1970 }
    public func after(_ seconds: Double, _ fn: @escaping @MainActor () -> Void) -> Int {
        next += 1
        let handle = next
        tasks[handle] = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.tasks[handle] = nil
            fn()
        }
        return handle
    }
    public func cancel(_ handle: Int) { tasks.removeValue(forKey: handle)?.cancel() }
}
