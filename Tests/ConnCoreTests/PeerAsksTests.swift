import Testing
import Foundation
import ConnCore

private let t0 = Date(timeIntervalSince1970: 1_793_000_000)
private let mbp = MachineID("mbp")!
private let sigma = MachineID("sigma")!

private func entry(machine: String = "mbp", pane: String = "w1:p1", herdr: String? = "main", session: String = "00000000-0000-4000-8000-000000000011", message: String? = "turn-aaaa01", at: Double = 1_792_999_000) -> String {
    let h = herdr.map { "\"\($0)\"" } ?? "null"
    let m = message.map { "\"\($0)\"" } ?? "null"
    return #"{"machine":"\#(machine)","pane_id":"\#(pane)","herdr":\#(h),"session":"\#(session)","message":\#(m),"lines":["Which rule?"],"at":\#(at),"tags":[],"older":false}"#
}

private func file(_ entries: [String], source: String = "peers", generated: Double = 1_793_000_000, beat: Double = 1_793_000_000) -> Data {
    Data(#"{"source":"\#(source)","generated_at":\#(generated),"heartbeat_at":\#(beat),"machines":[],"asks":[\#(entries.joined(separator: ","))],"marks":[]}"#.utf8)
}

@Suite("Peer asks: reading another machine's file") struct PeerAsksParseTests {
    @Test func theNodesShapeIsRead() throws {
        let f = try #require(PeerAsksFeed.parse(file([entry()])))
        let a = try #require(f.feed.asks.first)
        #expect(f.feed.asks.count == 1 && a.machine == mbp && a.paneID == "w1:p1" && a.herdr == "main" && a.message == "turn-aaaa01" && a.lines == ["Which rule?"])
        #expect(a.ref == AgentRef(machine: mbp, pane: "w1:p1"))
        // The read key carries the machine in front, as the node's own key does.
        #expect(a.readKey == "mbp\u{1F}main\u{1F}w1:p1\u{1F}turn-aaaa01")
    }

    @Test func aFileThatIsNotThePeerFeedIsNothing() {
        #expect(PeerAsksFeed.parse(file([entry()], source: "store")) == nil)
        #expect(PeerAsksFeed.parse(Data("not json".utf8)) == nil)
        #expect(PeerAsksFeed.parse(Data(#"{"source":"peers"}"#.utf8)) == nil)
        #expect(PeerAsksFeed.parse(Data(#"[]"#.utf8)) == nil)
    }

    @Test func anEntryThatBreaksARuleIsSkippedAndTheRestKept() throws {
        let f = try #require(PeerAsksFeed.parse(file([
            entry(machine: "mbp/../x"), entry(machine: "MBP"), entry(machine: "9lives"), entry(machine: ""), entry(session: "a b"),
            #"{"machine":"mbp"}"#, #"{"pane_id":"w1:p9","session":"s1"}"#, "7", #""text""#, entry(pane: "w1:p2")])))
        #expect(f.feed.asks.map(\.paneID) == ["w1:p2"])
    }

    @Test func anAskOfThisMacsOwnIdIsDroppedSoItNeverTakesALocalKey() throws {
        let mac = MachineID.local
        let f = try #require(PeerAsksFeed.parse(file([entry(machine: mac.rawValue, pane: "w1:p1"), entry(machine: "mbp", pane: "w1:p1")]), local: mac))
        #expect(f.feed.asks.map(\.machine) == [mbp])
    }

    @Test func twoMachinesWithTheSameSessionAndPaneStayTwoAsks() throws {
        let f = try #require(PeerAsksFeed.parse(file([entry(machine: "mbp"), entry(machine: "sigma")])))
        #expect(f.feed.asks.count == 2 && Set(f.feed.asks.map(\.readKey)).count == 2)
    }

    @Test func twoEntriesForOneAgentKeepTheNewer() throws {
        let f = try #require(PeerAsksFeed.parse(file([entry(message: "turn-old001", at: 1_792_990_000), entry(message: "turn-new001", at: 1_792_999_000)])))
        #expect(f.feed.asks.count == 1 && f.feed.asks[0].message == "turn-new001")
    }

    @Test func listsAreCappedAndTooBigAFileIsNotRead() throws {
        let many = (0..<(PeerAsksFeed.maxAsks + 50)).map { entry(pane: "w1:p\($0)") }
        let f = try #require(PeerAsksFeed.parse(file(many)))
        #expect(f.feed.asks.count == PeerAsksFeed.maxAsks)
        let longLine = String(repeating: "x", count: 5000)
        let lines = (0..<20).map { _ in "\"\(longLine)\"" }.joined(separator: ",")
        let tags = (0..<20).map { _ in "\"\(longLine)\"" }.joined(separator: ",")
        let big = #"{"machine":"mbp","pane_id":"w1:p1","session":"s1","lines":[\#(lines)],"tags":[\#(tags)]}"#
        let c = try #require(PeerAsksFeed.parse(file([big])).flatMap { $0.feed.asks.first })
        #expect(c.lines.count == PeerAsksFeed.maxLines && c.lines.allSatisfy { $0.count == PeerAsksFeed.maxLineLength })
        #expect(c.tags.count == PeerAsksFeed.maxTags && c.tags.allSatisfy { $0.count == PeerAsksFeed.maxTagLength })
        let hugePane = entry(pane: String(repeating: "p", count: PeerAsksFeed.maxFieldLength + 1))
        #expect(PeerAsksFeed.parse(file([hugePane]))?.feed.asks.isEmpty == true)
        #expect(PeerAsksFeed.parse(Data(repeating: 0x20, count: PeerAsksFeed.maxBytes + 1)) == nil)
    }

    @Test func aFileThatIsMissingOrTooBigReadsAsNothingFromDisk() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("peer-asks-test-\(UUID().uuidString.prefix(8))")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let good = dir.appendingPathComponent("peer-asks.json")
        #expect(OpenAsksSource.fetchPeer(good) == nil)
        try file([entry()]).write(to: good)
        #expect(OpenAsksSource.fetchPeer(good)?.feed.asks.count == 1)
        let big = dir.appendingPathComponent("big.json")
        try Data(repeating: 0x20, count: PeerAsksFeed.maxBytes + 10).write(to: big)
        #expect(OpenAsksSource.fetchPeer(big) == nil)
    }

    @Test func theFileIsFoundByEnvironmentElseBesideTheGlanceFeed() {
        #expect(OpenAsksSource.peerFeedURL(environment: ["CONN_PEER_ASKS_FILE": "/tmp/p/peer-asks.json"]).path == "/tmp/p/peer-asks.json")
        #expect(OpenAsksSource.peerFeedURL(environment: ["CONN_READER_GLANCE": "/tmp/out/glance.json"]).path == "/tmp/out/peer-asks.json")
    }
}

