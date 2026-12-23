// A measurement, not a pass-or-fail check: what a tour of conversations costs the Reader pane's web process, through Conn's own `WebBox` and `pin()` (with Conn's scripts and message handlers, which a raw
// WKWebView has not), against a lab copy of the reader. Run only when asked for, never in the full `--ui-check`:
//
//   CONN_UI_CHECK_ONLY=reader-tour CONN_READER_TOUR_PAGE=<the lab reader's prototype.html address> CONN_READER_TOUR_IDS=<id>,<id>,... \
//   [CONN_READER_TOUR_DESIGN=embedded|load] [CONN_READER_TOUR_PAUSE=1.5] [CONN_READER_TOUR_AFTER=120] ./run.sh --fixture --ui-check
//
// The ids must start with different eight characters (the reader's address and the Reader pane tell conversations apart by them). Designs: `embedded` the flag off (the 86 MB page, moved in place), `load` the live page
// with a page load for each move to another conversation (what the flag does). A third, the live page moved in place that lets go of the conversations it is not showing, was measured and not kept (DESIGN). Prints the footprint after every move and then every 5 s
// for CONN_READER_TOUR_AFTER seconds (WebKit frees the pages it leaves late and at irregular times, so one reading is not the level). e2e/reader-tour.js runs it, several times for each design.
import SwiftUI
import WebKit
import ConnCore

@MainActor
enum ReaderTourCheck {
    static func run(model: AppModel, report: (String, Bool, String) -> Void, wait: (Double) async -> Void) async {
        let env = ProcessInfo.processInfo.environment
        guard let page = env["CONN_READER_TOUR_PAGE"], let url = URL(string: page), let ids = env["CONN_READER_TOUR_IDS"]?.split(separator: ",").map(String.init), ids.count > 1 else {
            print("ui-check: SKIP the reader tour (CONN_READER_TOUR_PAGE and CONN_READER_TOUR_IDS name a lab reader and its conversations)")
            return
        }
        let design = env["CONN_READER_TOUR_DESIGN"] ?? "load"
        let pause = Double(env["CONN_READER_TOUR_PAUSE"] ?? "") ?? 1.5
        let after = Double(env["CONN_READER_TOUR_AFTER"] ?? "") ?? 120
        let hub = WebHub(fixture: false, resourceDir: nil, readerURL: url, livePage: design != "embedded")
        let box = hub.box(.reader)
        func mb() -> Int { Int((box.pid.flatMap { ProcessUsage.read($0)?.footprint } ?? 0) / UInt64(ProcessUsage.mebibyte)) }
        func drawn(_ id: String) async -> Bool {
            let prefix = String(id.prefix(8))
            for _ in 0..<(240 * 4) {
                let ok = await ReaderPinCheck.js(box, "String(location.hash.indexOf('#s=\(prefix)') === 0 && Boolean(document.getElementById('main') && document.getElementById('main').children.length > 0 && / · Reader$/.test(document.title)))")
                if ok == "true" { return true }
                await wait(0.25)
            }
            return false
        }
        box.loadIfNeeded(); await ReaderPinCheck.settled(box, wait: wait)
        var complete = true, peak = 0
        var moves: [Int] = []
        for id in ids {
            box.pin(sessionID: id)
            if !(await drawn(id)) { complete = false }
            await wait(pause)
            let now = mb()
            moves.append(now); peak = max(peak, now)
        }
        var series: [Int] = []
        let started = Date()
        while Date().timeIntervalSince(started) < after {
            await wait(5)
            series.append(mb())
        }
        let tail = Array(series.suffix(max(1, series.count / 4))).sorted()
        print("ui-check: info reader tour design=\(design) pause=\(pause) conversations=\(ids.count) loads=\(box.pinsLoaded) inPlace=\(box.pinsInPlace) complete=\(complete) peak=\(peak) last=\(series.last ?? -1) lastQuarterMin=\(tail.first ?? -1) lastQuarterMedian=\(tail.isEmpty ? -1 : tail[tail.count / 2]) after=\(series)")
        report("the reader tour drew every conversation", complete, "design=\(design) moves=\(moves)")
        box.webView.stopLoading()
    }
}
