// The open asks for the agent rows, read through the native reader's own source (slice C1, ROADMAP N107).
//
// The reader's `open-asks` route needs the reader's per-start token. Conn used to get it by running a script inside a loaded reader page
// (`WebBox.fetchOpenAsks`), which kept the 86 MB page alive in the background for that one reason. The native reader already holds the token
// (`HTTPReaderSource`), so with the setting on at launch the question goes through `ReaderRouteSource.route`: one GET, loopback only, no page.
//
// Like the page's script it never throws: a reader that is down, a restarted one that refuses the token twice, an older reader with no route
// (404), a slow answer (cut off at 3 s) and an answer that is not a feed are all nil. `OpenAskStore` forgives one nil and then clears the rows.
import Foundation
import ConnCore
import ConnReader

enum NativeAsksSource {
    /// The longest one question takes, as the page's script (`WebBox.openAsksScript`).
    static let timeout: Double = 3

    /// The source the store polls with the native reader on, or nil with the setting off (`reader` nil): the caller then keeps the page's source.
    /// A reader whose source cannot read routes (a fixture or a folder) gives a source that always answers nil.
    @MainActor
    static func make(reader: ReaderModel?) -> OpenAskStore.Source? {
        guard let reader else { return nil }
        return { @MainActor [weak reader] in
            guard let routes = reader?.source as? ReaderRouteSource else { return nil }
            return await ask(routes)
        }
    }

    /// One read of the route, cut off after `timeout` seconds; nil for anything but a good feed. Never throws. The caller gets its answer at the limit even
    /// when the read does not end on cancel (the token's own fetch waits without looking at cancellation), so the read is left to finish on its own.
    static func ask(_ routes: ReaderRouteSource, timeout: Double = timeout) async -> OpenAsksFeed? {
        let gate = OnceGate()
        return await withCheckedContinuation { (k: CheckedContinuation<OpenAsksFeed?, Never>) in
            let work = Task {
                var feed: OpenAsksFeed?
                if let data = try? await routes.route(OpenAsksSource.path) { feed = OpenAsksFeed.parse(data) }
                if gate.first() { k.resume(returning: feed) }
            }
            Task {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                if gate.first() { work.cancel(); k.resume(returning: nil) }
            }
        }
    }

    /// True for the first caller only: whichever of the answer and the limit comes first resumes the continuation, the other does nothing.
    private final class OnceGate: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func first() -> Bool { lock.lock(); defer { lock.unlock() }; if used { return false }; used = true; return true }
    }
}