@Suite("Peer asks: how fresh a file must be") struct PeerAsksFreshnessTests {
    @Test func aFeedIsFreshWhileItsClockAndHeartbeatAreRecent() throws {
        let f = try #require(PeerAsksFeed.parse(file([entry()], generated: 1_793_000_000, beat: 1_793_000_000)))
        #expect(f.isFresh(now: t0.addingTimeInterval(10)))
        #expect(f.isFresh(now: t0.addingTimeInterval(PeerAsksFeed.maxAge)))
        #expect(!f.isFresh(now: t0.addingTimeInterval(PeerAsksFeed.maxAge + 1)))
    }

    @Test func aFeedWithNoClockOrNoHeartbeatIsStale() throws {
        let noBeat = Data(#"{"source":"peers","generated_at":1793000000,"asks":[]}"#.utf8)
        let noClock = Data(#"{"source":"peers","heartbeat_at":1793000000,"asks":[]}"#.utf8)
        #expect(try #require(PeerAsksFeed.parse(noBeat)).isFresh(now: t0) == false)
        #expect(try #require(PeerAsksFeed.parse(noClock)).isFresh(now: t0) == false)
    }
}

@Suite("Peer asks: joining an ask to a row of its own machine") struct PeerAsksJoinTests {
    private func feed(_ asks: [OpenAsk]) -> OpenAsksFeed { OpenAsksFeed(generatedAt: t0, asks: asks) }
    private func far(_ machine: MachineID, _ pane: String, herdr: String? = "main", hoursAgo: Double = 1) -> OpenAsk {
        OpenAsk(paneID: pane, machine: machine, herdr: herdr, session: "00000000-0000-4000-8000-000000000011", message: "turn-aaaa01", lines: ["Which rule?"], at: t0.addingTimeInterval(-hoursAgo * 3600))
    }

    @Test func anAskJoinsOnlyTheRowOfItsMachineSessionAndPane() {
        let asks = OpenAsks(peer: feed([far(mbp, "w1:p1")]), sessions: [mbp: "main"])
        #expect(asks.byAgent[AgentRef(machine: mbp, pane: "w1:p1")] != nil)
        #expect(asks.byAgent[AgentRef.local("w1:p1")] == nil)                       // this Mac's pane with the same id is untouched
        #expect(asks.byAgent[AgentRef(machine: sigma, pane: "w1:p1")] == nil)       // so is another machine's
    }

    @Test func anAskForAnotherSessionOfItsMachineOrForAMachineNotInTheFleetIsDropped() {
        let asks = OpenAsks(peer: feed([far(mbp, "w1:p1", herdr: "other"), far(sigma, "w1:p1"), far(mbp, "w1:p2")]), sessions: [mbp: "main"])
        #expect(asks.byAgent.keys.map(\.pane) == ["w1:p2"])
    }

    @Test func anAskThatNamesNoSessionJoinsByMachineAndPane() {
        let asks = OpenAsks(peer: feed([far(mbp, "w1:p1", herdr: nil)]), sessions: [mbp: "main"])
        #expect(asks.byAgent[AgentRef(machine: mbp, pane: "w1:p1")] != nil)
    }

    @Test func aFeedForThisMacsOwnIdNeverJoinsAsAFarAsk() {
        let local = OpenAsk(paneID: "w1:p1", herdr: "main", session: "s1", message: "turn-aaaa01")
        let asks = OpenAsks(peer: feed([local]), sessions: [mbp: "main"])
        #expect(asks.isEmpty)
    }

    @Test func noSessionsMeansNoFarAsks() {
        #expect(OpenAsks(peer: feed([far(mbp, "w1:p1")]), sessions: [:]).isEmpty)
        #expect(OpenAsks(peer: nil, sessions: [mbp: "main"]).isEmpty)
    }

    @Test func aFarAskAndALocalAskOnTheSamePaneIdAreTwoAsks() {
        let local = OpenAsk(paneID: "w1:p1", herdr: "main", session: "s1", message: "turn-bbbb01", lines: ["Local?"], at: t0)
        let localAsks = OpenAsks(feed: feed([local]), herdrSession: "main")
        let both = localAsks.merging(OpenAsks(peer: feed([far(mbp, "w1:p1")]), sessions: [mbp: "main"]))
        #expect(both.byAgent.count == 2 && both.byAgent[.local("w1:p1")]?.lines == ["Local?"] && both.byAgent[AgentRef(machine: mbp, pane: "w1:p1")]?.lines == ["Which rule?"])
    }

    @Test func aReadMarkOnAFarAskNeverReadsALocalOneAndALocalKeyIsUnchanged() {
        let local = OpenAsk(paneID: "w1:p1", herdr: "main", session: "s1", message: "turn-aaaa01")
        let remote = far(mbp, "w1:p1")
        #expect(local.readKey == "main\u{1F}w1:p1\u{1F}turn-aaaa01")                 // the key saved marks were made with
        var read = AskReadState()
        read.markRead(remote, at: t0)
        #expect(read.isRead(remote) && !read.isRead(local))
        var other = AskReadState()
        other.markRead(local, at: t0)
        #expect(other.isRead(local) && !other.isRead(remote))
        // A mark saved before this slice (a local key) still reads a local ask as read.
        #expect(AskReadState(marked: [local.readKey: t0.timeIntervalSince1970]).isRead(local))
    }
}

@Suite("Peer asks: what Conn keeps between answers") struct PeerAsksStateTests {
    private let session = "00000000-0000-4000-8000-000000000011"
    private func localFeed() -> OpenAsksFeed { OpenAsksFeed(generatedAt: t0, asks: [OpenAsk(paneID: "w1:p1", herdr: "main", session: "s1", message: "turn-aaaa01", at: t0)]) }
    private func peerFeed() -> OpenAsksFeed { OpenAsksFeed(generatedAt: t0, asks: [OpenAsk(paneID: "w1:p1", machine: mbp, herdr: "far", session: session, message: "turn-cccc01", at: t0)]) }

    @Test func theTwoSourcesAreMergedAndKeptApart() {
        var s = OpenAsksState(herdrSession: "main")
        s.peerSessions = [mbp: "far"]
        s.apply(localFeed(), at: t0)
        s.applyPeer(peerFeed(), at: t0)
        #expect(s.asks.byAgent.count == 2)
        s.applyPeer(nil, at: t0)                                                  // the file went stale: the far asks go, the local one stays
        #expect(s.asks.byAgent.keys.map(\.machine) == [.local])
        s.applyPeer(peerFeed(), at: t0)
        s.apply(nil, at: t0); s.apply(nil, at: t0)                                // the reader goes quiet: the local ask goes, the far one stays
        #expect(s.asks.byAgent.keys.map(\.machine) == [mbp])
    }

    @Test func changingTheSessionsJoinsTheLastFeedAgain() {
        var s = OpenAsksState(herdrSession: "main")
        s.applyPeer(peerFeed(), at: t0)
        #expect(s.asks.isEmpty)                                                   // no machine yet: nothing joins
        s.peerSessions = [mbp: "far"]
        #expect(s.asks.byAgent.count == 1)
        s.peerSessions = [mbp: "elsewhere"]
        #expect(s.asks.isEmpty)
    }

    @Test func movingThisMacsSessionKeepsTheOtherMachinesAsks() {
        var s = OpenAsksState(herdrSession: "main")
        s.peerSessions = [mbp: "far"]
        s.apply(localFeed(), at: t0); s.applyPeer(peerFeed(), at: t0)
        s.switchSession(to: "other")
        #expect(s.herdrSession == "other" && s.asks.byAgent.keys.map(\.machine) == [mbp])
    }

    @Test func aFixtureFeedIsMovedToNow() {
        var s = OpenAsksState(rebaseToNow: true, herdrSession: "main")
        s.peerSessions = [mbp: "far"]
        let old = OpenAsksFeed(generatedAt: t0.addingTimeInterval(-100_000), asks: [OpenAsk(paneID: "w1:p1", machine: mbp, herdr: "far", session: session, message: "turn-cccc01", at: t0.addingTimeInterval(-100_000 - 600))])
        s.applyPeer(old, at: t0)
        #expect(s.asks.byAgent.values.first?.at == t0.addingTimeInterval(-600))
    }
}

@Suite("Peer asks: a hostile file") struct PeerAsksHostileTests {
    private func asks(_ entries: [String], generated: Double = 1_793_000_000, beat: Double = 1_793_000_000) -> PeerAsksFeed? { PeerAsksFeed.parse(file(entries, generated: generated, beat: beat)) }

    @Test func aHugeOrNegativeTimeNeverCrashesTheKeyOrTheAge() throws {
        for at in ["1e30", "1e300", "-5", "9.2e18", "4102444801"] {
            let raw = #"{"machine":"mbp","pane_id":"w1:p1","herdr":"main","session":"00000000-0000-4000-8000-000000000011","message":null,"lines":["x"],"at":\#(at)}"#
            let f = try #require(asks([raw]))
            if let a = f.feed.asks.first { #expect(!a.readKey.isEmpty); #expect((a.at ?? .distantPast) <= t0.addingTimeInterval(PeerAsksFeed.maxSkew)) }
        }
        // The shared key itself is safe for any time a feed can hand it.
        let local = OpenAsk(paneID: "w1:p1", session: "s1", message: nil, at: Date(timeIntervalSince1970: 1e30))
        #expect(local.readKey.hasSuffix("t4102444800"))
    }

    @Test func anAskIsNeverNewerThanTheFileThatCarriesIt() throws {
        let f = try #require(asks([entry(at: 1_793_900_000)]))
        #expect(f.feed.asks[0].at == t0.addingTimeInterval(PeerAsksFeed.maxSkew))
    }

    @Test func aTimeLaterThanTheYear2100IsNoTime() throws {
        let f = try #require(asks([entry()], generated: 1e12, beat: 1e12))
        #expect(f.feed.generatedAt == nil && f.heartbeatAt == nil && !f.isFresh(now: t0))
    }

    @Test func aClockOrHeartbeatInTheFutureIsNotFresh() throws {
        let day = try #require(asks([entry()], generated: 1_793_086_400, beat: 1_793_086_400))
        #expect(!day.isFresh(now: t0))
        let millis = try #require(asks([entry()], generated: 1_793_000_000_000, beat: 1_793_000_000_000))
        #expect(!millis.isFresh(now: t0))
        let skew = try #require(asks([entry()], generated: 1_793_000_003, beat: 1_793_000_003))
        #expect(skew.isFresh(now: t0))
    }

    @Test func aNameWithAControlCharacterIsSkipped() throws {
        let f = try #require(asks([entry(session: "00000000-0000-4000-8000-000000000011\\n"), entry(pane: "w1:p\\n9"), entry(message: "turn-aaaa01\\n"), entry(pane: "w1:p2")]))
        #expect(f.feed.asks.map(\.paneID) == ["w1:p2"])
    }

    @Test func linesAndTagsAreCappedByScalarsSoOneHugeClusterIsCut() throws {
        let cluster = "e" + String(repeating: "\u{0301}", count: 10_000)
        let raw = #"{"machine":"mbp","pane_id":"w1:p1","herdr":"main","session":"00000000-0000-4000-8000-000000000011","message":"turn-aaaa01","lines":["\#(cluster)"],"tags":["\#(cluster)"],"at":1792999000}"#
        let a = try #require(asks([raw])?.feed.asks.first)
        #expect(a.lines[0].unicodeScalars.count == PeerAsksFeed.maxLineLength && a.tags[0].unicodeScalars.count == PeerAsksFeed.maxTagLength)
    }

    @Test func theStaleRuleGivesAsksOnlyForAFreshFileOrAFixture() throws {
        let fresh = try #require(asks([entry()]))
        let old = try #require(asks([entry()], generated: 1_792_000_000, beat: 1_792_000_000))
        #expect(PeerAsksFeed.answer(found: fresh, now: t0, rebase: false)?.asks.count == 1)
        #expect(PeerAsksFeed.answer(found: old, now: t0, rebase: false) == nil)
        #expect(PeerAsksFeed.answer(found: old, now: t0, rebase: true)?.asks.count == 1)
        #expect(PeerAsksFeed.answer(found: nil, now: t0, rebase: true) == nil)
    }

    @Test func aFarKeyIsToldApartFromALocalOne() {
        #expect(OpenAsk.isFarKey("mbp\u{1F}main\u{1F}w1:p1\u{1F}turn-aaaa01"))
        #expect(!OpenAsk.isFarKey("main\u{1F}w1:p1\u{1F}turn-aaaa01"))
        #expect(!OpenAsk.isFarKey("\u{1F}w1:p1\u{1F}s1"))
    }
}
