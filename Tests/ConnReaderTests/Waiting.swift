// How the reader's tests wait. All targets run in one process with their suites in parallel, so a test can go a long time without a turn.
import Testing
import Foundation

/// How long a wait lasts before it gives up, in seconds: the patience of the core tests (`testPatience` in ConnCoreTests), for the same reason. A wait
/// that succeeds returns as soon as its condition holds, so only a failing one pays it. The 30 seconds used before was short on a busy machine.
let readerTestPatience: Double = 180

/// Polls on the main actor until `done` holds. Giving up throws at the caller's line, so the test ends there: the lines after a wait read what was
/// waited for, and an index into a list that never came takes the whole run down.
@MainActor func waitOnMain(_ done: @MainActor () async -> Bool, sourceLocation: SourceLocation) async throws {
    let end = Date().addingTimeInterval(readerTestPatience)
    var held = await done()
    while !held && Date() < end {
        try? await Task.sleep(nanoseconds: 20_000_000)
        held = await done()
    }
    try #require(held, "gave up waiting after \(Int(readerTestPatience)) s", sourceLocation: sourceLocation)
}
