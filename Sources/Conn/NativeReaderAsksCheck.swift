// `--ui-check` steps for the open asks read through the native reader (slice C1, ROADMAP N107). Fixture only, on made-up asks:
//   CONN_UI_CHECK_ONLY=native-reader-asks ./run.sh --fixture --native-reader --ui-check
// The reader's server is replaced by `AsksRouteStandIn`, a route source that answers from a made-up body in this process: no port is bound and
// no request leaves the process, so what the real guard would answer (a 403 for a stale token) is the stand-in's to give, as `FakeReaderServer` gives it in the unit tests.
import SwiftUI
import ConnCore
import ConnReader

/// A reader that serves the open-asks route from bytes the check sets, and records every path it was asked for.
actor AsksRouteStandIn: ReaderRouteSource {
    private(set) var paths: [String] = []
    private var body: Data?
    private var status = 200
    private var hangs = false
    init(body: Data?) { self.body = body }
    func answer(status: Int, body: Data? = nil) { self.status = status; if let body { self.body = body }; hangs = false }
    func hang() { hangs = true }
    func route(_ path: String) async throws -> Data {
        paths.append(path)
        if hangs { try await Task.sleep(nanoseconds: 60 * 1_000_000_000) }
        guard status == 200, let body else { throw ReaderSourceError.status(status == 200 ? 404 : status) }
        return body
    }
    func index() async throws -> LiveIndex { throw ReaderSourceError.status(404) }
    func object(_ path: String) async throws -> Data { throw ReaderSourceError.status(404) }
    func stepOutputs(conversation id: String, machine: String?) async throws -> [String: String] { [:] }
}

@MainActor
enum NativeReaderAsksCheck {
    static func run(model: AppModel, report: NativeReaderCheck.Report, wait: NativeReaderCheck.Wait) async {
        guard model.config.fixture else { print("ui-check: SKIP the native reader's asks (made-up asks only; run with --fixture)"); return }
        guard let file = Bundle.main.resourceURL?.appendingPathComponent("fixture/open-asks.json"), let bytes = try? Data(contentsOf: file) else {
            report("native reader asks: the fixture's open-asks.json is in the app", false, "missing"); return
        }
        let readerBoxBefore = model.web.readerBox.map { ObjectIdentifier($0) }

        // What the page's script would have given: the same bytes through the same parser, in a store of its own.
        let expectedStore = OpenAskStore(source: nil, herdrSession: model.config.session, rebaseToNow: true)
        expectedStore.apply(OpenAsksFeed.parse(bytes))
        func summary(_ store: OpenAskStore) -> [AgentRef: String] { store.asks.byAgent.mapValues { "\($0.session)|\($0.message ?? "-")|\($0.lines.count)" } }
        let expected = summary(expectedStore)

        // 1. A store whose source is the native one reads the asks the page's script would have read, in a real beat (`refresh`).
        let stand = AsksRouteStandIn(body: bytes)
        let reader = ReaderModel(source: stand, cacheDir: nil)
        guard let source = NativeAsksSource.make(reader: reader) else { report("native reader asks: the native source exists for a reader", false, "nil"); return }
        let store = OpenAskStore(source: source, herdrSession: model.config.session, rebaseToNow: true)
        store.refresh()
        let t1 = await NativeReaderCheck.until(wait, 10) { store.lastAnswerGood != nil }
        report("native reader asks: a beat reads the fixture's asks through the route source (8 for this Herdr session)",
               store.lastAnswerGood == true && store.asks.byAgent.count == 8 && summary(store) == expected,
               "good=\(String(describing: store.lastAnswerGood)) asks=\(store.asks.byAgent.count) same=\(summary(store) == expected) after=\(String(format: "%.2f", t1)) s")
        let asked = await stand.paths
        report("native reader asks: the only route asked is the open-asks route, once for the beat", asked == [OpenAsksSource.path], "paths=\(asked)")
        let boxAfter = model.web.readerBox.map { ObjectIdentifier($0) }
        report("native reader asks: no reader page was made for the question", boxAfter == readerBoxBefore, "readerBoxBefore=\(readerBoxBefore != nil) after=\(boxAfter != nil)")

        // 1b. The store the app makes for a real (non-fixture) launch with the setting on asks the reader's route and makes no page: the wiring, not only the source.
        let wired = AppModel.makeOpenAskStore(config: AppConfig.parse([]), env: [:], web: model.web, nativeReader: reader, fixtureDir: nil, herdrSession: model.config.session)
        let pathsBefore = await stand.paths.count
        wired.refresh()
        _ = await NativeReaderCheck.until(wait, 10) { wired.lastAnswerGood != nil }
        let pathsAfter = await stand.paths.count
        let boxWired = model.web.readerBox.map { ObjectIdentifier($0) }
        report("native reader asks: the app's own store for a live launch with the setting on asks the route source and makes no reader page",
               wired.lastAnswerGood == true && summary(wired) == expected && pathsAfter == pathsBefore + 1 && boxWired == readerBoxBefore,
               "good=\(String(describing: wired.lastAnswerGood)) asks=\(wired.asks.byAgent.count) routeAsks=\(pathsAfter - pathsBefore) readerBoxMade=\(boxWired != readerBoxBefore)")

        // 2. The reader refuses the token (a restart the one renewal could not mend): the rows keep their asks for one beat, then clear.
        store.pollingPaused = true
        await stand.answer(status: 403)
        let first = await source()
        store.apply(first)
        let keptOnce = summary(store) == expected && store.lastAnswerGood == false
        store.apply(await source())
        report("native reader asks: a refused token is forgiven for one beat and then the rows clear", first == nil && keptOnce && store.asks.byAgent.isEmpty,
               "firstNil=\(first == nil) keptAfterOne=\(keptOnce) afterTwo=\(store.asks.byAgent.count)")

        // 3. An older reader (404) and an answer that is not a feed are nil, and the reader coming back restores the asks.
        await stand.answer(status: 404)
        let notFound = await source()
        await stand.answer(status: 200, body: Data("not json".utf8))
        let notJSON = await source()
        await stand.answer(status: 200, body: bytes)
        store.apply(await source())
        report("native reader asks: no route (404) and a body that is not a feed are nil; the reader coming back restores the asks",
               notFound == nil && notJSON == nil && summary(store) == expected, "404nil=\(notFound == nil) notJSONnil=\(notJSON == nil) restored=\(summary(store) == expected)")

        // 4. A route that never answers is cut off.
        let slow = AsksRouteStandIn(body: bytes)
        await slow.hang()
        let began = Date()
        let cut = await NativeAsksSource.ask(slow, timeout: 0.3)
        let took = Date().timeIntervalSince(began)
        report("native reader asks: a route that never answers is cut off at the limit", cut == nil && took < 2, "nil=\(cut == nil) took=\(String(format: "%.2f", took)) s")

        // 5. The setting off keeps the page's source (no native one is made), and a reader whose source reads no routes answers nil.
        let off = NativeAsksSource.make(reader: nil)
        let folderSourced = await NativeAsksSource.make(reader: model.nativeReader)?()
        report("native reader asks: with the setting off there is no native source; a reader that cannot read routes gives no asks", off == nil && folderSourced == nil,
               "offNil=\(off == nil) fixtureReaderAnswerNil=\(folderSourced == nil)")
        store.pollingPaused = false
        let after = model.web.readerBox.map { ObjectIdentifier($0) }
        report("native reader asks: the check made no reader page", after == readerBoxBefore, "before=\(readerBoxBefore != nil) after=\(after != nil)")
    }
}
