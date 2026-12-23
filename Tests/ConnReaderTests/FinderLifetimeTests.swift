#if os(macOS)
import AppKit
import Testing
@testable import ConnReader

/// `NSTextFinder.client` and `findBarContainer` are `unowned(unsafe)`: the finder keeps neither, so the controller has to. No window.
@Suite("Native reader: the find bar's client outlives a new text") @MainActor struct FinderLifetimeTests {
    @Test func aNewTextKeepsTheSameClientAndPointsTheFinderAtTheNewScrollView() throws {
        let c = ReaderController()
        c.install([])
        let client = c.finderClient
        let first = try #require(c.scroll)
        let attached = c.finder.client === client && c.finder.findBarContainer === first
        #expect(attached)
        client.tableSelection = NSRange(location: 3, length: 2)
        c.install([])
        let second = try #require(c.scroll)
        #expect(second !== first)
        let reattached = c.finder.client === client && c.finder.findBarContainer === second
        #expect(reattached && c.finderClient === client)
        #expect(client.tableSelection == nil)
    }
}
#endif
