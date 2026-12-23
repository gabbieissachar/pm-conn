// The two seams of the bar's dictation (README "Dictation in the reader's message box"): what the bar's model says to whoever runs the engine (`DictationHost`), and the
// timers it needs (`DictationTimers`), so every rule of the model can be tested without a view, an engine or a clock.
//
// The model speaks the same plain-data protocol the web page's script speaks to the Mac app's controller (`DictationPageMessage` out, `DictationPageEvent` in). On the Mac the
// host is `DictationController`; on the iPhone it is the phone's own small host. This file compiles for macOS and for iOS, and in the phone build (one module, no `ConnDictation`
// module) the wire types are in the same module, so the import is guarded.
import Foundation
#if canImport(ConnDictation)
import ConnDictation
#endif

/// The outgoing side of the bar's dictation: a message the engine's owner acts on (`start`, `stop(heldFor:)`, `finish`, `cancel`, `language`, `names`, `settle`).
@MainActor public protocol DictationHost: AnyObject {
    func send(_ message: DictationPageMessage)
}

/// A timer that has been started and may still be stopped.
public protocol DictationTimer {
    func cancel()
}

/// Starts a one-shot timer on the main actor. The model's timed notes and its two limits (a press nobody ends, a finish that never comes) run on it.
@MainActor public protocol DictationTimers: AnyObject {
    func after(_ seconds: Double, _ action: @escaping @MainActor () -> Void) -> any DictationTimer
}

/// The real timers: a sleeping task each.
@MainActor public final class SystemDictationTimers: DictationTimers {
    private final class Handle: DictationTimer {
        var task: Task<Void, Never>?
        func cancel() { task?.cancel() }
    }

    public init() {}

    public func after(_ seconds: Double, _ action: @escaping @MainActor () -> Void) -> any DictationTimer {
        let handle = Handle()
        handle.task = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
            if !Task.isCancelled { action() }
        }
        return handle
    }
}
