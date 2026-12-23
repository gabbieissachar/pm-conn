import Testing
import Foundation
@testable import ConnCore

/// Recorded Herdr traffic replayed against the pane stream, the store and the compatibility check (ROADMAP L20). Every folder under `Fixtures/herdr/` is one Herdr version
/// as it spoke in a throwaway lab session (README there): a new recording is replayed with no change to this file, so a version that breaks a decode fails here the day it is recorded.
@Suite("Herdr replay") @BlockingTests struct HerdrReplayTests {
    @Test func thereIsAtLeastOneRecording() {
        #expect(!HerdrFixture.all.isEmpty, "no folder under Fixtures/herdr: without a recording nothing here is replayed")
    }

    @Test(arguments: HerdrFixture.all) func aRecordingHoldsEveryFileAndItsManifestAgreesWithIt(_ fx: HerdrFixture) {
        for f in HerdrFixture.files { #expect(fx.has(f), "\(f) is missing") }
        #expect(fx.dir.lastPathComponent == "\(fx.version)-p\(fx.protocolVersion)")
        #expect(StreamCheck.frames(fx.lines("stream.jsonl")).count == fx.frames)           // frames, not lines: the app ignores other event types
        #expect(fx.lines("events.jsonl").count == fx.events + 1)             // the acknowledgement, then the events
        let status = HerdrStatus(json: fx.data("status.json"))
        #expect(status?.clientVersion == fx.version && status?.serverProtocol == fx.protocolVersion)
    }

    // MARK: the pane stream

    @Test(arguments: HerdrFixture.all) func everyRecordedFrameDecodesInOrderAtTheRecordedSize(_ fx: HerdrFixture) {
        let lines = fx.lines("stream.jsonl")
        #expect(StreamCheck.problems(lines, cols: fx.cols, rows: fx.rows).isEmpty, "\(StreamCheck.problems(lines, cols: fx.cols, rows: fx.rows))")
        let frames = StreamCheck.frames(lines)
        #expect(frames.count == fx.frames && frames.filter(\.full).count == fx.fullFrames)
        // Decoding and encoding again gives the line back: nothing in the recording is a shape the codec reads and then loses.
        for (line, f) in zip(lines, frames) { #expect(FrameCodec.decode(FrameCodec.encode(f)) == f, "\(String(decoding: line.prefix(40), as: UTF8.self))") }
    }

    @Test(arguments: HerdrFixture.all) func theGridEngineEndsOnTheScreenHerdrReported(_ fx: HerdrFixture) {
        let engine = GridEngine()
        for f in fx.lines("stream.jsonl").compactMap({ FrameCodec.decode($0) }) { engine.apply(f) }
        #expect(engine.cols == fx.cols && engine.rows == fx.rows)
        #expect(engine.unhandledSequenceCount == 0)
        #expect(ScreenText.of(engine, withoutMarks: true) == ScreenText.normalized(fx.text("screen.txt"), withoutMarks: true))
    }

    @Test(arguments: HerdrFixture.all) func aPaneSessionReplaysTheRecordingLiveWithNoGapAndNoRejectedFrame(_ fx: HerdrFixture) {
        let engine = GridEngine()
        let session = PaneSession(engine: engine, source: ReplayStreamSource(lines: fx.lines("stream.jsonl")), queue: testQueue)
        session.configure(pane: fx.pane, size: PaneSize(cols: fx.cols, rows: fx.rows))
        #expect(waitUntil { session.stats.frames == fx.frames })
        #expect(session.state == .live)
        #expect(session.stats.seqGaps == 0 && session.stats.rejectedFrames == 0 && session.stats.reconnects == 0)
        #expect(session.stats.fullFrames == fx.fullFrames)
        #expect(ScreenText.of(engine, withoutMarks: true) == ScreenText.normalized(fx.text("screen.txt"), withoutMarks: true))
        session.stop()
    }

    /// The check fails on drift: the same lines, damaged the way a changed Herdr could damage them, are refused.
    @Test(arguments: HerdrFixture.all) func theStreamCheckFailsOnADriftedRecording(_ fx: HerdrFixture) throws {
        let good = fx.lines("stream.jsonl")
        try #require(good.count >= 4, "the recorder refuses a recording with fewer than four frames")
        func damaged(_ edit: (inout [Data]) -> Void) -> [String] { var l = good; edit(&l); return StreamCheck.problems(l, cols: fx.cols, rows: fx.rows) }
        func rewrite(_ d: Data, _ from: String, _ to: String) -> Data { Data(String(decoding: d, as: UTF8.self).replacingOccurrences(of: from, with: to).utf8) }
        #expect(!damaged { $0[2] = rewrite($0[2], "terminal.frame", "terminal.screen") }.isEmpty)          // a renamed event type
        #expect(!damaged { $0[1] = rewrite($0[1], "\"bytes\":\"", "\"bytes\":\"%%") }.isEmpty)             // bytes no longer base64
        #expect(!damaged { $0[3] = Data("not json".utf8) }.isEmpty)                                          // a line that is not JSON
        #expect(!damaged { $0.remove(at: 2) }.isEmpty)                                                       // a lost frame: a gap in the sequence
        #expect(!damaged { $0.removeFirst() }.isEmpty)                                                       // a stream that does not open with a full frame
        #expect(!damaged { $0[0] = rewrite($0[0], "\"width\":\(fx.cols)", "\"width\":65000") }.isEmpty)     // a geometry the app refuses
        #expect(damaged { _ in }.isEmpty)
        // A line of another event type is ignored by the app, so it is not drift (a Herdr that prints a notice between frames must not fail the replay).
        #expect(damaged { $0.insert(Data(#"{"type":"terminal.notice","text":"hello"}"#.utf8), at: 2) }.isEmpty)
    }

    // MARK: the store

    @Test(arguments: HerdrFixture.all) func theSnapshotsDecodeToTheRecordedAgentAndSize(_ fx: HerdrFixture) {
        for (file, state) in [("snapshot.json", fx.stateBefore), ("snapshot-after.json", fx.stateAfter)] {
            let obj = (try? JSONSerialization.jsonObject(with: fx.lines(file).first ?? Data())) as? [String: Any]
            let snap = obj.flatMap { Snapshot(response: $0) }
            #expect(snap != nil, "\(file) is not a snapshot this app reads")
            #expect(snap?.agent(fx.pane)?.state.rawValue == state && snap?.agent(fx.pane)?.harness == fx.harness)
            #expect(snap?.paneSizes[fx.pane] == PaneSize(cols: fx.cols, rows: fx.rows))
            #expect(snap?.protocolVersion == fx.protocolVersion && snap?.herdrVersion == fx.version)
        }
    }

    @Test(arguments: HerdrFixture.all) func theStoreReadsTheRecordedSnapshotThenFollowsTheRecordedEvents(_ fx: HerdrFixture) throws {
        let server = try ReplayHerdrServer(fixture: fx)
        defer { server.stop() }
        let store = HerdrStore(client: HerdrClient(endpoint: server.endpoint), queue: testQueue)
        store.start()
        defer { store.stop() }
        #expect(waitUntil { store.link == .live })
        #expect(store.snapshot.agent(fx.pane)?.state.rawValue == fx.stateBefore)
        #expect(store.snapshot.paneSizes[fx.pane] == PaneSize(cols: fx.cols, rows: fx.rows))
        // The recorded events arrive, each one makes the store read a fresh snapshot, and that one is the recording's snapshot after the change.
        server.playEvents()
        #expect(waitUntil { store.snapshot.agent(fx.pane)?.state.rawValue == fx.stateAfter })
        #expect(store.eventCount == fx.events)
        #expect(server.refused.isEmpty, "the store asked for something that was not recorded: \(server.refused)")
    }

    // MARK: the compatibility check

    @Test(arguments: HerdrFixture.all) func theCompatibilityCheckReadsTheRecordedStatusAndAllowsTheStream(_ fx: HerdrFixture) throws {
        let status = try #require(HerdrStatus(json: fx.data("status.json")))
        #expect(status.serverRunning && status.compatible && status.endpointCompatible)
        #expect(status.clientProtocol == fx.protocolVersion && status.serverProtocol == fx.protocolVersion)
        #expect(!status.restartNeeded && !status.serverBinaryStale)
        #expect(HerdrCompatibility.verdict(for: status) == .ok, "\(HerdrCompatibility.verdict(for: status))")
    }

    /// The protocols the decoder is declared checked against are exactly the ones that have a recording: a newly recorded protocol fails here until the constant names it,
    /// and a protocol with no recording cannot be named.
    @Test func theTestedProtocolsAreTheRecordedProtocols() {
        let recorded = Set(HerdrFixture.all.map(\.protocolVersion))
        #expect(Set(HerdrCompatibility.testedProtocols) == recorded, "tested \(HerdrCompatibility.testedProtocols), recorded \(recorded.sorted())")
    }
}
